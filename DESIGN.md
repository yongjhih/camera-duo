---
name: Camera Duo
description: Optical spatial video studio for iPhone 15 Pro and Apple Vision Pro — native iOS HIG precision paired with a high-contrast engineering companion site.
colors:
  optical-teal-dark: "#38ccdb"
  optical-teal-light: "#08738a"
  tally-red-dark: "#ff453a"
  tally-red-light: "#d62929"
  viewfinder-black: "#000000"
  canvas-light: "#f6f8fa"
  canvas-dark: "#0d1117"
  surface-light: "#ffffff"
  surface-dark: "#161b22"
  border-light: "#d0d7de"
  border-dark: "#30363d"
  ink-light: "#1f2328"
  ink-dark: "#e6edf3"
  muted-light: "#59636e"
  muted-dark: "#8b949e"
typography:
  display:
    fontFamily: "-apple-system, BlinkMacSystemFont, 'SF Pro Display', 'Segoe UI', sans-serif"
    fontSize: "clamp(2rem, 4.2vw, 3.25rem)"
    fontWeight: 700
    lineHeight: 1.12
    letterSpacing: "-0.025em"
  headline:
    fontFamily: "-apple-system, BlinkMacSystemFont, 'SF Pro Display', 'Segoe UI', sans-serif"
    fontSize: "1.5rem"
    fontWeight: 600
    lineHeight: 1.25
    letterSpacing: "-0.015em"
  title:
    fontFamily: "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Segoe UI', sans-serif"
    fontSize: "1.0625rem"
    fontWeight: 600
    lineHeight: 1.35
    letterSpacing: "normal"
  body:
    fontFamily: "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Segoe UI', sans-serif"
    fontSize: "1rem"
    fontWeight: 400
    lineHeight: 1.6
    letterSpacing: "normal"
  label:
    fontFamily: "'SF Mono', ui-monospace, Menlo, Consolas, monospace"
    fontSize: "0.875rem"
    fontWeight: 500
    lineHeight: 1.4
    letterSpacing: "normal"
rounded:
  inline: "6px"
  control: "10px"
  panel: "16px"
  device-screen: "30px"
  device-bezel: "38px"
  pill: "999px"
spacing:
  xxs: "4px"
  xs: "8px"
  sm: "12px"
  md: "16px"
  lg: "24px"
  xl: "40px"
components:
  button-primary:
    backgroundColor: "{colors.optical-teal-light}"
    textColor: "{colors.surface-light}"
    rounded: "{rounded.control}"
    padding: "12px 18px"
  button-shutter:
    backgroundColor: "{colors.tally-red-dark}"
    textColor: "{colors.surface-light}"
    rounded: "{rounded.pill}"
    size: "68px"
  preset-chip:
    backgroundColor: "{colors.surface-dark}"
    textColor: "{colors.ink-dark}"
    rounded: "{rounded.control}"
    padding: "8px 12px"
    height: "44px"
  panel-surface:
    backgroundColor: "{colors.surface-light}"
    textColor: "{colors.ink-light}"
    rounded: "{rounded.panel}"
    padding: "20px"
---

# Design System: Camera Duo

## Overview

**Creative North Star: "The Optical Bench"**

Camera Duo treats the iPhone 15 Pro as a calibrated stereo cinema instrument rather than a toy camera filter. On iOS, every screen obeys Apple Human Interface Guidelines so a fluent iPhone user trusts the navigation, touch targets, Dynamic Type scaling, and light/dark adaptation immediately. Only the live camera viewfinder locks to an optically pure black canvas so ambient chrome never skews HDR exposure judgment; the Spatial Library and Optics & Calibration screens live in native Light and Dark semantic system appearances.

On the companion documentation site (`docs/`), the same optical-instrument restraint carries through: crisp structural diagrams (Mermaid), real iPhone 15 Pro Simulator captures, tabular telemetry benchmarks, and high-contrast light/dark surfaces with zero decorative fluff.

