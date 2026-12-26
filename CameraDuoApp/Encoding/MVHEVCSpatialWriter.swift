import AVFoundation
import CoreMedia
import Foundation
import CameraDuoCore
import VideoToolbox

public enum MVHEVCWriterError: Error, LocalizedError {
    case hardwareMVHEVCUnsupported
    case writerInitializationFailed(String)
    case pixelBufferPoolUnavailable
    case notStarted

    public var errorDescription: String? {
        switch self {
        case .hardwareMVHEVCUnsupported:
            return "Hardware MV-HEVC encoding is not supported on this device."
        case .writerInitializationFailed(let detail):
            return "Failed to initialize MV-HEVC asset writer: \(detail)"
        case .pixelBufferPoolUnavailable:
            return "Unable to allocate destination pixel buffer from adaptor pool."
        case .notStarted:
            return "Writer session has not started."
        }
    }
}

/// Hardware MV-HEVC Spatial Video writer for Apple Vision Pro.
/// Uses `AVAssetWriterInputTaggedPixelBufferGroupAdaptor` + VideoToolbox MV-HEVC properties
/// so output `.mov` files carry full left/right eye views, baseline, FOV, and disparity metadata.
public final class MVHEVCSpatialWriter {
    public let outputURL: URL
    public let descriptor: MVHEVCDescriptor
    public let isSpatial3D: Bool

    private let assetWriter: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let taggedAdaptor: AVAssetWriterInputTaggedPixelBufferGroupAdaptor?
    private let standard2DAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private let audioInput: AVAssetWriterInput?
    private var hasStartedSession = false
    public private(set) var isPaused = false
    private var pausePendingResumeSync = false
    private var sessionStartPTS: CMTime = .invalid
    private var lastRawVideoPTS: CMTime = .invalid
    private var lastAppendedVideoPTS: CMTime = .invalid
    private var lastAppendedAudioPTS: CMTime = .invalid
    private var accumulatedPausedOffset: CMTime = .zero
    public private(set) var appendedFrameCount: Int = 0
    public private(set) var lastAppendFailureReason: String?

    private var nominalFrameDuration: CMTime {
        CMTime(value: 1, timescale: CMTimeScale(max(1, descriptor.frameRate)))
    }

    public init(
        outputURL: URL,
        descriptor: MVHEVCDescriptor,
        sourcePixelFormat: OSType? = nil,
        enableAudio: Bool = true,
        videoTransform: CGAffineTransform = .identity,
        isSpatial3D: Bool = true,
        isAppleLog: Bool = false
    ) throws {
        try descriptor.validate()
        if isSpatial3D {
            guard VTIsStereoMVHEVCEncodeSupported() else {
                throw MVHEVCWriterError.hardwareMVHEVCUnsupported
            }
        }

        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }

        self.outputURL = outputURL
        self.descriptor = descriptor
        self.isSpatial3D = isSpatial3D

        do {
            self.assetWriter = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
            // Crash- & swipe-kill-proof fragmented QuickTime `.mov`: flush a self-contained movie fragment
            // (`moof` + `mdat`) to disk every 2 seconds so even an abrupt SIGKILL / app swipe-away or
            // sudden power loss leaves a 100% playable `.mov` file up to the last 2 seconds!
            self.assetWriter.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        } catch {
            throw MVHEVCWriterError.writerInitializationFailed(error.localizedDescription)
        }

        var compressionProps: [String: Any] = [
            kVTCompressionPropertyKey_AverageBitRate as String: descriptor.averageBitRateBitsPerSecond,
            kVTCompressionPropertyKey_ExpectedFrameRate as String: descriptor.frameRate,
            // Enforce crisp 1-second IDR keyframe cadence so MV-HEVC Pause/Resume transitions
            // and Vision Pro timeline scrubbing always hit clean inter-view reference frames.
            kVTCompressionPropertyKey_MaxKeyFrameInterval as String: max(1, descriptor.frameRate),
            kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration as String: 1.0
        ]

