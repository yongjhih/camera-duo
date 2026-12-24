# iOS On-Device Object Tracking, Segmentation & Depth Models Research (Camera Duo)

> **Date**: 2026-12-24  
> **Target Hardware & Workload**: iPhone 15 Pro / 16 Pro (A17 Pro / A18 Pro, 16-core Apple Neural Engine) running **simultaneous Dual-Cam `AVCaptureMultiCamSession` (4K 30fps / 1080p 60fps 10-bit HLG MV-HEVC)** + **Apple DockKit motorized gimbal tracking**.  
> **Primary Constraint**: Dual-Cam ISP + 10-bit MV-HEVC encoding already consumes ~4–5 W and ~0.85–0.95 of `AVCaptureMultiCamSession.hardwareCost`. Any tracking / depth / vision pipeline **must** stay ANE-resident, avoid LiDAR VCSEL laser overhead, and keep incremental power draw **< 0.5 W** so continuous spatial recording stays cool.

---

## 1. Executive Summary & Top Recommendations

| Priority | Recommended Architecture | Added IPA Size | Latency (A17 Pro ANE) | Thermal / Power | Why It Fits Camera Duo |
| :--- | :--- | :---: | :---: | :---: | :--- |
| **Tier 1 (Best Overall — Ultra-Low Power)** | **`ViTTrack` (OpenCV Zoo `vittrack_2023sep` -> CoreML FP16)** + **`VNGenerateForegroundInstanceMaskRequest` + `VNDetectHumanHandPoseRequest` (on-demand)** + **HSV+Luma Re-ID** | **~0.7–1.0 MB** | **~2–4 ms** (25–30 Hz tracker) | **Very Low (~0.15–0.3 W)** | Vision-Transformer cross-attention handles plushie rotation, clear-bag glare & rapid motion vastly better than KCF (`VNTrackObjectRequest`), outputs reliable occlusion confidence, and adds < 1 MB to the IPA. |
| **Tier 2 (Optional Deep Re-ID / Depth Upgrade)** | Tier 1 + On-Demand Downloadable **`MobileCLIP-S0` Image Encoder** (INT8 ~11 MB) and/or **`DepthAnythingV2Small` (INT8 ~25 MB)** at 2 Hz rescue only | **+11–25 MB** (on-demand) | **1.5 ms** (CLIP) / **17.4 ms** (Depth @ 2 Hz) | **Low (~0.3–0.5 W)** | True semantic Re-ID across 90°–180° turns & dense monocular depth separation without LiDAR `hardwareCost` penalty. |
| **Avoid for 4K Multi-Cam** | **LiDAR `AVCaptureDepthDataOutput`**, **SAM 2 Tiny**, **MobileSAM**, continuous **EdgeTAM** | 0–150 MB | 16–1000 ms | **High (> 1.0–2.5 W)** | LiDAR breaks Dual-Cam `hardwareCost <= 1.0` & adds VCSEL laser heat; SAM 2 / MobileSAM stall or fall back to GPU/CPU. |

---

## 2. Comprehensive Comparison of Available On-Device Vision / Tracking / Depth Tools

### A. Apple First-Party Frameworks (0 MB Bundle Size, Built Into iOS 17.4–26)

Verified directly against Xcode iOS SDK `Vision.framework` (`arm64e-apple-ios.swiftinterface`) and `DockKit.framework`:

