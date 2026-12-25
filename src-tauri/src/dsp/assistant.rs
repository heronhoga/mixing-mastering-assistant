//! Ozone-style Master Assistant parameter solver & built-in commercial genre reference profiles.

use std::collections::BTreeMap;

use super::{
    gaussian_smooth_1d, interp_clamped, round_n, spectrum_freqs, AssistantInsight, BandMetrics,
    DynamicsParams, ExciterParams, GenrePreset, ImagerParams, MasteringParams, MatchEqParams,
    MaximizerParams, SpectrumData, TrackAnalysis, BAND_NAMES,
};

fn make_target_curve(anchors: &[(f64, f64)]) -> Vec<f64> {
    let freqs = spectrum_freqs();
    let xs: Vec<f64> = anchors.iter().map(|(hz, _)| hz.log2()).collect();
    let ys: Vec<f64> = anchors.iter().map(|(_, db)| *db).collect();
    let raw: Vec<f64> = freqs.iter().map(|f| interp_clamped(f.log2(), &xs, &ys)).collect();
    let mut smooth = gaussian_smooth_1d(&raw, 1.4);

    let mut core_sum = 0.0;
    let mut core_cnt = 0usize;
    for (i, &f) in freqs.iter().enumerate() {
        if (60.0..=12000.0).contains(&f) {
            core_sum += smooth[i];
            core_cnt += 1;
        }
    }
    let core_mean = core_sum / (core_cnt.max(1) as f64);
    for v in &mut smooth {
        *v = round_n(*v - core_mean, 2);
    }
    smooth
}

fn make_bands(defs: [(&str, f64, f64, f64, f64); 4]) -> BTreeMap<String, BandMetrics> {
    let mut map = BTreeMap::new();
    for (name, crest, width, corr, rel) in defs {
        map.insert(
            name.to_string(),
            BandMetrics {
                label: None,
                rms_db: None,
                peak_db: None,
                crest_db: crest,
                stereo_width: width,
                phase_correlation: corr,
                relative_db: rel,
            },
        );
    }
    map
}

