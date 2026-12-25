#pragma once

#import <Cocoa/Cocoa.h>
#include "../dsp/types.hpp"
#include <functional>
#include <map>
#include <string>
#include <vector>

@interface AMStemMixer : NSView
- (void)updateStemNames:(const std::map<std::string, std::string>&)names
                 strips:(const std::map<std::string, auramaster::dsp::StemStrip>&)strips
         hasTargetTrack:(BOOL)hasTarget
                  notes:(const std::vector<std::string>&)notes
                   busy:(BOOL)busy;

- (void)setLoadStemCallback:(std::function<void(const std::string&)>)cb;
- (void)setSplitCallback:(std::function<void()>)cb;
- (void)setAutoBalanceCallback:(std::function<void()>)cb;
- (void)setStripChangeCallback:(std::function<void(const std::string&, const auramaster::dsp::StemStrip&)>)cb;
- (void)setApplyMixCallback:(std::function<void()>)cb;
@end
