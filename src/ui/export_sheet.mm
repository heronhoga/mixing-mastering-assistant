#include "export_sheet.hpp"
#include "controls.hpp"
#include "theme.hpp"

#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include <algorithm>
#include <array>
#include <cstdio>
#include <filesystem>
#include <thread>

using namespace auramaster;
using namespace auramaster::ui;

namespace {

struct FormatMeta {
    audio::ExportFormat fmt;
    const char* title;
    const char* ext;
    const char* desc;
    bool needs_afconvert;
};

constexpr std::array<FormatMeta, 6> kFormats = {{
    {audio::ExportFormat::Wav,  "WAV",  "wav",  "Uncompressed RIFF WAVE for mastering, distribution, and DAWs.", false},
    {audio::ExportFormat::Flac, "FLAC", "flac", "Lossless compressed archival audio (~60% smaller than WAV).",     true},
    {audio::ExportFormat::Aiff, "AIFF", "aiff", "Uncompressed Apple AIFF studio PCM / Float format.",              true},
    {audio::ExportFormat::Alac, "ALAC", "m4a",  "Apple Lossless Audio Codec inside an .m4a container.",            true},
    {audio::ExportFormat::Aac,  "AAC",  "m4a",  "High-efficiency lossy M4A AAC for listening and sharing.",        true},
    {audio::ExportFormat::Caf,  "CAF",  "caf",  "Core Audio Format with no 4 GB limit for long studio masters.",   true},
}};

constexpr std::array<audio::BitDepth, 4> kAllBitDepths = {
    audio::BitDepth::Int16, audio::BitDepth::Int24, audio::BitDepth::Int32, audio::BitDepth::Float32
};

constexpr std::array<uint32_t, 4> kBitrates = {128, 192, 256, 320};
constexpr std::array<uint32_t, 5> kSampleRates = {0, 44100, 48000, 88200, 96000};

std::string fmt_size(uint64_t bytes) {
    char buf[32];
    if (bytes >= 1024ULL * 1024ULL) {
        std::snprintf(buf, sizeof(buf), "%.1f MB", static_cast<double>(bytes) / (1024.0 * 1024.0));
    } else if (bytes >= 1024ULL) {
        std::snprintf(buf, sizeof(buf), "%.0f KB", static_cast<double>(bytes) / 1024.0);
    } else {
        std::snprintf(buf, sizeof(buf), "%llu B", static_cast<unsigned long long>(bytes));
    }
    return buf;
}

} // namespace

@interface AMExportSheetView : NSView
@property(nonatomic, weak) NSWindow* sheetWindow;
@property(nonatomic, weak) NSWindow* parentWindow;
@end

@implementation AMExportSheetView {
    std::string _songName;
    std::string _sourceLabel;
    std::optional<dsp::TrackAnalysis> _analysis;
    bool _afconvert;
    audio::ExportOptions _opts;
    BOOL _exporting;
    std::string _statusPath;
    uint64_t _writtenBytes;
    std::string _errorMsg;
    std::function<uint64_t(const std::string&, const audio::ExportOptions&)> _exportFn;

    AMStudioButton* _btnFmt[6];
    AMStudioButton* _btnDepth[4];
    AMStudioButton* _btnBitrate[4];
    AMStudioButton* _btnSR[5];
    AMStudioButton* _btnDither[2];
    AMStudioButton* _btnCh[2];

    AMStudioButton* _btnClose;
    AMStudioButton* _btnExport;
    AMStudioButton* _btnReveal;
}

