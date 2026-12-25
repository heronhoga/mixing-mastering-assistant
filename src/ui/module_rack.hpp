#pragma once

#import <Cocoa/Cocoa.h>
#include "../dsp/types.hpp"
#include <functional>
#include <optional>

@interface AMModuleRack : NSView
- (void)updateParams:(const auramaster::dsp::MasteringParams&)params
           canRender:(BOOL)canRender
        isProcessing:(BOOL)isProcessing
  hasAssistantBaseline:(BOOL)hasBaseline
               dirty:(BOOL)dirty
             refLufs:(std::optional<double>)refLufs;

- (void)setChangeCallback:(std::function<void(const auramaster::dsp::MasteringParams&)>)cb;
- (void)setApplyCallback:(std::function<void(const auramaster::dsp::MasteringParams&)>)cb;
- (void)setResetCallback:(std::function<void()>)cb;
@end
