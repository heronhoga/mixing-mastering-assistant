#include "../src/audio/audio_io.hpp"
#include "../src/dsp/analyzer.hpp"
#include "../src/dsp/assistant.hpp"
#include "../src/dsp/biquad.hpp"
#include "../src/dsp/processor.hpp"
#include "../src/dsp/stems.hpp"
#include "../src/session/session.hpp"

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <iostream>
#include <string>

using namespace auramaster;

namespace {

int g_failed = 0;

void check(bool cond, const std::string& msg) {
    if (!cond) {
        std::cerr << "  FAIL: " << msg << "\n";
        ++g_failed;
    }
}

dsp::StereoAudio make_musical_test_track(uint32_t sr,
                                         double duration,
                                         double bass_gain,
                                         double mid_gain,
                                         double high_gain,
                                         double stereo_spread,
                                         uint64_t seed) {
    const size_t n = static_cast<size_t>(static_cast<double>(sr) * duration);
    const double sr_f = static_cast<double>(sr);
    dsp::StereoAudio out = dsp::StereoAudio::zeros(n, sr);

    uint64_t state = seed * 6364136223846793005ULL + 1442695040888963407ULL;
    auto next_noise = [&]() {
        state = state * 6364136223846793005ULL + 1442695040888963407ULL;
        return static_cast<double>(state >> 11) * (2.0 / static_cast<double>(1ULL << 53)) - 1.0;
    };

    for (size_t i = 0; i < n; ++i) {
        const double t = static_cast<double>(i) / sr_f;
        const double bass = bass_gain * (0.7 * std::sin(2.0 * dsp::kPi * 65.0 * t) + 0.3 * std::sin(2.0 * dsp::kPi * 130.0 * t));
        const double mid_l = mid_gain * (std::sin(2.0 * dsp::kPi * 330.0 * t) + 0.6 * std::sin(2.0 * dsp::kPi * 660.0 * t));
        const double mid_r = mid_gain * (std::sin(2.0 * dsp::kPi * 332.0 * t + 0.4) + 0.6 * std::sin(2.0 * dsp::kPi * 661.0 * t + 0.7));
        const double hi_l = high_gain * (0.5 * std::sin(2.0 * dsp::kPi * 5000.0 * t) + 0.25 * next_noise());
        const double hi_r = high_gain * (0.5 * std::sin(2.0 * dsp::kPi * 5020.0 * t + 1.1) + 0.25 * next_noise());

        out.left[i] = (bass + mid_l + hi_l * (0.5 + stereo_spread)) * 0.4;
        out.right[i] = (bass + (1.0 - stereo_spread) * mid_l + stereo_spread * mid_r + hi_r * (0.5 + stereo_spread)) * 0.4;
    }

    for (double beat = 0.1; beat < duration - 0.1; beat += 0.5) {
        const size_t idx = static_cast<size_t>(beat * sr_f);
        const size_t env_len = std::min(static_cast<size_t>(0.08 * sr_f), n - idx);
        for (size_t k = 0; k < env_len; ++k) {
            const double tt = static_cast<double>(k) / sr_f;
            const double hit = 0.14 * std::exp(-tt * 35.0) * (std::sin(2.0 * dsp::kPi * 110.0 * tt) + 0.3 * next_noise());
            out.left[idx + k] += hit;
            out.right[idx + k] += hit;
        }
    }
    return out;
}

void test_lufs_scaling() {
    std::cout << "[1/8] test_lufs_scaling\n";
    auto sig = make_musical_test_track(44100, 2.5, 0.25, 0.15, 0.10, 0.3, 1);
    auto doubled = sig;
    for (double& x : doubled.left) x *= 2.0;
    for (double& x : doubled.right) x *= 2.0;
    const auto [l1, _s1, _r1] = dsp::measure_lufs(sig);
    const auto [l2, _s2, _r2] = dsp::measure_lufs(doubled);
    check(std::abs((l2 - l1) - 6.02) < 0.15, "Expected +6.02 LU delta, got " + std::to_string(l2 - l1));
}

void test_reference_matching() {
    std::cout << "[2/8] test_reference_matching\n";
    auto target = make_musical_test_track(44100, 3.0, 0.45, 0.14, 0.03, 0.1, 10);
    for (double& x : target.left) x *= 0.4;
    for (double& x : target.right) x *= 0.4;

    auto ref = make_musical_test_track(44100, 3.0, 0.22, 0.18, 0.20, 0.7, 20);
    for (double& x : ref.left) x *= 1.4;
    for (double& x : ref.right) x *= 1.4;

    const auto t_an = dsp::analyze_audio(target, false);
    const auto r_an = dsp::analyze_audio(ref, false);
    const auto [params, insights] = dsp::compute_assistant_settings(t_an, r_an, "Test Ref");
    check(!insights.empty(), "Expected assistant insights");

    const auto [mastered, _drive] = dsp::process_master(target, params);
    const auto m_an = dsp::analyze_audio(mastered, false);

    check(std::abs(m_an.integrated_lufs - params.maximizer.target_lufs) < 0.8,
          "LUFS mismatch: got " + std::to_string(m_an.integrated_lufs) + " vs " + std::to_string(params.maximizer.target_lufs));
    check(m_an.true_peak_dbtp.value() <= params.maximizer.ceiling_dbtp + 0.15,
          "True peak exceeded ceiling: " + std::to_string(m_an.true_peak_dbtp.value()));

    auto rms_diff = [](const std::vector<double>& a, const std::vector<double>& b) {
        double s = 0.0;
        for (size_t i = 0; i < a.size(); ++i) s += (a[i] - b[i]) * (a[i] - b[i]);
        return std::sqrt(s / static_cast<double>(a.size()));
    };
    const double err_before = rms_diff(r_an.spectrum.relative_db, t_an.spectrum.relative_db);
    const double err_after = rms_diff(r_an.spectrum.relative_db, m_an.spectrum.relative_db);
    check(err_after < err_before, "Spectral error did not decrease");
}

void test_maximizer_no_hard_clipping() {
    std::cout << "[3/8] test_maximizer_no_hard_clipping\n";
    constexpr uint32_t sr = 44100;
    constexpr size_t n = sr * 2;
    constexpr double freq = 440.0;
    dsp::StereoAudio audio = dsp::StereoAudio::zeros(n, sr);
    for (size_t i = 0; i < n; ++i) {
        const double v = 0.25 * std::sin(2.0 * dsp::kPi * freq * static_cast<double>(i) / static_cast<double>(sr));
        audio.left[i] = v;
        audio.right[i] = v;
    }

    dsp::MaximizerParams cfg;
    cfg.enabled = true;
    cfg.target_lufs = -5.0;
    cfg.ceiling_dbtp = -1.0;
    cfg.release_ms = 85.0;
    cfg.soft_clip = 0.35;

    const auto [out, _drive] = dsp::apply_maximizer(audio, cfg);
    const double tp_db = dsp::measure_true_peak_db(out);
    check(tp_db <= cfg.ceiling_dbtp + 0.05, "True peak exceeded ceiling: " + std::to_string(tp_db));

    const size_t start = sr / 2;
    const size_t len = sr;
    double cos_acc = 0.0, sin_acc = 0.0, total_sq = 0.0;
    for (size_t k = 0; k < len; ++k) {
        const size_t i = start + k;
        const double ph = 2.0 * dsp::kPi * freq * static_cast<double>(i) / static_cast<double>(sr);
        const double x = out.left[i];
        total_sq += x * x;
        cos_acc += x * std::cos(ph);
        sin_acc += x * std::sin(ph);
    }
    const double total_pow = total_sq / static_cast<double>(len);
    const double fund_amp = (2.0 / static_cast<double>(len)) * std::hypot(cos_acc, sin_acc);
    const double fund_pow = 0.5 * fund_amp * fund_amp;
    const double thd = std::sqrt(std::max(0.0, total_pow - fund_pow) / std::max(1e-12, fund_pow));
    check(thd < 0.03, "Expected clean limiting (THD < 3%), got " + std::to_string(thd * 100.0) + "%");
}

void test_lr4_flat_crossover() {
    std::cout << "[4/8] test_lr4_flat_crossover\n";
    constexpr uint32_t sr = 44100;
    constexpr size_t n = sr * 2;
    for (double freq : {120.0, 700.0, 4000.0}) {
        dsp::StereoAudio audio = dsp::StereoAudio::zeros(n, sr);
        for (size_t i = 0; i < n; ++i) {
            const double v = 0.5 * std::sin(2.0 * dsp::kPi * freq * static_cast<double>(i) / static_cast<double>(sr));
            audio.left[i] = v;
            audio.right[i] = v;
        }
        const auto bands = dsp::split_lr4_4bands(audio);
        const size_t skip = sr / 2;
        double in_sq = 0.0, out_sq = 0.0;
        for (size_t i = skip; i < n; ++i) {
            in_sq += audio.left[i] * audio.left[i];
            const double s = bands[0].left[i] + bands[1].left[i] + bands[2].left[i] + bands[3].left[i];
            out_sq += s * s;
        }
        const double diff_db = 10.0 * std::log10(out_sq / std::max(1e-12, in_sq));
        check(std::abs(diff_db) < 0.15, "LR4 ripple at " + std::to_string(freq) + " Hz: " + std::to_string(diff_db) + " dB");
    }
}

void test_stems_reconstruction_and_autobalance() {
    std::cout << "[5/8] test_stems_reconstruction_and_autobalance\n";
    auto sig = make_musical_test_track(44100, 1.5, 0.30, 0.18, 0.12, 0.4, 7);
    auto stems = dsp::split_stems_dsp(sig);
    check(stems.size() == 4, "Expected 4 stems");

    double max_err = 0.0;
    for (size_t i = 0; i < sig.size(); ++i) {
        const double rl = stems["vocals"].left[i] + stems["drums"].left[i] + stems["bass"].left[i] + stems["other"].left[i];
        const double rr = stems["vocals"].right[i] + stems["drums"].right[i] + stems["bass"].right[i] + stems["other"].right[i];
        max_err = std::max(max_err, std::max(std::abs(rl - sig.left[i]), std::abs(rr - sig.right[i])));
    }
    check(max_err < 1e-9, "Stem reconstruction error too high: " + std::to_string(max_err));

    auto preset = dsp::find_preset("modern_pop")->to_analysis();
    auto [strips, notes] = dsp::auto_balance_stems_to_reference(stems, sig.sr, preset);
    check(strips.size() == 4 && !notes.empty(), "Expected auto-balance strips and notes");
}

void test_stem_mix_headroom_guard() {
    std::cout << "[6/8] test_stem_mix_headroom_guard\n";
    auto sig = make_musical_test_track(44100, 1.2, 0.45, 0.35, 0.25, 0.5, 99);
    auto stems = dsp::split_stems_dsp(sig);
    std::map<std::string, dsp::StemStrip> strips;
    for (const auto& [k, _] : stems) {
        auto s = dsp::default_stem_strip(k);
        s.gain_db = 6.0;
        strips[k] = s;
    }
    auto mixed = dsp::mix_stems(stems, sig.sr, strips);
    const double tp_db = dsp::measure_true_peak_db(mixed);
    check(tp_db <= -0.95, "Stem mix exceeded headroom guard: " + std::to_string(tp_db));
}

void test_ab_gain_match_no_clipping() {
    std::cout << "[7/8] test_ab_gain_match_no_clipping\n";
    auto quiet_target = make_musical_test_track(44100, 1.5, 0.20, 0.12, 0.08, 0.3, 11);
    auto loud_ref = make_musical_test_track(44100, 1.5, 0.75, 0.50, 0.35, 0.5, 22);
    auto t_an = dsp::analyze_audio(quiet_target, false);
    auto r_an = dsp::analyze_audio(loud_ref, false);
    auto [params, _ins] = dsp::compute_assistant_settings(t_an, r_an, "Loud Ref");
    auto [mastered, _dr] = dsp::process_master(quiet_target, params);
    auto m_an = dsp::analyze_audio(mastered, false);

    auto gains = session::compute_safe_ab_gains(m_an, t_an, r_an);
    check(m_an.true_peak_dbtp.value() + gains.master_db <= -0.45, "Master playback clipped");
    check(t_an.true_peak_dbtp.value() + gains.target_db <= -0.45, "Target playback clipped");
    check(r_an.true_peak_dbtp.value() + gains.reference_db <= -0.45, "Ref playback clipped");
    check(std::abs((m_an.integrated_lufs + gains.master_db) - (t_an.integrated_lufs + gains.target_db)) < 0.05,
          "Master/Target LUFS mismatch");
    check(std::abs((m_an.integrated_lufs + gains.master_db) - (r_an.integrated_lufs + gains.reference_db)) < 0.05,
          "Master/Ref LUFS mismatch");
}

void test_audio_io_roundtrip() {
    std::cout << "[8/8] test_audio_io_roundtrip (WAV/FLAC/AIFF/ALAC/AAC/CAF + bit depths & SR)\n";
    auto sig = make_musical_test_track(44100, 1.0, 0.25, 0.15, 0.10, 0.3, 42);
    const auto tmp = std::filesystem::temp_directory_path() / "auramaster_cpp_test";
    std::filesystem::create_directories(tmp);

    struct ExportCase {
        const char* tag;
        audio::ExportOptions opts;
        uint32_t expected_sr;
        bool check_exact_len;
    };

    const std::vector<ExportCase> cases = {
        {"wav_16_tpdf", {audio::ExportFormat::Wav,  audio::BitDepth::Int16,   256, 0,     audio::DitherMode::Tpdf, false}, 44100, true},
        {"wav_24",      {audio::ExportFormat::Wav,  audio::BitDepth::Int24,   256, 0,     audio::DitherMode::None, false}, 44100, true},
        {"wav_32i",     {audio::ExportFormat::Wav,  audio::BitDepth::Int32,   256, 0,     audio::DitherMode::None, false}, 44100, true},
        {"wav_32f_48k", {audio::ExportFormat::Wav,  audio::BitDepth::Float32, 256, 48000, audio::DitherMode::None, false}, 48000, false},
        {"wav_16_mono", {audio::ExportFormat::Wav,  audio::BitDepth::Int16,   256, 0,     audio::DitherMode::Tpdf, true},  44100, true},
        {"flac_16",     {audio::ExportFormat::Flac, audio::BitDepth::Int16,   256, 0,     audio::DitherMode::Tpdf, false}, 44100, true},
        {"flac_24",     {audio::ExportFormat::Flac, audio::BitDepth::Int24,   256, 0,     audio::DitherMode::None, false}, 44100, true},
        {"aiff_16",     {audio::ExportFormat::Aiff, audio::BitDepth::Int16,   256, 0,     audio::DitherMode::Tpdf, false}, 44100, true},
        {"aiff_24",     {audio::ExportFormat::Aiff, audio::BitDepth::Int24,   256, 0,     audio::DitherMode::None, false}, 44100, true},
        {"aiff_32f",    {audio::ExportFormat::Aiff, audio::BitDepth::Float32, 256, 0,     audio::DitherMode::None, false}, 44100, true},
        {"alac_16",     {audio::ExportFormat::Alac, audio::BitDepth::Int16,   256, 0,     audio::DitherMode::Tpdf, false}, 44100, true},
        {"alac_24",     {audio::ExportFormat::Alac, audio::BitDepth::Int24,   256, 0,     audio::DitherMode::None, false}, 44100, true},
        {"aac_128",     {audio::ExportFormat::Aac,  audio::BitDepth::Int24,   128, 0,     audio::DitherMode::None, false}, 44100, false},
        {"aac_320_48k", {audio::ExportFormat::Aac,  audio::BitDepth::Int24,   320, 48000, audio::DitherMode::None, false}, 48000, false},
        {"caf_24",      {audio::ExportFormat::Caf,  audio::BitDepth::Int24,   256, 0,     audio::DitherMode::None, false}, 44100, true},
        {"caf_32f",     {audio::ExportFormat::Caf,  audio::BitDepth::Float32, 256, 0,     audio::DitherMode::None, false}, 44100, true},
    };

    for (const auto& tc : cases) {
        const std::string ext = audio::export_format_extension(tc.opts.format);
        const std::string out = (tmp / (std::string("test_") + tc.tag + "." + ext)).string();
        const uint64_t sz = audio::save_audio(sig, out, tc.opts);
        check(sz > 1000, std::string("Exported file too small for ") + tc.tag);
        const auto loaded = audio::load_audio(out);
        check(loaded.sr == tc.expected_sr, std::string("Sample rate mismatch for ") + tc.tag +
                                               ": got " + std::to_string(loaded.sr));
        if (tc.check_exact_len) {
            check(loaded.size() == sig.size(), std::string("Frame count mismatch for ") + tc.tag);
        } else {
            check(loaded.size() > 10000, std::string("Decoded audio too short for ") + tc.tag);
        }
        std::error_code ec;
        std::filesystem::remove(out, ec);
    }
    std::error_code ec;
    std::filesystem::remove(tmp, ec);
}

} // namespace

int main() {
    test_lufs_scaling();
    test_reference_matching();
    test_maximizer_no_hard_clipping();
    test_lr4_flat_crossover();
    test_stems_reconstruction_and_autobalance();
    test_stem_mix_headroom_guard();
    test_ab_gain_match_no_clipping();
    test_audio_io_roundtrip();

    if (g_failed == 0) {
        std::cout << "ALL 8 C++20 DSP & AUDIO TESTS PASSED.\n";
        return 0;
    }
    std::cerr << g_failed << " assertion(s) failed.\n";
    return 1;
}
