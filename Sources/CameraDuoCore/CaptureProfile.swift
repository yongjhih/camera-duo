import Foundation

/// Recording architecture route for Apple Vision Pro spatial video capture.
public enum CaptureRoute: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Route A: Apple iOS 18+ high-level system API (`AVCaptureMovieFileOutput.isSpatialVideoCaptureEnabled`).
    /// Locked to 1080p 30fps on iPhone 15 Pro, but system handles stereo alignment and MV-HEVC muxing.
    case routeANativeAPI = "route-a-native"

    /// Route B: Custom dual-camera pipeline (`AVCaptureMultiCamSession` + Metal rectification + VideoToolbox MV-HEVC).
    /// Unlocks 4K 30fps HDR and 1080p 60fps HDR on iPhone 15 Pro / 16 Pro (iOS 17.0+).
    case routeBCustomMultiCam = "route-b-multicam"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .routeANativeAPI:
            return "Route A · Native Spatial API (iOS 18+)"
        case .routeBCustomMultiCam:
            return "Route B · Custom Multi-Cam MV-HEVC (iOS 17+)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .routeANativeAPI: return "Route A"
        case .routeBCustomMultiCam: return "Route B"
        }
    }
}

/// Dynamic range / bit-depth mode for MV-HEVC encoding.
public enum HDRMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case sdr8Bit = "sdr-8bit"
    case hlg10Bit = "hlg-10bit"
    case dolbyVision10Bit = "dolby-vision-10bit"

    public var id: String { rawValue }

    public var isHDR: Bool {
        self != .sdr8Bit
    }

    public var bitDepth: Int {
        isHDR ? 10 : 8
    }

    public var label: String {
        switch self {
        case .sdr8Bit: return "8-bit SDR"
        case .hlg10Bit: return "10-bit HLG HDR"
        case .dolbyVision10Bit: return "10-bit PQ / Dolby HDR"
        }
    }
}

/// Resolution descriptor for per-eye stereo output.
public struct VideoDimensions: Equatable, Hashable, Codable, Sendable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = max(16, width)
        self.height = max(16, height)
    }

    public var aspectRatio: Double {
        Double(width) / Double(height)
    }

    public var pixelCount: Int {
        width * height
    }

    public var label: String {
        switch (width, height) {
        case (3840, 2160): return "4K UHD"
        case (1920, 1080): return "1080p HD"
        case (8160, 7200): return "8K Immersive"
        default: return "\(width)×\(height)"
        }
    }
}