| API / Tool | Model Type | Latency (iPhone 15 Pro) | Power / Thermal | Strengths | Limitations on Plushies / Arbitrary Objects |
| :--- | :--- | :---: | :---: | :--- | :--- |
| **`VNTrackObjectRequest` / `TrackObjectRequest`** (`.accurate`) | Correlation filter / lightweight template tracker | ~2–3 ms | **Minimal** | 0 MB, runs at 25–30 Hz with almost zero heat. | Memorizes Frame-1 2D pixel appearance; drops on 30°–90° rotation, glossy plastic-bag glare, motion blur, or fast edge motion. |
| **`VNGenerateForegroundInstanceMaskRequest`** (iOS 17+) | ANE Neural Monocular Depth + Foreground Instance Segmentation | ~20–40 ms (at 512 px) | **Low** (at 1–3 Hz on-demand) | Cleanly separates foreground items from cluttered desks, keyboards & laptops. | Merges touching items (e.g., **hand holding a plushie** becomes one `1.00×0.33` blob unless split by hand mask or sliding windows). |
| **`VNDetectHumanHandPoseRequest`** (iOS 14+) | ANE 21-keypoint hand skeleton | ~3–5 ms | **Very Low** | Precisely locates user's fingers/palm so we can **subtract the hand** from foreground masks when holding a plushie/bottle! | Only detects hands, not objects. |
| **`VNGenerateImageFeaturePrintRequest` (Rev 2)** (iOS 17+) | ANE Image Embedding | ~4–5 ms / crop | **Very Low** | Built-in, fast semantic confirmation. | Trained for whole-scene photo similarity, not 90°-rotated fine-grained toy Re-ID (empirical test on rotated plushie screenshots: `0.91` vs desk `0.83`). |
| **`TrackOpticalFlowRequest`** | Dense pixel motion vectors | ~4–8 ms (`.low`) | **Low-Moderate** | Smooth frame-to-frame motion prediction under blur. | No object identity; drifts across occlusion. |
| **`DockKit` System Tracking** | System Face/Body gimbal tracker | OS-managed | **Minimal** | Zero app CPU/ANE load for humans. | Humans only (`setSystemTrackingEnabled(true)`); arbitrary objects/plushies require custom `accessory.track([Observation], cameraInformation:)`. |

---

### B. Dedicated Lightweight Neural Single-Object Trackers (CoreML `.mlpackage` on ANE)

Purpose-built neural networks designed specifically for **arbitrary class-agnostic single-object tracking (SOT)** — tap *any* toy, figurine, plushie, bottle, or package and track it continuously across rotation, deformation, and lighting changes:

| Model | Architecture | Size (CoreML FP16 / ONNX) | Latency (iPhone 15 Pro ANE) | Power / Thermal | Accuracy & Occlusion Robustness |
| :--- | :--- | :---: | :---: | :---: | :--- |
| **`ViTTrack`** (`opencv_zoo/object_tracking_vittrack_2023sep.onnx`) | Tiny Vision Transformer (203 ONNX nodes, Opset 14; 128×128 template + 256×256 search) | **~714 KB** (~0.7 MB!) | **~1.5–4 ms** | **Very Low** | **Best efficiency-to-accuracy ratio.** Transformer cross-attention handles plushie rotation, glare & blur far better than KCF/NanoTrack, and gives **sharp, truthful confidence drops** on occlusion for clean Re-ID handoff. |
| **`NanoTrack v3`** (`HonglinChu/SiamTrackers`) | Lightweight Siamese CNN (ShuffleNetV2-style backbone + neckhead, ~541K params) | **~2.5–3.4 MB** (~1.5 MB FP16) | **~2–4 ms** | **Very Low** | Pure Conv2D maps 100% to ANE. Slightly weaker than ViTTrack under heavy blur/glare; confidence score tends to stay artificially high (~0.9) when occluded. |
| **`MixFormerV2-S`** | Unified Transformer backbone + mixed attention | **~12–20 MB** (FP16/INT8) | **~6–12 ms** | **Low-Moderate** | Strong long-range tracking, requires careful static-shape `coremltools` export to avoid CPU fallback. |
| **Full ViT-B Tracker (INT8)** | Heavy ViT-Base | ~90 MB (INT8), ~140 MB RAM | ~18 ms | **Moderate** | High accuracy, but large bundle & memory footprint alongside 4K HDR Multi-Cam. |

---

### C. Depth Detection & Stereo Depth Options

