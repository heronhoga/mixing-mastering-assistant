#pragma once

#include "types.hpp"
#include <array>
#include <utility>
#include <vector>

namespace auramaster::dsp {

struct BiquadCoeffs {
    double b0 = 1.0;
    double b1 = 0.0;
    double b2 = 0.0;
    double a1 = 0.0;
    double a2 = 0.0;

    static BiquadCoeffs butter2_lp(double fc, double sr);
    static BiquadCoeffs butter2_hp(double fc, double sr);
    static BiquadCoeffs allpass2(double fc, double sr);
    static std::array<BiquadCoeffs, 2> k_weighting_pair(double sr);
};

std::vector<double> filter_mono_cascade(const std::vector<double>& input,
                                        const std::vector<BiquadCoeffs>& stages);

StereoAudio filter_stereo_cascade(const StereoAudio& audio,
                                  const std::vector<BiquadCoeffs>& stages);

std::pair<StereoAudio, StereoAudio> lr4_split_stereo(const StereoAudio& audio, double fc);

std::array<StereoAudio, 4> split_lr4_4bands(const StereoAudio& audio);

} // namespace auramaster::dsp
