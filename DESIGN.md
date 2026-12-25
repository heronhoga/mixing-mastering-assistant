# AuraMaster Design Direction

## Design Read
Reading this as: Desktop audio mixing and mastering workstation for music producers and audio engineers, in a Calm Matte Studio Utility style, dial ENERGY 1 / RHYTHM 2 / MOTION 1.

Dial: ENERGY 1 / RHYTHM 2 / MOTION 1

## Identity & Character
- **Concept:** Calm Matte Studio Utility. Plain, flat, high-legibility dark surfaces with zero glow, zero gradients, zero skeuomorphic hardware bevels, and zero decorative chrome. Audio curves, level readouts, and direct linear sliders take focus.
- **Theme:** Fixed dark studio theme. Mastering engineers work in dimmed rooms alongside dark DAWs; matte charcoal prevents screen glare during critical listening.
- **Identity Motif:** Matte stone-charcoal canvas (`#141413`), quiet 1px structural rules (`#2C2C28`) without nested card boxes, tabular monospace figures strictly for audio telemetry, and a single warm amber accent (`#E29534`) reserved for the primary action and active Master signal.

## Palette (WCAG AA Verified)
Active palette: Warm matte charcoal neutrals + 1 primary accent (Warm Amber) + 1 muted reference curve tone (Steel Blue) strictly to separate overlapping audio traces, plus functional Clip Red exclusively for clipping and error states.

- **Canvas background:** `#141413`
- **Surface panel:** `#1B1B19`
- **Raised control / active fill:** `#262623`
- **Plot / waveform recess:** `#10100F`
- **Structural hairline:** `#2C2C28`
- **Interactive control border:** `#73706A` (3.49:1 on surface, 3.73:1 on canvas, passes WCAG 1.4.11)
- **Primary ink:** `#ECEAE4` (14.34:1 on surface, 15.32:1 on canvas)
- **Secondary ink:** `#B2AEA6` (7.80:1 on surface, 6.86:1 on raised)
- **Muted ink:** `#9B978F` (5.93:1 on surface, 5.21:1 on raised, 6.54:1 on plot)
- **Primary accent (Amber):** `#E29534` (7.05:1 on surface; `#141413` ink on amber is 7.53:1)
- **Accent hover:** `#EDA64B` (`#141413` ink on hover is 8.92:1)
- **Reference signal curve (Steel Blue):** `#84AEC4` (7.26:1 on surface, 8.01:1 on plot)
- **Clip / Error Red (functional only):** `#E86B61` (5.51:1 on surface; `#FAD6D2` on `#381917` is 11.83:1)

## Typography
- **UI Sans:** `'SF Pro Display', 'SF Pro Text', -apple-system, BlinkMacSystemFont, 'Helvetica Neue', sans-serif` for clean native macOS legibility with zero render-blocking font requests.
- **Tabular Mono:** `'SF Mono', 'Menlo', ui-monospace, monospace` with `tabular-nums`, used strictly for numeric telemetry (LUFS, dBTP, Hz, timecodes, dB values) so numbers stay aligned during playback.

## Layout & Controls
- **Flat Docked Workspace:** Slim top bar -> 2-column Track & Reference bar -> asymmetric 2-column main workspace (left: Tonal Balance plot + focused single-module editor or 4-row Stem Mixer; right: flat Output Meters & Notes column) -> slim bottom Waveform & Transport bar.
- **Direct Linear Controls:** Clean horizontal sliders (`SliderControl`) and center-zero bipolar sliders (`BipolarSlider`) with direct tabular numeric readouts, double-click reset, and native keyboard operation. No skeuomorphic rotary knobs, no LED segment ladders, no decorative status dots.

## Geometry, Elevation & Motion
- **Border Radius:** Consistent restraint: `2px` on meter bars and slider tracks, `4px` on buttons, inputs, and segmented controls, `6px` on the export dialog. No pill buttons or floating cards.
- **Elevation:** Flat tonal planes separated by 1px rules (`#2C2C28`). Zero inset bevels, zero glow effects. A single functional shadow (`0 12px 32px rgba(0, 0, 0, 0.45)`) is reserved exclusively for the Export modal dialog above its backdrop scrim.
- **Motion (Dial 1):** 100ms transitions on hover, active, and focus states only. Zero idle loops, pulses, or entrance animations. Respects `prefers-reduced-motion: reduce`. Live level bars update only while audio is playing.
