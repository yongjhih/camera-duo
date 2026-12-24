#!/usr/bin/env bash
set -euo pipefail

# Native Apple Silicon End-to-End Tracking Regression Benchmark
# Exercises REAL Apple `Cinematic.CNObjectTracker` + bundled `ViTTrack.mlpackage` + production `CameraDuoCore.CinematicTrackingGate`!
#
# Usage:
#   ./scripts/tracking-e2e-benchmark.sh                                  # Deterministic 5-phase synthetic plushie stress gate (CI-ready)
#   ./scripts/tracking-e2e-benchmark.sh --video /path/to.mp4 --tap 0.45,0.50   # Replay any real recorded video & print full KPI scorecard

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

if [[ "$(uname -m)" != "arm64" ]]; then
  echo "Skipping native CNObjectTracker benchmark on non-Apple-Silicon host ($(uname -m))."
  exit 0
fi

# Ensure CameraDuoCore is compiled so the benchmark imports the exact production `CinematicTrackingGate`!
swift build --target CameraDuoCore >/dev/null
BUILD_DIR="$(swift build --show-bin-path)"
SWIFT_SRC="$(mktemp /tmp/cameraduo_tracking_e2e_XXXXXX).swift"
BIN_PATH="${SWIFT_SRC%.swift}.bin"
trap 'rm -f "${SWIFT_SRC}" "${BIN_PATH}"' EXIT

cat > "${SWIFT_SRC}" << 'SWIFT_EOF'
import Foundation
import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreML
import CoreVideo
import Metal
import Cinematic
import CameraDuoCore

// MARK: - CLI Argument Parsing

var videoPath: String?
var tapPoint = CGPoint(x: 0.45, y: 0.50)
let args = CommandLine.arguments
var argIdx = 1
while argIdx < args.count {
    if args[argIdx] == "--video", argIdx + 1 < args.count {
        videoPath = NSString(string: args[argIdx + 1]).expandingTildeInPath
        argIdx += 2
    } else if args[argIdx] == "--tap", argIdx + 1 < args.count {
        let parts = args[argIdx + 1].split(separator: ",").compactMap { Double($0) }
        if parts.count == 2 { tapPoint = CGPoint(x: parts[0], y: parts[1]) }
        argIdx += 2
    } else {
        argIdx += 1
    }
}

guard CNObjectTracker.isSupported else {
    print("CNObjectTracker is not supported on this host; skipping native benchmark.")
    exit(0)
}

guard let metalDevice = MTLCreateSystemDefaultDevice(),
      let metalQueue = metalDevice.makeCommandQueue() else {
    fputs("ERROR: No Metal device available.\n", stderr)
    exit(1)
}
let ciCtx = CIContext(mtlDevice: metalDevice)
let cnTracker = CNObjectTracker(commandQueue: metalQueue)

let mlPkgURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appendingPathComponent("CameraDuoApp/Resources/Models/ViTTrack.mlpackage")
let compiledURL = try MLModel.compileModel(at: mlPkgURL)
let mlCfg = MLModelConfiguration()
mlCfg.computeUnits = .all
let vitModel = try MLModel(contentsOf: compiledURL, configuration: mlCfg)

// MARK: - Production-Mirrored Preprocessing & Helpers

let templateSide = 128
let searchSide = 256
var templateRGBA = [UInt8](repeating: 0, count: templateSide * templateSide * 4)
var searchRGBA = [UInt8](repeating: 0, count: searchSide * searchSide * 4)
let templateBlob = try MLMultiArray(shape: [1, 3, 128, 128], dataType: .float32)
let searchBlob = try MLMultiArray(shape: [1, 3, 256, 256], dataType: .float32)

func fillNorm(_ rgba: [UInt8], side: Int, into arr: MLMultiArray) {
    let plane = side * side
    let ptr = arr.dataPointer.bindMemory(to: Float.self, capacity: plane * 3)
    let inv255: Float = 1.0 / 255.0
    let mR: Float = 0.485, mG: Float = 0.456, mB: Float = 0.406
    let sR: Float = 1.0 / 0.229, sG: Float = 1.0 / 0.224, sB: Float = 1.0 / 0.225
    rgba.withUnsafeBufferPointer { src in
        let b = src.baseAddress!
        for i in 0..<plane {
            let o = i &* 4
            ptr[i] = (Float(b[o]) * inv255 - mR) * sR
            ptr[plane &+ i] = (Float(b[o &+ 1]) * inv255 - mG) * sG
            ptr[(plane &* 2) &+ i] = (Float(b[o &+ 2]) * inv255 - mB) * sB
        }
    }
}

