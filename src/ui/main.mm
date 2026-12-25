#import <Cocoa/Cocoa.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include "../audio/audio_io.hpp"
#include "../audio/player.hpp"
#include "../dsp/types.hpp"
#include "../session/session.hpp"
#include "controls.hpp"
#include "export_sheet.hpp"
#include "meters_panel.hpp"
#include "module_rack.hpp"
#include "stem_mixer.hpp"
#include "theme.hpp"
#include "tonal_chart.hpp"
#include "transport_bar.hpp"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <memory>
#include <mutex>
#include <string>
#include <thread>

using namespace auramaster;
using namespace auramaster::ui;

@interface AMDropZoneView : NSView
@property(nonatomic, assign) BOOL isReferenceZone;
- (void)setDropCallback:(std::function<void(const std::string&)>)cb;
- (void)setClickCallback:(std::function<void()>)cb;
- (void)setLines:(NSString*)kicker title:(NSString*)title meta:(NSString*)meta;
@end

@implementation AMDropZoneView {
    NSString* _kicker;
    NSString* _title;
    NSString* _meta;
    BOOL _dragOver;
    BOOL _hovered;
    NSTrackingArea* _tracking;
    std::function<void(const std::string&)> _onDrop;
    std::function<void()> _onClick;
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    }
    return self;
}

- (BOOL)isFlipped { return YES; }
- (void)setDropCallback:(std::function<void(const std::string&)>)cb { _onDrop = std::move(cb); }
- (void)setClickCallback:(std::function<void()>)cb { _onClick = std::move(cb); }

- (void)setLines:(NSString*)kicker title:(NSString*)title meta:(NSString*)meta {
    _kicker = [kicker copy];
    _title = [title copy];
    _meta = [meta copy];
    [self setNeedsDisplay:YES];
}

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
    if (!self.isReferenceZone) [[NSCursor pointingHandCursor] set];
}

- (void)mouseEntered:(NSEvent*)event { (void)event; _hovered = YES; [self setNeedsDisplay:YES]; }
- (void)mouseExited:(NSEvent*)event { (void)event; _hovered = NO; [self setNeedsDisplay:YES]; }

- (void)mouseDown:(NSEvent*)event {
    (void)event;
    if (_onClick) _onClick();
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    (void)sender;
    _dragOver = YES;
    [self setNeedsDisplay:YES];
    return NSDragOperationCopy;
}

- (void)draggingExited:(id<NSDraggingInfo>)sender {
    (void)sender;
    _dragOver = NO;
    [self setNeedsDisplay:YES];
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    _dragOver = NO;
    [self setNeedsDisplay:YES];
    NSPasteboard* pb = [sender draggingPasteboard];
    NSURL* url = [NSURL URLFromPasteboard:pb];
    if (url && url.isFileURL && _onDrop) {
        _onDrop(url.path.UTF8String);
        return YES;
    }
    return NO;
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect b = self.bounds;
    NSColor* bg = _dragOver ? colors::raised() : ((!self.isReferenceZone && _hovered) ? colors::surface() : colors::canvas());
    [bg setFill];
    NSRectFill(b);

    if (_dragOver) {
        [colors::amber() setStroke];
        NSBezierPath* bp = [NSBezierPath bezierPathWithRect:NSInsetRect(b, 1.0, 1.0)];
        bp.lineWidth = 2.0;
        [bp stroke];
    }

    CGFloat rightReserve = self.isReferenceZone ? 248.0 : 88.0;
    CGFloat maxTextW = std::max<CGFloat>(100.0, b.size.width - rightReserve - 16.0);

    NSMutableParagraphStyle* trunc = [[NSMutableParagraphStyle alloc] init];
    trunc.lineBreakMode = NSLineBreakByTruncatingTail;

    [_kicker drawInRect:NSMakeRect(16, 8, maxTextW, 16) withAttributes:@{
        NSFontAttributeName: fonts::ui_regular(11.0),
        NSForegroundColorAttributeName: colors::ink_muted(),
        NSParagraphStyleAttributeName: trunc,
    }];
    [_title drawInRect:NSMakeRect(16, 25, maxTextW, 18) withAttributes:@{
        NSFontAttributeName: fonts::ui_medium(12.0),
        NSForegroundColorAttributeName: colors::ink_primary(),
        NSParagraphStyleAttributeName: trunc,
    }];
    if (_meta.length > 0) {
        [_meta drawInRect:NSMakeRect(16, 44, maxTextW, 16) withAttributes:@{
            NSFontAttributeName: fonts::mono_regular(10.5),
            NSForegroundColorAttributeName: colors::ink_muted(),
            NSParagraphStyleAttributeName: trunc,
        }];
    }
}

