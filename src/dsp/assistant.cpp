#include "assistant.hpp"

#include <algorithm>
#include <cmath>
#include <cstdio>

namespace auramaster::dsp {

namespace {

std::vector<double> make_target_curve(const std::vector<std::pair<double, double>>& anchors) {
    const auto freqs = spectrum_freqs();
    std::vector<double> xs, ys;
    xs.reserve(anchors.size());
    ys.reserve(anchors.size());
    for (const auto& [hz, db] : anchors) {
        xs.push_back(std::log2(hz));
        ys.push_back(db);
    }
    std::vector<double> raw(freqs.size());
    for (size_t i = 0; i < freqs.size(); ++i) {
        raw[i] = interp_clamped(std::log2(freqs[i]), xs, ys);
    }
    auto smooth = gaussian_smooth_1d(raw, 1.4);

    double core_sum = 0.0;
    size_t core_cnt = 0;
    for (size_t i = 0; i < freqs.size(); ++i) {
        if (freqs[i] >= 60.0 && freqs[i] <= 12000.0) {
            core_sum += smooth[i];
            ++core_cnt;
        }
    }
    const double core_mean = core_sum / static_cast<double>(std::max<size_t>(1, core_cnt));
    for (double& v : smooth) v = round_n(v - core_mean, 2);
    return smooth;
}

struct BandDef {
    const char* name;
    double crest;
    double width;
    double corr;
    double rel;
};

std::map<std::string, BandMetrics> make_bands(const std::array<BandDef, 4>& defs) {
    std::map<std::string, BandMetrics> map;
    for (const auto& d : defs) {
        BandMetrics bm;
        bm.crest_db = d.crest;
        bm.stereo_width = d.width;
        bm.phase_correlation = d.corr;
        bm.relative_db = d.rel;
        map[d.name] = bm;
    }
    return map;
}

std::string fmt1(double v, bool show_sign = false) {
    char buf[32];
    std::snprintf(buf, sizeof(buf), show_sign ? "%+.1f" : "%.1f", v);
    return buf;
}

} // namespace

std::vector<GenrePreset> genre_presets() {
    auto freqs = spectrum_freqs();
    for (double& f : freqs) f = round_n(f, 1);

    std::vector<GenrePreset> list;

    {
        GenrePreset p;
        p.id = "modern_pop";
        p.name = "Modern Pop";
        p.description = "Polished radio/streaming pop with tight sub, present vocals, and crisp air.";
        p.integrated_lufs = -9.0;
        p.crest_factor_db = 9.5;
        p.stereo_width = 0.36;
        p.phase_correlation = 0.65;
        p.spectrum.freqs_hz = freqs;
        p.spectrum.relative_db = make_target_curve({
            {24.0, -6.0}, {50.0, 2.2}, {100.0, 1.5}, {250.0, -0.5}, {600.0, -0.6},
            {1500.0, 0.4}, {3500.0, 1.2}, {8000.0, 1.0}, {14000.0, 0.2}, {19500.0, -3.0},
        });
        p.bands = make_bands({{
            {"low", 8.5, 0.08, 0.96, 4.2},
            {"low_mid", 9.5, 0.26, 0.78, 0.5},
            {"high_mid", 10.0, 0.42, 0.58, -1.2},
            {"high", 10.5, 0.50, 0.48, -3.5},
        }});
        list.push_back(std::move(p));
    }

    {
        GenrePreset p;
        p.id = "hiphop_trap";
        p.name = "Hip-Hop / Trap";
        p.description = "Heavy, mono-locked 808 sub, clean midrange pocket, and sharp hi-hat sheen.";
        p.integrated_lufs = -8.5;
        p.crest_factor_db = 8.8;
        p.stereo_width = 0.34;
        p.phase_correlation = 0.70;
        p.spectrum.freqs_hz = freqs;
        p.spectrum.relative_db = make_target_curve({
            {24.0, -2.5}, {45.0, 4.2}, {90.0, 2.8}, {220.0, -1.2}, {600.0, -1.4},
            {1500.0, -0.2}, {3500.0, 0.8}, {8500.0, 1.5}, {14000.0, 0.6}, {19500.0, -2.5},
        });
        p.bands = make_bands({{
            {"low", 7.5, 0.05, 0.98, 6.0},
            {"low_mid", 9.0, 0.24, 0.80, -0.5},
            {"high_mid", 9.5, 0.40, 0.60, -1.8},
            {"high", 10.2, 0.52, 0.46, -3.7},
        }});
        list.push_back(std::move(p));
    }

    {
        GenrePreset p;
        p.id = "edm_club";
        p.name = "EDM / Club";
        p.description = "Maximum punch, wide supersaw highs, tight sub-bass, loud club-ready master.";
        p.integrated_lufs = -7.5;
        p.crest_factor_db = 8.0;
        p.stereo_width = 0.42;
        p.phase_correlation = 0.58;
        p.spectrum.freqs_hz = freqs;
        p.spectrum.relative_db = make_target_curve({
            {24.0, -4.0}, {50.0, 3.6}, {110.0, 2.0}, {260.0, -1.0}, {700.0, -1.0},
            {2000.0, 0.5}, {5000.0, 1.4}, {10000.0, 1.6}, {16000.0, 0.4}, {19500.0, -2.0},
        });
        p.bands = make_bands({{
            {"low", 7.0, 0.06, 0.97, 5.2},
            {"low_mid", 8.5, 0.30, 0.72, 0.0},
            {"high_mid", 8.8, 0.48, 0.50, -1.4},
            {"high", 9.2, 0.56, 0.42, -3.8},
        }});
        list.push_back(std::move(p));
    }

    {
        GenrePreset p;
        p.id = "indie_rock";
        p.name = "Indie / Rock";
        p.description = "Organic midrange punch, warm low-mids, natural transient dynamics.";
        p.integrated_lufs = -10.5;
        p.crest_factor_db = 10.8;
        p.stereo_width = 0.38;
        p.phase_correlation = 0.62;
        p.spectrum.freqs_hz = freqs;
        p.spectrum.relative_db = make_target_curve({
            {24.0, -9.0}, {55.0, 0.5}, {120.0, 1.5}, {300.0, 0.8}, {800.0, 0.4},
            {2000.0, 0.8}, {4500.0, 0.5}, {9000.0, -0.5}, {15000.0, -2.2}, {19500.0, -5.0},
        });
        p.bands = make_bands({{
            {"low", 10.0, 0.12, 0.92, 2.5},
            {"low_mid", 10.5, 0.32, 0.70, 1.6},
            {"high_mid", 11.0, 0.44, 0.55, -0.4},
            {"high", 11.5, 0.48, 0.50, -3.7},
        }});
        list.push_back(std::move(p));
    }

    {
        GenrePreset p;
        p.id = "acoustic_jazz";
        p.name = "Acoustic / Jazz";
        p.description = "Open dynamic range, silky natural timbre, transparent limiting.";
        p.integrated_lufs = -13.5;
        p.crest_factor_db = 13.5;
        p.stereo_width = 0.34;
        p.phase_correlation = 0.72;
        p.spectrum.freqs_hz = freqs;
        p.spectrum.relative_db = make_target_curve({
            {24.0, -12.0}, {60.0, -0.5}, {140.0, 1.0}, {350.0, 0.8}, {900.0, 0.4},
            {2200.0, 0.2}, {5500.0, -0.4}, {10000.0, -1.2}, {16000.0, -3.0}, {19500.0, -6.0},
        });
        p.bands = make_bands({{
            {"low", 12.5, 0.14, 0.90, 1.5},
            {"low_mid", 13.0, 0.28, 0.78, 1.8},
            {"high_mid", 13.8, 0.38, 0.66, 0.0},
            {"high", 14.2, 0.42, 0.60, -3.3},
        }});
        list.push_back(std::move(p));
    }

    {
        GenrePreset p;
        p.id = "streaming_balanced";
        p.name = "Streaming (-14 LUFS)";
        p.description = "Balanced tonal curve calibrated for Spotify, Apple Music, and YouTube.";
        p.integrated_lufs = -14.0;
        p.crest_factor_db = 11.5;
        p.stereo_width = 0.35;
        p.phase_correlation = 0.68;
        p.spectrum.freqs_hz = freqs;
        p.spectrum.relative_db = make_target_curve({
            {24.0, -7.0}, {55.0, 1.6}, {110.0, 1.2}, {280.0, -0.2}, {700.0, -0.3},
            {1800.0, 0.3}, {4000.0, 0.7}, {9000.0, 0.4}, {15000.0, -0.8}, {19500.0, -3.5},
        });
        p.bands = make_bands({{
            {"low", 10.5, 0.08, 0.95, 3.5},
            {"low_mid", 11.2, 0.26, 0.76, 0.8},
            {"high_mid", 11.8, 0.40, 0.60, -0.8},
            {"high", 12.0, 0.46, 0.52, -3.5},
        }});
        list.push_back(std::move(p));
    }

    return list;
}

std::optional<GenrePreset> find_preset(const std::string& id) {
    for (const auto& p : genre_presets()) {
        if (p.id == id) return p;
    }
    return std::nullopt;
}

MasteringParams default_mastering_params() {
    return MasteringParams{};
}

std::pair<MasteringParams, std::vector<AssistantInsight>> compute_assistant_settings(
    const TrackAnalysis& target,
    const TrackAnalysis& reference,
    const std::string& ref_label) {
    MasteringParams params = default_mastering_params();
    std::vector<AssistantInsight> insights;
    const auto freqs = spectrum_freqs();
    const size_t n = freqs.size();

    // 1. Match EQ curve calculation
    std::vector<double> tapered_diff(n, 0.0);
    for (size_t i = 0; i < n; ++i) {
        const double t_v = (i < target.spectrum.relative_db.size()) ? target.spectrum.relative_db[i] : 0.0;
        const double r_v = (i < reference.spectrum.relative_db.size()) ? reference.spectrum.relative_db[i] : 0.0;
        const double f = freqs[i];
        double taper = 1.0;
        if (f < 42.0) {
            taper = std::clamp((f - 20.0) / 22.0, 0.15, 1.0);
        } else if (f > 14500.0) {
            taper = std::clamp(1.0 - (f - 14500.0) / 7000.0, 0.2, 1.0);
        }
        tapered_diff[i] = (r_v - t_v) * taper;
    }

    auto smooth_diff = gaussian_smooth_1d(tapered_diff, 1.6);
    double core_sum = 0.0;
    size_t core_cnt = 0;
    for (size_t i = 0; i < n; ++i) {
        if (freqs[i] >= 60.0 && freqs[i] <= 12000.0) {
            core_sum += smooth_diff[i];
            ++core_cnt;
        }
    }
    const double core_mean = core_sum / static_cast<double>(std::max<size_t>(1, core_cnt));

    double core_sq = 0.0;
    for (size_t i = 0; i < n; ++i) {
        const double clamped = std::clamp(smooth_diff[i] - core_mean, -7.5, 7.5);
        smooth_diff[i] = round_n(clamped, 2);
        if (freqs[i] >= 60.0 && freqs[i] <= 12000.0) core_sq += clamped * clamped;
    }
    const double rms_err = std::sqrt(core_sq / static_cast<double>(std::max<size_t>(1, core_cnt)));
    params.match_eq.curve_db = smooth_diff;
    params.match_eq.amount = round_n(std::clamp(0.55 + 0.08 * rms_err, 0.55, 0.85), 2);

    auto mean_range = [&](double f_lo, double f_hi) {
        double s = 0.0;
        size_t c = 0;
        for (size_t i = 0; i < n; ++i) {
            if (freqs[i] >= f_lo && freqs[i] <= f_hi) {
                s += smooth_diff[i];
                ++c;
            }
        }
        return s / static_cast<double>(std::max<size_t>(1, c));
    };

    const double sub_delta = mean_range(35.0, 120.0);
    const double mid_delta = mean_range(250.0, 2000.0);
    const double air_delta = mean_range(4000.0, 15000.0);

    if (std::abs(sub_delta) >= 1.0) {
        const std::string dir = (sub_delta > 0.0) ? "lighter" : "heavier";
        const std::string act = (sub_delta > 0.0)
            ? ("boosting +" + fmt1(sub_delta) + " dB")
            : ("tightening " + fmt1(sub_delta) + " dB");
        insights.push_back({"Match EQ", "Low-end (35-120 Hz) is " + dir + " than " + ref_label + ": " + act + "."});
    }
    if (std::abs(mid_delta) >= 1.0) {
        const std::string dir = (mid_delta > 0.0) ? "scooped" : "forward";
        insights.push_back({"Match EQ", "Midrange is " + dir + " relative to " + ref_label + " (" + fmt1(mid_delta, true) + " dB correction)."});
    }
    if (std::abs(air_delta) >= 1.0) {
        const std::string dir = (air_delta > 0.0) ? "darker" : "brighter";
        insights.push_back({"Match EQ", "Highs/Air (>4 kHz) are " + dir + " than " + ref_label + " (" + fmt1(air_delta, true) + " dB shelf)."});
    }

    // 2. Multiband Dynamics
    const double crest_gap = target.crest_factor_db - reference.crest_factor_db;
    const double dyn_amount = std::clamp(0.25 + 0.08 * std::max(0.0, crest_gap), 0.15, 0.72);
    params.dynamics.amount = round_n(dyn_amount, 2);
    params.dynamics.punch = round_n(std::clamp(0.65 - 0.04 * std::max(0.0, crest_gap), 0.35, 0.75), 2);

    for (const char* b : kBandNames) {
        const double tc = target.bands.count(b) ? target.bands.at(b).crest_db : 10.0;
        const double rc = reference.bands.count(b) ? reference.bands.at(b).crest_db : 10.0;
        const double drive = std::clamp(0.25 + 0.10 * (tc - rc), 0.05, 0.85);
        params.dynamics.band_drive[b] = round_n(drive, 2);
    }

    if (crest_gap > 1.5) {
        insights.push_back({
            "Dynamics",
            "Track has " + fmt1(crest_gap) + " dB higher crest factor than " + ref_label +
                ", applying multiband glue (" + std::to_string(static_cast<int>(std::round(dyn_amount * 100.0))) + "%).",
        });
    } else if (crest_gap < -1.5) {
        insights.push_back({
            "Dynamics",
            "Track is already denser than " + ref_label + ", keeping compression light to preserve punch.",
        });
    }

    // 3. 4-Band Mid/Side Stereo Imager
    for (const char* b : kBandNames) {
        const double tw = target.bands.count(b) ? target.bands.at(b).stereo_width : 0.2;
        const double rw = reference.bands.count(b) ? reference.bands.at(b).stereo_width : 0.2;
        const double t_corr = target.bands.count(b) ? target.bands.at(b).phase_correlation : 0.8;
        double delta = rw - tw;
        if (std::string(b) == "low") {
            delta = std::clamp(delta, -0.5, 0.05);
        } else if (t_corr < 0.20 && delta > 0.0) {
            delta = 0.0;
        } else {
            delta = std::clamp(delta * 2.2, -0.55, 0.55);
        }
        params.imager.band_width[b] = round_n(delta, 2);
    }
    const double low_w = target.bands.count("low") ? target.bands.at("low").stereo_width : 0.08;
    params.imager.mono_bass_hz = (low_w > 0.12) ? 120.0 : 95.0;

    const double hi_w_delta = 0.5 * (params.imager.band_width["high_mid"] + params.imager.band_width["high"]);
    if (std::abs(hi_w_delta) >= 0.08) {
        const std::string verb = (hi_w_delta > 0.0) ? "Widening" : "Focusing";
        char buf[128];
        std::snprintf(buf, sizeof(buf), "%s upper stereo image (%+.0f%%) and locking sub mono below %d Hz.",
                      verb.c_str(), hi_w_delta * 100.0, static_cast<int>(std::round(params.imager.mono_bass_hz)));
        insights.push_back({"Imager", buf});
    }

    // 4. Harmonic Exciter
    const double exc_amt = std::clamp(0.12 + 0.04 * std::max(0.0, crest_gap) + 0.03 * std::max(0.0, air_delta), 0.08, 0.42);
    params.exciter.amount = round_n(exc_amt, 2);
    if (air_delta > 1.8) {
        params.exciter.mode = "crisp";
    } else if (sub_delta > 1.5) {
        params.exciter.mode = "tube";
    } else {
        params.exciter.mode = "tape";
    }

    // 5. Maximizer / Loudness Target
    const double target_lufs = round_n(std::clamp(reference.integrated_lufs, -16.0, -7.0), 1);
    params.maximizer.target_lufs = target_lufs;
    params.maximizer.ceiling_dbtp = -1.0;
    params.maximizer.release_ms = (target_lufs > -9.0) ? 70.0 : 95.0;
    params.maximizer.soft_clip = round_n(std::clamp(0.10 + 0.03 * std::max(0.0, target_lufs + 11.0), 0.08, 0.28), 2);

    const double lufs_diff = target_lufs - target.integrated_lufs;
    insights.push_back({
        "Maximizer",
        "Targeting " + fmt1(target_lufs) + " LUFS (" + fmt1(lufs_diff, true) +
            " LU from input " + fmt1(target.integrated_lufs) + " LUFS) with -1.0 dBTP true-peak ceiling.",
    });

    return {std::move(params), std::move(insights)};
}

} // namespace auramaster::dsp
