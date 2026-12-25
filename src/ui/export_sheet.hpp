#pragma once

#import <Cocoa/Cocoa.h>
#include "../audio/audio_io.hpp"
#include "../dsp/types.hpp"
#include <functional>
#include <optional>
#include <string>

namespace auramaster::ui {

void present_export_sheet(NSWindow* parentWindow,
                          const std::string& songName,
                          const std::string& sourceLabel,
                          const std::optional<dsp::TrackAnalysis>& activeAnalysis,
                          bool afconvertAvailable,
                          std::function<uint64_t(const std::string& outPath, const audio::ExportOptions& opts)> exportFn);

} // namespace auramaster::ui
