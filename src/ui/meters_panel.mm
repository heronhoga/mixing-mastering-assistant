#include "meters_panel.hpp"
#include "controls.hpp"
#include "theme.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>

using namespace auramaster;
using namespace auramaster::ui;

namespace {

double linear_to_meter_pct(double lin) {
    if (lin <= 0.001) return 0.0;
    const double db = 20.0 * std::log10(lin);
    return std::clamp((db + 48.0) / 48.0, 0.0, 1.0);
}

std::string fmt1(double v, bool sign = false) {
    char buf[32];
    std::snprintf(buf, sizeof(buf), sign ? "%+.1f" : "%.1f", v);
    return buf;
}

} // namespace

@interface AMNotesContentView : NSView
@property(nonatomic, assign) const std::vector<dsp::AssistantInsight>* insightsPtr;
@end

@implementation AMNotesContentView {
    std::vector<dsp::AssistantInsight> _notes;
}

- (BOOL)isFlipped { return YES; }

- (void)setNotes:(const std::vector<dsp::AssistantInsight>&)notes width:(CGFloat)w {
    _notes = notes;
    CGFloat y = 0.0;
    if (_notes.empty()) {
        y = 84.0;
    } else {
        for (const auto& ins : _notes) {
            NSString* text = [NSString stringWithFormat:@"%s: %s", ins.module.c_str(), ins.message.c_str()];
            NSRect r = [text boundingRectWithSize:NSMakeSize(std::max<CGFloat>(100, w - 32), 1000)
                                          options:NSStringDrawingUsesLineFragmentOrigin
                                       attributes:@{NSFontAttributeName: fonts::ui_regular(11.5)}];
            y += std::ceil(r.size.height) + 20.0;
        }
    }
    self.frame = NSMakeRect(0, 0, w, std::max<CGFloat>(y, 80.0));
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    [colors::surface() setFill];
    NSRectFill(self.bounds);
    CGFloat w = self.bounds.size.width;

    if (_notes.empty()) {
        NSString* msg = @"Ready when you are. Open a song above, choose a reference style or track, and click Analyze & Master.";
        [msg drawInRect:NSMakeRect(16, 14, std::max<CGFloat>(80, w - 32), 68)
         withAttributes:@{
             NSFontAttributeName: fonts::ui_regular(11.5),
             NSForegroundColorAttributeName: colors::ink_muted(),
         }];
        return;
    }

    CGFloat y = 0.0;
    for (size_t i = 0; i < _notes.size(); ++i) {
        const auto& ins = _notes[i];
        NSMutableAttributedString* attr = [[NSMutableAttributedString alloc] init];
        NSString* modStr = [NSString stringWithFormat:@"%s: ", ins.module.c_str()];
        NSString* msgStr = [NSString stringWithUTF8String:ins.message.c_str()];
        [attr appendAttributedString:[[NSAttributedString alloc] initWithString:modStr attributes:@{
            NSFontAttributeName: fonts::ui_semibold(11.5),
            NSForegroundColorAttributeName: colors::ink_primary(),
        }]];
        [attr appendAttributedString:[[NSAttributedString alloc] initWithString:msgStr attributes:@{
            NSFontAttributeName: fonts::ui_regular(11.5),
            NSForegroundColorAttributeName: colors::ink_secondary(),
        }]];

        NSRect r = [attr boundingRectWithSize:NSMakeSize(std::max<CGFloat>(100, w - 32), 1000)
                                      options:NSStringDrawingUsesLineFragmentOrigin
                                      context:nil];
        CGFloat rowH = std::ceil(r.size.height) + 20.0;
        [attr drawInRect:NSMakeRect(16, y + 10, std::max<CGFloat>(100, w - 32), std::ceil(r.size.height) + 4)];
        if (i + 1 < _notes.size()) {
            [colors::rule() setFill];
            NSRectFill(NSMakeRect(0, y + rowH - 1, w, 1));
        }
        y += rowH;
    }
}

@end

