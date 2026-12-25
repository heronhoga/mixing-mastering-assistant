#include "controls.hpp"
#include "theme.hpp"

#include <algorithm>
#include <cmath>
#include <cstdio>

using namespace auramaster::ui;

@implementation AMFlippedView

- (BOOL)isFlipped { return YES; }

- (void)drawRect:(NSRect)dirtyRect {
    if (self.bgColor) {
        [self.bgColor setFill];
        NSRectFill(dirtyRect);
    }
    [colors::rule() setFill];
    NSRect b = self.bounds;
    if (self.drawTopRule)        NSRectFill(NSMakeRect(0, 0, b.size.width, 1));
    if (self.drawBottomRule)     NSRectFill(NSMakeRect(0, b.size.height - 1, b.size.width, 1));
    if (self.drawLeftRule)       NSRectFill(NSMakeRect(0, 0, 1, b.size.height));
    if (self.drawRightRule)      NSRectFill(NSMakeRect(b.size.width - 1, 0, 1, b.size.height));
    if (self.drawCenterVertRule) NSRectFill(NSMakeRect(std::floor(b.size.width * 0.5), 0, 1, b.size.height));

    if (self.labelText.length > 0) {
        [self.labelText drawAtPoint:self.labelOrigin withAttributes:@{
            NSFontAttributeName: self.labelFont ?: fonts::ui_regular(12.0),
            NSForegroundColorAttributeName: self.labelColor ?: colors::ink_primary(),
        }];
    }
}

@end

// ---------- AMStudioButton ----------

@implementation AMStudioButton {
    std::function<void()> _action;
    BOOL _hovered;
    BOOL _pressed;
    NSTrackingArea* _tracking;
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _enabled = YES;
        _selected = NO;
        _struckThrough = NO;
        _cornerRadius = 7.0;
        _style = AMButtonStyle::Secondary;
    }
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return self.enabled; }
- (BOOL)mouseDownCanMoveWindow { return NO; }

- (void)setActionCallback:(std::function<void()>)cb { _action = std::move(cb); }

- (void)setTitleText:(NSString*)t { _titleText = [t copy]; [self setNeedsDisplay:YES]; }
- (void)setEnabled:(BOOL)e { _enabled = e; [self setNeedsDisplay:YES]; }
- (void)setSelected:(BOOL)s { _selected = s; [self setNeedsDisplay:YES]; }
- (void)setStyle:(AMButtonStyle)st { _style = st; [self setNeedsDisplay:YES]; }
- (void)setStruckThrough:(BOOL)st { _struckThrough = st; [self setNeedsDisplay:YES]; }

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:self.bounds
                                             options:(NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingCursorUpdate)
                                               owner:self
                                            userInfo:nil];
    [self addTrackingArea:_tracking];
}

- (void)cursorUpdate:(NSEvent*)event {
    (void)event;
    if (self.enabled) [[NSCursor pointingHandCursor] set];
    else [[NSCursor arrowCursor] set];
}

- (void)mouseEntered:(NSEvent*)event {
    (void)event;
    _hovered = YES;
    [self setNeedsDisplay:YES];
}