pub fn genre_presets() -> Vec<GenrePreset> {
    let freqs: Vec<f64> = spectrum_freqs().iter().map(|&f| round_n(f, 1)).collect();
    vec![
        GenrePreset {
            id: "modern_pop".into(),
            name: "Modern Pop".into(),
            description: "Polished radio/streaming pop with tight sub, present vocals, and crisp air.".into(),
            integrated_lufs: -9.0,
            crest_factor_db: 9.5,
            stereo_width: 0.36,
            phase_correlation: 0.65,
            spectrum: SpectrumData {
                freqs_hz: freqs.clone(),
                relative_db: make_target_curve(&[
                    (24.0, -6.0), (50.0, 2.2), (100.0, 1.5), (250.0, -0.5), (600.0, -0.6),
                    (1500.0, 0.4), (3500.0, 1.2), (8000.0, 1.0), (14000.0, 0.2), (19500.0, -3.0),
                ]),
                absolute_db: None,
            },
            bands: make_bands([
                ("low", 8.5, 0.08, 0.96, 4.2),
                ("low_mid", 9.5, 0.26, 0.78, 0.5),
                ("high_mid", 10.0, 0.42, 0.58, -1.2),
                ("high", 10.5, 0.50, 0.48, -3.5),
            ]),
        },
        GenrePreset {
            id: "hiphop_trap".into(),
            name: "Hip-Hop / Trap".into(),
            description: "Heavy, mono-locked 808 sub, clean midrange pocket, and sharp hi-hat sheen.".into(),
            integrated_lufs: -8.5,
            crest_factor_db: 8.8,
            stereo_width: 0.34,
            phase_correlation: 0.70,
            spectrum: SpectrumData {
                freqs_hz: freqs.clone(),
                relative_db: make_target_curve(&[
                    (24.0, -2.5), (45.0, 4.2), (90.0, 2.8), (220.0, -1.2), (600.0, -1.4),
                    (1500.0, -0.2), (3500.0, 0.8), (8500.0, 1.5), (14000.0, 0.6), (19500.0, -2.5),
                ]),
                absolute_db: None,
            },
            bands: make_bands([
                ("low", 7.5, 0.05, 0.98, 6.0),
                ("low_mid", 9.0, 0.24, 0.80, -0.5),
                ("high_mid", 9.5, 0.40, 0.60, -1.8),
                ("high", 10.2, 0.52, 0.46, -3.7),
            ]),
        },
        GenrePreset {
            id: "edm_club".into(),
            name: "EDM / Club".into(),
            description: "Maximum punch, wide supersaw highs, tight sub-bass, loud club-ready master.".into(),
            integrated_lufs: -7.5,
            crest_factor_db: 8.0,
            stereo_width: 0.42,
            phase_correlation: 0.58,
            spectrum: SpectrumData {
                freqs_hz: freqs.clone(),
                relative_db: make_target_curve(&[
                    (24.0, -4.0), (50.0, 3.6), (110.0, 2.0), (260.0, -1.0), (700.0, -1.0),
                    (2000.0, 0.5), (5000.0, 1.4), (10000.0, 1.6), (16000.0, 0.4), (19500.0, -2.0),
                ]),
                absolute_db: None,
            },
            bands: make_bands([
                ("low", 7.0, 0.06, 0.97, 5.2),
                ("low_mid", 8.5, 0.30, 0.72, 0.0),
                ("high_mid", 8.8, 0.48, 0.50, -1.4),
                ("high", 9.2, 0.56, 0.42, -3.8),
            ]),
        },
        GenrePreset {
            id: "indie_rock".into(),
            name: "Indie / Rock".into(),
            description: "Organic midrange punch, warm low-mids, natural transient dynamics.".into(),
            integrated_lufs: -10.5,
            crest_factor_db: 10.8,
            stereo_width: 0.38,
            phase_correlation: 0.62,
            spectrum: SpectrumData {
                freqs_hz: freqs.clone(),
                relative_db: make_target_curve(&[
                    (24.0, -9.0), (55.0, 0.5), (120.0, 1.5), (300.0, 0.8), (800.0, 0.4),
                    (2000.0, 0.8), (4500.0, 0.5), (9000.0, -0.5), (15000.0, -2.2), (19500.0, -5.0),
                ]),
                absolute_db: None,
            },
            bands: make_bands([
                ("low", 10.0, 0.12, 0.92, 2.5),
                ("low_mid", 10.5, 0.32, 0.70, 1.6),
                ("high_mid", 11.0, 0.44, 0.55, -0.4),
                ("high", 11.5, 0.48, 0.50, -3.7),
            ]),
        },
        GenrePreset {
            id: "acoustic_jazz".into(),
            name: "Acoustic / Jazz".into(),
            description: "Open dynamic range, silky natural timbre, transparent limiting.".into(),
            integrated_lufs: -13.5,
            crest_factor_db: 13.5,
            stereo_width: 0.34,
            phase_correlation: 0.72,
            spectrum: SpectrumData {
                freqs_hz: freqs.clone(),
                relative_db: make_target_curve(&[
                    (24.0, -12.0), (60.0, -0.5), (140.0, 1.0), (350.0, 0.8), (900.0, 0.4),
                    (2200.0, 0.2), (5500.0, -0.4), (10000.0, -1.2), (16000.0, -3.0), (19500.0, -6.0),
                ]),
                absolute_db: None,
            },
            bands: make_bands([
                ("low", 12.5, 0.14, 0.90, 1.5),
                ("low_mid", 13.0, 0.28, 0.78, 1.8),
                ("high_mid", 13.8, 0.38, 0.66, 0.0),
                ("high", 14.2, 0.42, 0.60, -3.3),
            ]),
        },
        GenrePreset {
            id: "streaming_balanced".into(),
            name: "Streaming (-14 LUFS)".into(),
            description: "Balanced tonal curve calibrated for Spotify, Apple Music, and YouTube.".into(),
            integrated_lufs: -14.0,
            crest_factor_db: 11.5,
            stereo_width: 0.35,
            phase_correlation: 0.68,
            spectrum: SpectrumData {
                freqs_hz: freqs,
                relative_db: make_target_curve(&[
                    (24.0, -7.0), (55.0, 1.6), (110.0, 1.2), (280.0, -0.2), (700.0, -0.3),
                    (1800.0, 0.3), (4000.0, 0.7), (9000.0, 0.4), (15000.0, -0.8), (19500.0, -3.5),
                ]),
                absolute_db: None,
            },
            bands: make_bands([
                ("low", 10.5, 0.08, 0.95, 3.5),
                ("low_mid", 11.2, 0.26, 0.76, 0.8),
                ("high_mid", 11.8, 0.40, 0.60, -0.8),
                ("high", 12.0, 0.46, 0.52, -3.5),
            ]),
        },
    ]
}

pub fn find_preset(id: &str) -> Option<GenrePreset> {
    genre_presets().into_iter().find(|p| p.id == id)
}

