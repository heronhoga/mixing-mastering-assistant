#pragma once

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <vector>

namespace auramaster::dsp {

inline constexpr double kEps = 1e-12;
inline constexpr double kPi = 3.14159265358979323846;
inline constexpr double kSqrt2 = 1.41421356237309504880;

inline constexpr std::array<double, 3> kBandEdges = {120.0, 700.0, 4000.0};
inline constexpr std::array<const char*, 4> kBandNames = {"low", "low_mid", "high_mid", "high"};
inline constexpr std::array<const char*, 4> kBandLabels = {
    "Sub / Bass (<120Hz)",
    "Low-Mid (120-700Hz)",
    "High-Mid (700-4kHz)",
    "High / Air (>4kHz)",
};
inline constexpr std::array<const char*, 4> kStemNames = {"vocals", "drums", "bass", "other"};

struct StereoAudio {
    std::vector<double> left;
    std::vector<double> right;
    uint32_t sr = 44100;

    static StereoAudio zeros(size_t len, uint32_t sample_rate) {
        return StereoAudio{std::vector<double>(len, 0.0), std::vector<double>(len, 0.0), sample_rate};
    }

    size_t size() const { return std::min(left.size(), right.size()); }
    bool empty() const { return size() == 0; }

    void sanitize() {
        for (double& x : left) {
            if (!std::isfinite(x)) x = 0.0;
        }
        for (double& x : right) {
            if (!std::isfinite(x)) x = 0.0;
        }
    }
};

inline std::vector<double> spectrum_freqs() {
    constexpr size_t n = 64;
    constexpr double f_min = 24.0;
    constexpr double f_max = 19500.0;
    const double ratio = std::log(f_max / f_min);
    std::vector<double> freqs(n);
    for (size_t i = 0; i < n; ++i) {
        freqs[i] = f_min * std::exp(ratio * static_cast<double>(i) / static_cast<double>(n - 1));
    }
    return freqs;
}

inline double round_n(double v, int decimals) {
    const double p = std::pow(10.0, decimals);
    return std::round(v * p) / p;
}

inline std::vector<double> gaussian_smooth_1d(const std::vector<double>& data, double sigma) {
    const size_t n = data.size();
    if (n == 0 || sigma <= 1e-4) return data;

    const int radius = std::max(1, static_cast<int>(std::ceil(sigma * 3.5)));
    const size_t klen = static_cast<size_t>(2 * radius + 1);
    std::vector<double> kernel(klen);
    const double inv_2s2 = 1.0 / (2.0 * sigma * sigma);
    double sum = 0.0;
    for (int i = -radius; i <= radius; ++i) {
        const double w = std::exp(-static_cast<double>(i * i) * inv_2s2);
        kernel[static_cast<size_t>(i + radius)] = w;
        sum += w;
    }
    for (double& w : kernel) w /= sum;

    std::vector<double> out(n, 0.0);
    const int n_int = static_cast<int>(n);
    for (int i = 0; i < n_int; ++i) {
        double acc = 0.0;
        for (int k = -radius; k <= radius; ++k) {
            const int idx = std::clamp(i + k, 0, n_int - 1);
            acc += data[static_cast<size_t>(idx)] * kernel[static_cast<size_t>(k + radius)];
        }
        out[static_cast<size_t>(i)] = acc;
    }
    return out;
}

inline double interp_clamped(double x, const std::vector<double>& xs, const std::vector<double>& ys) {
    if (xs.empty()) return 0.0;
    if (x <= xs.front()) return ys.front();
    if (x >= xs.back()) return ys.back();
    auto it = std::lower_bound(xs.begin(), xs.end(), x);
    size_t i1 = static_cast<size_t>(std::distance(xs.begin(), it));
    if (i1 >= xs.size()) i1 = xs.size() - 1;
    const size_t i0 = i1 > 0 ? i1 - 1 : 0;
    const double denom = std::max(kEps, xs[i1] - xs[i0]);
    const double t = (x - xs[i0]) / denom;
    return ys[i0] * (1.0 - t) + ys[i1] * t;
}

struct BandMetrics {
    std::string label;
    std::optional<double> rms_db;
    std::optional<double> peak_db;
    double crest_db = 10.0;
    double stereo_width = 0.2;
    double phase_correlation = 0.8;
    double relative_db = 0.0;
};

struct SpectrumData {
    std::vector<double> freqs_hz;
    std::vector<double> relative_db;
    std::vector<double> absolute_db;
};

struct TrackAnalysis {
    std::optional<uint32_t> sample_rate;
    std::optional<double> duration_sec;
    double integrated_lufs = -14.0;
    std::optional<double> short_term_max_lufs;
    std::optional<double> loudness_range_lra;
    std::optional<double> true_peak_dbtp;
    std::optional<double> sample_peak_dbfs;
    std::optional<double> rms_dbfs;
    double crest_factor_db = 10.0;
    double stereo_width = 0.35;
    double phase_correlation = 0.7;
    SpectrumData spectrum;
    std::map<std::string, BandMetrics> bands;
    std::vector<double> waveform;
};

struct GenrePreset {
    std::string id;
    std::string name;
    std::string description;
    double integrated_lufs = -9.0;
    double crest_factor_db = 9.5;
    double stereo_width = 0.36;
    double phase_correlation = 0.65;
    SpectrumData spectrum;
    std::map<std::string, BandMetrics> bands;