@end

// ---------- Main Workstation View ----------

@interface AMMainView : NSView
- (void)openTargetDialog;
- (void)openReferenceDialog;
- (void)openExportDialog;
- (BOOL)handleShortcutEvent:(NSEvent*)event;
@end

@implementation AMMainView {
    std::mutex _sessionMutex;
    session::Session _session;
    audio::ABPlayer _player;

    session::SessionSnapshot _snap;
    dsp::MasteringParams _editParams;
    std::map<std::string, dsp::StemStrip> _editStrips;
    BOOL _paramsDirty;
    BOOL _stemsWorkspace;
    audio::ABSource _activeSource;
    BOOL _gainMatch;
    std::string _busyLabel;
    std::string _errorMsg;

    // Top bar
    AMFlippedView* _topBar;
    AMStudioButton* _btnModeMaster;
    AMStudioButton* _btnModeStems;
    AMStudioButton* _btnAnalyze;
    AMStudioButton* _btnExport;

    // Track & Reference bar
    AMFlippedView* _trackBar;
    AMDropZoneView* _targetZone;
    AMStudioButton* _btnOpenTarget;
    AMDropZoneView* _refZone;
    NSPopUpButton* _presetPopup;
    AMStudioButton* _btnOpenRef;

    // Status & Error strips
    AMFlippedView* _statusStrip;
    AMFlippedView* _errorStrip;
    AMStudioButton* _btnDismissErr;

    // Workspace panels
    AMTonalBalanceChart* _chart;
    AMModuleRack* _rack;
    AMStemMixer* _stemMixer;
    AMMetersPanel* _meters;
    AMTransportBar* _transport;

    NSTimer* _meterTimer;
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _activeSource = audio::ABSource::Target;
        _gainMatch = YES;
        _snap = _session.snapshot();
        _editParams = _snap.params;
        _editStrips = _snap.stem_strips;

        __weak AMMainView* weakSelf = self;

        // Top Bar
        _topBar = [[AMFlippedView alloc] initWithFrame:NSZeroRect];
        _topBar.bgColor = colors::surface();
        _topBar.drawBottomRule = YES;
        _topBar.labelText = @"AuraMaster";
        _topBar.labelFont = fonts::ui_semibold(14.0);
        _topBar.labelColor = colors::ink_primary();
        _topBar.labelOrigin = NSMakePoint(80, 15);
        [self addSubview:_topBar];

        _btnModeMaster = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnModeMaster.titleText = @"Mastering";
        _btnModeMaster.style = AMButtonStyle::ToggleActive;
        _btnModeMaster.selected = YES;
        [_btnModeMaster setActionCallback:[weakSelf]() {
            if (auto s = weakSelf) { s->_stemsWorkspace = NO; [s refreshUI]; }
        }];
        [_topBar addSubview:_btnModeMaster];

        _btnModeStems = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnModeStems.titleText = @"Stem Mixer";
        _btnModeStems.style = AMButtonStyle::Ghost;
        [_btnModeStems setActionCallback:[weakSelf]() {
            if (auto s = weakSelf) { s->_stemsWorkspace = YES; [s refreshUI]; }
        }];
        [_topBar addSubview:_btnModeStems];

        _btnAnalyze = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnAnalyze.titleText = @"Analyze & Master";
        _btnAnalyze.style = AMButtonStyle::PrimaryAmber;
        [_btnAnalyze setActionCallback:[weakSelf]() { if (auto s = weakSelf) [s runAssistant]; }];
        [_topBar addSubview:_btnAnalyze];

        _btnExport = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnExport.titleText = @"Export Audio";
        _btnExport.style = AMButtonStyle::Secondary;
        [_btnExport setActionCallback:[weakSelf]() { if (auto s = weakSelf) [s openExportDialog]; }];
        [_topBar addSubview:_btnExport];

        // Track & Reference Bar
        _trackBar = [[AMFlippedView alloc] initWithFrame:NSZeroRect];
        _trackBar.bgColor = colors::canvas();
        _trackBar.drawBottomRule = YES;
        _trackBar.drawCenterVertRule = YES;
        [self addSubview:_trackBar];

        _targetZone = [[AMDropZoneView alloc] initWithFrame:NSZeroRect];
        _targetZone.isReferenceZone = NO;
        [_targetZone setClickCallback:[weakSelf]() { if (auto s = weakSelf) [s openTargetDialog]; }];
        [_targetZone setDropCallback:[weakSelf](const std::string& p) { if (auto s = weakSelf) [s loadFile:p role:"target"]; }];
        [_trackBar addSubview:_targetZone];

        _btnOpenTarget = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnOpenTarget.titleText = @"Open";
        _btnOpenTarget.style = AMButtonStyle::Secondary;
        [_btnOpenTarget setActionCallback:[weakSelf]() { if (auto s = weakSelf) [s openTargetDialog]; }];
        [_targetZone addSubview:_btnOpenTarget];

        _refZone = [[AMDropZoneView alloc] initWithFrame:NSZeroRect];
        _refZone.isReferenceZone = YES;
        [_refZone setDropCallback:[weakSelf](const std::string& p) { if (auto s = weakSelf) [s loadFile:p role:"reference"]; }];
        [_trackBar addSubview:_refZone];

        _presetPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        _presetPopup.font = fonts::ui_regular(11.5);
        [_presetPopup addItemWithTitle:@"Custom File"];
        for (const auto& p : _session.presets()) {
            [_presetPopup addItemWithTitle:[NSString stringWithUTF8String:p.name.c_str()]];
        }
        [_presetPopup selectItemAtIndex:1];
        _presetPopup.target = self;
        _presetPopup.action = @selector(onPresetChanged:);
        [_refZone addSubview:_presetPopup];

        _btnOpenRef = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnOpenRef.titleText = @"Load File";
        _btnOpenRef.style = AMButtonStyle::Secondary;
        [_btnOpenRef setActionCallback:[weakSelf]() { if (auto s = weakSelf) [s openReferenceDialog]; }];
        [_refZone addSubview:_btnOpenRef];

        // Status & Error strips
        _statusStrip = [[AMFlippedView alloc] initWithFrame:NSZeroRect];
        _statusStrip.bgColor = colors::surface();
        _statusStrip.drawBottomRule = YES;
        _statusStrip.labelFont = fonts::ui_regular(11.5);
        _statusStrip.labelColor = colors::amber();
        _statusStrip.labelOrigin = NSMakePoint(16, 5);
        _statusStrip.hidden = YES;
        [self addSubview:_statusStrip];

        _errorStrip = [[AMFlippedView alloc] initWithFrame:NSZeroRect];
        _errorStrip.bgColor = colors::clip_bg();
        _errorStrip.drawBottomRule = YES;
        _errorStrip.labelFont = fonts::ui_regular(11.5);
        _errorStrip.labelColor = colors::clip_ink();
        _errorStrip.labelOrigin = NSMakePoint(16, 8);
        _errorStrip.hidden = YES;
        [self addSubview:_errorStrip];

        _btnDismissErr = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnDismissErr.titleText = @"Dismiss";
        _btnDismissErr.style = AMButtonStyle::DangerActive;
        [_btnDismissErr setActionCallback:[weakSelf]() {
            if (auto s = weakSelf) { s->_errorMsg.clear(); [s refreshUI]; }
        }];
        [_errorStrip addSubview:_btnDismissErr];

        // Main panels
        _chart = [[AMTonalBalanceChart alloc] initWithFrame:NSZeroRect];
        [_chart setTrimChangeCallback:[weakSelf](int idx, double db) {
            if (auto s = weakSelf) {
                if (idx == 0) s->_editParams.match_eq.low_trim_db = db;
                else if (idx == 1) s->_editParams.match_eq.low_mid_trim_db = db;
                else if (idx == 2) s->_editParams.match_eq.high_mid_trim_db = db;
                else s->_editParams.match_eq.high_trim_db = db;
                s->_paramsDirty = YES;
                [s refreshUI];
            }
        }];
        [self addSubview:_chart];

        _rack = [[AMModuleRack alloc] initWithFrame:NSZeroRect];
        [_rack setChangeCallback:[weakSelf](const dsp::MasteringParams& next) {
            if (auto s = weakSelf) {
                s->_editParams = next;
                s->_paramsDirty = YES;
                [s refreshUI];
            }
        }];
        [_rack setApplyCallback:[weakSelf](const dsp::MasteringParams& next) {
            if (auto s = weakSelf) [s applyMasteringParams:next];
        }];
        [_rack setResetCallback:[weakSelf]() {
            if (auto s = weakSelf; s && s->_snap.assistant_baseline) {
                s->_editParams = *s->_snap.assistant_baseline;
                [s applyMasteringParams:s->_editParams];
            }
        }];
        [self addSubview:_rack];

        _stemMixer = [[AMStemMixer alloc] initWithFrame:NSZeroRect];
        [_stemMixer setLoadStemCallback:[weakSelf](const std::string& key) {
            if (auto s = weakSelf) [s openStemDialog:key];
        }];
        [_stemMixer setSplitCallback:[weakSelf]() { if (auto s = weakSelf) [s runSplitStems]; }];
        [_stemMixer setAutoBalanceCallback:[weakSelf]() { if (auto s = weakSelf) [s runAutoBalance]; }];
        [_stemMixer setStripChangeCallback:[weakSelf](const std::string& key, const dsp::StemStrip& st) {
            if (auto s = weakSelf) s->_editStrips[key] = st;
        }];
        [_stemMixer setApplyMixCallback:[weakSelf]() { if (auto s = weakSelf) [s runApplyStemMix]; }];
        [self addSubview:_stemMixer];

        _meters = [[AMMetersPanel alloc] initWithFrame:NSZeroRect];
        [_meters setExportCallback:[weakSelf]() { if (auto s = weakSelf) [s openExportDialog]; }];
        [self addSubview:_meters];

        _transport = [[AMTransportBar alloc] initWithFrame:NSZeroRect];
        [_transport setPlayToggleCallback:[weakSelf]() { if (auto s = weakSelf) [s togglePlay]; }];
        [_transport setRestartCallback:[weakSelf]() {
            if (auto s = weakSelf) { s->_player.seek(0.0); [s updateTransportLive]; }
        }];
        [_transport setSeekCallback:[weakSelf](double sec) {
            if (auto s = weakSelf) { s->_player.seek(sec); [s updateTransportLive]; }
        }];
        [_transport setLoopCallback:[weakSelf](BOOL en, double ls, double le) {
            if (auto s = weakSelf) s->_player.set_loop(en, ls, le);
        }];
        [_transport setSourceCallback:[weakSelf](audio::ABSource src) {
            if (auto s = weakSelf) [s switchSource:src];
        }];
        [_transport setGainMatchCallback:[weakSelf]() {
            if (auto s = weakSelf) {
                s->_gainMatch = !s->_gainMatch;
                s->_player.set_gain_match(s->_gainMatch);
                [s refreshUI];
            }
        }];
        [_transport setVolumeCallback:[weakSelf](double v) {
            if (auto s = weakSelf) s->_player.set_volume(v);
        }];
        [self addSubview:_transport];

        _meterTimer = [NSTimer scheduledTimerWithTimeInterval:(1.0 / 30.0)
                                                       target:self
                                                     selector:@selector(onMeterTick:)
                                                     userInfo:nil
                                                      repeats:YES];
        [self refreshUI];
    }
    return self;
}