/// A concrete spatial video recording preset.
public struct SpatialCaptureProfile: Equatable, Hashable, Codable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let route: CaptureRoute
    public let dimensions: VideoDimensions
    public let frameRate: Int
    public let hdrMode: HDRMode
    /// Combined stereo MV-HEVC bitrate in megabits per second (Mbps).
    public let targetBitrateMbps: Double
    public let minIOSMajorVersion: Int
    public let recommendedMaxClipMinutes: Int
    public let summary: String

    public init(
        id: String,
        name: String,
        route: CaptureRoute,
        dimensions: VideoDimensions,
        frameRate: Int,
        hdrMode: HDRMode,
        targetBitrateMbps: Double,
        minIOSMajorVersion: Int,
        recommendedMaxClipMinutes: Int,
        summary: String
    ) {
        self.id = id
        self.name = name
        self.route = route
        self.dimensions = dimensions
        self.frameRate = max(1, frameRate)
        self.hdrMode = hdrMode
        self.targetBitrateMbps = max(1.0, targetBitrateMbps)
        self.minIOSMajorVersion = minIOSMajorVersion
        self.recommendedMaxClipMinutes = max(1, recommendedMaxClipMinutes)
        self.summary = summary
    }

    /// Approximate megabytes written per minute of recording (decimal MB = 1_000_000 bytes).
    public var megabytesPerMinute: Double {
        (targetBitrateMbps * 60.0) / 8.0
    }

    /// Approximate gigabytes written per hour of recording.
    public var gigabytesPerHour: Double {
        (megabytesPerMinute * 60.0) / 1000.0
    }

    /// Approximate bytes per second.
    public var bytesPerSecond: Double {
        (targetBitrateMbps * 1_000_000.0) / 8.0
    }

    /// Create a copy with a user-tuned bitrate clamped to safe bounds for the profile.
    public func withBitrateMbps(_ mbps: Double) -> SpatialCaptureProfile {
        let range = bitrateRangeMbps
        let clamped = min(max(mbps, range.lowerBound), range.upperBound)
        return SpatialCaptureProfile(
            id: id,
            name: name,
            route: route,
            dimensions: dimensions,
            frameRate: frameRate,
            hdrMode: hdrMode,
            targetBitrateMbps: clamped,
            minIOSMajorVersion: minIOSMajorVersion,
            recommendedMaxClipMinutes: recommendedMaxClipMinutes,
            summary: summary
        )
    }

    /// Safe bitrate tuning range in Mbps for this profile.
    public var bitrateRangeMbps: ClosedRange<Double> {
        switch (dimensions.width >= 3840, frameRate >= 60, hdrMode.isHDR) {
        case (true, _, true): return 35.0...100.0
        case (true, _, false): return 25.0...80.0
        case (false, true, true): return 24.0...70.0
        case (false, true, false): return 18.0...55.0
        default: return 12.0...40.0
        }
    }

    // MARK: - Built-in Presets

    public static let routeB4K30HDR = SpatialCaptureProfile(
        id: "route-b-4k30-hdr",
        name: "4K 30fps HDR",
        route: .routeBCustomMultiCam,
        dimensions: VideoDimensions(width: 3840, height: 2160),
        frameRate: 30,
        hdrMode: .hlg10Bit,
        targetBitrateMbps: 60.0,
        minIOSMajorVersion: 17,
        recommendedMaxClipMinutes: 5,
        summary: "Maximum stereo sharpness and 10-bit HLG HDR for Apple Vision Pro Micro-OLED playback."
    )

    public static let routeB1080p60HDR = SpatialCaptureProfile(
        id: "route-b-1080p60-hdr",
        name: "1080p 60fps HDR",
        route: .routeBCustomMultiCam,
        dimensions: VideoDimensions(width: 1920, height: 1080),
        frameRate: 60,
        hdrMode: .hlg10Bit,
        targetBitrateMbps: 40.0,
        minIOSMajorVersion: 17,
        recommendedMaxClipMinutes: 10,
        summary: "Smooth 60fps motion with 10-bit HLG HDR for sports, pets, and handheld scenes."
    )

    public static let routeB4K30SDR = SpatialCaptureProfile(
        id: "route-b-4k30-sdr",
        name: "4K 30fps SDR",
        route: .routeBCustomMultiCam,
        dimensions: VideoDimensions(width: 3840, height: 2160),
        frameRate: 30,
        hdrMode: .sdr8Bit,
        targetBitrateMbps: 45.0,
        minIOSMajorVersion: 17,
        recommendedMaxClipMinutes: 8,
        summary: "4K spatial detail with lower thermal load and broad compatibility for 3D SBS export."
    )

    public static let routeB1080p60SDR = SpatialCaptureProfile(
        id: "route-b-1080p60-sdr",
        name: "1080p 60fps SDR",
        route: .routeBCustomMultiCam,
        dimensions: VideoDimensions(width: 1920, height: 1080),
        frameRate: 60,
        hdrMode: .sdr8Bit,
        targetBitrateMbps: 32.0,
        minIOSMajorVersion: 17,
        recommendedMaxClipMinutes: 15,
        summary: "Balanced 60fps motion in 8-bit SDR for cooler continuous recording."
    )

    public static let routeB1080p30HDR = SpatialCaptureProfile(
        id: "route-b-1080p30-hdr",
        name: "1080p 30fps HDR",
        route: .routeBCustomMultiCam,
        dimensions: VideoDimensions(width: 1920, height: 1080),
        frameRate: 30,
        hdrMode: .hlg10Bit,
        targetBitrateMbps: 28.0,
        minIOSMajorVersion: 17,
        recommendedMaxClipMinutes: 18,
        summary: "Balanced 1080p 30fps with 10-bit HLG HDR dynamic range and gentle thermal footprint."
    )

    public static let routeANative1080p30 = SpatialCaptureProfile(
        id: "route-a-1080p30-native",
        name: "Native 1080p 30fps",
        route: .routeANativeAPI,
        dimensions: VideoDimensions(width: 1920, height: 1080),
        frameRate: 30,
        hdrMode: .sdr8Bit,
        targetBitrateMbps: 22.0,
        minIOSMajorVersion: 18,
        recommendedMaxClipMinutes: 30,
        summary: "Official iOS 18+ AVCaptureMovieFileOutput spatial capture with automatic Apple optical alignment."
    )

    public static let allPresets: [SpatialCaptureProfile] = [
        .routeB4K30HDR,
        .routeB1080p60HDR,
        .routeB4K30SDR,
        .routeANative1080p30
    ]

    /// Complete 3 × 2 matrix: (4K | 60fps | Standard) × (HDR | !HDR).
    public static let allMatrixPresets: [SpatialCaptureProfile] = [
        .routeB4K30HDR,
        .routeB4K30SDR,
        .routeB1080p60HDR,
        .routeB1080p60SDR,
        .routeB1080p30HDR,
        .routeANative1080p30
    ]

    /// Condensed 3-tier resolution/FPS classification (`4K`, `60fps`, `Standard`).
    public var qualityTier: SpatialQualityTier {
        if dimensions.width >= 3840 { return .uhd4K }
        if frameRate >= 60 { return .smooth60fps }
        return .standard
    }

    /// Ordered 5-stop Quality ↔ Low-Heat ladder for the single-seekbar controller:
    /// `0` (Coolest / Low Power) -> `4` (Maximum Quality 4K HDR).
    public static let qualityHeatLadder: [SpatialCaptureProfile] = [
        .routeANative1080p30, // 0: 保守低溫 1K 30fps
        .routeB1080p30HDR,    // 1: 低溫 1K 30fps HDR
        .routeB1080p60SDR,    // 2: 均衡 60fps SDR
        .routeB1080p60HDR,    // 3: 高流暢 60fps HDR
        .routeB4K30HDR        // 4: 最高畫質 4K 30fps HDR
    ]

    /// Maps this profile to its nearest stop (`0...4`) on the Quality ↔ Low-Heat seekbar.
    public var qualityLadderIndex: Int {
        if let exact = Self.qualityHeatLadder.firstIndex(where: { $0.id == id }) {
            return exact
        }
        // 4K SDR sits between 60fps SDR (2) and 60fps HDR (3)
        if dimensions.width >= 3840 { return hdrMode.isHDR ? 4 : 3 }
        if frameRate >= 60 { return hdrMode.isHDR ? 3 : 2 }
        return hdrMode.isHDR ? 1 : 0
    }

    public static func forQualityLadderIndex(_ index: Int) -> SpatialCaptureProfile {
        let clamped = min(max(index, 0), qualityHeatLadder.count - 1)
        return qualityHeatLadder[clamped]
    }

    /// Maps `(4K | 60fps | Standard) × (HDR | !HDR)` directly to the matching capture profile.
    public static func forTier(_ tier: SpatialQualityTier, hdr: Bool) -> SpatialCaptureProfile {
        switch (tier, hdr) {
        case (.uhd4K, true): return .routeB4K30HDR
        case (.uhd4K, false): return .routeB4K30SDR
        case (.smooth60fps, true): return .routeB1080p60HDR
        case (.smooth60fps, false): return .routeB1080p60SDR
        case (.standard, true): return .routeB1080p30HDR
        case (.standard, false): return .routeANative1080p30
        }
    }
}

