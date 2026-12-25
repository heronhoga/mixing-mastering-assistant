#pragma once

#include "../audio/audio_io.hpp"
#include "../dsp/types.hpp"
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <utility>
#include <vector>

namespace auramaster::session {

/// Compute loudness-matched A/B/Reference playback gains without ever boosting any source
/// past -0.5 dBTP headroom.
dsp::ABGains compute_safe_ab_gains(const std::optional<dsp::TrackAnalysis>& master,
                                   const std::optional<dsp::TrackAnalysis>& target,
                                   const std::optional<dsp::TrackAnalysis>& reference);

struct SessionSnapshot {
    uint32_t sr = 44100;
    std::string target_name;
    std::optional<dsp::TrackAnalysis> target_analysis;

    std::string ref_name;
    std::string ref_preset_id;
    bool has_ref_audio = false;
    dsp::TrackAnalysis ref_analysis;

    dsp::MasteringParams params;
    std::optional<dsp::MasteringParams> assistant_baseline;
    std::optional<dsp::TrackAnalysis> master_analysis;
    std::vector<dsp::AssistantInsight> insights;
    dsp::ABGains ab_gains;

    bool stem_mode = false;
    std::map<std::string, std::string> stem_names;
    std::map<std::string, dsp::StemStrip> stem_strips;
    std::vector<std::string> stem_notes;

    std::shared_ptr<const dsp::StereoAudio> target_audio;
    std::shared_ptr<const dsp::StereoAudio> ref_audio;
    std::shared_ptr<const dsp::StereoAudio> master_audio;
};

class Session {
public:
    Session();

    SessionSnapshot snapshot() const;
    std::vector<dsp::GenrePreset> presets() const { return presets_; }

    void load_target(const std::string& path);
    void load_reference(const std::string& path);
    void load_stem(const std::string& stem_key, const std::string& path);
    void select_preset(const std::string& preset_id);

    double run_assistant();
    double process_master(const dsp::MasteringParams& params, std::optional<bool> use_stems = std::nullopt);

    double split_stems();
    void auto_balance_stems();
    double render_stem_mix(const std::map<std::string, dsp::StemStrip>& strips,
                           bool run_master,
                           const std::optional<dsp::MasteringParams>& params);

    uint64_t export_master(const std::string& out_path, const audio::ExportOptions& opts) const;
    uint64_t export_master(const std::string& out_path, const std::string& fmt) const;
    uint64_t export_active_audio(const std::string& out_path, const audio::ExportOptions& opts) const;

private:
    const dsp::StereoAudio& active_input_audio() const;
    std::pair<dsp::TrackAnalysis, std::string> active_ref_analysis() const;
    void refresh_ab_gains();

    std::vector<dsp::GenrePreset> presets_;
    uint32_t sr_ = 44100;

    std::shared_ptr<dsp::StereoAudio> target_audio_;
    std::string target_name_;
    std::optional<dsp::TrackAnalysis> target_analysis_;

    std::shared_ptr<dsp::StereoAudio> ref_audio_;
    std::string ref_name_;
    std::optional<dsp::TrackAnalysis> ref_analysis_;
    std::string ref_preset_id_;

    std::map<std::string, dsp::StereoAudio> stems_;
    std::map<std::string, std::string> stem_names_;
    std::map<std::string, dsp::StemStrip> stem_strips_;
    std::vector<std::string> stem_notes_;
    bool stem_mode_ = false;
    std::shared_ptr<dsp::StereoAudio> stem_mix_audio_;

    dsp::MasteringParams params_;
    std::optional<dsp::MasteringParams> assistant_baseline_;
    std::shared_ptr<dsp::StereoAudio> master_audio_;
    std::optional<dsp::TrackAnalysis> master_analysis_;
    std::vector<dsp::AssistantInsight> insights_;
    dsp::ABGains ab_gains_;
};

} // namespace auramaster::session
