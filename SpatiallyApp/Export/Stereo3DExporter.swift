import AVFoundation
import CoreImage
import Foundation
import Photos
import SpatiallyCore
import VideoToolbox

public enum StereoExportError: Error, LocalizedError {
    case missingVideoTrack
    case exportFailed(String)

    public var errorDescription: String? {
        switch self {
        case .missingVideoTrack:
            return "Input file does not contain a readable video track."
        case .exportFailed(let reason):
            return "3D export failed: \(reason)"
        }
    }
}

/// Converts Apple MV-HEVC Spatial Videos into Side-by-Side (SBS) or Over-Under (OU) 3D MP4 files
/// for YouTube 3D, Meta Quest, and cross-platform sharing, and saves MV-HEVC clips to Photos.
public final class Stereo3DExporter {
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    public init() {}

    /// Saves an MV-HEVC `.mov` file into the iOS Photos Library so iCloud syncs it to Apple Vision Pro.
    public func saveToPhotosLibrary(videoURL: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw StereoExportError.exportFailed("Photo Library write permission denied.")
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: videoURL)
        }
    }

    /// Exports an MV-HEVC video into the requested SBS or Over-Under stereo layout.
    public func exportStereoVideo(
        sourceURL: URL,
        destinationURL: URL,
        format: StereoExportFormat,
        swapEyes: Bool = false
    ) async throws -> URL {
        if format == .mvhevcNative {
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
            return destinationURL
        }

        let asset = AVURLAsset(url: sourceURL)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw StereoExportError.missingVideoTrack
        }

        let naturalSize = try await videoTrack.load(.naturalSize)
        let sourceDims = VideoDimensions(
            width: Int(abs(naturalSize.width)),
            height: Int(abs(naturalSize.height))
        )
        let layout = StereoExportLayout.make(
            sourcePerEye: sourceDims,
            format: format,
            swapEyes: swapEyes
        )

        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }

        let reader = try AVAssetReader(asset: asset)
        let formatDescriptions = try await videoTrack.load(.formatDescriptions)
        let isHEVCSource = formatDescriptions.contains { desc in
            CMFormatDescriptionGetMediaSubType(desc) == kCMVideoCodecType_HEVC
        }

        var readerSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        if isHEVCSource {
            readerSettings[AVVideoDecompressionPropertiesKey] = [
                kVTDecompressionPropertyKey_RequestedMVHEVCVideoLayerIDs as String: [0, 1] as [NSNumber]
            ]
        }
        let trackOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: readerSettings)
        reader.add(trackOutput)

        let writer = try AVAssetWriter(outputURL: destinationURL, fileType: .mp4)
        let writerSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: layout.outputDimensions.width,
            AVVideoHeightKey: layout.outputDimensions.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(layout.targetBitrateMbps * 1_000_000.0)
            ]
        ]
        let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: writerSettings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: writerInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: layout.outputDimensions.width,
                kCVPixelBufferHeightKey as String: layout.outputDimensions.height
            ]
        )
        writer.add(writerInput)

        guard reader.startReading(), writer.startWriting() else {
            throw StereoExportError.exportFailed("Unable to start AVAssetReader / AVAssetWriter.")
        }
        writer.startSession(atSourceTime: .zero)

        var appendedFrames = 0
        while let sample = trackOutput.copyNextSampleBuffer() {
            while !writerInput.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            guard let pool = adaptor.pixelBufferPool else { continue }
            var outBuffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outBuffer)
            guard let destinationBuffer = outBuffer else { continue }

            let (leftImg, rightImg) = extractEyeImages(from: sample)
            if let leftImg, let rightImg {
                let composed = composeStereoCIImage(left: leftImg, right: rightImg, layout: layout)
                ciContext.render(composed, to: destinationBuffer)
                if adaptor.append(destinationBuffer, withPresentationTime: pts) {
                    appendedFrames += 1
                }
            }
        }

        guard appendedFrames > 0 else {
            writer.cancelWriting()
            throw StereoExportError.exportFailed("No video frames could be decoded from source clip.")
        }

        writerInput.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error {
            throw StereoExportError.exportFailed(error.localizedDescription)
        }
        return destinationURL
    }

    private func extractEyeImages(from sampleBuffer: CMSampleBuffer) -> (CIImage?, CIImage?) {
        if let taggedBuffers = sampleBuffer.taggedBuffers, taggedBuffers.count >= 2 {
            var left: CIImage?
            var right: CIImage?
            for item in taggedBuffers {
                if case .pixelBuffer(let pb) = item.buffer {
                    if item.tags.contains(.stereoView(.leftEye)) {
                        left = CIImage(cvPixelBuffer: pb)
                    } else if item.tags.contains(.stereoView(.rightEye)) {
                        right = CIImage(cvPixelBuffer: pb)
                    }
                }
            }
            if left != nil && right != nil { return (left, right) }
        }
        if let pb = CMSampleBufferGetImageBuffer(sampleBuffer) {
            let img = CIImage(cvPixelBuffer: pb)
            return (img, img)
        }
        return (nil, nil)
    }

    private func composeStereoCIImage(
        left: CIImage,
        right: CIImage,
        layout: StereoExportLayout
    ) -> CIImage {
        let canvasExtent = CGRect(
            x: 0,
            y: 0,
            width: layout.outputDimensions.width,
            height: layout.outputDimensions.height
        )
        let leftPlaced = place(image: left, in: layout.leftEyeRect)
        let rightPlaced = place(image: right, in: layout.rightEyeRect)
        return rightPlaced.composited(over: leftPlaced).cropped(to: canvasExtent)
    }

    private func place(image: CIImage, in rect: PixelRect) -> CIImage {
        let sx = CGFloat(rect.width) / max(1, image.extent.width)
        let sy = CGFloat(rect.height) / max(1, image.extent.height)
        return image
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            .transformed(by: CGAffineTransform(translationX: CGFloat(rect.x), y: CGFloat(rect.y)))
    }
}