/// Condensed 3-option resolution/FPS selector orthogonal to HDR / !HDR.
public enum SpatialQualityTier: String, CaseIterable, Identifiable, Codable, Sendable {
    case uhd4K
    case smooth60fps
    case standard

    public var id: String { rawValue }

    public var next: SpatialQualityTier {
        switch self {
        case .uhd4K: return .smooth60fps
        case .smooth60fps: return .standard
        case .standard: return .uhd4K
        }
    }
}

/// Hardware benchmark entry comparing Apple Immersive / VR180 / iPhone Spatial Video workflows.
public struct HardwareBenchmarkTier: Equatable, Codable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let resolutionPerEye: String
    public let frameRate: Int
    public let fovDegrees: Int
    public let gigabytesPerMinute: Double
    public let approximateBudgetUSD: Int
    public let workflowNotes: String

    public init(
        id: String,
        name: String,
        resolutionPerEye: String,
        frameRate: Int,
        fovDegrees: Int,
        gigabytesPerMinute: Double,
        approximateBudgetUSD: Int,
        workflowNotes: String
    ) {
        self.id = id
        self.name = name
        self.resolutionPerEye = resolutionPerEye
        self.frameRate = frameRate
        self.fovDegrees = fovDegrees
        self.gigabytesPerMinute = gigabytesPerMinute
        self.approximateBudgetUSD = approximateBudgetUSD
        self.workflowNotes = workflowNotes
    }

    public static let referenceTiers: [HardwareBenchmarkTier] = [
        HardwareBenchmarkTier(
            id: "ursa-cine-immersive",
            name: "Blackmagic URSA Cine Immersive",
            resolutionPerEye: "8160×7200",
            frameRate: 90,
            fovDegrees: 180,
            gigabytesPerMinute: 215.0,
            approximateBudgetUSD: 29995,
            workflowNotes: "Native Apple Immersive Video (BRAW -> DaVinci Resolve Studio -> Static Foveation MV-HEVC)."
        ),
        HardwareBenchmarkTier(
            id: "canon-r5c-dual-fisheye",
            name: "Canon EOS R5 C + RF 5.2mm Dual Fisheye",
            resolutionPerEye: "4096×4096 (8K single sensor)",
            frameRate: 60,
            fovDegrees: 180,
            gigabytesPerMinute: 19.5,
            approximateBudgetUSD: 5800,
            workflowNotes: "180° VR stereo RAW via Canon EOS VR Utility -> APMP / MV-HEVC."
        ),
        HardwareBenchmarkTier(
            id: "canon-r7-rfs-dual",
            name: "Canon EOS R7 + RF-S 3.9mm Dual Fisheye",
            resolutionPerEye: "2048×2048 (4K single sensor)",
            frameRate: 30,
            fovDegrees: 144,
            gigabytesPerMinute: 1.35,
            approximateBudgetUSD: 2200,
            workflowNotes: "Autofocus APS-C dual fisheye using standard V60/V90 SD cards."
        ),
        HardwareBenchmarkTier(
            id: "cameraduo-route-b-4k30",
            name: "iPhone 15 Pro + Camera Duo (Route B 4K30 HDR)",
            resolutionPerEye: "3840×2160",
            frameRate: 30,
            fovDegrees: 63,
            gigabytesPerMinute: 0.45,
            approximateBudgetUSD: 0,
            workflowNotes: "Custom AVCaptureMultiCamSession + Metal rectification + VideoToolbox 10-bit HLG MV-HEVC."
        ),
        HardwareBenchmarkTier(
            id: "iphone-native-1080p30",
            name: "iPhone 15 Pro Native Camera",
            resolutionPerEye: "1920×1080",
            frameRate: 30,
            fovDegrees: 63,
            gigabytesPerMinute: 0.13,
            approximateBudgetUSD: 0,
            workflowNotes: "Built-in iOS Camera spatial mode (SDR, 1080p 30fps, ~17 Mbps)."
        )
    ]
}

