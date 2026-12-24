import Foundation

/// Tracking behavior for Apple DockKit motorized stands (e.g., Insta360 Flow 3 Pro via NFC).
public enum DockKitTrackingMode: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Apple DockKit system subject tracking (`DockAccessoryManager.shared.setSystemTrackingEnabled(true)`).
    case systemTracking = "system-tracking"
    /// Custom stereo-aware tracking forwarding subject rectangles from the Wide 1× camera.
    case customStereoTracking = "custom-stereo-tracking"
    /// Manual / locked gimbal head (no automatic follow; user or AI controls pan/tilt directly).
    case manualLocked = "manual-locked"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .systemTracking: return "System Track"
        case .customStereoTracking: return "Stereo Track"
        case .manualLocked: return "Locked"
        }
    }
}

/// Subject framing position matching `DockAccessory.FramingMode`.
public enum DockKitFramingPosition: String, Codable, CaseIterable, Sendable, Identifiable {
    case automatic = "automatic"
    case center = "center"
    case left = "left"
    case right = "right"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .automatic: return "Auto"
        case .center: return "Center"
        case .left: return "Left Third"
        case .right: return "Right Third"
        }
    }
}

/// DockKit preset physical gimbal gestures matching `DockAccessory.Animation`.
public enum DockKitAnimationPreset: String, Codable, CaseIterable, Sendable, Identifiable {
    case wakeup = "wakeup"
    case yes = "yes"
    case no = "no"
    case kapow = "kapow"

    public var id: String { rawValue }
}

/// Hardware button / remote events forwarded by DockKit gimbals (e.g., Insta360 Flow 3 Pro).
public enum DockKitHardwareAction: String, Codable, Sendable {
    case shutterPressed = "shutter-pressed"
    case cameraFlipPressed = "camera-flip-pressed"
    case trackingButtonToggled = "tracking-button-toggled"
    case zoomWheelChanged = "zoom-wheel-changed"
    case customButtonPressed = "custom-button-pressed"
}

/// Pure-Swift telemetry & configuration state for a DockKit NFC gimbal (such as Insta360 Flow 3 Pro).
public struct DockKitGimbalState: Equatable, Codable, Sendable {
    public var isDocked: Bool
    public var accessoryName: String
    public var hardwareModel: String
    public var firmwareVersion: String
    public var trackingMode: DockKitTrackingMode
    public var framingPosition: DockKitFramingPosition
    public var trackingButtonEnabled: Bool
    /// Limits pan/tilt angular speed (rad/s) during spatial video capture to prevent VR motion sickness on Vision Pro.
    public var stereoSafeSpeedLimitEnabled: Bool
    public var maxYawSpeedRadPerSec: Double
    public var maxPitchSpeedRadPerSec: Double
    public var yawDegrees: Double
    public var pitchDegrees: Double
    public var rollDegrees: Double
    public var lastHardwareEvent: String?

    public static let defaultStereoSafeYawSpeed: Double = 1.10   // ~63 deg/s responsive cinema pan
    public static let defaultStereoSafePitchSpeed: Double = 0.95 // ~54 deg/s fast pitch so vertical moves never escape narrow 16:9 FOV

    public init(
        isDocked: Bool = false,
        accessoryName: String = "No DockKit Gimbal",
        hardwareModel: String = "DockKit NFC (Flow 3 Pro compatible)",
        firmwareVersion: String = "-",
        trackingMode: DockKitTrackingMode = .systemTracking,
        framingPosition: DockKitFramingPosition = .center,
        trackingButtonEnabled: Bool = false,
        stereoSafeSpeedLimitEnabled: Bool = true,
        maxYawSpeedRadPerSec: Double = DockKitGimbalState.defaultStereoSafeYawSpeed,
        maxPitchSpeedRadPerSec: Double = DockKitGimbalState.defaultStereoSafePitchSpeed,
        yawDegrees: Double = 0,
        pitchDegrees: Double = 0,
        rollDegrees: Double = 0,
        lastHardwareEvent: String? = nil
    ) {
        self.isDocked = isDocked
        self.accessoryName = accessoryName
        self.hardwareModel = hardwareModel
        self.firmwareVersion = firmwareVersion
        self.trackingMode = trackingMode
        self.framingPosition = framingPosition
        self.trackingButtonEnabled = trackingButtonEnabled
        self.stereoSafeSpeedLimitEnabled = stereoSafeSpeedLimitEnabled
        self.maxYawSpeedRadPerSec = Self.clampSpeed(maxYawSpeedRadPerSec)
        self.maxPitchSpeedRadPerSec = Self.clampSpeed(maxPitchSpeedRadPerSec)
        self.yawDegrees = yawDegrees
        self.pitchDegrees = pitchDegrees
        self.rollDegrees = rollDegrees
        self.lastHardwareEvent = lastHardwareEvent
    }