- (instancetype)initWithFrame:(NSRect)frame
                     songName:(const std::string&)songName
                  sourceLabel:(const std::string&)sourceLabel
                     analysis:(const std::optional<dsp::TrackAnalysis>&)an
                    afconvert:(bool)af
                     exportFn:(std::function<uint64_t(const std::string&, const audio::ExportOptions&)>)fn {
    self = [super initWithFrame:frame];
    if (self) {
        _songName = songName;
        _sourceLabel = sourceLabel;
        _analysis = an;
        _afconvert = af;
        _exportFn = std::move(fn);
        _writtenBytes = 0;

        __weak AMExportSheetView* weakSelf = self;

        // 1. Format selector buttons
        for (int i = 0; i < 6; ++i) {
            AMStudioButton* b = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
            b.titleText = [NSString stringWithUTF8String:kFormats[static_cast<size_t>(i)].title];
            [b setActionCallback:[weakSelf, i]() {
                if (auto s = weakSelf) {
                    s->_opts.format = kFormats[static_cast<size_t>(i)].fmt;
                    [s clampOptionsForFormat];
                    [s syncControls];
                }
            }];
            [self addSubview:b];
            _btnFmt[i] = b;
        }

        // 2. Bit depth buttons
        NSArray<NSString*>* bdLabels = @[@"16-bit", @"24-bit", @"32-bit Int", @"32-bit Float"];
        for (int i = 0; i < 4; ++i) {
            AMStudioButton* b = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
            b.titleText = bdLabels[i];
            [b setActionCallback:[weakSelf, i]() {
                if (auto s = weakSelf) {
                    s->_opts.bit_depth = kAllBitDepths[static_cast<size_t>(i)];
                    [s syncControls];
                }
            }];
            [self addSubview:b];
            _btnDepth[i] = b;
        }

        // 3. Bitrate buttons (AAC)
        for (int i = 0; i < 4; ++i) {
            AMStudioButton* b = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
            b.titleText = [NSString stringWithFormat:@"%u kbps", kBitrates[static_cast<size_t>(i)]];
            [b setActionCallback:[weakSelf, i]() {
                if (auto s = weakSelf) {
                    s->_opts.bitrate_kbps = kBitrates[static_cast<size_t>(i)];
                    [s syncControls];
                }
            }];
            [self addSubview:b];
            _btnBitrate[i] = b;
        }

        // 4. Sample rate buttons
        uint32_t srcSr = _analysis ? _analysis->sample_rate.value_or(44100) : 44100;
        NSArray<NSString*>* srLabels = @[
            [NSString stringWithFormat:@"Source (%.1f)", static_cast<double>(srcSr) / 1000.0],
            @"44.1 kHz",
            @"48 kHz",
            @"88.2 kHz",
            @"96 kHz",
        ];
        for (int i = 0; i < 5; ++i) {
            AMStudioButton* b = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
            b.titleText = srLabels[i];
            [b setActionCallback:[weakSelf, i]() {
                if (auto s = weakSelf) {
                    s->_opts.sample_rate = kSampleRates[static_cast<size_t>(i)];
                    [s syncControls];
                }
            }];
            [self addSubview:b];
            _btnSR[i] = b;
        }

        // 5. Dither buttons
        NSArray<NSString*>* dLabels = @[@"TPDF Dither", @"Off (Truncate)"];
        for (int i = 0; i < 2; ++i) {
            AMStudioButton* b = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
            b.titleText = dLabels[i];
            [b setActionCallback:[weakSelf, i]() {
                if (auto s = weakSelf) {
                    s->_opts.dither = (i == 0) ? audio::DitherMode::Tpdf : audio::DitherMode::None;
                    [s syncControls];
                }
            }];
            [self addSubview:b];
            _btnDither[i] = b;
        }

        // 6. Channels buttons
        NSArray<NSString*>* chLabels = @[@"Stereo", @"Mono"];
        for (int i = 0; i < 2; ++i) {
            AMStudioButton* b = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
            b.titleText = chLabels[i];
            [b setActionCallback:[weakSelf, i]() {
                if (auto s = weakSelf) {
                    s->_opts.mono_downmix = (i == 1);
                    [s syncControls];
                }
            }];
            [self addSubview:b];
            _btnCh[i] = b;
        }

        // Footer buttons
        _btnClose = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnClose.titleText = @"Close";
        _btnClose.style = AMButtonStyle::Secondary;
        [_btnClose setActionCallback:[weakSelf]() {
            if (auto s = weakSelf; s && !s->_exporting && s.parentWindow && s.sheetWindow) {
                [s.parentWindow endSheet:s.sheetWindow];
            }
        }];
        [self addSubview:_btnClose];

        _btnExport = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnExport.style = AMButtonStyle::PrimaryAmber;
        [_btnExport setActionCallback:[weakSelf]() { if (auto s = weakSelf) [s doExport]; }];
        [self addSubview:_btnExport];

        _btnReveal = [[AMStudioButton alloc] initWithFrame:NSZeroRect];
        _btnReveal.titleText = @"Reveal";
        _btnReveal.style = AMButtonStyle::Secondary;
        _btnReveal.hidden = YES;
        [_btnReveal setActionCallback:[weakSelf]() {
            if (auto s = weakSelf; s && !s->_statusPath.empty()) {
                NSURL* url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:s->_statusPath.c_str()]];
                [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[url]];
            }
        }];
        [self addSubview:_btnReveal];

        [self clampOptionsForFormat];
        [self layout];
        [self syncControls];
    }
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (void)keyDown:(NSEvent*)event {
    if (event.keyCode == 53 && !_exporting && self.parentWindow && self.sheetWindow) {
        [self.parentWindow endSheet:self.sheetWindow];
        return;
    }
    [super keyDown:event];
}

