#include "stem_mixer.hpp"
#include "controls.hpp"
#include "theme.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>

using namespace auramaster;
using namespace auramaster::ui;

@implementation AMStemMixer {
    std::map<std::string, std::string> _stemNames;
    std::map<std::string, dsp::StemStrip> _strips;
    std::vector<std::string> _notes;
    BOOL _hasTarget;
    BOOL _busy;

    AMStudioButton* _btnSplit;
    AMStudioButton* _btnAuto;
    AMStudioButton* _btnApply;

    AMStudioButton* _btnMute[4];
    AMStudioButton* _btnSolo[4];
    AMStudioButton* _btnLoad[4];
    AMStudioSlider* _slGain[4];
    AMStudioSlider* _slPan[4];
    AMStudioSlider* _slLow[4];
    AMStudioSlider* _slMid[4];
    AMStudioSlider* _slHigh[4];
    AMStudioSlider* _slComp[4];

    std::function<void(const std::string&)> _onLoadStem;
    std::function<void()> _onSplit;
    std::function<void()> _onAuto;
    std::function<void(const std::string&, const dsp::StemStrip&)> _onStripChange;
    std::function<void()> _onApplyMix;
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        __weak AMStemMixer* weakSelf = self;

        for (const char* k : dsp::kStemNames) {
            dsp::StemStrip st;
            st.name = k;
            _strips[k] = st;
        }

        _btnSplit = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnSplit.titleText = @"Split Stereo Track";
        _btnSplit.style = AMButtonStyle::Secondary;
        [_btnSplit setActionCallback:[weakSelf]() { if (auto s = weakSelf; s && s->_onSplit) s->_onSplit(); }];
        [self addSubview:_btnSplit];

        _btnAuto = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnAuto.titleText = @"Auto-Balance";
        _btnAuto.style = AMButtonStyle::SteelOutline;
        [_btnAuto setActionCallback:[weakSelf]() { if (auto s = weakSelf; s && s->_onAuto) s->_onAuto(); }];
        [self addSubview:_btnAuto];

        _btnApply = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnApply.titleText = @"Apply Mix & Master";
        _btnApply.style = AMButtonStyle::PrimaryAmber;
        [_btnApply setActionCallback:[weakSelf]() { if (auto s = weakSelf; s && s->_onApplyMix) s->_onApplyMix(); }];
        [self addSubview:_btnApply];

        auto mkSl = [&](NSString* lbl, double mn, double mx, double st, double def, BOOL bip,
                        AMSliderTone posTone, AMSliderTone negTone,
                        std::function<std::string(double)> fmt,
                        std::function<void(double)> cb) {
            AMStudioSlider* sl = [[AMStudioSlider alloc] initWithFrame:NSZeroRect];
            sl.labelText = lbl;
            sl.minValue = mn; sl.maxValue = mx; sl.stepValue = st; sl.defaultValue = def; sl.value = def;
            sl.bipolar = bip;
            sl.positiveTone = posTone;
            sl.negativeTone = negTone;
            [sl setFormatter:std::move(fmt)];
            [sl setChangeCallback:std::move(cb)];
            [self addSubview:sl];
            return sl;
        };

        auto fmtDb = [](double v) { char b[24]; std::snprintf(b, sizeof(b), "%+.1f", v); return std::string(b); };
        auto fmtDbUnit = [](double v) { char b[24]; std::snprintf(b, sizeof(b), "%+.1f dB", v); return std::string(b); };
        auto fmtPan = [](double v) {
            if (std::abs(v) < 0.03) return std::string("C");
            char b[16];
            std::snprintf(b, sizeof(b), v < 0 ? "L%d" : "R%d", static_cast<int>(std::round(std::abs(v) * 100.0)));
            return std::string(b);
        };
        auto fmtPct = [](double v) { char b[16]; std::snprintf(b, sizeof(b), "%d%%", static_cast<int>(std::round(v * 100.0))); return std::string(b); };

        for (int i = 0; i < 4; ++i) {
            std::string key = dsp::kStemNames[static_cast<size_t>(i)];

            AMStudioButton* m = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
            m.titleText = @"Mute";
            m.style = AMButtonStyle::Secondary;
            [m setActionCallback:[weakSelf, key]() {
                if (auto s = weakSelf) {
                    s->_strips[key].mute = !s->_strips[key].mute;
                    if (s->_onStripChange) s->_onStripChange(key, s->_strips[key]);
                    [s syncControls];
                }
            }];
            [self addSubview:m];
            _btnMute[i] = m;

            AMStudioButton* so = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
            so.titleText = @"Solo";
            so.style = AMButtonStyle::Secondary;
            [so setActionCallback:[weakSelf, key]() {
                if (auto s = weakSelf) {
                    s->_strips[key].solo = !s->_strips[key].solo;
                    if (s->_onStripChange) s->_onStripChange(key, s->_strips[key]);
                    [s syncControls];
                }
            }];
            [self addSubview:so];
            _btnSolo[i] = so;

            AMStudioButton* ld = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
            ld.titleText = @"Load";
            ld.style = AMButtonStyle::Secondary;
            [ld setActionCallback:[weakSelf, key]() {
                if (auto s = weakSelf; s && s->_onLoadStem) s->_onLoadStem(key);
            }];
            [self addSubview:ld];
            _btnLoad[i] = ld;

            _slGain[i] = mkSl(@"Gain", -24, 12, 0.5, 0, YES, AMSliderTone::Amber, AMSliderTone::Steel, fmtDbUnit,
                              [weakSelf, key](double v) { if (auto s = weakSelf) { s->_strips[key].gain_db = v; if (s->_onStripChange) s->_onStripChange(key, s->_strips[key]); } });
            _slPan[i]  = mkSl(@"Pan", -1, 1, 0.05, 0, YES, AMSliderTone::Steel, AMSliderTone::Steel, fmtPan,
                              [weakSelf, key](double v) { if (auto s = weakSelf) { s->_strips[key].pan = v; if (s->_onStripChange) s->_onStripChange(key, s->_strips[key]); } });
            _slLow[i]  = mkSl(@"Low", -9, 9, 0.5, 0, YES, AMSliderTone::Neutral, AMSliderTone::Neutral, fmtDb,
                              [weakSelf, key](double v) { if (auto s = weakSelf) { s->_strips[key].low_db = v; if (s->_onStripChange) s->_onStripChange(key, s->_strips[key]); } });
            _slMid[i]  = mkSl(@"Mid", -9, 9, 0.5, 0, YES, AMSliderTone::Neutral, AMSliderTone::Neutral, fmtDb,
                              [weakSelf, key](double v) { if (auto s = weakSelf) { s->_strips[key].mid_db = v; if (s->_onStripChange) s->_onStripChange(key, s->_strips[key]); } });
            _slHigh[i] = mkSl(@"High", -9, 9, 0.5, 0, YES, AMSliderTone::Neutral, AMSliderTone::Neutral, fmtDb,
                              [weakSelf, key](double v) { if (auto s = weakSelf) { s->_strips[key].high_db = v; if (s->_onStripChange) s->_onStripChange(key, s->_strips[key]); } });
            _slComp[i] = mkSl(@"Comp", 0, 1, 0.05, 0, NO, AMSliderTone::Neutral, AMSliderTone::Neutral, fmtPct,
                              [weakSelf, key](double v) { if (auto s = weakSelf) { s->_strips[key].comp = v; if (s->_onStripChange) s->_onStripChange(key, s->_strips[key]); } });
        }
        [self syncControls];
    }
    return self;
}

