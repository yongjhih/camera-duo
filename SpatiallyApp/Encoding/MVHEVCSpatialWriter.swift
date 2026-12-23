import AVFoundation
import CoreMedia
import Foundation
import SpatiallyCore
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

    private let assetWriter: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let taggedAdaptor: AVAssetWriterInputTaggedPixelBufferGroupAdaptor
    private let audioInput: AVAssetWriterInput?
    private var hasStartedSession = false
    public private(set) var appendedFrameCount: Int = 0
    public private(set) var lastAppendFailureReason: String?

    public init(
        outputURL: URL,
        descriptor: MVHEVCDescriptor,
        sourcePixelFormat: OSType? = nil,
        enableAudio: Bool = true,
        videoTransform: CGAffineTransform = .identity
    ) throws {
        try descriptor.validate()
        guard VTIsStereoMVHEVCEncodeSupported() else {
            throw MVHEVCWriterError.hardwareMVHEVCUnsupported
        }

        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }

        self.outputURL = outputURL
        self.descriptor = descriptor

        do {
            self.assetWriter = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        } catch {
            throw MVHEVCWriterError.writerInitializationFailed(error.localizedDescription)
        }

        var compressionProps: [String: Any] = [
            kVTCompressionPropertyKey_AverageBitRate as String: descriptor.averageBitRateBitsPerSecond,
            kVTCompressionPropertyKey_ExpectedFrameRate as String: descriptor.frameRate,
            kVTCompressionPropertyKey_MVHEVCVideoLayerIDs as String: descriptor.videoLayerIDs as [NSNumber],
            kVTCompressionPropertyKey_MVHEVCViewIDs as String: descriptor.viewIDs as [NSNumber],
            kVTCompressionPropertyKey_MVHEVCLeftAndRightViewIDs as String: descriptor.leftAndRightViewIDs as [NSNumber],
            kVTCompressionPropertyKey_HasLeftStereoEyeView as String: descriptor.hasLeftStereoEyeView,
            kVTCompressionPropertyKey_HasRightStereoEyeView as String: descriptor.hasRightStereoEyeView,
            kVTCompressionPropertyKey_HeroEye as String: (
                descriptor.heroEye == .left
                    ? kCMFormatDescriptionHeroEye_Left
                    : kCMFormatDescriptionHeroEye_Right
            ),
            kVTCompressionPropertyKey_StereoCameraBaseline as String: descriptor.stereoCameraBaselineMicrometers,
            kVTCompressionPropertyKey_HorizontalDisparityAdjustment as String: descriptor.horizontalDisparityAdjustment
        ]

        if #available(iOS 17.4, macOS 14.4, *) {
            compressionProps[kVTCompressionPropertyKey_HorizontalFieldOfView as String] =
                descriptor.horizontalFieldOfViewMillidegrees
        }

        var videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: descriptor.dimensions.width,
            AVVideoHeightKey: descriptor.dimensions.height,
            AVVideoCompressionPropertiesKey: compressionProps
        ]

        if descriptor.hdrMode.isHDR {
            videoSettings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020
            ]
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
            throw MVHEVCWriterError.writerInitializationFailed("Cannot add MV-HEVC video input")
        }
        assetWriter.add(videoInput)
        self.videoInput = videoInput
        self.taggedAdaptor = AVAssetWriterInputTaggedPixelBufferGroupAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: sourceAttributes
        )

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
        guard let pool = taggedAdaptor.pixelBufferPool else { return nil }
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        return status == kCVReturnSuccess ? buffer : nil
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

        if !hasStartedSession {
            assetWriter.startSession(atSourceTime: presentationTime)
            hasStartedSession = true
        }

        guard videoInput.isReadyForMoreMediaData else { return false }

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
            withPresentationTime: presentationTime
        )
        if ok {
            appendedFrameCount += 1
        } else {
            lastAppendFailureReason = assetWriter.error?.localizedDescription ?? "AVAssetWriter status=\(assetWriter.status.rawValue)"
        }
        return ok
    }

    @discardableResult
    public func appendAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard hasStartedSession,
              assetWriter.status == .writing,
              let audioInput,
              audioInput.isReadyForMoreMediaData
        else {
            return false
        }
        return audioInput.append(sampleBuffer)
    }

    public func finish() async throws -> URL {
        guard hasStartedSession else {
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
}
