//! Pure-Rust Pro-Audio Analysis Engine:
//! - ITU-R BS.1770-4 Integrated LUFS, Short-Term Max LUFS, Loudness Range (LRA)
//! - 4x Oversampled Polyphase Sinc True Peak (dBTP)
//! - 64-Band Pink-Weighted Tonal Balance Spectrum (rustfft)
//! - 4-Band Dynamic Crest, Mid/Side Stereo Width & Phase Correlation
//! - Waveform Peak Envelope

use std::collections::BTreeMap;
use std::f64::consts::PI;

use rayon::prelude::*;
use rustfft::{num_complex::Complex64, FftPlanner};

use super::biquad::{filter_stereo_cascade, split_lr4_4bands, BiquadCoeffs};
use super::{
    gaussian_smooth_1d, round_n, spectrum_freqs, BandMetrics, SpectrumData, StereoAudio,
    TrackAnalysis, BAND_LABELS, BAND_NAMES, EPS,
};

fn percentile(vals: &mut [f64], p: f64) -> f64 {
    if vals.is_empty() {
        return 0.0;
    }
    vals.sort_by(|a, b| a.total_cmp(b));
    let idx = (p.clamp(0.0, 100.0) / 100.0) * ((vals.len() - 1) as f64);
    let lo = idx.floor() as usize;
    let hi = idx.ceil() as usize;
    let frac = idx - (lo as f64);
    vals[lo] * (1.0 - frac) + vals[hi] * frac
}

/// Exact ITU-R BS.1770-4 Integrated LUFS, Short-Term Max LUFS, and LRA.
pub fn measure_lufs(audio: &StereoAudio) -> (f64, f64, f64) {
    let n = audio.len();
    let sr = audio.sr as f64;
    if n < (0.1 * sr) as usize || n == 0 {
        let mean_sq = (audio.left.iter().map(|x| x * x).sum::<f64>()
            + audio.right.iter().map(|x| x * x).sum::<f64>())
            / ((2 * n.max(1)) as f64);
        let est = (20.0 * mean_sq.sqrt().max(EPS).log10() - 0.691).max(-70.0);
        return (round_n(est, 2), round_n(est, 2), 0.0);
    }

    let stages = BiquadCoeffs::k_weighting_pair(sr);
    let weighted = filter_stereo_cascade(audio, &stages);

    let mut csum = Vec::with_capacity(n + 1);
    csum.push(0.0_f64);
    let mut acc = 0.0_f64;
    for i in 0..n {
        acc += weighted.left[i] * weighted.left[i] + weighted.right[i] * weighted.right[i];
        csum.push(acc);
    }

    let block_len = ((0.4 * sr).round() as usize).max(1);
    let hop_len = ((0.1 * sr).round() as usize).max(1);

    if n < block_len {
        let mean_p = acc / (n as f64);
        let lufs = (-0.691 + 10.0 * mean_p.max(EPS).log10()).max(-70.0);
        return (round_n(lufs, 2), round_n(lufs, 2), 0.0);
    }

    let mut block_power = Vec::new();
    let mut block_lufs = Vec::new();
    let mut start = 0;
    while start + block_len <= n {
        let p = (csum[start + block_len] - csum[start]) / (block_len as f64);
        let l = -0.691 + 10.0 * p.max(EPS).log10();
        block_power.push(p);
        block_lufs.push(l);
        start += hop_len;
    }

    // Absolute gate (-70 LUFS)
    let mut abs_sum = 0.0;
    let mut abs_cnt = 0usize;
    for (&p, &l) in block_power.iter().zip(block_lufs.iter()) {
        if l > -70.0 {
            abs_sum += p;
            abs_cnt += 1;
        }
    }
    if abs_cnt == 0 {
        return (-70.0, -70.0, 0.0);
    }
    let ungated_lufs = -0.691 + 10.0 * (abs_sum / (abs_cnt as f64)).max(EPS).log10();

    // Relative gate (-10 LU)
    let rel_thresh = ungated_lufs - 10.0;
    let mut rel_sum = 0.0;
    let mut rel_cnt = 0usize;
    for (&p, &l) in block_power.iter().zip(block_lufs.iter()) {
        if l > -70.0 && l > rel_thresh {
            rel_sum += p;
            rel_cnt += 1;
        }
    }
    let integrated = if rel_cnt > 0 {
        -0.691 + 10.0 * (rel_sum / (rel_cnt as f64)).max(EPS).log10()
    } else {
        ungated_lufs
    };

    // Short-term 3s blocks for Max Short-Term & LRA (EBU Tech 3342)
    let st_len = ((3.0 * sr).round() as usize).max(1);
    let (st_max, lra) = if n >= st_len {
        let mut st_power = Vec::new();
        let mut st_lufs = Vec::new();
        let mut s = 0;
        let mut max_v = -120.0_f64;
        let mut st_abs_sum = 0.0;
        let mut st_abs_cnt = 0usize;
        while s + st_len <= n {
            let p = (csum[s + st_len] - csum[s]) / (st_len as f64);
            let l = -0.691 + 10.0 * p.max(EPS).log10();
            if l > max_v {
                max_v = l;
            }
            if l > -70.0 {
                st_abs_sum += p;
                st_abs_cnt += 1;
            }
            st_power.push(p);
            st_lufs.push(l);
            s += hop_len;
        }
        let lra_val = if st_abs_cnt > 0 {
            let st_mean = -0.691 + 10.0 * (st_abs_sum / (st_abs_cnt as f64)).max(EPS).log10();
            let mut valid: Vec<f64> = st_lufs
                .into_iter()
                .filter(|&l| l > -70.0 && l > st_mean - 20.0)
                .collect();
            if valid.len() >= 2 {
                (percentile(&mut valid, 95.0) - percentile(&mut valid, 10.0)).max(0.0)
            } else {
                0.0
            }
        } else {
            0.0
        };
        (max_v, lra_val)
    } else {
        (integrated, 0.0)
    };

    (round_n(integrated, 2), round_n(st_max, 2), round_n(lra, 2))
}

