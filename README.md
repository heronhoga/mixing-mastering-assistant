# AuraMaster — Standalone Mixing & Mastering Assistant (Pure Rust + Tauri v2)

An Ozone-inspired standalone desktop app built **100% natively in Rust (Tauri v2 + native macOS WKWebView + 64-bit Rayon-parallelized Rust DSP)** with a React/TypeScript studio UI. Zero Electron, zero Python runtime, zero local HTTP server—just a single self-contained native binary.

## Architecture
- **Desktop Shell & DSP Engine (`src-tauri/`):** Pure Rust compiled with LTO & `opt-level = 3`. Audio decoding (`symphonia`: WAV, FLAC, MP3, M4A, AAC, ALAC, AIFF, OGG), FFT/STFT (`rustfft`), multi-core parallelism (`rayon`), WAV encoding (`hound`), and 24-bit FLAC encoding (`flacenc`) all run in-process. Preview audio streams straight from Rust RAM to Web Audio API via Tauri v2 raw binary IPC (`tauri::ipc::Response`).
- **Studio UI (`frontend/`):** React + TypeScript + Tailwind dark pro-audio interface with synchronized click-free Web Audio A/B/Reference playback and scientific loudness Gain Match.

## Features
- **Reference-Guided Master Assistant:** Analyzes your song vs. any commercial Reference Track (or 6 built-in genre targets) across ITU-R BS.1770-4 LUFS, 4× oversampled polyphase True Peak (dBTP), 64-band pink-weighted tonal balance, 4-band dynamic crest factor, and 4-band Mid/Side stereo width & phase correlation.
- **5-Module Interactive Mastering Chain (64-bit float Rust DSP):**
  1. **Match EQ:** Real-cepstrum Minimum-Phase (zero pre-ringing) or Linear-Phase FIR matching via overlap-add FFT + subsonic HPF + 4-band sculpt trims.
  2. **Dynamics:** 4-band Linkwitz-Riley (LR4) multiband glue compressor (bands processed in parallel via Rayon) with transient punch control.
  3. **Imager:** 4-band Mid/Side stereo width matching + Mono Bass Maker.
  4. **Exciter:** Tape, Tube, and Crisp band-limited harmonic saturation.
  5. **Maximizer:** O(N) lookahead brickwall limiter + 4× oversampled true-peak safety ceiling + 2-pass exact LUFS convergence.
- **4-Stem Mixing Mode (Pre-Master Bus):** Load individual Vocals/Drums/Bass/Other stems or auto-split your stereo mix with lossless-sum Rust HPSS + Mid/Side separation, auto-balance levels against your reference, tweak faders/pan/3-band EQ/compression, and route directly into the mastering bus.
- **Studio Export:** WAV 24-bit, WAV 16-bit (TPDF dithered), WAV 32-bit float, FLAC 24-bit lossless, and M4A AAC (256 kbps), with native Save dialogs and Reveal in Finder.

## Running & Building

```bash
# Open the compiled native macOS app directly
open src-tauri/target/release/bundle/macos/AuraMaster.app

# Development mode (hot-reload Vite UI + native Tauri v2 window)
npm run dev

# Run pure-Rust DSP & export test suite
npm run test:dsp

# Build native macOS .app & .dmg installer
npm run build
```