pub fn default_mastering_params() -> MasteringParams {
    let mut band_drive = BTreeMap::new();
    band_drive.insert("low".into(), 0.35);
    band_drive.insert("low_mid".into(), 0.30);
    band_drive.insert("high_mid".into(), 0.30);
    band_drive.insert("high".into(), 0.25);

    let mut band_width = BTreeMap::new();
    for b in BAND_NAMES {
        band_width.insert(b.to_string(), 0.0);
    }

    MasteringParams {
        match_eq: MatchEqParams {
            enabled: true,
            amount: 0.75,
            smoothing: 1.2,
            low_cut_hz: 28.0,
            phase_mode: "minimum".into(),
            curve_db: vec![0.0; 64],
            low_trim_db: 0.0,
            low_mid_trim_db: 0.0,
            high_mid_trim_db: 0.0,
            high_trim_db: 0.0,
        },
        dynamics: DynamicsParams {
            enabled: true,
            amount: 0.35,
            punch: 0.55,
            band_drive,
        },
        imager: ImagerParams {
            enabled: true,
            amount: 0.70,
            mono_bass_hz: 110.0,
            band_width,
        },
        exciter: ExciterParams {
            enabled: true,
            amount: 0.18,
            mode: "tape".into(),
        },
        maximizer: MaximizerParams {
            enabled: true,
            target_lufs: -10.5,
            ceiling_dbtp: -1.0,
            release_ms: 85.0,
            soft_clip: 0.20,
        },
    }
}

