#include "stems.hpp"
#include "analyzer.hpp"
#include "biquad.hpp"
#include "fft.hpp"
#include "processor.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <future>
#include <stdexcept>

namespace auramaster::dsp {

namespace {

double median17(std::array<double, 17>& buf) {
    std::nth_element(buf.begin(), buf.begin() + 8, buf.end());
    return buf[8];
}

StereoAudio apply_3band_eq(const StereoAudio& audio, double low_db, double mid_db, double high_db) {
    if (std::abs(low_db) < 0.05 && std::abs(mid_db) < 0.05 && std::abs(high_db) < 0.05) {
        return audio;
    }
    const double sr = static_cast<double>(audio.sr);
    const double nyq = 0.5 * sr;
    const double f_lo = std::min(180.0, nyq * 0.4);
    const double f_hi = std::min(3500.0, nyq * 0.85);
    auto [low_raw, upper] = lr4_split_stereo(audio, f_lo);
    const std::vector<BiquadCoeffs> ap_hi = {BiquadCoeffs::allpass2(f_hi, sr)};

    auto fut_mh = std::async(std::launch::async, [&]() { return lr4_split_stereo(upper, f_hi); });
    const auto low = filter_stereo_cascade(low_raw, ap_hi);
    const auto [mid, high] = fut_mh.get();

    const double g_lo = std::pow(10.0, std::clamp(low_db, -12.0, 12.0) / 20.0);
    const double g_mi = std::pow(10.0, std::clamp(mid_db, -12.0, 12.0) / 20.0);
    const double g_hi = std::pow(10.0, std::clamp(high_db, -12.0, 12.0) / 20.0);

    const size_t n = audio.size();
    StereoAudio out = StereoAudio::zeros(n, audio.sr);
    for (size_t i = 0; i < n; ++i) {
        out.left[i] = low.left[i] * g_lo + mid.left[i] * g_mi + high.left[i] * g_hi;
        out.right[i] = low.right[i] * g_lo + mid.right[i] * g_mi + high.right[i] * g_hi;
    }
    return out;
}

std::vector<double> solve_linear(std::vector<std::vector<double>> a, std::vector<double> b) {
    const size_t n = b.size();
    for (size_t i = 0; i < n; ++i) {
        size_t pivot = i;
        double max_v = std::abs(a[i][i]);
        for (size_t r = i + 1; r < n; ++r) {
            if (std::abs(a[r][i]) > max_v) {
                max_v = std::abs(a[r][i]);
                pivot = r;
            }
        }
        std::swap(a[i], a[pivot]);
        std::swap(b[i], b[pivot]);
        const double diag = a[i][i];
        if (std::abs(diag) < 1e-12) continue;
        for (size_t r = i + 1; r < n; ++r) {
            const double factor = a[r][i] / diag;
            for (size_t c = i; c < n; ++c) a[r][c] -= factor * a[i][c];
            b[r] -= factor * b[i];
        }
    }
    std::vector<double> x(n, 0.0);
    for (int i = static_cast<int>(n) - 1; i >= 0; --i) {
        const size_t ui = static_cast<size_t>(i);
        double s = b[ui];
        for (size_t c = ui + 1; c < n; ++c) s -= a[ui][c] * x[c];
        x[ui] = (std::abs(a[ui][ui]) > 1e-12) ? (s / a[ui][ui]) : 0.0;
    }
    return x;
}

} // namespace

StemStrip default_stem_strip(const std::string& name) {
    StemStrip s;
    s.name = name;
    return s;
}

std::map<std::string, StereoAudio> split_stems_dsp(const StereoAudio& audio) {
    const size_t n = audio.size();
    const uint32_t sr = audio.sr;
    const double nyq = 0.5 * static_cast<double>(sr);

    const double fc = std::min(140.0, nyq * 0.5);
    auto [bass, _unused] = lr4_split_stereo(audio, fc);
    StereoAudio upper = StereoAudio::zeros(n, sr);
    for (size_t i = 0; i < n; ++i) {
        upper.left[i] = audio.left[i] - bass.left[i];
        upper.right[i] = audio.right[i] - bass.right[i];
    }

    constexpr size_t n_fft = 2048;
    constexpr size_t hop = 512;
    constexpr size_t n_bins = n_fft / 2 + 1;
    const size_t pad_len = std::max(n, n_fft) + n_fft;
    const size_t n_frames = (pad_len - n_fft) / hop + 1;

    std::vector<double> win(n_fft);
    for (size_t i = 0; i < n_fft; ++i) {
        win[i] = 0.5 * (1.0 - std::cos(2.0 * kPi * static_cast<double>(i) / static_cast<double>(n_fft)));
    }

    auto stft_channel = [&](const std::vector<double>& ch) {
        std::vector<std::vector<Complex>> frames(n_frames);
        parallel_for(n_frames, [&](size_t fr) {
            const size_t start = fr * hop;
            std::vector<Complex> buf(n_fft, Complex(0.0, 0.0));
            for (size_t k = 0; k < n_fft; ++k) {
                const size_t idx = start + k;
                const double s = (idx < ch.size()) ? ch[idx] : 0.0;
                buf[k] = Complex(s * win[k], 0.0);
            }
            fft_inplace(buf, false);
            frames[fr].assign(buf.begin(), buf.begin() + static_cast<ptrdiff_t>(n_bins));
        });
        return frames;
    };

    auto fut_zr = std::async(std::launch::async, [&]() { return stft_channel(upper.right); });
    const auto z_l = stft_channel(upper.left);
    const auto z_r = fut_zr.get();

    std::vector<std::vector<double>> mag(n_frames, std::vector<double>(n_bins, 0.0));
    parallel_for(n_frames, [&](size_t fr) {
        for (size_t b = 0; b < n_bins; ++b) {
            mag[fr][b] = 0.5 * (std::abs(z_l[fr][b]) + std::abs(z_r[fr][b]));
        }
    });

    constexpr int kRad = 8;
    std::vector<std::vector<double>> h_med(n_frames, std::vector<double>(n_bins, 0.0));
    std::vector<std::vector<double>> p_med(n_frames, std::vector<double>(n_bins, 0.0));

    auto fut_p = std::async(std::launch::async, [&]() {
        parallel_for(n_frames, [&](size_t fr) {
            std::array<double, 17> tmp{};
            for (size_t b = 0; b < n_bins; ++b) {
                for (int k = -kRad; k <= kRad; ++k) {
                    const int bi = std::clamp(static_cast<int>(b) + k, 0, static_cast<int>(n_bins) - 1);
                    tmp[static_cast<size_t>(k + kRad)] = mag[fr][static_cast<size_t>(bi)];
                }
                p_med[fr][b] = median17(tmp);
            }
        });
    });

    parallel_for(n_frames, [&](size_t fr) {
        std::array<double, 17> tmp{};
        for (size_t b = 0; b < n_bins; ++b) {
            for (int k = -kRad; k <= kRad; ++k) {
                const int fi = std::clamp(static_cast<int>(fr) + k, 0, static_cast<int>(n_frames) - 1);
                tmp[static_cast<size_t>(k + kRad)] = mag[static_cast<size_t>(fi)][b];
            }
            h_med[fr][b] = median17(tmp);
        }
    });
    fut_p.get();

    const double df = static_cast<double>(sr) / static_cast<double>(n_fft);
    std::vector<double> vocal_f_weight(n_bins);
    for (size_t b = 0; b < n_bins; ++b) {
        const double f = static_cast<double>(b) * df;
        const double lo = 1.0 / (1.0 + std::exp(-(f - 200.0) / 45.0));
        const double hi = 1.0 / (1.0 + std::exp((f - 6500.0) / 900.0));
        vocal_f_weight[b] = lo * hi;
    }

    std::vector<std::vector<Complex>> z_drums_l(n_frames, std::vector<Complex>(n_bins));
    std::vector<std::vector<Complex>> z_drums_r(n_frames, std::vector<Complex>(n_bins));
    std::vector<std::vector<Complex>> z_voc_l(n_frames, std::vector<Complex>(n_bins));
    std::vector<std::vector<Complex>> z_voc_r(n_frames, std::vector<Complex>(n_bins));

    parallel_for(n_frames, [&](size_t fr) {
        for (size_t b = 0; b < n_bins; ++b) {
            const double h2 = h_med[fr][b] * h_med[fr][b];
            const double p2 = p_med[fr][b] * p_med[fr][b];
            const double mask_p = p2 / (h2 + p2 + kEps);
            const double mask_h = 1.0 - mask_p;

            z_drums_l[fr][b] = z_l[fr][b] * mask_p;
            z_drums_r[fr][b] = z_r[fr][b] * mask_p;

            const Complex hl = z_l[fr][b] * mask_h;
            const Complex hr = z_r[fr][b] * mask_h;

            const Complex mid = (hl + hr) * 0.5;
            const Complex side = (hl - hr) * 0.5;
            const double mid_p = std::norm(mid);
            const double side_p = std::norm(side);
            const double center_ratio = mid_p / (mid_p + 1.8 * side_p + kEps);
            const double v_mask = std::clamp(center_ratio * vocal_f_weight[b], 0.0, 1.0);
            const Complex voc = mid * v_mask;
            z_voc_l[fr][b] = voc;
            z_voc_r[fr][b] = voc;
        }
    });

    auto istft_channel = [&](const std::vector<std::vector<Complex>>& spec_frames) {
        std::vector<double> out(pad_len, 0.0);
        std::vector<double> win_sum(pad_len, 0.0);
        const double inv_n = 1.0 / static_cast<double>(n_fft);
        std::vector<Complex> buf(n_fft);

        for (size_t fr = 0; fr < n_frames; ++fr) {
            const auto& bins = spec_frames[fr];
            for (size_t b = 0; b < n_bins; ++b) buf[b] = bins[b];
            for (size_t b = 1; b + 1 < n_bins; ++b) buf[n_fft - b] = std::conj(bins[b]);
            fft_inplace(buf, true);
            const size_t start = fr * hop;
            for (size_t k = 0; k < n_fft; ++k) {
                out[start + k] += buf[k].real() * inv_n * win[k];
                win_sum[start + k] += win[k] * win[k];
            }
        }
        std::vector<double> trimmed(n, 0.0);
        for (size_t i = 0; i < n; ++i) {
            trimmed[i] = (win_sum[i] > 1e-8) ? (out[i] / win_sum[i]) : 0.0;
        }
        return trimmed;
    };

    auto f_dr = std::async(std::launch::async, [&]() { return istft_channel(z_drums_r); });
    auto f_vl = std::async(std::launch::async, [&]() { return istft_channel(z_voc_l); });
    auto f_vr = std::async(std::launch::async, [&]() { return istft_channel(z_voc_r); });
    auto drums_l = istft_channel(z_drums_l);

    StereoAudio drums{std::move(drums_l), f_dr.get(), sr};
    StereoAudio vocals{f_vl.get(), f_vr.get(), sr};

    // Exact residual guarantees vocals + drums + bass + other == original
    StereoAudio other = StereoAudio::zeros(n, sr);
    for (size_t i = 0; i < n; ++i) {
        other.left[i] = audio.left[i] - bass.left[i] - drums.left[i] - vocals.left[i];
        other.right[i] = audio.right[i] - bass.right[i] - drums.right[i] - vocals.right[i];
    }

    std::map<std::string, StereoAudio> result;
    result["vocals"] = std::move(vocals);
    result["drums"] = std::move(drums);
    result["bass"] = std::move(bass);
    result["other"] = std::move(other);
    return result;
}

StereoAudio mix_stems(const std::map<std::string, StereoAudio>& stems,
                      uint32_t sr,
                      const std::map<std::string, StemStrip>& strips) {
    if (stems.empty()) {
        throw std::runtime_error("No stems loaded to mix.");
    }
    size_t max_len = 0;
    bool any_solo = false;
    for (const auto& [name, s] : stems) {
        max_len = std::max(max_len, s.size());
        auto it = strips.find(name);
        if (it != strips.end() && it->second.solo) any_solo = true;
    }

    StereoAudio mix = StereoAudio::zeros(max_len, sr);
    for (const auto& [name, raw] : stems) {
        const StemStrip cfg = strips.count(name) ? strips.at(name) : default_stem_strip(name);
        if (cfg.mute || (any_solo && !cfg.solo)) continue;

        StereoAudio sig = apply_3band_eq(raw, cfg.low_db, cfg.mid_db, cfg.high_db);
        const double comp = std::clamp(cfg.comp, 0.0, 1.0);
        if (comp > 0.01) {
            sig = compress_band(sig, comp * 0.75, 0.55);
        }

        const double pan = std::clamp(cfg.pan, -1.0, 1.0);
        const double angle = (pan + 1.0) * (kPi / 4.0);
        const double gain_l = std::cos(angle) * kSqrt2;
        const double gain_r = std::sin(angle) * kSqrt2;
        const double fader = std::pow(10.0, std::clamp(cfg.gain_db, -36.0, 12.0) / 20.0);

        const size_t n = std::min(sig.size(), max_len);
        for (size_t i = 0; i < n; ++i) {
            mix.left[i] += sig.left[i] * gain_l * fader;
            mix.right[i] += sig.right[i] * gain_r * fader;
        }
    }

    // Mix-bus headroom guard: prevent summed stems from clipping above -1.0 dBTP
    const double max_tp = measure_true_peak_linear(mix);
    const double bus_ceil = std::pow(10.0, -1.0 / 20.0);
    if (max_tp > bus_ceil) {
        const double trim = bus_ceil / (max_tp + 1e-9);
        for (size_t i = 0; i < max_len; ++i) {
            mix.left[i] *= trim;
            mix.right[i] *= trim;
        }
    }
    return mix;
}

std::pair<std::map<std::string, StemStrip>, std::vector<std::string>> auto_balance_stems_to_reference(
    const std::map<std::string, StereoAudio>& stems,
    uint32_t sr,
    const TrackAnalysis& ref_analysis) {
    std::map<std::string, StemStrip> strips;
    std::vector<std::string> stem_keys;
    for (const auto& [k, _] : stems) {
        strips[k] = default_stem_strip(k);
        stem_keys.push_back(k);
    }

    const StereoAudio cur_mix = mix_stems(stems, sr, strips);
    const TrackAnalysis cur_analysis = analyze_audio(cur_mix, false);

    std::array<double, 4> band_deltas{};
    for (size_t i = 0; i < 4; ++i) {
        const char* b = kBandNames[i];
        const double r_rel = ref_analysis.bands.count(b) ? ref_analysis.bands.at(b).relative_db : 0.0;
        const double c_rel = cur_analysis.bands.count(b) ? cur_analysis.bands.at(b).relative_db : 0.0;
        band_deltas[i] = r_rel - c_rel;
    }

    const size_t m_stems = stem_keys.size();
    std::vector<std::vector<double>> mat(4, std::vector<double>(m_stems, 0.0));
    for (size_t j = 0; j < m_stems; ++j) {
        const auto bands = split_lr4_4bands(stems.at(stem_keys[j]));
        for (size_t i = 0; i < 4; ++i) {
            const auto& b_sig = bands[i];
            const double bn = static_cast<double>(2 * std::max<size_t>(1, b_sig.size()));
            double sq = 0.0;
            for (size_t k = 0; k < b_sig.size(); ++k) {
                sq += b_sig.left[k] * b_sig.left[k] + b_sig.right[k] * b_sig.right[k];
            }
            mat[i][j] = sq / bn + kEps;
        }
    }

    std::vector<std::vector<double>> w(4, std::vector<double>(m_stems, 0.0));
    for (size_t i = 0; i < 4; ++i) {
        double rsum = kEps;
        for (size_t j = 0; j < m_stems; ++j) rsum += mat[i][j];
        for (size_t j = 0; j < m_stems; ++j) w[i][j] = mat[i][j] / rsum;
    }

    constexpr double kLam = 0.35;
    std::vector<std::vector<double>> ata(m_stems, std::vector<double>(m_stems, 0.0));
    std::vector<double> atb(m_stems, 0.0);
    for (size_t j = 0; j < m_stems; ++j) {
        for (size_t k = 0; k < m_stems; ++k) {
            double s = 0.0;
            for (size_t i = 0; i < 4; ++i) s += w[i][j] * w[i][k];
            ata[j][k] = s + (j == k ? kLam : 0.0);
        }
        double sb = 0.0;
        for (size_t i = 0; i < 4; ++i) sb += w[i][j] * band_deltas[i];
        atb[j] = sb;
    }

    const auto raw_gains = solve_linear(std::move(ata), std::move(atb));
    double mean_g = 0.0;
    for (double g : raw_gains) mean_g += g;
    mean_g /= static_cast<double>(std::max<size_t>(1, m_stems));

    std::vector<std::string> notes;
    for (size_t j = 0; j < m_stems; ++j) {
        const double g_round = round_n(std::clamp(raw_gains[j] - mean_g, -4.5, 4.5), 1);
        strips[stem_keys[j]].gain_db = g_round;
        if (std::abs(g_round) >= 0.4) {
            std::string cap = stem_keys[j];
            if (!cap.empty()) cap[0] = static_cast<char>(std::toupper(static_cast<unsigned char>(cap[0])));
            char buf[128];
            std::snprintf(buf, sizeof(buf), "%s %s by %+.1f dB toward reference tonal balance.",
                          g_round > 0.0 ? "Boosted" : "Trimmed", cap.c_str(), g_round);
            notes.emplace_back(buf);
        }
    }
    if (notes.empty()) {
        notes.emplace_back("Stem levels are already well-balanced against the reference track.");
    }
    return {std::move(strips), std::move(notes)};
}

} // namespace auramaster::dsp
