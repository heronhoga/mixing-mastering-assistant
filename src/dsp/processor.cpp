#include "processor.hpp"
#include "analyzer.hpp"
#include "biquad.hpp"
#include "fft.hpp"

#include <algorithm>
#include <cmath>
#include <deque>
#include <future>
#include <numeric>

namespace auramaster::dsp {

namespace {

std::vector<double> oaconvolve_mono(const std::vector<double>& signal, const std::vector<double>& h) {
    const size_t n = signal.size();
    const size_t m = h.size();
    if (n == 0 || m == 0) return {};
    const size_t out_len = n + m - 1;
    const size_t block_size = std::max<size_t>(4096, m);
    const size_t n_fft = next_power_of_two(block_size + m - 1);
    const double inv_scale = 1.0 / static_cast<double>(n_fft);

    std::vector<Complex> h_fft(n_fft, Complex(0.0, 0.0));
    for (size_t i = 0; i < m; ++i) h_fft[i] = Complex(h[i], 0.0);
    fft_inplace(h_fft, false);

    std::vector<double> out(out_len, 0.0);
    std::vector<Complex> buf(n_fft);

    for (size_t pos = 0; pos < n; pos += block_size) {
        const size_t len = std::min(block_size, n - pos);
        for (size_t i = 0; i < len; ++i) buf[i] = Complex(signal[pos + i], 0.0);
        for (size_t i = len; i < n_fft; ++i) buf[i] = Complex(0.0, 0.0);
        fft_inplace(buf, false);
        for (size_t i = 0; i < n_fft; ++i) buf[i] *= h_fft[i];
        fft_inplace(buf, true);

        const size_t write_len = std::min(len + m - 1, out_len - pos);
        for (size_t i = 0; i < write_len; ++i) {
            out[pos + i] += buf[i].real() * inv_scale;
        }
    }
    return out;
}

std::vector<double> build_match_eq_fir(uint32_t sr, const MatchEqParams& cfg, size_t num_taps) {
    const auto freqs = spectrum_freqs();
    const size_t n_spec = freqs.size();
    std::vector<double> eff_curve(n_spec, 0.0);
    for (size_t i = 0; i < n_spec; ++i) {
        const double v = (i < cfg.curve_db.size()) ? cfg.curve_db[i] : 0.0;
        eff_curve[i] = v * cfg.amount;
    }
    if (cfg.smoothing > 0.05) {
        eff_curve = gaussian_smooth_1d(eff_curve, cfg.smoothing);
    }

    std::vector<double> log_f(n_spec);
    for (size_t i = 0; i < n_spec; ++i) log_f[i] = std::log2(freqs[i]);

    const double lf120 = std::log2(120.0);
    const double lf320 = std::log2(320.0);
    const double lf1800 = std::log2(1800.0);
    const double lf4500 = std::log2(4500.0);

    std::vector<double> total_db(n_spec, 0.0);
    for (size_t i = 0; i < n_spec; ++i) {
        const double lf = log_f[i];
        const double low_w = 1.0 / (1.0 + std::exp((lf - lf120) * 2.5));
        const double lm_w = std::exp(-0.5 * std::pow((lf - lf320) / 0.85, 2));
        const double hm_w = std::exp(-0.5 * std::pow((lf - lf1800) / 0.90, 2));
        const double hi_w = 1.0 / (1.0 + std::exp(-(lf - lf4500) * 2.5));

        total_db[i] = std::clamp(
            eff_curve[i] + cfg.low_trim_db * low_w + cfg.low_mid_trim_db * lm_w +
                cfg.high_mid_trim_db * hm_w + cfg.high_trim_db * hi_w,
            -12.0, 12.0);
    }

    constexpr size_t n_fft = 4096;
    constexpr size_t half_fft = n_fft / 2;
    const double sr_f = static_cast<double>(sr);
    const double inv_scale = 1.0 / static_cast<double>(n_fft);

    std::vector<double> mag_half(half_fft + 1, 1.0);
    for (size_t k = 1; k <= half_fft; ++k) {
        const double f = static_cast<double>(k) * sr_f / static_cast<double>(n_fft);
        const double db = interp_clamped(std::log2(std::max(10.0, f)), log_f, total_db);
        mag_half[k] = std::pow(10.0, db / 20.0);
    }

    if (cfg.phase_mode == "linear") {
        std::vector<Complex> spec(n_fft, Complex(0.0, 0.0));
        for (size_t k = 0; k <= half_fft; ++k) {
            spec[k] = Complex(mag_half[k], 0.0);
            if (k > 0 && k < half_fft) spec[n_fft - k] = Complex(mag_half[k], 0.0);
        }
        fft_inplace(spec, true);
        const size_t half_taps = num_taps / 2;
        std::vector<double> h(num_taps, 0.0);
        for (size_t i = 0; i < num_taps; ++i) {
            const size_t shifted_idx = (n_fft + i - half_taps) % n_fft;
            const double win = 0.5 * (1.0 - std::cos(2.0 * kPi * static_cast<double>(i) / static_cast<double>(num_taps - 1)));
            h[i] = spec[shifted_idx].real() * inv_scale * win;
        }
        return h;
    }

    // Real-Cepstrum Minimum-Phase FIR synthesis
    std::vector<Complex> log_spec(n_fft, Complex(0.0, 0.0));
    for (size_t k = 0; k <= half_fft; ++k) {
        const double lm = std::log(std::max(1e-6, mag_half[k]));
        log_spec[k] = Complex(lm, 0.0);
        if (k > 0 && k < half_fft) log_spec[n_fft - k] = Complex(lm, 0.0);
    }
    fft_inplace(log_spec, true);

    std::vector<Complex> cep(n_fft, Complex(0.0, 0.0));
    cep[0] = Complex(log_spec[0].real() * inv_scale, 0.0);
    for (size_t k = 1; k < half_fft; ++k) {
        cep[k] = Complex(2.0 * log_spec[k].real() * inv_scale, 0.0);
    }
    cep[half_fft] = Complex(log_spec[half_fft].real() * inv_scale, 0.0);

    fft_inplace(cep, false);
    for (auto& c : cep) c = std::exp(c);
    fft_inplace(cep, true);

    std::vector<double> h_min(num_taps, 0.0);
    for (size_t i = 0; i < num_taps; ++i) h_min[i] = cep[i].real() * inv_scale;
    const size_t fade_len = std::max<size_t>(16, num_taps / 8);
    const size_t fade_start = num_taps - fade_len;
    for (size_t i = 0; i < fade_len; ++i) {
        const double t = static_cast<double>(i) / static_cast<double>(fade_len - 1);
        h_min[fade_start + i] *= 0.5 * (1.0 + std::cos(kPi * t));
    }
    return h_min;
}

std::vector<double> sliding_max_centered(const std::vector<double>& input, size_t half_win) {
    const size_t n = input.size();
    if (n == 0) return {};
    std::vector<double> out(n, 0.0);
    std::deque<size_t> dq;
    size_t pushed = 0;

    for (size_t i = 0; i < n; ++i) {
        const size_t r = std::min(n - 1, i + half_win);
        while (pushed <= r) {
            const double val = input[pushed];
            while (!dq.empty() && input[dq.back()] <= val) {
                dq.pop_back();
            }
            dq.push_back(pushed);
            ++pushed;
        }
        const size_t l = (i > half_win) ? (i - half_win) : 0;
        while (!dq.empty() && dq.front() < l) {
            dq.pop_front();
        }
        out[i] = input[dq.front()];
    }
    return out;
}

std::vector<double> boxcar_smooth_1d(const std::vector<double>& data, size_t half_win) {
    const size_t n = data.size();
    if (n == 0 || half_win == 0) return data;
    std::vector<double> prefix(n + 1, 0.0);
    double acc = 0.0;
    for (size_t i = 0; i < n; ++i) {
        acc += data[i];
        prefix[i + 1] = acc;
    }
    const double inv_w = 1.0 / static_cast<double>(2 * half_win + 1);
    const double first = data.front();
    const double last = data.back();
    std::vector<double> out(n, 0.0);
    for (size_t i = 0; i < n; ++i) {
        const size_t lo = (i > half_win) ? (i - half_win) : 0;
        const size_t hi = std::min(n - 1, i + half_win);
        const size_t left_pad = (half_win > i) ? (half_win - i) : 0;
        const size_t right_pad = (i + half_win > n - 1) ? (i + half_win - (n - 1)) : 0;
        const double s = (prefix[hi + 1] - prefix[lo]) +
                         static_cast<double>(left_pad) * first +
                         static_cast<double>(right_pad) * last;
        out[i] = s * inv_w;
    }
    return out;
}

StereoAudio lookahead_limit_pass(const StereoAudio& audio,
                                 double limit_ceil,
                                 double release_ms,
                                 double lookahead_ms) {
    const size_t n = audio.size();
    if (n == 0) return audio;
    const double sr = static_cast<double>(audio.sr);

    const auto tp_env = true_peak_envelope_stereo(audio, limit_ceil * 0.35);
    const size_t la_samples = std::max<size_t>(6, static_cast<size_t>(std::round(lookahead_ms * 0.001 * sr)));
    const auto peak_env = sliding_max_centered(tp_env, la_samples);

    std::vector<double> needed(n);
    for (size_t i = 0; i < n; ++i) {
        needed[i] = std::min(1.0, limit_ceil / std::max(kEps, peak_env[i]));
    }

    const double rel_alpha = std::exp(-1.0 / std::max(1.0, (release_ms / 1000.0) * sr));
    const double one_m_ra = 1.0 - rel_alpha;
    double g_state = 1.0;
    std::vector<double> gain(n, 1.0);
    for (size_t i = 0; i < n; ++i) {
        if (needed[i] < g_state) {
            g_state = needed[i];
        } else {
            g_state = one_m_ra * needed[i] + rel_alpha * g_state;
        }
        gain[i] = g_state;
    }

    // 3-pass B-spline smoothing with total support 3*r <= la_samples guarantees C1 continuity
    // and smooth_gain[t] * tp_env[t] <= limit_ceil everywhere without clipping discontinuities.
    const size_t r = std::max<size_t>(1, la_samples / 3);
    const auto s1 = boxcar_smooth_1d(gain, r);
    const auto s2 = boxcar_smooth_1d(s1, r);
    const auto smooth_gain = boxcar_smooth_1d(s2, r);

    StereoAudio out = StereoAudio::zeros(n, audio.sr);
    for (size_t i = 0; i < n; ++i) {
        const double g = smooth_gain[i];
        out.left[i] = audio.left[i] * g;
        out.right[i] = audio.right[i] * g;
    }
    return out;
}

StereoAudio lookahead_limit(const StereoAudio& audio,
                            double ceiling_lin,
                            double release_ms,
                            double soft_clip) {
    const size_t n = audio.size();
    if (n == 0) return audio;

    // 1. Primary 5ms 4x-true-peak lookahead limiter handles all gain reduction cleanly.
    const double limit_ceil = (soft_clip > 0.01) ? ceiling_lin * (1.0 + 0.12 * soft_clip) : ceiling_lin;
    StereoAudio limited = lookahead_limit_pass(audio, limit_ceil, release_ms, 5.0);

    // 2. Gentle post-limiter transient soft-clipper only rounds top crests (+0..+1 dB).
    if (soft_clip > 0.01) {
        const double knee_start = ceiling_lin * (1.0 - 0.12 * soft_clip);
        const double span = std::max(1e-6, ceiling_lin - knee_start);
        auto clip_fn = [&](double x) {
            const double a = std::abs(x);
            if (a > knee_start) {
                const double shaped = knee_start + span * std::tanh((a - knee_start) / span);
                return (x >= 0.0 ? 1.0 : -1.0) * shaped;
            }
            return x;
        };
        for (size_t i = 0; i < n; ++i) {
            limited.left[i] = clip_fn(limited.left[i]);
            limited.right[i] = clip_fn(limited.right[i]);
        }
    }

    // 3. 4x oversampled True-Peak brickwall safety guard.
    const double max_tp = measure_true_peak_linear(limited);
    if (max_tp > ceiling_lin * 1.005) {
        limited = lookahead_limit_pass(limited, ceiling_lin * 0.996, std::max(20.0, release_ms * 0.5), 2.5);
    }
    const double final_tp = measure_true_peak_linear(limited);
    if (final_tp > ceiling_lin) {
        const double trim = ceiling_lin / (final_tp + 1e-9);
        for (size_t i = 0; i < n; ++i) {
            limited.left[i] *= trim;
            limited.right[i] *= trim;
        }
    }
    return limited;
}

} // namespace

StereoAudio apply_match_eq(const StereoAudio& audio, const MatchEqParams& cfg) {
    if (!cfg.enabled || audio.empty()) return audio;
    const size_t n = audio.size();
    StereoAudio out = audio;

    double mean_l = 0.0, mean_r = 0.0;
    for (size_t i = 0; i < n; ++i) {
        mean_l += out.left[i];
        mean_r += out.right[i];
    }
    mean_l /= static_cast<double>(n);
    mean_r /= static_cast<double>(n);
    for (size_t i = 0; i < n; ++i) {
        out.left[i] -= mean_l;
        out.right[i] -= mean_r;
    }

    if (cfg.low_cut_hz >= 15.0) {
        const auto hp = BiquadCoeffs::butter2_hp(std::min(120.0, cfg.low_cut_hz), static_cast<double>(out.sr));
        out = filter_stereo_cascade(out, {hp});
    }

    double max_curve = 0.0;
    for (double v : cfg.curve_db) max_curve = std::max(max_curve, std::abs(v));
    const bool has_eq = (std::abs(cfg.amount) > 1e-4 && max_curve > 0.05) ||
                        std::abs(cfg.low_trim_db) > 0.05 ||
                        std::abs(cfg.low_mid_trim_db) > 0.05 ||
                        std::abs(cfg.high_mid_trim_db) > 0.05 ||
                        std::abs(cfg.high_trim_db) > 0.05;
    if (!has_eq) return out;

    constexpr size_t num_taps = 2049;
    const auto h = build_match_eq_fir(out.sr, cfg, num_taps);

    auto fut_r = std::async(std::launch::async, [&]() { return oaconvolve_mono(out.right, h); });
    auto conv_l = oaconvolve_mono(out.left, h);
    auto conv_r = fut_r.get();

    const size_t offset = (cfg.phase_mode == "linear") ? (num_taps - 1) / 2 : 0;
    StereoAudio res;
    res.sr = out.sr;
    res.left.assign(conv_l.begin() + static_cast<ptrdiff_t>(offset),
                    conv_l.begin() + static_cast<ptrdiff_t>(offset + n));
    res.right.assign(conv_r.begin() + static_cast<ptrdiff_t>(offset),
                     conv_r.begin() + static_cast<ptrdiff_t>(offset + n));
    return res;
}

StereoAudio compress_band(const StereoAudio& band, double drive, double punch) {
    if (drive <= 0.01 || band.empty()) return band;
    const size_t n = band.size();
    const double sr = static_cast<double>(band.sr);

    std::vector<double> det_sq(n);
    double sum_sq = 0.0;
    for (size_t i = 0; i < n; ++i) {
        const double p = 0.5 * (band.left[i] * band.left[i] + band.right[i] * band.right[i]);
        det_sq[i] = p;
        sum_sq += p;
    }
    const double rms_val = std::sqrt(sum_sq / static_cast<double>(n) + kEps);
    const double rms_db = 20.0 * std::log10(std::max(kEps, rms_val));

    const double thresh_db = rms_db + (5.5 - 9.0 * drive);
    const double ratio = 1.4 + 2.6 * drive;
    const double knee_db = 6.0;
    const double half_k = 0.5 * knee_db;
    const double slope = 1.0 / ratio - 1.0;

    const double tau_ms = 12.0 + 38.0 * punch;
    const double alpha = std::exp(-1.0 / std::max(1.0, (tau_ms / 1000.0) * sr));
    const double one_m_a = 1.0 - alpha;

    const double rel_alpha = std::exp(-1.0 / std::max(1.0, 0.085 * sr));
    const double one_m_ra = 1.0 - rel_alpha;

    double env = 0.0;
    double gr_smooth = 0.0;
    StereoAudio out = StereoAudio::zeros(n, band.sr);
    double out_sq = 0.0;

    for (size_t i = 0; i < n; ++i) {
        env = one_m_a * det_sq[i] + alpha * env;
        const double env_db = 10.0 * std::log10(std::max(kEps, env));
        const double over = env_db - thresh_db;
        double gr_db = 0.0;
        if (over <= -half_k) {
            gr_db = 0.0;
        } else if (over < half_k) {
            const double d = over + half_k;
            gr_db = (slope * d * d) / (2.0 * knee_db);
        } else {
            gr_db = slope * over;
        }
        gr_smooth = std::clamp(one_m_ra * gr_db + rel_alpha * gr_smooth, -9.0, 0.0);
        const double g = std::pow(10.0, gr_smooth / 20.0);
        const double l = band.left[i] * g;
        const double r = band.right[i] * g;
        out.left[i] = l;
        out.right[i] = r;
        out_sq += 0.5 * (l * l + r * r);
    }

    const double out_rms = std::sqrt(out_sq / static_cast<double>(n) + kEps);
    const double makeup = std::min(2.5, rms_val / std::max(kEps, out_rms));
    for (size_t i = 0; i < n; ++i) {
        out.left[i] *= makeup;
        out.right[i] *= makeup;
    }
    return out;
}

StereoAudio apply_multiband_dynamics(const StereoAudio& audio, const DynamicsParams& cfg) {
    const double amount = std::clamp(cfg.amount, 0.0, 1.0);
    if (!cfg.enabled || amount <= 0.01 || audio.empty()) return audio;
    const double punch = std::clamp(cfg.punch, 0.0, 1.0);
    const auto bands = split_lr4_4bands(audio);

    std::array<StereoAudio, 4> compressed;
    parallel_for(4, [&](size_t idx) {
        auto it = cfg.band_drive.find(kBandNames[idx]);
        const double d = std::clamp(it != cfg.band_drive.end() ? it->second : 0.30, 0.0, 1.0);
        compressed[idx] = compress_band(bands[idx], d, punch);
    });

    const size_t n = audio.size();
    const double dry = 1.0 - amount;
    StereoAudio out = StereoAudio::zeros(n, audio.sr);
    for (size_t i = 0; i < n; ++i) {
        const double dl = bands[0].left[i] + bands[1].left[i] + bands[2].left[i] + bands[3].left[i];
        const double dr = bands[0].right[i] + bands[1].right[i] + bands[2].right[i] + bands[3].right[i];
        const double wl = compressed[0].left[i] + compressed[1].left[i] + compressed[2].left[i] + compressed[3].left[i];
        const double wr = compressed[0].right[i] + compressed[1].right[i] + compressed[2].right[i] + compressed[3].right[i];
        out.left[i] = dry * dl + amount * wl;
        out.right[i] = dry * dr + amount * wr;
    }
    return out;
}

StereoAudio apply_stereo_imager(const StereoAudio& audio, const ImagerParams& cfg) {
    const double amount = std::clamp(cfg.amount, 0.0, 1.0);
    if (!cfg.enabled || audio.empty()) return audio;
    const size_t n = audio.size();
    const auto bands = split_lr4_4bands(audio);
    StereoAudio out = StereoAudio::zeros(n, audio.sr);

    for (size_t idx = 0; idx < 4; ++idx) {
        auto it = cfg.band_width.find(kBandNames[idx]);
        const double w_ctrl = std::clamp(it != cfg.band_width.end() ? it->second : 0.0, -1.0, 1.0) * amount;
        const double side_gain = (w_ctrl >= 0.0) ? (1.0 + 0.80 * w_ctrl) : std::max(0.0, 1.0 + w_ctrl);
        const double mid_gain = (side_gain > 1.0) ? (1.0 / std::sqrt(1.0 + 0.12 * (side_gain - 1.0))) : 1.0;

        for (size_t i = 0; i < n; ++i) {
            const double mid = 0.5 * (bands[idx].left[i] + bands[idx].right[i]) * mid_gain;
            const double side = 0.5 * (bands[idx].left[i] - bands[idx].right[i]) * side_gain;
            out.left[i] += mid + side;
            out.right[i] += mid - side;
        }
    }

    if (cfg.mono_bass_hz >= 40.0 && amount > 0.01) {
        const double fc = std::min(250.0, cfg.mono_bass_hz);
        const auto [sub, rest] = lr4_split_stereo(out, fc);
        const double side_scale = 1.0 - 0.85 * amount;
        for (size_t i = 0; i < n; ++i) {
            const double sub_mid = 0.5 * (sub.left[i] + sub.right[i]);
            const double sub_side = 0.5 * (sub.left[i] - sub.right[i]) * side_scale;
            out.left[i] = (sub_mid + sub_side) + rest.left[i];
            out.right[i] = (sub_mid - sub_side) + rest.right[i];
        }
    }
    return out;
}

StereoAudio apply_exciter(const StereoAudio& audio, const ExciterParams& cfg) {
    const double amount = std::clamp(cfg.amount, 0.0, 1.0);
    if (!cfg.enabled || amount <= 0.01 || audio.empty()) return audio;
    const size_t n = audio.size();
    const double split_hz = (cfg.mode == "crisp") ? 2200.0 : 280.0;
    const auto hp = BiquadCoeffs::butter2_hp(split_hz, static_cast<double>(audio.sr));
    const auto band = filter_stereo_cascade(audio, {hp});

    double band_sq = 0.0;
    for (size_t i = 0; i < n; ++i) {
        band_sq += band.left[i] * band.left[i] + band.right[i] * band.right[i];
    }
    const double band_rms = std::sqrt(band_sq / static_cast<double>(2 * n) + kEps);
    const double norm_div = std::max(1e-4, band_rms * 3.0);

    auto shape = [&](const std::vector<double>& src) -> std::vector<double> {
        std::vector<double> s(n, 0.0);
        if (cfg.mode == "tube") {
            const double drive = 1.0 + 2.2 * amount;
            double mean = 0.0;
            for (size_t i = 0; i < n; ++i) {
                const double u = src[i] / norm_div;
                const double y = std::tanh(u * drive + 0.12 * u * u);
                s[i] = y;
                mean += y;
            }
            mean /= static_cast<double>(n);
            for (double& v : s) v -= mean;
        } else {
            const double drive = (cfg.mode == "crisp") ? (1.0 + 2.8 * amount) : (1.0 + 1.8 * amount);
            for (size_t i = 0; i < n; ++i) {
                s[i] = std::tanh((src[i] / norm_div) * drive);
            }
        }
        return s;
    };

    auto fut_r = std::async(std::launch::async, [&]() { return shape(band.right); });
    const auto sat_l = shape(band.left);
    const auto sat_r = fut_r.get();

    double sat_sq = 0.0;
    for (size_t i = 0; i < n; ++i) {
        sat_sq += sat_l[i] * sat_l[i] + sat_r[i] * sat_r[i];
    }
    const double sat_rms = std::sqrt(sat_sq / static_cast<double>(2 * n) + kEps);
    const double match_gain = band_rms / std::max(kEps, sat_rms);
    const double blend = 0.35 * amount;

    StereoAudio out = StereoAudio::zeros(n, audio.sr);
    for (size_t i = 0; i < n; ++i) {
        const double harm_l = sat_l[i] * match_gain - band.left[i];
        const double harm_r = sat_r[i] * match_gain - band.right[i];
        out.left[i] = audio.left[i] + blend * harm_l;
        out.right[i] = audio.right[i] + blend * harm_r;
    }
    return out;
}

std::pair<StereoAudio, double> apply_maximizer(const StereoAudio& audio, const MaximizerParams& cfg) {
    const size_t n = audio.size();
    if (n == 0) return {audio, 0.0};

    if (!cfg.enabled) {
        const double tp = measure_true_peak_linear(audio);
        const double safe_ceil = std::pow(10.0, -0.5 / 20.0);
        if (tp > safe_ceil) {
            const double s = safe_ceil / (tp + 1e-9);
            StereoAudio out = audio;
            for (size_t i = 0; i < n; ++i) {
                out.left[i] *= s;
                out.right[i] *= s;
            }
            return {std::move(out), round_n(20.0 * std::log10(s), 2)};
        }
        return {audio, 0.0};
    }

    const double target_lufs = std::clamp(cfg.target_lufs, -24.0, -5.0);
    const double ceiling_dbtp = std::clamp(cfg.ceiling_dbtp, -6.0, -0.1);
    const double release_ms = std::clamp(cfg.release_ms, 15.0, 300.0);
    const double soft_clip = std::clamp(cfg.soft_clip, 0.0, 1.0);
    const double ceiling_lin = std::pow(10.0, ceiling_dbtp / 20.0);

    const auto [cur_lufs, _st, _lra] = measure_lufs(audio);
    if (cur_lufs <= -68.0) return {audio, 0.0};

    auto scale_audio = [](const StereoAudio& src, double db) {
        const double g = std::pow(10.0, db / 20.0);
        StereoAudio dst = StereoAudio::zeros(src.size(), src.sr);
        for (size_t i = 0; i < src.size(); ++i) {
            dst.left[i] = src.left[i] * g;
            dst.right[i] = src.right[i] * g;
        }
        return dst;
    };

    double gain_db = std::clamp(target_lufs - cur_lufs, -18.0, 24.0);
    StereoAudio limited = lookahead_limit(scale_audio(audio, gain_db), ceiling_lin, release_ms, soft_clip);

    for (double max_step : {6.0, 3.0}) {
        const auto [out_lufs, _s, _l] = measure_lufs(limited);
        const double err = target_lufs - out_lufs;
        if (std::abs(err) <= 0.25) break;
        const double extra = std::clamp(err * 1.15, -max_step, max_step);
        const double next_gain = std::clamp(gain_db + extra, -18.0, 24.0);
        if (std::abs(next_gain - gain_db) < 0.05) break;
        gain_db = next_gain;
        limited = lookahead_limit(scale_audio(audio, gain_db), ceiling_lin, release_ms, soft_clip);
    }

    return {std::move(limited), round_n(gain_db, 2)};
}

std::pair<StereoAudio, double> process_master(const StereoAudio& audio, const MasteringParams& params) {
    auto sig = apply_match_eq(audio, params.match_eq);
    sig = apply_multiband_dynamics(sig, params.dynamics);
    sig = apply_stereo_imager(sig, params.imager);
    sig = apply_exciter(sig, params.exciter);
    auto [out, max_gain_db] = apply_maximizer(sig, params.maximizer);
    out.sanitize();
    return {std::move(out), max_gain_db};
}

} // namespace auramaster::dsp