**Key Characteristics:**
- Native iOS HIG architecture (`TabView`, `NavigationStack`, inset grouped lists, SF Symbols, system materials)
- Size-class-driven landscape pro side-rail camera layout (`verticalSizeClass == .compact`)
- Optical teal single-accent voice reserved strictly for active states, selected optics, and primary actions
- Tabular numerals (`monospacedDigit`) for every bitrate, frame rate, baseline micrometer, and duration readout
- Full VoiceOver labels/values, Dynamic Type scaling, `44×44 pt` minimum hit targets, and Reduce Motion compliance

## Colors

A disciplined neutral foundation anchored by a single adaptive optical teal accent and a hardware-standard crimson recording tally.

### Primary
- **Optical Teal** (`optical-teal-light` / `optical-teal-dark`): Deep optical teal in Light Mode and luminous cyan-teal in Dark Mode & over camera materials. Used exclusively for active controls, selected capture presets, slider readouts, and primary links.

### Secondary
- **Recording Tally Crimson** (`tally-red-light` / `tally-red-dark`): Reserved strictly for the camera shutter button, active recording timer dot, and critical thermal stop warnings. Never used as decorative accent.

### Neutral
- **Viewfinder Black** (`viewfinder-black`): Pure black canvas scoped exclusively to the live camera viewfinder.
- **System Canvas & Surfaces** (`canvas-light`, `canvas-dark`, `surface-light`, `surface-dark`): Maps to `UIColor.systemBackground` / `systemGroupedBackground` / `secondarySystemGroupedBackground` on iOS and adaptive `light-dark()` tokens on `docs/`.
- **Ink & Hairline Borders** (`ink-light`, `ink-dark`, `muted-light`, `muted-dark`, `border-light`, `border-dark`): Semantic foregrounds and 1px structural dividers meeting ≥ 4.5:1 text contrast in both appearances.

### Named Rules
**The Optical Isolation Rule.** Only the live stereo viewfinder locks to dark appearance. Library, 3D Export, Optics & Calibration, and the `docs/` website adapt first-class to both Light Mode and Dark Mode.

**The Tally Exclusivity Rule.** Crimson appears only when representing live recording or a critical hardware guardrail.

## Typography

**Display & Body Font:** San Francisco (`SF Pro Display` / `SF Pro Text` on iOS; `-apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif` on web)
**Telemetry / Code Font:** `SF Mono` / `ui-monospace` (and `.monospacedDigit()` on numeric telemetry)

**Character:** Precision-engineered legibility. System typography carries all prose and navigation; monospace is restricted strictly to real code identifiers, CoreMedia metadata keys, and numerical telemetry.

### Hierarchy
- **Display** (700, `clamp(2rem, 4.2vw, 3.25rem)`, 1.12 line-height): Documentation hero title; on iOS uses `.largeTitle` Dynamic Type.
- **Headline** (600, `1.5rem`, 1.25 line-height): Section headings on `docs/`; `.headline` / `.title2` on iOS.
- **Title** (600, `1.0625rem`, 1.35 line-height): Clip filenames, benchmark rows, card titles.
- **Body** (400, `1rem`, 1.6 line-height): Explanations and technical documentation, capped at 65–75ch measure on web.
- **Label / Telemetry** (500, `0.8125rem`, 1.4 line-height): Bitrate (`60 Mbps`), storage (`450 MB/m`), baseline (`19200 µm`), and timer readouts.

### Named Rules
**The Tabular Telemetry Rule.** Every numeric measurement that updates or aligns in columns (timers, bitrates, GB/min, crop scales, disparity offsets) uses tabular numerals so digits never jitter.

## Layout

Built on a 4pt spacing grid (`4 / 8 / 12 / 16 / 24 / 40`).

- **iOS Capture Studio**: Adapts via `@Environment(\.verticalSizeClass)`. In **Landscape** (`verticalSizeClass == .compact`), the studio switches to a three-zone horizontal pro rig: left rail (route badge, thermal/rate telemetry, vertical preset stack), unobstructed center 16:9 stereo viewfinder with subtle alignment reticle, and right rail (preview mode menu, 68pt shutter button, live timer). In **Portrait**, telemetry sits at the top, orientation guardrail banner appears cleanly below it, and presets + shutter group into a single material deck at the bottom. All controls stay strictly inside Dynamic Island and Home Indicator safe areas.
- **iOS Library & Optics**: Standard `NavigationStack` with `.large` collapsing titles and `.insetGrouped` lists/forms.
- **Docs Website**: Single-column 1080px max-width reading flow with asymmetric 2-column showcase grids, responsive iPhone device frames, and full-width Mermaid architecture diagrams.