const TP_HALF: isize = 6;
const TP_TAPS: usize = (TP_HALF * 2) as usize;

fn build_true_peak_phases() -> [[f64; TP_TAPS]; 3] {
    let build_phase = |frac: f64| -> [f64; TP_TAPS] {
        let mut h = [0.0_f64; TP_TAPS];
        let mut sum = 0.0;
        for idx in 0..TP_TAPS {
            let k = (idx as isize) - TP_HALF + 1;
            let t = (k as f64) - frac;
            let sinc = if t.abs() < 1e-9 {
                1.0
            } else {
                (PI * t).sin() / (PI * t)
            };
            let u = (t + (TP_HALF as f64)) / ((2 * TP_HALF) as f64);
            let win = 0.42 - 0.5 * (2.0 * PI * u).cos() + 0.08 * (4.0 * PI * u).cos();
            h[idx] = sinc * win;
            sum += h[idx];
        }
        for v in &mut h {
            *v /= sum;
        }
        h
    };
    [build_phase(0.25), build_phase(0.50), build_phase(0.75)]
}

/// Per-sample 4x oversampled polyphase windowed-sinc stereo true-peak envelope.
/// Evaluates inter-sample interpolation whenever either channel exceeds `interp_thresh`.
pub fn true_peak_envelope_stereo(audio: &StereoAudio, interp_thresh: f64) -> Vec<f64> {
    let n = audio.len();
    if n == 0 {
        return Vec::new();
    }
    let phases = build_true_peak_phases();
    let half = TP_HALF as usize;
    let left = &audio.left[..n];
    let right = &audio.right[..n];

    let mut env = vec![0.0_f64; n];
    env.par_chunks_mut(16384)
        .enumerate()
        .for_each(|(chunk_idx, out_chunk)| {
            let base = chunk_idx * 16384;
            for (j, slot) in out_chunk.iter_mut().enumerate() {
                let i = base + j;
                let al = left[i].abs();
                let ar = right[i].abs();
                let mut pk = al.max(ar);
                if i >= half && i + half < n {
                    if al > interp_thresh {
                        for ph in &phases {
                            let mut acc = 0.0;
                            for (t_idx, &coef) in ph.iter().enumerate() {
                                let si = (i as isize) + (t_idx as isize) - TP_HALF + 1;
                                acc += left[si as usize] * coef;
                            }
                            pk = pk.max(acc.abs());
                        }
                    }
                    if ar > interp_thresh {
                        for ph in &phases {
                            let mut acc = 0.0;
                            for (t_idx, &coef) in ph.iter().enumerate() {
                                let si = (i as isize) + (t_idx as isize) - TP_HALF + 1;
                                acc += right[si as usize] * coef;
                            }
                            pk = pk.max(acc.abs());
                        }
                    }
                }
                *slot = pk;
            }
        });
    env
}

