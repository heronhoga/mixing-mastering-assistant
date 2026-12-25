//! Unit and integration tests for the pure-Rust AuraMaster DSP engine.

use std::f64::consts::PI;

use super::analyzer::{analyze_audio, measure_lufs, measure_true_peak_db};
use super::assistant::{compute_assistant_settings, find_preset};
use super::audio_io::{load_audio, save_audio};
use super::biquad::split_lr4_4bands;
use super::processor::{apply_maximizer, process_master};
use super::stems::{auto_balance_stems_to_reference, default_stem_strip, mix_stems, split_stems_dsp};
use super::{MaximizerParams, StereoAudio};

fn make_musical_test_track(
    sr: u32,
    duration: f64,
    bass_gain: f64,
    mid_gain: f64,
    high_gain: f64,
    stereo_spread: f64,
    seed: u64,
) -> StereoAudio {
    let n = (sr as f64 * duration) as usize;
    let sr_f = sr as f64;
    let mut left = vec![0.0_f64; n];
    let mut right = vec![0.0_f64; n];

    let mut state = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
    let mut next_noise = || -> f64 {
        state = state.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        ((state >> 11) as f64) * (2.0 / ((1u64 << 53) as f64)) - 1.0
    };

    for i in 0..n {
        let t = (i as f64) / sr_f;
        let bass = bass_gain
            * (0.7 * (2.0 * PI * 65.0 * t).sin() + 0.3 * (2.0 * PI * 130.0 * t).sin());
        let mid_l = mid_gain
            * ((2.0 * PI * 330.0 * t).sin() + 0.6 * (2.0 * PI * 660.0 * t).sin());
        let mid_r = mid_gain
            * ((2.0 * PI * 332.0 * t + 0.4).sin() + 0.6 * (2.0 * PI * 661.0 * t + 0.7).sin());
        let hi_l = high_gain * (0.5 * (2.0 * PI * 5000.0 * t).sin() + 0.25 * next_noise());
        let hi_r = high_gain * (0.5 * (2.0 * PI * 5020.0 * t + 1.1).sin() + 0.25 * next_noise());

        left[i] = (bass + mid_l + hi_l * (0.5 + stereo_spread)) * 0.4;
        right[i] = (bass + (1.0 - stereo_spread) * mid_l + stereo_spread * mid_r + hi_r * (0.5 + stereo_spread)) * 0.4;
    }

    // Add percussive hits every 0.5s
    let mut beat = 0.1;
    while beat < duration - 0.1 {
        let idx = (beat * sr_f) as usize;
        let env_len = ((0.08 * sr_f) as usize).min(n.saturating_sub(idx));
        for k in 0..env_len {
            let tt = (k as f64) / sr_f;
            let hit = 0.14 * (-tt * 35.0).exp() * ((2.0 * PI * 110.0 * tt).sin() + 0.3 * next_noise());
            left[idx + k] += hit;
            right[idx + k] += hit;
        }
        beat += 0.5;
    }

    StereoAudio { left, right, sr }
}

#[test]
fn test_lufs_scaling_accuracy() {
    let sig = make_musical_test_track(44100, 2.5, 0.25, 0.15, 0.10, 0.3, 1);
    let doubled = StereoAudio {
        left: sig.left.iter().map(|x| x * 2.0).collect(),
        right: sig.right.iter().map(|x| x * 2.0).collect(),
        sr: sig.sr,
    };
    let (l1, _, _) = measure_lufs(&sig);
    let (l2, _, _) = measure_lufs(&doubled);
    assert!(
        ((l2 - l1) - 6.02).abs() < 0.15,
        "Expected +6.02 LU delta, got {} ({} -> {})",
        l2 - l1,
        l1,
        l2
    );
}

