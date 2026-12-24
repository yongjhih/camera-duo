import Foundation

/// Commands sent from the Apple Watch companion remote to the iPhone Camera Duo camera.
public enum WatchRemoteCommand: Equatable, Codable, Sendable {
    case triggerShutter
    case triggerCountdown3s
    case togglePauseRecording
    case captureStillDuringRecording
    case setMediaKind(CaptureMediaKind)
    case setZoomFactor(Double)
    case toggleHDR
    case toggleFocusLock
    case requestSync

    private enum Keys {
        static let type = "cmd"
        static let mediaKind = "mediaKind"
        static let zoom = "zoom"
    }

    /// Serializes into a `WatchConnectivity`-safe property-list dictionary.
    public func toMessageDictionary() -> [String: Any] {
        switch self {
        case .triggerShutter:
            return [Keys.type: "triggerShutter"]
        case .triggerCountdown3s:
            return [Keys.type: "triggerCountdown3s"]
        case .togglePauseRecording:
            return [Keys.type: "togglePauseRecording"]
        case .captureStillDuringRecording:
            return [Keys.type: "captureStillDuringRecording"]
        case .setMediaKind(let kind):
            return [Keys.type: "setMediaKind", Keys.mediaKind: kind.rawValue]
        case .setZoomFactor(let zoom):
            return [Keys.type: "setZoomFactor", Keys.zoom: zoom]
        case .toggleHDR:
            return [Keys.type: "toggleHDR"]
        case .toggleFocusLock:
            return [Keys.type: "toggleFocusLock"]
        case .requestSync:
            return [Keys.type: "requestSync"]
        }
    }

    public static func from(messageDictionary dict: [String: Any]) -> WatchRemoteCommand? {
        guard let cmd = dict[Keys.type] as? String else { return nil }
        switch cmd {
        case "triggerShutter": return .triggerShutter
        case "triggerCountdown3s": return .triggerCountdown3s
        case "togglePauseRecording": return .togglePauseRecording
        case "captureStillDuringRecording": return .captureStillDuringRecording
        case "setMediaKind":
            guard let raw = dict[Keys.mediaKind] as? String,
                  let kind = CaptureMediaKind(rawValue: raw) else { return nil }
            return .setMediaKind(kind)
        case "setZoomFactor":
            guard let zoom = (dict[Keys.zoom] as? NSNumber)?.doubleValue else { return nil }
            return .setZoomFactor(zoom)
        case "toggleHDR": return .toggleHDR
        case "toggleFocusLock": return .toggleFocusLock
        case "requestSync": return .requestSync
        default: return nil
        }
    }
}

/// Compact camera telemetry snapshot pushed from iPhone to Apple Watch over WatchConnectivity.
public struct WatchRemoteStatusSnapshot: Equatable, Codable, Sendable {
    public let mediaKind: CaptureMediaKind
    public let isSpatial3D: Bool
    public let isRecording: Bool
    public let isPaused: Bool
    public let elapsedSeconds: TimeInterval
    public let activeCountdownSeconds: Int?
    public let profileShortLabel: String
    public let isHDR: Bool
    public let zoomFactor: Double
    public let isFocusLocked: Bool
    public let thermalCompactBadge: String
    public let isThermalWarning: Bool
    public let supportsUltraWideZoom: Bool

    public init(
        mediaKind: CaptureMediaKind = .spatialVideo,
        isSpatial3D: Bool = true,
        isRecording: Bool = false,
        isPaused: Bool = false,
        elapsedSeconds: TimeInterval = 0,
        activeCountdownSeconds: Int? = nil,
        profileShortLabel: String = "4K 30",
        isHDR: Bool = true,
        zoomFactor: Double = 1.0,
        isFocusLocked: Bool = false,
        thermalCompactBadge: String = "11-15m",
        isThermalWarning: Bool = false,
        supportsUltraWideZoom: Bool = false
    ) {
        self.mediaKind = mediaKind
        self.isSpatial3D = isSpatial3D
        self.isRecording = isRecording
        self.isPaused = isPaused
        self.elapsedSeconds = elapsedSeconds
        self.activeCountdownSeconds = activeCountdownSeconds
        self.profileShortLabel = profileShortLabel
        self.isHDR = isHDR
        self.zoomFactor = zoomFactor
        self.isFocusLocked = isFocusLocked
        self.thermalCompactBadge = thermalCompactBadge
        self.isThermalWarning = isThermalWarning
        self.supportsUltraWideZoom = supportsUltraWideZoom
    }