- (void)clampOptionsForFormat {
    const auto bds = audio::supported_bit_depths(_opts.format);
    if (!bds.empty() && std::find(bds.begin(), bds.end(), _opts.bit_depth) == bds.end()) {
        _opts.bit_depth = (std::find(bds.begin(), bds.end(), audio::BitDepth::Int24) != bds.end())
            ? audio::BitDepth::Int24 : bds.front();
    }
    const auto srs = audio::supported_sample_rates(_opts.format);
    if (std::find(srs.begin(), srs.end(), _opts.sample_rate) == srs.end()) {
        _opts.sample_rate = 0;
    }
}

- (void)syncControls {
    const bool isAac = (_opts.format == audio::ExportFormat::Aac);
    const auto validBds = audio::supported_bit_depths(_opts.format);
    const auto validSrs = audio::supported_sample_rates(_opts.format);
    const bool ditherOk = audio::format_supports_dither(_opts);

    for (int i = 0; i < 6; ++i) {
        bool dis = (kFormats[static_cast<size_t>(i)].needs_afconvert && !_afconvert) || _exporting;
        bool sel = (_opts.format == kFormats[static_cast<size_t>(i)].fmt);
        _btnFmt[i].enabled = !dis;
        _btnFmt[i].style = sel ? AMButtonStyle::ToggleActive : AMButtonStyle::Secondary;
    }

    for (int i = 0; i < 4; ++i) {
        _btnDepth[i].hidden = isAac;
        bool valid = std::find(validBds.begin(), validBds.end(), kAllBitDepths[static_cast<size_t>(i)]) != validBds.end();
        bool sel = (_opts.bit_depth == kAllBitDepths[static_cast<size_t>(i)]);
        _btnDepth[i].enabled = valid && !_exporting;
        _btnDepth[i].style = (sel && valid) ? AMButtonStyle::ToggleActive : AMButtonStyle::Secondary;

        _btnBitrate[i].hidden = !isAac;
        bool bsel = (_opts.bitrate_kbps == kBitrates[static_cast<size_t>(i)]);
        _btnBitrate[i].enabled = !_exporting;
        _btnBitrate[i].style = bsel ? AMButtonStyle::ToggleActive : AMButtonStyle::Secondary;
    }

    for (int i = 0; i < 5; ++i) {
        bool valid = std::find(validSrs.begin(), validSrs.end(), kSampleRates[static_cast<size_t>(i)]) != validSrs.end();
        bool sel = (_opts.sample_rate == kSampleRates[static_cast<size_t>(i)]);
        _btnSR[i].enabled = valid && !_exporting;
        _btnSR[i].style = (sel && valid) ? AMButtonStyle::ToggleActive : AMButtonStyle::Secondary;
    }

    _btnDither[0].enabled = ditherOk && !_exporting;
    _btnDither[1].enabled = ditherOk && !_exporting;
    _btnDither[0].style = (ditherOk && _opts.dither == audio::DitherMode::Tpdf) ? AMButtonStyle::ToggleActive : AMButtonStyle::Secondary;
    _btnDither[1].style = (ditherOk && _opts.dither == audio::DitherMode::None) ? AMButtonStyle::ToggleActive : AMButtonStyle::Secondary;

    _btnCh[0].enabled = !_exporting;
    _btnCh[1].enabled = !_exporting;
    _btnCh[0].style = !_opts.mono_downmix ? AMButtonStyle::ToggleActive : AMButtonStyle::Secondary;
    _btnCh[1].style = _opts.mono_downmix  ? AMButtonStyle::ToggleActive : AMButtonStyle::Secondary;

    _btnClose.enabled = !_exporting;
    _btnExport.enabled = _analysis.has_value() && !_exporting;

    if (_exporting) {
        _btnExport.titleText = @"Exporting...";
    } else if (isAac) {
        _btnExport.titleText = [NSString stringWithFormat:@"Export AAC (%u kbps)", _opts.bitrate_kbps];
    } else {
        std::string nm = audio::export_format_name(_opts.format);
        std::string bd = (_opts.bit_depth == audio::BitDepth::Int16) ? "16-bit"
            : (_opts.bit_depth == audio::BitDepth::Int24 ? "24-bit"
            : (_opts.bit_depth == audio::BitDepth::Int32 ? "32-bit Int" : "32-bit Float"));
        _btnExport.titleText = [NSString stringWithFormat:@"Export %s (%s)", nm.c_str(), bd.c_str()];
    }

    [self setNeedsDisplay:YES];
}

