import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import ImageIO
import Photos
import CameraDuoCore
import UniformTypeIdentifiers

public enum SpatialMediaError: Error, LocalizedError {
    case imageCreationFailed
    case destinationCreationFailed
    case finalizeFailed
    case missingVideoTrack
    case photoLibraryDenied

    public var errorDescription: String? {
        switch self {
        case .imageCreationFailed: return "Failed to render stereo eye CGImage."
        case .destinationCreationFailed: return "Failed to create HEIC spatial photo destination."
        case .finalizeFailed: return "Failed to finalize Apple Stereo Spatial Photo (.heic)."
        case .missingVideoTrack: return "File does not contain a readable video track."
        case .photoLibraryDenied: return "尚未授權「照片」寫入權限，請至 iOS 設定 → 隱私權 → 照片 允許 Camera Duo 加入照片。"
        }
    }
}

/// Structured verification report confirming whether an exported `.mov` or `.heic`
/// satisfies Apple Vision Pro / Photos Spatial Video (MV-HEVC) or Spatial Photo (StereoPair HEIC) specs.
public struct SpatialVerificationReport: Equatable, Sendable {
    public let mediaType: String
    public let isValidSpatialMedia: Bool
    public let width: Int
    public let height: Int
    public let isHEVC: Bool
    public let isHDR10HLG: Bool
    public let frameRate: Double
    public let estimatedBitrateMbps: Double
    public let hasLeftEye: Bool
    public let hasRightEye: Bool
    public let hasStereoGroupOrMVHEVC: Bool
    public let baselineMillimeters: Double?
    public let horizontalFOVDegrees: Double?

    public var summaryBadge: String {
        if mediaType == "spatial-video" {
            let hdr = isHDR10HLG ? "10-bit HLG HDR" : "8-bit SDR"
            return isValidSpatialMedia
                ? "Verified MV-HEVC Spatial Video (\(width)×\(height) @ \(Int(frameRate.rounded()))fps · \(hdr))"
                : "2D Video (\(width)×\(height))"
        } else {
            return isValidSpatialMedia
                ? "Verified StereoPair Spatial Photo (\(width)×\(height) · HEIC)"
                : "2D Photo (\(width)×\(height))"
        }
    }
}

/// Writes genuine Apple Vision Pro **Spatial Photos (`.heic` StereoPair)** using ImageIO
/// `kCGImagePropertyGroups` (`kCGImagePropertyGroupTypeStereoPair`), camera intrinsics, and extrinsics.
public final class SpatialPhotoWriter {
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    public init() {}

    public func writeSpatialPhoto(
        leftImage: CGImage,
        rightImage: CGImage,
        calibration: StereoCalibrationProfile = .iPhone15ProDefault,
        to destinationURL: URL
    ) throws -> URL {
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try? FileManager.default.removeItem(at: destinationURL)
        }

        guard let destination = CGImageDestinationCreateWithURL(
            destinationURL as CFURL,
            UTType.heic.identifier as CFString,
            2,
            nil
        ) else {
            throw SpatialMediaError.destinationCreationFailed
        }

