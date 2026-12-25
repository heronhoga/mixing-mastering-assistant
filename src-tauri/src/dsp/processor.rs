//! High-Precision 64-bit Float Pure-Rust Mastering Chain (Rayon-parallelized).
//!
//! Modules:
//!   1. Match EQ: DC removal + Butterworth HPF + Real-Cepstrum Minimum-Phase / Linear-Phase FIR via Overlap-Add FFT
//!   2. Dynamics: 4-Band LR4 Multiband Compressor with parallel glue & punch control
//!   3. Imager: 4-Band Mid/Side Stereo Imager + Mono-Bass Maker
//!   4. Exciter: Multi-mode band-limited harmonic saturation (Tape / Tube / Crisp)
//!   5. Maximizer: O(N) Lookahead Brickwall Limiter + 4x True-Peak safety + 2-pass exact LUFS convergence

use std::collections::VecDeque;
use std::f64::consts::PI;

use rayon::prelude::*;
use rustfft::{num_complex::Complex64, FftPlanner};

use super::analyzer::{measure_lufs, measure_true_peak_linear, true_peak_envelope_stereo};
use super::biquad::{filter_stereo_cascade, lr4_split_stereo, split_lr4_4bands, BiquadCoeffs};
use super::{
    gaussian_smooth_1d, interp_clamped, round_n, spectrum_freqs, DynamicsParams, ExciterParams,
    ImagerParams, MasteringParams, MatchEqParams, MaximizerParams, StereoAudio, BAND_NAMES, EPS,
};

/// Fast Overlap-Add FFT convolution for a mono channel with FIR kernel `h`.
fn oaconvolve_mono(signal: &[f64], h: &[f64]) -> Vec<f64> {
    let n = signal.len();
    let m = h.len();
    if n == 0 || m == 0 {
        return Vec::new();
    }
    let out_len = n + m - 1;
    let block_size = 4096usize.max(m);
    let n_fft = (block_size + m - 1).next_power_of_two();

    let mut planner = FftPlanner::<f64>::new();
    let fft_fwd = planner.plan_fft_forward(n_fft);
    let fft_inv = planner.plan_fft_inverse(n_fft);
    let inv_scale = 1.0 / (n_fft as f64);

    let mut h_fft = vec![Complex64::new(0.0, 0.0); n_fft];
    for (i, &v) in h.iter().enumerate() {
        h_fft[i] = Complex64::new(v, 0.0);
    }
    fft_fwd.process(&mut h_fft);

    let mut out = vec![0.0_f64; out_len];
    let mut buf = vec![Complex64::new(0.0, 0.0); n_fft];

    let mut pos = 0;
    while pos < n {
        let len = (n - pos).min(block_size);
        for i in 0..len {
            buf[i] = Complex64::new(signal[pos + i], 0.0);
        }
        for v in &mut buf[len..n_fft] {
            *v = Complex64::new(0.0, 0.0);
        }
        fft_fwd.process(&mut buf);
        for i in 0..n_fft {
            buf[i] *= h_fft[i];
        }
        fft_inv.process(&mut buf);

        let write_len = (len + m - 1).min(out_len - pos);
        for i in 0..write_len {
            out[pos + i] += buf[i].re * inv_scale;
        }
        pos += block_size;
    }

    out
}

