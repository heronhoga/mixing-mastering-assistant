#pragma once

#include "types.hpp"
#include <map>
#include <string>
#include <utility>
#include <vector>

namespace auramaster::dsp {

StemStrip default_stem_strip(const std::string& name);

std::map<std::string, StereoAudio> split_stems_dsp(const StereoAudio& audio);

StereoAudio mix_stems(const std::map<std::string, StereoAudio>& stems,
                      uint32_t sr,
                      const std::map<std::string, StemStrip>& strips);

std::pair<std::map<std::string, StemStrip>, std::vector<std::string>> auto_balance_stems_to_reference(
    const std::map<std::string, StereoAudio>& stems,
    uint32_t sr,
    const TrackAnalysis& ref_analysis);

} // namespace auramaster::dsp