- (void)mouseExited:(NSEvent*)event {
    (void)event;
    _hovered = NO;
    _pressed = NO;
    [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent*)event {
    (void)event;
    if (!self.enabled) return;
    _pressed = YES;
    [self.window makeFirstResponder:self];
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent*)event {
    if (!self.enabled || !_pressed) return;
    _pressed = NO;
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    [self setNeedsDisplay:YES];
    if (NSPointInRect(p, self.bounds) && _action) {
        _action();
    }
}

- (void)keyDown:(NSEvent*)event {
    if (!self.enabled) { [super keyDown:event]; return; }
    NSString* ch = event.charactersIgnoringModifiers;
    if ([ch isEqualToString:@" "] || [ch isEqualToString:@"\r"] || [ch isEqualToString:@"\n"]) {
        if (_action) _action();
    } else {
        [super keyDown:event];
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect b = self.bounds;
    CGFloat alpha = self.enabled ? 1.0 : 0.42;

    NSColor* fill = nil;
    NSColor* border = nil;
    NSColor* textCol = colors::ink_primary();
    NSFont* font = fonts::ui_medium(12.0);

    switch (self.style) {
        case AMButtonStyle::PrimaryAmber:
            fill = _pressed ? colors::ink_primary() : (_hovered && self.enabled ? colors::amber_hover() : colors::amber());
            textCol = colors::canvas();
            font = fonts::ui_semibold(12.0);
            break;
        case AMButtonStyle::Secondary:
            fill = _hovered && self.enabled ? colors::raised_hover() : colors::raised();
            border = colors::border();
            textCol = colors::ink_primary();
            break;
        case AMButtonStyle::SteelOutline:
            fill = _hovered && self.enabled ? colors::raised_hover() : colors::raised();
            border = colors::steel();
            textCol = colors::steel();
            break;
        case AMButtonStyle::Ghost:
            fill = self.selected ? colors::raised() : (_hovered && self.enabled ? colors::raised() : nil);
            textCol = self.selected ? colors::ink_primary() : (_hovered ? colors::ink_secondary() : colors::ink_muted());
            break;
        case AMButtonStyle::Tab:
            fill = self.selected ? colors::raised() : (_hovered && self.enabled ? hex_color(0x262236) : nil);
            textCol = self.selected ? colors::ink_primary() : (_hovered ? colors::ink_secondary() : colors::ink_muted());
            font = self.selected ? fonts::ui_semibold(12.0) : fonts::ui_medium(12.0);
            break;
        case AMButtonStyle::DangerActive:
            fill = colors::clip_bg();
            border = colors::clip_red();
            textCol = colors::clip_ink();
            break;
        case AMButtonStyle::ToggleActive:
            fill = hex_color(0x322B4A);
            border = colors::amber();
            textCol = colors::ink_primary();
            font = fonts::ui_semibold(12.0);
            break;
    }

    if (fill) {
        [[fill colorWithAlphaComponent:fill.alphaComponent * alpha] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:b xRadius:self.cornerRadius yRadius:self.cornerRadius] fill];
    }
    if (border) {
        [[border colorWithAlphaComponent:border.alphaComponent * alpha] setStroke];
        NSBezierPath* bp = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 0.5, 0.5)
                                                           xRadius:self.cornerRadius
                                                           yRadius:self.cornerRadius];
        bp.lineWidth = 1.0;
        [bp stroke];
    }

    if (self.style == AMButtonStyle::Tab && self.selected) {
        [colors::amber() setFill];
        NSRect ind = NSMakeRect(12, b.size.height - 3, std::max<CGFloat>(0, b.size.width - 24), 3);
        [[NSBezierPath bezierPathWithRoundedRect:ind xRadius:1.5 yRadius:1.5] fill];
    }

    NSMutableDictionary* attrs = [@{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: [textCol colorWithAlphaComponent:alpha],
    } mutableCopy];
    if (self.struckThrough) {
        attrs[NSStrikethroughStyleAttributeName] = @(NSUnderlineStyleSingle);
    }

    NSString* label = self.titleText ?: @"";
    NSSize textSz = [label sizeWithAttributes:attrs];
    CGFloat swatchW = self.swatchColor ? 16.0 : 0.0;
    CGFloat totalW = textSz.width + swatchW;
    CGFloat startX = std::max<CGFloat>(6.0, std::floor((b.size.width - totalW) * 0.5));
    CGFloat textY = std::floor((b.size.height - textSz.height) * 0.5);

    if (self.swatchColor) {
        CGFloat sy = std::floor(b.size.height * 0.5);
        NSBezierPath* sp = [NSBezierPath bezierPath];
        [sp moveToPoint:NSMakePoint(startX, sy)];
        [sp lineToPoint:NSMakePoint(startX + 10.0, sy)];
        sp.lineWidth = 2.0;
        if (self.swatchDashed) {
            CGFloat dash[2] = {3.0, 2.0};
            [sp setLineDash:dash count:2 phase:0.0];
        }
        [[self.swatchColor colorWithAlphaComponent:alpha] setStroke];
        [sp stroke];
        startX += swatchW;
    }

    [label drawAtPoint:NSMakePoint(startX, textY) withAttributes:attrs];

    if (self.window.firstResponder == self && self.enabled) {
        draw_focus_ring(b, self.cornerRadius);
    }
}

