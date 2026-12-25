#include "tonal_chart.hpp"
#include "controls.hpp"
#include "theme.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>

using namespace auramaster;
using namespace auramaster::ui;

namespace {
constexpr double kMinF = 24.0;
constexpr double kMaxF = 19500.0;
constexpr double kMinDb = -14.0;
constexpr double kMaxDb = 14.0;
constexpr CGFloat kHeaderH = 38.0;
constexpr CGFloat kPadL = 42.0;
constexpr CGFloat kPadR = 16.0;
constexpr CGFloat kPadT = 16.0;
constexpr CGFloat kPadB = 24.0;

constexpr std::array<double, 10> kGridFreqs = {30, 60, 125, 250, 500, 1000, 2000, 4000, 8000, 16000};
constexpr std::array<double, 5> kGridDbs = {-12, -6, 0, 6, 12};
constexpr std::array<double, 4> kTrimFreqs = {72.0, 320.0, 1800.0, 7500.0};
} // namespace

@implementation AMTonalBalanceChart {
    std::optional<dsp::TrackAnalysis> _target;
    std::optional<dsp::TrackAnalysis> _ref;
    std::optional<dsp::TrackAnalysis> _master;
    dsp::MasteringParams _params;
    std::string _refLabel;

    BOOL _showOrig;
    BOOL _showRef;
    BOOL _showMaster;
    BOOL _showEq;

    AMStudioButton* _btnOrig;
    AMStudioButton* _btnRef;
    AMStudioButton* _btnMaster;
    AMStudioButton* _btnEq;

    int _hoverIdx;
    int _draggingNode; // -1 none, 0..3 trim nodes
    NSTrackingArea* _tracking;
    std::function<void(int, double)> _onTrimChange;
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _showOrig = YES;
        _showRef = YES;
        _showMaster = YES;
        _showEq = YES;
        _hoverIdx = -1;
        _draggingNode = -1;
        _refLabel = "Modern Pop";

        auto makeToggle = [&](NSString* title, NSColor* swatch, BOOL dashed, std::function<void()> cb) {
            AMStudioButton* btn = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
            btn.titleText = title;
            btn.style = AMButtonStyle::Ghost;
            btn.selected = YES;
            btn.swatchColor = swatch;
            btn.swatchDashed = dashed;
            [btn setActionCallback:std::move(cb)];
            [self addSubview:btn];
            return btn;
        };

        __weak AMTonalBalanceChart* weakSelf = self;
        _btnOrig = makeToggle(@"Original", colors::ink_muted(), NO, [weakSelf]() {
            AMTonalBalanceChart* s = weakSelf;
            if (!s) return;
            s->_showOrig = !s->_showOrig;
            s->_btnOrig.selected = s->_showOrig;
            [s setNeedsDisplay:YES];
        });
        _btnRef = makeToggle(@"Modern Pop", colors::steel(), YES, [weakSelf]() {
            AMTonalBalanceChart* s = weakSelf;
            if (!s) return;
            s->_showRef = !s->_showRef;
            s->_btnRef.selected = s->_showRef;
            [s setNeedsDisplay:YES];
        });
        _btnMaster = makeToggle(@"Master", colors::amber(), NO, [weakSelf]() {
            AMTonalBalanceChart* s = weakSelf;
            if (!s) return;
            s->_showMaster = !s->_showMaster;
            s->_btnMaster.selected = s->_showMaster;
            [s setNeedsDisplay:YES];
        });
        _btnEq = makeToggle(@"EQ Curve", colors::eq_line(), NO, [weakSelf]() {
            AMTonalBalanceChart* s = weakSelf;
            if (!s) return;
            s->_showEq = !s->_showEq;
            s->_btnEq.selected = s->_showEq;
            [s setNeedsDisplay:YES];
        });
    }
    return self;
}

- (BOOL)isFlipped { return YES; }

- (void)setTrimChangeCallback:(std::function<void(int, double)>)cb { _onTrimChange = std::move(cb); }

- (void)updateTarget:(const std::optional<dsp::TrackAnalysis>&)target
           reference:(const std::optional<dsp::TrackAnalysis>&)ref
              master:(const std::optional<dsp::TrackAnalysis>&)master
              params:(const dsp::MasteringParams&)params
            refLabel:(const std::string&)refLabel {
    _target = target;
    _ref = ref;
    _master = master;
    _params = params;
    _refLabel = refLabel;
    std::string clipped = refLabel.size() > 18 ? (refLabel.substr(0, 17) + "...") : refLabel;
    _btnRef.titleText = [NSString stringWithUTF8String:clipped.c_str()];
    [self layout];
    [self setNeedsDisplay:YES];
}

