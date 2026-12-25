# Camera Duo — Engineering Specifications, Optical Invariants & Test Traceability

> **Primary Mission**: Bring **Apple Cinematic-grade subject focus tracking (跟焦) + continuous tracked exposure metering (跟隨測光)** to iOS Spatial Video while honoring Apple's native spatial stabilization guardrails (`1080p 30fps SDR` Route A by default handheld; auto-unlocking Route B `4K 30fps 10-bit HLG HDR` only on DockKit gimbal or explicit user tap when steady).

This document is the **canonical specification** for Camera Duo's Spatial 3D capture, Dynamic EIS, Apple Cinematic tracking, Route A / Route B parity, and automated E2E verification. Every architectural rule below exists to solve a concrete optical, thermal, or AVFoundation/Metal failure mode and maps directly to automated regression tests so future changes never drift.

---

## 1. Apple Native Spatial Guardrails & DockKit-Gated 4K 30fps HDR

### Rationale
On iPhone 15 Pro, the Ultra-Wide sensor (12 MP, f/2.2, no OIS) must be cropped ~2× (~3 MP effective) to match the Wide sensor (48 MP, f/1.78, Sensor-Shift OIS). Apple locks native Spatial Video to `1080p 30fps SDR` to guarantee 1:1 Ultra-Wide pixel sampling, large handheld EIS margins, zero HDR binocular noise rivalry, and 20–30 minute outdoor thermal endurance.

### Invariants
- **SPEC-1.1 (Handheld Default Safety)**: When undocked (`!dockKitState.isDocked`) and Smart Auto is active (`isAutoQualityEnabled == true`), Camera Duo defaults conservatively to **Apple Native `1080p 30fps SDR`** (`Route A`, `.routeANative1080p30`, native Apple gyroscope EIS).
- **SPEC-1.2 (DockKit Auto-Unlock 4K 30 HDR)**: The moment `DockAccessoryManager.shared.accessoryStateChanges` reports `.docked` (e.g., Insta360 Flow 3 Pro) while idle in Smart Auto, Camera Duo automatically unlocks **`4K 30fps 10-bit HLG HDR`** (`Route B`). Undocking while idle returns safely to `1080p 30fps SDR` (never interrupting an active recording).
- **SPEC-1.3 (Manual Override Always Preserved)**: Users may manually select `4K 30fps HDR`, `1080p 60fps HDR`, or toggle HDR while handheld at any time; manual selection exits Smart Auto and engages our 10-bit Metal Dynamic EIS guardrails.
- **SPEC-1.4 (One-Tap "原廠標準 / Apple Safe" Mode)**: Toggling `isAppleNativeGuardrailMode` enforces Apple's exact limits (`1080p 30fps SDR` Route A native EIS, `1.0×` zoom lock in Spatial 3D including Portrait → Landscape rotation, framing Auto-Zoom forced OFF) while keeping **ONLY** our Apple Cinematic subject tracking + tracked focus/metering + DockKit follow active. Relaunch fallback on pre-iOS 18 hardware uses SDR (never HDR).

---

## 2. 100Hz Gyro Stereo-Locked Metal Dynamic EIS & Zoom Redundancy Harvesting

### Rationale
Independent per-lens iOS EIS (`.standard` on both Wide and Ultra-Wide in `AVCaptureMultiCamSession`) causes Vision Pro **Stereo Swimming** (left/right drift) and double-cropping (~21% loss). Instead, Spatial 3D uses a single 100Hz CoreMotion quaternion stream driving identical homographies on both eyes inside one Metal Command Buffer.

### Invariants
- **SPEC-2.1 (10-bit HLG HDR + 8-bit YUV + BGRA Single-Pass Metal)**: `StereoRectifier` supports `420YpCbCr10BiPlanarVideoRange` (`.r16Unorm` Y + `.rg16Unorm` UV), `420YpCbCr8BiPlanar*` (`.r8Unorm` / `.rg8Unorm`), and `32BGRA` (`.bgra8Unorm`) in one Command Buffer (`stabilizeLeftEye` + `rectifyRightEye`).
- **SPEC-2.2 (Color Attachment & GPU Memory Safety)**: Pooled destination `CVPixelBuffer`s MUST receive `CVBufferPropagateAttachments(src, dst)` (preserving `BT.2020 / ITU_R_2100_HLG` color tags so Left/Right gamma stays identical), and `CVMetalTextureCacheFlush(cache, 0)` MUST run after `waitUntilCompleted()` to prevent IOSurface leaks on long 4K clips.
- **SPEC-2.3 (Aspect-Safe 16:9 Roll & Landscape Gyro Axes)**:
  - Roll rotation in `StereoRectify.metal` scales `x * aspect` before rotating and divides by `aspect` afterward (zero 16:9 parallelogram shear).
  - CoreMotion device-frame residuals (Portrait `X=right, Y=up, Z=out`) are mapped via `SpatialDynamicEISController.mapDeviceResidualToSensorAxes(euler:orientation:)` so `landscapeLeft`, `landscapeRight`, and `portrait` cancel tremor in the exact physical direction.