func sigFromBGRA(_ metalPB: CVPixelBuffer, box: NormalizedRect) -> SubjectAppearanceSignature {
    CVPixelBufferLockBaseAddress(metalPB, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(metalPB, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(metalPB)?.assumingMemoryBound(to: UInt8.self) else {
        return SubjectAppearanceSignature(bins: [])
    }
    let w = CVPixelBufferGetWidth(metalPB), h = CVPixelBufferGetHeight(metalPB), bpr = CVPixelBufferGetBytesPerRow(metalPB)
    let x0 = max(0, min(w - 2, Int(((box.x + box.width * 0.12) * Double(w)).rounded(.down))))
    let y0 = max(0, min(h - 2, Int(((box.y + box.height * 0.12) * Double(h)).rounded(.down))))
    let bw = max(2, min(w - x0, Int((box.width * 0.76 * Double(w)).rounded(.up))))
    let bh = max(2, min(h - y0, Int((box.height * 0.76 * Double(h)).rounded(.up))))
    let stepX = max(1, bw / 14), stepY = max(1, bh / 14)
    var hist = [Double](repeating: 0, count: 20)
    var y = y0
    while y < y0 + bh {
        let row = y * bpr
        var x = x0
        while x < x0 + bw {
            let o = row + x * 4
            let b = Double(base[o]) / 255.0, g = Double(base[o + 1]) / 255.0, r = Double(base[o + 2]) / 255.0
            let mx = max(r, max(g, b)), mn = min(r, min(g, b)), d = mx - mn
            let sat = mx > 0.001 ? d / mx : 0.0
            if sat >= 0.22 && mx >= 0.15 {
                var hue = 0.0
                if d > 0.0001 {
                    if mx == r { hue = ((g - b) / d).truncatingRemainder(dividingBy: 6.0) }
                    else if mx == g { hue = (b - r) / d + 2.0 }
                    else { hue = (r - g) / d + 4.0 }
                    if hue < 0 { hue += 6.0 }
                }
                hist[min(11, max(0, Int((hue / 6.0) * 12.0)))] += 1.6
            } else {
                let luma = 0.299 * r + 0.587 * g + 0.114 * b
                hist[12 + min(7, max(0, Int(luma * 8.0)))] += 1.0
            }
            x += stepX
        }
        y += stepY
    }
    let norm = sqrt(hist.reduce(0.0) { $0 + $1 * $1 })
    return norm > 0 ? SubjectAppearanceSignature(bins: hist.map { $0 / norm }) : SubjectAppearanceSignature(bins: [])
}

func renderCrop(_ pb: CVPixelBuffer, box: NormalizedRect, factor: Double, outSide: Int, dst: inout [UInt8]) -> (x0: Double, y0: Double, cropSz: Double, iw: Double, ih: Double) {
    let img = CIImage(cvPixelBuffer: pb)
    let iw = Double(img.extent.width), ih = Double(img.extent.height)
    let bx = box.x * iw, by = box.y * ih
    let bw = max(8.0, box.width * iw), bh = max(8.0, box.height * ih)
    let cropSz = max(16.0, ceil(sqrt(bw * bh) * factor))
    let x0 = bx + (bw - cropSz) / 2.0, y0 = by + (bh - cropSz) / 2.0
    let ciLeft = x0, ciBottom = ih - y0 - cropSz
    let scale = Double(outSide) / cropSz
    let black = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: outSide, height: outSide))
    let tf = img.transformed(by: CGAffineTransform(translationX: -ciLeft, y: -ciBottom))
        .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        .composited(over: black)
        .cropped(to: CGRect(x: 0, y: 0, width: outSide, height: outSide))
    dst.withUnsafeMutableBytes { buf in
        ciCtx.render(tf, toBitmap: buf.baseAddress!, rowBytes: outSide * 4,
                     bounds: CGRect(x: 0, y: 0, width: outSide, height: outSide),
                     format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
    }
    return (x0, y0, cropSz, iw, ih)
}

func vitSearch(_ pb: CVPixelBuffer, around box: NormalizedRect, factor: Double) -> (box: NormalizedRect, conf: Double)? {
    let m = renderCrop(pb, box: box, factor: factor, outSide: searchSide, dst: &searchRGBA)
    fillNorm(searchRGBA, side: searchSide, into: searchBlob)
    guard let prov = try? MLDictionaryFeatureProvider(dictionary: ["template": templateBlob, "search": searchBlob]),
          let out = try? vitModel.prediction(from: prov),
          let confArr = out.featureValue(for: "conf_map")?.multiArrayValue,
          let sizeArr = out.featureValue(for: "size_map")?.multiArrayValue,
          let offArr = out.featureValue(for: "offset_map")?.multiArrayValue else { return nil }
    let n = 256
    let cp = confArr.dataPointer.bindMemory(to: Float.self, capacity: n)
    let sp = sizeArr.dataPointer.bindMemory(to: Float.self, capacity: n * 2)
    let op = offArr.dataPointer.bindMemory(to: Float.self, capacity: n * 2)
    var bestRaw: Float = -1; var bx = 8; var by = 8
    for y in 0..<16 { for x in 0..<16 {
        let r = cp[y * 16 + x]
        if r > bestRaw { bestRaw = r; bx = x; by = y }
    }}
    let bi = by * 16 + bx
    let cx = (Double(bx) + Double(op[bi])) / 16.0
    let cy = (Double(by) + Double(op[n + bi])) / 16.0
    let pw = max(0.02, Double(sp[bi])), ph = max(0.02, Double(sp[n + bi]))
    let rx = (m.x0 + (cx - pw / 2.0) * m.cropSz) / m.iw
    let ry = (m.y0 + (cy - ph / 2.0) * m.cropSz) / m.ih
    let rw = (pw * m.cropSz) / m.iw, rh = (ph * m.cropSz) / m.ih
    return (NormalizedRect(x: rx, y: ry, width: rw, height: rh), Double(bestRaw))
}

func makeDisparity(side: Int = 64) -> CVPixelBuffer {
    var pb: CVPixelBuffer?
    let attrs: [CFString: Any] = [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]]
    CVPixelBufferCreate(nil, side, side, kCVPixelFormatType_DisparityFloat16, attrs as CFDictionary, &pb)
    CVPixelBufferLockBaseAddress(pb!, [])
    let base = CVPixelBufferGetBaseAddress(pb!)!.assumingMemoryBound(to: UInt16.self)
    let stride = CVPixelBufferGetBytesPerRow(pb!) / 2
    for y in 0..<side { for x in 0..<side { base[y * stride + x] = 0x3C00 } }
    CVPixelBufferUnlockBaseAddress(pb!, [])
    return pb!
}