- (void)dealloc {
    [_meterTimer invalidate];
    _player.pause();
}

- (BOOL)isFlipped { return YES; }

- (void)onMeterTick:(NSTimer*)timer {
    (void)timer;
    if (_player.is_playing()) {
        [_meters updateLiveMeters:_player.live_meters() playing:YES];
        [self updateTransportLive];
    } else {
        [_meters updateLiveMeters:audio::LiveMeterSnapshot{} playing:NO];
    }
}

- (void)updateTransportLive {
    std::vector<double> wf;
    if (_activeSource == audio::ABSource::Master && _snap.master_analysis) wf = _snap.master_analysis->waveform;
    else if (_activeSource == audio::ABSource::Reference && _snap.has_ref_audio) wf = _snap.ref_analysis.waveform;
    else if (_snap.target_analysis) wf = _snap.target_analysis->waveform;

    double dur = _player.duration_sec();
    if (dur <= 0.0 && _snap.master_analysis && _snap.master_analysis->duration_sec) dur = *_snap.master_analysis->duration_sec;
    else if (dur <= 0.0 && _snap.target_analysis && _snap.target_analysis->duration_sec) dur = *_snap.target_analysis->duration_sec;

    [_transport updateWaveform:wf
                   durationSec:dur
                  activeSource:_activeSource
                     hasMaster:_snap.master_analysis.has_value()
                     hasTarget:_snap.target_analysis.has_value()
                  hasReference:_snap.has_ref_audio
                     gainMatch:_gainMatch
                       abGains:_snap.ab_gains
                       playing:_player.is_playing()
                   currentTime:_player.current_time_sec()];
}