- **SPEC-2.4 (Zero Double-EIS in Spatial 3D)**: In Spatial 3D mode, Apple's per-connection `preferredVideoStabilizationMode` MUST be `.off` on Route B; Apple `.standard` ISP EIS is enabled only in 2D single-lens Portrait mode (and in Route A Native mode).
- **SPEC-2.5 (DockKit-Only Auto Route B + Non-Intrusive 4s Steady Prompt)**:
  - **`.dockedPro`** (`DockKit .docked`): ONLY condition that auto-activates Route B (`4K 30fps 10-bit HLG HDR`); keeps EIS strictly within **`3%–5%`** (`1.03×...1.05×`, never exceeding `1.05×`) to maximize 4K pixels.
  - **`.handheldSafe`** (default undocked): Route A Apple Native `1080p 30fps SDR` by default; gyro stillness NEVER auto-switches Route B or silently alters EIS crop. When undocked on Route A and completely steady (`< 0.025 rad/s` for `>= 4.0s`), surface a gentle 1-tap HUD pill (`畫面穩定 · 一鍵切 4K HDR`) so the user decides explicitly. If the user manually selects Route B handheld, Metal Dynamic EIS runs smoothly at `10%–14%` (2nd-order critically damped spring `attackTau = 0.22s`, `releaseTau = 2.4s`, `0.28 rad/s` deadband, C∞ `tanh` soft-knee boundary).
  - **SPEC-2.5b (Single-Fire Subject-Area Focus Reset)**: `AVCaptureDevice.subjectAreaDidChangeNotification` resets focus to center ONCE ONLY after an explicit tap-to-focus (`hasPendingTapFocusReset`), never repeatedly firing `applyOpticalControls` during gentle handheld motion.
- **SPEC-2.6 (Manual Zoom-In Redundancy Harvesting)**:
  - `SpatialZoomStabilizationSplit` splits manual zoom (`userZoom > 1.0`) as `hardwareSensorZoom = max(1.0, effectiveOutputZoom / requiredEISScale)`.
  - When `userZoom >= requiredEISScale` (e.g. `1.5×`, `2.0×`), `extraZoomAddedForEIS == 1.0` (**100% FREE stabilization**, zero stacked crop), allowing up to **`18%`** (`1.18×`) under heavy handheld shake.
  - `StereoCalibrationProfile.makeShaderUniforms` MUST allow `eisScale` up to `maxHarvestedManualZoomEISScale` (`1.18`), matching the ISP split 1:1. Stopping Route B recording restores `videoZoomFactor` back to full user zoom.
- **SPEC-2.7 (DockKit Physical Follow Without Auto-Zoom)**: `SubjectTrackerState.autoZoomEnabled` defaults strictly to `false` and framing Auto-Zoom is disabled in Spatial 3D. When mounted on a DockKit gimbal (`.docked`), locking onto a target automatically drives physical Pan/Tilt gimbal follow (`autoFollowDockKit = true`) to keep the target framed purely via motor motion without relying on digital Auto-Zoom; handheld (undocked) performs Cinematic focus + exposure metering with zero auto-framing crop.

---

## 3. Apple Cinematic Hybrid Subject Tracking & DockKit S-Curve Damping

### Rationale
Apple's native `Cinematic.CNObjectTracker` runs in 3.5–5.4 ms/frame on Metal+ANE, scales naturally across Z-depth, and returns `nil` cleanly on occlusion or pure background (0% yellow-shirt hijack), but terminates a track once occluded and requires native landscape sensor orientation.