let dispPB = makeDisparity()
var poolPB: CVPixelBuffer?
var poolW = 0, poolH = 0
func scaleToMetalPB(_ src: CVPixelBuffer, maxDim: CGFloat = 640.0) -> CVPixelBuffer {
    let img = CIImage(cvPixelBuffer: src)
    let scale = min(1.0, maxDim / max(img.extent.width, img.extent.height))
    let scaled = scale < 0.99 ? img.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : img
    let w = Int(scaled.extent.width.rounded()), h = Int(scaled.extent.height.rounded())
    if poolPB == nil || w != poolW || h != poolH {
        poolW = w; poolH = h
        let attrs: [CFString: Any] = [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]]
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &poolPB)
    }
    ciCtx.render(scaled, to: poolPB!)
    return poolPB!
}

// MARK: - Synthetic 5-Phase Plushie Stress Renderer (Mirrors FakeCameraScenario.trackingStressPlushie)

struct SynthGT {
    let phase: String
    let plushie: NormalizedRect?
    let occluder: NormalizedRect?
    let occluded: Bool
    let offscreen: Bool
}

func synthGroundTruth(_ t: Double) -> SynthGT {
    let baseW = 0.16, baseH = 0.30
    func boxAt(_ cx: Double, _ cy: Double, _ scale: Double) -> NormalizedRect {
        let w = baseW * scale, h = baseH * scale
        return NormalizedRect(x: min(max(cx - w / 2, 0), 1 - w), y: min(max(cy - h / 2, 0), 1 - h), width: w, height: h)
    }
    if t < 2.5 {
        let u = t / 2.5
        return SynthGT(phase: "pan", plushie: boxAt(0.48 + 0.22 * sin(u * .pi * 2), 0.50 + 0.05 * cos(u * .pi * 2), 1.0), occluder: nil, occluded: false, offscreen: false)
    } else if t < 5.0 {
        let u = (t - 2.5) / 2.5
        let sc = u < 0.40 ? (1.0 + 0.55 * (u / 0.40)) : (u < 0.85 ? (1.55 - 1.00 * ((u - 0.40) / 0.45)) : (0.55 + 0.45 * ((u - 0.85) / 0.15)))
        return SynthGT(phase: "z_zoom", plushie: boxAt(0.48 + 0.08 * sin(u * .pi), 0.50, sc), occluder: nil, occluded: false, offscreen: false)
    } else if t < 6.5 {
        let u = (t - 5.0) / 1.5
        let occW = 0.26, occX = -occW + u * (1.0 + occW * 2.0)
        let occ = NormalizedRect(x: min(max(occX, 0), 1), y: 0.18, width: max(0, min(occX + occW, 1) - max(occX, 0)), height: 0.72)
        return SynthGT(phase: "occlusion", plushie: boxAt(0.50, 0.50, 1.0), occluder: occ.width > 0.01 ? occ : nil, occluded: t >= 5.32 && t <= 5.95, offscreen: false)
    } else if t < 8.5 {
        if t < 6.80 {
            let u = (t - 6.50) / 0.30
            return SynthGT(phase: "edge_exit", plushie: boxAt(max(0.08, 0.50 - 0.44 * u), 0.50, 0.95), occluder: nil, occluded: false, offscreen: false)
        } else if t < 7.55 {
            return SynthGT(phase: "edge_offscreen", plushie: nil, occluder: nil, occluded: false, offscreen: true)
        } else {
            let u = (t - 7.55) / 0.95
            return SynthGT(phase: "opposite_reentry", plushie: boxAt(0.80 - 0.14 * u, 0.50, 0.95), occluder: nil, occluded: false, offscreen: false)
        }
    } else {
        return SynthGT(phase: "offscreen_distractors", plushie: nil, occluder: nil, occluded: false, offscreen: true)
    }
}