- (void)togglePlay {
    if (!_snap.target_analysis && !_snap.master_analysis) return;
    if (_player.is_playing()) {
        _player.pause();
    } else {
        _player.play();
    }
    [self updateTransportLive];
}

- (void)switchSource:(audio::ABSource)src {
    if (src == audio::ABSource::Master && !_snap.master_analysis) return;
    if (src == audio::ABSource::Target && !_snap.target_analysis) return;
    if (src == audio::ABSource::Reference && !_snap.has_ref_audio) return;
    _activeSource = src;
    _player.set_active_source(src);
    [self updateTransportLive];
}

- (BOOL)handleShortcutEvent:(NSEvent*)event {
    if (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption)) {
        return NO;
    }
    NSString* ch = event.charactersIgnoringModifiers;
    if ([ch isEqualToString:@" "]) {
        [self togglePlay];
        return YES;
    } else if ([ch isEqualToString:@"1"] && _snap.master_analysis) {
        [self switchSource:audio::ABSource::Master];
        return YES;
    } else if ([ch isEqualToString:@"2"] && _snap.target_analysis) {
        [self switchSource:audio::ABSource::Target];
        return YES;
    } else if ([ch isEqualToString:@"3"] && _snap.has_ref_audio) {
        [self switchSource:audio::ABSource::Reference];
        return YES;
    }
    return NO;
}