/// Design a 2049-tap smooth minimum-phase (exact real cepstrum) or linear-phase Match EQ FIR.
fn build_match_eq_fir(sr: u32, cfg: &MatchEqParams, num_taps: usize) -> Vec<f64> {
    let freqs = spectrum_freqs();
    let n_spec = freqs.len();
    let mut eff_curve: Vec<f64> = (0..n_spec)
        .map(|i| cfg.curve_db.get(i).copied().unwrap_or(0.0) * cfg.amount)
        .collect();
    if cfg.smoothing > 0.05 {
        eff_curve = gaussian_smooth_1d(&eff_curve, cfg.smoothing);
    }

    let log_f: Vec<f64> = freqs.iter().map(|f| f.log2()).collect();
    let mut total_db = vec![0.0_f64; n_spec];
    for i in 0..n_spec {
        let lf = log_f[i];
        let low_w = 1.0 / (1.0 + ((lf - 120.0_f64.log2()) * 2.5).exp());
        let lm_w = (-0.5 * ((lf - 320.0_f64.log2()) / 0.85).powi(2)).exp();
        let hm_w = (-0.5 * ((lf - 1800.0_f64.log2()) / 0.90).powi(2)).exp();
        let hi_w = 1.0 / (1.0 + (-(lf - 4500.0_f64.log2()) * 2.5).exp());

        total_db[i] = (eff_curve[i]
            + cfg.low_trim_db * low_w
            + cfg.low_mid_trim_db * lm_w
            + cfg.high_mid_trim_db * hm_w
            + cfg.high_trim_db * hi_w)
            .clamp(-12.0, 12.0);
    }

    let n_fft = 4096usize;
    let half_fft = n_fft / 2;
    let sr_f = sr as f64;
    let mut mag_half = vec![1.0_f64; half_fft + 1];
    mag_half[0] = 1.0; // Unity at DC
    for k in 1..=half_fft {
        let f = (k as f64) * sr_f / (n_fft as f64);
        let db = interp_clamped(f.max(10.0).log2(), &log_f, &total_db);
        mag_half[k] = 10.0_f64.powf(db / 20.0);
    }

    let mut planner = FftPlanner::<f64>::new();
    let fft_fwd = planner.plan_fft_forward(n_fft);
    let fft_inv = planner.plan_fft_inverse(n_fft);
    let inv_scale = 1.0 / (n_fft as f64);

    if cfg.phase_mode == "linear" {
        let mut spec = vec![Complex64::new(0.0, 0.0); n_fft];
        for k in 0..=half_fft {
            spec[k] = Complex64::new(mag_half[k], 0.0);
            if k > 0 && k < half_fft {
                spec[n_fft - k] = Complex64::new(mag_half[k], 0.0);
            }
        }
        fft_inv.process(&mut spec);
        // Circular shift by half_fft to center impulse response, then window
        let half_taps = num_taps / 2;
        let mut h = vec![0.0_f64; num_taps];
        for i in 0..num_taps {
            let shifted_idx = (n_fft + i - half_taps) % n_fft;
            let win = 0.5 * (1.0 - (2.0 * PI * (i as f64) / ((num_taps - 1) as f64)).cos());
            h[i] = spec[shifted_idx].re * inv_scale * win;
        }
        return h;
    }

    // Exact Real-Cepstrum Minimum-Phase FIR Synthesis (zero pre-ringing, rock-solid)
    let mut log_spec = vec![Complex64::new(0.0, 0.0); n_fft];
    for k in 0..=half_fft {
        let lm = mag_half[k].max(1e-6).ln();
        log_spec[k] = Complex64::new(lm, 0.0);
        if k > 0 && k < half_fft {
            log_spec[n_fft - k] = Complex64::new(lm, 0.0);
        }
    }
    fft_inv.process(&mut log_spec);

    // Causal cepstral window: w[0]=1, w[1..N/2]=2, w[N/2]=1, w[N/2+1..]=0
    let mut cep = vec![Complex64::new(0.0, 0.0); n_fft];
    cep[0] = Complex64::new(log_spec[0].re * inv_scale, 0.0);
    for k in 1..half_fft {
        cep[k] = Complex64::new(2.0 * log_spec[k].re * inv_scale, 0.0);
    }
    cep[half_fft] = Complex64::new(log_spec[half_fft].re * inv_scale, 0.0);

    fft_fwd.process(&mut cep);
    for c in &mut cep {
        *c = c.exp();
    }
    fft_inv.process(&mut cep);

    let mut h_min: Vec<f64> = (0..num_taps).map(|i| cep[i].re * inv_scale).collect();
    let fade_len = (num_taps / 8).max(16);
    let fade_start = num_taps - fade_len;
    for i in 0..fade_len {
        let t = (i as f64) / ((fade_len - 1) as f64);
        h_min[fade_start + i] *= 0.5 * (1.0 + (PI * t).cos());
    }
    h_min
}