- (void)layout {
    [super layout];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    CGFloat pad = 20.0;
    CGFloat innerW = w - pad * 2.0;

    // Row 1: Format buttons (6 equal tabs)
    CGFloat fGap = 6.0;
    CGFloat fw = std::floor((innerW - fGap * 5.0) / 6.0);
    for (int i = 0; i < 6; ++i) {
        _btnFmt[i].frame = NSMakeRect(pad + i * (fw + fGap), 124, fw, 30);
    }

    // Detail options rows (label column = 110px, controls column starts at pad + 110)
    CGFloat ctrlX = pad + 110.0;
    CGFloat ctrlW = innerW - 110.0;

    // Row 2: Bit Depth OR Bitrate (y = 198)
    CGFloat dGap = 6.0;
    CGFloat dw = std::floor((ctrlW - dGap * 3.0) / 4.0);
    for (int i = 0; i < 4; ++i) {
        NSRect r = NSMakeRect(ctrlX + i * (dw + dGap), 196, dw, 28);
        _btnDepth[i].frame = r;
        _btnBitrate[i].frame = r;
    }

    // Row 3: Sample Rate (y = 238)
    CGFloat srGap = 6.0;
    CGFloat sr0W = 104.0;
    CGFloat srRestW = std::floor((ctrlW - sr0W - srGap * 4.0) / 4.0);
    _btnSR[0].frame = NSMakeRect(ctrlX, 236, sr0W, 28);
    for (int i = 1; i < 5; ++i) {
        _btnSR[i].frame = NSMakeRect(ctrlX + sr0W + srGap + (i - 1) * (srRestW + srGap), 236, srRestW, 28);
    }

    // Row 4: Dither (y = 278)
    _btnDither[0].frame = NSMakeRect(ctrlX, 276, 112, 28);
    _btnDither[1].frame = NSMakeRect(ctrlX + 118, 276, 112, 28);

    // Row 5: Channels (y = 318)
    _btnCh[0].frame = NSMakeRect(ctrlX, 316, 112, 28);
    _btnCh[1].frame = NSMakeRect(ctrlX + 118, 316, 112, 28);

    // Status Reveal button
    _btnReveal.frame = NSMakeRect(w - pad - 88, h - 100, 82, 26);

    // Footer buttons
    _btnExport.frame = NSMakeRect(w - pad - 186, h - 44, 186, 30);
    _btnClose.frame  = NSMakeRect(w - pad - 186 - 8 - 80, h - 44, 80, 30);
}