- (void)runAsyncTask:(const std::string&)label
                work:(std::function<void()>)work
             onDone:(std::function<void()>)onDone {
    _errorMsg.clear();
    _busyLabel = label;
    [self refreshUI];

    __weak AMMainView* weakSelf = self;
    std::thread([weakSelf, work = std::move(work), onDone = std::move(onDone)]() {
        std::string err;
        try {
            work();
        } catch (const std::exception& e) {
            err = e.what();
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            AMMainView* s = weakSelf;
            if (!s) return;
            s->_busyLabel.clear();
            if (!err.empty()) {
                s->_errorMsg = err;
            } else {
                {
                    std::lock_guard<std::mutex> lock(s->_sessionMutex);
                    s->_snap = s->_session.snapshot();
                }
                s->_player.set_buffer(audio::ABSource::Target, s->_snap.target_audio);
                s->_player.set_buffer(audio::ABSource::Reference, s->_snap.ref_audio);
                s->_player.set_buffer(audio::ABSource::Master, s->_snap.master_audio);
                s->_player.set_ab_gains(s->_snap.ab_gains);
                s->_player.set_gain_match(s->_gainMatch);
                if (onDone) onDone();
            }
            [s refreshUI];
        });
    }).detach();
}

- (std::string)pickAudioFile:(NSString*)title {
    NSOpenPanel* panel = [NSOpenPanel openPanel];
    panel.title = title;
    panel.canChooseFiles = YES;
    panel.canChooseDirectories = NO;
    panel.allowsMultipleSelection = NO;
    panel.allowedContentTypes = @[UTTypeAudio, UTTypeMPEG4Audio];
    if ([panel runModal] == NSModalResponseOK && panel.URL) {
        return panel.URL.path.UTF8String;
    }
    return {};
}

- (void)openTargetDialog {
    std::string path = [self pickAudioFile:@"Select Your Track"];
    if (!path.empty()) [self loadFile:path role:"target"];
}

- (void)openReferenceDialog {
    std::string path = [self pickAudioFile:@"Select Reference Track"];
    if (!path.empty()) [self loadFile:path role:"reference"];
}

- (void)openStemDialog:(const std::string&)stemKey {
    std::string path = [self pickAudioFile:[NSString stringWithFormat:@"Select %s stem", stemKey.c_str()]];
    if (!path.empty()) [self loadFile:path role:("stem_" + stemKey)];
}

- (void)loadFile:(const std::string&)path role:(const std::string&)role {
    std::string label = (role == "target") ? "Analyzing track..." : (role == "reference" ? "Analyzing reference..." : "Loading stem...");
    __weak AMMainView* weakSelf = self;
    [self runAsyncTask:label work:[self, path, role]() {
        std::lock_guard<std::mutex> lock(self->_sessionMutex);
        if (role == "target") self->_session.load_target(path);
        else if (role == "reference") self->_session.load_reference(path);
        else if (role.rfind("stem_", 0) == 0) self->_session.load_stem(role.substr(5), path);
    } onDone:[weakSelf, role]() {
        AMMainView* s = weakSelf;
        if (!s) return;
        if (role == "target") {
            s->_player.clear_buffer(audio::ABSource::Master);
            [s switchSource:audio::ABSource::Target];
        } else if (role == "reference") {
            [s->_presetPopup selectItemAtIndex:0];
        } else {
            s->_editStrips = s->_snap.stem_strips;
        }
    }];
}

- (void)onPresetChanged:(NSPopUpButton*)sender {
    NSInteger idx = sender.indexOfSelectedItem;
    if (idx <= 0) return;
    const auto presets = _session.presets();
    if (static_cast<size_t>(idx - 1) >= presets.size()) return;
    std::string pid = presets[static_cast<size_t>(idx - 1)].id;
    {
        std::lock_guard<std::mutex> lock(_sessionMutex);
        _session.select_preset(pid);
        _snap = _session.snapshot();
    }
    _player.clear_buffer(audio::ABSource::Reference);
    if (_activeSource == audio::ABSource::Reference) {
        [self switchSource:_snap.master_analysis ? audio::ABSource::Master : audio::ABSource::Target];
    }
    [self refreshUI];
}