        let baselineMeters = calibration.baselineMillimeters / 1000.0
        let width = Double(leftImage.width)
        let height = Double(leftImage.height)
        let fx = width * 0.86
        let fy = width * 0.86
        let cx = width / 2.0
        let cy = height / 2.0
        let intrinsics: [Double] = [fx, 0, cx, 0, fy, cy, 0, 0, 1]
        let identityRotation: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]

        let stereoGroup: [CFString: Any] = [
            kCGImagePropertyGroupIndex: 0,
            kCGImagePropertyGroupType: kCGImagePropertyGroupTypeStereoPair,
            kCGImagePropertyGroupImageIndexLeft: 0,
            kCGImagePropertyGroupImageIndexRight: 1,
            kCGImagePropertyGroupImageBaseline: baselineMeters,
            kCGImagePropertyGroupImageDisparityAdjustment: calibration.convergenceShiftNormalized
        ]

        let leftProps: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.92,
            kCGImagePropertyGroups: [
                kCGImagePropertyGroupIndex: 0,
                kCGImagePropertyGroupType: kCGImagePropertyGroupTypeStereoPair,
                kCGImagePropertyGroupImageIsLeftImage: true
            ],
            kCGImagePropertyHEIFDictionary: [
                kIIOMetadata_CameraModelKey: [
                    kIIOCameraModel_ModelType: kIIOCameraModelType_SimplifiedPinhole,
                    kIIOCameraModel_Intrinsics: intrinsics
                ],
                kIIOMetadata_CameraExtrinsicsKey: [
                    kIIOCameraExtrinsics_CoordinateSystemID: 0,
                    kIIOCameraExtrinsics_Position: [0.0, 0.0, 0.0],
                    kIIOCameraExtrinsics_Rotation: identityRotation
                ]
            ]
        ]

        let rightProps: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.92,
            kCGImagePropertyGroups: [
                kCGImagePropertyGroupIndex: 0,
                kCGImagePropertyGroupType: kCGImagePropertyGroupTypeStereoPair,
                kCGImagePropertyGroupImageIsRightImage: true
            ],
            kCGImagePropertyHEIFDictionary: [
                kIIOMetadata_CameraModelKey: [
                    kIIOCameraModel_ModelType: kIIOCameraModelType_SimplifiedPinhole,
                    kIIOCameraModel_Intrinsics: intrinsics
                ],
                kIIOMetadata_CameraExtrinsicsKey: [
                    kIIOCameraExtrinsics_CoordinateSystemID: 0,
                    kIIOCameraExtrinsics_Position: [baselineMeters, 0.0, 0.0],
                    kIIOCameraExtrinsics_Rotation: identityRotation
                ]
            ]
        ]

        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGroups: [stereoGroup]
        ] as CFDictionary)
        CGImageDestinationAddImage(destination, leftImage, leftProps as CFDictionary)
        CGImageDestinationAddImage(destination, rightImage, rightProps as CFDictionary)

        guard CGImageDestinationFinalize(destination) else {
            throw SpatialMediaError.finalizeFailed
        }
        return destinationURL
    }

    public func writeSpatialPhoto(
        leftBuffer: CVPixelBuffer,
        rightBuffer: CVPixelBuffer,
        calibration: StereoCalibrationProfile = .iPhone15ProDefault,
        to destinationURL: URL
    ) throws -> URL {
        let leftCI = CIImage(cvPixelBuffer: leftBuffer)
        let rightCI = CIImage(cvPixelBuffer: rightBuffer)
        guard let leftCG = ciContext.createCGImage(leftCI, from: leftCI.extent),
              let rightCG = ciContext.createCGImage(rightCI, from: rightCI.extent)
        else {
            throw SpatialMediaError.imageCreationFailed
        }
        return try writeSpatialPhoto(leftImage: leftCG, rightImage: rightCG, calibration: calibration, to: destinationURL)
    }

    /// Rectifies a simultaneous `builtInDualWideCamera` Wide (1×) + Ultra-Wide (0.5×) constituent photo pair
    /// onto a matched optical plane (applying crop scale, vertical rectification, roll & convergence)
    /// and writes a genuine Apple Vision Pro **3D Spatial Photo (`.heic` StereoPair)**.
    public func writeRectifiedSpatialPhoto(
        wideImage: CGImage,
        ultraWideImage: CGImage,
        orientation: DeviceOrientation,
        calibration: StereoCalibrationProfile = .iPhone15ProDefault,
        to destinationURL: URL
    ) throws -> URL {
        let cgOrientation: CGImagePropertyOrientation = (orientation == .landscapeRight) ? .down : .up
        var wideCI = CIImage(cgImage: wideImage).oriented(cgOrientation)
        wideCI = wideCI.transformed(by: CGAffineTransform(translationX: -wideCI.extent.minX, y: -wideCI.extent.minY))
        let targetRect = wideCI.extent

        var uwCI = CIImage(cgImage: ultraWideImage).oriented(cgOrientation)
        uwCI = uwCI.transformed(by: CGAffineTransform(translationX: -uwCI.extent.minX, y: -uwCI.extent.minY))

        // Crop & scale Ultra-Wide onto the Wide optical plane matching `StereoCalibrationProfile`
        let cropScale = max(1.0, CGFloat(calibration.ultraWideCropScale))
        let baseScaleX = targetRect.width / max(1.0, uwCI.extent.width)
        let baseScaleY = targetRect.height / max(1.0, uwCI.extent.height)
        let uniformScale = max(baseScaleX, baseScaleY) * cropScale
        let rollRad = CGFloat(calibration.rollCorrectionDegrees) * .pi / 180.0
        let dx = CGFloat(calibration.convergenceShiftNormalized) * targetRect.width
        let dy = CGFloat(calibration.verticalRectificationOffset) * targetRect.height

        let uwCenterX = uwCI.extent.midX
        let uwCenterY = uwCI.extent.midY
        let targetCenterX = targetRect.midX
        let targetCenterY = targetRect.midY

        var transform = CGAffineTransform.identity
        transform = transform.translatedBy(x: targetCenterX + dx, y: targetCenterY + dy)
        if abs(rollRad) > 0.0001 {
            transform = transform.rotated(by: rollRad)
        }
        transform = transform.scaledBy(x: uniformScale, y: uniformScale)
        transform = transform.translatedBy(x: -uwCenterX, y: -uwCenterY)
        let rectifiedUW = uwCI.transformed(by: transform).cropped(to: targetRect)

        guard let wideCG = ciContext.createCGImage(wideCI, from: targetRect),
              let uwCG = ciContext.createCGImage(rectifiedUW, from: targetRect)
        else {
            throw SpatialMediaError.imageCreationFailed
        }

        // Physical horizontal baseline on iPhone 15 Pro:
        // - Landscape Left (USB-C right): Wide is left eye, Ultra-Wide is right eye.
        // - Landscape Right (USB-C left, rotated 180°): physical eye positions swap!
        let leftEye = (orientation == .landscapeRight) ? uwCG : wideCG
        let rightEye = (orientation == .landscapeRight) ? wideCG : uwCG
        return try writeSpatialPhoto(
            leftImage: leftEye,
            rightImage: rightEye,
            calibration: calibration,
            to: destinationURL
        )
    }

    /// Writes a standard upright 2D `.heic` photo (used automatically when holding iPhone vertically in Portrait).
    public func writeStandard2DPhoto(
        buffer: CVPixelBuffer,
        orientation: DeviceOrientation,
        to destinationURL: URL
    ) throws -> URL {
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try? FileManager.default.removeItem(at: destinationURL)
        }
        let ci = CIImage(cvPixelBuffer: buffer)
        guard let cg = ciContext.createCGImage(ci, from: ci.extent) else {
            throw SpatialMediaError.imageCreationFailed
        }
        guard let destination = CGImageDestinationCreateWithURL(
            destinationURL as CFURL,
            UTType.heic.identifier as CFString,
            1,
            nil
        ) else {
            throw SpatialMediaError.destinationCreationFailed
        }
        // Standard EXIF orientation values so vertical/inverted photos display upright in Photos & Google Photos
        let exifOrientation: UInt32
        switch orientation {
        case .portrait: exifOrientation = 6           // 90° CW
        case .portraitUpsideDown: exifOrientation = 8 // 270° CW
        case .landscapeLeft: exifOrientation = 1      // 0°
        case .landscapeRight: exifOrientation = 3     // 180°
        }
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.92,
            kCGImagePropertyOrientation: exifOrientation
        ]
        CGImageDestinationAddImage(destination, cg, props as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw SpatialMediaError.finalizeFailed
        }
        return destinationURL
    }

    public func saveSpatialPhotoToPhotosLibrary(fileURL: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw SpatialMediaError.photoLibraryDenied
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: fileURL)
        }
    }
}

