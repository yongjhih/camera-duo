import Foundation

/// Cross-platform 3D export layouts for sharing beyond Apple Vision Pro / Photos.
public enum StereoExportFormat: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Original Apple MV-HEVC spatial video (.mov) for Vision Pro & iCloud Photos.
    case mvhevcNative = "mvhevc-native"
    /// Full-width Side-by-Side (2W × H) for Meta Quest, YouTube 3D, and archival playback.
    case sideBySideFull = "sbs-full"
    /// Half-width Side-by-Side (W × H, squeezed 50% horizontally) for 3D TVs & legacy players.
    case sideBySideHalf = "sbs-half"
    /// Full-height Over-Under / Top-Bottom (W × 2H).
    case overUnderFull = "ou-full"
    /// Half-height Over-Under (W × H).
    case overUnderHalf = "ou-half"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .mvhevcNative: return "Apple MV-HEVC (Vision Pro)"
        case .sideBySideFull: return "Side-by-Side Full (SBS)"
        case .sideBySideHalf: return "Side-by-Side Half (HSBS)"
        case .overUnderFull: return "Over-Under Full (TB)"
        case .overUnderHalf: return "Over-Under Half (HTB)"
        }
    }

    public var fileExtension: String {
        self == .mvhevcNative ? "mov" : "mp4"
    }

    /// FFmpeg / YouTube `st3d` stereo box mode identifier.
    public var stereoBoxMode: String {
        switch self {
        case .mvhevcNative: return "mv-hevc"
        case .sideBySideFull, .sideBySideHalf: return "left-right"
        case .overUnderFull, .overUnderHalf: return "top-bottom"
        }
    }
}

/// Normalized rectangle (0...1) or pixel rectangle representing eye placement in an exported frame.
public struct PixelRect: Equatable, Codable, Sendable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Computed export layout for converting MV-HEVC left/right frames into SBS or Over-Under output.
public struct StereoExportLayout: Equatable, Sendable {
    public let format: StereoExportFormat
    public let outputDimensions: VideoDimensions
    public let leftEyeRect: PixelRect
    public let rightEyeRect: PixelRect
    public let swapsEyes: Bool
    public let targetBitrateMbps: Double

    public static func make(
        sourcePerEye: VideoDimensions,
        format: StereoExportFormat,
        swapEyes: Bool = false,
        sourceBitrateMbps: Double = 60.0
    ) -> StereoExportLayout {
        let w = sourcePerEye.width
        let h = sourcePerEye.height

        let output: VideoDimensions
        let firstRect: PixelRect
        let secondRect: PixelRect
        let bitrateMultiplier: Double

        switch format {
        case .mvhevcNative:
            output = sourcePerEye
            firstRect = PixelRect(x: 0, y: 0, width: w, height: h)
            secondRect = PixelRect(x: 0, y: 0, width: w, height: h)
            bitrateMultiplier = 1.0
        case .sideBySideFull:
            output = VideoDimensions(width: w * 2, height: h)
            firstRect = PixelRect(x: 0, y: 0, width: w, height: h)
            secondRect = PixelRect(x: w, y: 0, width: w, height: h)
            bitrateMultiplier = 1.35
        case .sideBySideHalf:
            output = VideoDimensions(width: w, height: h)
            firstRect = PixelRect(x: 0, y: 0, width: w / 2, height: h)
            secondRect = PixelRect(x: w / 2, y: 0, width: w / 2, height: h)
            bitrateMultiplier = 0.85
        case .overUnderFull:
            output = VideoDimensions(width: w, height: h * 2)
            firstRect = PixelRect(x: 0, y: 0, width: w, height: h)
            secondRect = PixelRect(x: 0, y: h, width: w, height: h)
            bitrateMultiplier = 1.35
        case .overUnderHalf:
            output = VideoDimensions(width: w, height: h)
            firstRect = PixelRect(x: 0, y: 0, width: w, height: h / 2)
            secondRect = PixelRect(x: 0, y: h / 2, width: w, height: h / 2)
            bitrateMultiplier = 0.85
        }

        return StereoExportLayout(
            format: format,
            outputDimensions: output,
            leftEyeRect: swapEyes ? secondRect : firstRect,
            rightEyeRect: swapEyes ? firstRect : secondRect,
            swapsEyes: swapEyes,
            targetBitrateMbps: (sourceBitrateMbps * bitrateMultiplier).rounded()
        )
    }
}
