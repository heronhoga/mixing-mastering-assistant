#include "module_rack.hpp"
#include "controls.hpp"
#include "theme.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>

using namespace auramaster;
using namespace auramaster::ui;

namespace {
std::string fmt_pct(double v) {
    char buf[32];
    std::snprintf(buf, sizeof(buf), "%d%%", static_cast<int>(std::round(v * 100.0)));
    return buf;
}
std::string fmt_spct(double v) {
    char buf[32];
    std::snprintf(buf, sizeof(buf), "%+d%%", static_cast<int>(std::round(v * 100.0)));
    return buf;
}
std::string fmt_db(double v) {
    char buf[32];
    std::snprintf(buf, sizeof(buf), "%+.1f dB", v);
    return buf;
}
} // namespace

@implementation AMModuleRack {
    dsp::MasteringParams _params;
    int _activeTab; // 0=EQ, 1=Dynamics, 2=Imager, 3=Exciter, 4=Maximizer
    BOOL _canRender;
    BOOL _isProcessing;
    BOOL _hasBaseline;
    BOOL _dirty;
    std::optional<double> _refLufs;

    std::function<void(const dsp::MasteringParams&)> _onChange;
    std::function<void(const dsp::MasteringParams&)> _onApply;
    std::function<void()> _onReset;

    // Header buttons
    AMStudioButton* _tabs[5];
    AMStudioButton* _btnBypass;
    AMStudioButton* _btnReset;
    AMStudioButton* _btnApply;

    // Tab 0: Match EQ
    AMStudioButton* _btnPhaseMin;
    AMStudioButton* _btnPhaseLin;
    AMStudioSlider* _slEqAmount;
    AMStudioSlider* _slEqSmooth;
    AMStudioSlider* _slEqHpf;
    AMStudioSlider* _slEqTrim[4];

    // Tab 1: Dynamics
    AMStudioSlider* _slDynAmount;
    AMStudioSlider* _slDynPunch;
    AMStudioSlider* _slDynBand[4];

    // Tab 2: Imager
    AMStudioSlider* _slImgAmount;
    AMStudioSlider* _slImgMonoBass;
    AMStudioSlider* _slImgBand[4];

    // Tab 3: Exciter
    AMStudioSlider* _slExcAmount;
    AMStudioButton* _btnExcMode[3];

    // Tab 4: Maximizer
    AMStudioButton* _btnMaxRef;
    AMStudioButton* _btnMax14;
    AMStudioButton* _btnMax8;
    AMStudioSlider* _slMaxLufs;
    AMStudioSlider* _slMaxCeil;
    AMStudioSlider* _slMaxRel;
    AMStudioSlider* _slMaxClip;
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _activeTab = 0;
        __weak AMModuleRack* weakSelf = self;

        NSArray<NSString*>* tabNames = @[@"Match EQ", @"Dynamics", @"Imager", @"Exciter", @"Maximizer"];
        for (int i = 0; i < 5; ++i) {
            AMStudioButton* t = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
            t.titleText = tabNames[i];
            t.style = AMButtonStyle::Tab;
            t.selected = (i == 0);
            [t setActionCallback:[weakSelf, i]() {
                AMModuleRack* s = weakSelf;
                if (!s) return;
                s->_activeTab = i;
                [s syncControls];
                [s layout];
                [s setNeedsDisplay:YES];
            }];
            [self addSubview:t];
            _tabs[i] = t;
        }

        _btnBypass = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        [_btnBypass setActionCallback:[weakSelf]() {
            AMModuleRack* s = weakSelf;
            if (!s) return;
            switch (s->_activeTab) {
                case 0: s->_params.match_eq.enabled = !s->_params.match_eq.enabled; break;
                case 1: s->_params.dynamics.enabled = !s->_params.dynamics.enabled; break;
                case 2: s->_params.imager.enabled = !s->_params.imager.enabled; break;
                case 3: s->_params.exciter.enabled = !s->_params.exciter.enabled; break;
                case 4: s->_params.maximizer.enabled = !s->_params.maximizer.enabled; break;
            }
            if (s->_onChange) s->_onChange(s->_params);
            if (s->_canRender && s->_onApply) s->_onApply(s->_params);
        }];
        [self addSubview:_btnBypass];

        _btnReset = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnReset.titleText = @"Reset";
        _btnReset.style = AMButtonStyle::Secondary;
        [_btnReset setActionCallback:[weakSelf]() {
            AMModuleRack* s = weakSelf;
            if (s && s->_onReset) s->_onReset();
        }];
        [self addSubview:_btnReset];

        _btnApply = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnApply.titleText = @"Re-Render";
        [_btnApply setActionCallback:[weakSelf]() {
            AMModuleRack* s = weakSelf;
            if (s && s->_onApply) s->_onApply(s->_params);
        }];
        [self addSubview:_btnApply];

        auto mkSlider = [&](NSString* lbl, NSString* sub, double mn, double mx, double st, double def,
                            BOOL bip, AMSliderTone tone, std::function<std::string(double)> fmt,
                            std::function<void(double)> onChg) {
            AMStudioSlider* sl = [[AMStudioSlider alloc] initWithFrame:NSZeroRect];
            sl.labelText = lbl;
            sl.sublabelText = sub;
            sl.minValue = mn;
            sl.maxValue = mx;
            sl.stepValue = st;
            sl.defaultValue = def;
            sl.value = def;
            sl.bipolar = bip;
            sl.positiveTone = tone;
            sl.negativeTone = AMSliderTone::Steel;
            [sl setFormatter:std::move(fmt)];
            [sl setChangeCallback:std::move(onChg)];
            [self addSubview:sl];
            return sl;
        };

        auto notify = [weakSelf]() {
            AMModuleRack* s = weakSelf;
            if (s && s->_onChange) s->_onChange(s->_params);
        };

        // --- Tab 0: Match EQ ---
        _btnPhaseMin = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnPhaseMin.titleText = @"Minimum Phase";
        _btnPhaseMin.style = AMButtonStyle::Ghost;
        [_btnPhaseMin setActionCallback:[weakSelf, notify]() {
            AMModuleRack* s = weakSelf;
            if (!s) return;
            s->_params.match_eq.phase_mode = "minimum";
            notify();
        }];
        [self addSubview:_btnPhaseMin];

        _btnPhaseLin = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnPhaseLin.titleText = @"Linear Phase";
        _btnPhaseLin.style = AMButtonStyle::Ghost;
        [_btnPhaseLin setActionCallback:[weakSelf, notify]() {
            AMModuleRack* s = weakSelf;
            if (!s) return;
            s->_params.match_eq.phase_mode = "linear";
            notify();
        }];
        [self addSubview:_btnPhaseLin];

        _slEqAmount = mkSlider(@"Match Amount", nil, 0.0, 1.2, 0.01, 0.75, NO, AMSliderTone::Amber, fmt_pct,
                               [weakSelf, notify](double v) { if (auto s = weakSelf) { s->_params.match_eq.amount = v; notify(); } });
        _slEqSmooth = mkSlider(@"Smoothing", nil, 0.2, 4.0, 0.1, 1.2, NO, AMSliderTone::Neutral,
                               [](double v) { char b[16]; std::snprintf(b, sizeof(b), "%.1f", v); return std::string(b); },
                               [weakSelf, notify](double v) { if (auto s = weakSelf) { s->_params.match_eq.smoothing = v; notify(); } });
        _slEqHpf = mkSlider(@"Low Cut Filter", nil, 0.0, 80.0, 1.0, 28.0, NO, AMSliderTone::Neutral,
                            [](double v) { if (v < 15.0) return std::string("Off"); char b[24]; std::snprintf(b, sizeof(b), "%d Hz", static_cast<int>(std::round(v))); return std::string(b); },
                            [weakSelf, notify](double v) { if (auto s = weakSelf) { s->_params.match_eq.low_cut_hz = v; notify(); } });

        NSArray<NSString*>* eqNames = @[@"Sub / Bass", @"Low-Mid", @"High-Mid", @"High / Air"];
        NSArray<NSString*>* eqSubs = @[@"<120 Hz", @"320 Hz", @"1.8 kHz", @">4.5 kHz"];
        for (int i = 0; i < 4; ++i) {
            _slEqTrim[i] = mkSlider(eqNames[i], eqSubs[i], -6.0, 6.0, 0.1, 0.0, YES, AMSliderTone::Amber, fmt_db,
                                    [weakSelf, notify, i](double v) {
                                        if (auto s = weakSelf) {
                                            if (i == 0) s->_params.match_eq.low_trim_db = v;
                                            else if (i == 1) s->_params.match_eq.low_mid_trim_db = v;
                                            else if (i == 2) s->_params.match_eq.high_mid_trim_db = v;
                                            else s->_params.match_eq.high_trim_db = v;
                                            notify();
                                        }
                                    });
        }

        // --- Tab 1: Dynamics ---
        _slDynAmount = mkSlider(@"Parallel Mix", nil, 0.0, 1.0, 0.01, 0.35, NO, AMSliderTone::Amber, fmt_pct,
                                [weakSelf, notify](double v) { if (auto s = weakSelf) { s->_params.dynamics.amount = v; notify(); } });
        _slDynPunch = mkSlider(@"Transient Punch", nil, 0.0, 1.0, 0.01, 0.55, NO, AMSliderTone::Neutral, fmt_pct,
                               [weakSelf, notify](double v) { if (auto s = weakSelf) { s->_params.dynamics.punch = v; notify(); } });
        for (int i = 0; i < 4; ++i) {
            const char* key = dsp::kBandNames[static_cast<size_t>(i)];
            _slDynBand[i] = mkSlider(eqNames[i], eqSubs[i], 0.0, 1.0, 0.01, 0.30, NO, AMSliderTone::Amber, fmt_pct,
                                     [weakSelf, notify, key](double v) { if (auto s = weakSelf) { s->_params.dynamics.band_drive[key] = v; notify(); } });
        }

        // --- Tab 2: Imager ---
        _slImgAmount = mkSlider(@"Match Amount", nil, 0.0, 1.0, 0.01, 0.70, NO, AMSliderTone::Amber, fmt_pct,
                                [weakSelf, notify](double v) { if (auto s = weakSelf) { s->_params.imager.amount = v; notify(); } });
        _slImgMonoBass = mkSlider(@"Mono Bass Cutoff", nil, 0.0, 220.0, 5.0, 110.0, NO, AMSliderTone::Steel,
                                  [](double v) { if (v < 40.0) return std::string("Off"); char b[24]; std::snprintf(b, sizeof(b), "%d Hz", static_cast<int>(std::round(v))); return std::string(b); },
                                  [weakSelf, notify](double v) { if (auto s = weakSelf) { s->_params.imager.mono_bass_hz = v; notify(); } });
        for (int i = 0; i < 4; ++i) {
            const char* key = dsp::kBandNames[static_cast<size_t>(i)];
            _slImgBand[i] = mkSlider(eqNames[i], eqSubs[i], -1.0, 1.0, 0.02, 0.0, YES, AMSliderTone::Amber, fmt_spct,
                                     [weakSelf, notify, key](double v) { if (auto s = weakSelf) { s->_params.imager.band_width[key] = v; notify(); } });
        }

        // --- Tab 3: Exciter ---
        _slExcAmount = mkSlider(@"Drive Mix", nil, 0.0, 1.0, 0.01, 0.18, NO, AMSliderTone::Amber, fmt_pct,
                                [weakSelf, notify](double v) { if (auto s = weakSelf) { s->_params.exciter.amount = v; notify(); } });
        const std::array<std::pair<NSString*, const char*>, 3> excModes = {{
            {@"Tape", "tape"}, {@"Tube", "tube"}, {@"Crisp", "crisp"},
        }};
        for (int i = 0; i < 3; ++i) {
            AMStudioButton* b = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
            b.titleText = excModes[static_cast<size_t>(i)].first;
            b.style = AMButtonStyle::Ghost;
            const char* m = excModes[static_cast<size_t>(i)].second;
            [b setActionCallback:[weakSelf, notify, m]() {
                if (auto s = weakSelf) {
                    s->_params.exciter.mode = m;
                    notify();
                    [s syncControls];
                    [s setNeedsDisplay:YES];
                }
            }];
            [self addSubview:b];
            _btnExcMode[i] = b;
        }

        // --- Tab 4: Maximizer ---
        _btnMaxRef = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnMaxRef.style = AMButtonStyle::SteelOutline;
        [_btnMaxRef setActionCallback:[weakSelf, notify]() {
            if (auto s = weakSelf; s && s->_refLufs) {
                s->_params.maximizer.target_lufs = std::clamp(dsp::round_n(*s->_refLufs, 1), -16.0, -7.0);
                notify();
            }
        }];
        [self addSubview:_btnMaxRef];

        _btnMax14 = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnMax14.titleText = @"-14 LUFS";
        _btnMax14.style = AMButtonStyle::Secondary;
        [_btnMax14 setActionCallback:[weakSelf, notify]() {
            if (auto s = weakSelf) { s->_params.maximizer.target_lufs = -14.0; notify(); }
        }];
        [self addSubview:_btnMax14];

        _btnMax8 = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnMax8.titleText = @"-8 LUFS";
        _btnMax8.style = AMButtonStyle::Secondary;
        [_btnMax8 setActionCallback:[weakSelf, notify]() {
            if (auto s = weakSelf) { s->_params.maximizer.target_lufs = -8.0; notify(); }
        }];
        [self addSubview:_btnMax8];

        _slMaxLufs = mkSlider(@"Target Loudness", nil, -18.0, -6.0, 0.1, -10.5, NO, AMSliderTone::Amber,
                              [](double v) { char b[24]; std::snprintf(b, sizeof(b), "%.1f LUFS", v); return std::string(b); },
                              [weakSelf, notify](double v) { if (auto s = weakSelf) { s->_params.maximizer.target_lufs = v; notify(); } });
        _slMaxCeil = mkSlider(@"True-Peak Ceiling", nil, -3.0, -0.1, 0.1, -1.0, NO, AMSliderTone::Neutral,
                              [](double v) { char b[24]; std::snprintf(b, sizeof(b), "%.1f dBTP", v); return std::string(b); },
                              [weakSelf, notify](double v) { if (auto s = weakSelf) { s->_params.maximizer.ceiling_dbtp = v; notify(); } });
        _slMaxRel = mkSlider(@"Release", nil, 20.0, 250.0, 5.0, 85.0, NO, AMSliderTone::Neutral,
                             [](double v) { char b[24]; std::snprintf(b, sizeof(b), "%d ms", static_cast<int>(std::round(v))); return std::string(b); },
                             [weakSelf, notify](double v) { if (auto s = weakSelf) { s->_params.maximizer.release_ms = v; notify(); } });
        _slMaxClip = mkSlider(@"Soft-Clip", nil, 0.0, 0.8, 0.02, 0.20, NO, AMSliderTone::Neutral, fmt_pct,
                              [weakSelf, notify](double v) { if (auto s = weakSelf) { s->_params.maximizer.soft_clip = v; notify(); } });

        [self syncControls];
    }
    return self;
}

