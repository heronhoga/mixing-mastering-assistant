# AuraMaster Design Direction

## Design Read
Reading this as: Friendly desktop audio mixing and mastering workstation for musicians, producers, and audio engineers, in a Soft Matte Purple Studio style, dial ENERGY 1 / RHYTHM 2 / MOTION 1.

Dial: ENERGY 1 / RHYTHM 2 / MOTION 1

## Identity & Character
- **Concept:** Soft Matte Purple Studio. Calm, approachable matte dusk-plum surfaces with zero glow, zero neon, zero gradients, and zero harsh industrial bevels. Friendly rounded geometry, plain-English guidance, and direct linear controls make mastering approachable without sacrificing precision.
- **Theme:** Fixed dark matte purple theme. Muted plum-charcoal surfaces prevent screen glare in dimmed rooms while feeling warmer and friendlier than stark black-and-grey DAWs.
- **Identity Motif:** Matte dusk-plum canvas (`#181622`), soft dusty-violet 1px rules (`#332E47`), gentle `7px` button radii and rounded slider thumbs, tabular monospace figures strictly for audio telemetry, and a single matte lavender accent (`#B8A2E3`) reserved for primary actions and active Master signals.

## Palette (WCAG AA Verified)
Active palette: Soft matte plum neutrals + 1 primary accent (Soft Lavender) + 1 calm reference curve tone (Soft Sage-Teal) to separate overlapping audio traces cleanly, plus functional Coral-Rose exclusively for clipping and error states.

- **Canvas background:** `#181622`
- **Surface panel:** `#201D2D`
- **Raised control / active fill:** `#2B273C`
- **Raised hover:** `#35304A`
- **Plot / waveform recess:** `#13111B`
- **Structural hairline:** `#332E47`
- **Interactive control border:** `#7E779A` (3.92:1 on surface, 4.24:1 on canvas, passes WCAG 1.4.11)
- **Primary ink:** `#F2EFFA` (14.51:1 on surface, 15.72:1 on canvas)
- **Secondary ink:** `#C5BED9` (9.21:1 on surface, 8.05:1 on raised)
- **Muted ink:** `#A9A1C7` (6.75:1 on surface, 5.90:1 on raised, 7.66:1 on plot)
- **Primary accent (Soft Lavender):** `#B8A2E3` (7.31:1 on surface, 8.29:1 on plot; `#181622` ink on lavender is 7.92:1)
- **Accent hover:** `#C9B6EE` (`#181622` ink on hover is 9.70:1)
- **Reference signal curve (Soft Sage-Teal):** `#86CCC7` (9.00:1 on surface, 10.21:1 on plot)
- **Clip / Error Coral (functional only):** `#F28482` (6.59:1 on surface; `#FFE3E3` on `#3E1D24` is 12.34:1)

## Typography
- **UI Sans:** Native macOS `SF Pro` (`NSFont systemFontOfSize:weight:`) for friendly, crisp legibility.
- **Tabular Mono:** Native macOS `SF Mono` (`NSFont monospacedSystemFontOfSize:weight:`) used strictly for numeric telemetry (LUFS, dBTP, Hz, timecodes, dB values) so numbers never jitter during playback.

## Layout & Controls
- **Flat Docked Workspace:** Friendly top bar -> 2-column Track & Reference drop bar -> asymmetric 2-column workspace (left: interactive Tonal Balance chart + focused single-module editor with helpful descriptions or 4-row Stem Mixer; right: Output Meters & Analysis Notes) -> bottom Waveform & Transport bar.
- **Approachable Linear Controls:** Rounded horizontal sliders and center-zero bipolar sliders with soft circular thumbs, direct tabular readouts, double-click reset, and full keyboard support. Zero glow, zero gradients, zero skeuomorphic knobs.

## Geometry, Elevation & Motion
- **Border Radius:** Friendly restraint: `3px-4px` on meter bars and slider tracks, `7px` on buttons and option controls, `8px` on export dialog containers.
- **Elevation:** Flat matte tonal planes separated by 1px `#332E47` hairlines. Zero glow effects.
- **Motion (Dial 1):** Hover, active, and focus states only. Live level meters update only during active playback.
