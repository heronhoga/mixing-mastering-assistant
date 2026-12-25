#include "transport_bar.hpp"
#include "controls.hpp"
#include "theme.hpp"

#include <algorithm>
#include <cmath>
#include <cstdio>

using namespace auramaster;
using namespace auramaster::ui;

namespace {
std::string fmt_time(double sec) {
    const double s = std::max(0.0, sec);
    const int m = static_cast<int>(std::floor(s / 60.0));
    const double r = s - m * 60.0;
    char buf[32];
    std::snprintf(buf, sizeof(buf), "%02d:%04.1f", m, r);
    return buf;
}
} // namespace

@implementation AMTransportBar {
    std::vector<double> _waveform;
    double _duration;
    double _currentTime;
    audio::ABSource _activeSource;
    BOOL _hasMaster;
    BOOL _hasTarget;
    BOOL _hasRef;
    BOOL _gainMatch;
    dsp::ABGains _abGains;
    BOOL _playing;

    BOOL _loopEnabled;
    double _loopStart;
    double _loopEnd;
    double _dragStartSec;
    BOOL _draggingWave;

    AMStudioButton* _btnPlay;
    AMStudioButton* _btnRestart;
    AMStudioButton* _btnLoop;
    AMStudioButton* _btnMaster;
    AMStudioButton* _btnOriginal;
    AMStudioButton* _btnRef;
    AMStudioButton* _btnGainMatch;
    AMStudioSlider* _slVolume;

    std::function<void()> _onPlayToggle;
    std::function<void()> _onRestart;
    std::function<void(double)> _onSeek;
    std::function<void(BOOL, double, double)> _onLoop;
    std::function<void(audio::ABSource)> _onSource;
    std::function<void()> _onGainMatch;
    std::function<void(double)> _onVolume;
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _activeSource = audio::ABSource::Target;
        _gainMatch = YES;
        _dragStartSec = -1.0;

        __weak AMTransportBar* weakSelf = self;

        _btnPlay = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnPlay.titleText = @"Play";
        _btnPlay.style = AMButtonStyle::PrimaryAmber;
        [_btnPlay setActionCallback:[weakSelf]() { if (auto s = weakSelf; s && s->_onPlayToggle) s->_onPlayToggle(); }];
        [self addSubview:_btnPlay];

        _btnRestart = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnRestart.titleText = @"Start";
        _btnRestart.style = AMButtonStyle::Secondary;
        [_btnRestart setActionCallback:[weakSelf]() { if (auto s = weakSelf; s && s->_onRestart) s->_onRestart(); }];
        [self addSubview:_btnRestart];

        _btnLoop = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnLoop.titleText = @"Loop";
        _btnLoop.style = AMButtonStyle::Secondary;
        [_btnLoop setActionCallback:[weakSelf]() {
            if (auto s = weakSelf; s && s->_duration > 0.0) {
                s->_loopEnabled = !s->_loopEnabled;
                if (s->_loopEnabled && s->_loopEnd <= s->_loopStart + 0.5) {
                    s->_loopStart = std::max(0.0, s->_duration * 0.35);
                    s->_loopEnd = std::min(s->_duration, s->_loopStart + std::min(12.0, s->_duration * 0.3));
                }
                if (s->_onLoop) s->_onLoop(s->_loopEnabled, s->_loopStart, s->_loopEnd);
                [s syncButtons];
                [s setNeedsDisplay:YES];
            }
        }];
        [self addSubview:_btnLoop];

        auto mkSrcBtn = [&](NSString* title, audio::ABSource src) {
            AMStudioButton* b = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
            b.titleText = title;
            b.style = AMButtonStyle::Ghost;
            [b setActionCallback:[weakSelf, src]() { if (auto s = weakSelf; s && s->_onSource) s->_onSource(src); }];
            [self addSubview:b];
            return b;
        };
        _btnMaster   = mkSrcBtn(@"Master", audio::ABSource::Master);
        _btnOriginal = mkSrcBtn(@"Original", audio::ABSource::Target);
        _btnRef      = mkSrcBtn(@"Reference", audio::ABSource::Reference);

        _btnGainMatch = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnGainMatch.titleText = @"Gain Match: On";
        _btnGainMatch.style = AMButtonStyle::Secondary;
        [_btnGainMatch setActionCallback:[weakSelf]() { if (auto s = weakSelf; s && s->_onGainMatch) s->_onGainMatch(); }];
        [self addSubview:_btnGainMatch];

        _slVolume = [[AMStudioSlider alloc] initWithFrame:NSZeroRect];
        _slVolume.labelText = @"Volume";
        _slVolume.minValue = 0.0;
        _slVolume.maxValue = 1.0;
        _slVolume.stepValue = 0.01;
        _slVolume.defaultValue = 0.9;
        _slVolume.value = 0.9;
        _slVolume.positiveTone = AMSliderTone::Neutral;
        [_slVolume setFormatter:[](double v) {
            char b[16];
            std::snprintf(b, sizeof(b), "%d%%", static_cast<int>(std::round(v * 100.0)));
            return std::string(b);
        }];
        [_slVolume setChangeCallback:[weakSelf](double v) { if (auto s = weakSelf; s && s->_onVolume) s->_onVolume(v); }];
        [self addSubview:_slVolume];
    }
    return self;
}

