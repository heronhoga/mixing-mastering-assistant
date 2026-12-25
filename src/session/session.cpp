#include "session.hpp"

#include "../audio/audio_io.hpp"
#include "../dsp/analyzer.hpp"
#include "../dsp/assistant.hpp"
#include "../dsp/processor.hpp"
#include "../dsp/stems.hpp"

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <filesystem>
#include <stdexcept>

namespace auramaster::session {

dsp::ABGains compute_safe_ab_gains(const std::optional<dsp::TrackAnalysis>& master,
                                   const std::optional<dsp::TrackAnalysis>& target,
                                   const std::optional<dsp::TrackAnalysis>& reference) {
    if (!master.has_value()) {
        return dsp::ABGains{};
    }
    const auto& ma = *master;
    const double m_lufs = ma.integrated_lufs;
    const double m_pk = ma.true_peak_dbtp.value_or(ma.sample_peak_dbfs.value_or(0.0));
    constexpr double m_raw = 0.0;

    double t_raw = 0.0;
    std::optional<double> t_out_pk;
    if (target.has_value()) {
        t_raw = std::clamp(m_lufs - target->integrated_lufs, -18.0, 18.0);
        const double pk = target->true_peak_dbtp.value_or(target->sample_peak_dbfs.value_or(0.0));
        t_out_pk = pk + t_raw;
    }

    double r_raw = 0.0;
    std::optional<double> r_out_pk;
    if (reference.has_value()) {
        r_raw = std::clamp(m_lufs - reference->integrated_lufs, -18.0, 18.0);
        const double pk = reference->true_peak_dbtp.value_or(reference->sample_peak_dbfs.value_or(0.0));
        r_out_pk = pk + r_raw;
    }

    double max_out_pk = m_pk + m_raw;
    if (t_out_pk.has_value()) max_out_pk = std::max(max_out_pk, *t_out_pk);
    if (r_out_pk.has_value()) max_out_pk = std::max(max_out_pk, *r_out_pk);

    constexpr double kSafeHeadroomDb = -0.5;
    const double shift = std::max(0.0, max_out_pk - kSafeHeadroomDb);

    return dsp::ABGains{
        dsp::round_n(std::clamp(m_raw - shift, -24.0, 12.0), 2),
        dsp::round_n(std::clamp(t_raw - shift, -24.0, 12.0), 2),
        dsp::round_n(std::clamp(r_raw - shift, -24.0, 12.0), 2),
    };
}

Session::Session() : presets_(dsp::genre_presets()), params_(dsp::default_mastering_params()) {
    for (const char* name : dsp::kStemNames) {
        stem_strips_[name] = dsp::default_stem_strip(name);
    }
    if (!presets_.empty()) {
        ref_preset_id_ = presets_[0].id;
        ref_name_ = presets_[0].name;
    }
}

SessionSnapshot Session::snapshot() const {
    SessionSnapshot s;
    s.sr = sr_;
    s.target_name = target_name_;
    s.target_analysis = target_analysis_;
    s.ref_name = ref_name_;
    s.ref_preset_id = ref_preset_id_;
    s.has_ref_audio = (ref_audio_ != nullptr);
    s.ref_analysis = active_ref_analysis().first;
    s.params = params_;
    s.assistant_baseline = assistant_baseline_;
    s.master_analysis = master_analysis_;
    s.insights = insights_;
    s.ab_gains = ab_gains_;
    s.stem_mode = stem_mode_;
    s.stem_names = stem_names_;
    s.stem_strips = stem_strips_;
    s.stem_notes = stem_notes_;
    s.target_audio = (stem_mode_ && stem_mix_audio_) ? stem_mix_audio_ : target_audio_;
    s.ref_audio = ref_audio_;
    s.master_audio = master_audio_;
    return s;
}

const dsp::StereoAudio& Session::active_input_audio() const {
    if (stem_mode_ && stem_mix_audio_) return *stem_mix_audio_;
    if (target_audio_) return *target_audio_;
    throw std::runtime_error("No input song or stems loaded.");
}

std::pair<dsp::TrackAnalysis, std::string> Session::active_ref_analysis() const {
    if (ref_analysis_.has_value()) {
        return {*ref_analysis_, ref_name_.empty() ? "Reference Track" : ref_name_};
    }
    const auto preset = dsp::find_preset(ref_preset_id_).value_or(presets_.front());
    return {preset.to_analysis(), preset.name};
}

void Session::refresh_ab_gains() {
    ab_gains_ = compute_safe_ab_gains(master_analysis_, target_analysis_, ref_analysis_);
}

void Session::load_target(const std::string& path) {
    auto audio = audio::load_audio(path, std::nullopt);
    auto analysis = dsp::analyze_audio(audio, true);
    sr_ = audio.sr;
    target_audio_ = std::make_shared<dsp::StereoAudio>(std::move(audio));
    target_name_ = std::filesystem::path(path).filename().string();
    target_analysis_ = std::move(analysis);
    stem_mode_ = false;
    master_audio_.reset();
    master_analysis_.reset();
    insights_.clear();
    assistant_baseline_.reset();
    refresh_ab_gains();
}

void Session::load_reference(const std::string& path) {
    const std::optional<uint32_t> sr_opt = (target_audio_ || !stems_.empty()) ? std::optional<uint32_t>(sr_) : std::nullopt;
    auto audio = audio::load_audio(path, sr_opt);
    auto analysis = dsp::analyze_audio(audio, true);
    if (!target_audio_ && stems_.empty()) sr_ = audio.sr;
    ref_audio_ = std::make_shared<dsp::StereoAudio>(std::move(audio));
    ref_name_ = std::filesystem::path(path).filename().string();
    ref_preset_id_.clear();
    ref_analysis_ = std::move(analysis);
    refresh_ab_gains();
}

void Session::load_stem(const std::string& stem_key, const std::string& path) {
    const std::optional<uint32_t> sr_opt = (target_audio_ || !stems_.empty()) ? std::optional<uint32_t>(sr_) : std::nullopt;
    auto audio = audio::load_audio(path, sr_opt);
    if (stems_.empty() && !target_audio_) sr_ = audio.sr;

    stems_[stem_key] = std::move(audio);
    stem_names_[stem_key] = std::filesystem::path(path).filename().string();
    if (!stem_strips_.count(stem_key)) {
        stem_strips_[stem_key] = dsp::default_stem_strip(stem_key);
    }
    stem_mode_ = true;
    if (target_name_.empty()) target_name_ = "Stem Mix";

    auto mix = dsp::mix_stems(stems_, sr_, stem_strips_);
    auto mix_an = dsp::analyze_audio(mix, true);
    stem_mix_audio_ = std::make_shared<dsp::StereoAudio>(std::move(mix));
    target_analysis_ = std::move(mix_an);
    refresh_ab_gains();
}

void Session::select_preset(const std::string& preset_id) {
    const auto p = dsp::find_preset(preset_id);
    if (!p.has_value()) throw std::runtime_error("Unknown preset: " + preset_id);
    ref_audio_.reset();
    ref_analysis_.reset();
    ref_preset_id_ = preset_id;
    ref_name_ = p->name;
    refresh_ab_gains();
}

double Session::run_assistant() {
    const auto t0 = std::chrono::steady_clock::now();
    const auto& inp = active_input_audio();
    if (!target_analysis_.has_value()) {
        target_analysis_ = dsp::analyze_audio(inp, true);
    }
    const auto [ref_an, ref_label] = active_ref_analysis();
    auto [params, insights] = dsp::compute_assistant_settings(*target_analysis_, ref_an, ref_label);
    auto [mastered, _drive] = dsp::process_master(inp, params);
    auto master_an = dsp::analyze_audio(mastered, true);

    params_ = params;
    assistant_baseline_ = params;
    insights_ = std::move(insights);
    master_audio_ = std::make_shared<dsp::StereoAudio>(std::move(mastered));
    master_analysis_ = std::move(master_an);
    refresh_ab_gains();

    const auto elapsed = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
    return dsp::round_n(elapsed, 1);
}

double Session::process_master(const dsp::MasteringParams& params, std::optional<bool> use_stems) {
    const auto t0 = std::chrono::steady_clock::now();
    if (use_stems.has_value()) {
        stem_mode_ = (*use_stems) && !stems_.empty();
    }
    const auto& inp = active_input_audio();
    auto [mastered, _drive] = dsp::process_master(inp, params);
    auto master_an = dsp::analyze_audio(mastered, true);

    params_ = params;
    master_audio_ = std::make_shared<dsp::StereoAudio>(std::move(mastered));
    master_analysis_ = std::move(master_an);
    refresh_ab_gains();

    const auto elapsed = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
    return dsp::round_n(elapsed, 1);
}

double Session::split_stems() {
    if (!target_audio_) throw std::runtime_error("Load a target song first before splitting stems.");
    const auto t0 = std::chrono::steady_clock::now();
    auto stems = dsp::split_stems_dsp(*target_audio_);

    stem_names_.clear();
    stem_strips_.clear();
    for (const auto& [k, _] : stems) {
        std::string cap = k;
        if (!cap.empty()) cap[0] = static_cast<char>(std::toupper(static_cast<unsigned char>(cap[0])));
        stem_names_[k] = cap + " (C++ DSP)";
        stem_strips_[k] = dsp::default_stem_strip(k);
    }

    auto mix = dsp::mix_stems(stems, target_audio_->sr, stem_strips_);
    stems_ = std::move(stems);
    stem_mode_ = true;
    stem_mix_audio_ = std::make_shared<dsp::StereoAudio>(std::move(mix));

    const double elapsed = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
    char buf[96];
    std::snprintf(buf, sizeof(buf), "Separated into 4 stems in %.2fs.", elapsed / 1000.0);
    stem_notes_ = {buf};
    return dsp::round_n(elapsed, 1);
}

void Session::auto_balance_stems() {
    if (stems_.empty()) throw std::runtime_error("No stems loaded or separated yet.");
    const auto [ref_an, _label] = active_ref_analysis();
    auto [strips, notes] = dsp::auto_balance_stems_to_reference(stems_, sr_, ref_an);
    auto mix = dsp::mix_stems(stems_, sr_, strips);
    auto mix_an = dsp::analyze_audio(mix, true);

    stem_strips_ = std::move(strips);
    stem_notes_ = std::move(notes);
    stem_mode_ = true;
    stem_mix_audio_ = std::make_shared<dsp::StereoAudio>(std::move(mix));
    target_analysis_ = std::move(mix_an);
    refresh_ab_gains();
}

double Session::render_stem_mix(const std::map<std::string, dsp::StemStrip>& strips,
                                bool run_master,
                                const std::optional<dsp::MasteringParams>& params) {
    if (stems_.empty()) throw std::runtime_error("No stems loaded.");
    const auto t0 = std::chrono::steady_clock::now();

    auto mix = dsp::mix_stems(stems_, sr_, strips);
    auto mix_an = dsp::analyze_audio(mix, true);

    stem_strips_ = strips;
    stem_mode_ = true;
    target_analysis_ = std::move(mix_an);

    if (run_master) {
        const auto p = params.value_or(params_);
        auto [mastered, _drive] = dsp::process_master(mix, p);
        auto master_an = dsp::analyze_audio(mastered, true);
        params_ = p;
        master_audio_ = std::make_shared<dsp::StereoAudio>(std::move(mastered));
        master_analysis_ = std::move(master_an);
    }

    stem_mix_audio_ = std::make_shared<dsp::StereoAudio>(std::move(mix));
    refresh_ab_gains();

    const auto elapsed = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
    return dsp::round_n(elapsed, 1);
}

uint64_t Session::export_master(const std::string& out_path, const audio::ExportOptions& opts) const {
    if (!master_audio_) throw std::runtime_error("No mastered output to export yet.");
    return audio::save_audio(*master_audio_, out_path, opts);
}

uint64_t Session::export_master(const std::string& out_path, const std::string& fmt) const {
    if (!master_audio_) throw std::runtime_error("No mastered output to export yet.");
    return audio::save_audio(*master_audio_, out_path, fmt);
}

uint64_t Session::export_active_audio(const std::string& out_path, const audio::ExportOptions& opts) const {
    if (master_audio_) return audio::save_audio(*master_audio_, out_path, opts);
    return audio::save_audio(active_input_audio(), out_path, opts);
}

} // namespace auramaster::session