#[test]
fn test_reference_matching_converges_tone_loudness_and_ceiling() {
    let target = StereoAudio {
        left: make_musical_test_track(44100, 3.0, 0.45, 0.14, 0.03, 0.1, 10)
            .left
            .into_iter()
            .map(|x| x * 0.4)
            .collect(),
        right: make_musical_test_track(44100, 3.0, 0.45, 0.14, 0.03, 0.1, 10)
            .right
            .into_iter()
            .map(|x| x * 0.4)
            .collect(),
        sr: 44100,
    };
    let reference = StereoAudio {
        left: make_musical_test_track(44100, 3.0, 0.22, 0.18, 0.20, 0.7, 20)
            .left
            .into_iter()
            .map(|x| x * 1.4)
            .collect(),
        right: make_musical_test_track(44100, 3.0, 0.22, 0.18, 0.20, 0.7, 20)
            .right
            .into_iter()
            .map(|x| x * 1.4)
            .collect(),
        sr: 44100,
    };

    let t_an = analyze_audio(&target, false);
    let r_an = analyze_audio(&reference, false);

    let (params, insights) = compute_assistant_settings(&t_an, &r_an, "Test Ref");
    assert!(!insights.is_empty());

    let (mastered, _drive) = process_master(&target, &params);
    let m_an = analyze_audio(&mastered, false);

    assert!(
        (m_an.integrated_lufs - params.maximizer.target_lufs).abs() < 0.8,
        "Expected LUFS near {}, got {}",
        params.maximizer.target_lufs,
        m_an.integrated_lufs
    );
    assert!(
        m_an.true_peak_dbtp.unwrap() <= params.maximizer.ceiling_dbtp + 0.15,
        "True peak {} exceeded ceiling {}",
        m_an.true_peak_dbtp.unwrap(),
        params.maximizer.ceiling_dbtp
    );

    let rms_diff = |a: &[f64], b: &[f64]| -> f64 {
        let s: f64 = a.iter().zip(b.iter()).map(|(x, y)| (x - y).powi(2)).sum();
        (s / (a.len() as f64)).sqrt()
    };
    let err_before = rms_diff(&r_an.spectrum.relative_db, &t_an.spectrum.relative_db);
    let err_after = rms_diff(&r_an.spectrum.relative_db, &m_an.spectrum.relative_db);
    assert!(
        err_after < err_before,
        "Expected spectral error to drop: before={err_before:.2}, after={err_after:.2}"
    );
}

#[test]
fn test_dsp_stem_split_perfect_reconstruction_and_autobalance() {
    let sig = make_musical_test_track(44100, 2.0, 0.30, 0.18, 0.12, 0.4, 7);
    let stems = split_stems_dsp(&sig);
    assert_eq!(stems.len(), 4);

    let mut max_err = 0.0_f64;
    for i in 0..sig.len() {
        let rl = stems["vocals"].left[i]
            + stems["drums"].left[i]
            + stems["bass"].left[i]
            + stems["other"].left[i];
        let rr = stems["vocals"].right[i]
            + stems["drums"].right[i]
            + stems["bass"].right[i]
            + stems["other"].right[i];
        max_err = max_err.max((rl - sig.left[i]).abs()).max((rr - sig.right[i]).abs());
    }
    assert!(max_err < 1e-9, "Stem sum error too high: {max_err}");

    let preset = find_preset("modern_pop").unwrap().to_analysis();
    let (strips, notes) = auto_balance_stems_to_reference(&stems, sig.sr, &preset).unwrap();
    assert_eq!(strips.len(), 4);
    assert!(!notes.is_empty());

    let mixed = mix_stems(&stems, sig.sr, &strips).unwrap();
    assert_eq!(mixed.len(), sig.len());
}

#[test]
fn test_wav_and_flac_export_roundtrip() {
    let sig = make_musical_test_track(44100, 1.0, 0.25, 0.15, 0.10, 0.3, 42);
    let tmp_dir = std::env::temp_dir().join("auramaster_rust_test");
    let _ = std::fs::create_dir_all(&tmp_dir);

    for (fmt, ext) in [
        ("wav_24", "wav"),
        ("wav_16", "wav"),
        ("wav_32f", "wav"),
        ("flac", "flac"),
    ] {
        let out = tmp_dir.join(format!("test_{fmt}.{ext}"));
        let sz = save_audio(&sig, &out, fmt).unwrap_or_else(|e| panic!("save_audio({fmt}) failed: {e}"));
        assert!(sz > 1000, "Exported {fmt} too small: {sz}");
        let loaded = load_audio(&out, None).unwrap_or_else(|e| panic!("load_audio({fmt}) failed (size={sz}): {e}"));
        assert_eq!(loaded.sr, 44100);
        assert_eq!(loaded.len(), sig.len());
        let _ = std::fs::remove_file(&out);
    }
    let _ = std::fs::remove_dir(&tmp_dir);
}

#[test]
fn test_maximizer_lookahead_prevents_hard_clipping_with_soft_clip_enabled() {
    let sr = 44100u32;
    let n = (sr as usize) * 2;
    let freq = 440.0_f64;
    // Pure 440 Hz sine at 0.25 amplitude (~-15 LUFS); driving it to -5.0 LUFS forces >10 dB push
    // well past -1.0 dBTP ceiling. Lookahead limiter must engage cleanly instead of hard-squaring.
    let left: Vec<f64> = (0..n)
        .map(|i| 0.25 * (2.0 * PI * freq * (i as f64) / (sr as f64)).sin())
        .collect();
    let audio = StereoAudio {
        left: left.clone(),
        right: left,
        sr,
    };

    let cfg = MaximizerParams {
        enabled: true,
        target_lufs: -5.0,
        ceiling_dbtp: -1.0,
        release_ms: 85.0,
        soft_clip: 0.35,
    };
    let (out, _drive) = apply_maximizer(&audio, &cfg);

    let tp_db = measure_true_peak_db(&out);
    assert!(
        tp_db <= cfg.ceiling_dbtp + 0.05,
        "True peak {tp_db} exceeded ceiling {}",
        cfg.ceiling_dbtp
    );

    // Measure THD on the steady-state middle 1 second via DFT projection onto 440 Hz fundamental
    let start = sr as usize / 2;
    let len = sr as usize;
    let mut cos_acc = 0.0;
    let mut sin_acc = 0.0;
    let mut total_sq = 0.0;
    for k in 0..len {
        let i = start + k;
        let phase = 2.0 * PI * freq * (i as f64) / (sr as f64);
        let x = out.left[i];
        total_sq += x * x;
        cos_acc += x * phase.cos();
        sin_acc += x * phase.sin();
    }
    let total_power = total_sq / (len as f64);
    let fund_amp = (2.0 / (len as f64)) * (cos_acc * cos_acc + sin_acc * sin_acc).sqrt();
    let fund_power = 0.5 * fund_amp * fund_amp;
    let harm_power = (total_power - fund_power).max(0.0);
    let thd = (harm_power / fund_power.max(1e-12)).sqrt();

    assert!(
        thd < 0.03,
        "Expected clean lookahead limiting (THD < 3%), got THD = {:.2}% (true peak = {:.2} dBTP)",
        thd * 100.0,
        tp_db
    );
}