pub fn apply_match_eq(audio: &StereoAudio, cfg: &MatchEqParams) -> StereoAudio {
    if !cfg.enabled || audio.is_empty() {
        return audio.clone();
    }
    let n = audio.len();
    let mut out = audio.clone();

    // DC offset removal
    let mean_l = out.left.iter().sum::<f64>() / (n as f64);
    let mean_r = out.right.iter().sum::<f64>() / (n as f64);
    for i in 0..n {
        out.left[i] -= mean_l;
        out.right[i] -= mean_r;
    }

    // Subsonic high-pass filter
    if cfg.low_cut_hz >= 15.0 {
        let hp = BiquadCoeffs::butter2_hp(cfg.low_cut_hz.min(120.0), out.sr as f64);
        out = filter_stereo_cascade(&out, &[hp]);
    }

    let max_curve = cfg.curve_db.iter().map(|v| v.abs()).fold(0.0_f64, f64::max);
    let has_eq = (cfg.amount.abs() > 1e-4 && max_curve > 0.05)
        || cfg.low_trim_db.abs() > 0.05
        || cfg.low_mid_trim_db.abs() > 0.05
        || cfg.high_mid_trim_db.abs() > 0.05
        || cfg.high_trim_db.abs() > 0.05;

    if !has_eq {
        return out;
    }

    let num_taps = 2049usize;
    let h = build_match_eq_fir(out.sr, cfg, num_taps);
    let (conv_l, conv_r) = rayon::join(
        || oaconvolve_mono(&out.left, &h),
        || oaconvolve_mono(&out.right, &h),
    );

    let offset = if cfg.phase_mode == "linear" {
        (num_taps - 1) / 2
    } else {
        0
    };

    StereoAudio {
        left: conv_l[offset..offset + n].to_vec(),
        right: conv_r[offset..offset + n].to_vec(),
        sr: out.sr,
    }
}

/// Fast vectorized soft-knee stereo band compressor with automatic RMS makeup gain.
pub fn compress_band(band: &StereoAudio, drive: f64, punch: f64) -> StereoAudio {
    if drive <= 0.01 || band.is_empty() {
        return band.clone();
    }
    let n = band.len();
    let sr = band.sr as f64;

    let mut det_sq = vec![0.0_f64; n];
    let mut sum_sq = 0.0;
    for i in 0..n {
        let p = 0.5 * (band.left[i] * band.left[i] + band.right[i] * band.right[i]);
        det_sq[i] = p;
        sum_sq += p;
    }
    let rms_val = (sum_sq / (n as f64) + EPS).sqrt();
    let rms_db = 20.0 * rms_val.max(EPS).log10();

    let thresh_db = rms_db + (5.5 - 9.0 * drive);
    let ratio = 1.4 + 2.6 * drive;
    let knee_db = 6.0;
    let half_k = 0.5 * knee_db;
    let slope = 1.0 / ratio - 1.0;

    let tau_ms = 12.0 + 38.0 * punch;
    let alpha = (-1.0 / ((tau_ms / 1000.0) * sr).max(1.0)).exp();
    let one_m_a = 1.0 - alpha;

    let rel_alpha = (-1.0 / (0.085 * sr).max(1.0)).exp();
    let one_m_ra = 1.0 - rel_alpha;

    let mut env = 0.0_f64;
    let mut gr_smooth = 0.0_f64;
    let mut left = vec![0.0_f64; n];
    let mut right = vec![0.0_f64; n];
    let mut out_sq = 0.0_f64;

    for i in 0..n {
        env = one_m_a * det_sq[i] + alpha * env;
        let env_db = 10.0 * env.max(EPS).log10();
        let over = env_db - thresh_db;
        let gr_db = if over <= -half_k {
            0.0
        } else if over < half_k {
            (slope * (over + half_k).powi(2)) / (2.0 * knee_db)
        } else {
            slope * over
        };
        gr_smooth = (one_m_ra * gr_db + rel_alpha * gr_smooth).clamp(-9.0, 0.0);
        let g = 10.0_f64.powf(gr_smooth / 20.0);
        let l = band.left[i] * g;
        let r = band.right[i] * g;
        left[i] = l;
        right[i] = r;
        out_sq += 0.5 * (l * l + r * r);
    }

    let out_rms = (out_sq / (n as f64) + EPS).sqrt();
    let makeup = (rms_val / out_rms.max(EPS)).min(2.5);
    for i in 0..n {
        left[i] *= makeup;
        right[i] *= makeup;
    }

    StereoAudio {
        left,
        right,
        sr: band.sr,
    }
}