@end

// ---------- AMStudioSlider ----------

@implementation AMStudioSlider {
    std::function<std::string(double)> _formatter;
    std::function<void(double)> _onChange;
    BOOL _dragging;
    NSTrackingArea* _tracking;
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _minValue = 0.0;
        _maxValue = 1.0;
        _stepValue = 0.01;
        _defaultValue = 0.0;
        _value = 0.0;
        _bipolar = NO;
        _positiveTone = AMSliderTone::Amber;
        _negativeTone = AMSliderTone::Steel;
    }
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (void)setFormatter:(std::function<std::string(double)>)fmt { _formatter = std::move(fmt); [self setNeedsDisplay:YES]; }
- (void)setChangeCallback:(std::function<void(double)>)cb { _onChange = std::move(cb); }
- (void)setValue:(double)v { _value = std::clamp(v, _minValue, _maxValue); [self setNeedsDisplay:YES]; }

- (double)quantize:(double)raw {
    const double clamped = std::clamp(raw, _minValue, _maxValue);
    if (_stepValue <= 0.0) return clamped;
    const double steps = std::round((clamped - _minValue) / _stepValue);
    return std::clamp(_minValue + steps * _stepValue, _minValue, _maxValue);
}

- (NSColor*)colorForTone:(AMSliderTone)tone {
    switch (tone) {
        case AMSliderTone::Amber: return colors::amber();
        case AMSliderTone::Steel: return colors::steel();
        case AMSliderTone::Neutral: return hex_color(0xC8C1DF);
    }
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:self.bounds
                                             options:(NSTrackingActiveInKeyWindow | NSTrackingCursorUpdate)
                                               owner:self
                                            userInfo:nil];
    [self addTrackingArea:_tracking];
}

- (void)cursorUpdate:(NSEvent*)event {
    (void)event;
    [[NSCursor pointingHandCursor] set];
}

- (void)updateFromEvent:(NSEvent*)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    CGFloat w = std::max<CGFloat>(1.0, self.bounds.size.width - 12.0);
    double ratio = std::clamp<double>((p.x - 6.0) / w, 0.0, 1.0);
    double next = [self quantize:(_minValue + ratio * (_maxValue - _minValue))];
    if (std::abs(next - _value) > 1e-9) {
        _value = next;
        [self setNeedsDisplay:YES];
        if (_onChange) _onChange(_value);
    }
}

- (void)mouseDown:(NSEvent*)event {
    [self.window makeFirstResponder:self];
    if (event.clickCount == 2) {
        double next = [self quantize:_defaultValue];
        _value = next;
        [self setNeedsDisplay:YES];
        if (_onChange) _onChange(_value);
        return;
    }
    _dragging = YES;
    [self updateFromEvent:event];
}

- (void)mouseDragged:(NSEvent*)event {
    if (_dragging) [self updateFromEvent:event];
}

- (void)mouseUp:(NSEvent*)event {
    (void)event;
    _dragging = NO;
    [self setNeedsDisplay:YES];
}

