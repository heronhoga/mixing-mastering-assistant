//! Pure-Rust 4-Stem Separation (LR4 Bass + STFT Median-Filter HPSS Drums + M/S Vocal Mask),
//! Per-Stem Mixing Console (3-band EQ, Comp, Pan, Fader, Mute/Solo),
//! and Reference-Guided Stem Auto-Balancing (4x4 Ridge Regression Solver).

use std::collections::BTreeMap;
use std::f64::consts::PI;

use rayon::prelude::*;
use rustfft::{num_complex::Complex64, FftPlanner};

use super::analyzer::{analyze_audio, measure_true_peak_linear};
use super::biquad::{filter_stereo_cascade, lr4_split_stereo, split_lr4_4bands, BiquadCoeffs};
use super::processor::compress_band;
use super::{round_n, StemStrip, StereoAudio, TrackAnalysis, BAND_NAMES, EPS};

pub fn default_stem_strip(name: &str) -> StemStrip {
    StemStrip {
        name: name.to_string(),
        gain_db: 0.0,
        pan: 0.0,
        low_db: 0.0,
        mid_db: 0.0,
        high_db: 0.0,
        comp: 0.0,
        mute: false,
        solo: false,
    }
}

fn median_in_place(buf: &mut [f64]) -> f64 {
    let mid = buf.len() / 2;
    buf.select_nth_unstable_by(mid, |a, b| a.total_cmp(b));
    buf[mid]
}

