#include "analyzer.hpp"
#include "biquad.hpp"
#include "fft.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <future>
#include <numeric>

namespace auramaster::dsp {

namespace {

constexpr int kTpHalf = 6;
constexpr size_t kTpTaps = static_cast<size_t>(kTpHalf * 2);

double percentile(std::vector<double>& vals, double p) {
    if (vals.empty()) return 0.0;
    std::sort(vals.begin(), vals.end());
    const double idx = (std::clamp(p, 0.0, 100.0) / 100.0) * static_cast<double>(vals.size() - 1);
    const size_t lo = static_cast<size_t>(std::floor(idx));
    const size_t hi = static_cast<size_t>(std::ceil(idx));
    const double frac = idx - static_cast<double>(lo);
    return vals[lo] * (1.0 - frac) + vals[hi] * frac;
}

std::array<std::array<double, kTpTaps>, 3> build_true_peak_phases() {
    auto build_phase = [](double frac) {
        std::array<double, kTpTaps> h{};
        double sum = 0.0;
        for (size_t idx = 0; idx < kTpTaps; ++idx) {
            const int k = static_cast<int>(idx) - kTpHalf + 1;
            const double t = static_cast<double>(k) - frac;
            const double sinc = (std::abs(t) < 1e-9) ? 1.0 : std::sin(kPi * t) / (kPi * t);
            const double u = (t + static_cast<double>(kTpHalf)) / static_cast<double>(2 * kTpHalf);
            const double win = 0.42 - 0.5 * std::cos(2.0 * kPi * u) + 0.08 * std::cos(4.0 * kPi * u);
            h[idx] = sinc * win;
            sum += h[idx];
        }
        for (double& v : h) v /= sum;
        return h;
    };
    return {build_phase(0.25), build_phase(0.50), build_phase(0.75)};
}

} // namespace

std::tuple<double, double, double> measure_lufs(const StereoAudio& audio) {
    const size_t n = audio.size();
    const double sr = static_cast<double>(audio.sr);
    if (n == 0 || n < static_cast<size_t>(0.1 * sr)) {
        double sq = 0.0;
        for (size_t i = 0; i < n; ++i) {
            sq += audio.left[i] * audio.left[i] + audio.right[i] * audio.right[i];
        }
        const double mean_sq = sq / static_cast<double>(2 * std::max<size_t>(1, n));
        const double est = std::max(-70.0, 20.0 * std::log10(std::max(kEps, std::sqrt(mean_sq))) - 0.691);
        return {round_n(est, 2), round_n(est, 2), 0.0};
    }

    const auto kw = BiquadCoeffs::k_weighting_pair(sr);
    const std::vector<BiquadCoeffs> stages = {kw[0], kw[1]};
    const StereoAudio weighted = filter_stereo_cascade(audio, stages);

    std::vector<double> csum(n + 1, 0.0);
    double acc = 0.0;
    for (size_t i = 0; i < n; ++i) {
        acc += weighted.left[i] * weighted.left[i] + weighted.right[i] * weighted.right[i];
        csum[i + 1] = acc;
    }

    const size_t block_len = std::max<size_t>(1, static_cast<size_t>(std::round(0.4 * sr)));
    const size_t hop_len = std::max<size_t>(1, static_cast<size_t>(std::round(0.1 * sr)));

    if (n < block_len) {
        const double mean_p = acc / static_cast<double>(n);
        const double lufs = std::max(-70.0, -0.691 + 10.0 * std::log10(std::max(kEps, mean_p)));
        return {round_n(lufs, 2), round_n(lufs, 2), 0.0};
    }

    std::vector<double> block_power;
    std::vector<double> block_lufs;
    for (size_t start = 0; start + block_len <= n; start += hop_len) {
        const double p = (csum[start + block_len] - csum[start]) / static_cast<double>(block_len);
        const double l = -0.691 + 10.0 * std::log10(std::max(kEps, p));
        block_power.push_back(p);
        block_lufs.push_back(l);
    }

    // Absolute gate (-70 LUFS)
    double abs_sum = 0.0;
    size_t abs_cnt = 0;
    for (size_t i = 0; i < block_power.size(); ++i) {
        if (block_lufs[i] > -70.0) {
            abs_sum += block_power[i];
            ++abs_cnt;
        }
    }
    if (abs_cnt == 0) {
        return {-70.0, -70.0, 0.0};
    }
    const double ungated_lufs = -0.691 + 10.0 * std::log10(std::max(kEps, abs_sum / static_cast<double>(abs_cnt)));

    // Relative gate (-10 LU)
    const double rel_thresh = ungated_lufs - 10.0;
    double rel_sum = 0.0;
    size_t rel_cnt = 0;
    for (size_t i = 0; i < block_power.size(); ++i) {
        if (block_lufs[i] > -70.0 && block_lufs[i] > rel_thresh) {
            rel_sum += block_power[i];
            ++rel_cnt;
        }
    }
    const double integrated = (rel_cnt > 0)
        ? (-0.691 + 10.0 * std::log10(std::max(kEps, rel_sum / static_cast<double>(rel_cnt))))
        : ungated_lufs;

    // Short-term 3s blocks for Max Short-Term & LRA (EBU Tech 3342)
    const size_t st_len = std::max<size_t>(1, static_cast<size_t>(std::round(3.0 * sr)));
    double st_max = integrated;
    double lra = 0.0;
    if (n >= st_len) {
        std::vector<double> st_lufs;
        double max_v = -120.0;
        double st_abs_sum = 0.0;
        size_t st_abs_cnt = 0;
        for (size_t s = 0; s + st_len <= n; s += hop_len) {
            const double p = (csum[s + st_len] - csum[s]) / static_cast<double>(st_len);
            const double l = -0.691 + 10.0 * std::log10(std::max(kEps, p));
            if (l > max_v) max_v = l;
            if (l > -70.0) {
                st_abs_sum += p;
                ++st_abs_cnt;
            }
            st_lufs.push_back(l);
        }
        st_max = max_v;
        if (st_abs_cnt > 0) {
            const double st_mean = -0.691 + 10.0 * std::log10(std::max(kEps, st_abs_sum / static_cast<double>(st_abs_cnt)));
            std::vector<double> valid;
            for (double l : st_lufs) {
                if (l > -70.0 && l > st_mean - 20.0) valid.push_back(l);
            }
            if (valid.size() >= 2) {
                lra = std::max(0.0, percentile(valid, 95.0) - percentile(valid, 10.0));
            }
        }
    }

    return {round_n(integrated, 2), round_n(st_max, 2), round_n(lra, 2)};
}

std::vector<double> true_peak_envelope_stereo(const StereoAudio& audio, double interp_thresh) {
    const size_t n = audio.size();
    if (n == 0) return {};
    const auto phases = build_true_peak_phases();
    constexpr size_t kChunk = 16384;
    const size_t num_chunks = (n + kChunk - 1) / kChunk;

    std::vector<double> env(n, 0.0);
    parallel_for(num_chunks, [&](size_t c) {
        const size_t base = c * kChunk;
        const size_t end = std::min(n, base + kChunk);
        for (size_t i = base; i < end; ++i) {
            const double al = std::abs(audio.left[i]);
            const double ar = std::abs(audio.right[i]);
            double pk = std::max(al, ar);
            if (i >= static_cast<size_t>(kTpHalf) && i + static_cast<size_t>(kTpHalf) < n) {
                if (al > interp_thresh) {
                    for (const auto& ph : phases) {
                        double acc = 0.0;
                        for (size_t t = 0; t < kTpTaps; ++t) {
                            const size_t si = static_cast<size_t>(static_cast<int>(i) + static_cast<int>(t) - kTpHalf + 1);
                            acc += audio.left[si] * ph[t];
                        }
                        pk = std::max(pk, std::abs(acc));
                    }
                }
                if (ar > interp_thresh) {
                    for (const auto& ph : phases) {
                        double acc = 0.0;
                        for (size_t t = 0; t < kTpTaps; ++t) {
                            const size_t si = static_cast<size_t>(static_cast<int>(i) + static_cast<int>(t) - kTpHalf + 1);
                            acc += audio.right[si] * ph[t];
                        }
                        pk = std::max(pk, std::abs(acc));
                    }
                }
            }
            env[i] = pk;
        }
    });
    return env;
}

double measure_true_peak_linear(const StereoAudio& audio) {
    const size_t n = audio.size();
    if (n == 0) return 0.0;
    const auto phases = build_true_peak_phases();

    auto peak_channel = [&](const std::vector<double>& ch) -> double {
        constexpr size_t kChunk = 16384;
        const size_t num_chunks = (n + kChunk - 1) / kChunk;
        std::vector<double> chunk_max(num_chunks, 0.0);
        parallel_for(num_chunks, [&](size_t c) {
            const size_t base = c * kChunk;
            const size_t end = std::min(n, base + kChunk);
            double local_max = 0.0;
            for (size_t i = base; i < end; ++i) {
                const double a = std::abs(ch[i]);
                if (a > local_max) local_max = a;
                if (i >= static_cast<size_t>(kTpHalf) && i + static_cast<size_t>(kTpHalf) < n) {
                    if (a > local_max * 0.45 || a > 0.25) {
                        for (const auto& ph : phases) {
                            double acc = 0.0;
                            for (size_t t = 0; t < kTpTaps; ++t) {
                                const size_t si = static_cast<size_t>(static_cast<int>(i) + static_cast<int>(t) - kTpHalf + 1);
                                acc += ch[si] * ph[t];
                            }
                            const double pa = std::abs(acc);
                            if (pa > local_max) local_max = pa;
                        }
                    }
                }
            }
            chunk_max[c] = local_max;
        });
        double best = 0.0;
        for (double v : chunk_max) best = std::max(best, v);
        return best;
    };

    auto fut_r = std::async(std::launch::async, [&]() { return peak_channel(audio.right); });
    const double pk_l = peak_channel(audio.left);
    return std::max(pk_l, fut_r.get());
}

double measure_true_peak_db(const StereoAudio& audio) {
    const double pk = measure_true_peak_linear(audio);
    return round_n(20.0 * std::log10(std::max(kEps, pk)), 2);
}

SpectrumData compute_tonal_spectrum(const StereoAudio& audio) {
    const size_t n = audio.size();
    const double sr = static_cast<double>(audio.sr);
    constexpr size_t n_fft = 8192;
    constexpr size_t hop = 2048;
    constexpr size_t n_bins = n_fft / 2 + 1;

    std::vector<double> mono(std::max(n, n_fft), 0.0);
    for (size_t i = 0; i < n; ++i) {
        mono[i] = 0.5 * (audio.left[i] + audio.right[i]);
    }

    std::vector<double> window(n_fft);
    for (size_t i = 0; i < n_fft; ++i) {
        window[i] = 0.5 * (1.0 - std::cos(2.0 * kPi * static_cast<double>(i) / static_cast<double>(n_fft - 1)));
    }

    std::vector<size_t> starts;
    for (size_t s = 0; s + n_fft <= mono.size(); s += hop) {
        starts.push_back(s);
    }

    std::vector<double> frame_energies(starts.size(), 0.0);
    std::vector<std::vector<double>> frame_powers(starts.size());

    parallel_for(starts.size(), [&](size_t idx) {
        const size_t s = starts[idx];
        std::vector<Complex> buf(n_fft);
        for (size_t k = 0; k < n_fft; ++k) {
            buf[k] = Complex(mono[s + k] * window[k], 0.0);
        }
        fft_inplace(buf, false);
        std::vector<double> pow_bins(n_bins);
        double sum_e = 0.0;
        for (size_t b = 0; b < n_bins; ++b) {
            const double p = std::norm(buf[b]);
            pow_bins[b] = p;
            sum_e += p;
        }
        frame_energies[idx] = sum_e / static_cast<double>(n_bins);
        frame_powers[idx] = std::move(pow_bins);
    });

    std::vector<double> avg_power(n_bins, 0.0);
    if (!starts.empty()) {
        std::vector<double> sorted_e = frame_energies;
        const double ref_e = percentile(sorted_e, 95.0);
        const double thresh = ref_e * std::pow(10.0, -3.5);

        size_t active_cnt = 0;
        for (size_t i = 0; i < starts.size(); ++i) {
            if (frame_energies[i] >= thresh) {
                for (size_t b = 0; b < n_bins; ++b) avg_power[b] += frame_powers[i][b];
                ++active_cnt;
            }
        }
        if (active_cnt == 0) {
            for (const auto& pow_bins : frame_powers) {
                for (size_t b = 0; b < n_bins; ++b) avg_power[b] += pow_bins[b];
            }
            active_cnt = starts.size();
        }
        const double inv = 1.0 / static_cast<double>(std::max<size_t>(1, active_cnt));
        for (double& v : avg_power) v *= inv;
    }

    const auto spec_freqs = spectrum_freqs();
    std::vector<double> log_centers(spec_freqs.size());
    for (size_t i = 0; i < spec_freqs.size(); ++i) log_centers[i] = std::log2(spec_freqs[i]);
    const double half_step = 0.5 * (log_centers[1] - log_centers[0]);
    const double nyq = 0.5 * sr;
    const double df = sr / static_cast<double>(n_fft);

    std::vector<double> band_db(spec_freqs.size(), 0.0);
    for (size_t idx = 0; idx < spec_freqs.size(); ++idx) {
        const double fc = spec_freqs[idx];
        if (fc >= nyq * 0.98) {
            band_db[idx] = idx > 0 ? band_db[idx - 1] : 0.0;
            continue;
        }
        const double f_lo = std::max(10.0, std::pow(2.0, log_centers[idx] - half_step * 1.35));
        const double f_hi = std::min(nyq, std::pow(2.0, log_centers[idx] + half_step * 1.35));
        const size_t b_lo = std::clamp<size_t>(static_cast<size_t>(std::ceil(f_lo / df)), 1, n_bins - 1);
        const size_t b_hi = std::clamp<size_t>(static_cast<size_t>(std::floor(f_hi / df)), b_lo, n_bins - 1);

        double val = 0.0;
        if (b_hi >= b_lo) {
            double sum = 0.0;
            for (size_t b = b_lo; b <= b_hi; ++b) sum += avg_power[b];
            val = sum / static_cast<double>(b_hi - b_lo + 1);
        } else {
            const size_t nearest = std::clamp<size_t>(static_cast<size_t>(std::round(fc / df)), 0, n_bins - 1);
            val = avg_power[nearest];
        }

        // Pink-noise slope compensation (+3 dB/octave)
        band_db[idx] = 10.0 * std::log10(std::max(kEps, val)) + 3.0 * std::log2(fc / 1000.0);
    }

    const auto smoothed_abs = gaussian_smooth_1d(band_db, 1.0);
    double core_sum = 0.0;
    size_t core_cnt = 0;
    for (size_t i = 0; i < spec_freqs.size(); ++i) {
        if (spec_freqs[i] >= 60.0 && spec_freqs[i] <= 12000.0) {
            core_sum += smoothed_abs[i];
            ++core_cnt;
        }
    }
    const double core_mean = core_sum / static_cast<double>(std::max<size_t>(1, core_cnt));

    SpectrumData out;
    out.freqs_hz.resize(spec_freqs.size());
    out.relative_db.resize(spec_freqs.size());
    out.absolute_db.resize(spec_freqs.size());
    for (size_t i = 0; i < spec_freqs.size(); ++i) {
        out.freqs_hz[i] = round_n(spec_freqs[i], 1);
        out.relative_db[i] = round_n(smoothed_abs[i] - core_mean, 2);
        out.absolute_db[i] = round_n(smoothed_abs[i], 2);
    }
    return out;
}

std::vector<double> compute_waveform_peaks(const StereoAudio& audio, size_t num_points) {
    const size_t n = audio.size();
    if (n == 0) return std::vector<double>(num_points, 0.0);
    if (n <= num_points) {
        std::vector<double> out(n);
        for (size_t i = 0; i < n; ++i) {
            out[i] = round_n(std::min(1.0, std::max(std::abs(audio.left[i]), std::abs(audio.right[i]))), 4);
        }
        return out;
    }
    const size_t block = n / num_points;
    std::vector<double> out(num_points, 0.0);
    for (size_t p = 0; p < num_points; ++p) {
        const size_t start = p * block;
        const size_t end = std::min(n, (p + 1) * block);
        double mx = 0.0;
        for (size_t i = start; i < end; ++i) {
            const double v = std::max(std::abs(audio.left[i]), std::abs(audio.right[i]));
            if (v > mx) mx = v;
        }
        out[p] = round_n(std::min(1.0, mx), 4);
    }
    return out;
}

std::pair<double, double> stereo_metrics(const StereoAudio& audio) {
    const size_t n = std::max<size_t>(1, audio.size());
    double mid_sq = 0.0, side_sq = 0.0, l_sq = 0.0, r_sq = 0.0, lr = 0.0;
    for (size_t i = 0; i < audio.size(); ++i) {
        const double l = audio.left[i];
        const double r = audio.right[i];
        const double m = 0.5 * (l + r);
        const double s = 0.5 * (l - r);
        mid_sq += m * m;
        side_sq += s * s;
        l_sq += l * l;
        r_sq += r * r;
        lr += l * r;
    }
    const double mid_rms = std::sqrt(mid_sq / static_cast<double>(n) + kEps);
    const double side_rms = std::sqrt(side_sq / static_cast<double>(n) + kEps);
    const double width = side_rms / (mid_rms + side_rms + kEps);
    const double corr = std::clamp(lr / (std::sqrt(l_sq * r_sq) + kEps), -1.0, 1.0);
    return {round_n(width, 3), round_n(corr, 3)};
}

TrackAnalysis analyze_audio(const StereoAudio& audio, bool include_waveform) {
    const size_t n = audio.size();
    const double duration = round_n(static_cast<double>(n) / static_cast<double>(std::max<uint32_t>(1, audio.sr)), 3);

    auto fut_lufs = std::async(std::launch::async, [&]() { return measure_lufs(audio); });
    auto fut_tp = std::async(std::launch::async, [&]() { return measure_true_peak_db(audio); });
    auto fut_spec = std::async(std::launch::async, [&]() { return compute_tonal_spectrum(audio); });
    auto bands_audio = split_lr4_4bands(audio);

    double sample_peak = 0.0;
    double sum_sq = 0.0;
    for (size_t i = 0; i < n; ++i) {
        const double l = audio.left[i];
        const double r = audio.right[i];
        sample_peak = std::max(sample_peak, std::max(std::abs(l), std::abs(r)));
        sum_sq += l * l + r * r;
    }
    const double sample_peak_db = round_n(20.0 * std::log10(std::max(kEps, sample_peak)), 2);
    const double rms = std::sqrt(sum_sq / static_cast<double>(2 * std::max<size_t>(1, n)) + kEps);
    const double rms_db = round_n(20.0 * std::log10(std::max(kEps, rms)), 2);
    const double crest_factor_db = round_n(std::max(0.0, sample_peak_db - rms_db), 2);
    const auto [overall_width, overall_corr] = stereo_metrics(audio);

    struct BandStat {
        double rms_db, pk_db, crest, width, corr;
    };
    std::array<BandStat, 4> band_stats{};
    parallel_for(4, [&](size_t idx) {
        const auto& b_sig = bands_audio[idx];
        const size_t bn = std::max<size_t>(1, b_sig.size());
        double b_sq = 0.0;
        const size_t step = std::max<size_t>(1, bn / 120000);
        std::vector<double> mags;
        mags.reserve((bn / step) * 2 + 4);
        for (size_t i = 0; i < b_sig.size(); ++i) {
            const double l = b_sig.left[i];
            const double r = b_sig.right[i];
            b_sq += l * l + r * r;
            if (i % step == 0) {
                mags.push_back(std::abs(l));
                mags.push_back(std::abs(r));
            }
        }
        const double b_rms = std::sqrt(b_sq / static_cast<double>(2 * bn) + kEps);
        const double b_rms_db = 20.0 * std::log10(std::max(kEps, b_rms));
        const double b_pk = percentile(mags, 99.9);
        const double b_pk_db = 20.0 * std::log10(std::max(kEps, b_pk));
        const double b_crest = std::max(0.0, b_pk_db - b_rms_db);
        const auto [bw, bc] = stereo_metrics(b_sig);
        band_stats[idx] = BandStat{b_rms_db, b_pk_db, b_crest, bw, bc};
    });

    double mean_b_rms = 0.0;
    for (const auto& s : band_stats) mean_b_rms += s.rms_db;
    mean_b_rms /= 4.0;

    TrackAnalysis result;
    result.sample_rate = audio.sr;
    result.duration_sec = duration;
    const auto [integrated_lufs, st_max_lufs, lra] = fut_lufs.get();
    result.integrated_lufs = integrated_lufs;
    result.short_term_max_lufs = st_max_lufs;
    result.loudness_range_lra = lra;
    result.true_peak_dbtp = fut_tp.get();
    result.sample_peak_dbfs = sample_peak_db;
    result.rms_dbfs = rms_db;
    result.crest_factor_db = crest_factor_db;
    result.stereo_width = overall_width;
    result.phase_correlation = overall_corr;
    result.spectrum = fut_spec.get();

    for (size_t idx = 0; idx < 4; ++idx) {
        const auto& s = band_stats[idx];
        BandMetrics bm;
        bm.label = kBandLabels[idx];
        bm.rms_db = round_n(s.rms_db, 2);
        bm.peak_db = round_n(s.pk_db, 2);
        bm.crest_db = round_n(s.crest, 2);
        bm.stereo_width = s.width;
        bm.phase_correlation = s.corr;
        bm.relative_db = round_n(s.rms_db - mean_b_rms, 2);
        result.bands[kBandNames[idx]] = std::move(bm);
    }

    if (include_waveform) {
        result.waveform = compute_waveform_peaks(audio, 480);
    }
    return result;
}

} // namespace auramaster::dsp