/// 4x oversampled polyphase windowed-sinc peak detector (linear peak).
pub fn measure_true_peak_linear(audio: &StereoAudio) -> f64 {
    let n = audio.len();
    if n == 0 {
        return 0.0;
    }

    let phases = build_true_peak_phases();

    let peak_channel = |ch: &[f64]| -> f64 {
        let len = ch.len();
        ch.par_chunks(16384)
            .enumerate()
            .map(|(chunk_idx, chunk)| {
                let base = chunk_idx * 16384;
                let mut local_max = 0.0_f64;
                for (j, &s) in chunk.iter().enumerate() {
                    let a = s.abs();
                    if a > local_max {
                        local_max = a;
                    }
                    let i = base + j;
                    if i >= (TP_HALF as usize) && i + (TP_HALF as usize) < len {
                        // Only evaluate expensive 4x interpolation when near existing peak or loud sample
                        if a > local_max * 0.45 || a > 0.25 {
                            for ph in &phases {
                                let mut acc = 0.0;
                                for (t_idx, &coef) in ph.iter().enumerate() {
                                    let si = (i as isize) + (t_idx as isize) - TP_HALF + 1;
                                    acc += ch[si as usize] * coef;
                                }
                                let pa = acc.abs();
                                if pa > local_max {
                                    local_max = pa;
                                }
                            }
                        }
                    }
                }
                local_max
            })
            .reduce(|| 0.0_f64, f64::max)
    };

    let (pk_l, pk_r) = rayon::join(|| peak_channel(&audio.left), || peak_channel(&audio.right));
    pk_l.max(pk_r)
}

pub fn measure_true_peak_db(audio: &StereoAudio) -> f64 {
    let pk = measure_true_peak_linear(audio);
    round_n(20.0 * pk.max(EPS).log10(), 2)
}