func renderSynthFrame(_ gt: SynthGT) -> CVPixelBuffer {
    let width = 640, height = 360
    let attrs: [CFString: Any] = [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]]
    var pb: CVPixelBuffer?
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
    CVPixelBufferLockBaseAddress(pb!, [])
    defer { CVPixelBufferUnlockBaseAddress(pb!, []) }
    let cs = CGColorSpaceCreateDeviceRGB()
    let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb!)!, width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb!), space: cs, bitmapInfo: info)!
    ctx.translateBy(x: 0, y: CGFloat(height)); ctx.scaleBy(x: 1, y: -1)
    let w = CGFloat(width), h = CGFloat(height)

    // Cluttered indoor room + yellow shirt + yellow cup + white towel distractors
    ctx.setFillColor(CGColor(red: 0.80, green: 0.76, blue: 0.68, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.setFillColor(CGColor(red: 0.42, green: 0.28, blue: 0.18, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w * 0.22, height: h * 0.72))
    ctx.setFillColor(CGColor(red: 0.34, green: 0.25, blue: 0.19, alpha: 1)); ctx.fill(CGRect(x: 0, y: h * 0.74, width: w, height: h * 0.26))
    ctx.setFillColor(CGColor(red: 0.90, green: 0.85, blue: 0.62, alpha: 1)); ctx.fill(CGRect(x: w * 0.16, y: h * 0.48, width: w * 0.20, height: h * 0.34))
    ctx.setFillColor(CGColor(red: 0.88, green: 0.84, blue: 0.32, alpha: 1)); ctx.fill(CGRect(x: w * 0.76, y: h * 0.56, width: w * 0.10, height: h * 0.24))
    ctx.setFillColor(CGColor(red: 0.94, green: 0.92, blue: 0.90, alpha: 1)); ctx.fillEllipse(in: CGRect(x: w * 0.74, y: h * 0.28, width: w * 0.18, height: h * 0.14))

    if let p = gt.plushie {
        let r = CGRect(x: CGFloat(p.x) * w, y: CGFloat(p.y) * h, width: CGFloat(p.width) * w, height: CGFloat(p.height) * h)
        let head = CGRect(x: r.minX + r.width * 0.06, y: r.minY + r.height * 0.04, width: r.width * 0.88, height: r.height * 0.52)
        ctx.setFillColor(CGColor(red: 0.97, green: 0.97, blue: 0.96, alpha: 1)); ctx.fillEllipse(in: head)
        ctx.setStrokeColor(CGColor(red: 0.18, green: 0.18, blue: 0.18, alpha: 0.9)); ctx.setLineWidth(max(1.5, r.width * 0.025)); ctx.strokeEllipse(in: head)
        ctx.setFillColor(CGColor(red: 0.12, green: 0.12, blue: 0.12, alpha: 1))
        ctx.fill(CGRect(x: head.minX + head.width * 0.08, y: head.minY + head.height * 0.18, width: head.width * 0.84, height: max(2, head.height * 0.09)))
        let e = max(3.0, r.width * 0.08)
        ctx.fillEllipse(in: CGRect(x: head.minX + head.width * 0.28, y: head.minY + head.height * 0.44, width: e, height: e))
        ctx.fillEllipse(in: CGRect(x: head.minX + head.width * 0.64, y: head.minY + head.height * 0.44, width: e, height: e))
        let jersey = CGRect(x: r.minX + r.width * 0.10, y: r.minY + r.height * 0.50, width: r.width * 0.80, height: r.height * 0.46)
        ctx.setFillColor(CGColor(red: 0.14, green: 0.42, blue: 0.86, alpha: 1)); ctx.fill(jersey)
        ctx.setFillColor(CGColor(red: 0.95, green: 0.80, blue: 0.16, alpha: 1))
        ctx.fill(CGRect(x: jersey.midX - jersey.width * 0.22, y: jersey.minY, width: jersey.width * 0.44, height: jersey.height * 0.16))
        let bd = r.width * 0.34
        let ball = CGRect(x: r.minX + r.width * 0.06, y: jersey.midY - bd * 0.35, width: bd, height: bd)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fillEllipse(in: ball)
        ctx.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1)); ctx.strokeEllipse(in: ball)
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1)); ctx.fillEllipse(in: ball.insetBy(dx: bd * 0.28, dy: bd * 0.28))
    }
    if let o = gt.occluder, o.width > 0.01 {
        ctx.setFillColor(CGColor(red: 0.14, green: 0.15, blue: 0.18, alpha: 1))
        ctx.fill(CGRect(x: CGFloat(o.x) * w, y: CGFloat(o.y) * h, width: CGFloat(o.width) * w, height: CGFloat(o.height) * h))
    }
    return pb!
}