    TrackAnalysis to_analysis() const {
        TrackAnalysis a;
        a.integrated_lufs = integrated_lufs;
        a.true_peak_dbtp = -1.0;
        a.crest_factor_db = crest_factor_db;
        a.stereo_width = stereo_width;
        a.phase_correlation = phase_correlation;
        a.spectrum = spectrum;
        a.bands = bands;
        return a;
    }
};

struct MatchEqParams {
    bool enabled = true;
    double amount = 0.75;
    double smoothing = 1.2;
    double low_cut_hz = 28.0;
    std::string phase_mode = "minimum"; // "minimum" | "linear"
    std::vector<double> curve_db = std::vector<double>(64, 0.0);
    double low_trim_db = 0.0;
    double low_mid_trim_db = 0.0;
    double high_mid_trim_db = 0.0;
    double high_trim_db = 0.0;
};

struct DynamicsParams {
    bool enabled = true;
    double amount = 0.35;
    double punch = 0.55;
    std::map<std::string, double> band_drive = {
        {"low", 0.35}, {"low_mid", 0.30}, {"high_mid", 0.30}, {"high", 0.25}
    };
};

struct ImagerParams {
    bool enabled = true;
    double amount = 0.70;
    double mono_bass_hz = 110.0;
    std::map<std::string, double> band_width = {
        {"low", 0.0}, {"low_mid", 0.0}, {"high_mid", 0.0}, {"high", 0.0}
    };
};

struct ExciterParams {
    bool enabled = true;
    double amount = 0.18;
    std::string mode = "tape"; // "tape" | "tube" | "crisp"
};

struct MaximizerParams {
    bool enabled = true;
    double target_lufs = -10.5;
    double ceiling_dbtp = -1.0;
    double release_ms = 85.0;
    double soft_clip = 0.20;
};

struct MasteringParams {
    MatchEqParams match_eq;
    DynamicsParams dynamics;
    ImagerParams imager;
    ExciterParams exciter;
    MaximizerParams maximizer;
};

struct AssistantInsight {
    std::string module;
    std::string message;
};

struct ABGains {
    double master_db = 0.0;
    double target_db = 0.0;
    double reference_db = 0.0;
};

struct StemStrip {
    std::string name;
    double gain_db = 0.0;
    double pan = 0.0;
    double low_db = 0.0;
    double mid_db = 0.0;
    double high_db = 0.0;
    double comp = 0.0;
    bool mute = false;
    bool solo = false;
};

} // namespace auramaster::dsp
