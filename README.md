# Camera Duo

[![Coverage](https://yongjhih.github.io/camera-duo/badge.svg)](https://yongjhih.github.io/camera-duo/covpages/)
[![MCP Pages: Connect](https://img.shields.io/badge/MCP%20Pages-Connect-238636?logo=github&logoColor=white)](https://yongjhih.github.io/ai-proxy/dashboard#add-url=https%3A%2F%2Fyongjhih.github.io%2Fcamera-duo%2Fmcp)
[![Devcontainer](https://img.shields.io/badge/devcontainer-ready-blue.svg)](.devcontainer/README.md)
[![SwiftUI](https://img.shields.io/badge/SwiftUI-iOS%2017.4%2B-F05138?logo=swift&logoColor=white)](#swiftui-ios-app)
[![Impeccable](https://img.shields.io/badge/Impeccable-iOS%20HIG%20%2B%20Web-08738a.svg)](DESIGN.md)

Open-source **SwiftUI iOS Spatial Video Studio** for **Apple Vision Pro**, engineered to unlock **4K 30fps HDR** and **1080p 60fps HDR** MV-HEVC spatial video on iPhone 15 Pro / 16 Pro—alongside official iOS 18+ spatial capture, Metal optical rectification, and Side-by-Side / Over-Under 3D export.

- **Project Site (App Showcase + Mermaid Architecture)**: [docs/index.html](docs/index.html) (`https://yongjhih.github.io/camera-duo/`)
- **SideStore / AltStore Source Feed**: [docs/source.json](docs/source.json) (`https://yongjhih.github.io/camera-duo/source.json`)
- **Live Coverage (`covpages`)**: [docs/covpages/index.html](docs/covpages/index.html) (`https://yongjhih.github.io/camera-duo/covpages/`)
- **MCP Page (WebMCP)**: [docs/mcp.html](docs/mcp.html) (`npx ai-proxy add https://yongjhih.github.io/camera-duo/mcp.html`)
- **Impeccable Product & Design System**: [PRODUCT.md](PRODUCT.md) · [DESIGN.md](DESIGN.md) · [.impeccable/design.json](.impeccable/design.json)

---

## Architecture: Route A & Route B

| Feature | Route A (Official iOS 18+ API) | Route B (Custom Multi-Cam Pipeline) |
|---|---|---|
| **Capture API** | `AVCaptureMovieFileOutput.isSpatialVideoCaptureEnabled` | `AVCaptureMultiCamSession` + `AVCaptureDataOutputSynchronizer` |
| **Max Resolution / FPS** | 1080p @ 30fps (Apple system limit on iPhone 15 Pro) | **4K @ 30fps** or **1080p @ 60fps** |
| **HDR Support** | 8-bit SDR | **10-bit HLG HDR** (`ITU_R_2020` / `ITU_R_2100_HLG`) |
| **Optical Alignment** | Automatic system rectification | **Metal Compute Shader** (`StereoRectify.metal`): Brown-Conrady undistortion, crop scale, roll & vertical rectification, convergence control |
| **MV-HEVC Encoding** | Automatic | `AVAssetWriterInputTaggedPixelBufferGroupAdaptor` + VideoToolbox (`MVHEVCVideoLayerIDs`, `StereoCameraBaseline`, `HorizontalFieldOfView`, `HorizontalDisparityAdjustment`) |
| **Min iOS** | iOS 18.0+ (auto-enabled on Xcode 16 SDK) | **iOS 17.4+** (compiles on Xcode 15.3+) |

---

## Project Layout

```text
cameraduo/
├── Package.swift                        # Cross-platform Swift 5.10 package (macOS + Linux + iOS)
├── Sources/CameraDuoCore/               # Pure Swift stereo optics, MV-HEVC metadata, storage & session state machine
├── Tests/CameraDuoCoreTests/            # XCTest suite (99%+ line coverage)
├── CameraDuoApp/                        # SwiftUI iOS App
│   ├── Capture/                         # Route A (iOS 18+) & Route B (Multi-Cam) capture engines
│   ├── Metal/                           # StereoRectify.metal compute kernels + StereoRectifier
│   ├── Encoding/                        # MVHEVCSpatialWriter (VideoToolbox MV-HEVC + spatial metadata)
│   ├── Export/                          # Stereo3DExporter (Photos sync + SBS / Over-Under 3D MP4)
│   ├── ViewModels/                      # SpatialCameraViewModel (thermal, orientation & storage guardrails)
│   └── Views/                           # SwiftUI Camera Studio, 3D Export Library, Optics & Calibration
├── CameraDuo.xcodeproj/                 # Ready-to-open Xcode project (linked to CameraDuoCore)
├── project.yml                          # XcodeGen manifest
├── scripts/
│   ├── coverage.sh                      # swift test -> llvm-cov LCOV -> docs/covpages + badge.svg
│   └── export-ipa.sh                    # Unsigned (SideStore/AltStore) or signed .ipa packager
├── .devcontainer/                       # Swift 5.10 + Node 22 + llvm-cov Linux devcontainer
├── docs/                                # GitHub Pages root: landing page, covpages/, mcp.html, web/
└── .github/workflows/                   # covpages CI + macOS iOS Xcode build CI
```

---

## SwiftUI iOS App & `.ipa` Packaging

### Run on iPhone 15 Pro via Xcode
1. Open `CameraDuo.xcodeproj` in Xcode 15.3+ (or Xcode 16+ to enable Route A iOS 18 APIs).
2. Select your Apple ID / Team under **Signing & Capabilities** (`dev.cameraduo.app`).
3. Connect iPhone 15 Pro / 16 Pro and click **Run** (`⌘R`).

### Build `.ipa` (Auto-Sign When Available + Git Tag Release)
```bash
# Auto-detects Apple signing identity in keychain (能簽就簽);
# falls back to ad-hoc unsigned .ipa ready for SideStore / AltStore if none is installed.
./scripts/export-ipa.sh
# Outputs: build/CameraDuo.ipa + build/CameraDuo.ipa.sha256

# Trigger GitHub Release with attached CameraDuo.ipa + SHA-256:
git tag -a v1.0.0 -m "Release v1.0.0"
git push origin v1.0.0
```

- `.github/workflows/release-ipa.yml` automatically signs `CameraDuo.ipa` when `APPLE_CERTIFICATE_BASE64`, `APPLE_CERTIFICATE_PASSWORD`, `APPLE_PROVISIONING_PROFILE_BASE64`, and `APPLE_TEAM_ID` secrets are configured, or falls back seamlessly to a SideStore/AltStore-ready `.ipa` and attaches it to the GitHub Release.
- `.github/workflows/ios-build.yml` uploads `CameraDuo-unsigned-ipa` as a workflow artifact on every push and pull request.

---

## In-App MCP Service & In-App MCP Pages (Live AI Device Control)

Open **Optics → AI Agent Control** inside Camera Duo on your iPhone to start the embedded `Network.framework` (`NWListener`) server on port `8790`:

- **MCP Streamable HTTP Service**: `POST http://<iphone-ip>:8790/mcp` (JSON-RPC 2.0, protocol `2025-03-26`, Bearer token protected)
- **In-App MCP Page**: `GET http://<iphone-ip>:8790/mcp.html` (serves vendored WebMCP modules from the `.app` bundle; connect with `npx ai-proxy add http://<iphone-ip>:8790/mcp.html`)
- **Live AI Control Tools (13 Tools + 5 Resources)**:
  - Read-only: `get_camera_state`, `list_capture_profiles`, `list_recorded_clips`, `get_calibration`, `get_dockkit_status`
  - Live Control: `select_capture_profile`, `set_viewfinder_controls` (EV / Torch / Timer / Zebra / Focus Peaking / AE-AF Lock / Save Destination), `update_stereo_calibration`, `start_recording`, `stop_recording`, `export_clip_3d`, `set_dockkit_tracking`, `control_dockkit_gimbal`

## In-App AI Chat & Apple DockKit (Insta360 Flow 3 Pro NFC)

- **AI Copilot Tab (`AIChatView`)**: Chat directly inside the iOS app in Chinese or English to switch 4K HDR presets, adjust EV/calibration, control DockKit gimbal tracking, or start/stop recording—works **100% offline** via the built-in MCP engine or connects to any OpenAI-compatible / `ai-proxy` `/v1/chat/completions` endpoint.
- **Apple DockKit Protocol (`DockKitGimbalController`)**: Tap iPhone onto an NFC DockKit gimbal such as **Insta360 Flow 3 Pro** to link:
  - Physical gimbal shutter button → Start / Stop 4K HDR Spatial Video recording
  - Tap-to-focus on viewfinder → Lock DockKit subject tracking (`selectSubject(at:)`)
  - Framing presets (`Auto`, `Center`, `Left Third`, `Right Third`) & Recenter / Wakeup animations
  - Stereo-safe angular velocity caps (`setLimits`) preventing excessive pan speed for comfortable Apple Vision Pro viewing

---

## Unit Tests, E2E Self-Test Gate & `covpages`

Run the full automated self-test gate (**CameraDuoCore** unit + concurrency + orientation/horizon/form-factor tests, **CameraDuoAppTests** live MCP / StereoPair HEIC / MV-HEVC / 3D SBS export integration tests, **CameraDuoUITests** XCUITest E2E, `impeccable detect`, and `ai-proxy doctor`):

```bash
# Full Simulator + Coverage + Impeccable + MCP Pages self-test gate
./scripts/self-test.sh

# Include connected physical iPhone 15 Pro hardware MV-HEVC + dual-camera + E2E pass
./scripts/self-test.sh --device

# Coverage & covpages only
./scripts/coverage.sh
```

---

## MCP Pages (`ai-proxy`)

Camera Duo publishes a zero-backend **MCP Page** at `docs/mcp.html` with vendored WebMCP client modules in `docs/web/`:

- `list_capture_profiles` — Inspect Route A & Route B capture presets and bitrates
- `estimate_storage_and_bitrate` — Compute file sizes and remaining recording time
- `compare_spatial_hardware` — Benchmark URSA Cine Immersive, Canon Dual Fisheye, and iPhone workflows
- `compute_stereo_rectification` — Convert optical parameters into CoreMedia MV-HEVC metadata units
- `get_coverage_summary` — Read live Swift test coverage from `docs/covpages/covpages-data.json`

Connect locally:
```bash
npx ai-proxy add https://yongjhih.github.io/camera-duo/mcp.html
ai-proxy doctor --dir docs
```

---

## Devcontainer

Open the repository in VS Code or GitHub Codespaces using `.devcontainer/devcontainer.json` (Swift 5.10, Node.js 22, `llvm-cov`, GitHub CLI, Swift & Coverage Gutters extensions pre-installed). See [.devcontainer/README.md](.devcontainer/README.md).