## Elevation & Depth

Tonal layering and native system materials carry hierarchy instead of heavy drop shadows.

- **iOS**: Camera HUD surfaces use native `.regularMaterial` and `.ultraThinMaterial` over live video; Library and Optics rely on grouped surface contrast (`systemGroupedBackground` vs `secondarySystemGroupedBackground`).
- **Web (`docs/`)**: Flat-by-default bordered surfaces (`1px solid var(--border)`). Subtle ambient depth appears only on framed iPhone Simulator hardware captures to separate device bezels from the page canvas.

### Named Rules
**The Native Material Rule.** Never hand-roll CSS-style backdrop blur boxes on iOS; use SwiftUI `.regularMaterial` / `.ultraThinMaterial` so Dynamic Type, Reduce Transparency, and Increase Contrast work automatically.

## Shapes

Continuous iOS squircle geometry (`style: .continuous`) throughout:
- Interactive controls, preset chips, and alert banners: `10px` radius (`rounded.control`)
- Grouped control decks, cards, and diagram panels: `16px` radius (`rounded.panel`)
- Telemetry capsules and circular shutter ring: full pill (`999px`)

## Components

### Primary Button
High-contrast action control using `optical-teal-light` / `optical-teal-dark` tint.
- **Shape:** Continuous rounded rectangle (`10px`)
- **Touch Target:** Guaranteed `>= 44×44 pt` via `.minimumTouchTarget()`
- **States:** Disabled dims opacity and drops interaction during active export or guardrail block.

### Capture Shutter
Tactile hardware-inspired camera shutter (`68×68 pt`).
- **Shape:** Outer 3.5pt white ring with inner crimson circle (`54pt`) morphing smoothly to a rounded stop square (`28pt`, `8px` radius) while recording.
- **Reduce Motion:** Switches shape without spring overshoot when `accessibilityReduceMotion` is enabled.

### Preset Chips
Two-line capture mode selector (`4K 30fps HDR` / `Route B · 10-bit HDR`).
- **Shape:** `10px` continuous radius, minimum height `44pt`.
- **Selected State:** Tinted `optical-teal` fill (24% alpha) + `1.5pt` `optical-teal` stroke + `.accessibilityAddTraits(.isSelected)`.

### Navigation
Native iOS 3-tab `TabView` (`Capture`, `Library`, `Optics`) with SF Symbols (`viewfinder`, `film.stack`, `slider.horizontal.3`) and `NavigationStack` + `.sheet` for MV-HEVC metadata inspection.

## Do's and Don'ts

### Do:
- **Do** enforce `44×44 pt` minimum hit targets on every interactive iOS button, menu trigger, and icon control.
- **Do** adapt the camera studio layout through SwiftUI size classes (`verticalSizeClass`) so landscape spatial shooting feels native and unobstructed.
- **Do** use semantic `UIColor` / SwiftUI system colors outside the viewfinder so both Light Mode and Dark Mode are first-class.
- **Do** honor `@Environment(\.accessibilityReduceMotion)` and Dynamic Type on every screen.
- **Do** keep `docs/` diagrams, tables, and screenshots grounded in real shipped Swift code and actual iOS Simulator captures.

### Don't:
- **Don't** force `.preferredColorScheme(.dark)` globally across non-camera screens.
- **Don't** place interactive controls inside `.ignoresSafeArea()` where Dynamic Island or Home Indicator intercepts touches.
- **Don't** use hard-coded point font sizes on readable labels or substitute emoji for SF Symbols / inline SVG icons.
- **Don't** use gradient text, eyebrow kickers above headings, nested cards, or section numbers (`01 / 02 / 03`) on `docs/`.