#[test]
fn test_lr4_4band_crossover_flat_magnitude_sum() {
    let sr = 44100u32;
    let n = (sr as usize) * 2;
    for &freq in &[120.0_f64, 700.0, 4000.0] {
        let sig: Vec<f64> = (0..n)
            .map(|i| 0.5 * (2.0 * PI * freq * (i as f64) / (sr as f64)).sin())
            .collect();
        let audio = StereoAudio {
            left: sig.clone(),
            right: sig,
            sr,
        };
        let bands = split_lr4_4bands(&audio);
        let skip = sr as usize / 2;
        let in_sq: f64 = audio.left[skip..].iter().map(|x| x * x).sum();
        let out_sq: f64 = (skip..n)
            .map(|i| {
                let s = bands[0].left[i] + bands[1].left[i] + bands[2].left[i] + bands[3].left[i];
                s * s
            })
            .sum();
        let diff_db = 10.0 * (out_sq / in_sq.max(1e-12)).log10();
        assert!(
            diff_db.abs() < 0.15,
            "LR4 4-band sum had {diff_db:+.2} dB ripple at crossover {freq} Hz"
        );
    }
}

#[test]
fn test_stem_mix_headroom_guard_prevents_clipping() {
    let sig = make_musical_test_track(44100, 1.5, 0.45, 0.35, 0.25, 0.5, 99);
    let stems = split_stems_dsp(&sig);
    let mut strips = std::collections::BTreeMap::new();
    for k in stems.keys() {
        let mut s = default_stem_strip(k);
        s.gain_db = 6.0;
        strips.insert(k.clone(), s);
    }
    let mixed = mix_stems(&stems, sig.sr, &strips).unwrap();
    let tp_db = measure_true_peak_db(&mixed);
    assert!(
        tp_db <= -0.95,
        "Stem mix-bus exceeded headroom guard: {tp_db:.2} dBTP"
    );
}

#[test]
fn test_ab_gain_match_never_clips_quiet_original() {
    let quiet_target = make_musical_test_track(44100, 1.5, 0.20, 0.12, 0.08, 0.3, 11);
    let loud_ref = make_musical_test_track(44100, 1.5, 0.75, 0.50, 0.35, 0.5, 22);
    let t_an = analyze_audio(&quiet_target, false);
    let r_an = analyze_audio(&loud_ref, false);
    let (params, _) = compute_assistant_settings(&t_an, &r_an, "Loud Ref");
    let (mastered, _) = process_master(&quiet_target, &params);
    let m_an = analyze_audio(&mastered, false);

    let gains = crate::compute_safe_ab_gains(Some(&m_an), Some(&t_an), Some(&r_an));

    let m_out_pk = m_an.true_peak_dbtp.unwrap() + gains.master_db;
    let t_out_pk = t_an.true_peak_dbtp.unwrap() + gains.target_db;
    let r_out_pk = r_an.true_peak_dbtp.unwrap() + gains.reference_db;

    assert!(m_out_pk <= -0.45, "Master playback peak clipped: {m_out_pk:.2} dBTP");
    assert!(t_out_pk <= -0.45, "Target playback peak clipped: {t_out_pk:.2} dBTP");
    assert!(r_out_pk <= -0.45, "Reference playback peak clipped: {r_out_pk:.2} dBTP");

    let m_lufs = m_an.integrated_lufs + gains.master_db;
    let t_lufs = t_an.integrated_lufs + gains.target_db;
    let r_lufs = r_an.integrated_lufs + gains.reference_db;
    assert!((m_lufs - t_lufs).abs() < 0.05, "Master/Target LUFS mismatch: {m_lufs} vs {t_lufs}");
    assert!((m_lufs - r_lufs).abs() < 0.05, "Master/Ref LUFS mismatch: {m_lufs} vs {r_lufs}");
}