        if isSpatial3D {
            compressionProps[kVTCompressionPropertyKey_MVHEVCVideoLayerIDs as String] = descriptor.videoLayerIDs as [NSNumber]
            compressionProps[kVTCompressionPropertyKey_MVHEVCViewIDs as String] = descriptor.viewIDs as [NSNumber]
            compressionProps[kVTCompressionPropertyKey_MVHEVCLeftAndRightViewIDs as String] = descriptor.leftAndRightViewIDs as [NSNumber]
            compressionProps[kVTCompressionPropertyKey_HasLeftStereoEyeView as String] = descriptor.hasLeftStereoEyeView
            compressionProps[kVTCompressionPropertyKey_HasRightStereoEyeView as String] = descriptor.hasRightStereoEyeView
            compressionProps[kVTCompressionPropertyKey_HeroEye as String] = (
                descriptor.heroEye == .left
                    ? kCMFormatDescriptionHeroEye_Left
                    : kCMFormatDescriptionHeroEye_Right
            )
            compressionProps[kVTCompressionPropertyKey_StereoCameraBaseline as String] = descriptor.stereoCameraBaselineMicrometers
            compressionProps[kVTCompressionPropertyKey_HorizontalDisparityAdjustment as String] = descriptor.horizontalDisparityAdjustment

            if #available(iOS 17.4, macOS 14.4, *) {
                compressionProps[kVTCompressionPropertyKey_HorizontalFieldOfView as String] =
                    descriptor.horizontalFieldOfViewMillidegrees
            }
        }

        var videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: descriptor.dimensions.width,
            AVVideoHeightKey: descriptor.dimensions.height,
            AVVideoCompressionPropertiesKey: compressionProps
        ]

        if descriptor.hdrMode.isHDR {
            // Never falsely tag Apple Log footage as HLG_BT2020; preserve Main10 encoding with BT.2020 primaries/matrix!
            if !isAppleLog {
                videoSettings[AVVideoColorPropertiesKey] = [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020
                ]
            }
            compressionProps[kVTCompressionPropertyKey_ProfileLevel as String] = kVTProfileLevel_HEVC_Main10_AutoLevel
            videoSettings[AVVideoCompressionPropertiesKey] = compressionProps
        }

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        videoInput.transform = videoTransform

        let pixelFormat: OSType = sourcePixelFormat ?? (
            descriptor.hdrMode.isHDR
                ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                : kCVPixelFormatType_32BGRA
        )

        let sourceAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
            kCVPixelBufferWidthKey as String: descriptor.dimensions.width,
            kCVPixelBufferHeightKey as String: descriptor.dimensions.height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]

        guard assetWriter.canAdd(videoInput) else {
            throw MVHEVCWriterError.writerInitializationFailed("Cannot add HEVC video input")
        }
        assetWriter.add(videoInput)
        self.videoInput = videoInput
        if isSpatial3D {
            self.taggedAdaptor = AVAssetWriterInputTaggedPixelBufferGroupAdaptor(
                assetWriterInput: videoInput,
                sourcePixelBufferAttributes: sourceAttributes
            )
            self.standard2DAdaptor = nil
        } else {
            self.taggedAdaptor = nil
            self.standard2DAdaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: videoInput,
                sourcePixelBufferAttributes: sourceAttributes
            )
        }

        if enableAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 192_000
            ]
            let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            audioInput.expectsMediaDataInRealTime = true
            if assetWriter.canAdd(audioInput) {
                assetWriter.add(audioInput)
                self.audioInput = audioInput
            } else {
                self.audioInput = nil
            }
        } else {
            self.audioInput = nil
        }
    }

    public func start() throws {
        guard assetWriter.startWriting() else {
            throw MVHEVCWriterError.writerInitializationFailed(
                assetWriter.error?.localizedDescription ?? "Unknown AVAssetWriter error"
            )
        }
    }

    public func makeReusablePixelBuffer() -> CVPixelBuffer? {
        guard let pool = taggedAdaptor?.pixelBufferPool ?? standard2DAdaptor?.pixelBufferPool else { return nil }
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        return status == kCVReturnSuccess ? buffer : nil
    }

    /// Pauses appending video & audio frames while keeping the MV-HEVC `.mov` session open.
    public func pause() {
        guard !isPaused else { return }
        isPaused = true
        pausePendingResumeSync = true
    }

    /// Resumes appending seamlessly; the paused gap is subtracted so the first resumed frame lands
    /// strictly one frame duration AFTER `lastAppendedVideoPTS` (never colliding with previous PTS!).
    public func resume() {
        isPaused = false
    }

    /// Computes a strictly monotonically increasing video PTS across any number of Pause/Resume cycles.
    private func computeAdjustedVideoPTS(for presentationTime: CMTime) -> CMTime? {
        guard presentationTime.isValid && !presentationTime.isIndefinite else { return nil }
        if isPaused {
            pausePendingResumeSync = true
            return nil
        }
        // Drop duplicate/out-of-order raw camera timestamps
        if lastRawVideoPTS.isValid && CMTimeCompare(presentationTime, lastRawVideoPTS) <= 0 {
            return nil
        }
        if pausePendingResumeSync {
            if lastAppendedVideoPTS.isValid {
                // Land the first resumed frame strictly 1 frame after the last appended video frame
                // so AVAssetWriter NEVER fails with duplicate PTS (-11800 / -16364)!
                let desiredNextPTS = CMTimeAdd(lastAppendedVideoPTS, nominalFrameDuration)
                let newOffset = CMTimeSubtract(presentationTime, desiredNextPTS)
                if CMTimeCompare(newOffset, accumulatedPausedOffset) > 0 {
                    accumulatedPausedOffset = newOffset
                }
            }
            pausePendingResumeSync = false
        }

        var adjustedPTS = CMTimeCompare(accumulatedPausedOffset, .zero) > 0
            ? CMTimeSubtract(presentationTime, accumulatedPausedOffset)
            : presentationTime

        // Final hard monotonic guardrail: adjustedPTS MUST be strictly > lastAppendedVideoPTS
        if lastAppendedVideoPTS.isValid && CMTimeCompare(adjustedPTS, lastAppendedVideoPTS) <= 0 {
            let bumped = CMTimeAdd(lastAppendedVideoPTS, nominalFrameDuration)
            let extraOffset = CMTimeSubtract(presentationTime, bumped)
            if CMTimeCompare(extraOffset, accumulatedPausedOffset) > 0 {
                accumulatedPausedOffset = extraOffset
            }
            adjustedPTS = bumped
        }
        return adjustedPTS
    }

    /// Appends a synchronized pair of left & right eye pixel buffers into a single MV-HEVC frame.
    @discardableResult
    public func appendStereoFrame(
        leftPixelBuffer: CVPixelBuffer,
        rightPixelBuffer: CVPixelBuffer,
        presentationTime: CMTime
    ) -> Bool {
        guard assetWriter.status == .writing else { return false }
        // AVAssetWriterInputTaggedPixelBufferGroupAdaptor requires IOSurface-backed buffers.
        guard CVPixelBufferGetIOSurface(leftPixelBuffer) != nil,
              CVPixelBufferGetIOSurface(rightPixelBuffer) != nil
        else {
            return false
        }

        guard let taggedAdaptor, videoInput.isReadyForMoreMediaData else { return false }

        guard let adjustedPTS = computeAdjustedVideoPTS(for: presentationTime) else {
            return false
        }

        if !hasStartedSession {
            assetWriter.startSession(atSourceTime: adjustedPTS)
            sessionStartPTS = adjustedPTS
            hasStartedSession = true
        }

        let leftTagged = CMTaggedBuffer(
            tags: [.videoLayerID(0), .stereoView(.leftEye)],
            pixelBuffer: leftPixelBuffer
        )
        let rightTagged = CMTaggedBuffer(
            tags: [.videoLayerID(1), .stereoView(.rightEye)],
            pixelBuffer: rightPixelBuffer
        )

        let ok = taggedAdaptor.appendTaggedBuffers(
            [leftTagged, rightTagged],
            withPresentationTime: adjustedPTS
        )
        if ok {
            lastRawVideoPTS = presentationTime
            lastAppendedVideoPTS = adjustedPTS
            appendedFrameCount += 1
        } else {
            lastAppendFailureReason = assetWriter.error?.localizedDescription ?? "AVAssetWriter status=\(assetWriter.status.rawValue)"
        }
        return ok
    }

    /// Appends a single-lens 2D HEVC frame (used automatically when holding iPhone vertically in Portrait).
    @discardableResult
    public func append2DFrame(
        pixelBuffer: CVPixelBuffer,
        presentationTime: CMTime
    ) -> Bool {
        guard !isSpatial3D, let standard2DAdaptor, assetWriter.status == .writing, videoInput.isReadyForMoreMediaData else {
            return false
        }
        guard let adjustedPTS = computeAdjustedVideoPTS(for: presentationTime) else {
            return false
        }
        if !hasStartedSession {
            assetWriter.startSession(atSourceTime: adjustedPTS)
            sessionStartPTS = adjustedPTS
            hasStartedSession = true
        }
        let ok = standard2DAdaptor.append(pixelBuffer, withPresentationTime: adjustedPTS)
        if ok {
            lastRawVideoPTS = presentationTime
            lastAppendedVideoPTS = adjustedPTS
            appendedFrameCount += 1
        } else {
            lastAppendFailureReason = assetWriter.error?.localizedDescription ?? "AVAssetWriter status=\(assetWriter.status.rawValue)"
        }
        return ok
    }

    @discardableResult
    public func appendAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard hasStartedSession,
              !isPaused,
              !pausePendingResumeSync,
              assetWriter.status == .writing,
              let audioInput,
              audioInput.isReadyForMoreMediaData
        else {
            return false
        }
        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard rawPTS.isValid && !rawPTS.isIndefinite else { return false }
        let shiftedPTS = CMTimeCompare(accumulatedPausedOffset, .zero) > 0
            ? CMTimeSubtract(rawPTS, accumulatedPausedOffset)
            : rawPTS

        // Guard against audio packets landing before session start or overlapping previous audio PTS after resume!
        if sessionStartPTS.isValid && CMTimeCompare(shiftedPTS, sessionStartPTS) < 0 {
            return false
        }
        if lastAppendedAudioPTS.isValid && CMTimeCompare(shiftedPTS, lastAppendedAudioPTS) <= 0 {
            return false
        }

        let ok: Bool
        if CMTimeCompare(accumulatedPausedOffset, .zero) > 0 {
            guard let shifted = Self.shiftSampleBufferTiming(
                sampleBuffer,
                by: CMTimeMultiply(accumulatedPausedOffset, multiplier: -1)
            ) else {
                return false
            }
            ok = audioInput.append(shifted)
        } else {
            ok = audioInput.append(sampleBuffer)
        }
        if ok {
            lastAppendedAudioPTS = shiftedPTS
        }
        return ok
    }

    private static func shiftSampleBufferTiming(_ sampleBuffer: CMSampleBuffer, by delta: CMTime) -> CMSampleBuffer? {
        var count: CMItemCount = 0
        guard CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count) == noErr,
              count > 0
        else {
            return nil
        }
        var timings = Array(repeating: CMSampleTimingInfo(), count: Int(count))
        guard CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: count, arrayToFill: &timings, entriesNeededOut: &count) == noErr else {
            return nil
        }
        for i in 0..<timings.count {
            if timings[i].presentationTimeStamp.isValid {
                timings[i].presentationTimeStamp = CMTimeAdd(timings[i].presentationTimeStamp, delta)
            }
            if timings[i].decodeTimeStamp.isValid {
                timings[i].decodeTimeStamp = CMTimeAdd(timings[i].decodeTimeStamp, delta)
            }
        }
        var output: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: count,
            sampleTimingArray: &timings,
            sampleBufferOut: &output
        ) == noErr else {
            return nil
        }
        return output
    }

    public func finish() async throws -> URL {
        if assetWriter.status == .failed {
            throw assetWriter.error
                ?? MVHEVCWriterError.writerInitializationFailed(lastAppendFailureReason ?? "AVAssetWriter failed")
        }
        guard hasStartedSession, assetWriter.status == .writing else {
            assetWriter.cancelWriting()
            throw MVHEVCWriterError.notStarted
        }
        videoInput.markAsFinished()
        audioInput?.markAsFinished()
        await assetWriter.finishWriting()
        if let error = assetWriter.error {
            throw error
        }
        return outputURL
    }

    /// Best-effort synchronous flush used strictly inside `UIApplication.willTerminateNotification`
    /// so swiping the app away from the App Switcher finalizes the trailing fragment before exit.
    public func finishSynchronously(timeoutSeconds: TimeInterval = 1.5) -> URL? {
        guard hasStartedSession, assetWriter.status == .writing else { return nil }
        videoInput.markAsFinished()
        audioInput?.markAsFinished()
        let sem = DispatchSemaphore(value: 0)
        assetWriter.finishWriting {
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + timeoutSeconds)
        return FileManager.default.fileExists(atPath: outputURL.path) ? outputURL : nil
    }
}