@implementation AMMetersPanel {
    std::optional<dsp::TrackAnalysis> _target;
    std::optional<dsp::TrackAnalysis> _ref;
    std::optional<dsp::TrackAnalysis> _master;
    std::vector<dsp::AssistantInsight> _insights;
    std::string _refLabel;
    audio::LiveMeterSnapshot _live;
    BOOL _playing;

    NSScrollView* _notesScroll;
    AMNotesContentView* _notesView;
    AMStudioButton* _btnExportBottom;
    std::function<void()> _onExport;
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _refLabel = "Modern Pop";
        _notesScroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
        _notesScroll.hasVerticalScroller = YES;
        _notesScroll.drawsBackground = YES;
        _notesScroll.backgroundColor = colors::surface();
        _notesScroll.borderType = NSNoBorder;
        _notesScroll.scrollerStyle = NSScrollerStyleOverlay;

        _notesView = [[AMNotesContentView alloc] initWithFrame:NSMakeRect(0, 0, 260, 120)];
        _notesScroll.documentView = _notesView;
        [self addSubview:_notesScroll];

        __weak AMMetersPanel* weakSelf = self;
        _btnExportBottom = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnExportBottom.titleText = @"Export Master / Mix...";
        _btnExportBottom.style = AMButtonStyle::Secondary;
        _btnExportBottom.enabled = NO;
        [_btnExportBottom setActionCallback:[weakSelf]() {
            if (auto s = weakSelf; s && s->_onExport) s->_onExport();
        }];
        [self addSubview:_btnExportBottom];
    }
    return self;
}

- (BOOL)isFlipped { return YES; }

- (void)setExportCallback:(std::function<void()>)cb { _onExport = std::move(cb); }

- (void)layout {
    [super layout];
    constexpr CGFloat kNotesTop = 432.0;
    constexpr CGFloat kFooterH = 54.0;
    NSRect b = self.bounds;
    CGFloat nh = std::max<CGFloat>(40.0, b.size.height - kNotesTop - kFooterH);
    _notesScroll.frame = NSMakeRect(1, kNotesTop, std::max<CGFloat>(10, b.size.width - 1), nh);
    [_notesView setNotes:_insights width:_notesScroll.bounds.size.width];
    _btnExportBottom.frame = NSMakeRect(16, b.size.height - kFooterH + 11, std::max<CGFloat>(80, b.size.width - 32), 32);
}

- (void)updateTarget:(const std::optional<dsp::TrackAnalysis>&)target
           reference:(const std::optional<dsp::TrackAnalysis>&)ref
              master:(const std::optional<dsp::TrackAnalysis>&)master
            insights:(const std::vector<dsp::AssistantInsight>&)insights
            refLabel:(const std::string&)refLabel {
    _target = target;
    _ref = ref;
    _master = master;
    _insights = insights;
    _refLabel = refLabel;
    BOOL hasAudio = _master.has_value() || _target.has_value();
    _btnExportBottom.enabled = hasAudio;
    _btnExportBottom.style = _master.has_value() ? AMButtonStyle::PrimaryAmber : AMButtonStyle::Secondary;
    _btnExportBottom.titleText = _master.has_value() ? @"Export Master..." : @"Export Audio...";
    [_notesView setNotes:_insights width:_notesScroll.bounds.size.width];
    [self setNeedsDisplay:YES];
}

- (void)updateLiveMeters:(const audio::LiveMeterSnapshot&)meters playing:(BOOL)playing {
    _live = meters;
    _playing = playing;
    [self setNeedsDisplayInRect:NSMakeRect(0, 0, self.bounds.size.width, 250)];
}