/// Zero-dependency lossless-sum structural 4-stem separation (Vocals / Drums / Bass / Other).
pub fn split_stems_dsp(audio: &StereoAudio) -> BTreeMap<String, StereoAudio> {
    let n = audio.len();
    let sr = audio.sr;
    let nyq = 0.5 * (sr as f64);

    // 1. Bass (< 140 Hz) via LR4 lowpass, exact residual for upper
    let fc = 140.0_f64.min(nyq * 0.5);
    let (bass, _) = lr4_split_stereo(audio, fc);
    let upper = StereoAudio {
        left: (0..n).map(|i| audio.left[i] - bass.left[i]).collect(),
        right: (0..n).map(|i| audio.right[i] - bass.right[i]).collect(),
        sr,
    };

    // 2. STFT on upper (>140 Hz)
    let n_fft = 2048usize;
    let hop = 512usize;
    let n_bins = n_fft / 2 + 1;
    let pad_len = n.max(n_fft) + n_fft;
    let n_frames = (pad_len - n_fft) / hop + 1;

    // Periodic Hann window (COLA exact for hop = n_fft / 4)
    let win: Vec<f64> = (0..n_fft)
        .map(|i| 0.5 * (1.0 - (2.0 * PI * (i as f64) / (n_fft as f64)).cos()))
        .collect();

    let mut planner = FftPlanner::<f64>::new();
    let fft_fwd = planner.plan_fft_forward(n_fft);
    let fft_inv = planner.plan_fft_inverse(n_fft);

    let stft_channel = |ch: &[f64]| -> Vec<Vec<Complex64>> {
        (0..n_frames)
            .into_par_iter()
            .map(|fr| {
                let start = fr * hop;
                let mut buf = vec![Complex64::new(0.0, 0.0); n_fft];
                for k in 0..n_fft {
                    let idx = start + k;
                    let s = if idx < ch.len() { ch[idx] } else { 0.0 };
                    buf[k] = Complex64::new(s * win[k], 0.0);
                }
                fft_fwd.process(&mut buf);
                buf[..n_bins].to_vec()
            })
            .collect()
    };

    let (z_l, z_r) = rayon::join(|| stft_channel(&upper.left), || stft_channel(&upper.right));

    // Magnitude spectrogram (n_frames x n_bins)
    let mag: Vec<Vec<f64>> = (0..n_frames)
        .into_par_iter()
        .map(|fr| {
            (0..n_bins)
                .map(|b| 0.5 * (z_l[fr][b].norm() + z_r[fr][b].norm()))
                .collect()
        })
        .collect();

    // Median filter across time (radius 8 -> size 17) for Harmonic
    // Median filter across frequency (radius 8 -> size 17) for Percussive
    const RAD: isize = 8;
    let (h_med, p_med) = rayon::join(
        || -> Vec<Vec<f64>> {
            (0..n_frames)
                .into_par_iter()
                .map(|fr| {
                    let mut tmp = [0.0_f64; 17];
                    let mut row = vec![0.0_f64; n_bins];
                    for b in 0..n_bins {
                        for k in -RAD..=RAD {
                            let fi = (fr as isize + k).clamp(0, (n_frames - 1) as isize) as usize;
                            tmp[(k + RAD) as usize] = mag[fi][b];
                        }
                        row[b] = median_in_place(&mut tmp);
                    }
                    row
                })
                .collect()
        },
        || -> Vec<Vec<f64>> {
            (0..n_frames)
                .into_par_iter()
                .map(|fr| {
                    let mut tmp = [0.0_f64; 17];
                    let mut row = vec![0.0_f64; n_bins];
                    for b in 0..n_bins {
                        for k in -RAD..=RAD {
                            let bi = (b as isize + k).clamp(0, (n_bins - 1) as isize) as usize;
                            tmp[(k + RAD) as usize] = mag[fr][bi];
                        }
                        row[b] = median_in_place(&mut tmp);
                    }
                    row
                })
                .collect()
        },
    );

    // Frequency weighting for vocals (200 Hz .. 6500 Hz)
    let df = (sr as f64) / (n_fft as f64);
    let vocal_f_weight: Vec<f64> = (0..n_bins)
        .map(|b| {
            let f = (b as f64) * df;
            let lo = 1.0 / (1.0 + (-(f - 200.0) / 45.0).exp());
            let hi = 1.0 / (1.0 + ((f - 6500.0) / 900.0).exp());
            lo * hi
        })
        .collect();

    // Separate complex spectra for drums, vocals, other
    let mut z_drums_l = vec![vec![Complex64::new(0.0, 0.0); n_bins]; n_frames];
    let mut z_drums_r = vec![vec![Complex64::new(0.0, 0.0); n_bins]; n_frames];
    let mut z_voc_l = vec![vec![Complex64::new(0.0, 0.0); n_bins]; n_frames];
    let mut z_voc_r = vec![vec![Complex64::new(0.0, 0.0); n_bins]; n_frames];

    for fr in 0..n_frames {
        for b in 0..n_bins {
            let h2 = h_med[fr][b] * h_med[fr][b];
            let p2 = p_med[fr][b] * p_med[fr][b];
            let mask_p = p2 / (h2 + p2 + EPS);
            let mask_h = 1.0 - mask_p;

            let dl = z_l[fr][b] * mask_p;
            let dr = z_r[fr][b] * mask_p;
            z_drums_l[fr][b] = dl;
            z_drums_r[fr][b] = dr;

            let hl = z_l[fr][b] * mask_h;
            let hr = z_r[fr][b] * mask_h;

            let mid = (hl + hr) * 0.5;
            let side = (hl - hr) * 0.5;
            let mid_p = mid.norm_sqr();
            let side_p = side.norm_sqr();
            let center_ratio = mid_p / (mid_p + 1.8 * side_p + EPS);
            let v_mask = (center_ratio * vocal_f_weight[b]).clamp(0.0, 1.0);
            let voc = mid * v_mask;
            z_voc_l[fr][b] = voc;
            z_voc_r[fr][b] = voc;
        }
    }

    let istft_channel = |spec_frames: &[Vec<Complex64>]| -> Vec<f64> {
        let mut out = vec![0.0_f64; pad_len];
        let mut win_sum = vec![0.0_f64; pad_len];
        let inv_n = 1.0 / (n_fft as f64);
        let mut buf = vec![Complex64::new(0.0, 0.0); n_fft];

        for (fr, bins) in spec_frames.iter().enumerate() {
            for b in 0..n_bins {
                buf[b] = bins[b];
            }
            for b in 1..(n_bins - 1) {
                buf[n_fft - b] = bins[b].conj();
            }
            fft_inv.process(&mut buf);
            let start = fr * hop;
            for k in 0..n_fft {
                out[start + k] += buf[k].re * inv_n * win[k];
                win_sum[start + k] += win[k] * win[k];
            }
        }

        let mut trimmed = vec![0.0_f64; n];
        for i in 0..n {
            trimmed[i] = if win_sum[i] > 1e-8 {
                out[i] / win_sum[i]
            } else {
                0.0
            };
        }
        trimmed
    };

    let ((drums_l, drums_r), (voc_l, voc_r)) = rayon::join(
        || rayon::join(|| istft_channel(&z_drums_l), || istft_channel(&z_drums_r)),
        || rayon::join(|| istft_channel(&z_voc_l), || istft_channel(&z_voc_r)),
    );

    let drums = StereoAudio {
        left: drums_l,
        right: drums_r,
        sr,
    };
    let vocals = StereoAudio {
        left: voc_l,
        right: voc_r,
        sr,
    };

    // Exact residual into `other` guarantees vocals + drums + bass + other == original!
    let other = StereoAudio {
        left: (0..n)
            .map(|i| audio.left[i] - bass.left[i] - drums.left[i] - vocals.left[i])
            .collect(),
        right: (0..n)
            .map(|i| audio.right[i] - bass.right[i] - drums.right[i] - vocals.right[i])
            .collect(),
        sr,
    };

    let mut map = BTreeMap::new();
    map.insert("vocals".to_string(), vocals);
    map.insert("drums".to_string(), drums);
    map.insert("bass".to_string(), bass);
    map.insert("other".to_string(), other);
    map
}