// MARK: - Production-Exact Hybrid Tracker Engine Loop

var initialized = false
var cnActive = false
var cnTick: Int64 = 0
var initBox = NormalizedRect(x: 0.4, y: 0.35, width: 0.16, height: 0.30)
var lastBox = initBox
var anchorSig = SubjectAppearanceSignature(bins: [])
var lowColorStreak = 0
var activeFrames = 0
var auditFailStreak = 0
var missedStreak = 0
var pendingReacquire: NormalizedRect? = nil

var totalFrames = 0
var lockedFrames = 0
var selfHealEvents = 0
var reacquireEvents = 0
var hijackDropEvents = 0
var totalMs = 0.0

// Synthetic KPIs
var panTotal = 0, panLocked = 0, panErrSum = 0.0
var zoomMinH = 1.0, zoomMaxH = 0.0, zoomLocked = 0, zoomTotal = 0
var occBrakes = 0, postOccLocked = 0, oppReentryLocked = 0
var offscreenFalseLocks = 0

func nextTS() -> CMTime { cnTick += 1; return CMTime(value: cnTick, timescale: 30) }

func stepProductionTracker(pb: CVPixelBuffer, sec: Double, tapOverride: CGPoint?, gt: SynthGT?) {
    let metalPB = scaleToMetalPB(pb, maxDim: 640.0)
    let t0 = CFAbsoluteTimeGetCurrent()
    var emittedBox: NormalizedRect? = nil
    var braked = false

    if !initialized {
        let initialRect: NormalizedRect
        if let tap = tapOverride, let found = cnTracker.findObject(at: tap, sourceImage: metalPB) {
            let b = found.normalizedBounds
            initialRect = NormalizedRect(x: Double(b.origin.x), y: Double(b.origin.y), width: Double(b.width), height: Double(b.height))
        } else if let gtBox = gt?.plushie {
            initialRect = gtBox
        } else {
            return
        }
        initBox = initialRect
        lastBox = initialRect
        _ = renderCrop(pb, box: initBox, factor: 2.0, outSide: templateSide, dst: &templateRGBA)
        fillNorm(templateRGBA, side: templateSide, into: templateBlob)
        anchorSig = sigFromBGRA(metalPB, box: initBox)
        cnTracker.resetDetectionTrack()
        let cg = CGRect(x: initBox.x, y: initBox.y, width: initBox.width, height: initBox.height)
        cnActive = cnTracker.startTracking(at: nextTS(), within: cg, sourceImage: metalPB, sourceDisparity: dispPB)
        initialized = true
        return
    }

    if cnActive {
        let pred = cnTracker.continueTracking(at: nextTS(), sourceImage: metalPB, sourceDisparity: dispPB)
        let predRect = pred.map { NormalizedRect(x: Double($0.normalizedBounds.origin.x), y: Double($0.normalizedBounds.origin.y), width: Double($0.normalizedBounds.width), height: Double($0.normalizedBounds.height)) }
        let predConf = pred.map { Double($0.confidence) }
        let csim: Double? = predRect.flatMap { r in
            guard r.width >= 0.012, r.height >= 0.012 else { return nil }
            let s = sigFromBGRA(metalPB, box: r)
            return s.bins.isEmpty ? nil : anchorSig.similarity(to: s)
        }
        let verdict = CinematicTrackingGate.evaluatePrimary(
            predictedBox: predRect, confidence: predConf, colorSimilarity: csim,
            previousLowColorStreak: lowColorStreak, initialArea: initBox.area
        )
        switch verdict {
        case .locked(let verifiedBox, let conf, let nextStreak):
            activeFrames += 1
            var finalBox = verifiedBox
            var hijacked = false
            if activeFrames % 3 == 0 || conf < 0.72 || (csim ?? 1.0) < 0.72,
               let va = vitSearch(pb, around: verifiedBox, factor: 3.2) {
                let vSim = anchorSig.similarity(to: sigFromBGRA(metalPB, box: va.box))
                switch CinematicTrackingGate.evaluateStructuralAudit(
                    cnBox: verifiedBox, vitBox: va.box, vitConfidence: va.conf,
                    vitColorSimilarity: vSim, previousFailStreak: auditFailStreak
                ) {
                case .confirmed:
                    auditFailStreak = 0
                case .uncertain(let f):
                    auditFailStreak = f
                case .selfHeal(let healed, _):
                    cnTracker.resetDetectionTrack()
                    let r = CGRect(x: healed.x, y: healed.y, width: healed.width, height: healed.height)
                    if cnTracker.startTracking(at: nextTS(), within: r, sourceImage: metalPB, sourceDisparity: dispPB) {
                        finalBox = healed; auditFailStreak = 0; selfHealEvents += 1
                    } else { hijacked = true }
                case .hijacked:
                    cnTracker.resetDetectionTrack(); hijacked = true; hijackDropEvents += 1
                }
            }
            if hijacked {
                cnActive = false; lowColorStreak = 0; auditFailStreak = 0; pendingReacquire = nil; missedStreak = 1; braked = true
            } else {
                lastBox = finalBox; lowColorStreak = nextStreak; missedStreak = 0; emittedBox = finalBox
            }
        case .dropped, .hijacked:
            if verdict == .hijacked { cnTracker.resetDetectionTrack(); hijackDropEvents += 1 }
            cnActive = false; lowColorStreak = 0; auditFailStreak = 0; pendingReacquire = nil; missedStreak = 1; braked = true
        }
    } else {
        missedStreak += 1
        let smallLast = NormalizedRect(
            x: max(0, lastBox.center.x - lastBox.width * 0.30), y: max(0, lastBox.center.y - lastBox.height * 0.30),
            width: max(0.05, lastBox.width * 0.60), height: max(0.05, lastBox.height * 0.60)
        )
        var probes: [(NormalizedRect, Double)] = [(lastBox, 5.2), (smallLast, 4.5)]
        if missedStreak % 2 == 0 {
            let sw = max(0.09, initBox.width * 0.75), sh = max(0.09, initBox.height * 0.75)
            for cx in [0.20, 0.50, 0.80] {
                probes.append((NormalizedRect(x: min(max(cx - sw / 2, 0), 1 - sw), y: min(max(0.50 - sh / 2, 0), 1 - sh), width: sw, height: sh), 5.0))
            }
        }
        var best: (box: NormalizedRect, conf: Double, csim: Double)? = nil
        for (pBox, fac) in probes {
            if let r = vitSearch(pb, around: pBox, factor: fac) {
                let cs = anchorSig.similarity(to: sigFromBGRA(metalPB, box: r.box))
                if CinematicTrackingGate.shouldAcceptReacquire(vitConfidence: r.conf, colorSimilarity: cs) {
                    if best == nil || r.conf > best!.conf { best = (r.box, r.conf, cs) }
                }
            }
        }
        if let cand = best {
            switch CinematicTrackingGate.evaluateReacquireConfirmation(
                candidateBox: cand.box, vitConfidence: cand.conf, colorSimilarity: cand.csim, previousPendingBox: pendingReacquire
            ) {
            case .reject:
                pendingReacquire = nil
            case .pendingConfirmation(let p):
                pendingReacquire = p
            case .wake(let box, _):
                var wakeBox = box
                let pt = CGPoint(x: min(max(box.center.x, 0.02), 0.98), y: min(max(box.center.y, 0.02), 0.98))
                if let snap = cnTracker.findObject(at: pt, sourceImage: metalPB) {
                    let sr = NormalizedRect(x: Double(snap.normalizedBounds.origin.x), y: Double(snap.normalizedBounds.origin.y), width: Double(snap.normalizedBounds.width), height: Double(snap.normalizedBounds.height))
                    let ss = anchorSig.similarity(to: sigFromBGRA(metalPB, box: sr))
                    if CinematicTrackingGate.shouldUseFindObjectSnap(snapBox: sr, snapConfidence: Double(snap.confidence), snapColorSimilarity: ss, vitCandidateBox: box) {
                        wakeBox = sr
                    }
                }
                cnTracker.resetDetectionTrack()
                let cg = CGRect(x: wakeBox.x, y: wakeBox.y, width: wakeBox.width, height: wakeBox.height)
                if cnTracker.startTracking(at: nextTS(), within: cg, sourceImage: metalPB, sourceDisparity: dispPB) {
                    cnActive = true; lastBox = wakeBox; missedStreak = 0; lowColorStreak = 0; auditFailStreak = 0; activeFrames = 0; pendingReacquire = nil
                    reacquireEvents += 1; emittedBox = wakeBox
                }
            }
        } else {
            pendingReacquire = nil
        }
    }

    totalMs += (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
    totalFrames += 1
    if let box = emittedBox {
        lockedFrames += 1
        if let gt {
            if gt.phase == "pan", let tb = gt.plushie {
                panLocked += 1
                panErrSum += hypot(box.center.x - tb.center.x, box.center.y - tb.center.y)
            } else if gt.phase == "z_zoom" {
                zoomLocked += 1
                zoomMinH = min(zoomMinH, box.height)
                zoomMaxH = max(zoomMaxH, box.height)
            } else if gt.phase == "occlusion" && sec >= 6.05 && !gt.occluded {
                postOccLocked += 1
            } else if gt.phase == "opposite_reentry" && sec >= 7.75 {
                oppReentryLocked += 1
            } else if gt.phase == "offscreen_distractors" && sec >= 8.85 {
                offscreenFalseLocks += 1
            }
        }
    }
    if let gt {
        if gt.phase == "pan" { panTotal += 1 }
        if gt.phase == "z_zoom" { zoomTotal += 1 }
        if (gt.phase == "occlusion" || gt.phase == "edge_offscreen") && braked { occBrakes += 1 }
    }
}

// MARK: - Run Either Real Video Replay or Synthetic 5-Phase Gate

if let videoPath {
    print("==> Real-Video Tracking Benchmark: \(videoPath) (tap=\(tapPoint))")
    let asset = AVURLAsset(url: URL(fileURLWithPath: videoPath))
    guard let track = asset.tracks(withMediaType: .video).first else { fatalError("No video track") }
    let reader = try AVAssetReader(asset: asset)
    let out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    reader.add(out)
    reader.startReading()
    while let sb = out.copyNextSampleBuffer() {
        guard let pb = CMSampleBufferGetImageBuffer(sb) else { continue }
        stepProductionTracker(pb: pb, sec: CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb)), tapOverride: tapPoint, gt: nil)
    }
    let avgMs = totalFrames > 0 ? totalMs / Double(totalFrames) : 0
    let lockPct = totalFrames > 0 ? Double(lockedFrames) * 100.0 / Double(totalFrames) : 0
    print(String(format: "REAL-VIDEO SCORECARD: frames=%d locked=%d (%.1f%%) reacquire=%d selfHeal=%d hijackDrops=%d avg=%.2f ms/f",
                 totalFrames, lockedFrames, lockPct, reacquireEvents, selfHealEvents, hijackDropEvents, avgMs))
    if lockPct < 70.0 {
        fputs("FAIL: Real-video lock rate dropped below 70%!\n", stderr)
        exit(1)
    }
} else {
    print("==> Synthetic 5-Phase Adversarial Plushie Benchmark (CNObjectTracker + ViTTrack + CinematicTrackingGate)")
    for i in 0..<158 {
        let sec = Double(i) / 15.0
        let gt = synthGroundTruth(sec)
        let pb = renderSynthFrame(gt)
        stepProductionTracker(pb: pb, sec: sec, tapOverride: nil, gt: gt)
    }
    let panPct = panTotal > 0 ? Double(panLocked) * 100.0 / Double(panTotal) : 0
    let panErr = panLocked > 0 ? panErrSum / Double(panLocked) : 1.0
    let zoomPct = zoomTotal > 0 ? Double(zoomLocked) * 100.0 / Double(zoomTotal) : 0
    let zoomRatio = zoomMinH > 0.01 ? zoomMaxH / zoomMinH : 0
    let avgMs = totalFrames > 0 ? totalMs / Double(totalFrames) : 0
    print(String(format: "  Phase 1 Pan:             %.1f%% locked, meanErr=%.3f", panPct, panErr))
    print(String(format: "  Phase 2 Z-Depth Zoom:    %.1f%% locked, scaleRatio=%.2fx (%.2f..%.2f)", zoomPct, zoomRatio, zoomMinH, zoomMaxH))
    print(String(format: "  Phase 3 Occlusion:       brakes=%d, postOcclusionLocked=%d", occBrakes, postOccLocked))
    print(String(format: "  Phase 4 Opposite Reentry: locked=%d, reacquireEvents=%d, selfHeal=%d", oppReentryLocked, reacquireEvents, selfHealEvents))
    print(String(format: "  Phase 5 Offscreen Distractors: falseLocks=%d (MUST BE 0!)", offscreenFalseLocks))
    print(String(format: "  Performance:             avg=%.2f ms/frame", avgMs))

    var failures: [String] = []
    if panPct < 85.0 { failures.append("Phase 1 Pan lock \(panPct)% < 85%") }
    if panErr >= 0.10 { failures.append("Phase 1 Pan meanErr \(panErr) >= 0.10") }
    if zoomPct < 80.0 { failures.append("Phase 2 Z-Zoom lock \(zoomPct)% < 80%") }
    if zoomRatio < 1.45 { failures.append("Phase 2 Z-Zoom scaleRatio \(zoomRatio)x < 1.45x") }
    if postOccLocked < 1 { failures.append("Phase 3 failed to re-lock after foreground occlusion") }
    if oppReentryLocked < 1 { failures.append("Phase 4 failed to re-lock after opposite-side re-entry") }
    if offscreenFalseLocks != 0 { failures.append("Phase 5 produced \(offscreenFalseLocks) false background locks!") }

    if !failures.isEmpty {
        for f in failures { fputs("FAIL: \(f)\n", stderr) }
        exit(1)
    }
    print("✅ Native CNObjectTracker + ViTTrack E2E Tracking Gate PASSED!")
}
SWIFT_EOF

swiftc -O \
  -I "${BUILD_DIR}" \
  -L "${BUILD_DIR}" \
  -lCameraDuoCore \
  -framework AVFoundation \
  -framework CoreGraphics \
  -framework CoreImage \
  -framework CoreMedia \
  -framework CoreML \
  -framework CoreVideo \
  -framework Metal \
  -framework Cinematic \
  "${SWIFT_SRC}" -o "${BIN_PATH}"

"${BIN_PATH}" "$@"
