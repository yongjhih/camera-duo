import Foundation

/// Live preview rendering style in the SwiftUI viewfinder.
public enum StereoPreviewMode: Int32, Codable, CaseIterable, Sendable, Identifiable {
    case sideBySide = 0
    case anaglyphRedCyan = 1
    case leftEyeOnly = 2
    case rightEyeOnly = 3
    case splitCompare = 4

    public var id: Int32 { rawValue }

    public var displayName: String {
        switch self {
        case .sideBySide: return "SBS"
        case .anaglyphRedCyan: return "Anaglyph"
        case .leftEyeOnly: return "Left (1×)"
        case .rightEyeOnly: return "Right (0.5×→1×)"
        case .splitCompare: return "Split"
        }
    }
}

/// Pinhole camera intrinsic parameters (column-major 3×3 matrix K).
public struct CameraIntrinsics: Equatable, Codable, Sendable {
    public let fx: Double
    public let fy: Double
    public let cx: Double
    public let cy: Double
    public let referenceWidth: Double
    public let referenceHeight: Double

    public init(
        fx: Double,
        fy: Double,
        cx: Double,
        cy: Double,
        referenceWidth: Double,
        referenceHeight: Double
    ) {
        self.fx = fx
        self.fy = fy
        self.cx = cx
        self.cy = cy
        self.referenceWidth = max(1.0, referenceWidth)
        self.referenceHeight = max(1.0, referenceHeight)
    }

    /// Horizontal field of view in degrees computed from `fx` and `referenceWidth`.
    public var horizontalFOVDegrees: Double {
        guard fx > 0 else { return 0 }
        return 2.0 * atan(referenceWidth / (2.0 * fx)) * 180.0 / .pi
    }

    /// Scale intrinsics to a different target pixel resolution.
    public func scaled(to width: Double, height: Double) -> CameraIntrinsics {
        let sx = width / referenceWidth
        let sy = height / referenceHeight
        return CameraIntrinsics(
            fx: fx * sx,
            fy: fy * sy,
            cx: cx * sx,
            cy: cy * sy,
            referenceWidth: width,
            referenceHeight: height
        )
    }

    /// Approximate iPhone 15 Pro Main Wide (24mm eq.) intrinsics at 3840×2160.
    public static let iPhone15ProWide4K = CameraIntrinsics(
        fx: 3110.0,
        fy: 3110.0,
        cx: 1920.0,
        cy: 1080.0,
        referenceWidth: 3840.0,
        referenceHeight: 2160.0
    )

    /// Approximate iPhone 15 Pro Ultra-Wide (13mm eq.) intrinsics at 3840×2160.
    public static let iPhone15ProUltraWide4K = CameraIntrinsics(
        fx: 1620.0,
        fy: 1620.0,
        cx: 1920.0,
        cy: 1080.0,
        referenceWidth: 3840.0,
        referenceHeight: 2160.0
    )
}

/// Brown-Conrady radial (k1, k2) and tangential (p1, p2) distortion parameters.
public struct LensDistortionCoefficients: Equatable, Codable, Sendable {
    public let k1: Double
    public let k2: Double
    public let p1: Double
    public let p2: Double

    public init(k1: Double = 0, k2: Double = 0, p1: Double = 0, p2: Double = 0) {
        self.k1 = k1
        self.k2 = k2
        self.p1 = p1
        self.p2 = p2
    }

    /// Maps an undistorted normalized camera coordinate `(x, y)` to its distorted source sample coordinate.
    /// Used inside inverse-mapping Metal compute shaders when sampling the raw Ultra-Wide texture.
    public func applyDistortion(x: Double, y: Double) -> (x: Double, y: Double) {
        let r2 = x * x + y * y
        let r4 = r2 * r2
        let radial = 1.0 + k1 * r2 + k2 * r4
        let dx = x * radial + 2.0 * p1 * x * y + p2 * (r2 + 2.0 * x * x)
        let dy = y * radial + p1 * (r2 + 2.0 * y * y) + 2.0 * p2 * x * y
        return (dx, dy)
    }