/// Compute 64-band log-spaced pink-weighted tonal spectrum on active frames via rustfft.
pub fn compute_tonal_spectrum(audio: &StereoAudio) -> SpectrumData {
    let n = audio.len();
    let sr = audio.sr as f64;
    let n_fft = 8192usize;
    let hop = 2048usize;

    let mut mono = vec![0.0_f64; n.max(n_fft)];
    for i in 0..n {
        mono[i] = 0.5 * (audio.left[i] + audio.right[i]);
    }

    let window: Vec<f64> = (0..n_fft)
        .map(|i| 0.5 * (1.0 - (2.0 * PI * (i as f64) / ((n_fft - 1) as f64)).cos()))
        .collect();

    let mut planner = FftPlanner::<f64>::new();
    let fft = planner.plan_fft_forward(n_fft);
    let n_bins = n_fft / 2 + 1;

    let starts: Vec<usize> = (0..=mono.len().saturating_sub(n_fft)).step_by(hop).collect();

    // Parallel STFT power spectrum per frame
    let frames: Vec<(f64, Vec<f64>)> = starts
        .par_iter()
        .map(|&s| {
            let mut buf: Vec<Complex64> = (0..n_fft)
                .map(|k| Complex64::new(mono[s + k] * window[k], 0.0))
                .collect();
            fft.process(&mut buf);
            let mut pow = vec![0.0_f64; n_bins];
            let mut sum_e = 0.0;
            for b in 0..n_bins {
                let p = buf[b].norm_sqr();
                pow[b] = p;
                sum_e += p;
            }
            (sum_e / (n_bins as f64), pow)
        })
        .collect();

    let mut avg_power = vec![0.0_f64; n_bins];
    if !frames.is_empty() {
        let mut energies: Vec<f64> = frames.iter().map(|(e, _)| *e).collect();
        let ref_e = percentile(&mut energies, 95.0);
        let thresh = ref_e * 10.0_f64.powf(-3.5);

        let mut active_cnt = 0usize;
        for (e, pow) in &frames {
            if *e >= thresh {
                for b in 0..n_bins {
                    avg_power[b] += pow[b];
                }
                active_cnt += 1;
            }
        }
        if active_cnt == 0 {
            for (_, pow) in &frames {
                for b in 0..n_bins {
                    avg_power[b] += pow[b];
                }
            }
            active_cnt = frames.len();
        }
        let inv = 1.0 / (active_cnt.max(1) as f64);
        for v in &mut avg_power {
            *v *= inv;
        }
    }

    let spec_freqs = spectrum_freqs();
    let log_centers: Vec<f64> = spec_freqs.iter().map(|f| f.log2()).collect();
    let half_step = 0.5 * (log_centers[1] - log_centers[0]);
    let nyq = 0.5 * sr;
    let df = sr / (n_fft as f64);

    let mut band_db = vec![0.0_f64; spec_freqs.len()];
    for (idx, &fc) in spec_freqs.iter().enumerate() {
        if fc >= nyq * 0.98 {
            band_db[idx] = band_db[idx.saturating_sub(1)];
            continue;
        }
        let f_lo = (2.0_f64.powf(log_centers[idx] - half_step * 1.35)).max(10.0);
        let f_hi = (2.0_f64.powf(log_centers[idx] + half_step * 1.35)).min(nyq);
        let b_lo = ((f_lo / df).ceil() as usize).clamp(1, n_bins - 1);
        let b_hi = ((f_hi / df).floor() as usize).clamp(b_lo, n_bins - 1);

        let val = if b_hi >= b_lo {
            let sum: f64 = avg_power[b_lo..=b_hi].iter().sum();
            sum / ((b_hi - b_lo + 1) as f64)
        } else {
            let nearest = ((fc / df).round() as usize).clamp(0, n_bins - 1);
            avg_power[nearest]
        };

        // Pink-noise slope compensation (+3 dB/octave)
        band_db[idx] = 10.0 * val.max(EPS).log10() + 3.0 * (fc / 1000.0).log2();
    }

    let smoothed_abs = gaussian_smooth_1d(&band_db, 1.0);
    let mut core_sum = 0.0;
    let mut core_cnt = 0usize;
    for (i, &f) in spec_freqs.iter().enumerate() {
        if (60.0..=12000.0).contains(&f) {
            core_sum += smoothed_abs[i];
            core_cnt += 1;
        }
    }
    let core_mean = core_sum / (core_cnt.max(1) as f64);

    SpectrumData {
        freqs_hz: spec_freqs.iter().map(|&f| round_n(f, 1)).collect(),
        relative_db: smoothed_abs.iter().map(|&v| round_n(v - core_mean, 2)).collect(),
        absolute_db: Some(smoothed_abs.iter().map(|&v| round_n(v, 2)).collect()),
    }
}

pub fn compute_waveform_peaks(audio: &StereoAudio, num_points: usize) -> Vec<f64> {
    let n = audio.len();
    if n == 0 {
        return vec![0.0; num_points];
    }
    if n <= num_points {
        return (0..n)
            .map(|i| round_n(audio.left[i].abs().max(audio.right[i].abs()).min(1.0), 4))
            .collect();
    }
    let block = n / num_points;
    (0..num_points)
        .map(|p| {
            let start = p * block;
            let end = ((p + 1) * block).min(n);
            let mut mx = 0.0_f64;
            for i in start..end {
                let v = audio.left[i].abs().max(audio.right[i].abs());
                if v > mx {
                    mx = v;
                }
            }
            round_n(mx.min(1.0), 4)
        })
        .collect()
}

pub fn stereo_metrics(audio: &StereoAudio) -> (f64, f64) {
    let n = audio.len().max(1);
    let mut mid_sq = 0.0;
    let mut side_sq = 0.0;
    let mut l_sq = 0.0;
    let mut r_sq = 0.0;
    let mut lr = 0.0;

    for i in 0..audio.len() {
        let l = audio.left[i];
        let r = audio.right[i];
        let m = 0.5 * (l + r);
        let s = 0.5 * (l - r);
        mid_sq += m * m;
        side_sq += s * s;
        l_sq += l * l;
        r_sq += r * r;
        lr += l * r;
    }

    let mid_rms = (mid_sq / (n as f64) + EPS).sqrt();
    let side_rms = (side_sq / (n as f64) + EPS).sqrt();
    let width = side_rms / (mid_rms + side_rms + EPS);
    let corr = (lr / ((l_sq * r_sq).sqrt() + EPS)).clamp(-1.0, 1.0);
    (round_n(width, 3), round_n(corr, 3))
}

