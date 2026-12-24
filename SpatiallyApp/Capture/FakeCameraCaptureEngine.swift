import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import SpatiallyCore
import UIKit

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

    private let renderQueue = DispatchQueue(label: "dev.spatially.fakecamera.render", qos: .userInitiated)
    private let stateLock = NSLock()
    private var timer: DispatchSourceTimer?
    private var frameIndex: Int = 0
    private var _isRunning = false

    private var latestLeftBuffer: CVPixelBuffer?
    private var latestRightBuffer: CVPixelBuffer?
    private var latestJPEGData: Data?
    private var latestDetections: [DetectedSubject] = []

    // Simulator-safe AVAssetWriter for real .mov recording with full Pause/Resume continuity
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var recordingURL: URL?
    private var recordingStarted = false
    private var recordingPaused = false
    private var recordedFrameCount: Int64 = 0

    public var onFrameGenerated: (@Sendable (UIImage, CVPixelBuffer, CVPixelBuffer, [DetectedSubject]) -> Void)?

    public var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _isRunning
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
                throw NSError(domain: "dev.spatially.fakecamera", code: -1, userInfo: [NSLocalizedDescriptionKey: "Cannot attach FakeCamera video input"])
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
                        domain: "dev.spatially.fakecamera",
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

        let detections = Self.computeAnimatedSubjects(phaseSeconds: phase)

        guard let (leftBuffer, leftImage) = renderEyeFrame(subjects: detections, parallaxShiftPx: 0, phase: phase),
              let (rightBuffer, _) = renderEyeFrame(subjects: detections, parallaxShiftPx: -10.0, phase: phase)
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

    /// Deterministic animated trajectories for all 4 DockKit-trackable categories:
    /// Face, Animal, Vehicle, and Ball.
    public static func computeAnimatedSubjects(phaseSeconds t: Double) -> [DetectedSubject] {
        let faceX = 0.24 + 0.10 * sin(t * 0.75)
        let faceY = 0.22 + 0.04 * cos(t * 0.90)

        let animalX = 0.18 + 0.09 * cos(t * 0.65)
        let animalY = 0.56 + 0.03 * sin(t * 1.10)

        let vehicleX = 0.44 + 0.16 * sin(t * 0.55)
        let vehicleY = 0.54 + 0.015 * cos(t * 0.80)

        let ballX = 0.68 + 0.12 * cos(t * 1.35)
        let ballY = 0.28 + 0.12 * abs(sin(t * 1.65))

        return [
            DetectedSubject(
                id: "fake-face-0",
                category: .face,
                boundingBox: NormalizedRect(x: faceX, y: faceY, width: 0.14, height: 0.24),
                confidence: 0.96,
                label: "Face"
            ),
            DetectedSubject(
                id: "fake-animal-0",
                category: .animal,
                boundingBox: NormalizedRect(x: animalX, y: animalY, width: 0.16, height: 0.20),
                confidence: 0.92,
                label: "Seal"
            ),
            DetectedSubject(
                id: "fake-vehicle-0",
                category: .vehicle,
                boundingBox: NormalizedRect(x: vehicleX, y: vehicleY, width: 0.22, height: 0.16),
                confidence: 0.91,
                label: "EV Coupe"
            ),
            DetectedSubject(
                id: "fake-ball-0",
                category: .ball,
                boundingBox: NormalizedRect(x: ballX, y: ballY, width: 0.10, height: 0.18),
                confidence: 0.94,
                label: "Ball"
            )
        ]
    }

    private func renderEyeFrame(
        subjects: [DetectedSubject],
        parallaxShiftPx: CGFloat,
        phase: Double
    ) -> (CVPixelBuffer, UIImage)? {
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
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
            drawSyntheticSubject(subject.category, in: rect, ctx: ctx)
        }

        // Live synthetic frame counter pulse dot in corner
        let pulse = 0.5 + 0.5 * sin(phase * 4.0)
        ctx.setFillColor(UIColor(red: 0.22, green: 0.80, blue: 0.86, alpha: CGFloat(0.45 + 0.45 * pulse)).cgColor)
        ctx.fillEllipse(in: CGRect(x: 16, y: 16, width: 8, height: 8))

        guard let cgImage = ctx.makeImage() else { return nil }
        return (buffer, UIImage(cgImage: cgImage))
    }

    private func drawSyntheticSubject(_ category: TrackableSubjectCategory, in rect: CGRect, ctx: CGContext) {
        switch category {
        case .face:
            // Stylized portrait face with warm skin tone, eyes & smile
            ctx.setFillColor(UIColor(red: 0.93, green: 0.78, blue: 0.66, alpha: 1.0).cgColor)
            ctx.fillEllipse(in: rect.insetBy(dx: 4, dy: 4))
            ctx.setFillColor(UIColor(red: 0.12, green: 0.14, blue: 0.18, alpha: 1.0).cgColor)
            let eyeY = rect.minY + rect.height * 0.38
            ctx.fillEllipse(in: CGRect(x: rect.minX + rect.width * 0.28, y: eyeY, width: 7, height: 7))
            ctx.fillEllipse(in: CGRect(x: rect.minX + rect.width * 0.62, y: eyeY, width: 7, height: 7))
            ctx.setStrokeColor(UIColor(red: 0.55, green: 0.26, blue: 0.24, alpha: 1.0).cgColor)
            ctx.setLineWidth(2.5)
            ctx.addArc(
                center: CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.62),
                radius: rect.width * 0.18,
                startAngle: 0.15 * .pi,
                endAngle: 0.85 * .pi,
                clockwise: false
            )
            ctx.strokePath()

        case .animal:
            // Cute stylized silver-blue seal (Spatially mascot!)
            ctx.setFillColor(UIColor(red: 0.62, green: 0.72, blue: 0.82, alpha: 1.0).cgColor)
            ctx.fillEllipse(in: rect.insetBy(dx: 2, dy: 6))
            ctx.setFillColor(UIColor(red: 0.08, green: 0.10, blue: 0.14, alpha: 1.0).cgColor)
            let eyeY = rect.minY + rect.height * 0.36
            ctx.fillEllipse(in: CGRect(x: rect.minX + rect.width * 0.30, y: eyeY, width: 9, height: 9))
            ctx.fillEllipse(in: CGRect(x: rect.minX + rect.width * 0.60, y: eyeY, width: 9, height: 9))
            ctx.fillEllipse(in: CGRect(x: rect.midX - 5, y: rect.minY + rect.height * 0.54, width: 10, height: 6))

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
        }
    }
}