pub fn apply_multiband_dynamics(audio: &StereoAudio, cfg: &DynamicsParams) -> StereoAudio {
    let amount = cfg.amount.clamp(0.0, 1.0);
    if !cfg.enabled || amount <= 0.01 || audio.is_empty() {
        return audio.clone();
    }
    let punch = cfg.punch.clamp(0.0, 1.0);
    let bands = split_lr4_4bands(audio);

    let compressed_bands: Vec<StereoAudio> = bands
        .par_iter()
        .enumerate()
        .map(|(idx, b_sig)| {
            let d = cfg
                .band_drive
                .get(BAND_NAMES[idx])
                .copied()
                .unwrap_or(0.30)
                .clamp(0.0, 1.0);
            compress_band(b_sig, d, punch)
        })
        .collect();

    let n = audio.len();
    let dry = 1.0 - amount;
    let mut left = vec![0.0_f64; n];
    let mut right = vec![0.0_f64; n];
    for i in 0..n {
        let dl = bands[0].left[i] + bands[1].left[i] + bands[2].left[i] + bands[3].left[i];
        let dr = bands[0].right[i] + bands[1].right[i] + bands[2].right[i] + bands[3].right[i];
        let wl = compressed_bands[0].left[i]
            + compressed_bands[1].left[i]
            + compressed_bands[2].left[i]
            + compressed_bands[3].left[i];
        let wr = compressed_bands[0].right[i]
            + compressed_bands[1].right[i]
            + compressed_bands[2].right[i]
            + compressed_bands[3].right[i];
        left[i] = dry * dl + amount * wl;
        right[i] = dry * dr + amount * wr;
    }

    StereoAudio {
        left,
        right,
        sr: audio.sr,
    }
}

pub fn apply_stereo_imager(audio: &StereoAudio, cfg: &ImagerParams) -> StereoAudio {
    let amount = cfg.amount.clamp(0.0, 1.0);
    if !cfg.enabled || audio.is_empty() {
        return audio.clone();
    }
    let n = audio.len();
    let bands = split_lr4_4bands(audio);
    let mut left = vec![0.0_f64; n];
    let mut right = vec![0.0_f64; n];

    for (idx, b_sig) in bands.iter().enumerate() {
        let w_ctrl = cfg
            .band_width
            .get(BAND_NAMES[idx])
            .copied()
            .unwrap_or(0.0)
            .clamp(-1.0, 1.0)
            * amount;
        let side_gain = if w_ctrl >= 0.0 {
            1.0 + 0.80 * w_ctrl
        } else {
            (1.0 + w_ctrl).max(0.0)
        };
        let mid_gain = if side_gain > 1.0 {
            1.0 / (1.0 + 0.12 * (side_gain - 1.0)).sqrt()
        } else {
            1.0
        };

        for i in 0..n {
            let mid = 0.5 * (b_sig.left[i] + b_sig.right[i]) * mid_gain;
            let side = 0.5 * (b_sig.left[i] - b_sig.right[i]) * side_gain;
            left[i] += mid + side;
            right[i] += mid - side;
        }
    }

    let mut out = StereoAudio {
        left,
        right,
        sr: audio.sr,
    };

    // Dedicated Mono-Bass Maker below mono_bass_hz
    if cfg.mono_bass_hz >= 40.0 && amount > 0.01 {
        let fc = cfg.mono_bass_hz.min(250.0);
        let (sub, rest) = lr4_split_stereo(&out, fc);
        let side_scale = 1.0 - 0.85 * amount;
        for i in 0..n {
            let sub_mid = 0.5 * (sub.left[i] + sub.right[i]);
            let sub_side = 0.5 * (sub.left[i] - sub.right[i]) * side_scale;
            out.left[i] = (sub_mid + sub_side) + rest.left[i];
            out.right[i] = (sub_mid - sub_side) + rest.right[i];
        }
    }

    out
}