    public mutating func markDocked(
        name: String,
        model: String?,
        firmware: String?,
        trackingButtonEnabled: Bool
    ) {
        self.isDocked = true
        self.accessoryName = name.isEmpty ? "DockKit Gimbal" : name
        self.hardwareModel = model ?? "DockKit Tracking Stand"
        self.firmwareVersion = firmware ?? "-"
        self.trackingButtonEnabled = trackingButtonEnabled
        self.trackingMode = trackingButtonEnabled ? .systemTracking : .manualLocked
    }

    public mutating func markUndocked() {
        self.isDocked = false
        self.accessoryName = "No DockKit Gimbal"
        self.trackingButtonEnabled = false
        self.yawDegrees = 0
        self.pitchDegrees = 0
        self.rollDegrees = 0
    }

    public mutating func updateAngles(yawRadians: Double, pitchRadians: Double, rollRadians: Double) {
        self.yawDegrees = (yawRadians * 180.0 / .pi * 10.0).rounded() / 10.0
        self.pitchDegrees = (pitchRadians * 180.0 / .pi * 10.0).rounded() / 10.0
        self.rollDegrees = (rollRadians * 180.0 / .pi * 10.0).rounded() / 10.0
    }

    public mutating func setStereoSafeLimits(enabled: Bool, maxYaw: Double? = nil, maxPitch: Double? = nil) {
        self.stereoSafeSpeedLimitEnabled = enabled
        if let maxYaw {
            self.maxYawSpeedRadPerSec = Self.clampSpeed(maxYaw)
        }
        if let maxPitch {
            self.maxPitchSpeedRadPerSec = Self.clampSpeed(maxPitch)
        }
    }

    /// Clamps requested pan/tilt angular velocity (rad/s) to stereo-safe limits when enabled.
    public func clampedVelocity(yaw: Double, pitch: Double) -> (yaw: Double, pitch: Double) {
        let yawCap = stereoSafeSpeedLimitEnabled ? maxYawSpeedRadPerSec : 2.5
        let pitchCap = stereoSafeSpeedLimitEnabled ? maxPitchSpeedRadPerSec : 2.0
        return (
            yaw: min(max(yaw, -yawCap), yawCap),
            pitch: min(max(pitch, -pitchCap), pitchCap)
        )
    }

    /// Detects manual user intervention on the physical DockKit gimbal (joystick push or hand twist)
    /// by comparing actual `motionStates.angularVelocities` against our last commanded angular velocity.
    /// Carefully ignores normal motor ramp-up lag (`|actual| <= |commanded|` in the same direction)
    /// so it never false-triggers during normal auto-follow.
    public static func isManualMotionOverride(
        commandedPitchRad: Double,
        commandedYawRad: Double,
        actualPitchRad: Double,
        actualYawRad: Double
    ) -> Bool {
        func axisOverridden(commanded: Double, actual: Double) -> Bool {
            let absCmd = abs(commanded)
            let absAct = abs(actual)
            // 1. We commanded stop/centered, yet user physically moved the gimbal (> ~14 deg/s)
            if absCmd < 0.05 {
                return absAct > 0.24
            }
            // 2. User pushed joystick in the OPPOSITE direction of our command (> ~14 deg/s)
            if (commanded > 0 && actual < -0.24) || (commanded < 0 && actual > 0.24) {
                return true
            }
            // 3. User cranked joystick dramatically faster than our commanded velocity (> +31 deg/s)
            return absAct > (absCmd + 0.55)
        }
        return axisOverridden(commanded: commandedPitchRad, actual: actualPitchRad)
            || axisOverridden(commanded: commandedYawRad, actual: actualYawRad)
    }

    /// Whether the HUD Follow toggle should be interactive (only when physically docked to a DockKit gimbal).
    public var isFollowControlAvailable: Bool {
        isDocked
    }

    /// Resolves the DockKit hardware tracking mode corresponding to the App's Follow switch state.
    public static func resolvedTrackingMode(
        forFollowEnabled enabled: Bool,
        preferCustomStereo: Bool = true
    ) -> DockKitTrackingMode {
        guard enabled else { return .manualLocked }
        return preferCustomStereo ? .customStereoTracking : .systemTracking
    }

    /// Resolves whether the App's Follow switch should be ON for a given DockKit hardware tracking mode.
    public static func resolvedFollowEnabled(for trackingMode: DockKitTrackingMode) -> Bool {
        trackingMode != .manualLocked
    }

    public var statusBadgeText: String {
        guard isDocked else { return "NFC Dock" }
        return "\(accessoryName) · \(trackingMode.displayName)"
    }

    private static func clampSpeed(_ radPerSec: Double) -> Double {
        min(max(radPerSec, 0.15), 2.5)
    }
}