### Invariants
- **SPEC-3.1 (Native Landscape Sensor Space)**: `CNObjectTracker` and `ViTTrack` MUST ALWAYS run in native camera sensor landscape orientation (`.up`, width > height); only normalized rects are converted via `orientedToSensor` / `sensorToOriented`.
- **SPEC-3.2 (Neutral Disparity — No Uncalibrated Software SAD)**: Feed neutral constant `1.0` `DisparityFloat16` into `CNObjectTracker`; never feed uncalibrated software SAD disparity (which inverts smooth foreground objects vs textured backgrounds).
- **SPEC-3.3 (Immutable Frame-1 Re-Acquire & Honest UI)**: When `CNObjectTracker` returns `nil`, immutable Frame-1 `ViTTrack` searches in background via 2D 5-point re-acquire while UI renders a dashed orange `"搜尋中"` reticle; once verified, `CNObjectTracker.startTracking` re-locks seamlessly.
- **SPEC-3.4 (0ms Instant Brake, 1.25s Occlusion AF Freeze & Continuous Pinned AE/AF)**:
  - On occlusion/drop, DockKit velocity brakes in `0ms` (`resetDockKitVelocityDamper()` + `stopVelocityImmediately()`) and lens focus freezes transiently for up to `1.25s` (`OcclusionFocusFreezePolicy`) to prevent background focus pumping.
  - During active pinned tracking (`trackFocusAndExposure`), both Route A and Route B MUST stay in `.continuousAutoFocus` and `.continuousAutoExposure` (never freezing stationary targets in one-shot `.autoFocus`/`.autoExpose`).
- **SPEC-3.5 (Jerk-Limited S-Curve DockKit Damper)**: `SpatialDockKitVelocityDamper` shapes pan/tilt acceleration with jerk-limited S-curve smoothing (`95°/s²` in Spatial 3D to prevent Wide vs Ultra-Wide rolling-shutter skew; `240°/s²` in 2D) while preserving `0ms` hard brake on `resetToZero()`.
- **SPEC-3.6 (Zero Full-HUD Re-Render Isolation)**: Moving 15–25 Hz tracking box coordinates update `TrackingOverlayStore` ONLY (`0` `SpatialCameraViewModel.objectWillChange` emissions per frame).

---

## 4. Optical, Color, Thermal, MV-HEVC & Route A/B Parity Invariants

### Invariants
- **SPEC-4.1 (Route A Native Spatial MV-HEVC, SDR Color Space & Active Preview Layer Metering)**:
  - **Apple Spatial Video Stabilization Invariant (`AVCaptureFileOutput.h`)**: Route A MUST set `session.sessionPreset = .inputPriority`, select a format where `isSpatialVideoCaptureSupported == true`, set `movieOutput.connection(with: .video)?.preferredVideoStabilizationMode` to `.cinematicExtendedEnhanced` / `.cinematicExtended` / `.cinematic` (NEVER `.standard`, which disables `movieOutput.isSpatialVideoCaptureSupported` and silently records 2D!), commit Pass 1 so `activeVideoStabilizationMode` resolves, then activate `movieOutput.isSpatialVideoCaptureEnabled = true` in Pass 2 without overwriting Apple's native MV-HEVC `outputSettings` with plain 2D `.hevc`. Zoom factors MUST clamp against `device.maxAvailableVideoZoomFactor` when spatial video is enabled.
  - Route A restricts `.builtInDualWideCamera` constituent switching on BOTH preview (`dualWide.setPrimaryConstituentDeviceSwitchingBehavior(.restricted, restrictedSwitchingBehaviorConditions: [])`) and recording (`movieOutput.setPrimaryConstituentDeviceSwitchingBehaviorForRecording(.restricted, restrictedSwitchingBehaviorConditions: [])`) so close targets entering/exiting or tracked AF/AE updates NEVER trigger Auto-Macro Wide↔Ultra-Wide lens jumps (19.2 mm horizontal shift & angle change!).
  - Route A selects an 8-bit `420v/420f` spatial format when `!preferHDR` with explicit `.P3_D65`/`.sRGB` color space, native YUV `videoOutput.videoSettings = nil` (never forced `32BGRA`), and clean center-weighted continuous AE/AWB on configure.
  - Route A converts tap/tracking points via the LIVE `routeALayer` (`layer.connection?.isActive == true`), never a disconnected Route B layer.
  - Route A separates `previewRotationAngle` (`90°` for portrait-locked window) from `recordingRotationAngle` (`movieOutput`).
  - Route A dynamically toggles `movieOutput.isSpatialVideoCaptureEnabled` ON only during Landscape 3D Spatial Video (where iOS locks FOV to `1.0×` stereo pair and `CameraStudioView` hides the zoom wheel) and OFF during Portrait 2D Video & Photo modes (unlocking full `0.5×–3×` Dual-Wide optical/pinch zoom).