/// Verifies recorded `.mov` (MV-HEVC Spatial Video) and `.heic` (StereoPair Spatial Photo) files
/// against Apple Vision Pro / CoreMedia / ImageIO spatial container requirements.
public enum SpatialMediaVerifier {
    public static func verifySpatialVideo(at url: URL) async throws -> SpatialVerificationReport {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw SpatialMediaError.missingVideoTrack
        }

        let naturalSize = try await track.load(.naturalSize)
        let nominalFPS = Double(try await track.load(.nominalFrameRate))
        let estimatedDataRate = Double(try await track.load(.estimatedDataRate))
        let descriptions = try await track.load(.formatDescriptions)

        var isHEVC = false
        var isHDR10HLG = false
        var hasLeft = false
        var hasRight = false
        var baselineMM: Double?
        var fovDeg: Double?

        if let desc = descriptions.first {
            isHEVC = (CMFormatDescriptionGetMediaSubType(desc) == kCMVideoCodecType_HEVC)
            if let ext = CMFormatDescriptionGetExtensions(desc) as? [String: Any] {
                if let left = ext[kCMFormatDescriptionExtension_HasLeftStereoEyeView as String] as? Bool {
                    hasLeft = left
                }
                if let right = ext[kCMFormatDescriptionExtension_HasRightStereoEyeView as String] as? Bool {
                    hasRight = right
                }
                if let baselineUm = ext[kCMFormatDescriptionExtension_StereoCameraBaseline as String] as? NSNumber {
                    baselineMM = baselineUm.doubleValue / 1000.0
                }
                if #available(iOS 17.4, macOS 14.4, *),
                   let fovMilli = ext[kCMFormatDescriptionExtension_HorizontalFieldOfView as String] as? NSNumber {
                    fovDeg = fovMilli.doubleValue / 1000.0
                }
                if let transfer = ext[kCMFormatDescriptionExtension_TransferFunction as String] as? String {
                    isHDR10HLG = transfer.contains("HLG") || transfer.contains("2100")
                }
            }
        }

