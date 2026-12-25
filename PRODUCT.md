# Product

<!-- impeccable:product-schema 1 -->

## Platform

ios

## Users
iPhone 15 Pro / 16 Pro and Apple Vision Pro owners who want higher-clarity, HDR spatial video than Apple's built-in 1080p 30fps SDR Camera mode, without investing in cinema rigs (Blackmagic URSA Cine Immersive) or dual-fisheye mirrorless cameras (Canon EOS R5 C + RF 5.2mm).

## Product Purpose
Camera Duo's primary mission is to bring **Apple Cinematic-grade subject focus tracking (跟焦) and continuous tracked exposure metering (跟隨測光)** to iOS Spatial Video — a core capability missing from Apple's built-in Spatial Video mode. By default handheld, it preserves Apple's exact native Spatial Video stabilization and anti-nausea guardrails (`1080p 30fps SDR` Route A + `CNObjectTracker`/`ViTTrack` tracked AF/AE); when mounted on a DockKit gimbal (e.g., Insta360 Flow 3 Pro) or explicitly tapped when steady, it unlocks **4K 30fps / 1080p 60fps 10-bit HLG HDR MV-HEVC** with direct Photos / iCloud sync for Apple Vision Pro and SBS / OU 3D MP4 export.

## Positioning
Unlike the built-in iOS Camera (locked to 1080p 30fps SDR at ~17 Mbps) and closed-source paid utilities, Camera Duo exposes both Apple's official iOS 18+ spatial video API (Route A) and a transparent, inspectable custom dual-camera pipeline (Route B: `AVCaptureMultiCamSession` + Metal Brown-Conrady rectification + VideoToolbox MV-HEVC) with live optical calibration, deterministic thermal/orientation guardrails, and an independently tested cross-platform Swift core (`CameraDuoCore`).

## Operating Context
- **Primary capture posture**: Two-handed **Landscape** grip on iPhone 15 Pro / 16 Pro so the Wide (1×) and Ultra-Wide (0.5×) lenses align horizontally on a 19.2 mm stereo baseline.
- **Secondary postures**: Portrait browsing of recorded spatial clips, 3D SBS/OU export, and optical/bitrate calibration in indoor and outdoor light.
- **Companion surfaces**: Static GitHub Pages documentation site (`docs/index.html`), self-hosted unit test coverage report (`docs/covpages/`), and zero-backend WebMCP tool endpoint (`docs/mcp.html`).
- **Deployment**: Built locally in Xcode (`CameraDuo.xcodeproj`) for Personal Team / SideStore / AltStore `.ipa` sideloading or TestFlight internal distribution.

## Capabilities and Constraints
- **Canonical Engineering Specification & Test Traceability**: See [SPECS.md](SPECS.md) for the exact optical invariants, DockKit-gated 4K 30fps HDR policy, 100Hz gyro 10-bit Metal Dynamic EIS & manual zoom redundancy harvesting rules, Apple Cinematic hybrid tracking (`CNObjectTracker + ViTTrack`) requirements, Route A/B parity invariants, and the 1:1 spec-to-test traceability matrix.
- **Route A (iOS 18+ / Xcode 16 SDK)**: `AVCaptureMovieFileOutput.isSpatialVideoCaptureEnabled` with custom HEVC bitrate overrides, native Apple gyro EIS, and attached Vision tracking feed (default handheld safe mode & one-tap `Apple Safe / 原廠標準`).
- **Route B (iOS 17.4+ / Xcode 15.3+ SDK)**: Simultaneous Wide + Ultra-Wide capture via `AVCaptureMultiCamSession` and `AVCaptureDataOutputSynchronizer`, real-time Metal GPU undistortion/rectification (`StereoRectify.metal`), and `AVAssetWriterInputTaggedPixelBufferGroupAdaptor` MV-HEVC encoding with full CoreMedia stereo metadata (`StereoCameraBaseline`, `HorizontalFieldOfView`, `HorizontalDisparityAdjustment`).
- **Spatialify-inspired Pro Camera & 3D Conversion UX**: Top 1-tap resolution/FPS and HDR toggles, tap-to-focus + long-press `AE/AF LOCK`, collapsible EV/Torch/Timer/Zebra/Focus Peaking drawer, `SPATIAL VIDEO` / `SPATIAL PHOTO` mode switcher, custom save destination (`Photos`, `Files`, `USB-C`), multi-select batch 3D conversion, and on-device 3D playback viewer (`Parallel`, `Cross-Eyed`, `Anaglyph`, `Wigglegram`, `Cardboard VR`).
- **Physical constraints**: Ultra-Wide f/2.2 aperture limits extreme low-light performance; sustained 4K 30fps HDR dual-camera processing raises device temperature, requiring thermal state warnings and automatic safe stop at `.critical`.
- **Cross-platform test boundary**: `CameraDuoCore` compiles and tests on Linux (devcontainer + GitHub Actions) with zero Apple UI dependencies.

## Evidence on Hand
- Cross-platform Swift 5.10 core library (`Sources/CameraDuoCore/`) and unit tests (`Tests/CameraDuoCoreTests/`, 99.33% line coverage, 100% function coverage).
- Native SwiftUI + Metal + VideoToolbox iOS app (`CameraDuoApp/`, `CameraDuo.xcodeproj`) verified compiling for `arm64` iOS 17.4+.
- Self-hosted `covpages` coverage site (`docs/covpages/`) and `ai-proxy`-verified MCP Pages (`docs/mcp.html`).
- *Absences*: Real hardware multi-cam sensor captures require a physical iPhone 15 Pro / 16 Pro; simulator captures demonstrate UI layout, states, and simulated stereo preview reticle only.

## Product Principles
1. **Optical honesty first**: Keep the viewfinder dark and unobstructed; show real bitrate, thermal, orientation, and storage telemetry without decorative noise.
2. **Native iOS precision**: Respect iOS Human Interface Guidelines—system navigation, semantic Light & Dark colors outside the viewfinder, 44pt minimum touch targets, Dynamic Type, and Reduce Motion.
3. **Landscape-native ergonomics**: Treat landscape as the primary capture layout via size classes rather than squeezing portrait chrome horizontally.
4. **Inspectable engineering**: Every optical parameter and MV-HEVC metadata tag written into the `.mov` container is transparent, verifiable, and unit-tested.

## Accessibility & Inclusion
- Full VoiceOver labels, hints, selected traits, and live slider/telemetry value announcements across all tabs.
- Dynamic Type scaling without clipping or fixed point sizes on readable text.
- `@Environment(\.accessibilityReduceMotion)` crossfade fallbacks for recording and state transitions.
- Minimum `44×44 pt` hit targets on all interactive controls.