- (void)layout {
    [super layout];
    CGFloat w = self.bounds.size.width;
    CGFloat y = 6.0;
    CGFloat h = 26.0;
    CGFloat x = w - 12.0;

    auto placeRight = [&](AMStudioButton* btn, CGFloat bw) {
        x -= bw;
        btn.frame = NSMakeRect(x, y, bw, h);
        x -= 6.0;
    };
    placeRight(_btnEq, 88.0);
    placeRight(_btnMaster, 76.0);
    CGFloat refW = std::clamp<CGFloat>(static_cast<CGFloat>(_btnRef.titleText.length) * 7.2 + 34.0, 90.0, 160.0);
    placeRight(_btnRef, refW);
    placeRight(_btnOrig, 82.0);
}

- (NSRect)plotRect {
    NSRect b = self.bounds;
    return NSMakeRect(kPadL, kHeaderH + kPadT,
                      std::max<CGFloat>(10.0, b.size.width - kPadL - kPadR),
                      std::max<CGFloat>(10.0, b.size.height - kHeaderH - kPadT - kPadB));
}

- (CGFloat)freqToX:(double)f inRect:(NSRect)pr {
    const double r = (std::log2(std::clamp(f, kMinF, kMaxF)) - std::log2(kMinF)) /
                     (std::log2(kMaxF) - std::log2(kMinF));
    return pr.origin.x + static_cast<CGFloat>(r) * pr.size.width;
}

- (CGFloat)dbToY:(double)db inRect:(NSRect)pr {
    const double c = std::clamp(db, kMinDb, kMaxDb);
    const double r = (c - kMinDb) / (kMaxDb - kMinDb);
    return pr.origin.y + static_cast<CGFloat>(1.0 - r) * pr.size.height;
}

- (double)yToDb:(CGFloat)y inRect:(NSRect)pr {
    const double r = 1.0 - static_cast<double>(y - pr.origin.y) / std::max<double>(1.0, pr.size.height);
    return kMinDb + r * (kMaxDb - kMinDb);
}

- (const std::vector<double>*)activeFreqs {
    if (_target && !_target->spectrum.freqs_hz.empty()) return &_target->spectrum.freqs_hz;
    if (_ref && !_ref->spectrum.freqs_hz.empty()) return &_ref->spectrum.freqs_hz;
    return nullptr;
}

- (double)trimValueForNode:(int)idx {
    switch (idx) {
        case 0: return _params.match_eq.low_trim_db;
        case 1: return _params.match_eq.low_mid_trim_db;
        case 2: return _params.match_eq.high_mid_trim_db;
        default: return _params.match_eq.high_trim_db;
    }
}

- (std::vector<double>)computeEqCurve:(const std::vector<double>&)freqs {
    std::vector<double> out(freqs.size(), 0.0);
    const auto& meq = _params.match_eq;
    const double lf120 = std::log2(120.0);
    const double lf320 = std::log2(320.0);
    const double lf1800 = std::log2(1800.0);
    const double lf4500 = std::log2(4500.0);
    for (size_t i = 0; i < freqs.size(); ++i) {
        const double lf = std::log2(freqs[i]);
        const double low_w = 1.0 / (1.0 + std::exp((lf - lf120) * 2.5));
        const double lm_w = std::exp(-0.5 * std::pow((lf - lf320) / 0.85, 2));
        const double hm_w = std::exp(-0.5 * std::pow((lf - lf1800) / 0.90, 2));
        const double hi_w = 1.0 / (1.0 + std::exp(-(lf - lf4500) * 2.5));
        const double base = (i < meq.curve_db.size() ? meq.curve_db[i] : 0.0) * meq.amount;
        out[i] = std::clamp(base + meq.low_trim_db * low_w + meq.low_mid_trim_db * lm_w +
                            meq.high_mid_trim_db * hm_w + meq.high_trim_db * hi_w,
                            -12.0, 12.0);
    }
    return out;
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:self.bounds
                                             options:(NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow)
                                               owner:self
                                            userInfo:nil];
    [self addTrackingArea:_tracking];
}

