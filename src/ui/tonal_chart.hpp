#pragma once

#import <Cocoa/Cocoa.h>
#include "../dsp/types.hpp"
#include <functional>
#include <optional>
#include <string>

@interface AMTonalBalanceChart : NSView
- (void)updateTarget:(const std::optional<auramaster::dsp::TrackAnalysis>&)target
           reference:(const std::optional<auramaster::dsp::TrackAnalysis>&)ref
              master:(const std::optional<auramaster::dsp::TrackAnalysis>&)master
              params:(const auramaster::dsp::MasteringParams&)params
            refLabel:(const std::string&)refLabel;

- (void)setTrimChangeCallback:(std::function<void(int bandIdx, double db)>)cb;
@end