/// Storage & recording budget estimator.
public struct StorageEstimate: Equatable, Sendable {
    public let durationSeconds: Double
    public let estimatedBytes: UInt64
    public let megabytesPerMinute: Double
    public let maxMinutesForAvailableStorage: Double

    public var estimatedMegabytes: Double {
        Double(estimatedBytes) / 1_000_000.0
    }

    public var estimatedGigabytes: Double {
        Double(estimatedBytes) / 1_000_000_000.0
    }
}

/// Negotiates a safe `CVPixelBuffer` format guaranteed to be present in `availableFormats`
/// (preventing `AVCaptureVideoDataOutput.setVideoSettings:` NSInvalidArgumentException crashes on hardware).
public enum PixelFormatNegotiator {
    public static let yCbCr10BiPlanarVideoRange: UInt32 = 0x78343230 // 'x420'
    public static let yCbCr8BiPlanarFullRange: UInt32 = 0x34323066   // '420f'
    public static let yCbCr8BiPlanarVideoRange: UInt32 = 0x34323076  // '420v'
    public static let bgra32: UInt32 = 0x42475241                    // 'BGRA'

    /// Selects the highest-fidelity pixel format supported by BOTH the desired HDR mode and `availableFormats`.
    /// Returns `nil` only when `availableFormats` is empty (caller should leave `videoSettings` empty/default).
    public static func selectFormat(preferHDR: Bool, availableFormats: [UInt32]) -> UInt32? {
        guard !availableFormats.isEmpty else { return nil }
        let preferenceOrder: [UInt32] = preferHDR
            ? [yCbCr10BiPlanarVideoRange, yCbCr8BiPlanarFullRange, yCbCr8BiPlanarVideoRange, bgra32]
            : [bgra32, yCbCr8BiPlanarFullRange, yCbCr8BiPlanarVideoRange, yCbCr10BiPlanarVideoRange]

        for candidate in preferenceOrder where availableFormats.contains(candidate) {
            return candidate
        }
        return availableFormats.first
    }
}

public enum StorageEstimator {
    /// Reserve headroom (bytes) so iOS never runs completely out of disk space during recording.
    public static let safetyReserveBytes: UInt64 = 1_500_000_000 // 1.5 GB

    public static func estimate(
        profile: SpatialCaptureProfile,
        durationSeconds: Double,
        availableStorageBytes: UInt64
    ) -> StorageEstimate {
        let clampedDuration = max(0.0, durationSeconds)
        let bytes = UInt64((profile.bytesPerSecond * clampedDuration).rounded())
        let usableBytes = availableStorageBytes > safetyReserveBytes
            ? availableStorageBytes - safetyReserveBytes
            : 0
        let maxMinutes: Double
        if usableBytes == 0 || profile.bytesPerSecond <= 0 {
            maxMinutes = 0
        } else {
            maxMinutes = (Double(usableBytes) / profile.bytesPerSecond) / 60.0
        }
        return StorageEstimate(
            durationSeconds: clampedDuration,
            estimatedBytes: bytes,
            megabytesPerMinute: profile.megabytesPerMinute,
            maxMinutesForAvailableStorage: maxMinutes
        )
    }
}