pub fn compute_assistant_settings(
    target: &TrackAnalysis,
    reference: &TrackAnalysis,
    ref_label: &str,
) -> (MasteringParams, Vec<AssistantInsight>) {
    let mut params = default_mastering_params();
    let mut insights: Vec<AssistantInsight> = Vec::new();
    let freqs = spectrum_freqs();

    // 1. Match EQ curve calculation
    let n = freqs.len();
    let mut tapered_diff = vec![0.0_f64; n];
    for i in 0..n {
        let t_v = target.spectrum.relative_db.get(i).copied().unwrap_or(0.0);
        let r_v = reference.spectrum.relative_db.get(i).copied().unwrap_or(0.0);
        let f = freqs[i];
        let taper = if f < 42.0 {
            ((f - 20.0) / 22.0).clamp(0.15, 1.0)
        } else if f > 14500.0 {
            (1.0 - (f - 14500.0) / 7000.0).clamp(0.2, 1.0)
        } else {
            1.0
        };
        tapered_diff[i] = (r_v - t_v) * taper;
    }

    let mut smooth_diff = gaussian_smooth_1d(&tapered_diff, 1.6);
    let mut core_sum = 0.0;
    let mut core_cnt = 0usize;
    for i in 0..n {
        if (60.0..=12000.0).contains(&freqs[i]) {
            core_sum += smooth_diff[i];
            core_cnt += 1;
        }
    }
    let core_mean = core_sum / (core_cnt.max(1) as f64);

    let mut core_sq = 0.0;
    for i in 0..n {
        let clamped = (smooth_diff[i] - core_mean).clamp(-7.5, 7.5);
        smooth_diff[i] = round_n(clamped, 2);
        if (60.0..=12000.0).contains(&freqs[i]) {
            core_sq += clamped * clamped;
        }
    }
    let rms_err = (core_sq / (core_cnt.max(1) as f64)).sqrt();
    params.match_eq.curve_db = smooth_diff.clone();
    params.match_eq.amount = round_n((0.55 + 0.08 * rms_err).clamp(0.55, 0.85), 2);

    let mean_range = |f_lo: f64, f_hi: f64| -> f64 {
        let mut s = 0.0;
        let mut c = 0usize;
        for i in 0..n {
            if freqs[i] >= f_lo && freqs[i] <= f_hi {
                s += smooth_diff[i];
                c += 1;
            }
        }
        s / (c.max(1) as f64)
    };

    let sub_delta = mean_range(35.0, 120.0);
    let mid_delta = mean_range(250.0, 2000.0);
    let air_delta = mean_range(4000.0, 15000.0);

    if sub_delta.abs() >= 1.0 {
        let dir = if sub_delta > 0.0 { "lighter" } else { "heavier" };
        let act = if sub_delta > 0.0 {
            format!("boosting +{sub_delta:.1} dB")
        } else {
            format!("tightening {sub_delta:.1} dB")
        };
        insights.push(AssistantInsight {
            module: "Match EQ".into(),
            message: format!("Low-end (35–120 Hz) is {dir} than {ref_label} — {act}."),
        });
    }
    if mid_delta.abs() >= 1.0 {
        let dir = if mid_delta > 0.0 { "scooped" } else { "forward" };
        insights.push(AssistantInsight {
            module: "Match EQ".into(),
            message: format!("Midrange is {dir} relative to {ref_label} ({mid_delta:+.1} dB correction)."),
        });
    }
    if air_delta.abs() >= 1.0 {
        let dir = if air_delta > 0.0 { "darker" } else { "brighter" };
        insights.push(AssistantInsight {
            module: "Match EQ".into(),
            message: format!("Highs/Air (>4 kHz) are {dir} than {ref_label} ({air_delta:+.1} dB shelf)."),
        });
    }

    // 2. Multiband Dynamics
    let crest_gap = target.crest_factor_db - reference.crest_factor_db;
    let dyn_amount = (0.25 + 0.08 * crest_gap.max(0.0)).clamp(0.15, 0.72);
    params.dynamics.amount = round_n(dyn_amount, 2);
    params.dynamics.punch = round_n((0.65 - 0.04 * crest_gap.max(0.0)).clamp(0.35, 0.75), 2);

    for b in BAND_NAMES {
        let tc = target.bands.get(b).map(|m| m.crest_db).unwrap_or(10.0);
        let rc = reference.bands.get(b).map(|m| m.crest_db).unwrap_or(10.0);
        let drive = (0.25 + 0.10 * (tc - rc)).clamp(0.05, 0.85);
        params.dynamics.band_drive.insert(b.to_string(), round_n(drive, 2));
    }

    if crest_gap > 1.5 {
        insights.push(AssistantInsight {
            module: "Dynamics".into(),
            message: format!(
                "Track has {crest_gap:.1} dB higher crest factor than {ref_label} — applying multiband glue ({}%).",
                (dyn_amount * 100.0).round() as i32
            ),
        });
    } else if crest_gap < -1.5 {
        insights.push(AssistantInsight {
            module: "Dynamics".into(),
            message: format!(
                "Track is already denser than {ref_label} — keeping compression light to preserve punch."
            ),
        });
    }

    // 3. 4-Band Mid/Side Stereo Imager
    for b in BAND_NAMES {
        let tw = target.bands.get(b).map(|m| m.stereo_width).unwrap_or(0.2);
        let rw = reference.bands.get(b).map(|m| m.stereo_width).unwrap_or(0.2);
        let t_corr = target.bands.get(b).map(|m| m.phase_correlation).unwrap_or(0.8);
        let mut delta = rw - tw;
        if b == "low" {
            delta = delta.clamp(-0.5, 0.05);
        } else if t_corr < 0.20 && delta > 0.0 {
            delta = 0.0;
        } else {
            delta = (delta * 2.2).clamp(-0.55, 0.55);
        }
        params.imager.band_width.insert(b.to_string(), round_n(delta, 2));
    }
    let low_w = target.bands.get("low").map(|m| m.stereo_width).unwrap_or(0.08);
    params.imager.mono_bass_hz = if low_w > 0.12 { 120.0 } else { 95.0 };

    let hi_w_delta = 0.5
        * (params.imager.band_width.get("high_mid").copied().unwrap_or(0.0)
            + params.imager.band_width.get("high").copied().unwrap_or(0.0));
    if hi_w_delta.abs() >= 0.08 {
        let verb = if hi_w_delta > 0.0 { "Widening" } else { "Focusing" };
        insights.push(AssistantInsight {
            module: "Imager".into(),
            message: format!(
                "{verb} upper stereo image ({:+.0}%) & locking sub mono below {} Hz.",
                hi_w_delta * 100.0,
                params.imager.mono_bass_hz.round() as i32
            ),
        });
    }

    // 4. Harmonic Exciter
    let exc_amt = (0.12 + 0.04 * crest_gap.max(0.0) + 0.03 * air_delta.max(0.0)).clamp(0.08, 0.42);
    params.exciter.amount = round_n(exc_amt, 2);
    params.exciter.mode = if air_delta > 1.8 {
        "crisp".into()
    } else if sub_delta > 1.5 {
        "tube".into()
    } else {
        "tape".into()
    };

    // 5. Maximizer / Loudness Target
    let target_lufs = round_n(reference.integrated_lufs.clamp(-16.0, -7.0), 1);
    params.maximizer.target_lufs = target_lufs;
    params.maximizer.ceiling_dbtp = -1.0;
    params.maximizer.release_ms = if target_lufs > -9.0 { 70.0 } else { 95.0 };
    params.maximizer.soft_clip = round_n((0.10 + 0.03 * (target_lufs + 11.0).max(0.0)).clamp(0.08, 0.28), 2);

    let lufs_diff = target_lufs - target.integrated_lufs;
    insights.push(AssistantInsight {
        module: "Maximizer".into(),
        message: format!(
            "Targeting {target_lufs:.1} LUFS ({lufs_diff:+.1} LU from input {:.1} LUFS) with -1.0 dBTP true-peak ceiling.",
            target.integrated_lufs
        ),
    });

    (params, insights)
}