pub fn apply_exciter(audio: &StereoAudio, cfg: &ExciterParams) -> StereoAudio {
    let amount = cfg.amount.clamp(0.0, 1.0);
    if !cfg.enabled || amount <= 0.01 || audio.is_empty() {
        return audio.clone();
    }
    let n = audio.len();
    let split_hz = if cfg.mode == "crisp" { 2200.0 } else { 280.0 };
    let hp = BiquadCoeffs::butter2_hp(split_hz, audio.sr as f64);
    let band = filter_stereo_cascade(audio, &[hp]);

    let band_sq: f64 = (0..n)
        .map(|i| band.left[i] * band.left[i] + band.right[i] * band.right[i])
        .sum();
    let band_rms = (band_sq / ((2 * n) as f64) + EPS).sqrt();
    let norm_div = (band_rms * 3.0).max(1e-4);

    let shape = |src: &[f64]| -> Vec<f64> {
        let mut s = vec![0.0_f64; n];
        if cfg.mode == "tube" {
            let drive = 1.0 + 2.2 * amount;
            let mut mean = 0.0;
            for i in 0..n {
                let u = src[i] / norm_div;
                let y = (u * drive + 0.12 * u * u).tanh();
                s[i] = y;
                mean += y;
            }
            mean /= n as f64;
            for v in &mut s {
                *v -= mean;
            }
        } else {
            let drive = if cfg.mode == "crisp" {
                1.0 + 2.8 * amount
            } else {
                1.0 + 1.8 * amount
            };
            for i in 0..n {
                s[i] = ((src[i] / norm_div) * drive).tanh();
            }
        }
        s
    };

    let (sat_l, sat_r) = rayon::join(|| shape(&band.left), || shape(&band.right));
    let sat_sq: f64 = (0..n).map(|i| sat_l[i] * sat_l[i] + sat_r[i] * sat_r[i]).sum();
    let sat_rms = (sat_sq / ((2 * n) as f64) + EPS).sqrt();
    let match_gain = band_rms / sat_rms.max(EPS);
    let blend = 0.35 * amount;

    let mut left = vec![0.0_f64; n];
    let mut right = vec![0.0_f64; n];
    for i in 0..n {
        let harm_l = sat_l[i] * match_gain - band.left[i];
        let harm_r = sat_r[i] * match_gain - band.right[i];
        left[i] = audio.left[i] + blend * harm_l;
        right[i] = audio.right[i] + blend * harm_r;
    }

    StereoAudio {
        left,
        right,
        sr: audio.sr,
    }
}

/// O(N) centered sliding-window maximum filter using a monotonic deque.
fn sliding_max_centered(input: &[f64], half_win: usize) -> Vec<f64> {
    let n = input.len();
    if n == 0 {
        return Vec::new();
    }
    let mut out = vec![0.0_f64; n];
    let mut dq: VecDeque<usize> = VecDeque::with_capacity(half_win * 2 + 2);
    let mut pushed = 0usize;

    for i in 0..n {
        let r = (i + half_win).min(n - 1);
        while pushed <= r {
            let val = input[pushed];
            while let Some(&back) = dq.back() {
                if input[back] <= val {
                    dq.pop_back();
                } else {
                    break;
                }
            }
            dq.push_back(pushed);
            pushed += 1;
        }
        let l = i.saturating_sub(half_win);
        while let Some(&front) = dq.front() {
            if front < l {
                dq.pop_front();
            } else {
                break;
            }
        }
        out[i] = input[*dq.front().unwrap()];
    }
    out
}

