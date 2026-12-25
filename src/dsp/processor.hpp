#pragma once

#include "types.hpp"
#include <utility>

namespace auramaster::dsp {

StereoAudio apply_match_eq(const StereoAudio& audio, const MatchEqParams& cfg);
StereoAudio compress_band(const StereoAudio& band, double drive, double punch);
StereoAudio apply_multiband_dynamics(const StereoAudio& audio, const DynamicsParams& cfg);
StereoAudio apply_stereo_imager(const StereoAudio& audio, const ImagerParams& cfg);
StereoAudio apply_exciter(const StereoAudio& audio, const ExciterParams& cfg);
std::pair<StereoAudio, double> apply_maximizer(const StereoAudio& audio, const MaximizerParams& cfg);
std::pair<StereoAudio, double> process_master(const StereoAudio& audio, const MasteringParams& params);

} // namespace auramaster::dsp