- (BOOL)isFlipped { return YES; }

- (void)setLoadStemCallback:(std::function<void(const std::string&)>)cb { _onLoadStem = std::move(cb); }
- (void)setSplitCallback:(std::function<void()>)cb { _onSplit = std::move(cb); }
- (void)setAutoBalanceCallback:(std::function<void()>)cb { _onAuto = std::move(cb); }
- (void)setStripChangeCallback:(std::function<void(const std::string&, const dsp::StemStrip&)>)cb { _onStripChange = std::move(cb); }
- (void)setApplyMixCallback:(std::function<void()>)cb { _onApplyMix = std::move(cb); }

- (void)updateStemNames:(const std::map<std::string, std::string>&)names
                 strips:(const std::map<std::string, dsp::StemStrip>&)strips
         hasTargetTrack:(BOOL)hasTarget
                  notes:(const std::vector<std::string>&)notes
                   busy:(BOOL)busy {
    _stemNames = names;
    _strips = strips;
    _hasTarget = hasTarget;
    _notes = notes;
    _busy = busy;
    [self syncControls];
    [self layout];
    [self setNeedsDisplay:YES];
}

- (BOOL)anyStemLoaded {
    return !_stemNames.empty();
}

- (void)syncControls {
    BOOL any = [self anyStemLoaded];
    _btnSplit.enabled = _hasTarget && !_busy;
    _btnAuto.enabled = any && !_busy;
    _btnApply.enabled = any && !_busy;
    _btnApply.titleText = _busy ? @"Rendering..." : @"Apply Mix & Master";

    for (int i = 0; i < 4; ++i) {
        std::string key = dsp::kStemNames[static_cast<size_t>(i)];
        const auto st = _strips.count(key) ? _strips.at(key) : dsp::StemStrip{key};
        _btnMute[i].style = st.mute ? AMButtonStyle::DangerActive : AMButtonStyle::Secondary;
        _btnSolo[i].style = st.solo ? AMButtonStyle::PrimaryAmber : AMButtonStyle::Secondary;
        _slGain[i].value = st.gain_db;
        _slPan[i].value = st.pan;
        _slLow[i].value = st.low_db;
        _slMid[i].value = st.mid_db;
        _slHigh[i].value = st.high_db;
        _slComp[i].value = st.comp;
    }
}