/// O(N) centered boxcar moving average with edge-clamped padding.
/// Three cascaded passes form a C1-smooth quadratic B-spline kernel of compact support [-3r, +3r].
fn boxcar_smooth_1d(data: &[f64], half_win: usize) -> Vec<f64> {
    let n = data.len();
    if n == 0 || half_win == 0 {
        return data.to_vec();
    }
    let mut prefix = Vec::with_capacity(n + 1);
    prefix.push(0.0_f64);
    let mut acc = 0.0;
    for &v in data {
        acc += v;
        prefix.push(acc);
    }
    let inv_w = 1.0 / ((2 * half_win + 1) as f64);
    let first = data[0];
    let last = data[n - 1];
    let mut out = vec![0.0_f64; n];
    for i in 0..n {
        let lo = i.saturating_sub(half_win);
        let hi = (i + half_win).min(n - 1);
        let left_pad = half_win.saturating_sub(i);
        let right_pad = (i + half_win).saturating_sub(n - 1);
        let s = (prefix[hi + 1] - prefix[lo])
            + (left_pad as f64) * first
            + (right_pad as f64) * last;
        out[i] = s * inv_w;
    }
    out
}

/// Single click-free 4x true-peak lookahead brickwall limiting pass.
fn lookahead_limit_pass(
    audio: &StereoAudio,
    limit_ceil: f64,
    release_ms: f64,
    lookahead_ms: f64,
) -> StereoAudio {
    let n = audio.len();
    if n == 0 {
        return audio.clone();
    }
    let sr = audio.sr as f64;

    // 4x oversampled stereo true-peak envelope
    let tp_env = true_peak_envelope_stereo(audio, limit_ceil * 0.35);

    // Centered lookahead max window via O(N) monotonic deque
    let la_samples = ((lookahead_ms * 0.001 * sr).round() as usize).max(6);
    let peak_env = sliding_max_centered(&tp_env, la_samples);

    let needed: Vec<f64> = peak_env
        .iter()
        .map(|&p| (limit_ceil / p.max(EPS)).min(1.0))
        .collect();

    // Instant attack snap-down + smooth exponential release over release_ms
    let rel_alpha = (-1.0 / ((release_ms / 1000.0) * sr).max(1.0)).exp();
    let one_m_ra = 1.0 - rel_alpha;
    let mut g_state = 1.0_f64;
    let mut gain = vec![1.0_f64; n];
    for i in 0..n {
        if needed[i] < g_state {
            g_state = needed[i];
        } else {
            g_state = one_m_ra * needed[i] + rel_alpha * g_state;
        }
        gain[i] = g_state;
    }

    // 3-pass B-spline smoothing with total radius 3*r <= la_samples guarantees C1-smooth
    // zero-discontinuity gain modulation AND smooth_gain[t] * tp_env[t] <= limit_ceil everywhere.
    let r = (la_samples / 3).max(1);
    let s1 = boxcar_smooth_1d(&gain, r);
    let s2 = boxcar_smooth_1d(&s1, r);
    let smooth_gain = boxcar_smooth_1d(&s2, r);

    let mut left = vec![0.0_f64; n];
    let mut right = vec![0.0_f64; n];
    for i in 0..n {
        let g = smooth_gain[i];
        left[i] = audio.left[i] * g;
        right[i] = audio.right[i] * g;
    }

    StereoAudio {
        left,
        right,
        sr: audio.sr,
    }
}

fn lookahead_limit(
    audio: &StereoAudio,
    ceiling_lin: f64,
    release_ms: f64,
    soft_clip: f64,
) -> StereoAudio {
    let n = audio.len();
    if n == 0 {
        return audio.clone();
    }

    // 1. Primary 5ms 4x-true-peak lookahead brickwall limiter handles virtually all gain reduction
    //    transparently. When soft_clip > 0, allow a small controlled transient crest (+0..+1 dB)
    //    into the post-limiter soft-clipper so it gently rounds only peak tips without ever squaring.
    let limit_ceil = if soft_clip > 0.01 {
        ceiling_lin * (1.0 + 0.12 * soft_clip)
    } else {
        ceiling_lin
    };
    let mut limited = lookahead_limit_pass(audio, limit_ceil, release_ms, 5.0);

    // 2. Optional gentle post-limiter transient soft-clipper
    if soft_clip > 0.01 {
        let knee_start = ceiling_lin * (1.0 - 0.12 * soft_clip);
        let span = (ceiling_lin - knee_start).max(1e-6);
        let clip_fn = |x: f64| -> f64 {
            let a = x.abs();
            if a > knee_start {
                let shaped = knee_start + span * ((a - knee_start) / span).tanh();
                x.signum() * shaped
            } else {
                x
            }
        };
        for i in 0..n {
            limited.left[i] = clip_fn(limited.left[i]);
            limited.right[i] = clip_fn(limited.right[i]);
        }
    }

    // 3. 4x oversampled True-Peak brickwall safety guard (catches any inter-sample overshoot
    //    from soft-clip harmonics or rapid gain modulation without turning down the whole track)
    let max_tp = measure_true_peak_linear(&limited);
    if max_tp > ceiling_lin * 1.005 {
        limited = lookahead_limit_pass(&limited, ceiling_lin * 0.996, (release_ms * 0.5).max(20.0), 2.5);
    }
    let final_tp = measure_true_peak_linear(&limited);
    if final_tp > ceiling_lin {
        let trim = ceiling_lin / (final_tp + 1e-9);
        for i in 0..n {
            limited.left[i] *= trim;
            limited.right[i] *= trim;
        }
    }

    limited
}

