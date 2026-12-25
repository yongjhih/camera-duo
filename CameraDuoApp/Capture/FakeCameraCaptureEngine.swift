import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import CameraDuoCore
import UIKit

/// Deterministic synthetic scene presets rendered by `FakeCameraCaptureEngine`.
public enum FakeCameraScenario: String, CaseIterable, Sendable {
    /// Original 4-subject demo (Human Face/Body, Animal Face/Body, Vehicle, Ball).
    case defaultMultiSubject
    /// Adversarial 5-phase plushie tracking stress test (Pan -> Z-Depth Zoom -> Occlusion Sweep ->
    /// Edge Exit + Opposite-Side Re-Entry -> Permanent Offscreen Distractors Only).
    case trackingStressPlushie
    /// High-contrast centered optical target for exact pixel-level Dynamic EIS stabilization benchmarks.
    case stabilizationTarget
}

/// Simulated physical camera hand-shake / mount profile for FakeCamera & E2E Dynamic EIS tests.
public enum FakeCameraShakeProfile: String, CaseIterable, Sendable {
    /// No artificial camera shake.
    case none
    /// Static tripod mount (`< 0.004 rad/s` sensor noise -> triggers `.staticTripodDetected` after 2.0s).
    case staticTripod
    /// Mild handheld breathing tremor (`~0.30 rad/s`, `±1.2°` yaw/pitch/roll).
    case handheldMild
    /// Brisk handheld walk shake (`~1.25 rad/s`, `±2.4°` yaw/pitch, `±2.0°` roll -> triggers high-shake HUD + 14% EIS).
    case handheldWalk
}

/// Ground-truth metadata for a single frame of `.trackingStressPlushie`.
public struct PlushieStressGroundTruth: Equatable, Sendable {
    public let phaseName: String
    public let plushieBox: NormalizedRect?
    public let occluderBox: NormalizedRect?
    public let isOccluded: Bool
    public let isOffscreen: Bool
}

/// Deterministic synthetic Dual-Camera Stereo Input Engine for iOS Simulator & automated Unit/E2E testing.
///
/// Generates real `IOSurface`-backed `CVPixelBuffer` stereo pairs (`Left` Wide + `Right` parallax-shifted eye)
/// featuring smoothly animated **Face**, **Animal**, **Vehicle**, and **Ball** subjects so that:
/// - Viewfinder live preview renders animated motion on iOS Simulator
/// - Subject tracking + DockKit auto-follow can be tested end-to-end without a physical iPhone
/// - `SpatialPhotoWriter` produces genuine Apple StereoPair `.heic` photos verified by `SpatialMediaVerifier`
/// - Video recording + Pause + Resume + Stop produces real playable `.mov` clips on Simulator
/// - Apple Watch preview & Phone-AI `GET /api/v1/preview.jpg` serve real live JPEG frames
public final class FakeCameraCaptureEngine: @unchecked Sendable {
    public let width: Int
    public let height: Int
    public let frameRate: Int

    private let renderQueue = DispatchQueue(label: "dev.cameraduo.fakecamera.render", qos: .userInitiated)
    private let stateLock = NSLock()
    private var timer: DispatchSourceTimer?
    private var frameIndex: Int = 0
    private var _isRunning = false

    private var latestLeftBuffer: CVPixelBuffer?
    private var latestRightBuffer: CVPixelBuffer?
    private var latestJPEGData: Data?
    private var latestDetections: [DetectedSubject] = []
    private var _scenario: FakeCameraScenario = .defaultMultiSubject
    private var _shakeProfile: FakeCameraShakeProfile = .none
    private var replayAssetReader: AVAssetReader?
    private var replayTrackOutput: AVAssetReaderTrackOutput?
    private var replayVideoURL: URL?
    private var replayLoopEnabled = true
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    // Simulator-safe AVAssetWriter for real .mov recording with full Pause/Resume continuity
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var recordingURL: URL?
    private var recordingStarted = false
    private var recordingPaused = false
    private var recordedFrameCount: Int64 = 0

    public var onFrameGenerated: (@Sendable (UIImage, CVPixelBuffer, CVPixelBuffer, [DetectedSubject]) -> Void)?
    /// Emits synchronized simulated 100Hz-compatible `GyroMotionSample` matching the rendered physical camera shake!
    public var onMotionSampleGenerated: (@Sendable (GyroMotionSample) -> Void)?