- (void)runAssistant {
    if (!_snap.target_analysis || !_busyLabel.empty()) return;
    __weak AMMainView* weakSelf = self;
    [self runAsyncTask:"Running mastering analysis..." work:[self]() {
        std::lock_guard<std::mutex> lock(self->_sessionMutex);
        self->_session.run_assistant();
    } onDone:[weakSelf]() {
        if (auto s = weakSelf) {
            s->_editParams = s->_snap.params;
            s->_paramsDirty = NO;
            [s switchSource:audio::ABSource::Master];
        }
    }];
}

- (void)applyMasteringParams:(const dsp::MasteringParams&)params {
    if (!_snap.target_analysis || !_busyLabel.empty()) return;
    __weak AMMainView* weakSelf = self;
    [self runAsyncTask:"Rendering master..." work:[self, params]() {
        std::lock_guard<std::mutex> lock(self->_sessionMutex);
        self->_session.process_master(params);
    } onDone:[weakSelf]() {
        if (auto s = weakSelf) {
            s->_editParams = s->_snap.params;
            s->_paramsDirty = NO;
            [s switchSource:audio::ABSource::Master];
        }
    }];
}

- (void)runSplitStems {
    if (!_snap.target_analysis || !_busyLabel.empty()) return;
    __weak AMMainView* weakSelf = self;
    [self runAsyncTask:"Separating stems..." work:[self]() {
        std::lock_guard<std::mutex> lock(self->_sessionMutex);
        self->_session.split_stems();
    } onDone:[weakSelf]() {
        if (auto s = weakSelf) s->_editStrips = s->_snap.stem_strips;
    }];
}

- (void)runAutoBalance {
    if (_snap.stem_names.empty() || !_busyLabel.empty()) return;
    __weak AMMainView* weakSelf = self;
    [self runAsyncTask:"Balancing stems against reference..." work:[self]() {
        std::lock_guard<std::mutex> lock(self->_sessionMutex);
        self->_session.auto_balance_stems();
    } onDone:[weakSelf]() {
        if (auto s = weakSelf) s->_editStrips = s->_snap.stem_strips;
    }];
}

- (void)runApplyStemMix {
    if (_snap.stem_names.empty() || !_busyLabel.empty()) return;
    auto strips = _editStrips;
    auto params = _editParams;
    __weak AMMainView* weakSelf = self;
    [self runAsyncTask:"Summing stems and mastering..." work:[self, strips, params]() {
        std::lock_guard<std::mutex> lock(self->_sessionMutex);
        self->_session.render_stem_mix(strips, true, params);
    } onDone:[weakSelf]() {
        if (auto s = weakSelf) {
            s->_editParams = s->_snap.params;
            s->_paramsDirty = NO;
            [s switchSource:audio::ABSource::Master];
        }
    }];
}

- (void)openExportDialog {
    const auto activeAn = _snap.master_analysis ? _snap.master_analysis : _snap.target_analysis;
    if (!activeAn) return;
    std::string sourceLabel = _snap.master_analysis
        ? "Mastered Output"
        : (_snap.stem_mode ? "Stem Mix" : "Original Track");
    present_export_sheet(self.window,
                         _snap.target_name,
                         sourceLabel,
                         activeAn,
                         audio::afconvert_available(),
                         [self](const std::string& path, const audio::ExportOptions& opts) {
                             std::lock_guard<std::mutex> lock(self->_sessionMutex);
                             return self->_session.export_active_audio(path, opts);
                         });
}

