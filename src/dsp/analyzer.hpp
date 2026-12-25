#pragma once

#include "types.hpp"
#include <tuple>
#include <utility>
#include <vector>

namespace auramaster::dsp {

/// ITU-R BS.1770-4 Integrated LUFS, Short-Term Max LUFS, and Loudness Range (LRA).
std::tuple<double, double, double> measure_lufs(const StereoAudio& audio);

/// Per-sample 4x oversampled polyphase windowed-sinc stereo true-peak envelope.
std::vector<double> true_peak_envelope_stereo(const StereoAudio& audio, double interp_thresh);

/// 4x oversampled polyphase windowed-sinc peak detector (linear peak).
double measure_true_peak_linear(const StereoAudio& audio);

/// 4x oversampled True Peak in dBTP.
double measure_true_peak_db(const StereoAudio& audio);

/// 64-band log-spaced pink-weighted tonal spectrum on active frames.
SpectrumData compute_tonal_spectrum(const StereoAudio& audio);

/// Downsampled waveform peak envelope for transport scrubber.
std::vector<double> compute_waveform_peaks(const StereoAudio& audio, size_t num_points);

/// Mid/Side stereo width (0..1) and phase correlation (-1..1).
std::pair<double, double> stereo_metrics(const StereoAudio& audio);

/// Full track analysis (parallelized across CPU cores).
TrackAnalysis analyze_audio(const StereoAudio& audio, bool include_waveform);

} // namespace auramaster::dsp