| Depth Method | Hardware / Model | Latency | Power / Thermal | Multi-Cam (`Route B`) Compatible? | Assessment for Camera Duo |
| :--- | :--- | :---: | :---: | :---: | :--- |
| **Apple LiDAR (`AVCaptureDepthDataOutput`)** | VCSEL IR laser + SPAD sensor (`.builtInLiDARDepthCamera`) | 30–60 Hz hardware | **High (+0.8–1.5 W laser + ISP)** | **Poor** — pushes `AVCaptureMultiCamSession.hardwareCost > 1.0`, forcing 4K/60fps/HDR downgrade | **Do NOT use** alongside Dual-Cam 4K HDR Spatial Video. |
| **Apple Official `DepthAnythingV2SmallF16`** (`apple/coreml-depth-anything-v2-small`) | DPT + DINOv2-Small on ANE (~24.8M params) | **~17.4 ms** (iPhone 15 Pro ANE) | **Low @ 2 Hz** / Moderate @ 30 Hz | **100% Compatible** (pure ANE on existing camera frames, zero `hardwareCost` impact!) | **Best neural depth option** if run on-demand (initial tap segmentation + 2 Hz rescue). ~49.8 MB FP16 (~25 MB INT8). |
| **Native Metal Stereo Disparity (Route B Wide + Ultra-Wide)** | Custom Metal compute kernel on our already-captured stereo pair | **< 0.5 ms** (64×36 ROI block match) | **Minimal** | **100% Compatible** (Landscape 3D >= 1× only) | Zero model size, gives true metric foreground-vs-desk Z separation in Landscape 3D mode (not available in Portrait 2D or 0.5×). |

---

### D. Promptable Segmentation & Video Object Segmentation (SAM Family)

| Model | Size | Latency (iPhone 15 Pro) | Power / Thermal | Assessment |
| :--- | :---: | :---: | :---: | :--- |
| **`EdgeSAM`** (CoreML FP16) | ~38 MB | **< 14 ms** encoder + < 2 ms prompt decoder | **Low-Moderate** (on-demand tap/rescue) | **Best promptable mask model for iOS ANE.** A single point/box click isolates *just the plushie* without the hand holding it. |
| **`EdgeTAM-Tiny`** (Meta, RepViT-M0.9 + 2D Spatial Perceiver) | ~40–60 MB | **~60 ms (~16.3 FPS)** | **Moderate-High** (continuous) | Impressive temporal mask tracking, but running continuously alongside 4K HDR Multi-Cam causes rapid thermal throttling. Suitable only as an opt-in mode. |
| **`MobileSAM`** | ~40 MB | Slower than EdgeSAM (partial ANE→GPU/CPU fallback) | **Moderate-High** | Inferior ANE compatibility compared to EdgeSAM. |
| **`SAM 2 Tiny`** | ~150+ MB (2–3 GB RAM) | **~1 FPS (~1000 ms)** | **Very High** | Unusable for live iOS camera tracking. |

---

### E. Lightweight Object Detectors & Semantic Re-ID Encoders

| Model | Size | Latency (ANE) | Power / Thermal | Assessment |
| :--- | :---: | :---: | :---: | :--- |
| **Apple Official `MobileCLIP-S0` Image Encoder** (`apple/coreml-mobileclip`) | **~23 MB FP16 / ~11 MB INT8** (image tower only) | **~1.5 ms** | **Very Low** | **Top semantic Re-ID encoder.** Runs in 1.5 ms on ANE; dramatically outperforms `VNGenerateImageFeaturePrintRequest` for recognizing rotated plushies/figurines/toys across viewpoints. |
| **`YOLO11n` / `YOLO11n-seg` (CoreML INT8)** | ~5–6 MB | ~3–5 ms | **Very Low** | Great for fixed COCO-80 classes (person, cat, dog, bottle, cup, sports ball, car), but **cannot generalize** to arbitrary plushies/packages/figurines outside COCO-80. |
| **Apple `FastViT-T8` (`apple/coreml-FastViT-T8`)** | ~7–10 MB | ~1–2 ms | **Very Low** | Fast image classification backbone; not a localizer/tracker by itself. |

---

