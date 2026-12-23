import Foundation

/// Blackmagic Camera-inspired cinema shutter angle options.
/// Automatically computes exact shutter duration (`angle / (360 * fps)`) — e.g. 180° @ 30fps = 1/60s.
public enum CinemaShutterAngle: String, Codable, CaseIterable, Sendable, Identifiable {
    case auto = "auto"
    case deg90 = "90"
    case deg180 = "180"
    case deg270 = "270"
    case deg360 = "360"

    public var id: String { rawValue }

    public var degrees: Double? {
        switch self {
        case .auto: return nil
        case .deg90: return 90
        case .deg180: return 180
        case .deg270: return 270
        case .deg360: return 360
        }
    }

    public var shortLabel: String {
        switch self {
        case .auto: return "AUTO"
        case .deg90: return "90°"
        case .deg180: return "180°"
        case .deg270: return "270°"
        case .deg360: return "360°"
        }
    }

    public var next: CinemaShutterAngle {
        switch self {
        case .auto: return .deg180
        case .deg180: return .deg90
        case .deg90: return .deg270
        case .deg270: return .deg360
        case .deg360: return .auto
        }
    }

    /// Computes exact exposure duration in seconds for the active capture frame rate.
    public func exposureDurationSeconds(forFrameRate fps: Int) -> Double? {
        guard let deg = degrees else { return nil }
        let safeFPS = max(1, fps)
        return (deg / 360.0) / Double(safeFPS)
    }

    public func formattedShutterSpeed(forFrameRate fps: Int) -> String {
        guard let seconds = exposureDurationSeconds(forFrameRate: fps), seconds > 0 else {
            return "AUTO"
        }
        let denom = Int((1.0 / seconds).rounded())
        return "1/\(max(1, denom))"
    }
}

/// Manual white balance presets matching Blackmagic Camera (locked identically across Left & Right eyes).
public enum CinemaWhiteBalancePreset: String, Codable, CaseIterable, Sendable, Identifiable {
    case auto = "auto"
    case tungsten3200K = "3200K"
    case daylight5600K = "5600K"
    case cloudy6500K = "6500K"
    case custom = "custom"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .auto: return "AWB"
        case .tungsten3200K: return "3200K"
        case .daylight5600K: return "5600K"
        case .cloudy6500K: return "6500K"
        case .custom: return "Custom"
        }
    }

    public var defaultKelvin: Double? {
        switch self {
        case .auto: return nil
        case .tungsten3200K: return 3200
        case .daylight5600K: return 5600
        case .cloudy6500K: return 6500
        case .custom: return nil
        }
    }

    public var next: CinemaWhiteBalancePreset {
        switch self {
        case .auto: return .daylight5600K
        case .daylight5600K: return .tungsten3200K
        case .tungsten3200K: return .cloudy6500K
        case .cloudy6500K: return .auto
        case .custom: return .auto
        }
    }
}

/// Cinema aspect ratio frame guides rendered as ultra-clean hairline overlays (OFF by default).
public enum CinemaFrameGuide: String, Codable, CaseIterable, Sendable, Identifiable {
    case off = "off"
    case scope239 = "2.39:1"
    case cinema185 = "1.85:1"
    case hd169 = "16:9"
    case classic43 = "4:3"
    case square11 = "1:1"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .off: return "Off"
        case .scope239: return "2.39:1"
        case .cinema185: return "1.85:1"
        case .hd169: return "16:9"
        case .classic43: return "4:3"
        case .square11: return "1:1"
        }
    }

    /// Target width / height aspect ratio in landscape orientation.
    public var aspectRatio: Double? {
        switch self {
        case .off: return nil
        case .scope239: return 2.39
        case .cinema185: return 1.85
        case .hd169: return 16.0 / 9.0
        case .classic43: return 4.0 / 3.0
        case .square11: return 1.0
        }
    }

    public var next: CinemaFrameGuide {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .off }
        return all[(idx + 1) % all.count]
    }
}

/// Cinema color space pipeline (including genuine Apple Log on iPhone 15 Pro+).
public enum CinemaColorSpace: String, Codable, CaseIterable, Sendable, Identifiable {
    case hlgHDR = "hlg-hdr"
    case appleLog = "apple-log"
    case rec709 = "rec709"

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .hlgHDR: return "HLG"
        case .appleLog: return "LOG"
        case .rec709: return "709"
        }
    }

    public var displayName: String {
        switch self {
        case .hlgHDR: return "10-bit HLG HDR"
        case .appleLog: return "Apple Log (10-bit)"
        case .rec709: return "Rec.709 SDR"
        }
    }

    public var next: CinemaColorSpace {
        switch self {
        case .hlgHDR: return .appleLog
        case .appleLog: return .rec709
        case .rec709: return .hlgHDR
        }
    }
}