- (BOOL)isFlipped { return YES; }

- (void)setChangeCallback:(std::function<void(const dsp::MasteringParams&)>)cb { _onChange = std::move(cb); }
- (void)setApplyCallback:(std::function<void(const dsp::MasteringParams&)>)cb { _onApply = std::move(cb); }
- (void)setResetCallback:(std::function<void()>)cb { _onReset = std::move(cb); }

- (void)updateParams:(const dsp::MasteringParams&)params
           canRender:(BOOL)canRender
        isProcessing:(BOOL)isProcessing
  hasAssistantBaseline:(BOOL)hasBaseline
               dirty:(BOOL)dirty
             refLufs:(std::optional<double>)refLufs {
    _params = params;
    _canRender = canRender;
    _isProcessing = isProcessing;
    _hasBaseline = hasBaseline;
    _dirty = dirty;
    _refLufs = refLufs;
    [self syncControls];
    [self layout];
    [self setNeedsDisplay:YES];
}

- (void)syncControls {
    const BOOL enabledFlags[5] = {
        _params.match_eq.enabled,
        _params.dynamics.enabled,
        _params.imager.enabled,
        _params.exciter.enabled,
        _params.maximizer.enabled,
    };
    NSArray<NSString*>* names = @[@"Match EQ", @"Dynamics", @"Imager", @"Exciter", @"Maximizer"];
    for (int i = 0; i < 5; ++i) {
        _tabs[i].selected = (_activeTab == i);
        _tabs[i].struckThrough = !enabledFlags[i];
    }

    BOOL curEn = enabledFlags[_activeTab];
    _btnBypass.titleText = [NSString stringWithFormat:@"%@: %@", names[_activeTab], curEn ? @"On" : @"Bypassed"];
    _btnBypass.style = curEn ? AMButtonStyle::Secondary : AMButtonStyle::Ghost;

    _btnReset.hidden = !_hasBaseline;
    _btnReset.enabled = _canRender && !_isProcessing;

    _btnApply.enabled = _canRender && !_isProcessing;
    _btnApply.titleText = _isProcessing ? @"Rendering..." : (_dirty ? @"Apply Changes" : @"Re-Render");
    _btnApply.style = (_dirty && _canRender) ? AMButtonStyle::PrimaryAmber : AMButtonStyle::Secondary;

    // Visibility per tab
    BOOL t0 = (_activeTab == 0), t1 = (_activeTab == 1), t2 = (_activeTab == 2), t3 = (_activeTab == 3), t4 = (_activeTab == 4);
    _btnPhaseMin.hidden = !t0; _btnPhaseLin.hidden = !t0;
    _slEqAmount.hidden = !t0; _slEqSmooth.hidden = !t0; _slEqHpf.hidden = !t0;
    for (int i = 0; i < 4; ++i) _slEqTrim[i].hidden = !t0;

    _slDynAmount.hidden = !t1; _slDynPunch.hidden = !t1;
    for (int i = 0; i < 4; ++i) _slDynBand[i].hidden = !t1;

    _slImgAmount.hidden = !t2; _slImgMonoBass.hidden = !t2;
    for (int i = 0; i < 4; ++i) _slImgBand[i].hidden = !t2;

    _slExcAmount.hidden = !t3;
    for (int i = 0; i < 3; ++i) _btnExcMode[i].hidden = !t3;

    _btnMaxRef.hidden = !(t4 && _refLufs.has_value());
    _btnMax14.hidden = !t4; _btnMax8.hidden = !t4;
    _slMaxLufs.hidden = !t4; _slMaxCeil.hidden = !t4; _slMaxRel.hidden = !t4; _slMaxClip.hidden = !t4;

    // Sync values
    _btnPhaseMin.selected = (_params.match_eq.phase_mode == "minimum");
    _btnPhaseLin.selected = (_params.match_eq.phase_mode == "linear");
    _btnPhaseMin.style = _btnPhaseMin.selected ? AMButtonStyle::ToggleActive : AMButtonStyle::Secondary;
    _btnPhaseLin.style = _btnPhaseLin.selected ? AMButtonStyle::ToggleActive : AMButtonStyle::Secondary;
    _slEqAmount.value = _params.match_eq.amount;
    _slEqSmooth.value = _params.match_eq.smoothing;
    _slEqHpf.value = _params.match_eq.low_cut_hz;
    _slEqTrim[0].value = _params.match_eq.low_trim_db;
    _slEqTrim[1].value = _params.match_eq.low_mid_trim_db;
    _slEqTrim[2].value = _params.match_eq.high_mid_trim_db;
    _slEqTrim[3].value = _params.match_eq.high_trim_db;

    _slDynAmount.value = _params.dynamics.amount;
    _slDynPunch.value = _params.dynamics.punch;
    for (int i = 0; i < 4; ++i) {
        const char* k = dsp::kBandNames[static_cast<size_t>(i)];
        _slDynBand[i].value = _params.dynamics.band_drive.count(k) ? _params.dynamics.band_drive.at(k) : 0.30;
    }

    _slImgAmount.value = _params.imager.amount;
    _slImgMonoBass.value = _params.imager.mono_bass_hz;
    for (int i = 0; i < 4; ++i) {
        const char* k = dsp::kBandNames[static_cast<size_t>(i)];
        _slImgBand[i].value = _params.imager.band_width.count(k) ? _params.imager.band_width.at(k) : 0.0;
    }

    _slExcAmount.value = _params.exciter.amount;
    _btnExcMode[0].selected = (_params.exciter.mode == "tape");
    _btnExcMode[1].selected = (_params.exciter.mode == "tube");
    _btnExcMode[2].selected = (_params.exciter.mode == "crisp");
    for (int i = 0; i < 3; ++i) {
        _btnExcMode[i].style = _btnExcMode[i].selected ? AMButtonStyle::ToggleActive : AMButtonStyle::Secondary;
    }

    if (_refLufs) {
        _btnMaxRef.titleText = [NSString stringWithFormat:@"Ref (%.1f)", *_refLufs];
    }
    _slMaxLufs.value = _params.maximizer.target_lufs;
    _slMaxCeil.value = _params.maximizer.ceiling_dbtp;
    _slMaxRel.value = _params.maximizer.release_ms;
    _slMaxClip.value = _params.maximizer.soft_clip;
}

