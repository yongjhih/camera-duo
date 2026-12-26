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

/// Adaptive device form-factor class supporting iPhone, foldable iPhone Duo, iPad, and Touch MacBook.
public enum StudioFormFactor: String, Codable, CaseIterable, Sendable {
    case phonePortrait
    case phoneLandscape
    case foldableUnfolded
    case tabletOrTouchMac

    public static func classify(
        width: Double,
        height: Double,
        isRegularWidth: Bool,
        isRegularHeight: Bool,
        isMac: Bool = false
    ) -> StudioFormFactor {
        if isMac {
            return .tabletOrTouchMac
        }
        let minDim = min(width, height)
        let maxDim = max(width, height)
        let aspect = maxDim > 0 ? (width / max(1, height)) : 1.0

        // Unfolded foldable (iPhone Duo / Ultra): wide inner screen with near-square aspect ratio
        if isRegularWidth && isRegularHeight && minDim >= 520 && aspect >= 0.72 && aspect <= 1.38 && maxDim < 1020 {
            return .foldableUnfolded
        }
        // iPad / Touch MacBook wide canvas
        if isRegularWidth && isRegularHeight && maxDim >= 740 {
            return .tabletOrTouchMac
        }
        return width > height ? .phoneLandscape : .phonePortrait
    }
}

/// Pro camera viewfinder tool state inspired by Spatialify & Apple Camera:
/// quick EV bias, tap-to-focus / long-press AE/AF lock, zebra overexposure warning,
/// focus peaking, horizon grid, precision spirit level, timer, torch, and save destination.
public struct ViewfinderToolsState: Equatable, Codable, Sendable {
    public var mediaKind: CaptureMediaKind = .spatialVideo
    public var exposureBiasEV: Double = 0.0
    public var isAEAFLocked: Bool = false
    public var isFocusLocked: Bool = false
    public var useManualLensPosition: Bool = false
    public var manualLensPosition: Double = 0.75
    public var focusPoint: NormalizedPoint = .center
    public var showZebraOverexposure: Bool = false
    public var showFocusPeaking: Bool = false
    public var showHorizonGrid: Bool = true
    public var showHorizonLevel: Bool = true
    public var timerOption: ShutterTimerOption = .off
    public var torchMode: TorchAssistMode = .off
    public var saveDestination: SaveDestination = .photosLibrary
    public var zoomFactor: Double = 1.0

    public static let evRange: ClosedRange<Double> = -2.0...2.0
    public static let lensPositionRange: ClosedRange<Double> = 0.0...1.0
    /// Quick-tap presets stay compact at `.5 / 1 / 2 / 3`, while pinch-to-zoom continues smoothly up to `10×`
    /// (clamped per-device to real hardware `videoMaxZoomFactor`, matching Apple Native Camera!).
    public static let zoomRange: ClosedRange<Double> = 0.5...10.0

    public init(
        mediaKind: CaptureMediaKind = .spatialVideo,
        exposureBiasEV: Double = 0.0,
        isAEAFLocked: Bool = false,
        isFocusLocked: Bool = false,
        manualLensPosition: Double = 0.75,
        focusPoint: NormalizedPoint = .center,
        showZebraOverexposure: Bool = false,
        showFocusPeaking: Bool = false,
        showHorizonGrid: Bool = true,
        showHorizonLevel: Bool = true,
        timerOption: ShutterTimerOption = .off,
        torchMode: TorchAssistMode = .off,
        saveDestination: SaveDestination = .photosLibrary,
        zoomFactor: Double = 1.0
    ) {
        self.mediaKind = mediaKind
        self.exposureBiasEV = Self.clampEV(exposureBiasEV)
        self.isAEAFLocked = isAEAFLocked
        self.isFocusLocked = isFocusLocked || isAEAFLocked
        self.manualLensPosition = Self.clampLensPosition(manualLensPosition)
        self.focusPoint = focusPoint
        self.showZebraOverexposure = showZebraOverexposure
        self.showFocusPeaking = showFocusPeaking
        self.showHorizonGrid = showHorizonGrid
        self.showHorizonLevel = showHorizonLevel
        self.timerOption = timerOption
        self.torchMode = torchMode
        self.saveDestination = saveDestination
        self.zoomFactor = Self.clampZoom(zoomFactor)
    }