- (void)keyDown:(NSEvent*)event {
    unichar c = (event.charactersIgnoringModifiers.length > 0) ? [event.charactersIgnoringModifiers characterAtIndex:0] : 0;
    double next = _value;
    bool handled = true;
    if (c == NSRightArrowFunctionKey || c == NSUpArrowFunctionKey) next += _stepValue;
    else if (c == NSLeftArrowFunctionKey || c == NSDownArrowFunctionKey) next -= _stepValue;
    else if (c == NSHomeFunctionKey) next = _minValue;
    else if (c == NSEndFunctionKey) next = _maxValue;
    else if (c == NSDeleteCharacter || c == NSBackspaceCharacter) next = _defaultValue;
    else handled = false;

    if (handled) {
        _value = [self quantize:next];
        [self setNeedsDisplay:YES];
        if (_onChange) _onChange(_value);
    } else {
        [super keyDown:event];
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect b = self.bounds;

    // Header row: label + optional sublabel on left, tabular mono readout on right
    NSDictionary* lblAttrs = @{
        NSFontAttributeName: fonts::ui_regular(11.5),
        NSForegroundColorAttributeName: colors::ink_secondary(),
    };
    NSDictionary* subAttrs = @{
        NSFontAttributeName: fonts::ui_regular(11.0),
        NSForegroundColorAttributeName: colors::ink_muted(),
    };
    NSDictionary* valAttrs = @{
        NSFontAttributeName: fonts::mono_regular(11.0),
        NSForegroundColorAttributeName: colors::ink_primary(),
    };

    NSString* lbl = self.labelText ?: @"";
    [lbl drawAtPoint:NSMakePoint(0, 1) withAttributes:lblAttrs];
    if (self.sublabelText.length > 0) {
        NSSize lsz = [lbl sizeWithAttributes:lblAttrs];
        [self.sublabelText drawAtPoint:NSMakePoint(lsz.width + 6, 1) withAttributes:subAttrs];
    }

    std::string formatted;
    if (_formatter) {
        formatted = _formatter(_value);
    } else {
        char buf[32];
        std::snprintf(buf, sizeof(buf), "%.2f", _value);
        formatted = buf;
    }
    NSString* valStr = [NSString stringWithUTF8String:formatted.c_str()];
    NSSize vsz = [valStr sizeWithAttributes:valAttrs];
    [valStr drawAtPoint:NSMakePoint(b.size.width - vsz.width, 1) withAttributes:valAttrs];

    // Track geometry (friendly matte rounded track)
    CGFloat trackX = 7.0;
    CGFloat trackW = std::max<CGFloat>(10.0, b.size.width - 14.0);
    CGFloat trackY = 24.5;
    CGFloat trackH = 5.0;
    NSRect trackRect = NSMakeRect(trackX, trackY, trackW, trackH);

    [colors::rule() setFill];
    [[NSBezierPath bezierPathWithRoundedRect:trackRect xRadius:2.5 yRadius:2.5] fill];

    const double span = (_maxValue == _minValue) ? 1.0 : (_maxValue - _minValue);
    const double pct = std::clamp((_value - _minValue) / span, 0.0, 1.0);
    const CGFloat thumbX = trackX + static_cast<CGFloat>(pct) * trackW;

    if (self.bipolar) {
        const double zero_pct = std::clamp((0.0 - _minValue) / span, 0.0, 1.0);
        const CGFloat zeroX = trackX + static_cast<CGFloat>(zero_pct) * trackW;
        const CGFloat fx = std::min(zeroX, thumbX);
        const CGFloat fw = std::abs(thumbX - zeroX);
        NSColor* fillCol = [self colorForTone:(_value < 0.0 ? _negativeTone : _positiveTone)];
        [fillCol setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(fx, trackY, fw, trackH) xRadius:2.5 yRadius:2.5] fill];
        // Center tick
        [colors::border() setFill];
        NSRectFill(NSMakeRect(zeroX - 0.5, trackY - 2, 1.0, trackH + 4));
    } else {
        NSColor* fillCol = [self colorForTone:_positiveTone];
        [fillCol setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(trackX, trackY, thumbX - trackX, trackH)
                                         xRadius:2.5 yRadius:2.5] fill];
    }

    // Soft rounded thumb (14x14px circle, flat matte, zero glow)
    NSRect thumbRect = NSMakeRect(thumbX - 7.0, trackY - 4.5, 14.0, 14.0);
    NSColor* thumbFill = _dragging ? colors::amber() : colors::raised();
    NSColor* thumbBorder = _dragging ? colors::ink_primary() : colors::border_hi();
    [thumbFill setFill];
    [[NSBezierPath bezierPathWithOvalInRect:thumbRect] fill];
    [thumbBorder setStroke];
    NSBezierPath* tp = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(thumbRect, 0.75, 0.75)];
    tp.lineWidth = 1.5;
    [tp stroke];

    if (self.window.firstResponder == self) {
        draw_focus_ring(NSMakeRect(0, 16, b.size.width, 22), 6.0);
    }
}

@end