fn apply_3band_eq(audio: &StereoAudio, low_db: f64, mid_db: f64, high_db: f64) -> StereoAudio {
    if low_db.abs() < 0.05 && mid_db.abs() < 0.05 && high_db.abs() < 0.05 {
        return audio.clone();
    }
    let sr = audio.sr as f64;
    let nyq = 0.5 * sr;
    let f_lo = 180.0_f64.min(nyq * 0.4);
    let f_hi = 3500.0_f64.min(nyq * 0.85);
    let (low_raw, upper) = lr4_split_stereo(audio, f_lo);
    let ap_hi = [BiquadCoeffs::allpass2(f_hi, sr)];
    let (low, (mid, high)) = rayon::join(
        || filter_stereo_cascade(&low_raw, &ap_hi),
        || lr4_split_stereo(&upper, f_hi),
    );

    let g_lo = 10.0_f64.powf(low_db.clamp(-12.0, 12.0) / 20.0);
    let g_mi = 10.0_f64.powf(mid_db.clamp(-12.0, 12.0) / 20.0);
    let g_hi = 10.0_f64.powf(high_db.clamp(-12.0, 12.0) / 20.0);

    let n = audio.len();
    StereoAudio {
        left: (0..n)
            .map(|i| low.left[i] * g_lo + mid.left[i] * g_mi + high.left[i] * g_hi)
            .collect(),
        right: (0..n)
            .map(|i| low.right[i] * g_lo + mid.right[i] * g_mi + high.right[i] * g_hi)
            .collect(),
        sr: audio.sr,
    }
}

pub fn mix_stems(
    stems: &BTreeMap<String, StereoAudio>,
    sr: u32,
    strips: &BTreeMap<String, StemStrip>,
) -> Result<StereoAudio, String> {
    if stems.is_empty() {
        return Err("No stems loaded to mix.".to_string());
    }
    let max_len = stems.values().map(|s| s.len()).max().unwrap_or(0);
    let any_solo = stems
        .keys()
        .any(|k| strips.get(k).map(|s| s.solo).unwrap_or(false));

    let mut mix = StereoAudio::zeros(max_len, sr);
    for (name, raw) in stems {
        let cfg = strips
            .get(name)
            .cloned()
            .unwrap_or_else(|| default_stem_strip(name));
        if cfg.mute || (any_solo && !cfg.solo) {
            continue;
        }

        let mut sig = apply_3band_eq(raw, cfg.low_db, cfg.mid_db, cfg.high_db);
        let comp = cfg.comp.clamp(0.0, 1.0);
        if comp > 0.01 {
            sig = compress_band(&sig, comp * 0.75, 0.55);
        }

        let pan = cfg.pan.clamp(-1.0, 1.0);
        let angle = (pan + 1.0) * (PI / 4.0);
        let gain_l = angle.cos() * std::f64::consts::SQRT_2;
        let gain_r = angle.sin() * std::f64::consts::SQRT_2;
        let fader = 10.0_f64.powf(cfg.gain_db.clamp(-36.0, 12.0) / 20.0);

        let n = sig.len().min(max_len);
        for i in 0..n {
            mix.left[i] += sig.left[i] * gain_l * fader;
            mix.right[i] += sig.right[i] * gain_r * fader;
        }
    }

    // Mix-bus headroom guard: prevent summed stems from clipping above -1.0 dBTP
    let max_tp = measure_true_peak_linear(&mix);
    let bus_ceil = 10.0_f64.powf(-1.0 / 20.0);
    if max_tp > bus_ceil {
        let trim = bus_ceil / (max_tp + 1e-9);
        for i in 0..max_len {
            mix.left[i] *= trim;
            mix.right[i] *= trim;
        }
    }

    Ok(mix)
}