    /// Iterative Newton-style undistortion from distorted normalized coordinates `(xd, yd)`.
    public func undistort(xd: Double, yd: Double, iterations: Int = 6) -> (x: Double, y: Double) {
        var x = xd
        var y = yd
        let count = max(1, iterations)
        for _ in 0..<count {
            let projected = applyDistortion(x: x, y: y)
            x += (xd - projected.x)
            y += (yd - projected.y)
        }
        return (x, y)
    }

    public static let zero = LensDistortionCoefficients()

    /// Mild barrel distortion compensation profile for Ultra-Wide 0.5× optical crop.
    public static let iPhone15ProUltraWide = LensDistortionCoefficients(
        k1: -0.065,
        k2: 0.018,
        p1: 0.0004,
        p2: -0.0003
    )
}

/// Optical alignment and stereo rectification configuration for dual-camera capture.
public struct StereoCalibrationProfile: Equatable, Codable, Sendable {
    /// Physical distance between Wide and Ultra-Wide lens centers in millimeters (~19.2 mm on iPhone 15 Pro).
    public var baselineMillimeters: Double
    /// Effective horizontal FOV of the rectified stereo output in degrees.
    public var horizontalFOVDegrees: Double
    /// Crop zoom factor applied to Ultra-Wide texture to match Wide 1× magnification (~1.92× - 2.0×).
    public var ultraWideCropScale: Double
    /// Vertical rectification offset in normalized texture coordinates (-0.05 ... +0.05) to eliminate vertical disparity.
    public var verticalRectificationOffset: Double
    /// Roll alignment angle in degrees to level Ultra-Wide relative to Wide.
    public var rollCorrectionDegrees: Double
    /// Convergence / horizontal disparity shift in normalized range (-0.10 ... +0.10).
    /// Positive pushes scene further behind the Vision Pro window; negative pulls forward.
    public var convergenceShiftNormalized: Double
    /// Radial/tangential lens distortion correction applied to Ultra-Wide sensor.
    public var ultraWideDistortion: LensDistortionCoefficients

    public init(
        baselineMillimeters: Double = 19.2,
        horizontalFOVDegrees: Double = 63.4,
        ultraWideCropScale: Double = 1.92,
        verticalRectificationOffset: Double = 0.0,
        rollCorrectionDegrees: Double = 0.0,
        convergenceShiftNormalized: Double = 0.008,
        ultraWideDistortion: LensDistortionCoefficients = .iPhone15ProUltraWide
    ) {
        self.baselineMillimeters = max(1.0, baselineMillimeters)
        self.horizontalFOVDegrees = min(max(horizontalFOVDegrees, 20.0), 180.0)
        self.ultraWideCropScale = min(max(ultraWideCropScale, 1.0), 4.0)
        self.verticalRectificationOffset = min(max(verticalRectificationOffset, -0.1), 0.1)
        self.rollCorrectionDegrees = min(max(rollCorrectionDegrees, -5.0), 5.0)
        self.convergenceShiftNormalized = min(max(convergenceShiftNormalized, -0.1), 0.1)
        self.ultraWideDistortion = ultraWideDistortion
    }

    /// Computes exact optical crop scale to match Wide and Ultra-Wide fields of view.
    public static func computeCropScale(
        wideIntrinsics: CameraIntrinsics,
        ultraWideIntrinsics: CameraIntrinsics
    ) -> Double {
        let wideFOVRad = wideIntrinsics.horizontalFOVDegrees * .pi / 180.0
        let ultraWideFOVRad = ultraWideIntrinsics.horizontalFOVDegrees * .pi / 180.0
        let denom = tan(wideFOVRad / 2.0)
        guard denom > 0.0001 else { return 1.0 }
        let ratio = tan(ultraWideFOVRad / 2.0) / denom
        return min(max(ratio, 1.0), 4.0)
    }

