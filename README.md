# AuraMaster (Native C++20 macOS Workstation)

A standalone mixing and mastering desktop app built natively in **C++20** with **Apple CoreAudio / AudioToolbox** and a **Cocoa / AppKit + CoreGraphics** studio UI. Zero Electron, zero Tauri, zero webview, zero external packages to install: compiles directly with Apple Clang in seconds into a self-contained macOS `.app` bundle.

## Architecture
- **64-bit Portable C++20 DSP Engine (`src/dsp/`):** Multi-threaded radix-2 FFT, phase-aligned 4-band Linkwitz-Riley (LR4) crossovers with all-pass compensation, ITU-R BS.1770-4 LUFS/LRA analyzer, 4x oversampled polyphase windowed-sinc True Peak detector, 64-band pink-weighted spectrum, real-cepstrum Minimum-Phase & Linear-Phase Match EQ, 4-band multiband compressor, 4-band Mid/Side stereo imager + mono-bass maker, Tape/Tube/Crisp harmonic exciter, click-free 4x true-peak lookahead brickwall maximizer with controlled post-limiter soft-clipping, and lossless-sum 4-stem separation + ridge-regression auto-balance.
- **Native CoreAudio Engine (`src/audio/`):** Hardware-accelerated `ExtAudioFile` decoding (WAV, FLAC, MP3, M4A, AAC, ALAC, AIFF, CAF, MP4), Lanczos-3 resampling, real-time `AudioUnit` synchronized A/B/Reference playback with 20 ms crossfade and headroom-safe Gain Match, and detailed master export across **WAV** (16/24/32-bit int & 32-bit float), **FLAC** (16/24-bit), **AIFF** (16/24-bit & 32-bit float), **ALAC** (16/24-bit), **M4A AAC** (128/192/256/320 kbps), and **CAF** (16/24-bit & 32-bit float), with configurable sample rate (Source / 44.1 / 48 / 88.2 / 96 kHz), TPDF dither, and Stereo/Mono channels.
- **Native Studio UI (`src/ui/`):** Calm Matte Studio Utility interface (`DESIGN.md`) rendered via AppKit and CoreGraphics with native SF Pro / SF Mono typography, drag-and-drop file loading, interactive 4-band EQ trim handles, live L/R peak/RMS/correlation meters, 5-module mastering rack, 4-row stem mixer, and native macOS open/save panels.

## Building & Running

Requires only Xcode Command Line Tools (`clang++` with C++20 on macOS).

```bash
# Build native macOS app bundle (build/AuraMaster.app)
make app

# Build and launch AuraMaster.app
make run

# Run the C++20 DSP, limiter, stem, gain-match, and audio I/O test suite
make test

# Clean build outputs
make clean
```

## Shortcuts
- `Space`: Play / Pause
- `1` / `2` / `3`: Switch audition source (Master / Original / Reference)
- `Cmd+O`: Open Your Track
- `Cmd+Shift+O`: Open Reference Track
- `Cmd+E`: Export Master
- Double-click any slider or EQ trim handle to reset to default