    public var isRecordingOrPaused: Bool {
        isRecording || isPaused
    }

    public var formattedElapsed: String {
        let total = max(0, Int(elapsedSeconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    public var formattedZoom: String {
        if abs(zoomFactor - 0.5) < 0.05 { return ".5×" }
        if abs(zoomFactor - zoomFactor.rounded()) < 0.05 { return "\(Int(zoomFactor.rounded()))×" }
        return String(format: "%.1f×", zoomFactor)
    }

    /// Serializes into a `WatchConnectivity` property-list dictionary.
    public func toMessageDictionary() -> [String: Any] {
        var dict: [String: Any] = [
            "kind": "status",
            "mediaKind": mediaKind.rawValue,
            "isSpatial3D": isSpatial3D,
            "isRecording": isRecording,
            "isPaused": isPaused,
            "elapsedSeconds": elapsedSeconds,
            "profileShortLabel": profileShortLabel,
            "isHDR": isHDR,
            "zoomFactor": zoomFactor,
            "isFocusLocked": isFocusLocked,
            "thermalCompactBadge": thermalCompactBadge,
            "isThermalWarning": isThermalWarning,
            "supportsUltraWideZoom": supportsUltraWideZoom
        ]
        if let cd = activeCountdownSeconds {
            dict["activeCountdownSeconds"] = cd
        }
        return dict
    }

    public static func from(messageDictionary dict: [String: Any]) -> WatchRemoteStatusSnapshot? {
        guard (dict["kind"] as? String) == "status",
              let rawMedia = dict["mediaKind"] as? String,
              let mediaKind = CaptureMediaKind(rawValue: rawMedia)
        else { return nil }
        return WatchRemoteStatusSnapshot(
            mediaKind: mediaKind,
            isSpatial3D: (dict["isSpatial3D"] as? Bool) ?? true,
            isRecording: (dict["isRecording"] as? Bool) ?? false,
            isPaused: (dict["isPaused"] as? Bool) ?? false,
            elapsedSeconds: (dict["elapsedSeconds"] as? NSNumber)?.doubleValue ?? 0,
            activeCountdownSeconds: (dict["activeCountdownSeconds"] as? NSNumber)?.intValue,
            profileShortLabel: (dict["profileShortLabel"] as? String) ?? "4K 30",
            isHDR: (dict["isHDR"] as? Bool) ?? true,
            zoomFactor: (dict["zoomFactor"] as? NSNumber)?.doubleValue ?? 1.0,
            isFocusLocked: (dict["isFocusLocked"] as? Bool) ?? false,
            thermalCompactBadge: (dict["thermalCompactBadge"] as? String) ?? "--",
            isThermalWarning: (dict["isThermalWarning"] as? Bool) ?? false,
            supportsUltraWideZoom: (dict["supportsUltraWideZoom"] as? Bool) ?? false
        )
    }
}

/// Smart live-preview JPEG throttling policy for Apple Watch over WatchConnectivity.
/// Streams ~4 FPS when idle for crisp framing, drops to ~1.5 FPS during 4K HDR recording to save
/// thermal headroom, and does 0 work whenever no Watch is actively reachable.
public enum WatchPreviewThrottlePolicy {
    public static let idleIntervalSeconds: TimeInterval = 0.25
    public static let recordingIntervalSeconds: TimeInterval = 0.65

    public struct PreviewEncodingSpec: Equatable, Sendable {
        public let maxDimension: Int
        public let jpegQuality: Double

        public init(maxDimension: Int, jpegQuality: Double) {
            self.maxDimension = maxDimension
            self.jpegQuality = jpegQuality
        }
    }

    public static func shouldSendFrame(
        now: TimeInterval,
        lastSentAt: TimeInterval?,
        isRecording: Bool,
        isWatchReachable: Bool
    ) -> Bool {
        guard isWatchReachable else { return false }
        guard let lastSentAt else { return true }
        let minInterval = isRecording ? recordingIntervalSeconds : idleIntervalSeconds
        return (now - lastSentAt) >= minInterval
    }

    public static func encodingSpec(isRecording: Bool) -> PreviewEncodingSpec {
        isRecording
            ? PreviewEncodingSpec(maxDimension: 180, jpegQuality: 0.34)
            : PreviewEncodingSpec(maxDimension: 240, jpegQuality: 0.44)
    }
}