- **SPEC-4.2 (Route A Feature Parity)**: On Route A default startup, Still Photo capture (`captureSpatialPhoto()`), Apple Watch preview (`onPreviewBufferForWatch`), MCP `latestPreviewJPEG()`, Focus Lock `currentLensPosition()`, ambient exposure metrics, Cinema manual Shutter/ISO/WB, and `virtualDeviceSwitchOverVideoZoomFactors` zoom mapping MUST all function cleanly without requiring Route B.
- **SPEC-4.3 (Route B Thread Safety & Color Integrity)**:
  - `RouteBMultiCamCaptureEngine` guards cross-queue state (`isSpatialRecordingActive`, `isPreviewingUltraWide`, `lastRequestedZoomFactor`, `_latestDynamicEIS`) with `NSLock` (zero unsynchronized reads of `writer` on `sessionQueue`).
  - Route B SDR explicitly clears `automaticallyAdjustsVideoHDREnabled = false` and `isVideoHDREnabled = false`.
  - Apple Log (`preferAppleLog == true`) MUST NOT be falsely tagged with `AVVideoTransferFunction_ITU_R_2100_HLG`.
  - Stereo AWB lock (`syncWideWhiteBalanceToUltraWide`) is preserved on Ultra-Wide during Spatial 3D recording and is not overwritten by `applyOpticalControls`.
- **SPEC-4.4 (MV-HEVC 1s IDR, Thermal Bitrate Guard & Pause/Resume)**:
  - `MVHEVCSpatialWriter` sets `MaxKeyFrameInterval = frameRate` and `MaxKeyFrameIntervalDuration = 1.0` for crisp Pause/Resume & Vision Pro scrubbing, with strictly monotonic PTS subtraction across any number of Pause/Resume cycles.
  - `ThermalBitrateGuard` scales bitrate `.serious` → `65%`, `.critical` → `50%` (minimum `12 Mbps`) to preserve 4K 30fps HDR resolution under DockKit MagSafe + 4K heat.
  - While paused, Video/Photo mode switcher stays locked while zero-drop in-recording still capture remains enabled.
- **SPEC-4.5 (Spatial 3D Non-Blocking Safety Alerts & UI Standards)**:
  - `SpatialSafetyMonitor` alerts gently in Spatial 3D on: Ultra-Wide `ISO > 1000` sustained `>= 2.0s` in HDR, tracked subject `< 0.8m` (oversized box), and handheld high gyro shake (`>= 0.85 rad/s`); silent in 2D Portrait.
  - All interactive controls meet `44×44 pt` minimum hit targets, use `CameraDuoTokens.accent` (optical teal) as the single active voice, scale with Dynamic Type without clipping, and render live numeric telemetry with `.monospacedDigit()`.