/// Solve small dense linear system Ax = b via Gaussian elimination with partial pivoting.
fn solve_linear(mut a: Vec<Vec<f64>>, mut b: Vec<f64>) -> Vec<f64> {
    let n = b.len();
    for i in 0..n {
        let mut pivot = i;
        let mut max_v = a[i][i].abs();
        for r in (i + 1)..n {
            if a[r][i].abs() > max_v {
                max_v = a[r][i].abs();
                pivot = r;
            }
        }
        a.swap(i, pivot);
        b.swap(i, pivot);
        let diag = a[i][i];
        if diag.abs() < 1e-12 {
            continue;
        }
        for r in (i + 1)..n {
            let factor = a[r][i] / diag;
            for c in i..n {
                a[r][c] -= factor * a[i][c];
            }
            b[r] -= factor * b[i];
        }
    }
    let mut x = vec![0.0_f64; n];
    for i in (0..n).rev() {
        let mut s = b[i];
        for c in (i + 1)..n {
            s -= a[i][c] * x[c];
        }
        x[i] = if a[i][i].abs() > 1e-12 { s / a[i][i] } else { 0.0 };
    }
    x
}

pub fn auto_balance_stems_to_reference(
    stems: &BTreeMap<String, StereoAudio>,
    sr: u32,
    ref_analysis: &TrackAnalysis,
) -> Result<(BTreeMap<String, StemStrip>, Vec<String>), String> {
    let mut strips: BTreeMap<String, StemStrip> = stems
        .keys()
        .map(|k| (k.clone(), default_stem_strip(k)))
        .collect();
    let cur_mix = mix_stems(stems, sr, &strips)?;
    let cur_analysis = analyze_audio(&cur_mix, false);

    let band_deltas: [f64; 4] = std::array::from_fn(|i| {
        let b = BAND_NAMES[i];
        let r_rel = ref_analysis.bands.get(b).map(|m| m.relative_db).unwrap_or(0.0);
        let c_rel = cur_analysis.bands.get(b).map(|m| m.relative_db).unwrap_or(0.0);
        r_rel - c_rel
    });

    let stem_keys: Vec<String> = stems.keys().cloned().collect();
    let m_stems = stem_keys.len();

    // Energy matrix M[band][stem]
    let mut mat = vec![vec![0.0_f64; m_stems]; 4];
    for (j, name) in stem_keys.iter().enumerate() {
        let bands = split_lr4_4bands(&stems[name]);
        for i in 0..4 {
            let b_sig = &bands[i];
            let bn = (2 * b_sig.len().max(1)) as f64;
            let sq: f64 = b_sig
                .left
                .iter()
                .zip(b_sig.right.iter())
                .map(|(l, r)| l * l + r * r)
                .sum();
            mat[i][j] = sq / bn + EPS;
        }
    }

    // Normalize rows -> fractional contribution W[band][stem]
    let mut w = vec![vec![0.0_f64; m_stems]; 4];
    for i in 0..4 {
        let rsum: f64 = mat[i].iter().sum::<f64>() + EPS;
        for j in 0..m_stems {
            w[i][j] = mat[i][j] / rsum;
        }
    }

    // Ridge regression: (W^T W + lam I) x = W^T band_deltas
    let lam = 0.35;
    let mut ata = vec![vec![0.0_f64; m_stems]; m_stems];
    let mut atb = vec![0.0_f64; m_stems];
    for j in 0..m_stems {
        for k in 0..m_stems {
            let mut s = 0.0;
            for i in 0..4 {
                s += w[i][j] * w[i][k];
            }
            ata[j][k] = s + if j == k { lam } else { 0.0 };
        }
        let mut sb = 0.0;
        for i in 0..4 {
            sb += w[i][j] * band_deltas[i];
        }
        atb[j] = sb;
    }

    let raw_gains = solve_linear(ata, atb);
    let mean_g = raw_gains.iter().sum::<f64>() / (m_stems.max(1) as f64);

    let mut notes = Vec::new();
    for (name, &g) in stem_keys.iter().zip(raw_gains.iter()) {
        let g_round = round_n((g - mean_g).clamp(-4.5, 4.5), 1);
        if let Some(strip) = strips.get_mut(name) {
            strip.gain_db = g_round;
        }
        if g_round.abs() >= 0.4 {
            let verb = if g_round > 0.0 { "Boosted" } else { "Trimmed" };
            let cap = format!("{}{}", &name[..1].to_uppercase(), &name[1..]);
            notes.push(format!(
                "{verb} {cap} by {g_round:+.1} dB toward reference tonal balance."
            ));
        }
    }

    if notes.is_empty() {
        notes.push("Stem levels are already well-balanced against the reference track.".into());
    }

    Ok((strips, notes))
}