    /// Baseline converted to micrometers for `kCMFormatDescriptionExtension_StereoCameraBaseline`.
    public var baselineMicrometers: UInt32 {
        UInt32((baselineMillimeters * 1000.0).rounded())
    }

    /// Horizontal FOV converted to millidegrees for `kCMFormatDescriptionExtension_HorizontalFieldOfView`.
    public var horizontalFOVMillidegrees: UInt32 {
        UInt32((horizontalFOVDegrees * 1000.0).rounded())
    }

    /// CoreMedia horizontal disparity adjustment integer in range `[-10000, 10000]`.
    public var horizontalDisparityAdjustmentInt32: Int32 {
        let scaled = (convergenceShiftNormalized * 10_000.0).rounded()
        return Int32(min(max(scaled, -10_000.0), 10_000.0))
    }

    /// Build GPU uniform payload matching `StereoRectifyUniforms` in `StereoRectify.metal`.
    public func makeShaderUniforms(
        previewMode: StereoPreviewMode = .sideBySide,
        eisOutput: DynamicEISFrameOutput = .neutral
    ) -> StereoRectifyUniforms {
        let rad = Float(rollCorrectionDegrees * .pi / 180.0)
        let eisRoll = Float(eisOutput.compRollRadians)
        return StereoRectifyUniforms(
            cropScale: Float(ultraWideCropScale),
            verticalOffset: Float(verticalRectificationOffset),
            horizontalShift: Float(convergenceShiftNormalized),
            cosRoll: cos(rad),
            sinRoll: sin(rad),
            k1: Float(ultraWideDistortion.k1),
            k2: Float(ultraWideDistortion.k2),
            p1: Float(ultraWideDistortion.p1),
            p2: Float(ultraWideDistortion.p2),
            previewMode: previewMode.rawValue,
            eisScale: Float(max(1.0, min(eisOutput.cropScale, SpatialDynamicEISController.maxHarvestedManualZoomEISScale))),
            eisCosRoll: cos(eisRoll),
            eisSinRoll: sin(eisRoll),
            eisShiftX: Float(eisOutput.compShiftX),
            eisShiftY: Float(eisOutput.compShiftY)
        )
    }

    public static let iPhone15ProDefault = StereoCalibrationProfile()
}

/// C-ABI compatible GPU uniform buffer layout shared with `StereoRectify.metal`.
public struct StereoRectifyUniforms: Equatable, Sendable {
    public var cropScale: Float
    public var verticalOffset: Float
    public var horizontalShift: Float
    public var cosRoll: Float
    public var sinRoll: Float
    public var k1: Float
    public var k2: Float
    public var p1: Float
    public var p2: Float
    public var previewMode: Int32
    /// Stereo-locked dynamic EIS magnification (`1.0...1.14`) applied identically to Left & Right eyes!
    public var eisScale: Float
    public var eisCosRoll: Float
    public var eisSinRoll: Float
    public var eisShiftX: Float
    public var eisShiftY: Float

    public init(
        cropScale: Float,
        verticalOffset: Float,
        horizontalShift: Float,
        cosRoll: Float,
        sinRoll: Float,
        k1: Float,
        k2: Float,
        p1: Float,
        p2: Float,
        previewMode: Int32,
        eisScale: Float = 1.0,
        eisCosRoll: Float = 1.0,
        eisSinRoll: Float = 0.0,
        eisShiftX: Float = 0.0,
        eisShiftY: Float = 0.0
    ) {
        self.cropScale = cropScale
        self.verticalOffset = verticalOffset
        self.horizontalShift = horizontalShift
        self.cosRoll = cosRoll
        self.sinRoll = sinRoll
        self.k1 = k1
        self.k2 = k2
        self.p1 = p1
        self.p2 = p2
        self.previewMode = previewMode
        self.eisScale = eisScale
        self.eisCosRoll = eisCosRoll
        self.eisSinRoll = eisSinRoll
        self.eisShiftX = eisShiftX
        self.eisShiftY = eisShiftY
    }
}