- **SPEC-4.6 (Always-On Display OLED Viewfinder Blackout, Full-Screen Camera Navigation & Touch-Free Wake)**:
  - **Full-Screen Camera-First Navigation (Zero Persistent Bottom TabBar)**: `CameraStudioView` fills 100% edge-to-edge screen without a permanent bottom `TabView` bar (reclaiming ~80pt viewfinder height and eliminating idle↔recording safe-area jump). Low-frequency secondary screens (`LibraryExportView`, `AIChatView`, `CalibrationSettingsView`) open as native sheets with automatic camera hardware suspend/resume via the bottom-left preview thumbnail (instant preview + 1-tap `Library`, or direct Library when empty) and a single compact top-right `⋯` Liquid Glass menu (hidden while recording/paused).
  - **Zero-Conflict Long-Press HUD Tooltips**: All non-conflicting circular HUD controls (Flash, Resolution/FPS, HDR, Vision Pro 3D posture, OLED Blackout `eye.slash`, Thermal/Quality forecast, Focus Lock, Pro Tools, Timer, Pause/Resume, In-Recording Still Photo) support 0.4s long-press to display a localized floating Liquid Glass tooltip card (auto-dismissing after 4s or on tap) without triggering the button's tap action.
  - Unified 3-stage power-saving transition (`.awake` → `.dimming` smooth prelude dim → `.alwaysOn` pure `#000000` OLED LTPO 1Hz): idle preview dims smoothly at 15s then enters `.alwaysOn` at 20s (reset on any user touch); recording auto-cooling dims at 8s then enters `.alwaysOn` at 12s; paused sleep dims at 4s then enters `.alwaysOn` at 7s; 1-tap `eye.slash` glides smoothly into `.alwaysOn`.
  - In `.alwaysOn`, hides all `AVCaptureVideoPreviewLayer`s (`isHidden = true`, zero `AVCaptureSession` mutations), halts 60/120Hz HUD animations, suppresses 25Hz tracking overlay + 20–30Hz motion HUD publishes, and quantizes timer updates to `1Hz`.
  - Preserves **1:1 identical button layout & coordinates** as `bottomShutterDeck` / `landscapeStudioLayout` (Pause/Resume left, Stop/Start center, Still Photo/Wake right — 0 pt shift!) rendered as ultra-thin low-luma AOD hairline strokes alongside the anti-burn-in `● 00:12` tally timer.
  - **Edge Vertical HUD Preview Brightness Slider (`0%–100%`)**: Ultra-slim `26×148pt` vertical Liquid Glass bar (`44pt` touch width) tucked cleanly along the viewfinder side edge (plus Thermal card & Settings), keeping center framing & zoom wheel 100% unobstructed during idle & recording; scales OLED preview dimming & screen brightness without altering camera exposure; dragging to bottom (`0%`) enters `.alwaysOn`, waking restores prior non-zero brightness.
  - **In-App MCP Service & MCP Pages (Default ON + Client-Triggered Biometric Authorization)**: `CameraDuoMCPServer` auto-starts on launch (persisted in `UserDefaults`, `POST /mcp` JSON-RPC 2.0, `GET /mcp.html` WebMCP Page with bundled `web/*.mjs`, and `POST /api/v1/authorize`). **No pre-unlock or manual token is required inside the app**: external AI clients inspect live state/preview immediately, and the first client write request (or `request_write_unlock` / `POST /api/v1/authorize`) wakes OLED blackout and triggers native Face ID / Touch ID (`LAContext.deviceOwnerAuthentication`) showing the caller's name & IP (`clientInfo.name` / `X-Client-Name` / remote IP) to grant a revocable 15-minute write lease (with optional legacy Bearer token collapsed under Advanced and concealed behind Face ID).
  - **In-App AI Copilot Multi-Provider Integration (Gemini, Claude, LiteLLM, OpenAI/ai-proxy, Offline)**: Supports native Google Gemini (`generateContent` + `functionDeclarations`), native Anthropic Claude (`/v1/messages` + `tool_use`), LiteLLM Proxy (`/v1/chat/completions` + `tool_calls`), and OpenAI/`ai-proxy` endpoints with live on-device MCP tool execution, Keychain-encrypted API key storage, 1-tap model presets, and connection test.
  - **Touch-Free Wake**: 100Hz IMU double-knock on phone back / gimbal (`DoubleKnockWakeDetector`, default **ON**, zero audio noise, walking/shake-immune); 5-gate anti-wind close-range double-puff blow-to-wake (`BlowWakeDetector`, default **OFF** opt-in, rejects ambient air/wind/speech/claps).

---

## 5. Automated Test-Case Traceability Matrix