## 3. Recommended Upgrade Roadmap for Camera Duo

Given Camera Duo's strict **low-heat + 4K HDR Multi-Cam + small IPA (~4–5 MB)** goals:

1. **Immediate High-ROI Upgrade (~0.7 MB added to IPA, ~2–4 ms/frame, Ultra-Low Heat)**:
   - Convert OpenCV Zoo's **`ViTTrack` (`object_tracking_vittrack_2023sep.onnx`, 714 KB)** to static-shape **CoreML FP16 `.mlpackage`** (`128×128` template + `256×256` search region, 100% ANE dispatch) to replace `VNTrackObjectRequest` as the primary **25 Hz** tracker for arbitrary objects & plushies!
   - Pair with **`VNDetectHumanHandPoseRequest`** (~3 ms, 0 MB) during tap-segmentation & rescue to **explicitly mask out fingers/hands** when the user holds a plushie or bottle.
   - Keep our already-implemented **Neural Foreground Instance Mask + Sliding-Window HSV+Luma Re-ID** as the low-frequency (~2–3 Hz) rescue layer when ViTTrack's confidence drops on occlusion/off-screen dips.
2. **Optional Pro / On-Demand Model Pack (Downloaded only if user opts in, keeping base IPA at ~5 MB)**:
   - **`MobileCLIP-S0` Image Encoder (INT8 ~11 MB, 1.5 ms)** for rock-solid multi-angle semantic Re-ID.
   - **`DepthAnythingV2Small` (INT8 ~25 MB, 17.4 ms @ 2 Hz)** or **EdgeSAM** for ultra-crisp depth-aware silhouette isolation on cluttered scenes without LiDAR heat.

---

## 4. Primary Sources

1. **Apple iOS SDK (`Vision.framework` / `DockKit.framework`)**: Local Xcode SDK `iPhoneOS27.3.sdk` `.swiftinterface` declarations (`TrackObjectRequest`, `TrackOpticalFlowRequest`, `GenerateForegroundInstanceMaskRequest`, `DetectHumanHandPoseRequest`, `GenerateImageFeaturePrintRequest`, `DockAccessory.track(_:cameraInformation:)`).
2. **Apple Developer Documentation — `AVCaptureMultiCamSession` & `hardwareCost`**: Managing Multi-Cam hardware budget, active format binning, and `AVCaptureDepthDataOutput` bandwidth/power constraints (`developer.apple.com`).
3. **OpenCV Zoo — `ViTTrack` (`object_tracking_vittrack_2023sep.onnx`)**: Official OpenCV Model Zoo (`github.com/opencv/opencv_zoo`) — 714 KB, 203 ONNX nodes, Vision Transformer single-object tracker with explicit occlusion confidence scoring.
4. **NanoTrack v1/v2/v3**: `github.com/HonglinChu/SiamTrackers` & OpenCV `tracker_nano.cpp` — ~541.4K params, ~2.5–3.4 MB combined backbone+neckhead, < 5 ms mobile inference.
5. **Apple Official CoreML Models on Hugging Face**:
   - `apple/coreml-depth-anything-v2-small` (`DepthAnythingV2SmallF16.mlpackage`, ~49.8 MB, ~17.4 ms on iPhone 15 Pro ANE).
   - `apple/coreml-mobileclip` (`MobileCLIP-S0`, 11.4M image params, ~1.5 ms image encoder latency on ANE).
   - `apple/coreml-FastViT-*` (hybrid mobile vision transformer).
6. **EdgeSAM** (*Prompt-In-the-Loop Distillation for On-Device Deployment of SAM*, arXiv) — < 14 ms encoder on iPhone 14/15 Pro ANE vs MobileSAM ANE fallback.
7. **EdgeTAM** (Meta, *On-Device Track Anything Model*, arXiv 2025) — RepViT-M0.9 + 2D Spatial Perceiver achieving ~16.3 FPS (~60 ms) on iPhone 15 Pro Max vs ~1 FPS for SAM 2 Tiny.