    public var shakeProfile: FakeCameraShakeProfile {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _shakeProfile
        }
        set {
            stateLock.lock()
            _shakeProfile = newValue
            stateLock.unlock()
        }
    }

    /// Computes exact physical camera shake angles (`sensorYaw`, `sensorPitch`, `sensorRoll` in radians)
    /// and the corresponding `GyroMotionSample` in iPhone `.landscapeLeft` CoreMotion device axes.
    public static func simulatedShakeAndGyro(
        profile: FakeCameraShakeProfile,
        phaseSeconds t: Double
    ) -> (sensorYaw: Double, sensorPitch: Double, sensorRoll: Double, sample: GyroMotionSample) {
        let yaw: Double
        let pitch: Double
        let roll: Double
        let dYaw: Double
        let dPitch: Double
        let dRoll: Double

        switch profile {
        case .none:
            yaw = 0; pitch = 0; roll = 0
            dYaw = 0; dPitch = 0; dRoll = 0
        case .staticTripod:
            yaw = 0.0002 * sin(t * 1.7)
            pitch = 0.0002 * cos(t * 2.1)
            roll = 0.0001 * sin(t * 1.3)
            dYaw = 0.00034 * cos(t * 1.7)
            dPitch = -0.00042 * sin(t * 2.1)
            dRoll = 0.00013 * cos(t * 1.3)
        case .handheldMild:
            let wY = 9.0, wP = 11.5, wR = 7.5
            yaw = 0.022 * sin(t * wY)
            pitch = 0.018 * cos(t * wP)
            roll = 0.016 * sin(t * wR)
            dYaw = 0.022 * wY * cos(t * wY)
            dPitch = -0.018 * wP * sin(t * wP)
            dRoll = 0.016 * wR * cos(t * wR)
        case .handheldWalk:
            let wY = 16.0, wP = 19.0, wR = 14.0
            yaw = 0.044 * sin(t * wY)
            pitch = 0.038 * cos(t * wP)
            roll = 0.032 * sin(t * wR)
            dYaw = 0.044 * wY * cos(t * wY)
            dPitch = -0.038 * wP * sin(t * wP)
            dRoll = 0.032 * wR * cos(t * wR)
        }

        // Convert back-camera landscapeLeft sensor angles -> CoreMotion portrait device axes:
        // devicePitch(X) = sensorYaw, deviceYaw(Y) = -sensorPitch, deviceRoll(Z) = sensorRoll
        let q = GyroQuaternion.fromEuler(roll: roll, pitch: yaw, yaw: -pitch)
        let sample = GyroMotionSample(
            timestamp: t,
            attitude: q,
            rotationRateX: dYaw,
            rotationRateY: -dPitch,
            rotationRateZ: dRoll
        )
        return (sensorYaw: yaw, sensorPitch: pitch, sensorRoll: roll, sample: sample)
    }

    public var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _isRunning
    }

    public var scenario: FakeCameraScenario {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _scenario
        }
        set {
            stateLock.lock()
            _scenario = newValue
            stateLock.unlock()
        }
    }

    public var currentPhaseSeconds: Double {
        renderQueue.sync {
            Double(max(0, frameIndex - 1)) * (1.0 / Double(frameRate))
        }
    }

    /// Resets synthetic timeline (or active video replay) back to frame 0 for deterministic tests.
    public func resetTimeline() {
        renderQueue.sync {
            self.frameIndex = 0
            if let url = self.replayVideoURL {
                try? self.openVideoReplayOnQueue(url: url)
            }
        }
    }

    /// Streams real `.mp4`/`.mov` frames through `FakeCameraCaptureEngine` (for real-video E2E replay!).
    public func loadVideoReplay(url: URL, loop: Bool = true) throws {
        try renderQueue.sync {
            self.replayVideoURL = url
            self.replayLoopEnabled = loop
            self.frameIndex = 0
            try self.openVideoReplayOnQueue(url: url)
        }
    }

    public func clearVideoReplay() {
        renderQueue.sync {
            self.replayAssetReader?.cancelReading()
            self.replayAssetReader = nil
            self.replayTrackOutput = nil
            self.replayVideoURL = nil
            self.frameIndex = 0
        }
    }

    private func openVideoReplayOnQueue(url: URL) throws {
        replayAssetReader?.cancelReading()
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .video).first else {
            throw NSError(domain: "dev.cameraduo.fakecamera", code: -3, userInfo: [NSLocalizedDescriptionKey: "No video track in replay asset"])
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [CFString: Any]
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw NSError(domain: "dev.cameraduo.fakecamera", code: -4, userInfo: [NSLocalizedDescriptionKey: "Cannot attach replay output"])
        }
        reader.add(output)
        reader.startReading()
        self.replayAssetReader = reader
        self.replayTrackOutput = output
    }

    public init(width: Int = 640, height: Int = 360, frameRate: Int = 15) {
        self.width = width
        self.height = height
        self.frameRate = max(1, frameRate)
    }

    deinit {
        stopRunning()
    }

    public func startRunning() {
        stateLock.lock()
        if _isRunning {
            stateLock.unlock()
            return
        }
        _isRunning = true
        stateLock.unlock()

        let intervalNs = UInt64(1_000_000_000 / frameRate)
        let source = DispatchSource.makeTimerSource(queue: renderQueue)
        source.schedule(deadline: .now(), repeating: .nanoseconds(Int(intervalNs)))
        source.setEventHandler { [weak self] in
            self?.renderNextFrameOnQueue()
        }
        stateLock.lock()
        self.timer = source
        stateLock.unlock()
        source.resume()
    }

    public func stopRunning() {
        stateLock.lock()
        _isRunning = false
        let existingTimer = timer
        timer = nil
        stateLock.unlock()
        existingTimer?.cancel()
    }

    /// Synchronously generates a single deterministic stereo frame pair (ideal for unit & integration tests).
    @discardableResult
    public func stepFrameSynchronously() -> (left: CVPixelBuffer, right: CVPixelBuffer, detections: [DetectedSubject])? {
        renderQueue.sync {
            self.renderNextFrameOnQueue()
            self.stateLock.lock()
            defer { self.stateLock.unlock() }
            guard let l = self.latestLeftBuffer, let r = self.latestRightBuffer else { return nil }
            return (l, r, self.latestDetections)
        }
    }

    public func latestCapturedStereoBuffers() -> (CVPixelBuffer, CVPixelBuffer)? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let l = latestLeftBuffer, let r = latestRightBuffer else { return nil }
        return (l, r)
    }

    public func latestCapturedWideBuffer() -> CVPixelBuffer? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return latestLeftBuffer
    }

    public func latestPreviewJPEG() -> Data? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return latestJPEGData
    }

    public func latestSyntheticDetections() -> [DetectedSubject] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return latestDetections
    }

    // MARK: - Simulator-Safe Video Recording (Start / Pause / Resume / Stop)

    public func startRecording(to url: URL) throws {
        try renderQueue.sync {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            let assetWriter = try AVAssetWriter(outputURL: url, fileType: .mov)
            let settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height
            ]
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            input.expectsMediaDataInRealTime = true
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: input,
                sourcePixelBufferAttributes: attrs
            )
            guard assetWriter.canAdd(input) else {
                throw NSError(domain: "dev.cameraduo.fakecamera", code: -1, userInfo: [NSLocalizedDescriptionKey: "Cannot attach FakeCamera video input"])
            }
            assetWriter.add(input)
            assetWriter.startWriting()
            assetWriter.startSession(atSourceTime: .zero)

            self.writer = assetWriter
            self.videoInput = input
            self.pixelBufferAdaptor = adaptor
            self.recordingURL = url
            self.recordingStarted = true
            self.recordingPaused = false
            self.recordedFrameCount = 0
        }
    }

    public func pauseRecording() {
        renderQueue.async { [weak self] in
            self?.recordingPaused = true
        }
    }

    public func resumeRecording() {
        renderQueue.async { [weak self] in
            self?.recordingPaused = false
        }
    }

    public func stopRecording() async throws -> URL? {
        let state: (AVAssetWriter?, AVAssetWriterInput?, URL?) = renderQueue.sync {
            let result = (self.writer, self.videoInput, self.recordingURL)
            self.writer = nil
            self.videoInput = nil
            self.pixelBufferAdaptor = nil
            self.recordingURL = nil
            self.recordingStarted = false
            self.recordingPaused = false
            return result
        }
        guard let activeWriter = state.0, let activeInput = state.1, let url = state.2 else {
            return nil
        }
        activeInput.markAsFinished()
        return try await withCheckedThrowingContinuation { continuation in
            activeWriter.finishWriting {
                if activeWriter.status == .completed {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(throwing: activeWriter.error ?? NSError(
                        domain: "dev.cameraduo.fakecamera",
                        code: -2,
                        userInfo: [NSLocalizedDescriptionKey: "FakeCamera writer failed to finalize"]
                    ))
                }
            }
        }
    }

    // MARK: - Synthetic Stereo Frame Rendering

    private func renderNextFrameOnQueue() {
        let phase = Double(frameIndex) * (1.0 / Double(frameRate))
        frameIndex += 1

        // Mode A: Real recorded video replay (`loadVideoReplay(url:)`)
        if let output = replayTrackOutput {
            var sampleBuffer = output.copyNextSampleBuffer()
            if sampleBuffer == nil, replayLoopEnabled, let url = replayVideoURL {
                try? openVideoReplayOnQueue(url: url)
                sampleBuffer = replayTrackOutput?.copyNextSampleBuffer()
            }
            if let sb = sampleBuffer, let pb = CMSampleBufferGetImageBuffer(sb) {
                let ciImg = CIImage(cvPixelBuffer: pb)
                let uiImg: UIImage = {
                    if let cg = ciContext.createCGImage(ciImg, from: ciImg.extent) {
                        return UIImage(cgImage: cg)
                    }
                    return UIImage()
                }()
                let jpeg = uiImg.jpegData(compressionQuality: 0.65)
                stateLock.lock()
                latestLeftBuffer = pb
                latestRightBuffer = pb
                latestJPEGData = jpeg
                latestDetections = []
                let callback = onFrameGenerated
                stateLock.unlock()
                callback?(uiImg, pb, pb, [])
                return
            }
        }

        // Mode B: Synthetic scenarios
        stateLock.lock()
        let activeScenario = _scenario
        let activeShake = _shakeProfile
        let motionCallback = onMotionSampleGenerated
        stateLock.unlock()

        let shake = Self.simulatedShakeAndGyro(profile: activeShake, phaseSeconds: phase)
        if activeShake != .none {
            motionCallback?(shake.sample)
        }

        let detections: [DetectedSubject]
        let leftPair: (CVPixelBuffer, UIImage)?
        let rightPair: (CVPixelBuffer, UIImage)?

        switch activeScenario {
        case .defaultMultiSubject:
            detections = Self.computeAnimatedSubjects(phaseSeconds: phase)
            leftPair = renderEyeFrame(subjects: detections, parallaxShiftPx: 0, phase: phase, shake: shake)
            rightPair = renderEyeFrame(subjects: detections, parallaxShiftPx: -10.0, phase: phase, shake: shake)
        case .trackingStressPlushie:
            let gt = Self.computePlushieStressGroundTruth(phaseSeconds: phase)
            if let box = gt.plushieBox, !gt.isOccluded {
                detections = [
                    DetectedSubject(
                        id: "fake-stress-plushie-0",
                        category: .face,
                        regionKind: .salientObject,
                        boundingBox: box,
                        confidence: 0.96,
                        label: "Plushie"
                    )
                ]
            } else {
                detections = []
            }
            leftPair = renderPlushieStressFrame(groundTruth: gt, parallaxShiftPx: 0, phase: phase)
            rightPair = renderPlushieStressFrame(groundTruth: gt, parallaxShiftPx: -10.0, phase: phase)
        case .stabilizationTarget:
            detections = []
            leftPair = renderStabilizationTargetFrame(parallaxShiftPx: 0, shake: shake)
            rightPair = renderStabilizationTargetFrame(parallaxShiftPx: -8.0, shake: shake)
        }

        guard let (leftBuffer, leftImage) = leftPair,
              let (rightBuffer, _) = rightPair
        else {
            return
        }

        let jpeg = leftImage.jpegData(compressionQuality: 0.65)

        // Append frame to active FakeCamera video recorder if recording & not paused
        if recordingStarted, !recordingPaused,
           let input = videoInput, let adaptor = pixelBufferAdaptor,
           input.isReadyForMoreMediaData {
            let pts = CMTime(value: recordedFrameCount, timescale: CMTimeScale(frameRate))
            if adaptor.append(leftBuffer, withPresentationTime: pts) {
                recordedFrameCount += 1
            }
        }

        stateLock.lock()
        latestLeftBuffer = leftBuffer
        latestRightBuffer = rightBuffer
        latestJPEGData = jpeg
        latestDetections = detections
        let callback = onFrameGenerated
        stateLock.unlock()

        callback?(leftImage, leftBuffer, rightBuffer, detections)
    }

    /// Deterministic animated trajectories for multi-region DockKit-trackable subjects:
    /// Human Face nested in Human Body, Animal Face nested in Animal Body, Vehicle, and Ball.
    public static func computeAnimatedSubjects(phaseSeconds t: Double) -> [DetectedSubject] {
        let personX = 0.22 + 0.09 * sin(t * 0.75)
        let personY = 0.14 + 0.03 * cos(t * 0.90)

        let animalX = 0.16 + 0.08 * cos(t * 0.65)
        let animalY = 0.56 + 0.03 * sin(t * 1.10)

        let vehicleX = 0.44 + 0.15 * sin(t * 0.55)
        let vehicleY = 0.54 + 0.015 * cos(t * 0.80)

        let ballX = 0.68 + 0.12 * cos(t * 1.35)
        let ballY = 0.24 + 0.12 * abs(sin(t * 1.65))

        return [
            DetectedSubject(
                id: "fake-human-body-0",
                category: .face,
                regionKind: .humanBody,
                boundingBox: NormalizedRect(x: personX, y: personY, width: 0.18, height: 0.36),
                confidence: 0.93,
                label: "Body"
            ),
            DetectedSubject(
                id: "fake-face-0",
                category: .face,
                regionKind: .humanFace,
                boundingBox: NormalizedRect(x: personX + 0.04, y: personY + 0.02, width: 0.10, height: 0.14),
                confidence: 0.96,
                label: "Face"
            ),
            DetectedSubject(
                id: "fake-animal-0",
                category: .animal,
                regionKind: .animalBody,
                boundingBox: NormalizedRect(x: animalX, y: animalY, width: 0.20, height: 0.22),
                confidence: 0.92,
                label: "Seal"
            ),
            DetectedSubject(
                id: "fake-animal-face-0",
                category: .animal,
                regionKind: .animalFace,
                boundingBox: NormalizedRect(x: animalX + 0.02, y: animalY + 0.03, width: 0.09, height: 0.11),
                confidence: 0.91,
                label: "Seal Face"
            ),
            DetectedSubject(
                id: "fake-vehicle-0",
                category: .vehicle,
                regionKind: .vehicle,
                boundingBox: NormalizedRect(x: vehicleX, y: vehicleY, width: 0.22, height: 0.16),
                confidence: 0.91,
                label: "EV Coupe"
            ),
            DetectedSubject(
                id: "fake-ball-0",
                category: .ball,
                regionKind: .ball,
                boundingBox: NormalizedRect(x: ballX, y: ballY, width: 0.10, height: 0.18),
                confidence: 0.94,
                label: "Ball"
            )
        ]
    }

    /// Deterministic 5-phase adversarial plushie tracking script (`10.5s` cycle):
    /// - Phase 1 (`0.0–2.5s`): Smooth pan right -> left across cluttered room + yellow shirt background
    /// - Phase 2 (`2.5–5.0s`): Z-depth zoom close (`1.55×`) -> pull far away (`0.55×`)
    /// - Phase 3 (`5.0–6.5s`): Foreground dark hand/sleeve sweeps completely across the plushie (`5.35–5.95s`)
    /// - Phase 4 (`6.5–8.5s`): Exits left edge completely (`6.8–7.6s`, yellow shirt visible) -> re-enters on right (`7.6–8.5s`)
    /// - Phase 5 (`8.5–10.5s`): Permanently offscreen (ONLY yellow shirt, yellow cup, and beige wall distractors!)
    public static func computePlushieStressGroundTruth(phaseSeconds rawT: Double) -> PlushieStressGroundTruth {
        let t = rawT.truncatingRemainder(dividingBy: 10.5)
        let baseW = 0.16
        let baseH = 0.30

        func boxAt(cx: Double, cy: Double, scale: Double) -> NormalizedRect {
            let w = baseW * scale
            let h = baseH * scale
            return NormalizedRect(
                x: min(max(cx - w / 2.0, 0.0), 1.0 - w),
                y: min(max(cy - h / 2.0, 0.0), 1.0 - h),
                width: w,
                height: h
            )
        }

        if t < 2.5 {
            // Phase 1: Smooth lateral pan across yellow shirt & room clutter
            let u = t / 2.5
            let cx = 0.48 + 0.22 * sin(u * .pi * 2.0)
            let cy = 0.50 + 0.05 * cos(u * .pi * 2.0)
            return PlushieStressGroundTruth(
                phaseName: "pan",
                plushieBox: boxAt(cx: cx, cy: cy, scale: 1.0),
                occluderBox: nil,
                isOccluded: false,
                isOffscreen: false
            )
        } else if t < 5.0 {
            // Phase 2: Z-depth approach (1.55x) -> retreat (0.55x) -> return (1.0x)
            let u = (t - 2.5) / 2.5
            let scale: Double
            if u < 0.40 {
                scale = 1.0 + 0.55 * (u / 0.40)
            } else if u < 0.85 {
                scale = 1.55 - 1.00 * ((u - 0.40) / 0.45)
            } else {
                scale = 0.55 + 0.45 * ((u - 0.85) / 0.15)
            }
            let cx = 0.48 + 0.08 * sin(u * .pi)
            let cy = 0.50
            return PlushieStressGroundTruth(
                phaseName: "z_zoom",
                plushieBox: boxAt(cx: cx, cy: cy, scale: scale),
                occluderBox: nil,
                isOccluded: false,
                isOffscreen: false
            )
        } else if t < 6.5 {
            // Phase 3: Foreground occluder sweeps left -> right across stationary/slow plushie
            let u = (t - 5.0) / 1.5
            let plushie = boxAt(cx: 0.50, cy: 0.50, scale: 1.0)
            let occW = 0.26
            let occX = -occW + u * (1.0 + occW * 2.0)
            let occluder = NormalizedRect(
                x: min(max(occX, 0.0), 1.0),
                y: 0.18,
                width: max(0.0, min(occX + occW, 1.0) - max(occX, 0.0)),
                height: 0.72
            )
            let occluded = (t >= 5.32 && t <= 5.95)
            return PlushieStressGroundTruth(
                phaseName: "occlusion",
                plushieBox: plushie,
                occluderBox: occluder.width > 0.01 ? occluder : nil,
                isOccluded: occluded,
                isOffscreen: false
            )
        } else if t < 8.5 {
            // Phase 4: Leaves left edge completely (6.80–7.55s) then re-enters on right side!
            if t < 6.80 {
                let u = (t - 6.50) / 0.30
                let cx = 0.50 - 0.44 * u
                return PlushieStressGroundTruth(
                    phaseName: "edge_exit",
                    plushieBox: boxAt(cx: max(0.08, cx), cy: 0.50, scale: 0.95),
                    occluderBox: nil,
                    isOccluded: false,
                    isOffscreen: false
                )
            } else if t < 7.55 {
                return PlushieStressGroundTruth(
                    phaseName: "edge_offscreen",
                    plushieBox: nil,
                    occluderBox: nil,
                    isOccluded: false,
                    isOffscreen: true
                )
            } else {
                let u = (t - 7.55) / 0.95
                let cx = 0.80 - 0.14 * u
                return PlushieStressGroundTruth(
                    phaseName: "opposite_reentry",
                    plushieBox: boxAt(cx: cx, cy: 0.50, scale: 0.95),
                    occluderBox: nil,
                    isOccluded: false,
                    isOffscreen: false
                )
            }
        } else {
            // Phase 5: Permanently offscreen — ONLY yellow shirt, yellow cup, and beige wall distractors!
            return PlushieStressGroundTruth(
                phaseName: "offscreen_distractors",
                plushieBox: nil,
                occluderBox: nil,
                isOccluded: false,
                isOffscreen: true
            )
        }
    }

    private func renderPlushieStressFrame(
        groundTruth gt: PlushieStressGroundTruth,
        parallaxShiftPx: CGFloat,
        phase: Double
    ) -> (CVPixelBuffer, UIImage)? {
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any]
        ]
        var pixelBuffer: CVPixelBuffer?
        guard CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pixelBuffer
        ) == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: baseAddress, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: bytesPerRow, space: colorSpace, bitmapInfo: bitmapInfo
        ) else { return nil }

        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        let w = CGFloat(width), h = CGFloat(height)

        // 1. Realistic cluttered indoor room backdrop (beige wall, wooden shelves, dark closet on left)
        ctx.setFillColor(UIColor(red: 0.80, green: 0.76, blue: 0.68, alpha: 1.0).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // Wood accent wall & shelf stripes
        ctx.setFillColor(UIColor(red: 0.42, green: 0.28, blue: 0.18, alpha: 1.0).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w * 0.22, height: h * 0.72))
        ctx.fill(CGRect(x: w * 0.68, y: h * 0.24, width: w * 0.32, height: h * 0.04))
        // Desk surface
        ctx.setFillColor(UIColor(red: 0.34, green: 0.25, blue: 0.19, alpha: 1.0).cgColor)
        ctx.fill(CGRect(x: 0, y: h * 0.74, width: w, height: h * 0.26))

        // 2. Prominent distractors that previously hijacked naive trackers:
        //    (a) Pale yellow shirt draped on chair (left-center)
        ctx.setFillColor(UIColor(red: 0.90, green: 0.85, blue: 0.62, alpha: 1.0).cgColor)
        let shirtRect = CGRect(x: w * 0.16, y: h * 0.48, width: w * 0.20, height: h * 0.34)
        ctx.addPath(CGPath(roundedRect: shirtRect, cornerWidth: 18, cornerHeight: 18, transform: nil))
        ctx.fillPath()
        //    (b) Bright yellow tumbler cup on desk (right)
        ctx.setFillColor(UIColor(red: 0.88, green: 0.84, blue: 0.32, alpha: 1.0).cgColor)
        let cupRect = CGRect(x: w * 0.76, y: h * 0.56, width: w * 0.10, height: h * 0.24)
        ctx.addPath(CGPath(roundedRect: cupRect, cornerWidth: 10, cornerHeight: 10, transform: nil))
        ctx.fillPath()
        //    (c) White folded towel on desk (upper-right)
        ctx.setFillColor(UIColor(red: 0.94, green: 0.92, blue: 0.90, alpha: 1.0).cgColor)
        ctx.fillEllipse(in: CGRect(x: w * 0.74, y: h * 0.28, width: w * 0.18, height: h * 0.14))

        // 3. Detailed multi-tone soccer-cat plushie (white head + headband + eyes + royal blue jersey + soccer ball!)
        if let pBox = gt.plushieBox {
            let r = CGRect(
                x: CGFloat(pBox.x) * w + parallaxShiftPx * 1.15,
                y: CGFloat(pBox.y) * h,
                width: CGFloat(pBox.width) * w,
                height: CGFloat(pBox.height) * h
            )
            // White cat head & ears
            ctx.setFillColor(UIColor(red: 0.97, green: 0.97, blue: 0.96, alpha: 1.0).cgColor)
            let headRect = CGRect(x: r.minX + r.width * 0.06, y: r.minY + r.height * 0.04, width: r.width * 0.88, height: r.height * 0.52)
            ctx.fillEllipse(in: headRect)
            ctx.setStrokeColor(UIColor(white: 0.18, alpha: 0.9).cgColor)
            ctx.setLineWidth(max(1.5, r.width * 0.025))
            ctx.strokeEllipse(in: headRect)
            // Black headband across forehead
            ctx.setFillColor(UIColor(white: 0.12, alpha: 1.0).cgColor)
            ctx.fill(CGRect(x: headRect.minX + headRect.width * 0.08, y: headRect.minY + headRect.height * 0.18, width: headRect.width * 0.84, height: max(2.0, headRect.height * 0.09)))
            // Eyes & whiskers
            let eyeSz = max(3.0, r.width * 0.08)
            ctx.fillEllipse(in: CGRect(x: headRect.minX + headRect.width * 0.28, y: headRect.minY + headRect.height * 0.44, width: eyeSz, height: eyeSz))
            ctx.fillEllipse(in: CGRect(x: headRect.minX + headRect.width * 0.64, y: headRect.minY + headRect.height * 0.44, width: eyeSz, height: eyeSz))
            // Royal blue jersey body + yellow collar + number stripe
            let jerseyRect = CGRect(x: r.minX + r.width * 0.10, y: r.minY + r.height * 0.50, width: r.width * 0.80, height: r.height * 0.46)
            ctx.setFillColor(UIColor(red: 0.14, green: 0.42, blue: 0.86, alpha: 1.0).cgColor)
            ctx.addPath(CGPath(roundedRect: jerseyRect, cornerWidth: r.width * 0.18, cornerHeight: r.width * 0.18, transform: nil))
            ctx.fillPath()
            ctx.setFillColor(UIColor(red: 0.95, green: 0.80, blue: 0.16, alpha: 1.0).cgColor)
            ctx.fill(CGRect(x: jerseyRect.midX - jerseyRect.width * 0.22, y: jerseyRect.minY, width: jerseyRect.width * 0.44, height: jerseyRect.height * 0.16))
            // High-contrast black-and-white soccer ball on left hip
            let ballD = r.width * 0.34
            let ballRect = CGRect(x: r.minX + r.width * 0.06, y: jerseyRect.midY - ballD * 0.35, width: ballD, height: ballD)
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fillEllipse(in: ballRect)
            ctx.setStrokeColor(UIColor.black.cgColor)
            ctx.setLineWidth(max(1.5, r.width * 0.025))
            ctx.strokeEllipse(in: ballRect)
            ctx.setFillColor(UIColor.black.cgColor)
            ctx.fillEllipse(in: ballRect.insetBy(dx: ballD * 0.28, dy: ballD * 0.28))
        }

        // 4. Foreground occluder (dark charcoal sleeve sweeping across lens in Phase 3)
        if let occ = gt.occluderBox, occ.width > 0.01 {
            let oRect = CGRect(
                x: CGFloat(occ.x) * w,
                y: CGFloat(occ.y) * h,
                width: CGFloat(occ.width) * w,
                height: CGFloat(occ.height) * h
            )
            ctx.setFillColor(UIColor(red: 0.14, green: 0.15, blue: 0.18, alpha: 1.0).cgColor)
            ctx.addPath(CGPath(roundedRect: oRect, cornerWidth: 24, cornerHeight: 24, transform: nil))
            ctx.fillPath()
        }

        // Subtle live heartbeat dot
        let pulse = 0.5 + 0.5 * sin(phase * 4.0)
        ctx.setFillColor(UIColor(red: 0.22, green: 0.80, blue: 0.86, alpha: CGFloat(0.45 + 0.45 * pulse)).cgColor)
        ctx.fillEllipse(in: CGRect(x: 16, y: 16, width: 8, height: 8))

        guard let cgImage = ctx.makeImage() else { return nil }
        return (buffer, UIImage(cgImage: cgImage))
    }

    private func renderEyeFrame(
        subjects: [DetectedSubject],
        parallaxShiftPx: CGFloat,
        phase: Double,
        shake: (sensorYaw: Double, sensorPitch: Double, sensorRoll: Double, sample: GyroMotionSample) = (0, 0, 0, GyroMotionSample(timestamp: 0, attitude: .identity, rotationRateX: 0, rotationRateY: 0, rotationRateZ: 0))
    ) -> (CVPixelBuffer, UIImage)? {
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any]
        ]
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        // Flip to top-left origin matching SwiftUI normalized coordinates
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)

        let w = CGFloat(width)
        let h = CGFloat(height)

        // Apply physical camera shake directly onto rendered world coordinates (exact inverse of camera motion!)
        let fovRad = 63.4 * .pi / 180.0
        let shakeShiftNormX = -(shake.sensorYaw / (fovRad * 0.5)) * 0.85
        let shakeShiftNormY = -(shake.sensorPitch / (fovRad * 0.32)) * 0.85
        let shakeDx = CGFloat(shakeShiftNormX) * (w * 0.5)
        let shakeDy = CGFloat(shakeShiftNormY) * (h * 0.5)
        if abs(shakeDx) > 1e-4 || abs(shakeDy) > 1e-4 || abs(shake.sensorRoll) > 1e-5 {
            ctx.translateBy(x: w * 0.5 + shakeDx, y: h * 0.5 + shakeDy)
            ctx.rotate(by: CGFloat(-shake.sensorRoll))
            ctx.translateBy(x: -w * 0.5, y: -h * 0.5)
        }

        // Studio twilight backdrop gradient
        let colors = [
            UIColor(red: 0.05, green: 0.08, blue: 0.14, alpha: 1.0).cgColor,
            UIColor(red: 0.09, green: 0.13, blue: 0.20, alpha: 1.0).cgColor,
            UIColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1.0).cgColor
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 0.55, 1.0]) {
            ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: h), options: [])
        }

        // Subtle perspective studio floor grid (gives real depth cue for stereo parallax!)
        ctx.setStrokeColor(UIColor(white: 1.0, alpha: 0.08).cgColor)
        ctx.setLineWidth(1.0)
        for row in 0..<5 {
            let y = h * (0.52 + CGFloat(row) * 0.11)
            ctx.move(to: CGPoint(x: 0, y: y))
            ctx.addLine(to: CGPoint(x: w, y: y))
        }
        ctx.strokePath()

        // Draw each animated subject with depth-proportional stereo parallax
        for subject in subjects {
            let depthScale: CGFloat = {
                switch subject.category {
                case .face: return 1.0
                case .animal: return 1.15
                case .vehicle: return 0.75
                case .ball: return 1.35
                }
            }()
            let rect = CGRect(
                x: CGFloat(subject.boundingBox.x) * w + parallaxShiftPx * depthScale,
                y: CGFloat(subject.boundingBox.y) * h,
                width: CGFloat(subject.boundingBox.width) * w,
                height: CGFloat(subject.boundingBox.height) * h
            )
            drawSyntheticSubject(subject.regionKind, in: rect, ctx: ctx)
        }

        // Live synthetic frame counter pulse dot in corner
        let pulse = 0.5 + 0.5 * sin(phase * 4.0)
        ctx.setFillColor(UIColor(red: 0.22, green: 0.80, blue: 0.86, alpha: CGFloat(0.45 + 0.45 * pulse)).cgColor)
        ctx.fillEllipse(in: CGRect(x: 16, y: 16, width: 8, height: 8))

        guard let cgImage = ctx.makeImage() else { return nil }
        return (buffer, UIImage(cgImage: cgImage))
    }

    /// Renders a clean dark background with a centered bright circular beacon so E2E tests can
    /// measure exact sub-pixel centroid jitter BEFORE vs AFTER `StereoRectifier` Dynamic EIS!
    private func renderStabilizationTargetFrame(
        parallaxShiftPx: CGFloat,
        shake: (sensorYaw: Double, sensorPitch: Double, sensorRoll: Double, sample: GyroMotionSample)
    ) -> (CVPixelBuffer, UIImage)? {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any]
        ]
        guard CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBuffer
        ) == kCVReturnSuccess, let buffer = pixelBuffer else {
            return nil
        }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        let w = CGFloat(width)
        let h = CGFloat(height)
        ctx.translateBy(x: 0, y: h)
        ctx.scaleBy(x: 1, y: -1)

        // Deep dark slate background
        ctx.setFillColor(UIColor(red: 0.04, green: 0.05, blue: 0.07, alpha: 1.0).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        // Apply physical camera shake (camera rotates +yaw/+pitch/+roll -> scene shifts opposite!)
        let fovRad = 63.4 * .pi / 180.0
        let shakeDx = CGFloat(-(shake.sensorYaw / (fovRad * 0.5)) * 0.85) * (w * 0.5)
        let shakeDy = CGFloat(-(shake.sensorPitch / (fovRad * 0.32)) * 0.85) * (h * 0.5)
        ctx.translateBy(x: w * 0.5 + shakeDx, y: h * 0.5 + shakeDy)
        ctx.rotate(by: CGFloat(-shake.sensorRoll))
        ctx.translateBy(x: -w * 0.5, y: -h * 0.5)

        // Centered bright white optical target beacon (diameter 36px)
        let r: CGFloat = 18
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fillEllipse(in: CGRect(x: w * 0.5 + parallaxShiftPx - r, y: h * 0.5 - r, width: r * 2, height: r * 2))

        guard let cgImage = ctx.makeImage() else { return nil }
        return (buffer, UIImage(cgImage: cgImage))
    }

    private func drawSyntheticSubject(_ regionKind: SubjectTrackingRegionKind, in rect: CGRect, ctx: CGContext) {
        switch regionKind {
        case .humanBody:
            let torso = CGRect(
                x: rect.minX + rect.width * 0.10,
                y: rect.minY + rect.height * 0.40,
                width: rect.width * 0.80,
                height: rect.height * 0.56
            )
            ctx.setFillColor(UIColor(red: 0.22, green: 0.34, blue: 0.48, alpha: 0.95).cgColor)
            ctx.addPath(CGPath(roundedRect: torso, cornerWidth: 14, cornerHeight: 14, transform: nil))
            ctx.fillPath()

        case .humanFace:
            // Stylized portrait face with warm skin tone, eyes & smile
            ctx.setFillColor(UIColor(red: 0.93, green: 0.78, blue: 0.66, alpha: 1.0).cgColor)
            ctx.fillEllipse(in: rect.insetBy(dx: 2, dy: 2))
            ctx.setFillColor(UIColor(red: 0.12, green: 0.14, blue: 0.18, alpha: 1.0).cgColor)
            let eyeY = rect.minY + rect.height * 0.38
            ctx.fillEllipse(in: CGRect(x: rect.minX + rect.width * 0.28, y: eyeY, width: 6, height: 6))
            ctx.fillEllipse(in: CGRect(x: rect.minX + rect.width * 0.62, y: eyeY, width: 6, height: 6))
            ctx.setStrokeColor(UIColor(red: 0.55, green: 0.26, blue: 0.24, alpha: 1.0).cgColor)
            ctx.setLineWidth(2.0)
            ctx.addArc(
                center: CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.62),
                radius: rect.width * 0.18,
                startAngle: 0.15 * .pi,
                endAngle: 0.85 * .pi,
                clockwise: false
            )
            ctx.strokePath()

        case .animalBody:
            // Cute stylized silver-blue seal body (Camera Duo mascot!)
            ctx.setFillColor(UIColor(red: 0.62, green: 0.72, blue: 0.82, alpha: 1.0).cgColor)
            ctx.fillEllipse(in: rect.insetBy(dx: 2, dy: 6))

        case .animalFace:
            ctx.setFillColor(UIColor(red: 0.74, green: 0.82, blue: 0.90, alpha: 1.0).cgColor)
            ctx.fillEllipse(in: rect.insetBy(dx: 2, dy: 2))
            ctx.setFillColor(UIColor(red: 0.08, green: 0.10, blue: 0.14, alpha: 1.0).cgColor)
            let eyeY = rect.minY + rect.height * 0.38
            ctx.fillEllipse(in: CGRect(x: rect.minX + rect.width * 0.26, y: eyeY, width: 6, height: 6))
            ctx.fillEllipse(in: CGRect(x: rect.minX + rect.width * 0.60, y: eyeY, width: 6, height: 6))
            ctx.fillEllipse(in: CGRect(x: rect.midX - 4, y: rect.minY + rect.height * 0.58, width: 8, height: 5))

        case .vehicle:
            // Sleek EV coupe silhouette with cabin & glowing headlights
            let body = CGRect(x: rect.minX, y: rect.minY + rect.height * 0.38, width: rect.width, height: rect.height * 0.44)
            let cabin = CGRect(x: rect.minX + rect.width * 0.20, y: rect.minY + rect.height * 0.12, width: rect.width * 0.56, height: rect.height * 0.34)
            ctx.setFillColor(UIColor(red: 0.22, green: 0.54, blue: 0.88, alpha: 1.0).cgColor)
            ctx.fill(body)
            ctx.fill(cabin)
            // Wheels
            ctx.setFillColor(UIColor(white: 0.10, alpha: 1.0).cgColor)
            let wheelSize = rect.height * 0.30
            ctx.fillEllipse(in: CGRect(x: rect.minX + rect.width * 0.14, y: rect.maxY - wheelSize, width: wheelSize, height: wheelSize))
            ctx.fillEllipse(in: CGRect(x: rect.maxX - rect.width * 0.14 - wheelSize, y: rect.maxY - wheelSize, width: wheelSize, height: wheelSize))
            // Headlight
            ctx.setFillColor(UIColor.yellow.cgColor)
            ctx.fill(CGRect(x: rect.maxX - 8, y: body.minY + 4, width: 7, height: 6))

        case .ball:
            // High-contrast bright orange sports sphere with seam lines
            let d = min(rect.width, rect.height)
            let sphereRect = CGRect(x: rect.midX - d / 2, y: rect.midY - d / 2, width: d, height: d)
            ctx.setFillColor(UIColor(red: 0.96, green: 0.50, blue: 0.14, alpha: 1.0).cgColor)
            ctx.fillEllipse(in: sphereRect)
            ctx.setStrokeColor(UIColor(white: 0.12, alpha: 0.85).cgColor)
            ctx.setLineWidth(2.0)
            ctx.strokeEllipse(in: sphereRect)
            ctx.move(to: CGPoint(x: sphereRect.minX, y: sphereRect.midY))
            ctx.addLine(to: CGPoint(x: sphereRect.maxX, y: sphereRect.midY))
            ctx.move(to: CGPoint(x: sphereRect.midX, y: sphereRect.minY))
            ctx.addLine(to: CGPoint(x: sphereRect.midX, y: sphereRect.maxY))
            ctx.strokePath()

        case .salientObject, .customPoint:
            break
        }
    }
}