- (void)layout {
    [super layout];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    constexpr CGFloat kBarH = 42.0;

    CGFloat rx = w - 16.0;
    rx -= 136.0; _btnApply.frame = NSMakeRect(rx, 7, 136.0, 28);
    rx -= 104.0; _btnAuto.frame  = NSMakeRect(rx, 7, 96.0, 28);
    rx -= 136.0; _btnSplit.frame = NSMakeRect(rx, 7, 128.0, 28);

    CGFloat topOffset = [self anyStemLoaded] ? kBarH : (kBarH + 34.0);
    CGFloat notesH = _notes.empty() ? 0.0 : 28.0;
    CGFloat availH = std::max<CGFloat>(240.0, h - topOffset - notesH);
    CGFloat rowH = std::floor(availH / 4.0);

    for (int i = 0; i < 4; ++i) {
        CGFloat ry = topOffset + i * rowH;
        CGFloat brx = w - 16.0;
        brx -= 54.0; _btnLoad[i].frame = NSMakeRect(brx, ry + 8, 54.0, 24);
        brx -= 54.0; _btnSolo[i].frame = NSMakeRect(brx, ry + 8, 48.0, 24);
        brx -= 56.0; _btnMute[i].frame = NSMakeRect(brx, ry + 8, 50.0, 24);

        CGFloat gap = 12.0;
        CGFloat sw = std::max<CGFloat>(64.0, std::floor((w - 32.0 - gap * 5.0) / 6.0));
        CGFloat sy = ry + 36.0;
        AMStudioSlider* rowSls[6] = {_slGain[i], _slPan[i], _slLow[i], _slMid[i], _slHigh[i], _slComp[i]};
        for (int c = 0; c < 6; ++c) {
            rowSls[c].frame = NSMakeRect(16.0 + c * (sw + gap), sy, sw, 38.0);
        }
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect b = self.bounds;
    CGFloat w = b.size.width;
    CGFloat h = b.size.height;
    [colors::surface() setFill];
    NSRectFill(b);

    constexpr CGFloat kBarH = 42.0;
    [colors::rule() setFill];
    NSRectFill(NSMakeRect(0, kBarH - 1, w, 1));
    [@"Stem Mixer" drawAtPoint:NSMakePoint(16, 13) withAttributes:@{
        NSFontAttributeName: fonts::ui_semibold(12.0),
        NSForegroundColorAttributeName: colors::ink_primary(),
    }];

    BOOL any = [self anyStemLoaded];
    if (!any) {
        [colors::canvas() setFill];
        NSRectFill(NSMakeRect(0, kBarH, w, 34));
        [colors::rule() setFill];
        NSRectFill(NSMakeRect(0, kBarH + 33, w, 1));
        [@"Load individual stem files below, or click Split Stereo Track to separate your song into Vocals, Drums, Bass, and Other."
            drawAtPoint:NSMakePoint(16, kBarH + 9)
         withAttributes:@{
             NSFontAttributeName: fonts::ui_regular(11.5),
             NSForegroundColorAttributeName: colors::ink_secondary(),
         }];
    }

    CGFloat topOffset = any ? kBarH : (kBarH + 34.0);
    CGFloat notesH = _notes.empty() ? 0.0 : 28.0;
    CGFloat availH = std::max<CGFloat>(240.0, h - topOffset - notesH);
    CGFloat rowH = std::floor(availH / 4.0);

    NSArray<NSString*>* labels = @[@"Vocals", @"Drums", @"Bass", @"Other"];
    for (int i = 0; i < 4; ++i) {
        CGFloat ry = topOffset + i * rowH;
        std::string key = dsp::kStemNames[static_cast<size_t>(i)];
        std::string fname = _stemNames.count(key) ? _stemNames.at(key) : "No file loaded";

        [labels[i] drawAtPoint:NSMakePoint(16, ry + 11) withAttributes:@{
            NSFontAttributeName: fonts::ui_semibold(12.0),
            NSForegroundColorAttributeName: colors::ink_primary(),
        }];
        [[NSString stringWithUTF8String:fname.c_str()] drawAtPoint:NSMakePoint(76, ry + 11) withAttributes:@{
            NSFontAttributeName: fonts::ui_regular(11.5),
            NSForegroundColorAttributeName: colors::ink_muted(),
        }];
        if (i < 3) {
            [colors::rule() setFill];
            NSRectFill(NSMakeRect(0, ry + rowH - 1, w, 1));
        }
    }

    if (!_notes.empty()) {
        [colors::canvas() setFill];
        NSRectFill(NSMakeRect(0, h - notesH, w, notesH));
        [colors::rule() setFill];
        NSRectFill(NSMakeRect(0, h - notesH, w, 1));
        std::string joined;
        for (size_t i = 0; i < _notes.size(); ++i) {
            if (i > 0) joined += "   |   ";
            joined += _notes[i];
        }
        [[NSString stringWithUTF8String:joined.c_str()] drawAtPoint:NSMakePoint(16, h - notesH + 6) withAttributes:@{
            NSFontAttributeName: fonts::ui_regular(11.0),
            NSForegroundColorAttributeName: colors::ink_secondary(),
        }];
    }
}

@end