- (void)drawLevelBar:(NSString*)ch peak:(double)peak rms:(double)rms rect:(NSRect)r {
    NSDictionary* chA = @{NSFontAttributeName: fonts::mono_regular(10.5), NSForegroundColorAttributeName: colors::ink_muted()};
    [ch drawAtPoint:NSMakePoint(r.origin.x, r.origin.y - 2) withAttributes:chA];

    NSRect bar = NSMakeRect(r.origin.x + 18, r.origin.y + 0.5, std::max<CGFloat>(10, r.size.width - 18), 9);
    [colors::plot() setFill];
    [[NSBezierPath bezierPathWithRoundedRect:bar xRadius:4.5 yRadius:4.5] fill];

    const double rmsPct = linear_to_meter_pct(rms);
    const double peakPct = linear_to_meter_pct(peak);
    const BOOL isHot = peak >= 0.98;

    if (rmsPct > 0.001) {
        [(isHot ? colors::clip_red() : colors::amber()) setFill];
        CGFloat rw = bar.size.width * static_cast<CGFloat>(rmsPct);
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(bar.origin.x, bar.origin.y, rw, bar.size.height)
                                         xRadius:4.5 yRadius:4.5] fill];
    }
    if (peakPct > 0.001) {
        [(isHot ? colors::clip_red() : colors::ink_primary()) setFill];
        CGFloat px = bar.origin.x + std::min<CGFloat>(bar.size.width - 2.5, bar.size.width * static_cast<CGFloat>(peakPct));
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(px, bar.origin.y, 2.5, bar.size.height)
                                         xRadius:1.25 yRadius:1.25] fill];
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect b = self.bounds;
    CGFloat w = b.size.width;
    [colors::surface() setFill];
    NSRectFill(b);

    // Left structural rule
    [colors::rule() setFill];
    NSRectFill(NSMakeRect(0, 0, 1, b.size.height));

    const auto* active = _master.has_value() ? &(*_master) : (_target.has_value() ? &(*_target) : nullptr);

    // Section 1: Output Meters & LUFS Hero (0..138)
    NSDictionary* hdrA = @{NSFontAttributeName: fonts::ui_semibold(12.0), NSForegroundColorAttributeName: colors::ink_primary()};
    NSDictionary* mutA = @{NSFontAttributeName: fonts::ui_regular(11.0), NSForegroundColorAttributeName: colors::ink_muted()};
    NSDictionary* secA = @{NSFontAttributeName: fonts::ui_regular(11.5), NSForegroundColorAttributeName: colors::ink_secondary()};
    NSDictionary* monoA = @{NSFontAttributeName: fonts::mono_regular(11.5), NSForegroundColorAttributeName: colors::ink_primary()};
    NSDictionary* monoMutA = @{NSFontAttributeName: fonts::mono_regular(11.0), NSForegroundColorAttributeName: colors::ink_muted()};
    NSDictionary* steelMonoA = @{NSFontAttributeName: fonts::mono_regular(11.0), NSForegroundColorAttributeName: colors::steel()};

    [@"Output Meters" drawAtPoint:NSMakePoint(16, 14) withAttributes:hdrA];
    NSString* statusStr = _playing ? @"Listening" : (_master ? @"Master Ready" : (_target ? @"Track Loaded" : @"Ready"));
    NSSize ssz = [statusStr sizeWithAttributes:mutA];
    [statusStr drawAtPoint:NSMakePoint(w - 16 - ssz.width, 15) withAttributes:mutA];

    std::string lufsMain = _master ? fmt1(_master->integrated_lufs) : (_target ? fmt1(_target->integrated_lufs) : "--");
    NSString* lufsStr = [NSString stringWithUTF8String:lufsMain.c_str()];
    NSDictionary* heroA = @{NSFontAttributeName: fonts::mono_semibold(24.0), NSForegroundColorAttributeName: colors::amber()};
    [lufsStr drawAtPoint:NSMakePoint(16, 38) withAttributes:heroA];
    NSSize hsz = [lufsStr sizeWithAttributes:heroA];
    [@"LUFS" drawAtPoint:NSMakePoint(16 + hsz.width + 6, 51) withAttributes:mutA];

    if (active && _ref) {
        std::string deltaStr = fmt1(active->integrated_lufs - _ref->integrated_lufs, true) + " vs Ref";
        NSString* ds = [NSString stringWithUTF8String:deltaStr.c_str()];
        NSSize dsz = [ds sizeWithAttributes:steelMonoA];
        [ds drawAtPoint:NSMakePoint(w - 16 - dsz.width, 50) withAttributes:steelMonoA];
    }

    NSString* origStr = [NSString stringWithFormat:@"Orig %s", _target ? fmt1(_target->integrated_lufs).c_str() : "--"];
    NSString* refStr = [NSString stringWithFormat:@"Ref %s", _ref ? fmt1(_ref->integrated_lufs).c_str() : "--"];
    [origStr drawAtPoint:NSMakePoint(16, 74) withAttributes:monoMutA];
    NSSize rsz = [refStr sizeWithAttributes:steelMonoA];
    [refStr drawAtPoint:NSMakePoint(w - 16 - rsz.width, 74) withAttributes:steelMonoA];

    [self drawLevelBar:@"L" peak:_live.peak_l rms:_live.rms_l rect:NSMakeRect(16, 98, w - 32, 12)];
    [self drawLevelBar:@"R" peak:_live.peak_r rms:_live.rms_r rect:NSMakeRect(16, 116, w - 32, 12)];

    [colors::rule() setFill];
    NSRectFill(NSMakeRect(0, 138, w, 1));

    // Section 2: Technical Metrics Table (139..246)
    auto drawMetricRow = [&](CGFloat y, NSString* label, NSString* val, NSString* refVal, NSString* warnText, BOOL warn) {
        [label drawAtPoint:NSMakePoint(16, y) withAttributes:secA];
        CGFloat rx = w - 16;
        if (refVal.length > 0) {
            NSSize rsz2 = [refVal sizeWithAttributes:monoMutA];
            rx -= rsz2.width;
            [refVal drawAtPoint:NSMakePoint(rx, y) withAttributes:monoMutA];
            rx -= 6;
        }
        NSDictionary* va = warn ? @{NSFontAttributeName: fonts::mono_semibold(11.5), NSForegroundColorAttributeName: colors::clip_red()} : monoA;
        NSSize vsz = [val sizeWithAttributes:va];
        rx -= vsz.width;
        [val drawAtPoint:NSMakePoint(rx, y) withAttributes:va];
        if (warn && warnText.length > 0) {
            NSDictionary* wa = @{NSFontAttributeName: fonts::ui_medium(11.0), NSForegroundColorAttributeName: colors::clip_red()};
            NSSize wsz = [warnText sizeWithAttributes:wa];
            rx -= (wsz.width + 8);
            [warnText drawAtPoint:NSMakePoint(rx, y) withAttributes:wa];
        }
    };

    BOOL peakHot = _master.has_value() && _master->true_peak_dbtp.has_value() && *_master->true_peak_dbtp > -0.2;
    NSString* pkVal = @"--";
    if (_master && _master->true_peak_dbtp) pkVal = [NSString stringWithFormat:@"%s dBTP", fmt1(*_master->true_peak_dbtp).c_str()];
    else if (_target && _target->true_peak_dbtp) pkVal = [NSString stringWithFormat:@"%s dBTP", fmt1(*_target->true_peak_dbtp).c_str()];
    NSString* pkRef = [NSString stringWithFormat:@"/%s", (_ref && _ref->true_peak_dbtp) ? fmt1(*_ref->true_peak_dbtp).c_str() : "-1.0"];
    drawMetricRow(150, @"True Peak", pkVal, pkRef, @"Clip Risk", peakHot);

    NSString* crestVal = active ? [NSString stringWithFormat:@"%s dB", fmt1(active->crest_factor_db).c_str()] : @"--";
    NSString* crestRef = _ref ? [NSString stringWithFormat:@"/%s", fmt1(_ref->crest_factor_db).c_str()] : @"/--";
    drawMetricRow(174, @"Crest Factor", crestVal, crestRef, nil, NO);

    NSString* widthVal = active ? [NSString stringWithFormat:@"%d%%", static_cast<int>(std::round(active->stereo_width * 100.0))] : @"--";
    NSString* widthRef = _ref ? [NSString stringWithFormat:@"/%d%%", static_cast<int>(std::round(_ref->stereo_width * 100.0))] : @"/--";
    drawMetricRow(198, @"Stereo Width", widthVal, widthRef, nil, NO);

    std::optional<double> phaseVal;
    if (_playing) phaseVal = _live.correlation;
    else if (active) phaseVal = active->phase_correlation;
    BOOL phaseRisk = phaseVal.has_value() && *phaseVal < 0.1;
    NSString* phStr = @"--";
    if (phaseVal.has_value()) {
        char buf[32];
        std::snprintf(buf, sizeof(buf), "%+.2f", *phaseVal);
        phStr = [NSString stringWithUTF8String:buf];
    }
    drawMetricRow(222, @"Phase", phStr, @"", @"Phase Risk", phaseRisk);

    [colors::rule() setFill];
    NSRectFill(NSMakeRect(0, 246, w, 1));

    // Section 3: Band Width (247..394)
    [@"Band Width" drawAtPoint:NSMakePoint(16, 258) withAttributes:hdrA];
    std::string markerLbl = "Marker: " + (_refLabel.size() > 16 ? _refLabel.substr(0, 15) + "..." : _refLabel);
    NSString* ml = [NSString stringWithUTF8String:markerLbl.c_str()];
    NSSize msz = [ml sizeWithAttributes:mutA];
    [ml drawAtPoint:NSMakePoint(w - 16 - msz.width, 259) withAttributes:mutA];

    constexpr std::array<std::pair<const char*, const char*>, 4> kBands = {{
        {"low", "Sub / Bass"},
        {"low_mid", "Low-Mid"},
        {"high_mid", "High-Mid"},
        {"high", "High / Air"},
    }};

    CGFloat by = 282;
    for (const auto& [key, label] : kBands) {
        double mw = (active && active->bands.count(key)) ? active->bands.at(key).stereo_width : 0.0;
        double rw = (_ref && _ref->bands.count(key)) ? _ref->bands.at(key).stereo_width : 0.0;
        [[NSString stringWithUTF8String:label] drawAtPoint:NSMakePoint(16, by) withAttributes:secA];

        NSString* pctStr = active
            ? [NSString stringWithFormat:@"%d%% /%d%%", static_cast<int>(std::round(mw * 100.0)), static_cast<int>(std::round(rw * 100.0))]
            : @"--";
        NSSize psz = [pctStr sizeWithAttributes:monoA];
        [pctStr drawAtPoint:NSMakePoint(w - 16 - psz.width, by) withAttributes:monoA];

        NSRect bar = NSMakeRect(16, by + 17, w - 32, 7);
        [colors::plot() setFill];
        [[NSBezierPath bezierPathWithRoundedRect:bar xRadius:3.5 yRadius:3.5] fill];
        if (active) {
            [colors::steel() setFill];
            CGFloat fw = bar.size.width * static_cast<CGFloat>(std::min(1.0, mw * 1.4));
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(bar.origin.x, bar.origin.y, fw, bar.size.height)
                                             xRadius:3.5 yRadius:3.5] fill];
        }
        if (_ref) {
            [colors::amber() setFill];
            CGFloat mx = bar.origin.x + bar.size.width * static_cast<CGFloat>(std::min(0.98, rw * 1.4));
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(mx, bar.origin.y, 2.5, bar.size.height)
                                             xRadius:1.25 yRadius:1.25] fill];
        }
        by += 28;
    }

    [colors::rule() setFill];
    NSRectFill(NSMakeRect(0, 396, w, 1));

    // Section 4: Analysis Notes Header (397..431)
    [@"Analysis Notes" drawAtPoint:NSMakePoint(16, 407) withAttributes:hdrA];
    if (!_insights.empty()) {
        NSString* cnt = [NSString stringWithFormat:@"%zu", _insights.size()];
        NSSize csz = [cnt sizeWithAttributes:monoMutA];
        [cnt drawAtPoint:NSMakePoint(w - 16 - csz.width, 408) withAttributes:monoMutA];
    }
    [colors::rule() setFill];
    NSRectFill(NSMakeRect(0, 431, w, 1));
    NSRectFill(NSMakeRect(0, b.size.height - 54, w, 1));
}

@end