| Spec ID | Invariant Verified | Enforcing Test Case | Location |
| --- | --- | --- | --- |
| SPEC-1.1, 1.2 | Undocked default = Apple Native 1080p30 SDR; DockKit auto-unlocks 4K30 HDR | `testSmartAutoCapturePolicyLightAndThermalStepDown` & `testAppleNativeGuardrailModeOneTapEnforcesNativeLimitsAndPreservesCinematicTracking` | `Tests/CameraDuoCoreTests/ThermalAndL10nTests.swift`, `CameraDuoAppTests/CameraDuoAppIntegrationTests.swift` |
| SPEC-1.4, 2.7 | One-tap Apple Safe 1080p30 SDR + `1.0×` zoom lock + Auto-Zoom OFF + Cinematic tracking ON | `testAppleNativeGuardrailModeOneTapEnforcesNativeLimitsAndPreservesCinematicTracking` | `CameraDuoAppTests/CameraDuoAppIntegrationTests.swift` |
| SPEC-2.1, 2.2 | 10-bit HLG HDR BiPlanar YUV (`r16Unorm`/`rg16Unorm`) & BGRA Metal EIS valid non-zero planes | `testStereoRectifier10BitHLGHDRAndBGRADynamicEISProducesValidNonZeroPlanes` | `CameraDuoAppTests/CameraDuoAppIntegrationTests.swift` |
| SPEC-2.3 | Quaternion SLERP, 100Hz PTS interpolation & landscape gyro axis sign mapping | `testGyroQuaternionSLERPAndEulerRoundTrip`, `testPTSSLERPInterpolationFrom100HzRingBuffer`, `testLandscapeGyroAxisMappingCancelsHorizontalAndVerticalShake` | `Tests/CameraDuoCoreTests/SpatialDynamicEISTests.swift` |
| SPEC-2.5 | Docked `<= 5%`, handheld `10%–14%`, 4s steady 1-tap Route B prompt (never auto-switching), smooth undock & zero gentle-sway twitch | `testDockedSteadyVsHandheldVsHeavyShakeHardCeiling14Percent`, `testAsymmetricFastAttackAndSlowAntiBreathingRelease`, `testSteadyStillnessSuggestsRouteB4KPromptWithoutAutoSwitchingPolicyAndSmoothUndock`, `testDockedProEISNeverExceeds5PercentCeiling`, `testGentleHandheldSwayProducesZeroCropTwitchAndSoftKneeBoundary` | `Tests/CameraDuoCoreTests/SpatialDynamicEISTests.swift` |
| SPEC-2.6 | Manual zoom-in redundancy harvested 100% free (up to 18%) & GPU uniform unclipped at `1.18` | `testManualZoomInRedundancyIsHarvestedForFreeStabilization`, `testStereoRectifyUniformsCarryStereoLockedEISFields` | `Tests/CameraDuoCoreTests/SpatialDynamicEISTests.swift` |
| SPEC-2.3, 2.5, 2.6 | Real pixel-centroid jitter reduced `>= 45%` under FakeCamera simulated walk shake | `testFakeCameraSimulatedShakeDrivesDynamicEISStabilizesPixelsAndSwitchesPoliciesE2E` | `CameraDuoAppTests/CameraDuoAppIntegrationTests.swift` |
| SPEC-3.1–3.6 | 5-phase plushie tracking (Pan, Z-zoom, Occlusion brake + AF freeze, Re-entry, 0% false lock) + 0 HUD re-renders | `testFakeCameraRealVisionStressPlushiePipelineAndHUDIsolationE2E` & `./scripts/tracking-e2e-benchmark.sh` | `CameraDuoAppTests/CameraDuoAppIntegrationTests.swift`, `scripts/tracking-e2e-benchmark.sh` |
| SPEC-3.5 | Jerk-limited S-curve DockKit acceleration cap (`95°/s²` 3D vs `240°/s²` 2D) + `0ms` reset | `testSpatialDockKitVelocityDamperCapsAccelerationAndBrakesInstantly` | `Tests/CameraDuoCoreTests/SpatialDynamicEISTests.swift` |
| SPEC-4.4 | Thermal bitrate scaling (`.serious` 65%, `.critical` 50%, 12 Mbps floor) | `testThermalBitrateGuardPreserves4KResolutionWhileCuttingBitrate` | `Tests/CameraDuoCoreTests/SpatialDynamicEISTests.swift` |
| SPEC-4.4 | Paused recording locks mode & allows zero-drop still capture | `testPausedRecordingLocksModeAndAllowsStillSpatialPhotoE2E` | `CameraDuoUITests/CameraDuoE2EUITests.swift` |
| SPEC-4.5 | Spatial 3D safety alerts (UW ISO > 1000 >= 2s, close `< 0.8m`, high shake, 2D silent) | `testSpatialSafetyMonitorLowLightSustainCloseSubjectAnd2DSilence` | `Tests/CameraDuoCoreTests/SpatialDynamicEISTests.swift` |
| SPEC-4.6 | 1-tap OLED AOD Blackout (LTPO 1Hz, Pause/Resume/Stop, 100Hz double-knock default ON, 5-gate blow opt-in OFF) | `testViewfinderBlackoutPowerSavingHidesPreviewPreservesRecordingAndTrackingAndWakesInstantly`, `BlackoutWakeDetectorsTests` | `CameraDuoAppTests/CameraDuoAppIntegrationTests.swift`, `Tests/CameraDuoCoreTests/BlackoutWakeDetectorsTests.swift` |