pub fn analyze_audio(audio: &StereoAudio, include_waveform: bool) -> TrackAnalysis {
    let n = audio.len();
    let duration = round_n((n as f64) / (audio.sr.max(1) as f64), 3);

    // Run independent heavy analyses in parallel across CPU cores
    let (((integrated_lufs, st_max_lufs, lra), true_peak_db), (spectrum, bands_audio)) = rayon::join(
        || rayon::join(|| measure_lufs(audio), || measure_true_peak_db(audio)),
        || rayon::join(|| compute_tonal_spectrum(audio), || split_lr4_4bands(audio)),
    );

    let mut sample_peak = 0.0_f64;
    let mut sum_sq = 0.0_f64;
    for i in 0..n {
        let l = audio.left[i];
        let r = audio.right[i];
        sample_peak = sample_peak.max(l.abs()).max(r.abs());
        sum_sq += l * l + r * r;
    }
    let sample_peak_db = round_n(20.0 * sample_peak.max(EPS).log10(), 2);
    let rms = (sum_sq / ((2 * n.max(1)) as f64) + EPS).sqrt();
    let rms_db = round_n(20.0 * rms.max(EPS).log10(), 2);
    let crest_factor_db = round_n((sample_peak_db - rms_db).max(0.0), 2);
    let (overall_width, overall_corr) = stereo_metrics(audio);

    let band_stats: Vec<(f64, f64, f64, f64, f64)> = bands_audio
        .par_iter()
        .map(|b_sig| {
            let bn = b_sig.len().max(1);
            let mut b_sq = 0.0;
            // Subsample for fast 99.9th percentile peak estimation if very long
            let step = (bn / 120_000).max(1);
            let mut mags = Vec::with_capacity((bn / step) * 2 + 4);
            for i in 0..b_sig.len() {
                let l = b_sig.left[i];
                let r = b_sig.right[i];
                b_sq += l * l + r * r;
                if i % step == 0 {
                    mags.push(l.abs());
                    mags.push(r.abs());
                }
            }
            let b_rms = (b_sq / ((2 * bn) as f64) + EPS).sqrt();
            let b_rms_db = 20.0 * b_rms.max(EPS).log10();
            let b_pk = percentile(&mut mags, 99.9);
            let b_pk_db = 20.0 * b_pk.max(EPS).log10();
            let b_crest = (b_pk_db - b_rms_db).max(0.0);
            let (bw, bc) = stereo_metrics(b_sig);
            (b_rms_db, b_pk_db, b_crest, bw, bc)
        })
        .collect();

    let mean_b_rms = band_stats.iter().map(|s| s.0).sum::<f64>() / 4.0;
    let mut bands = BTreeMap::new();
    for (idx, &name) in BAND_NAMES.iter().enumerate() {
        let (b_rms_db, b_pk_db, b_crest, bw, bc) = band_stats[idx];
        bands.insert(
            name.to_string(),
            BandMetrics {
                label: Some(BAND_LABELS[idx].to_string()),
                rms_db: Some(round_n(b_rms_db, 2)),
                peak_db: Some(round_n(b_pk_db, 2)),
                crest_db: round_n(b_crest, 2),
                stereo_width: bw,
                phase_correlation: bc,
                relative_db: round_n(b_rms_db - mean_b_rms, 2),
            },
        );
    }

    TrackAnalysis {
        sample_rate: Some(audio.sr),
        duration_sec: Some(duration),
        integrated_lufs,
        short_term_max_lufs: Some(st_max_lufs),
        loudness_range_lra: Some(lra),
        true_peak_dbtp: Some(true_peak_db),
        sample_peak_dbfs: Some(sample_peak_db),
        rms_dbfs: Some(rms_db),
        crest_factor_db,
        stereo_width: overall_width,
        phase_correlation: overall_corr,
        spectrum,
        bands,
        waveform: if include_waveform {
            Some(compute_waveform_peaks(audio, 480))
        } else {
            None
        },
    }
}
