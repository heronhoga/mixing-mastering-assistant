//! Unit and integration tests for the pure-Rust AuraMaster DSP engine.

use std::f64::consts::PI;

use super::analyzer::{analyze_audio, measure_lufs};
use super::assistant::{compute_assistant_settings, find_preset};
use super::audio_io::{load_audio, save_audio};
use super::processor::process_master;
use super::stems::{auto_balance_stems_to_reference, mix_stems, split_stems_dsp};
use super::StereoAudio;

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
