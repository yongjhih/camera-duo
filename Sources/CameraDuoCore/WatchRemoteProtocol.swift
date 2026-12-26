import Foundation

/// Commands sent from the Apple Watch companion remote to the iPhone Camera Duo camera.
public enum WatchRemoteCommand: Equatable, Codable, Sendable {
    case triggerShutter
    case triggerCountdown3s
    case togglePauseRecording
    case captureStillDuringRecording
    case capturePhoto
    case setMediaKind(CaptureMediaKind)
    case setZoomFactor(Double)
    case toggleHDR
    case toggleFocusLock
    case pinTrackingTarget(x: Double, y: Double)
    case clearTrackingTarget
    case toggleSubjectTracking
    case dockKitRecenter
    case dockKitNudge(yawSpeedRadPerSec: Double, pitchSpeedRadPerSec: Double)
    case toggleViewfinderBlackout
    case requestSync

    private enum Keys {
        static let type = "cmd"
        static let mediaKind = "mediaKind"
        static let zoom = "zoom"
        static let x = "x"
        static let y = "y"
        static let yaw = "yaw"
        static let pitch = "pitch"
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
        case .capturePhoto:
            return [Keys.type: "capturePhoto"]
        case .setMediaKind(let kind):
            return [Keys.type: "setMediaKind", Keys.mediaKind: kind.rawValue]
        case .setZoomFactor(let zoom):
            return [Keys.type: "setZoomFactor", Keys.zoom: zoom]
        case .toggleHDR:
            return [Keys.type: "toggleHDR"]
        case .toggleFocusLock:
            return [Keys.type: "toggleFocusLock"]
        case .pinTrackingTarget(let x, let y):
            return [Keys.type: "pinTrackingTarget", Keys.x: x, Keys.y: y]
        case .clearTrackingTarget:
            return [Keys.type: "clearTrackingTarget"]
        case .toggleSubjectTracking:
            return [Keys.type: "toggleSubjectTracking"]
        case .dockKitRecenter:
            return [Keys.type: "dockKitRecenter"]
        case .dockKitNudge(let yaw, let pitch):
            return [Keys.type: "dockKitNudge", Keys.yaw: yaw, Keys.pitch: pitch]
        case .toggleViewfinderBlackout:
            return [Keys.type: "toggleViewfinderBlackout"]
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
        case "capturePhoto": return .capturePhoto
        case "setMediaKind":
            guard let raw = dict[Keys.mediaKind] as? String,
                  let kind = CaptureMediaKind(rawValue: raw) else { return nil }
            return .setMediaKind(kind)
        case "setZoomFactor":
            guard let zoom = (dict[Keys.zoom] as? NSNumber)?.doubleValue else { return nil }
            return .setZoomFactor(zoom)
        case "toggleHDR": return .toggleHDR
        case "toggleFocusLock": return .toggleFocusLock
        case "pinTrackingTarget":
            guard let x = (dict[Keys.x] as? NSNumber)?.doubleValue,
                  let y = (dict[Keys.y] as? NSNumber)?.doubleValue else { return nil }
            return .pinTrackingTarget(x: min(max(x, 0.0), 1.0), y: min(max(y, 0.0), 1.0))
        case "clearTrackingTarget": return .clearTrackingTarget
        case "toggleSubjectTracking": return .toggleSubjectTracking
        case "dockKitRecenter": return .dockKitRecenter
        case "dockKitNudge":
            guard let yaw = (dict[Keys.yaw] as? NSNumber)?.doubleValue,
                  let pitch = (dict[Keys.pitch] as? NSNumber)?.doubleValue else { return nil }
            return .dockKitNudge(yawSpeedRadPerSec: yaw, pitchSpeedRadPerSec: pitch)
        case "toggleViewfinderBlackout": return .toggleViewfinderBlackout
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
    public let supportsManualZoom: Bool
    public let isDockKitConnected: Bool
    public let isSubjectTrackingEnabled: Bool
    public let isSubjectPinned: Bool
    public let trackedTargetLabel: String?
    public let trackedTargetBox: NormalizedRect?
    public let isViewfinderBlackoutActive: Bool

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
        supportsUltraWideZoom: Bool = false,
        supportsManualZoom: Bool = true,
        isDockKitConnected: Bool = false,
        isSubjectTrackingEnabled: Bool = false,
        isSubjectPinned: Bool = false,
        trackedTargetLabel: String? = nil,
        trackedTargetBox: NormalizedRect? = nil,
        isViewfinderBlackoutActive: Bool = false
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
        self.supportsManualZoom = supportsManualZoom
        self.isDockKitConnected = isDockKitConnected
        self.isSubjectTrackingEnabled = isSubjectTrackingEnabled
        self.isSubjectPinned = isSubjectPinned
        self.trackedTargetLabel = trackedTargetLabel
        self.trackedTargetBox = trackedTargetBox
        self.isViewfinderBlackoutActive = isViewfinderBlackoutActive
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
            "supportsUltraWideZoom": supportsUltraWideZoom,
            "supportsManualZoom": supportsManualZoom,
            "isDockKitConnected": isDockKitConnected,
            "isSubjectTrackingEnabled": isSubjectTrackingEnabled,
            "isSubjectPinned": isSubjectPinned,
            "isViewfinderBlackoutActive": isViewfinderBlackoutActive
        ]
        if let cd = activeCountdownSeconds {
            dict["activeCountdownSeconds"] = cd
        }
        if let label = trackedTargetLabel {
            dict["trackedTargetLabel"] = label
        }
        if let box = trackedTargetBox {
            dict["tx"] = box.x
            dict["ty"] = box.y
            dict["tw"] = box.width
            dict["th"] = box.height
        }
        return dict
    }

    public static func from(messageDictionary dict: [String: Any]) -> WatchRemoteStatusSnapshot? {
        guard (dict["kind"] as? String) == "status",
              let rawMedia = dict["mediaKind"] as? String,
              let mediaKind = CaptureMediaKind(rawValue: rawMedia)
        else { return nil }
        let box: NormalizedRect? = {
            guard let x = (dict["tx"] as? NSNumber)?.doubleValue,
                  let y = (dict["ty"] as? NSNumber)?.doubleValue,
                  let w = (dict["tw"] as? NSNumber)?.doubleValue,
                  let h = (dict["th"] as? NSNumber)?.doubleValue else { return nil }
            return NormalizedRect(x: x, y: y, width: w, height: h)
        }()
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
            supportsUltraWideZoom: (dict["supportsUltraWideZoom"] as? Bool) ?? false,
            supportsManualZoom: (dict["supportsManualZoom"] as? Bool) ?? true,
            isDockKitConnected: (dict["isDockKitConnected"] as? Bool) ?? false,
            isSubjectTrackingEnabled: (dict["isSubjectTrackingEnabled"] as? Bool) ?? false,
            isSubjectPinned: (dict["isSubjectPinned"] as? Bool) ?? false,
            trackedTargetLabel: dict["trackedTargetLabel"] as? String,
            trackedTargetBox: box,
            isViewfinderBlackoutActive: (dict["isViewfinderBlackoutActive"] as? Bool) ?? false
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

/// Exact coordinate bijection between iPhone's `.resizeAspectFill` Portrait-locked viewfinder space
/// (where `SubjectTrackerState.activeTarget.boundingBox` and tap-to-pin live) and upright full-frame
/// preview JPEGs streamed to Apple Watch (`WatchConnectivityManager`) and Web Remote (`/api/v1/preview.jpg`).
public enum WatchPreviewCoordinateMapper {
    /// Matches `WatchConnectivityManager.encodeCompactJPEG` and `latestPreviewJPEG` `CGImagePropertyOrientation`.
    public static func previewRotationDegrees(for orientation: DeviceOrientation) -> Double {
        switch orientation {
        case .portrait: return 90
        case .portraitUpsideDown: return 270
        case .landscapeLeft: return 0
        case .landscapeRight: return 180
        }
    }

    /// Converts an iPhone viewfinder normalized rect (`0...1` inside iPhone's `.resizeAspectFill` layer)
    /// into exact `0...1` normalized coordinates on the upright Watch/Web preview JPEG.
    public static func viewfinderRectToPreviewRect(
        _ vfRect: NormalizedRect,
        previewRotationAngle: Double,
        viewportAspect: Double,
        outputOrientation: DeviceOrientation,
        sensorAspect: Double = 16.0 / 9.0
    ) -> NormalizedRect {
        let normAngle = ((Int(previewRotationAngle.rounded()) % 360) + 360) % 360
        let vfBufferAspect = (normAngle == 90 || normAngle == 270) ? (1.0 / sensorAspect) : sensorAspect
        let orientedBufferRect = vfRect.viewfinderToBuffer(
            bufferAspect: vfBufferAspect,
            viewportAspect: viewportAspect
        )
        let sensorRect = orientedBufferRect.orientedToSensor(rotationDegrees: previewRotationAngle)
        return sensorRect.sensorToOriented(rotationDegrees: previewRotationDegrees(for: outputOrientation))
    }

    /// Inverse mapping: converts a normalized tap point (`0...1`) on the upright Watch/Web preview JPEG
    /// into exact iPhone `.resizeAspectFill` viewfinder coordinates for `quickDoubleTapPinTarget(at:)`.
    public static func previewPointToViewfinderPoint(
        _ previewPoint: NormalizedPoint,
        outputOrientation: DeviceOrientation,
        previewRotationAngle: Double,
        viewportAspect: Double,
        sensorAspect: Double = 16.0 / 9.0
    ) -> NormalizedPoint {
        let sensorPt = previewPoint.orientedToSensor(rotationDegrees: previewRotationDegrees(for: outputOrientation))
        let orientedBufPt = sensorPt.sensorToOriented(rotationDegrees: previewRotationAngle)
        let normAngle = ((Int(previewRotationAngle.rounded()) % 360) + 360) % 360
        let vfBufferAspect = (normAngle == 90 || normAngle == 270) ? (1.0 / sensorAspect) : sensorAspect

        var vfX = orientedBufPt.x
        var vfY = orientedBufPt.y
        if vfBufferAspect > 0, viewportAspect > 0 {
            if vfBufferAspect > viewportAspect {
                let visW = viewportAspect / vfBufferAspect
                let marginX = (1.0 - visW) / 2.0
                vfX = (orientedBufPt.x - marginX) / visW
            } else if vfBufferAspect < viewportAspect {
                let visH = vfBufferAspect / viewportAspect
                let marginY = (1.0 - visH) / 2.0
                vfY = (orientedBufPt.y - marginY) / visH
            }
        }
        return NormalizedPoint(
            x: min(max(vfX, 0.0), 1.0),
            y: min(max(vfY, 0.0), 1.0)
        )
    }
}
