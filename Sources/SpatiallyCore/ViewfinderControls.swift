import Foundation

/// Capture media mode switched directly above the shutter (Spatialify / iOS Camera style).
public enum CaptureMediaKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case spatialVideo = "spatial-video"
    case spatialPhoto = "spatial-photo"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .spatialVideo: return "SPATIAL VIDEO"
        case .spatialPhoto: return "SPATIAL PHOTO"
        }
    }

    public var accessibilityName: String {
        switch self {
        case .spatialVideo: return "Spatial Video"
        case .spatialPhoto: return "Spatial Photo, 12 megapixel HDR"
        }
    }
}

/// Self-timer countdown options for tripod or handheld stereo capture.
public enum ShutterTimerOption: Int, Codable, CaseIterable, Sendable, Identifiable {
    case off = 0
    case threeSeconds = 3
    case tenSeconds = 10

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .off: return "Off"
        case .threeSeconds: return "3s"
        case .tenSeconds: return "10s"
        }
    }

    public var next: ShutterTimerOption {
        switch self {
        case .off: return .threeSeconds
        case .threeSeconds: return .tenSeconds
        case .tenSeconds: return .off
        }
    }
}

/// Torch / Flash assistance mode for low-light Ultra-Wide f/2.2 scenes.
public enum TorchAssistMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case off
    case auto
    case on

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .off: return "Off"
        case .auto: return "Auto"
        case .on: return "On"
        }
    }

    public var next: TorchAssistMode {
        switch self {
        case .off: return .auto
        case .auto: return .on
        case .on: return .off
        }
    }
}

/// Output storage target (inspired by Spatialify's custom destination & external storage support).
public enum SaveDestination: String, Codable, CaseIterable, Sendable, Identifiable {
    case photosLibrary = "photos-library"
    case appFiles = "app-files"
    case externalUSB = "external-usb"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .photosLibrary: return "Photos (iCloud -> Vision Pro)"
        case .appFiles: return "On My iPhone (Files)"
        case .externalUSB: return "External USB-C Storage"
        }
    }

    public var shortLabel: String {
        switch self {
        case .photosLibrary: return "Photos"
        case .appFiles: return "Files"
        case .externalUSB: return "USB-C"
        }
    }
}

/// Built-in 3D spatial media playback modes when viewing directly on iPhone without Vision Pro.
public enum SpatialPlaybackMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case parallel = "parallel"
    case crossEyed = "cross-eyed"
    case anaglyphRedCyan = "anaglyph"
    case wigglegram = "wigglegram"
    case cardboardVR = "cardboard"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .parallel: return "Parallel"
        case .crossEyed: return "Cross-Eyed"
        case .anaglyphRedCyan: return "Anaglyph"
        case .wigglegram: return "Wigglegram"
        case .cardboardVR: return "Cardboard"
        }
    }

    public var subtitle: String {
        switch self {
        case .parallel: return "Relax eyes behind the screen (Left | Right)"
        case .crossEyed: return "Cross eyes gently to fuse stereo pair (Right | Left)"
        case .anaglyphRedCyan: return "Red-Cyan 3D glasses composite"
        case .wigglegram: return "Alternating left/right eye motion depth preview"
        case .cardboardVR: return "Barrel-centered dual viewport for mobile VR viewers"
        }
    }
}

/// Normalized 2D focus point on the camera viewfinder (`0...1` in both axes).
public struct NormalizedPoint: Equatable, Codable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = min(max(x, 0.0), 1.0)
        self.y = min(max(y, 0.0), 1.0)
    }

    public static let center = NormalizedPoint(x: 0.5, y: 0.5)
}

/// Pro camera viewfinder tool state inspired by Spatialify:
/// quick EV bias, tap-to-focus / long-press AE/AF lock, zebra overexposure warning,
/// focus peaking, horizon grid, timer, torch, and save destination.
public struct ViewfinderToolsState: Equatable, Codable, Sendable {
    public var mediaKind: CaptureMediaKind = .spatialVideo
    public var exposureBiasEV: Double = 0.0
    public var isAEAFLocked: Bool = false
    public var focusPoint: NormalizedPoint = .center
    public var showZebraOverexposure: Bool = false
    public var showFocusPeaking: Bool = false
    public var showHorizonGrid: Bool = true
    public var timerOption: ShutterTimerOption = .off
    public var torchMode: TorchAssistMode = .off
    public var saveDestination: SaveDestination = .photosLibrary

    public static let evRange: ClosedRange<Double> = -2.0...2.0

    public init(
        mediaKind: CaptureMediaKind = .spatialVideo,
        exposureBiasEV: Double = 0.0,
        isAEAFLocked: Bool = false,
        focusPoint: NormalizedPoint = .center,
        showZebraOverexposure: Bool = false,
        showFocusPeaking: Bool = false,
        showHorizonGrid: Bool = true,
        timerOption: ShutterTimerOption = .off,
        torchMode: TorchAssistMode = .off,
        saveDestination: SaveDestination = .photosLibrary
    ) {
        self.mediaKind = mediaKind
        self.exposureBiasEV = Self.clampEV(exposureBiasEV)
        self.isAEAFLocked = isAEAFLocked
        self.focusPoint = focusPoint
        self.showZebraOverexposure = showZebraOverexposure
        self.showFocusPeaking = showFocusPeaking
        self.showHorizonGrid = showHorizonGrid
        self.timerOption = timerOption
        self.torchMode = torchMode
        self.saveDestination = saveDestination
    }

    public mutating func setExposureBias(_ ev: Double) {
        exposureBiasEV = Self.clampEV(ev)
    }

    public mutating func focus(at point: NormalizedPoint, lockAEAF: Bool) {
        focusPoint = point
        isAEAFLocked = lockAEAF
    }

    public mutating func unlockAEAF() {
        isAEAFLocked = false
        focusPoint = .center
    }

    public mutating func cycleTimer() {
        timerOption = timerOption.next
    }

    public mutating func cycleTorch() {
        torchMode = torchMode.next
    }

    public var formattedEV: String {
        if abs(exposureBiasEV) < 0.05 {
            return "0.0 EV"
        }
        return String(format: "%+.1f EV", exposureBiasEV)
    }

    /// Toggles HDR on the current Route B profile (or switches Route A -> Route B 1080p60 HDR).
    public static func togglingHDR(from profile: SpatialCaptureProfile) -> SpatialCaptureProfile {
        switch profile.id {
        case SpatialCaptureProfile.routeB4K30HDR.id:
            return .routeB4K30SDR
        case SpatialCaptureProfile.routeB4K30SDR.id:
            return .routeB4K30HDR
        case SpatialCaptureProfile.routeB1080p60HDR.id:
            return .routeANative1080p30
        default:
            return .routeB4K30HDR
        }
    }

    /// Cycles quick resolution/FPS pill right from the top camera HUD.
    public static func cyclingQuickPreset(from profile: SpatialCaptureProfile) -> SpatialCaptureProfile {
        let cycle: [SpatialCaptureProfile] = [
            .routeB4K30HDR,
            .routeB1080p60HDR,
            .routeB4K30SDR,
            .routeANative1080p30
        ]
        guard let idx = cycle.firstIndex(where: { $0.id == profile.id }) else {
            return .routeB4K30HDR
        }
        return cycle[(idx + 1) % cycle.count]
    }

    private static func clampEV(_ ev: Double) -> Double {
        let clamped = min(max(ev, evRange.lowerBound), evRange.upperBound)
        return (clamped * 10.0).rounded() / 10.0
    }
}