- (void)doExport {
    if (_exporting || !_analysis) return;
    _errorMsg.clear();
    _statusPath.clear();
    _writtenBytes = 0;
    _btnReveal.hidden = YES;

    std::string ext = audio::export_format_extension(_opts.format);
    std::string stem = std::filesystem::path(_songName.empty() ? "AuraMaster_Track" : _songName).stem().string();
    if (stem.empty()) stem = "AuraMaster_Output";

    std::string suffix;
    if (_opts.format == audio::ExportFormat::Aac) {
        suffix = "_" + std::to_string(_opts.bitrate_kbps) + "kbps";
    } else if (_opts.format == audio::ExportFormat::Alac) {
        suffix = "_ALAC_" + std::to_string(static_cast<int>(_opts.bit_depth)) + "bit";
    } else {
        suffix = (_opts.bit_depth == audio::BitDepth::Float32)
            ? "_32f"
            : ("_" + std::to_string(static_cast<int>(_opts.bit_depth)) + "bit");
    }

    NSSavePanel* panel = [NSSavePanel savePanel];
    panel.title = @"Export Mastered Audio";
    panel.nameFieldStringValue = [NSString stringWithFormat:@"%s_Master%s.%s", stem.c_str(), suffix.c_str(), ext.c_str()];
    UTType* ut = [UTType typeWithFilenameExtension:[NSString stringWithUTF8String:ext.c_str()]];
    if (ut) panel.allowedContentTypes = @[ut];

    if ([panel runModal] != NSModalResponseOK || !panel.URL) return;

    std::string dest = panel.URL.path.UTF8String;
    auto optsCopy = _opts;
    auto fnCopy = _exportFn;

    _exporting = YES;
    [self syncControls];

    __weak AMExportSheetView* weakSelf = self;
    std::thread([weakSelf, dest, optsCopy, fnCopy]() {
        std::string err;
        uint64_t bytes = 0;
        try {
            if (fnCopy) bytes = fnCopy(dest, optsCopy);
        } catch (const std::exception& e) {
            err = e.what();
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            AMExportSheetView* s = weakSelf;
            if (!s) return;
            s->_exporting = NO;
            if (!err.empty()) {
                s->_errorMsg = err;
            } else {
                s->_statusPath = dest;
                s->_writtenBytes = bytes;
                s->_btnReveal.hidden = NO;
            }
            [s syncControls];
        });
    }).detach();
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect b = self.bounds;
    CGFloat w = b.size.width;
    CGFloat h = b.size.height;
    CGFloat pad = 20.0;

    [colors::surface() setFill];
    NSRectFill(b);

    // Header
    [@"Export Mastered Audio" drawAtPoint:NSMakePoint(pad, 16) withAttributes:@{
        NSFontAttributeName: fonts::ui_semibold(14.0),
        NSForegroundColorAttributeName: colors::ink_primary(),
    }];
    [@"Pick a format, bit depth, sample rate, and channel layout for your master." drawAtPoint:NSMakePoint(pad, 36) withAttributes:@{
        NSFontAttributeName: fonts::ui_regular(11.5),
        NSForegroundColorAttributeName: colors::ink_muted(),
    }];
    [colors::rule() setFill];
    NSRectFill(NSMakeRect(0, 62, w, 1));

    // Telemetry strip
    if (_analysis) {
        char buf[220];
        std::snprintf(buf, sizeof(buf), "%s  |  %.1f LUFS  |  Peak %.1f dBTP  |  %.1f kHz",
                      _sourceLabel.c_str(),
                      _analysis->integrated_lufs,
                      _analysis->true_peak_dbtp.value_or(-1.0),
                      static_cast<double>(_analysis->sample_rate.value_or(44100)) / 1000.0);
        [[NSString stringWithUTF8String:buf] drawAtPoint:NSMakePoint(pad, 74) withAttributes:@{
            NSFontAttributeName: fonts::mono_regular(11.5),
            NSForegroundColorAttributeName: colors::amber(),
        }];
    } else {
        [@"Open a song first to export audio." drawAtPoint:NSMakePoint(pad, 74) withAttributes:@{
            NSFontAttributeName: fonts::ui_regular(11.5),
            NSForegroundColorAttributeName: colors::ink_muted(),
        }];
    }
    [colors::rule() setFill];
    NSRectFill(NSMakeRect(pad, 98, w - pad * 2.0, 1));

    NSDictionary* secLbl = @{NSFontAttributeName: fonts::ui_semibold(11.5), NSForegroundColorAttributeName: colors::ink_primary()};
    NSDictionary* rowLbl = @{NSFontAttributeName: fonts::ui_regular(12.0), NSForegroundColorAttributeName: colors::ink_secondary()};
    NSDictionary* mutLbl = @{NSFontAttributeName: fonts::ui_regular(11.0), NSForegroundColorAttributeName: colors::ink_muted()};

    // Format header + description
    [@"Output Format" drawAtPoint:NSMakePoint(pad, 105) withAttributes:secLbl];
    for (const auto& fm : kFormats) {
        if (fm.fmt == _opts.format) {
            NSString* desc = [NSString stringWithFormat:@".%s  |  %s", fm.ext, fm.desc];
            [desc drawAtPoint:NSMakePoint(pad, 162) withAttributes:mutLbl];
            break;
        }
    }
    [colors::rule() setFill];
    NSRectFill(NSMakeRect(pad, 184, w - pad * 2.0, 1));

    // Option labels
    const bool isAac = (_opts.format == audio::ExportFormat::Aac);
    [(isAac ? @"Bitrate" : @"Bit Depth") drawAtPoint:NSMakePoint(pad, 202) withAttributes:rowLbl];
    [@"Sample Rate" drawAtPoint:NSMakePoint(pad, 242) withAttributes:rowLbl];
    [@"Dither" drawAtPoint:NSMakePoint(pad, 282) withAttributes:rowLbl];
    [@"Channels" drawAtPoint:NSMakePoint(pad, 322) withAttributes:rowLbl];

    if (!audio::format_supports_dither(_opts)) {
        NSString* hint = isAac ? @"Not used for lossy AAC" : @"Applied to 16-bit integer only";
        [hint drawAtPoint:NSMakePoint(pad + 110 + 240, 283) withAttributes:mutLbl];
    }

    // Live output specification & estimated size summary
    [colors::rule() setFill];
    NSRectFill(NSMakeRect(pad, 358, w - pad * 2.0, 1));

    uint32_t srcSr = _analysis ? _analysis->sample_rate.value_or(44100) : 44100;
    uint32_t effSr = (_opts.sample_rate > 0) ? _opts.sample_rate : srcSr;
    if (isAac && effSr > 48000) effSr = 48000;
    double dur = _analysis ? _analysis->duration_sec.value_or(0.0) : 0.0;
    uint64_t est = audio::estimate_export_bytes(dur, srcSr, _opts);

    std::string spec = audio::export_format_name(_opts.format) + " ";
    if (isAac) {
        spec += std::to_string(_opts.bitrate_kbps) + " kbps";
    } else {
        spec += audio::bit_depth_label(_opts.bit_depth);
    }
    char srBuf[32];
    std::snprintf(srBuf, sizeof(srBuf), ", %.1f kHz, %s", static_cast<double>(effSr) / 1000.0, _opts.mono_downmix ? "Mono" : "Stereo");
    spec += srBuf;
    if (audio::format_supports_dither(_opts) && _opts.dither == audio::DitherMode::Tpdf) {
        spec += ", TPDF Dither";
    }
    if (est > 0) {
        spec += "   |   Est. " + fmt_size(est);
    }
    [[NSString stringWithUTF8String:spec.c_str()] drawAtPoint:NSMakePoint(pad, 370) withAttributes:@{
        NSFontAttributeName: fonts::mono_regular(11.0),
        NSForegroundColorAttributeName: colors::ink_secondary(),
    }];

    // Status or Error box
    if (!_errorMsg.empty()) {
        NSRect er = NSMakeRect(pad, h - 104, w - pad * 2.0, 34);
        [colors::clip_bg() setFill];
        [[NSBezierPath bezierPathWithRoundedRect:er xRadius:8 yRadius:8] fill];
        [colors::clip_red() setStroke];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(er, 0.5, 0.5) xRadius:8 yRadius:8] stroke];
        [[NSString stringWithFormat:@"Export failed: %s", _errorMsg.c_str()] drawAtPoint:NSMakePoint(pad + 12, er.origin.y + 9) withAttributes:@{
            NSFontAttributeName: fonts::ui_regular(11.5),
            NSForegroundColorAttributeName: colors::clip_ink(),
        }];
    } else if (!_statusPath.empty()) {
        NSRect sr = NSMakeRect(pad, h - 104, w - pad * 2.0, 34);
        [colors::canvas() setFill];
        [[NSBezierPath bezierPathWithRoundedRect:sr xRadius:8 yRadius:8] fill];
        [colors::border() setStroke];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(sr, 0.5, 0.5) xRadius:8 yRadius:8] stroke];
        std::string shown = _statusPath.size() > 42 ? ("..." + _statusPath.substr(_statusPath.size() - 39)) : _statusPath;
        std::string msg = "Saved (" + fmt_size(_writtenBytes) + "): " + shown;
        [[NSString stringWithUTF8String:msg.c_str()] drawAtPoint:NSMakePoint(pad + 12, sr.origin.y + 10) withAttributes:@{
            NSFontAttributeName: fonts::mono_regular(11.0),
            NSForegroundColorAttributeName: colors::amber(),
        }];
    }

    // Footer bar
    [colors::canvas() setFill];
    NSRectFill(NSMakeRect(0, h - 56, w, 56));
    [colors::rule() setFill];
    NSRectFill(NSMakeRect(0, h - 56, w, 1));
}

@end

namespace auramaster::ui {

void present_export_sheet(NSWindow* parentWindow,
                          const std::string& songName,
                          const std::string& sourceLabel,
                          const std::optional<dsp::TrackAnalysis>& activeAnalysis,
                          bool afconvertAvailable,
                          std::function<uint64_t(const std::string&, const audio::ExportOptions&)> exportFn) {
    NSRect rect = NSMakeRect(0, 0, 580, 504);
    NSWindow* sheet = [[NSWindow alloc] initWithContentRect:rect
                                                  styleMask:NSWindowStyleMaskTitled
                                                    backing:NSBackingStoreBuffered
                                                      defer:NO];
    sheet.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    sheet.backgroundColor = colors::surface();

    AMExportSheetView* view = [[AMExportSheetView alloc] initWithFrame:rect
                                                              songName:songName
                                                           sourceLabel:sourceLabel
                                                              analysis:activeAnalysis
                                                             afconvert:afconvertAvailable
                                                              exportFn:std::move(exportFn)];
    view.sheetWindow = sheet;
    view.parentWindow = parentWindow;
    sheet.contentView = view;
    [sheet makeFirstResponder:view];

    [parentWindow beginSheet:sheet completionHandler:nil];
}

} // namespace auramaster::ui
