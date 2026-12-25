#pragma once

#import <Cocoa/Cocoa.h>
#include "../audio/player.hpp"
#include "../dsp/types.hpp"
#include <functional>
#include <optional>
#include <string>
#include <vector>

@interface AMMetersPanel : NSView
- (void)updateTarget:(const std::optional<auramaster::dsp::TrackAnalysis>&)target
           reference:(const std::optional<auramaster::dsp::TrackAnalysis>&)ref
              master:(const std::optional<auramaster::dsp::TrackAnalysis>&)master
            insights:(const std::vector<auramaster::dsp::AssistantInsight>&)insights
            refLabel:(const std::string&)refLabel;

- (void)updateLiveMeters:(const auramaster::audio::LiveMeterSnapshot&)meters playing:(BOOL)playing;
- (void)setExportCallback:(std::function<void()>)cb;
@end
