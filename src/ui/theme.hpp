#pragma once

#import <Cocoa/Cocoa.h>

namespace auramaster::ui {

inline NSColor* hex_color(uint32_t rgb, CGFloat alpha = 1.0) {
    return [NSColor colorWithSRGBRed:((rgb >> 16) & 0xFF) / 255.0
                               green:((rgb >> 8) & 0xFF) / 255.0
                                blue:(rgb & 0xFF) / 255.0
                               alpha:alpha];
}

namespace colors {
// Soft Matte Purple Studio palette (WCAG AA verified, zero glow, zero gradients)
inline NSColor* canvas()       { return hex_color(0x181622); }
inline NSColor* surface()      { return hex_color(0x201D2D); }
inline NSColor* raised()       { return hex_color(0x2B273C); }
inline NSColor* raised_hover() { return hex_color(0x35304A); }
inline NSColor* plot()         { return hex_color(0x13111B); }
inline NSColor* rule()         { return hex_color(0x332E47); }
inline NSColor* border()       { return hex_color(0x7E779A); }
inline NSColor* border_hi()    { return hex_color(0xA49DC2); }

inline NSColor* ink_primary()   { return hex_color(0xF2EFFA); }
inline NSColor* ink_secondary() { return hex_color(0xC5BED9); }
inline NSColor* ink_muted()     { return hex_color(0xA9A1C7); }

// Primary accent: Soft Matte Lavender (replaces amber across accent slots)
inline NSColor* amber()         { return hex_color(0xB8A2E3); }
inline NSColor* amber_hover()   { return hex_color(0xC9B6EE); }
// Secondary curve tone: Soft Matte Sage-Teal (distinct from lavender Master trace)
inline NSColor* steel()         { return hex_color(0x86CCC7); }
inline NSColor* eq_line()       { return hex_color(0xDFD9EE, 0.78); }

// Functional clip / error coral-rose
inline NSColor* clip_red()      { return hex_color(0xF28482); }
inline NSColor* clip_bg()       { return hex_color(0x3E1D24); }
inline NSColor* clip_ink()      { return hex_color(0xFFE3E3); }

// Dimmed unplayed waveform tones
inline NSColor* wave_master_dim() { return hex_color(0x4C4166); }
inline NSColor* wave_ref_dim()    { return hex_color(0x304D4D); }
inline NSColor* wave_orig_dim()   { return hex_color(0x474259); }

// Subtle plot grid lines
inline NSColor* grid_zero()  { return hex_color(0x564E73); }
inline NSColor* grid_major() { return hex_color(0x272336); }
inline NSColor* grid_minor() { return hex_color(0x211E2E); }
} // namespace colors

namespace fonts {
inline NSFont* ui_regular(CGFloat sz = 12.0)  { return [NSFont systemFontOfSize:sz weight:NSFontWeightRegular]; }
inline NSFont* ui_medium(CGFloat sz = 12.0)   { return [NSFont systemFontOfSize:sz weight:NSFontWeightMedium]; }
inline NSFont* ui_semibold(CGFloat sz = 12.0) { return [NSFont systemFontOfSize:sz weight:NSFontWeightSemibold]; }
inline NSFont* mono_regular(CGFloat sz = 11.0) {
    return [NSFont monospacedSystemFontOfSize:sz weight:NSFontWeightRegular];
}
inline NSFont* mono_semibold(CGFloat sz = 11.0) {
    return [NSFont monospacedSystemFontOfSize:sz weight:NSFontWeightSemibold];
}
} // namespace fonts

inline void draw_focus_ring(NSRect rect, CGFloat radius) {
    NSBezierPath* p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(rect, 1.0, 1.0)
                                                      xRadius:radius
                                                      yRadius:radius];
    p.lineWidth = 1.8;
    [colors::amber() setStroke];
    [p stroke];
}

} // namespace auramaster::ui