/// Blackmagic Camera-inspired pro cinema controls that live cleanly inside the Pro Tools sheet
/// without cluttering the outermost Apple Native Camera UX.
public struct CinemaProControlsState: Equatable, Codable, Sendable {
    public var shutterAngle: CinemaShutterAngle = .auto
    public var manualISO: Double = 200
    public var whiteBalancePreset: CinemaWhiteBalancePreset = .auto
    public var whiteBalanceKelvin: Double = 5600
    public var whiteBalanceTint: Double = 0
    public var frameGuide: CinemaFrameGuide = .off
    public var colorSpace: CinemaColorSpace = .hlgHDR
    public var showCinemaHUD: Bool = false

    public static let isoRange: ClosedRange<Double> = 50...3200
    public static let kelvinRange: ClosedRange<Double> = 2500...8000
    public static let tintRange: ClosedRange<Double> = -50...50

    public init(
        shutterAngle: CinemaShutterAngle = .auto,
        manualISO: Double = 200,
        whiteBalancePreset: CinemaWhiteBalancePreset = .auto,
        whiteBalanceKelvin: Double = 5600,
        whiteBalanceTint: Double = 0,
        frameGuide: CinemaFrameGuide = .off,
        colorSpace: CinemaColorSpace = .hlgHDR,
        showCinemaHUD: Bool = false
    ) {
        self.shutterAngle = shutterAngle
        self.manualISO = Self.clampISO(manualISO)
        self.whiteBalancePreset = whiteBalancePreset
        self.whiteBalanceKelvin = Self.clampKelvin(whiteBalanceKelvin)
        self.whiteBalanceTint = Self.clampTint(whiteBalanceTint)
        self.frameGuide = frameGuide
        self.colorSpace = colorSpace
        self.showCinemaHUD = showCinemaHUD
    }

    public var isManualExposure: Bool {
        shutterAngle != .auto
    }

    public var isManualWhiteBalance: Bool {
        whiteBalancePreset != .auto
    }

    public var hasActiveOverrides: Bool {
        isManualExposure || isManualWhiteBalance || frameGuide != .off || colorSpace == .appleLog || showCinemaHUD
    }

    public mutating func cycleShutterAngle() {
        shutterAngle = shutterAngle.next
    }

    public mutating func setManualISO(_ iso: Double) {
        manualISO = Self.clampISO(iso)
        if shutterAngle == .auto {
            shutterAngle = .deg180
        }
    }

    public mutating func cycleWhiteBalancePreset() {
        whiteBalancePreset = whiteBalancePreset.next
        if let k = whiteBalancePreset.defaultKelvin {
            whiteBalanceKelvin = k
            whiteBalanceTint = 0
        }
    }

    public mutating func setWhiteBalanceKelvin(_ kelvin: Double) {
        whiteBalanceKelvin = Self.clampKelvin(kelvin)
        whiteBalancePreset = .custom
    }

    public mutating func setWhiteBalanceTint(_ tint: Double) {
        whiteBalanceTint = Self.clampTint(tint)
        whiteBalancePreset = .custom
    }

    public mutating func cycleFrameGuide() {
        frameGuide = frameGuide.next
    }

    public mutating func cycleColorSpace() {
        colorSpace = colorSpace.next
    }

    public mutating func resetToAuto() {
        shutterAngle = .auto
        whiteBalancePreset = .auto
        whiteBalanceKelvin = 5600
        whiteBalanceTint = 0
        frameGuide = .off
        colorSpace = .hlgHDR
        showCinemaHUD = false
    }

    public var formattedISO: String {
        isManualExposure ? "ISO \(Int(manualISO.rounded()))" : "AUTO"
    }

    public var formattedWB: String {
        isManualWhiteBalance ? "\(Int(whiteBalanceKelvin.rounded()))K" : "AWB"
    }

    /// Normalizes a decibel peak reading (`-60...0 dBFS`) into `0.0...1.0` for clean audio meters.
    public static func normalizedAudioLevel(decibels: Double) -> Double {
        let clamped = min(max(decibels, -60.0), 0.0)
        return (clamped + 60.0) / 60.0
    }

    private static func clampISO(_ value: Double) -> Double {
        let clamped = min(max(value, isoRange.lowerBound), isoRange.upperBound)
        return (clamped / 10.0).rounded() * 10.0
    }

    private static func clampKelvin(_ value: Double) -> Double {
        let clamped = min(max(value, kelvinRange.lowerBound), kelvinRange.upperBound)
        return (clamped / 50.0).rounded() * 50.0
    }

    private static func clampTint(_ value: Double) -> Double {
        let clamped = min(max(value, tintRange.lowerBound), tintRange.upperBound)
        return clamped.rounded()
    }
}