- (void)layout {
    [super layout];
    NSRect b = self.bounds;
    CGFloat w = b.size.width;
    constexpr CGFloat kBarH = 42.0;

    // Tabs on left (friendly padded pills)
    CGFloat tx = 14.0;
    const CGFloat tabWidths[5] = {84, 82, 68, 68, 86};
    for (int i = 0; i < 5; ++i) {
        _tabs[i].frame = NSMakeRect(tx, 6, tabWidths[i], kBarH - 10);
        tx += tabWidths[i] + 4;
    }

    // Action buttons on right
    CGFloat rx = w - 16.0;
    CGFloat applyW = _dirty ? 108.0 : 88.0;
    rx -= applyW;
    _btnApply.frame = NSMakeRect(rx, 7, applyW, 28);
    if (_hasBaseline) {
        rx -= (56.0 + 8.0);
        _btnReset.frame = NSMakeRect(rx, 7, 56.0, 28);
    }
    CGFloat bypassW = 136.0;
    rx -= (bypassW + 8.0);
    _btnBypass.frame = NSMakeRect(rx, 7, bypassW, 28);

    // Two-column body layout
    CGFloat pad = 20.0;
    CGFloat midX = std::floor(w * 0.5);
    CGFloat col1X = pad;
    CGFloat col1W = std::max<CGFloat>(140.0, midX - pad - 18.0);
    CGFloat col2X = midX + 20.0;
    CGFloat col2W = std::max<CGFloat>(140.0, w - col2X - pad);
    CGFloat topY = kBarH + 54.0;
    constexpr CGFloat kRowStep = 50.0;

    if (_activeTab == 0) {
        _btnPhaseLin.frame = NSMakeRect(col1X + col1W - 92, kBarH + 14, 92, 24);
        _btnPhaseMin.frame = NSMakeRect(col1X + col1W - 196, kBarH + 14, 102, 24);
        _slEqAmount.frame = NSMakeRect(col1X, topY, col1W, 40);
        _slEqSmooth.frame = NSMakeRect(col1X, topY + kRowStep, col1W, 40);
        _slEqHpf.frame    = NSMakeRect(col1X, topY + kRowStep * 2, col1W, 40);
        for (int i = 0; i < 4; ++i) {
            _slEqTrim[i].frame = NSMakeRect(col2X, topY + i * 44.0, col2W, 40);
        }
    } else if (_activeTab == 1) {
        _slDynAmount.frame = NSMakeRect(col1X, topY, col1W, 40);
        _slDynPunch.frame  = NSMakeRect(col1X, topY + kRowStep, col1W, 40);
        for (int i = 0; i < 4; ++i) {
            _slDynBand[i].frame = NSMakeRect(col2X, topY + i * 44.0, col2W, 40);
        }
    } else if (_activeTab == 2) {
        _slImgAmount.frame   = NSMakeRect(col1X, topY, col1W, 40);
        _slImgMonoBass.frame = NSMakeRect(col1X, topY + kRowStep, col1W, 40);
        for (int i = 0; i < 4; ++i) {
            _slImgBand[i].frame = NSMakeRect(col2X, topY + i * 44.0, col2W, 40);
        }
    } else if (_activeTab == 3) {
        _slExcAmount.frame = NSMakeRect(col1X, topY, col1W, 40);
        CGFloat bw = std::floor((col2W - 8) / 3.0);
        for (int i = 0; i < 3; ++i) {
            _btnExcMode[i].frame = NSMakeRect(col2X + i * (bw + 4), topY + 2, bw, 30);
        }
    } else if (_activeTab == 4) {
        CGFloat qx = col1X + col1W;
        qx -= 66; _btnMax8.frame = NSMakeRect(qx, kBarH + 14, 66, 24);
        qx -= 76; _btnMax14.frame = NSMakeRect(qx, kBarH + 14, 70, 24);
        if (_refLufs) {
            qx -= 86; _btnMaxRef.frame = NSMakeRect(qx, kBarH + 14, 80, 24);
        }
        _slMaxLufs.frame = NSMakeRect(col1X, topY, col1W, 40);
        _slMaxCeil.frame = NSMakeRect(col1X, topY + kRowStep, col1W, 40);
        _slMaxRel.frame  = NSMakeRect(col2X, topY, col2W, 40);
        _slMaxClip.frame = NSMakeRect(col2X, topY + kRowStep, col2W, 40);
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect b = self.bounds;
    [colors::surface() setFill];
    NSRectFill(b);

    constexpr CGFloat kBarH = 42.0;
    [colors::rule() setFill];
    NSRectFill(NSMakeRect(0, kBarH - 1, b.size.width, 1));

    // Vertical column divider
    CGFloat midX = std::floor(b.size.width * 0.5);
    NSRectFill(NSMakeRect(midX, kBarH + 16, 1, std::max<CGFloat>(0, b.size.height - kBarH - 32)));

    NSDictionary* hdrA = @{NSFontAttributeName: fonts::ui_semibold(12.0), NSForegroundColorAttributeName: colors::ink_primary()};
    NSDictionary* mutA = @{NSFontAttributeName: fonts::ui_regular(11.0), NSForegroundColorAttributeName: colors::ink_muted()};

    CGFloat pad = 20.0;
    CGFloat col2X = midX + 20.0;
    CGFloat col2End = b.size.width - pad;
    CGFloat hy = kBarH + 14.0;
    CGFloat sy = kBarH + 31.0;

    if (_activeTab == 0) {
        [@"Curve Matching" drawAtPoint:NSMakePoint(pad, hy) withAttributes:hdrA];
        [@"Match your song's tone to the reference" drawAtPoint:NSMakePoint(pad, sy) withAttributes:mutA];
        [@"4-Band Trim" drawAtPoint:NSMakePoint(col2X, hy) withAttributes:hdrA];
        NSString* hint = @"Double-click any slider to reset";
        NSSize hsz = [hint sizeWithAttributes:mutA];
        [hint drawAtPoint:NSMakePoint(col2End - hsz.width, hy + 1) withAttributes:mutA];
    } else if (_activeTab == 1) {
        [@"Multiband Compression" drawAtPoint:NSMakePoint(pad, hy) withAttributes:hdrA];
        [@"Smooth out peaks and glue bands together" drawAtPoint:NSMakePoint(pad, sy) withAttributes:mutA];
        [@"Band Drive" drawAtPoint:NSMakePoint(col2X, hy) withAttributes:hdrA];
    } else if (_activeTab == 2) {
        [@"Stereo Control" drawAtPoint:NSMakePoint(pad, hy) withAttributes:hdrA];
        [@"Widen the mix while keeping bass centered" drawAtPoint:NSMakePoint(pad, sy) withAttributes:mutA];
        [@"Band Width" drawAtPoint:NSMakePoint(col2X, hy) withAttributes:hdrA];
        NSString* hint = @"Narrow to Wide";
        NSSize hsz = [hint sizeWithAttributes:mutA];
        [hint drawAtPoint:NSMakePoint(col2End - hsz.width, hy + 1) withAttributes:mutA];
    } else if (_activeTab == 3) {
        [@"Harmonic Saturation" drawAtPoint:NSMakePoint(pad, hy) withAttributes:hdrA];
        [@"Add gentle warmth or upper-band sparkle" drawAtPoint:NSMakePoint(pad, sy) withAttributes:mutA];
        [@"Character Mode" drawAtPoint:NSMakePoint(col2X, hy) withAttributes:hdrA];
        NSString* desc = _params.exciter.mode == "tape"
            ? @"Soft odd-harmonic warmth for cohesive low-mid body."
            : (_params.exciter.mode == "tube"
                ? @"Rich even harmonics for fuller midrange weight."
                : @"Light top-end harmonic sheen focused above 3 kHz.");
        [desc drawInRect:NSMakeRect(col2X, kBarH + 98, std::max<CGFloat>(100, col2End - col2X), 44) withAttributes:mutA];
    } else if (_activeTab == 4) {
        [@"Loudness Target" drawAtPoint:NSMakePoint(pad, hy) withAttributes:hdrA];
        [@"Reach target loudness cleanly without clipping" drawAtPoint:NSMakePoint(pad, sy) withAttributes:mutA];
        [@"Limiter Response" drawAtPoint:NSMakePoint(col2X, hy) withAttributes:hdrA];
    }
}

@end