pub fn apply_maximizer(audio: &StereoAudio, cfg: &MaximizerParams) -> (StereoAudio, f64) {
    let n = audio.len();
    if n == 0 {
        return (audio.clone(), 0.0);
    }

    if !cfg.enabled {
        let tp = measure_true_peak_linear(audio);
        let safe_ceil = 10.0_f64.powf(-0.5 / 20.0);
        if tp > safe_ceil {
            let s = safe_ceil / (tp + 1e-9);
            let mut out = audio.clone();
            for i in 0..n {
                out.left[i] *= s;
                out.right[i] *= s;
            }
            return (out, round_n(20.0 * s.log10(), 2));
        }
        return (audio.clone(), 0.0);
    }

    let target_lufs = cfg.target_lufs.clamp(-24.0, -5.0);
    let ceiling_dbtp = cfg.ceiling_dbtp.clamp(-6.0, -0.1);
    let release_ms = cfg.release_ms.clamp(15.0, 300.0);
    let soft_clip = cfg.soft_clip.clamp(0.0, 1.0);
    let ceiling_lin = 10.0_f64.powf(ceiling_dbtp / 20.0);

    let (cur_lufs, _, _) = measure_lufs(audio);
    if cur_lufs <= -68.0 {
        return (audio.clone(), 0.0);
    }

    let scale_audio = |src: &StereoAudio, db: f64| -> StereoAudio {
        let g = 10.0_f64.powf(db / 20.0);
        StereoAudio {
            left: src.left.iter().map(|&x| x * g).collect(),
            right: src.right.iter().map(|&x| x * g).collect(),
            sr: src.sr,
        }
    };

    // Pass 1
    let mut gain_db = (target_lufs - cur_lufs).clamp(-18.0, 24.0);
    let driven = scale_audio(audio, gain_db);
    let mut limited = lookahead_limit(&driven, ceiling_lin, release_ms, soft_clip);

    // Pass 2 & optional Pass 3: fine LUFS convergence trim
    for max_step in [6.0_f64, 3.0_f64] {
        let (out_lufs, _, _) = measure_lufs(&limited);
        let err = target_lufs - out_lufs;
        if err.abs() <= 0.25 {
            break;
        }
        let extra = (err * 1.15).clamp(-max_step, max_step);
        let next_gain = (gain_db + extra).clamp(-18.0, 24.0);
        if (next_gain - gain_db).abs() < 0.05 {
            break;
        }
        gain_db = next_gain;
        let driven_next = scale_audio(audio, gain_db);
        limited = lookahead_limit(&driven_next, ceiling_lin, release_ms, soft_clip);
    }

    (limited, round_n(gain_db, 2))
}

pub fn process_master(audio: &StereoAudio, params: &MasteringParams) -> (StereoAudio, f64) {
    let sig = apply_match_eq(audio, &params.match_eq);
    let sig = apply_multiband_dynamics(&sig, &params.dynamics);
    let sig = apply_stereo_imager(&sig, &params.imager);
    let sig = apply_exciter(&sig, &params.exciter);
    let (mut sig, max_gain_db) = apply_maximizer(&sig, &params.maximizer);
    sig.sanitize();
    (sig, max_gain_db)
}