- (int)hitTestTrimNode:(NSPoint)p {
    if (!_showEq || !_params.match_eq.enabled || ![self activeFreqs]) return -1;
    NSRect pr = [self plotRect];
    for (int i = 0; i < 4; ++i) {
        CGFloat cx = [self freqToX:kTrimFreqs[static_cast<size_t>(i)] inRect:pr];
        CGFloat cy = [self dbToY:[self trimValueForNode:i] inRect:pr];
        if (std::hypot(p.x - cx, p.y - cy) <= 14.0) return i;
    }
    return -1;
}

- (void)mouseDown:(NSEvent*)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    int hit = [self hitTestTrimNode:p];
    if (hit >= 0) {
        if (event.clickCount == 2) {
            if (_onTrimChange) _onTrimChange(hit, 0.0);
            return;
        }
        _draggingNode = hit;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseDragged:(NSEvent*)event {
    if (_draggingNode < 0) return;
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    NSRect pr = [self plotRect];
    double db = std::clamp(std::round([self yToDb:p.y inRect:pr] * 10.0) / 10.0, -6.0, 6.0);
    if (_onTrimChange) _onTrimChange(_draggingNode, db);
}

- (void)mouseUp:(NSEvent*)event {
    (void)event;
    if (_draggingNode >= 0) {
        _draggingNode = -1;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseMoved:(NSEvent*)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    const auto* freqs = [self activeFreqs];
    NSRect pr = [self plotRect];
    if (!freqs || !NSPointInRect(p, pr)) {
        if (_hoverIdx != -1) {
            _hoverIdx = -1;
            [self setNeedsDisplay:YES];
        }
        return;
    }
    double ratio = (p.x - pr.origin.x) / std::max<double>(1.0, pr.size.width);
    double f = std::pow(2.0, std::log2(kMinF) + ratio * (std::log2(kMaxF) - std::log2(kMinF)));
    int best = 0;
    double bestDist = 1e9;
    for (size_t i = 0; i < freqs->size(); ++i) {
        double d = std::abs(std::log2((*freqs)[i]) - std::log2(f));
        if (d < bestDist) {
            bestDist = d;
            best = static_cast<int>(i);
        }
    }
    if (best != _hoverIdx) {
        _hoverIdx = best;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseExited:(NSEvent*)event {
    (void)event;
    if (_draggingNode < 0 && _hoverIdx != -1) {
        _hoverIdx = -1;
        [self setNeedsDisplay:YES];
    }
}

- (void)drawCurve:(const std::vector<double>&)freqs
           values:(const std::vector<double>&)vals
           inRect:(NSRect)pr
            color:(NSColor*)color
            width:(CGFloat)width
           dashed:(BOOL)dashed {
    if (freqs.empty() || freqs.size() != vals.size()) return;
    NSBezierPath* path = [NSBezierPath bezierPath];
    for (size_t i = 0; i < freqs.size(); ++i) {
        NSPoint pt = NSMakePoint([self freqToX:freqs[i] inRect:pr], [self dbToY:vals[i] inRect:pr]);
        if (i == 0) [path moveToPoint:pt];
        else [path lineToPoint:pt];
    }
    path.lineWidth = width;
    path.lineJoinStyle = NSLineJoinStyleRound;
    if (dashed) {
        CGFloat d[2] = {5.0, 3.0};
        [path setLineDash:d count:2 phase:0.0];
    }
    [color setStroke];
    [path stroke];
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect b = self.bounds;

    // Header bar
    [colors::surface() setFill];
    NSRectFill(NSMakeRect(0, 0, b.size.width, kHeaderH));
    [colors::rule() setFill];
    NSRectFill(NSMakeRect(0, kHeaderH - 1, b.size.width, 1));

    [@"Tonal Balance" drawAtPoint:NSMakePoint(16, 11) withAttributes:@{
        NSFontAttributeName: fonts::ui_semibold(12.0),
        NSForegroundColorAttributeName: colors::ink_primary(),
    }];
    if (_params.match_eq.enabled && b.size.width > 560) {
        [@"Drag the 4 dots to shape tonal balance" drawAtPoint:NSMakePoint(116, 12) withAttributes:@{
            NSFontAttributeName: fonts::ui_regular(11.0),
            NSForegroundColorAttributeName: colors::ink_muted(),
        }];
    }

    // Plot recess background
    NSRect plotBg = NSMakeRect(0, kHeaderH, b.size.width, b.size.height - kHeaderH);
    [colors::plot() setFill];
    NSRectFill(plotBg);
    [colors::rule() setFill];
    NSRectFill(NSMakeRect(0, b.size.height - 1, b.size.width, 1));

    NSRect pr = [self plotRect];
    NSDictionary* axisAttrs = @{
        NSFontAttributeName: fonts::mono_regular(10.0),
        NSForegroundColorAttributeName: colors::ink_muted(),
    };
    NSDictionary* zeroAttrs = @{
        NSFontAttributeName: fonts::mono_regular(10.0),
        NSForegroundColorAttributeName: colors::ink_secondary(),
    };

    // Horizontal dB grid
    for (double db : kGridDbs) {
        CGFloat y = std::round([self dbToY:db inRect:pr]) + 0.5;
        [(db == 0.0 ? colors::grid_zero() : colors::grid_major()) setStroke];
        NSBezierPath* line = [NSBezierPath bezierPath];
        [line moveToPoint:NSMakePoint(pr.origin.x, y)];
        [line lineToPoint:NSMakePoint(NSMaxX(pr), y)];
        line.lineWidth = 1.0;
        [line stroke];

        char buf[16];
        std::snprintf(buf, sizeof(buf), db > 0 ? "+%.0f" : "%.0f", db);
        NSString* s = [NSString stringWithUTF8String:buf];
        NSDictionary* attrs = (db == 0.0) ? zeroAttrs : axisAttrs;
        NSSize sz = [s sizeWithAttributes:attrs];
        [s drawAtPoint:NSMakePoint(pr.origin.x - 8 - sz.width, y - sz.height * 0.5) withAttributes:attrs];
    }

    // Vertical frequency grid
    for (double f : kGridFreqs) {
        CGFloat x = std::round([self freqToX:f inRect:pr]) + 0.5;
        [colors::grid_minor() setStroke];
        NSBezierPath* line = [NSBezierPath bezierPath];
        [line moveToPoint:NSMakePoint(x, pr.origin.y)];
        [line lineToPoint:NSMakePoint(x, NSMaxY(pr))];
        line.lineWidth = 1.0;
        [line stroke];

        char buf[16];
        if (f >= 1000.0) std::snprintf(buf, sizeof(buf), "%.0fk", f / 1000.0);
        else std::snprintf(buf, sizeof(buf), "%.0f", f);
        NSString* s = [NSString stringWithUTF8String:buf];
        NSSize sz = [s sizeWithAttributes:axisAttrs];
        [s drawAtPoint:NSMakePoint(x - sz.width * 0.5, NSMaxY(pr) + 5) withAttributes:axisAttrs];
    }

    const auto* freqs = [self activeFreqs];
    std::vector<double> eqCurve;
    if (freqs && _params.match_eq.enabled) {
        eqCurve = [self computeEqCurve:*freqs];
    }

    // Curves
    if (_showEq && !eqCurve.empty()) {
        [self drawCurve:*freqs values:eqCurve inRect:pr color:colors::eq_line() width:1.5 dashed:NO];
    }
    if (_showOrig && _target) {
        [self drawCurve:_target->spectrum.freqs_hz values:_target->spectrum.relative_db inRect:pr color:colors::ink_muted() width:1.5 dashed:NO];
    }
    if (_showRef && _ref) {
        [self drawCurve:_ref->spectrum.freqs_hz values:_ref->spectrum.relative_db inRect:pr color:colors::steel() width:1.75 dashed:YES];
    }
    if (_showMaster && _master) {
        [self drawCurve:_master->spectrum.freqs_hz values:_master->spectrum.relative_db inRect:pr color:colors::amber() width:2.2 dashed:NO];
    }

    // Interactive 4-Band Trim Handles
    if (_showEq && freqs && _params.match_eq.enabled) {
        for (int i = 0; i < 4; ++i) {
            double val = [self trimValueForNode:i];
            CGFloat cx = [self freqToX:kTrimFreqs[static_cast<size_t>(i)] inRect:pr];
            CGFloat cy = [self dbToY:val inRect:pr];
            BOOL active = (_draggingNode == i);
            NSRect box = NSMakeRect(cx - 5.5, cy - 5.5, 11.0, 11.0);
            [(active ? colors::amber() : colors::surface()) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:box] fill];
            [(active ? colors::ink_primary() : colors::eq_line()) setStroke];
            NSBezierPath* bp = [NSBezierPath bezierPathWithOvalInRect:box];
            bp.lineWidth = 1.6;
            [bp stroke];

            if (active || std::abs(val) >= 0.1) {
                char buf[16];
                std::snprintf(buf, sizeof(buf), "%+.1f", val);
                NSString* s = [NSString stringWithUTF8String:buf];
                NSDictionary* a = @{NSFontAttributeName: fonts::mono_regular(10.0), NSForegroundColorAttributeName: colors::ink_primary()};
                NSSize sz = [s sizeWithAttributes:a];
                [s drawAtPoint:NSMakePoint(cx - sz.width * 0.5, cy - 19) withAttributes:a];
            }
        }
    }

    // Hover crosshair & numeric readout
    if (_hoverIdx >= 0 && freqs && static_cast<size_t>(_hoverIdx) < freqs->size() && _draggingNode < 0) {
        const size_t hi = static_cast<size_t>(_hoverIdx);
        CGFloat hx = [self freqToX:(*freqs)[hi] inRect:pr];
        NSBezierPath* vl = [NSBezierPath bezierPath];
        [vl moveToPoint:NSMakePoint(hx, pr.origin.y)];
        [vl lineToPoint:NSMakePoint(hx, NSMaxY(pr))];
        CGFloat d[2] = {2.0, 2.0};
        [vl setLineDash:d count:2 phase:0.0];
        [colors::border() setStroke];
        [vl stroke];

        char hud[256];
        char fbuf[32];
        if ((*freqs)[hi] >= 1000.0) std::snprintf(fbuf, sizeof(fbuf), "%.2f kHz", (*freqs)[hi] / 1000.0);
        else std::snprintf(fbuf, sizeof(fbuf), "%.0f Hz", (*freqs)[hi]);

        std::string line = fbuf;
        if (_target && hi < _target->spectrum.relative_db.size()) {
            std::snprintf(hud, sizeof(hud), "   Orig %.1f dB", _target->spectrum.relative_db[hi]);
            line += hud;
        }
        if (_ref && hi < _ref->spectrum.relative_db.size()) {
            std::snprintf(hud, sizeof(hud), "   Ref %.1f dB", _ref->spectrum.relative_db[hi]);
            line += hud;
        }
        if (_master && hi < _master->spectrum.relative_db.size()) {
            std::snprintf(hud, sizeof(hud), "   Master %.1f dB", _master->spectrum.relative_db[hi]);
            line += hud;
        }
        if (!eqCurve.empty()) {
            std::snprintf(hud, sizeof(hud), "   EQ %+.1f dB", eqCurve[hi]);
            line += hud;
        }
        NSString* hudStr = [NSString stringWithUTF8String:line.c_str()];
        NSDictionary* ha = @{NSFontAttributeName: fonts::mono_regular(10.5), NSForegroundColorAttributeName: colors::ink_primary()};
        NSSize hsz = [hudStr sizeWithAttributes:ha];
        NSRect box = NSMakeRect(NSMaxX(pr) - hsz.width - 20, pr.origin.y + 4, hsz.width + 16, 24);
        [colors::surface() setFill];
        [[NSBezierPath bezierPathWithRoundedRect:box xRadius:6 yRadius:6] fill];
        [colors::border() setStroke];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(box, 0.5, 0.5) xRadius:6 yRadius:6] stroke];
        [hudStr drawAtPoint:NSMakePoint(box.origin.x + 8, box.origin.y + 5) withAttributes:ha];
    }

    if (!freqs) {
        NSString* empty = @"Drop a song above or pick a genre style to view its tonal balance.";
        NSDictionary* ea = @{NSFontAttributeName: fonts::ui_regular(12.0), NSForegroundColorAttributeName: colors::ink_secondary()};
        NSSize esz = [empty sizeWithAttributes:ea];
        [empty drawAtPoint:NSMakePoint(pr.origin.x + (pr.size.width - esz.width) * 0.5,
                                       pr.origin.y + (pr.size.height - esz.height) * 0.5)
            withAttributes:ea];
    }
}

@end