        let valid = isHEVC && hasLeft && hasRight
        return SpatialVerificationReport(
            mediaType: "spatial-video",
            isValidSpatialMedia: valid,
            width: Int(abs(naturalSize.width)),
            height: Int(abs(naturalSize.height)),
            isHEVC: isHEVC,
            isHDR10HLG: isHDR10HLG,
            frameRate: nominalFPS,
            estimatedBitrateMbps: estimatedDataRate / 1_000_000.0,
            hasLeftEye: hasLeft,
            hasRightEye: hasRight,
            hasStereoGroupOrMVHEVC: valid,
            baselineMillimeters: baselineMM,
            horizontalFOVDegrees: fovDeg
        )
    }

    public static func verifySpatialPhoto(at url: URL) throws -> SpatialVerificationReport {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw SpatialMediaError.imageCreationFailed
        }
        let count = CGImageSourceGetCount(source)
        let containerProps = (CGImageSourceCopyProperties(source, nil) as? [String: Any]) ?? [:]
        let img0Props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]) ?? [:]
        let img1Props = count > 1 ? ((CGImageSourceCopyPropertiesAtIndex(source, 1, nil) as? [String: Any]) ?? [:]) : [:]

        let width = (img0Props[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue ?? 0
        let height = (img0Props[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue ?? 0

        var hasStereoPair = false
        var hasLeft = false
        var hasRight = false
        var baselineMM: Double?

        if let groups = containerProps[kCGImagePropertyGroups as String] as? [[String: Any]] {
            for group in groups {
                if let type = group[kCGImagePropertyGroupType as String] as? String,
                   type == (kCGImagePropertyGroupTypeStereoPair as String) {
                    hasStereoPair = true
                    if group[kCGImagePropertyGroupImageIndexLeft as String] != nil { hasLeft = true }
                    if group[kCGImagePropertyGroupImageIndexRight as String] != nil { hasRight = true }
                    if let b = (group[kCGImagePropertyGroupImageBaseline as String] as? NSNumber)?.doubleValue {
                        baselineMM = b * 1000.0
                    }
                }
            }
        }

        if let g0 = img0Props[kCGImagePropertyGroups as String] as? [String: Any],
           (g0[kCGImagePropertyGroupImageIsLeftImage as String] as? NSNumber)?.boolValue == true {
            hasLeft = true
            hasStereoPair = true
        }
        if let g1 = img1Props[kCGImagePropertyGroups as String] as? [String: Any],
           (g1[kCGImagePropertyGroupImageIsRightImage as String] as? NSNumber)?.boolValue == true {
            hasRight = true
            hasStereoPair = true
        }

        // Apple Vision Pro / iOS Native Spatial Photos encode stereo baseline in CameraExtrinsics Position (meters),
        // either at the image root or inside {HEIF} / {Groups}.
        func extractExtrinsicsPosition(from dict: [String: Any]) -> [Double]? {
            if let ext = dict[kIIOMetadata_CameraExtrinsicsKey as String] as? [String: Any],
               let pos = ext[kIIOCameraExtrinsics_Position as String] as? [NSNumber],
               pos.count >= 3 {
                return pos.map(\.doubleValue)
            }
            for (_, v) in dict {
                if let sub = v as? [String: Any], let found = extractExtrinsicsPosition(from: sub) {
                    return found
                }
            }
            return nil
        }

        if baselineMM == nil, let pos1 = extractExtrinsicsPosition(from: img1Props) {
            let pos0 = extractExtrinsicsPosition(from: img0Props) ?? [0, 0, 0]
            let dx = pos1[0] - pos0[0]
            let dy = pos1[1] - pos0[1]
            let dz = pos1[2] - pos0[2]
            let distMeters = sqrt(dx * dx + dy * dy + dz * dz)
            if distMeters > 0 {
                baselineMM = distMeters * 1000.0
            }
        }

        let valid = count >= 2 && hasStereoPair && hasLeft && hasRight
        return SpatialVerificationReport(
            mediaType: "spatial-photo",
            isValidSpatialMedia: valid,
            width: width,
            height: height,
            isHEVC: true,
            isHDR10HLG: false,
            frameRate: 0,
            estimatedBitrateMbps: 0,
            hasLeftEye: hasLeft,
            hasRightEye: hasRight,
            hasStereoGroupOrMVHEVC: hasStereoPair,
            baselineMillimeters: baselineMM,
            horizontalFOVDegrees: nil
        )
    }
}
