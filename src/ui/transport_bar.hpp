#pragma once

#import <Cocoa/Cocoa.h>
#include "../audio/player.hpp"
#include "../dsp/types.hpp"
#include <functional>
#include <vector>

@interface AMTransportBar : NSView
- (void)updateWaveform:(const std::vector<double>&)waveform
           durationSec:(double)duration
          activeSource:(auramaster::audio::ABSource)src
             hasMaster:(BOOL)hasMaster
             hasTarget:(BOOL)hasTarget
          hasReference:(BOOL)hasRef
             gainMatch:(BOOL)gainMatch
               abGains:(const auramaster::dsp::ABGains&)abGains
               playing:(BOOL)playing
           currentTime:(double)curTime;

- (void)setPlayToggleCallback:(std::function<void()>)cb;
- (void)setRestartCallback:(std::function<void()>)cb;
- (void)setSeekCallback:(std::function<void(double)>)cb;
- (void)setLoopCallback:(std::function<void(BOOL, double, double)>)cb;
- (void)setSourceCallback:(std::function<void(auramaster::audio::ABSource)>)cb;
- (void)setGainMatchCallback:(std::function<void()>)cb;
- (void)setVolumeCallback:(std::function<void(double)>)cb;
@end