    public mutating func setZoomFactor(_ zoom: Double) {
        zoomFactor = Self.clampZoom(zoom)
    }

    public var formattedZoom: String {
        if abs(zoomFactor - 0.5) < 0.05 {
            return ".5×"
        }
        if abs(zoomFactor - zoomFactor.rounded()) < 0.05 {
            return "\(Int(zoomFactor.rounded()))×"
        }
        return String(format: "%.1f×", zoomFactor)
    }

    public mutating func setExposureBias(_ ev: Double) {
        exposureBiasEV = Self.clampEV(ev)
    }

    public mutating func focus(at point: NormalizedPoint, lockAEAF: Bool) {
        focusPoint = point
        isAEAFLocked = lockAEAF
        isFocusLocked = lockAEAF
        useManualLensPosition = false
    }

    public mutating func lockFocus(lensPosition: Double? = nil) {
        isFocusLocked = true
        if let lensPosition {
            manualLensPosition = Self.clampLensPosition(lensPosition)
            useManualLensPosition = true
        } else {
            // Freeze BOTH lenses at their current sharp autofocus distance — never jump to a hardcoded lensPosition!
            useManualLensPosition = false
        }
    }

    public mutating func setManualLensPosition(_ position: Double) {
        manualLensPosition = Self.clampLensPosition(position)
        isFocusLocked = true
        useManualLensPosition = true
    }

    public mutating func unlockFocus() {
        isFocusLocked = false
        isAEAFLocked = false
        useManualLensPosition = false
    }

    public mutating func unlockAEAF() {
        isAEAFLocked = false
        isFocusLocked = false
        useManualLensPosition = false
        focusPoint = .center
    }

    public var formattedFocusDistance: String {
        switch manualLensPosition {
        case ..<0.20: return String(format: "Macro %.2f", manualLensPosition)
        case ..<0.45: return String(format: "Near %.2f", manualLensPosition)
        case ..<0.75: return String(format: "Mid %.2f", manualLensPosition)
        case ..<0.93: return String(format: "Far %.2f", manualLensPosition)
        default: return String(format: "∞ %.2f", manualLensPosition)
        }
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

    /// Normalized exposure position in `0.0...1.0` (`0.5` = `0.0 EV`) for the focus-reticle vertical EV scrollbar.
    public var normalizedExposureProgress: Double {
        let span = Self.evRange.upperBound - Self.evRange.lowerBound
        guard span > 0 else { return 0.5 }
        return min(max((exposureBiasEV - Self.evRange.lowerBound) / span, 0.0), 1.0)
    }

    /// Maps a viewfinder drag translation into a clamped exposure bias, projecting onto the user's
    /// visual vertical "up" axis (`hudRotationDegrees` aware so landscape drags feel natural).
    public static func exposureBiasFromReticleDrag(
        startEV: Double,
        translationX: Double,
        translationY: Double,
        hudRotationDegrees: Double = 0,
        pointsPerEV: Double = 45.0
    ) -> Double {
        let radians = hudRotationDegrees * .pi / 180.0
        let deltaAlongVisualUp = translationX * sin(radians) - translationY * cos(radians)
        let deltaEV = deltaAlongVisualUp / max(1.0, pointsPerEV)
        return clampEV(startEV + deltaEV)
    }

    /// Flips the focus-reticle EV scrollbar to the leading side whenever placing it on the trailing
    /// side would approach the viewport edge (in either portrait or rotated landscape HUD posture).
    public static func shouldPlaceEVBarOnLeadingSide(
        focusPoint: NormalizedPoint,
        hudRotationDegrees: Double = 0
    ) -> Bool {
        let radians = hudRotationDegrees * .pi / 180.0
        let projectedX = focusPoint.x + cos(radians) * 0.26
        let projectedY = focusPoint.y + sin(radians) * 0.26
        return projectedX > 1.0 || projectedX < 0.0 || projectedY > 1.0 || projectedY < 0.0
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

    private static func clampLensPosition(_ pos: Double) -> Double {
        let clamped = min(max(pos, lensPositionRange.lowerBound), lensPositionRange.upperBound)
        return (clamped * 100.0).rounded() / 100.0
    }

    private static func clampZoom(_ zoom: Double) -> Double {
        let clamped = min(max(zoom, zoomRange.lowerBound), zoomRange.upperBound)
        return (clamped * 10.0).rounded() / 10.0
    }
}