- (void)refreshUI {
    BOOL busy = !_busyLabel.empty();
    _btnModeMaster.selected = !_stemsWorkspace;
    _btnModeMaster.style = !_stemsWorkspace ? AMButtonStyle::ToggleActive : AMButtonStyle::Ghost;
    _btnModeStems.selected = _stemsWorkspace;
    _btnModeStems.style = _stemsWorkspace ? AMButtonStyle::ToggleActive : AMButtonStyle::Ghost;
    _btnAnalyze.enabled = _snap.target_analysis.has_value() && !busy;
    _btnAnalyze.titleText = busy ? [NSString stringWithUTF8String:_busyLabel.c_str()] : @"Analyze & Master";
    _btnExport.enabled = (_snap.master_analysis.has_value() || _snap.target_analysis.has_value()) && !busy;

    // Track zone text
    NSString* tTitle = _snap.target_name.empty()
        ? @"Drop your song here or click Open"
        : [NSString stringWithUTF8String:_snap.target_name.c_str()];
    NSString* tMeta = @"Supports WAV, FLAC, MP3, M4A, AIFF, CAF";
    if (_snap.target_analysis) {
        char buf[128];
        std::snprintf(buf, sizeof(buf), "%.1f LUFS  |  Peak %.1f dBTP  |  %.1f kHz",
                      _snap.target_analysis->integrated_lufs,
                      _snap.target_analysis->true_peak_dbtp.value_or(0.0),
                      static_cast<double>(_snap.target_analysis->sample_rate.value_or(44100)) / 1000.0);
        tMeta = [NSString stringWithUTF8String:buf];
    }
    [_targetZone setLines:@"Your Song" title:tTitle meta:tMeta];

    // Reference zone text
    NSString* rTitle = _snap.ref_name.empty()
        ? @"Pick a genre style or drop a reference song"
        : [NSString stringWithUTF8String:_snap.ref_name.c_str()];
    char rbuf[128];
    std::snprintf(rbuf, sizeof(rbuf), "Target %.1f LUFS  |  Crest %.1f dB  |  Width %d%%",
                  _snap.ref_analysis.integrated_lufs,
                  _snap.ref_analysis.crest_factor_db,
                  static_cast<int>(std::round(_snap.ref_analysis.stereo_width * 100.0)));
    [_refZone setLines:@"Reference Style / Track" title:rTitle meta:[NSString stringWithUTF8String:rbuf]];

    _statusStrip.hidden = _busyLabel.empty();
    _statusStrip.labelText = [NSString stringWithUTF8String:_busyLabel.c_str()];
    [_statusStrip setNeedsDisplay:YES];
    _errorStrip.hidden = _errorMsg.empty();
    _errorStrip.labelText = [NSString stringWithUTF8String:_errorMsg.c_str()];
    [_errorStrip setNeedsDisplay:YES];

    std::optional<dsp::TrackAnalysis> refOpt = _snap.ref_analysis;
    [_chart updateTarget:_snap.target_analysis
               reference:refOpt
                  master:_snap.master_analysis
                  params:_editParams
                refLabel:_snap.ref_name];

    _rack.hidden = _stemsWorkspace;
    _stemMixer.hidden = !_stemsWorkspace;

    [_rack updateParams:_editParams
              canRender:_snap.target_analysis.has_value()
           isProcessing:busy
   hasAssistantBaseline:_snap.assistant_baseline.has_value()
                  dirty:_paramsDirty
                refLufs:_snap.ref_analysis.integrated_lufs];

    [_stemMixer updateStemNames:_snap.stem_names
                         strips:_editStrips
                 hasTargetTrack:_snap.target_analysis.has_value()
                          notes:_snap.stem_notes
                           busy:busy];

    [_meters updateTarget:_snap.target_analysis
                reference:refOpt
                   master:_snap.master_analysis
                 insights:_snap.insights
                 refLabel:_snap.ref_name];

    [self updateTransportLive];
    [self layout];
    [self setNeedsDisplay:YES];
}

- (void)layout {
    [super layout];
    NSRect b = self.bounds;
    CGFloat w = b.size.width;
    CGFloat h = b.size.height;

    constexpr CGFloat kTopH = 48.0;
    constexpr CGFloat kTrackH = 70.0;
    constexpr CGFloat kTransportH = 96.0;
    CGFloat statusH = _busyLabel.empty() ? 0.0 : 28.0;
    CGFloat errorH  = _errorMsg.empty() ? 0.0 : 34.0;

    _topBar.frame = NSMakeRect(0, 0, w, kTopH);
    _btnModeMaster.frame = NSMakeRect(178, 9, 86, 30);
    _btnModeStems.frame  = NSMakeRect(270, 9, 92, 30);

    CGFloat exportW = 104.0;
    CGFloat analyzeW = _busyLabel.empty() ? 138.0 : 192.0;
    _btnExport.frame  = NSMakeRect(w - 16 - exportW, 9, exportW, 30);
    _btnAnalyze.frame = NSMakeRect(w - 16 - exportW - 8 - analyzeW, 9, analyzeW, 30);

    // Track & Ref bar
    _trackBar.frame = NSMakeRect(0, kTopH, w, kTrackH);
    CGFloat halfW = std::floor(w * 0.5);
    _targetZone.frame = NSMakeRect(0, 0, halfW, kTrackH - 1);
    _btnOpenTarget.frame = NSMakeRect(halfW - 80, 20, 64, 30);

    _refZone.frame = NSMakeRect(halfW + 1, 0, w - halfW - 1, kTrackH - 1);
    CGFloat rw = _refZone.bounds.size.width;
    _btnOpenRef.frame = NSMakeRect(rw - 90, 20, 74, 30);
    _presetPopup.frame = NSMakeRect(rw - 90 - 158, 22, 150, 26);

    CGFloat curY = kTopH + kTrackH;
    if (statusH > 0) {
        _statusStrip.frame = NSMakeRect(0, curY, w, statusH);
        curY += statusH;
    }
    if (errorH > 0) {
        _errorStrip.frame = NSMakeRect(0, curY, w, errorH);
        _btnDismissErr.frame = NSMakeRect(w - 86, 4, 70, 24);
        curY += errorH;
    }

    // Main Workspace
    CGFloat mainH = std::max<CGFloat>(240.0, h - curY - kTransportH);
    CGFloat metersW = std::clamp<CGFloat>(std::floor(w * 0.27), 270.0, 330.0);
    CGFloat leftW = std::max<CGFloat>(400.0, w - metersW);
    CGFloat chartH = std::clamp<CGFloat>(std::floor(mainH * 0.44), 210.0, 265.0);

    _chart.frame     = NSMakeRect(0, curY, leftW, chartH);
    _rack.frame      = NSMakeRect(0, curY + chartH, leftW, mainH - chartH);
    _stemMixer.frame = NSMakeRect(0, curY + chartH, leftW, mainH - chartH);
    _meters.frame    = NSMakeRect(leftW, curY, metersW, mainH);

    // Bottom transport
    _transport.frame = NSMakeRect(0, h - kTransportH, w, kTransportH);
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    [colors::canvas() setFill];
    NSRectFill(self.bounds);
}

