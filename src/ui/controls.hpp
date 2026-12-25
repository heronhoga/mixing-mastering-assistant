#pragma once

#import <Cocoa/Cocoa.h>
#include <functional>
#include <string>

@interface AMFlippedView : NSView
@property(nonatomic, strong) NSColor* bgColor;
@property(nonatomic, assign) BOOL drawBottomRule;
@property(nonatomic, assign) BOOL drawTopRule;
@property(nonatomic, assign) BOOL drawLeftRule;
@property(nonatomic, assign) BOOL drawRightRule;
@property(nonatomic, assign) BOOL drawCenterVertRule;
@property(nonatomic, copy) NSString* labelText;
@property(nonatomic, strong) NSColor* labelColor;
@property(nonatomic, strong) NSFont* labelFont;
@property(nonatomic, assign) NSPoint labelOrigin;
@end

enum class AMButtonStyle {
    Secondary,
    PrimaryAmber,
    Ghost,
    SteelOutline,
    Tab,
    DangerActive,
    ToggleActive,
};

@interface AMStudioButton : NSView
@property(nonatomic, copy) NSString* titleText;
@property(nonatomic, assign) AMButtonStyle style;
@property(nonatomic, assign) BOOL enabled;
@property(nonatomic, assign) BOOL selected;
@property(nonatomic, assign) BOOL struckThrough;
@property(nonatomic, strong) NSColor* swatchColor;
@property(nonatomic, assign) BOOL swatchDashed;
@property(nonatomic, assign) CGFloat cornerRadius;
- (void)setActionCallback:(std::function<void()>)cb;
@end

enum class AMSliderTone {
    Amber,
    Neutral,
    Steel,
};

@interface AMStudioSlider : NSView
@property(nonatomic, copy) NSString* labelText;
@property(nonatomic, copy) NSString* sublabelText;
@property(nonatomic, assign) double value;
@property(nonatomic, assign) double minValue;
@property(nonatomic, assign) double maxValue;
@property(nonatomic, assign) double stepValue;
@property(nonatomic, assign) double defaultValue;
@property(nonatomic, assign) BOOL bipolar;
@property(nonatomic, assign) AMSliderTone positiveTone;
@property(nonatomic, assign) AMSliderTone negativeTone;
- (void)setFormatter:(std::function<std::string(double)>)fmt;
- (void)setChangeCallback:(std::function<void(double)>)cb;
@end
