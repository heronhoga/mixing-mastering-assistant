#pragma once

#include "types.hpp"
#include <optional>
#include <string>
#include <utility>
#include <vector>

namespace auramaster::dsp {

std::vector<GenrePreset> genre_presets();
std::optional<GenrePreset> find_preset(const std::string& id);
MasteringParams default_mastering_params();

std::pair<MasteringParams, std::vector<AssistantInsight>> compute_assistant_settings(
    const TrackAnalysis& target,
    const TrackAnalysis& reference,
    const std::string& ref_label);

} // namespace auramaster::dsp