@end

// ---------- NSWindow & NSApplication Delegate ----------

@interface AMWindow : NSWindow
@property(nonatomic, weak) AMMainView* mainView;
@end

@implementation AMWindow
- (void)sendEvent:(NSEvent*)event {
    if (event.type == NSEventTypeKeyDown && self.mainView && !self.attachedSheet) {
        if ([self.mainView handleShortcutEvent:event]) return;
    }
    [super sendEvent:event];
}
@end

@interface AMAppDelegate : NSObject <NSApplicationDelegate>
@property(nonatomic, strong) AMWindow* window;
@property(nonatomic, strong) AMMainView* mainView;
@end

@implementation AMAppDelegate

- (void)applicationDidFinishLaunching:(NSNotification*)notification {
    (void)notification;
    NSRect frame = NSMakeRect(0, 0, 1340, 860);
    NSWindowStyleMask mask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                             NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable |
                             NSWindowStyleMaskFullSizeContentView;
    self.window = [[AMWindow alloc] initWithContentRect:frame
                                              styleMask:mask
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
    self.window.title = @"AuraMaster";
    self.window.titleVisibility = NSWindowTitleHidden;
    self.window.titlebarAppearsTransparent = YES;
    self.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    self.window.backgroundColor = colors::canvas();
    self.window.minSize = NSMakeSize(1020, 680);

    self.mainView = [[AMMainView alloc] initWithFrame:frame];
    self.window.contentView = self.mainView;
    self.window.mainView = self.mainView;

    [self buildMenuBar];
    [self.window center];
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (void)buildMenuBar {
    NSMenu* menubar = [[NSMenu alloc] init];

    NSMenuItem* appItem = [[NSMenuItem alloc] init];
    [menubar addItem:appItem];
    NSMenu* appMenu = [[NSMenu alloc] init];
    [appMenu addItemWithTitle:@"Quit AuraMaster" action:@selector(terminate:) keyEquivalent:@"q"];
    appItem.submenu = appMenu;

    NSMenuItem* fileItem = [[NSMenuItem alloc] init];
    [menubar addItem:fileItem];
    NSMenu* fileMenu = [[NSMenu alloc] initWithTitle:@"File"];
    [fileMenu addItemWithTitle:@"Open Your Track..." action:@selector(menuOpenTarget:) keyEquivalent:@"o"];
    NSMenuItem* refItem = [fileMenu addItemWithTitle:@"Open Reference Track..." action:@selector(menuOpenRef:) keyEquivalent:@"O"];
    refItem.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    [fileMenu addItem:[NSMenuItem separatorItem]];
    [fileMenu addItemWithTitle:@"Export Master..." action:@selector(menuExport:) keyEquivalent:@"e"];
    fileItem.submenu = fileMenu;

    NSApp.mainMenu = menubar;
}

- (void)menuOpenTarget:(id)sender { (void)sender; [self.mainView openTargetDialog]; }
- (void)menuOpenRef:(id)sender { (void)sender; [self.mainView openReferenceDialog]; }
- (void)menuExport:(id)sender { (void)sender; [self.mainView openExportDialog]; }

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication*)sender {
    (void)sender;
    return YES;
}

@end

int main(int argc, const char* argv[]) {
    (void)argc; (void)argv;
    @autoreleasepool {
        NSApplication* app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        AMAppDelegate* delegate = [[AMAppDelegate alloc] init];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
