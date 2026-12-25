pub mod analyzer;
pub mod assistant;
pub mod audio_io;
pub mod biquad;
pub mod processor;
pub mod stems;
#[cfg(test)]
mod tests;

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

pub const EPS: f64 = 1e-12;
pub const BAND_EDGES: [f64; 3] = [120.0, 700.0, 4000.0];
pub const BAND_NAMES: [&str; 4] = ["low", "low_mid", "high_mid", "high"];
pub const BAND_LABELS: [&str; 4] = [
    "Sub / Bass (<120Hz)",
    "Low-Mid (120–700Hz)",
    "High-Mid (700–4kHz)",
    "High / Air (>4kHz)",
];
pub const STEM_NAMES: [&str; 4] = ["vocals", "drums", "bass", "other"];

/// Planar 64-bit float stereo audio buffer for SIMD/Rayon-friendly DSP.
#[derive(Clone, Debug)]
pub struct StereoAudio {
    pub left: Vec<f64>,
    pub right: Vec<f64>,
    pub sr: u32,
}

impl StereoAudio {
    pub fn zeros(len: usize, sr: u32) -> Self {
        Self {
            left: vec![0.0; len],
            right: vec![0.0; len],
            sr,
        }
    }

    pub fn len(&self) -> usize {
        self.left.len().min(self.right.len())
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    pub fn sanitize(&mut self) {
        for x in &mut self.left {
            if !x.is_finite() {
                *x = 0.0;
            }
        }
        for x in &mut self.right {
            if !x.is_finite() {
                *x = 0.0;
            }
        }
    }
}

pub fn spectrum_freqs() -> Vec<f64> {
    let n = 64usize;
    let f_min = 24.0_f64;
    let f_max = 19500.0_f64;
    let ratio = (f_max / f_min).ln();
    (0..n)
        .map(|i| f_min * (ratio * (i as f64) / ((n - 1) as f64)).exp())
        .collect()
}

pub fn round_n(v: f64, decimals: i32) -> f64 {
    let p = 10.0_f64.powi(decimals);
    (v * p).round() / p
}

/// 1D Gaussian smoothing with nearest-edge padding (matches scipy.ndimage.gaussian_filter1d).
pub fn gaussian_smooth_1d(data: &[f64], sigma: f64) -> Vec<f64> {
    let n = data.len();
    if n == 0 || sigma <= 1e-4 {
        return data.to_vec();
    }
    let radius = (sigma * 3.5).ceil().max(1.0) as isize;
    let klen = (2 * radius + 1) as usize;
    let mut kernel = vec![0.0; klen];
    let inv_2s2 = 1.0 / (2.0 * sigma * sigma);
    let mut sum = 0.0;
    for i in -radius..=radius {
        let w = (-(i as f64 * i as f64) * inv_2s2).exp();
        kernel[(i + radius) as usize] = w;
        sum += w;
    }
    for w in &mut kernel {
        *w /= sum;
    }

    let mut out = vec![0.0; n];
    for i in 0..n {
        let mut acc = 0.0;
        for k in -radius..=radius {
            let idx = (i as isize + k).clamp(0, (n - 1) as isize) as usize;
            acc += data[idx] * kernel[(k + radius) as usize];
        }
        out[i] = acc;
    }
    out
}

/// Linear interpolation on monotonic x grid with endpoint clamping.
pub fn interp_clamped(x: f64, xs: &[f64], ys: &[f64]) -> f64 {
    if xs.is_empty() {
        return 0.0;
    }
    if x <= xs[0] {
        return ys[0];
    }
    let last = xs.len() - 1;
    if x >= xs[last] {
        return ys[last];
    }
    let pos = xs.partition_point(|&v| v < x);
    let i1 = pos.min(last);
    let i0 = i1.saturating_sub(1);
    let denom = (xs[i1] - xs[i0]).max(EPS);
    let t = (x - xs[i0]) / denom;
    ys[i0] * (1.0 - t) + ys[i1] * t
}

// ---------- Shared Serializable API Types ----------

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct BandMetrics {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub label: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub rms_db: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub peak_db: Option<f64>,
    pub crest_db: f64,
    pub stereo_width: f64,
    pub phase_correlation: f64,
    pub relative_db: f64,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct SpectrumData {
    pub freqs_hz: Vec<f64>,
    pub relative_db: Vec<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub absolute_db: Option<Vec<f64>>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct TrackAnalysis {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub sample_rate: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub duration_sec: Option<f64>,
    pub integrated_lufs: f64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub short_term_max_lufs: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub loudness_range_lra: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub true_peak_dbtp: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub sample_peak_dbfs: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub rms_dbfs: Option<f64>,
    pub crest_factor_db: f64,
    pub stereo_width: f64,
    pub phase_correlation: f64,
    pub spectrum: SpectrumData,
    pub bands: BTreeMap<String, BandMetrics>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub waveform: Option<Vec<f64>>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct GenrePreset {
    pub id: String,
    pub name: String,
    pub description: String,
    pub integrated_lufs: f64,
    pub crest_factor_db: f64,
    pub stereo_width: f64,
    pub phase_correlation: f64,
    pub spectrum: SpectrumData,
    pub bands: BTreeMap<String, BandMetrics>,
}

impl GenrePreset {
    pub fn to_analysis(&self) -> TrackAnalysis {
        TrackAnalysis {
            sample_rate: None,
            duration_sec: None,
            integrated_lufs: self.integrated_lufs,
            short_term_max_lufs: None,
            loudness_range_lra: None,
            true_peak_dbtp: Some(-1.0),
            sample_peak_dbfs: None,
            rms_dbfs: None,
            crest_factor_db: self.crest_factor_db,
            stereo_width: self.stereo_width,
            phase_correlation: self.phase_correlation,
            spectrum: self.spectrum.clone(),
            bands: self.bands.clone(),
            waveform: None,
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct MatchEqParams {
    pub enabled: bool,
    pub amount: f64,
    pub smoothing: f64,
    pub low_cut_hz: f64,
    pub phase_mode: String, // "minimum" | "linear"
    pub curve_db: Vec<f64>,
    pub low_trim_db: f64,
    pub low_mid_trim_db: f64,
    pub high_mid_trim_db: f64,
    pub high_trim_db: f64,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct DynamicsParams {
    pub enabled: bool,
    pub amount: f64,
    pub punch: f64,
    pub band_drive: BTreeMap<String, f64>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ImagerParams {
    pub enabled: bool,
    pub amount: f64,
    pub mono_bass_hz: f64,
    pub band_width: BTreeMap<String, f64>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ExciterParams {
    pub enabled: bool,
    pub amount: f64,
    pub mode: String, // "tape" | "tube" | "crisp"
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct MaximizerParams {
    pub enabled: bool,
    pub target_lufs: f64,
    pub ceiling_dbtp: f64,
    pub release_ms: f64,
    pub soft_clip: f64,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct MasteringParams {
    pub match_eq: MatchEqParams,
    pub dynamics: DynamicsParams,
    pub imager: ImagerParams,
    pub exciter: ExciterParams,
    pub maximizer: MaximizerParams,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct AssistantInsight {
    pub module: String,
    pub message: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ABGains {
    pub master_db: f64,
    pub target_db: f64,
    pub reference_db: f64,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct StemStrip {
    pub name: String,
    pub gain_db: f64,
    pub pan: f64,
    pub low_db: f64,
    pub mid_db: f64,
    pub high_db: f64,
    pub comp: f64,
    pub mute: bool,
    pub solo: bool,
}
