//! 64-bit Direct Form II Transposed Biquads, Linkwitz-Riley 4th-order crossovers,
//! and exact ITU-R BS.1770-4 K-weighting filters.

use std::f64::consts::PI;

use super::{StereoAudio, BAND_EDGES};

#[derive(Clone, Copy, Debug)]
pub struct BiquadCoeffs {
    pub b0: f64,
    pub b1: f64,
    pub b2: f64,
    pub a1: f64,
    pub a2: f64,
}

impl BiquadCoeffs {
    /// 2nd-order Butterworth low-pass filter.
    pub fn butter2_lp(fc: f64, sr: f64) -> Self {
        let fc_clamped = fc.clamp(10.0, sr * 0.48);
        let k = (PI * fc_clamped / sr).tan();
        let norm = 1.0 / (1.0 + std::f64::consts::SQRT_2 * k + k * k);
        let b0 = k * k * norm;
        let b1 = 2.0 * b0;
        let b2 = b0;
        let a1 = 2.0 * (k * k - 1.0) * norm;
        let a2 = (1.0 - std::f64::consts::SQRT_2 * k + k * k) * norm;
        Self { b0, b1, b2, a1, a2 }
    }

    /// 2nd-order Butterworth high-pass filter.
    pub fn butter2_hp(fc: f64, sr: f64) -> Self {
        let fc_clamped = fc.clamp(10.0, sr * 0.48);
        let k = (PI * fc_clamped / sr).tan();
        let norm = 1.0 / (1.0 + std::f64::consts::SQRT_2 * k + k * k);
        let b0 = norm;
        let b1 = -2.0 * norm;
        let b2 = norm;
        let a1 = 2.0 * (k * k - 1.0) * norm;
        let a2 = (1.0 - std::f64::consts::SQRT_2 * k + k * k) * norm;
        Self { b0, b1, b2, a1, a2 }
    }

    /// 2nd-order Butterworth all-pass filter matching the phase of an LR4 crossover sum.
    pub fn allpass2(fc: f64, sr: f64) -> Self {
        let fc_clamped = fc.clamp(10.0, sr * 0.48);
        let k = (PI * fc_clamped / sr).tan();
        let norm = 1.0 / (1.0 + std::f64::consts::SQRT_2 * k + k * k);
        let b0 = (1.0 - std::f64::consts::SQRT_2 * k + k * k) * norm;
        let b1 = 2.0 * (k * k - 1.0) * norm;
        let b2 = 1.0;
        let a1 = b1;
        let a2 = b0;
        Self { b0, b1, b2, a1, a2 }
    }

    /// ITU-R BS.1770-4 Stage 1 (pre-filter high-shelf) & Stage 2 (RLB high-pass).
    pub fn k_weighting_pair(sr: f64) -> [Self; 2] {
        let f0 = 1681.974450955533_f64;
        let g = 3.999843853973347_f64;
        let q = 0.7071752369554196_f64;
        let k = (PI * f0 / sr).tan();
        let vh = 10.0_f64.powf(g / 20.0);
        let vb = vh.powf(0.4996667741545416);
        let a0 = 1.0 + k / q + k * k;
        let stage1 = Self {
            b0: (vh + vb * k / q + k * k) / a0,
            b1: 2.0 * (k * k - vh) / a0,
            b2: (vh - vb * k / q + k * k) / a0,
            a1: 2.0 * (k * k - 1.0) / a0,
            a2: (1.0 - k / q + k * k) / a0,
        };

        let f0_hp = 38.13547087602444_f64;
        let q_hp = 0.5003270373238773_f64;
        let k_hp = (PI * f0_hp / sr).tan();
        let a0_hp = 1.0 + k_hp / q_hp + k_hp * k_hp;
        let stage2 = Self {
            b0: 1.0 / a0_hp,
            b1: -2.0 / a0_hp,
            b2: 1.0 / a0_hp,
            a1: 2.0 * (k_hp * k_hp - 1.0) / a0_hp,
            a2: (1.0 - k_hp / q_hp + k_hp * k_hp) / a0_hp,
        };

        [stage1, stage2]
    }
}

/// Filter a mono channel through a cascade of biquads.
pub fn filter_mono_cascade(input: &[f64], stages: &[BiquadCoeffs]) -> Vec<f64> {
    let mut buf = input.to_vec();
    for &c in stages {
        let mut z1 = 0.0;
        let mut z2 = 0.0;
        for sample in &mut buf {
            let x = *sample;
            let y = c.b0 * x + z1;
            z1 = c.b1 * x - c.a1 * y + z2;
            z2 = c.b2 * x - c.a2 * y;
            *sample = y;
        }
    }
    buf
}

pub fn filter_stereo_cascade(audio: &StereoAudio, stages: &[BiquadCoeffs]) -> StereoAudio {
    let (left, right) = rayon::join(
        || filter_mono_cascade(&audio.left, stages),
        || filter_mono_cascade(&audio.right, stages),
    );
    StereoAudio {
        left,
        right,
        sr: audio.sr,
    }
}

/// Phase-coherent Linkwitz-Riley 4th-order (LR4) 2-way crossover split.
pub fn lr4_split_stereo(audio: &StereoAudio, fc: f64) -> (StereoAudio, StereoAudio) {
    let sr = audio.sr as f64;
    let lp = BiquadCoeffs::butter2_lp(fc, sr);
    let hp = BiquadCoeffs::butter2_hp(fc, sr);
    let lp_pair = [lp, lp];
    let hp_pair = [hp, hp];

    rayon::join(
        || filter_stereo_cascade(audio, &lp_pair),
        || filter_stereo_cascade(audio, &hp_pair),
    )
}

/// Phase-coherent 4-band Linkwitz-Riley 4th-order crossover split (120 / 700 / 4000 Hz)
/// with all-pass phase compensation so all 4 bands sum with flat 0.00 dB magnitude response.
pub fn split_lr4_4bands(audio: &StereoAudio) -> [StereoAudio; 4] {
    let [f1, f2, f3] = BAND_EDGES;
    let sr = audio.sr as f64;
    let ap_f1 = [BiquadCoeffs::allpass2(f1, sr)];
    let ap_f3 = [BiquadCoeffs::allpass2(f3, sr)];

    let (lower_half, upper_half) = lr4_split_stereo(audio, f2);
    let ((low, low_mid), (high_mid, high)) = rayon::join(
        || {
            let aligned = filter_stereo_cascade(&lower_half, &ap_f3);
            lr4_split_stereo(&aligned, f1)
        },
        || {
            let aligned = filter_stereo_cascade(&upper_half, &ap_f1);
            lr4_split_stereo(&aligned, f3)
        },
    );
    [low, low_mid, high_mid, high]
}
