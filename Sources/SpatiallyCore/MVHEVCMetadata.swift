import Foundation

/// Preferred 2D fallback eye for non-spatial displays.
public enum HeroEye: String, Codable, CaseIterable, Sendable {
    case left = "Left"
    case right = "Right"
}

/// Errors thrown when validating MV-HEVC spatial video descriptors.
public enum MVHEVCValidationError: Error, Equatable, LocalizedError {
    case invalidLayerIDs
    case invalidViewIDs
    case missingStereoEye
    case invalidBaseline
    case invalidHorizontalFOV
    case disparityOutOfRange
    case invalidBitrate

    public var errorDescription: String? {
        switch self {
        case .invalidLayerIDs:
            return "MV-HEVC requires exactly two video layer IDs (e.g., [0, 1])."
        case .invalidViewIDs:
            return "MV-HEVC view IDs and left/right view mapping must each have 2 distinct entries."
        case .missingStereoEye:
            return "Both left and right stereo eye views must be enabled for spatial video."
        case .invalidBaseline:
            return "Stereo camera baseline must be greater than 0 micrometers."
        case .invalidHorizontalFOV:
            return "Horizontal field of view must be between 10° and 180° (10_000..180_000 millidegrees)."
        case .disparityOutOfRange:
            return "Horizontal disparity adjustment must be within [-10000, 10000]."
        case .invalidBitrate:
            return "Average video bitrate must be at least 1 Mbps."
        }
    }
}

/// Complete Apple MV-HEVC / Spatial Video metadata descriptor.
/// Mirrors VideoToolbox (`VTCompressionProperties`) and CoreMedia (`CMFormatDescription`) stereo keys.
public struct MVHEVCDescriptor: Equatable, Hashable, Codable, Sendable {
    public let videoLayerIDs: [Int]
    public let viewIDs: [Int]
    public let leftAndRightViewIDs: [Int]
    public let hasLeftStereoEyeView: Bool
    public let hasRightStereoEyeView: Bool
    public let heroEye: HeroEye
    /// Physical inter-lens baseline in micrometers (e.g., 19_200 = 19.2 mm on iPhone 15 Pro).
    public let stereoCameraBaselineMicrometers: UInt32
    /// Horizontal field of view in millidegrees (e.g., 63_400 = 63.4°).
    public let horizontalFieldOfViewMillidegrees: UInt32
    /// Horizontal disparity adjustment in CoreMedia uniform integer units `[-10000, 10000]`.
    public let horizontalDisparityAdjustment: Int32
    /// Target average bitrate in bits per second.
    public let averageBitRateBitsPerSecond: Int
    public let dimensions: VideoDimensions
    public let frameRate: Int
    public let hdrMode: HDRMode

    public init(
        videoLayerIDs: [Int] = [0, 1],
        viewIDs: [Int] = [0, 1],
        leftAndRightViewIDs: [Int] = [0, 1],
        hasLeftStereoEyeView: Bool = true,
        hasRightStereoEyeView: Bool = true,
        heroEye: HeroEye = .left,
        stereoCameraBaselineMicrometers: UInt32,
        horizontalFieldOfViewMillidegrees: UInt32,
        horizontalDisparityAdjustment: Int32,
        averageBitRateBitsPerSecond: Int,
        dimensions: VideoDimensions,
        frameRate: Int,
        hdrMode: HDRMode
    ) {
        self.videoLayerIDs = videoLayerIDs
        self.viewIDs = viewIDs
        self.leftAndRightViewIDs = leftAndRightViewIDs
        self.hasLeftStereoEyeView = hasLeftStereoEyeView
        self.hasRightStereoEyeView = hasRightStereoEyeView
        self.heroEye = heroEye
        self.stereoCameraBaselineMicrometers = stereoCameraBaselineMicrometers
        self.horizontalFieldOfViewMillidegrees = horizontalFieldOfViewMillidegrees
        self.horizontalDisparityAdjustment = horizontalDisparityAdjustment
        self.averageBitRateBitsPerSecond = averageBitRateBitsPerSecond
        self.dimensions = dimensions
        self.frameRate = frameRate
        self.hdrMode = hdrMode
    }

    /// Convenience factory combining a capture profile and stereo optical calibration.
    public static func make(
        profile: SpatialCaptureProfile,
        calibration: StereoCalibrationProfile,
        heroEye: HeroEye = .left
    ) -> MVHEVCDescriptor {
        MVHEVCDescriptor(
            videoLayerIDs: [0, 1],
            viewIDs: [0, 1],
            leftAndRightViewIDs: [0, 1],
            hasLeftStereoEyeView: true,
            hasRightStereoEyeView: true,
            heroEye: heroEye,
            stereoCameraBaselineMicrometers: calibration.baselineMicrometers,
            horizontalFieldOfViewMillidegrees: calibration.horizontalFOVMillidegrees,
            horizontalDisparityAdjustment: calibration.horizontalDisparityAdjustmentInt32,
            averageBitRateBitsPerSecond: Int((profile.targetBitrateMbps * 1_000_000.0).rounded()),
            dimensions: profile.dimensions,
            frameRate: profile.frameRate,
            hdrMode: profile.hdrMode
        )
    }

    /// Validates that all Apple Vision Pro MV-HEVC metadata invariants hold.
    public func validate() throws {
        guard videoLayerIDs.count == 2, Set(videoLayerIDs).count == 2 else {
            throw MVHEVCValidationError.invalidLayerIDs
        }
        guard viewIDs.count == 2,
              Set(viewIDs).count == 2,
              leftAndRightViewIDs.count == 2,
              Set(leftAndRightViewIDs) == Set(viewIDs) else {
            throw MVHEVCValidationError.invalidViewIDs
        }
        guard hasLeftStereoEyeView && hasRightStereoEyeView else {
            throw MVHEVCValidationError.missingStereoEye
        }
        guard stereoCameraBaselineMicrometers > 0 else {
            throw MVHEVCValidationError.invalidBaseline
        }
        guard (10_000...180_000).contains(horizontalFieldOfViewMillidegrees) else {
            throw MVHEVCValidationError.invalidHorizontalFOV
        }
        guard (-10_000...10_000).contains(horizontalDisparityAdjustment) else {
            throw MVHEVCValidationError.disparityOutOfRange
        }
        guard averageBitRateBitsPerSecond >= 1_000_000 else {
            throw MVHEVCValidationError.invalidBitrate
        }
    }

    /// Canonical key-value compression properties dictionary matching Apple's `kVTCompressionPropertyKey_*` strings.
    public func compressionPropertiesSummary() -> [String: String] {
        [
            "MVHEVCVideoLayerIDs": "\(videoLayerIDs)",
            "MVHEVCViewIDs": "\(viewIDs)",
            "MVHEVCLeftAndRightViewIDs": "\(leftAndRightViewIDs)",
            "HasLeftStereoEyeView": "\(hasLeftStereoEyeView)",
            "HasRightStereoEyeView": "\(hasRightStereoEyeView)",
            "HeroEye": heroEye.rawValue,
            "StereoCameraBaseline": "\(stereoCameraBaselineMicrometers) µm",
            "HorizontalFieldOfView": "\(Double(horizontalFieldOfViewMillidegrees) / 1000.0)°",
            "HorizontalDisparityAdjustment": "\(horizontalDisparityAdjustment)",
            "AverageBitRate": "\(averageBitRateBitsPerSecond) bps",
            "ExpectedFrameRate": "\(frameRate) fps",
            "ColorProfile": hdrMode.isHDR ? "ITU_R_2020 / HLG" : "ITU_R_709_2"
        ]
    }
}