- (BOOL)isFlipped { return YES; }

- (void)setPlayToggleCallback:(std::function<void()>)cb { _onPlayToggle = std::move(cb); }
- (void)setRestartCallback:(std::function<void()>)cb { _onRestart = std::move(cb); }
- (void)setSeekCallback:(std::function<void(double)>)cb { _onSeek = std::move(cb); }
- (void)setLoopCallback:(std::function<void(BOOL, double, double)>)cb { _onLoop = std::move(cb); }
- (void)setSourceCallback:(std::function<void(audio::ABSource)>)cb { _onSource = std::move(cb); }
- (void)setGainMatchCallback:(std::function<void()>)cb { _onGainMatch = std::move(cb); }
- (void)setVolumeCallback:(std::function<void(double)>)cb { _onVolume = std::move(cb); }

- (void)updateWaveform:(const std::vector<double>&)waveform
           durationSec:(double)duration
          activeSource:(audio::ABSource)src
             hasMaster:(BOOL)hasMaster
             hasTarget:(BOOL)hasTarget
          hasReference:(BOOL)hasRef
             gainMatch:(BOOL)gainMatch
               abGains:(const dsp::ABGains&)abGains
               playing:(BOOL)playing
           currentTime:(double)curTime {
    _waveform = waveform;
    _duration = duration;
    _activeSource = src;
    _hasMaster = hasMaster;
    _hasTarget = hasTarget;
    _hasRef = hasRef;
    _gainMatch = gainMatch;
    _abGains = abGains;
    _playing = playing;
    _currentTime = curTime;
    [self syncButtons];
    [self setNeedsDisplay:YES];
}

- (void)syncButtons {
    BOOL playable = _hasTarget || _hasMaster;
    _btnPlay.enabled = playable;
    _btnPlay.titleText = _playing ? @"Pause" : @"Play";
    _btnRestart.enabled = playable;
    _btnLoop.enabled = (_duration > 0.0);
    _btnLoop.style = _loopEnabled ? AMButtonStyle::ToggleActive : AMButtonStyle::Secondary;

    _btnMaster.enabled = _hasMaster;
    _btnOriginal.enabled = _hasTarget;
    _btnRef.enabled = _hasRef;

    _btnMaster.style   = (_activeSource == audio::ABSource::Master)    ? AMButtonStyle::PrimaryAmber : AMButtonStyle::Ghost;
    _btnOriginal.style = (_activeSource == audio::ABSource::Target)    ? AMButtonStyle::Secondary    : AMButtonStyle::Ghost;
    _btnRef.style      = (_activeSource == audio::ABSource::Reference) ? AMButtonStyle::SteelOutline : AMButtonStyle::Ghost;
    _btnOriginal.selected = (_activeSource == audio::ABSource::Target);
    _btnRef.selected = (_activeSource == audio::ABSource::Reference);

    double hint = (_activeSource == audio::ABSource::Target)
        ? _abGains.target_db
        : (_activeSource == audio::ABSource::Reference ? _abGains.reference_db : _abGains.master_db);

    if (_gainMatch && std::abs(hint) >= 0.1) {
        char buf[64];
        std::snprintf(buf, sizeof(buf), "Gain Match: On (%+.1f dB)", hint);
        _btnGainMatch.titleText = [NSString stringWithUTF8String:buf];
    } else {
        _btnGainMatch.titleText = _gainMatch ? @"Gain Match: On" : @"Gain Match: Off";
    }
    _btnGainMatch.style = _gainMatch ? AMButtonStyle::Secondary : AMButtonStyle::Ghost;
}

- (void)layout {
    [super layout];
    CGFloat w = self.bounds.size.width;
    constexpr CGFloat kWaveH = 44.0;
    CGFloat cy = kWaveH + 10.0;

    _btnPlay.frame    = NSMakeRect(16, cy, 58, 30);
    _btnRestart.frame = NSMakeRect(82, cy, 52, 30);
    _btnLoop.frame    = NSMakeRect(142, cy, 56, 30);

    // Center source switcher + gain match
    CGFloat centerX = std::max<CGFloat>(332.0, std::floor((w - 430.0) * 0.5));
    _btnMaster.frame    = NSMakeRect(centerX, cy, 70, 30);
    _btnOriginal.frame  = NSMakeRect(centerX + 74, cy, 72, 30);
    _btnRef.frame       = NSMakeRect(centerX + 150, cy, 82, 30);
    _btnGainMatch.frame = NSMakeRect(centerX + 244, cy, 174, 30);

    // Right volume slider
    _slVolume.frame = NSMakeRect(w - 156, kWaveH + 5, 140, 38);
}

