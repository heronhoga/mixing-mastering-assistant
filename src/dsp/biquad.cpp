#include "biquad.hpp"

#include <algorithm>
#include <cmath>
#include <future>

namespace auramaster::dsp {

BiquadCoeffs BiquadCoeffs::butter2_lp(double fc, double sr) {
    const double fc_clamped = std::clamp(fc, 10.0, sr * 0.48);
    const double k = std::tan(kPi * fc_clamped / sr);
    const double norm = 1.0 / (1.0 + kSqrt2 * k + k * k);
    const double b0 = k * k * norm;
    return BiquadCoeffs{
        b0,
        2.0 * b0,
        b0,
        2.0 * (k * k - 1.0) * norm,
        (1.0 - kSqrt2 * k + k * k) * norm,
    };
}

BiquadCoeffs BiquadCoeffs::butter2_hp(double fc, double sr) {
    const double fc_clamped = std::clamp(fc, 10.0, sr * 0.48);
    const double k = std::tan(kPi * fc_clamped / sr);
    const double norm = 1.0 / (1.0 + kSqrt2 * k + k * k);
    return BiquadCoeffs{
        norm,
        -2.0 * norm,
        norm,
        2.0 * (k * k - 1.0) * norm,
        (1.0 - kSqrt2 * k + k * k) * norm,
    };
}

BiquadCoeffs BiquadCoeffs::allpass2(double fc, double sr) {
    const double fc_clamped = std::clamp(fc, 10.0, sr * 0.48);
    const double k = std::tan(kPi * fc_clamped / sr);
    const double norm = 1.0 / (1.0 + kSqrt2 * k + k * k);
    const double b0 = (1.0 - kSqrt2 * k + k * k) * norm;
    const double b1 = 2.0 * (k * k - 1.0) * norm;
    return BiquadCoeffs{b0, b1, 1.0, b1, b0};
}

std::array<BiquadCoeffs, 2> BiquadCoeffs::k_weighting_pair(double sr) {
    const double f0 = 1681.974450955533;
    const double g = 3.999843853973347;
    const double q = 0.7071752369554196;
    const double k = std::tan(kPi * f0 / sr);
    const double vh = std::pow(10.0, g / 20.0);
    const double vb = std::pow(vh, 0.4996667741545416);
    const double a0 = 1.0 + k / q + k * k;
    const BiquadCoeffs stage1{
        (vh + vb * k / q + k * k) / a0,
        2.0 * (k * k - vh) / a0,
        (vh - vb * k / q + k * k) / a0,
        2.0 * (k * k - 1.0) / a0,
        (1.0 - k / q + k * k) / a0,
    };

    const double f0_hp = 38.13547087602444;
    const double q_hp = 0.5003270373238773;
    const double k_hp = std::tan(kPi * f0_hp / sr);
    const double a0_hp = 1.0 + k_hp / q_hp + k_hp * k_hp;
    const BiquadCoeffs stage2{
        1.0 / a0_hp,
        -2.0 / a0_hp,
        1.0 / a0_hp,
        2.0 * (k_hp * k_hp - 1.0) / a0_hp,
        (1.0 - k_hp / q_hp + k_hp * k_hp) / a0_hp,
    };

    return {stage1, stage2};
}

std::vector<double> filter_mono_cascade(const std::vector<double>& input,
                                        const std::vector<BiquadCoeffs>& stages) {
    std::vector<double> buf = input;
    for (const auto& c : stages) {
        double z1 = 0.0;
        double z2 = 0.0;
        for (double& sample : buf) {
            const double x = sample;
            const double y = c.b0 * x + z1;
            z1 = c.b1 * x - c.a1 * y + z2;
            z2 = c.b2 * x - c.a2 * y;
            sample = y;
        }
    }
    return buf;
}

StereoAudio filter_stereo_cascade(const StereoAudio& audio,
                                  const std::vector<BiquadCoeffs>& stages) {
    auto fut_r = std::async(std::launch::async, [&]() {
        return filter_mono_cascade(audio.right, stages);
    });
    auto left = filter_mono_cascade(audio.left, stages);
    return StereoAudio{std::move(left), fut_r.get(), audio.sr};
}

std::pair<StereoAudio, StereoAudio> lr4_split_stereo(const StereoAudio& audio, double fc) {
    const double sr = static_cast<double>(audio.sr);
    const auto lp = BiquadCoeffs::butter2_lp(fc, sr);
    const auto hp = BiquadCoeffs::butter2_hp(fc, sr);
    const std::vector<BiquadCoeffs> lp_pair = {lp, lp};
    const std::vector<BiquadCoeffs> hp_pair = {hp, hp};

    auto fut_hi = std::async(std::launch::async, [&]() {
        return filter_stereo_cascade(audio, hp_pair);
    });
    auto lo = filter_stereo_cascade(audio, lp_pair);
    return {std::move(lo), fut_hi.get()};
}

std::array<StereoAudio, 4> split_lr4_4bands(const StereoAudio& audio) {
    const double f1 = kBandEdges[0];
    const double f2 = kBandEdges[1];
    const double f3 = kBandEdges[2];
    const double sr = static_cast<double>(audio.sr);
    const std::vector<BiquadCoeffs> ap_f1 = {BiquadCoeffs::allpass2(f1, sr)};
    const std::vector<BiquadCoeffs> ap_f3 = {BiquadCoeffs::allpass2(f3, sr)};

    auto [lower_half, upper_half] = lr4_split_stereo(audio, f2);

    auto fut_upper = std::async(std::launch::async, [&]() {
        auto aligned = filter_stereo_cascade(upper_half, ap_f1);
        return lr4_split_stereo(aligned, f3);
    });

    auto lower_aligned = filter_stereo_cascade(lower_half, ap_f3);
    auto [low, low_mid] = lr4_split_stereo(lower_aligned, f1);
    auto [high_mid, high] = fut_upper.get();

    return {std::move(low), std::move(low_mid), std::move(high_mid), std::move(high)};
}

} // namespace auramaster::dsp