- (double)secFromPoint:(NSPoint)p {
    if (_duration <= 0.0) return 0.0;
    CGFloat pad = 12.0;
    CGFloat ww = std::max<CGFloat>(1.0, self.bounds.size.width - pad * 2.0);
    double r = std::clamp<double>((p.x - pad) / ww, 0.0, 1.0);
    return r * _duration;
}

- (void)mouseDown:(NSEvent*)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (p.y <= 44.0 && _duration > 0.0) {
        _draggingWave = YES;
        double t = [self secFromPoint:p];
        _dragStartSec = t;
        if (_onSeek) _onSeek(t);
    }
}

- (void)mouseDragged:(NSEvent*)event {
    if (!_draggingWave || _duration <= 0.0) return;
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    double t = [self secFromPoint:p];
    if (std::abs(t - _dragStartSec) > 0.3) {
        _loopStart = std::min(_dragStartSec, t);
        _loopEnd = std::max(_dragStartSec, t);
        _loopEnabled = YES;
        if (_onLoop) _onLoop(YES, _loopStart, _loopEnd);
        [self syncButtons];
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseUp:(NSEvent*)event {
    (void)event;
    _draggingWave = NO;
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect b = self.bounds;
    CGFloat w = b.size.width;
    constexpr CGFloat kWaveH = 44.0;

    [colors::surface() setFill];
    NSRectFill(b);

    // Top rule + waveform plot recess
    [colors::plot() setFill];
    NSRectFill(NSMakeRect(0, 1, w, kWaveH - 1));
    [colors::rule() setFill];
    NSRectFill(NSMakeRect(0, 0, w, 1));
    NSRectFill(NSMakeRect(0, kWaveH, w, 1));

    CGFloat pad = 12.0;
    CGFloat ww = std::max<CGFloat>(1.0, w - pad * 2.0);
    double progress = (_duration > 0.0) ? std::clamp(_currentTime / _duration, 0.0, 1.0) : 0.0;

    // Loop range overlay (soft matte tint, zero glow)
    if (_loopEnabled && _duration > 0.0 && _loopEnd > _loopStart) {
        CGFloat lx = pad + static_cast<CGFloat>(_loopStart / _duration) * ww;
        CGFloat lw = static_cast<CGFloat>((_loopEnd - _loopStart) / _duration) * ww;
        [[colors::amber() colorWithAlphaComponent:0.16] setFill];
        NSRectFill(NSMakeRect(lx, 1, lw, kWaveH - 1));
        [colors::amber() setFill];
        NSRectFill(NSMakeRect(lx, 1, 1.5, kWaveH - 1));
        NSRectFill(NSMakeRect(lx + lw, 1, 1.5, kWaveH - 1));
    }

    if (!_waveform.empty()) {
        const size_t cnt = _waveform.size();
        CGFloat step = ww / static_cast<CGFloat>(cnt);
        CGFloat barW = std::max<CGFloat>(1.2, step - 1.0);
        NSColor* passedCol = (_activeSource == audio::ABSource::Master)
            ? colors::amber()
            : (_activeSource == audio::ABSource::Reference ? colors::steel() : colors::ink_primary());
        NSColor* dimCol = (_activeSource == audio::ABSource::Master)
            ? colors::wave_master_dim()
            : (_activeSource == audio::ABSource::Reference ? colors::wave_ref_dim() : colors::wave_orig_dim());

        for (size_t i = 0; i < cnt; ++i) {
            double pct = static_cast<double>(i) / static_cast<double>(cnt);
            CGFloat h = std::max<CGFloat>(3.0, std::min<CGFloat>(kWaveH - 8.0, static_cast<CGFloat>(_waveform[i]) * (kWaveH - 8.0)));
            CGFloat x = pad + static_cast<CGFloat>(i) * step;
            CGFloat y = 1.0 + (kWaveH - 1.0 - h) * 0.5;
            [(pct <= progress ? passedCol : dimCol) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x, y, barW, h) xRadius:1.0 yRadius:1.0] fill];
        }

        if (_duration > 0.0) {
            [colors::ink_primary() setFill];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(pad + static_cast<CGFloat>(progress) * ww, 3, 2.5, kWaveH - 5)
                                             xRadius:1.25 yRadius:1.25] fill];
        }
    } else {
        NSString* msg = @"Open a song above to preview your mix and switch between Master, Original, and Reference.";
        NSDictionary* a = @{NSFontAttributeName: fonts::ui_regular(11.5), NSForegroundColorAttributeName: colors::ink_muted()};
        NSSize sz = [msg sizeWithAttributes:a];
        [msg drawAtPoint:NSMakePoint((w - sz.width) * 0.5, (kWaveH - sz.height) * 0.5) withAttributes:a];
    }

    // Timecode readout
    std::string tc = fmt_time(_currentTime) + " / " + fmt_time(_duration);
    [[NSString stringWithUTF8String:tc.c_str()] drawAtPoint:NSMakePoint(210, kWaveH + 17) withAttributes:@{
        NSFontAttributeName: fonts::mono_regular(11.5),
        NSForegroundColorAttributeName: colors::ink_primary(),
    }];
}

@end
