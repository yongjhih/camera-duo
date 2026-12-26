import AVFoundation
import Foundation
import CameraDuoCore

#if canImport(DockKit)
import DockKit
import Spatial
#endif

/// Native Apple DockKit controller for NFC-paired motorized stands & gimbals
/// such as **Insta360 Flow 3 Pro** / Flow 2 Pro.
///
/// Compiles full `DockKit.framework` hardware support on physical iOS devices (`iphoneos`)
/// and provides a seamless simulator fallback (`simulateFlow3ProDocked()`) on `iphonesimulator`.
@MainActor
public final class DockKitGimbalController {
    #if canImport(DockKit)
    private var accessory: DockAccessory?
    #endif
    private var stateTask: Task<Void, Never>?
    private var eventsTask: Task<Void, Never>?
    private var motionTask: Task<Void, Never>?
    private var velocityWatchdogTask: Task<Void, Never>?
    private var lastCommandedDockPitchRad: Double = 0
    private var lastCommandedDockYawRad: Double = 0
    private var lastCommandedVelocityAt: TimeInterval = 0
    private var manualOverrideSuppressedUntil: TimeInterval = 0
    private var consecutiveOverrideSamples: Int = 0
    private var lastOverrideReportedAt: TimeInterval = 0

    public var onStateUpdated: ((DockKitGimbalState) -> Void)?
    public var onHardwareAction: ((DockKitHardwareAction, Double?) -> Void)?
    /// Fired whenever physical joystick movement or hand-twist overrides auto-follow.
    public var onManualFollowInterrupted: ((String) -> Void)?
    /// Fired when DockKit initially connects or when the physical tracking button on the gimbal is toggled.
    /// Parameters: `(trackingButtonEnabled, isInitialDock)`.
    public var onHardwareTrackingButtonChanged: ((Bool, Bool) -> Void)?

    public private(set) var state = DockKitGimbalState()

    public init() {}

    public func startObserving() {
        stopObserving()
        #if canImport(DockKit)
        stateTask = Task { [weak self] in
            guard let self else { return }
            do {
                let changes = try DockAccessoryManager.shared.accessoryStateChanges
                for await change in changes {
                    await self.handleStateChange(change)
                }
            } catch {
                // DockKit unavailable on this hardware
            }
        }
        #endif
    }

    public func stopObserving() {
        stateTask?.cancel()
        eventsTask?.cancel()
        motionTask?.cancel()
        velocityWatchdogTask?.cancel()
        stateTask = nil
        eventsTask = nil
        motionTask = nil
        velocityWatchdogTask = nil
    }

    public func setTrackingMode(_ mode: DockKitTrackingMode) async {
        state.trackingMode = mode
        #if canImport(DockKit)
        let wantSystemTracking = (mode == .systemTracking)
        if mode == .manualLocked {
            await stopVelocityImmediately()
            // Always send explicit false to hardware so Apple dockkitd exits autonomous tracking immediately.
            // Do NOT overwrite `state.trackingButtonEnabled` — keep reflecting the gimbal's physical green ring!
            try? await DockAccessoryManager.shared.setSystemTrackingEnabled(false)
        } else if DockAccessoryManager.shared.isSystemTrackingEnabled != wantSystemTracking {
            try? await DockAccessoryManager.shared.setSystemTrackingEnabled(wantSystemTracking)
        }
        // Strictly required by Apple DockKit: `setLimits` triggers a fatal API violation
        // if called while `DockAccessoryManager.shared.isSystemTrackingEnabled` is true!
        if !wantSystemTracking && !DockAccessoryManager.shared.isSystemTrackingEnabled {
            applyStereoSafeLimitsOnHardware()
        }
        #endif
        onStateUpdated?(state)
    }

    public func setFramingPosition(_ position: DockKitFramingPosition) async {
        state.framingPosition = position
        #if canImport(DockKit)
        if let accessory {
            let dkMode: DockAccessory.FramingMode
            switch position {
            case .automatic: dkMode = .automatic
            case .center: dkMode = .center
            case .left: dkMode = .left
            case .right: dkMode = .right
            }
            try? await accessory.setFramingMode(dkMode)
        }
        #endif
        onStateUpdated?(state)
    }

    public func applyStereoSafeLimits(enabled: Bool, maxYaw: Double? = nil, maxPitch: Double? = nil) {
        state.setStereoSafeLimits(enabled: enabled, maxYaw: maxYaw, maxPitch: maxPitch)
        #if canImport(DockKit)
        applyStereoSafeLimitsOnHardware()
        #endif
        onStateUpdated?(state)
    }

    #if canImport(DockKit)
    private func applyStereoSafeLimitsOnHardware() {
        // Apple DockKit fatalError guard: setting limits is ONLY supported when system tracking is disabled.
        guard let accessory,
              state.stereoSafeSpeedLimitEnabled,
              !DockAccessoryManager.shared.isSystemTrackingEnabled,
              let yawLim = try? DockAccessory.Limits.Limit(
                  positionRange: (-.pi)..<(.pi),
                  maximumSpeed: state.maxYawSpeedRadPerSec
              ),
              let pitchLim = try? DockAccessory.Limits.Limit(
                  positionRange: (-Double.pi * 0.75)..<(Double.pi * 0.75),
                  maximumSpeed: state.maxPitchSpeedRadPerSec
              ) else { return }
        try? accessory.setLimits(DockAccessory.Limits(yaw: yawLim, pitch: pitchLim, roll: nil))
    }
    #endif

    public func selectSubject(at normalizedPoint: NormalizedPoint) async {
        #if canImport(DockKit)
        guard let accessory, DockAccessoryManager.shared.isSystemTrackingEnabled else { return }
        let pt = CGPoint(x: normalizedPoint.x, y: normalizedPoint.y)
        try? await accessory.selectSubject(at: pt)
        #endif
    }

    public func recenter() async {
        state.lastHardwareEvent = "Recentered gimbal"
        velocityWatchdogTask?.cancel()
        velocityWatchdogTask = nil
        manualOverrideSuppressedUntil = Date().timeIntervalSinceReferenceDate + 1.0
        #if canImport(DockKit)
        if let accessory {
            if DockAccessoryManager.shared.isSystemTrackingEnabled {
                try? await DockAccessoryManager.shared.setSystemTrackingEnabled(false)
            }
            if state.trackingMode == .systemTracking {
                state.trackingMode = state.trackingButtonEnabled ? .customStereoTracking : .manualLocked
            }
            if !DockAccessoryManager.shared.isSystemTrackingEnabled {
                applyStereoSafeLimitsOnHardware()
                try? await accessory.setAngularVelocity(Vector3D(x: 0, y: 0, z: 0))
                _ = try? await accessory.setOrientation(Vector3D(x: 0, y: 0, z: 0), duration: .milliseconds(450), relative: false)
            }
        }
        #endif
        state.updateAngles(yawRadians: 0, pitchRadians: 0, rollRadians: 0)
        onStateUpdated?(state)
    }

    /// Automatically transitions DockKit into custom stereo-safe angular velocity control
    /// (disabling Apple's human-only system tracking and overriding any initial `manualLocked` state)
    /// so our Vision 22Hz object tracker physically pans & tilts the Insta360 Flow 3 Pro motors!
    public func ensureCustomTrackingEnabledForAIFollow() async {
        guard state.isDocked else { return }
        if state.trackingMode != .customStereoTracking {
            state.trackingMode = .customStereoTracking
            onStateUpdated?(state)
        }
        #if canImport(DockKit)
        if DockAccessoryManager.shared.isSystemTrackingEnabled {
            try? await DockAccessoryManager.shared.setSystemTrackingEnabled(false)
        }
        if !DockAccessoryManager.shared.isSystemTrackingEnabled {
            applyStereoSafeLimitsOnHardware()
        }
        #endif
    }

    public func stopVelocityImmediately() async {
        velocityWatchdogTask?.cancel()
        velocityWatchdogTask = nil
        lastCommandedDockPitchRad = 0
        lastCommandedDockYawRad = 0
        lastCommandedVelocityAt = Date().timeIntervalSinceReferenceDate
        #if canImport(DockKit)
        if let accessory, !DockAccessoryManager.shared.isSystemTrackingEnabled {
            try? await accessory.setAngularVelocity(Vector3D(x: 0, y: 0, z: 0))
        }
        #endif
    }

    /// Drives the docked gimbal (e.g. Insta360 Flow 3 Pro) using Apple DockKit's official native
    /// `accessory.track([Observation], cameraInformation:)` hardware PID servo controller so ANY
    /// Vision-tracked bottle, jar, cup, snack package, pet, ball, vehicle, face, or body is physically
    /// followed smoothly in both Portrait and Landscape!
    /// Returns `true` if DockKit accepted the observation directly; `false` if caller should fall back to velocity.
    @discardableResult
    public func trackObservation(
        viewfinderBox: NormalizedRect,
        regionKind: SubjectTrackingRegionKind,
        previewRotationAngle: CGFloat,
        useUltraWide: Bool
    ) async -> Bool {
        #if canImport(DockKit)
        guard let accessory, !DockAccessoryManager.shared.isSystemTrackingEnabled else {
            return false
        }
        let obsType: DockAccessory.Observation.ObservationType
        switch regionKind {
        case .humanFace: obsType = .humanFace
        case .humanBody: obsType = .humanBody
        default: obsType = .object
        }
        // Vision bottom-left normalized coordinates (0...1) expected by DockAccessory.Observation
        let visionRect = CGRect(
            x: viewfinderBox.x,
            y: max(0.0, 1.0 - viewfinderBox.y - viewfinderBox.height),
            width: max(0.02, viewfinderBox.width),
            height: max(0.02, viewfinderBox.height)
        )
        let observation = DockAccessory.Observation(
            identifier: 1,
            type: obsType,
            rect: visionRect
        )
        let normAngle = ((Int(previewRotationAngle.rounded()) % 360) + 360) % 360
        let camOrientation: DockAccessory.CameraOrientation
        switch normAngle {
        case 90: camOrientation = .portrait
        case 270: camOrientation = .portraitUpsideDown
        case 180: camOrientation = .landscapeRight
        default: camOrientation = .landscapeLeft
        }
        let refDims = (normAngle == 90 || normAngle == 270)
            ? CGSize(width: 1080, height: 1920)
            : CGSize(width: 1920, height: 1080)
        let camInfo = DockAccessory.CameraInformation(
            captureDevice: useUltraWide ? .builtInUltraWideCamera : .builtInWideAngleCamera,
            cameraPosition: .back,
            orientation: camOrientation,
            cameraIntrinsics: nil,
            referenceDimensions: refDims
        )
        do {
            try await accessory.track([observation], cameraInformation: camInfo)
            return true
        } catch {
            return false
        }
        #else
        return false
        #endif
    }

    public func setVelocity(yaw: Double, pitch: Double, isManualRemoteControl: Bool = false) async {
        let clamped = state.clampedVelocity(yaw: yaw, pitch: pitch)
        let isNonZero = abs(clamped.yaw) > 0.001 || abs(clamped.pitch) > 0.001
        state.lastHardwareEvent = String(format: "Velocity yaw %.2f, pitch %.2f rad/s", clamped.yaw, clamped.pitch)
        velocityWatchdogTask?.cancel()
        velocityWatchdogTask = nil
        if isManualRemoteControl {
            manualOverrideSuppressedUntil = Date().timeIntervalSinceReferenceDate + 0.90
            consecutiveOverrideSamples = 0
        }
        #if canImport(DockKit)
        if let accessory {
            // Apple DockKit ignores `setAngularVelocity` while built-in `isSystemTrackingEnabled` is true!
            // Always disable autonomous `dockkitd` system tracking for manual joystick or custom follow.
            if (isNonZero || isManualRemoteControl) && DockAccessoryManager.shared.isSystemTrackingEnabled {
                try? await DockAccessoryManager.shared.setSystemTrackingEnabled(false)
            }
            if isManualRemoteControl && state.trackingMode != .customStereoTracking {
                state.trackingMode = .customStereoTracking
            }
            if !DockAccessoryManager.shared.isSystemTrackingEnabled {
                if isManualRemoteControl {
                    applyStereoSafeLimitsOnHardware()
                }
                // Apple DockKit right-handed coordinate frame (front screen faces +Z, right is +X, up is +Y):
                // Back camera looks along -Z:
                // - Tilting BACK camera UP tips top of phone BACKWARD (+X rotation): R_x(+θ) * (0,0,-1) = (0, +sin θ, -cos θ) -> POSITIVE DockKit X (`+pitch`)
                // - Panning BACK camera RIGHT spins clockwise from above (-Y rotation): R_y(-θ) * (0,0,-1) = (+sin θ, 0, -cos θ) -> NEGATIVE DockKit Y (`-yaw`)
                let dockPitch = clamped.pitch
                let dockYaw = -clamped.yaw
                lastCommandedDockPitchRad = dockPitch
                lastCommandedDockYawRad = dockYaw
                lastCommandedVelocityAt = Date().timeIntervalSinceReferenceDate
                try? await accessory.setAngularVelocity(Vector3D(x: dockPitch, y: dockYaw, z: 0))

                // 380ms deadman safety watchdog: if joystick stream stops or disconnects,
                // auto-zero motor velocity so the gimbal can NEVER run away!
                if isNonZero {
                    velocityWatchdogTask = Task { [weak self] in
                        try? await Task.sleep(nanoseconds: 380_000_000)
                        guard !Task.isCancelled else { return }
                        await self?.stopVelocityImmediately()
                    }
                }
            }
        }
        #endif
        onStateUpdated?(state)
    }

    public func animate(_ preset: DockKitAnimationPreset) async {
        state.lastHardwareEvent = "Animation: \(preset.rawValue)"
        #if canImport(DockKit)
        if let accessory {
            let motion: DockAccessory.Animation
            switch preset {
            case .wakeup: motion = .wakeup
            case .yes: motion = .yes
            case .no: motion = .no
            case .kapow: motion = .kapow
            }
            let wasSystemTracking = DockAccessoryManager.shared.isSystemTrackingEnabled
            if wasSystemTracking {
                try? await DockAccessoryManager.shared.setSystemTrackingEnabled(false)
            }
            if !DockAccessoryManager.shared.isSystemTrackingEnabled {
                _ = try? await accessory.animate(motion: motion)
            }
            if wasSystemTracking && state.trackingMode == .systemTracking {
                try? await DockAccessoryManager.shared.setSystemTrackingEnabled(true)
            }
        }
        #endif
        onStateUpdated?(state)
    }

    /// Simulates a docked Insta360 Flow 3 Pro in iOS Simulator for UI/AI Chat inspection.
    public func simulateFlow3ProDocked() {
        state.markDocked(
            name: "Insta360 Flow 3 Pro",
            model: "Flow 3 Pro (NFC DockKit)",
            firmware: "1.2.4",
            trackingButtonEnabled: true
        )
        state.updateAngles(yawRadians: 0.08, pitchRadians: -0.03, rollRadians: 0.0)
        onStateUpdated?(state)
    }

    #if canImport(DockKit)
    private func handleStateChange(_ change: DockAccessory.StateChange) async {
        guard change.state == .docked, let docked = change.accessory else {
            eventsTask?.cancel()
            motionTask?.cancel()
            eventsTask = nil
            motionTask = nil
            velocityWatchdogTask?.cancel()
            velocityWatchdogTask = nil
            self.accessory = nil
            state.markUndocked()
            onStateUpdated?(state)
            return
        }

        let wasDocked = state.isDocked
        let isSameAccessory = wasDocked && (self.accessory?.identifier == docked.identifier)
        let prevTrackingButton = state.trackingButtonEnabled
        self.accessory = docked

        if !wasDocked || !isSameAccessory {
            eventsTask?.cancel()
            motionTask?.cancel()
            state.markDocked(
                name: docked.identifier.name,
                model: docked.hardwareModel,
                firmware: docked.firmwareVersion,
                trackingButtonEnabled: change.trackingButtonEnabled
            )
            // Never auto-enable Apple's autonomous `dockkitd` system tracking on dock:
            // otherwise Flow 3 Pro spins wildly on its own chasing ambient faces as soon as its green ring is ON!
            // Keep motors calm at 0 rad/s in `.customStereoTracking` standby so manual joystick & tap-to-follow work cleanly.
            state.trackingMode = change.trackingButtonEnabled ? .customStereoTracking : .manualLocked
            if DockAccessoryManager.shared.isSystemTrackingEnabled {
                try? await DockAccessoryManager.shared.setSystemTrackingEnabled(false)
            }
            if !DockAccessoryManager.shared.isSystemTrackingEnabled {
                applyStereoSafeLimitsOnHardware()
                try? await docked.setAngularVelocity(Vector3D(x: 0, y: 0, z: 0))
            }
            onStateUpdated?(state)
            onHardwareTrackingButtonChanged?(change.trackingButtonEnabled, true)

            // Subscribe to Flow 3 Pro physical shutter / flip / zoom / trigger hardware buttons
            if #available(iOS 17.4, *) {
                eventsTask = Task { [weak self] in
                    guard let self else { return }
                    do {
                        let events = try docked.accessoryEvents
                        for await event in events {
                            await self.handleAccessoryEvent(event)
                        }
                    } catch {}
                }
            }

            // Subscribe to real-time gimbal pan/tilt/roll motion states + manual joystick/twist override detection
            motionTask = Task { [weak self] in
                guard let self else { return }
                do {
                    let states = try docked.motionStates
                    for await motion in states {
                        self.state.updateAngles(
                            yawRadians: motion.angularPositions.y,
                            pitchRadians: motion.angularPositions.x,
                            rollRadians: motion.angularPositions.z
                        )
                        self.evaluateManualMotionOverride(
                            actualPitchRad: motion.angularVelocities.x,
                            actualYawRad: motion.angularVelocities.y
                        )
                        self.onStateUpdated?(self.state)
                    }
                } catch {}
            }
        } else if prevTrackingButton != change.trackingButtonEnabled {
            // Physical tracking button on the gimbal (e.g. Flow 3 Pro green tracking ring) was toggled!
            state.trackingButtonEnabled = change.trackingButtonEnabled
            state.trackingMode = change.trackingButtonEnabled ? .customStereoTracking : .manualLocked
            state.lastHardwareEvent = change.trackingButtonEnabled ? "Gimbal Ready (Manual / Tap-Follow)" : "Gimbal Tracking OFF"
            // Explicitly silence Apple's autonomous `dockkitd` system tracking and zero motor velocity
            // so turning ON Flow 3 Pro's green ring holds the gimbal rock-steady instead of spinning randomly!
            if DockAccessoryManager.shared.isSystemTrackingEnabled {
                try? await DockAccessoryManager.shared.setSystemTrackingEnabled(false)
            }
            if !DockAccessoryManager.shared.isSystemTrackingEnabled {
                if change.trackingButtonEnabled {
                    applyStereoSafeLimitsOnHardware()
                }
                try? await docked.setAngularVelocity(Vector3D(x: 0, y: 0, z: 0))
            }
            onStateUpdated?(state)
            onHardwareTrackingButtonChanged?(change.trackingButtonEnabled, false)
        }
    }

    private func evaluateManualMotionOverride(actualPitchRad: Double, actualYawRad: Double) {
        guard state.trackingMode == .customStereoTracking,
              !DockAccessoryManager.shared.isSystemTrackingEnabled else {
            consecutiveOverrideSamples = 0
            return
        }
        let now = Date().timeIntervalSinceReferenceDate
        if now < manualOverrideSuppressedUntil {
            consecutiveOverrideSamples = 0
            return
        }
        let activeCmd = (now - lastCommandedVelocityAt) <= 0.45
        let cmdPitch = activeCmd ? lastCommandedDockPitchRad : 0
        let cmdYaw = activeCmd ? lastCommandedDockYawRad : 0

        if DockKitGimbalState.isManualMotionOverride(
            commandedPitchRad: cmdPitch,
            commandedYawRad: cmdYaw,
            actualPitchRad: actualPitchRad,
            actualYawRad: actualYawRad
        ) {
            consecutiveOverrideSamples += 1
            if consecutiveOverrideSamples >= 3 && (now - lastOverrideReportedAt) >= 1.2 {
                consecutiveOverrideSamples = 0
                lastOverrideReportedAt = now
                velocityWatchdogTask?.cancel()
                velocityWatchdogTask = nil
                lastCommandedDockPitchRad = 0
                lastCommandedDockYawRad = 0
                state.lastHardwareEvent = "Manual gimbal override — follow paused"
                onManualFollowInterrupted?("Manual gimbal control detected")
            }
        } else {
            consecutiveOverrideSamples = 0
        }
    }

    @available(iOS 17.4, *)
    private func handleAccessoryEvent(_ event: DockAccessory.AccessoryEvent) async {
        switch event {
        case .cameraShutter:
            state.lastHardwareEvent = "Gimbal Shutter Pressed"
            onHardwareAction?(.shutterPressed, nil)
        case .cameraFlip:
            state.lastHardwareEvent = "Gimbal Flip Button"
            onHardwareAction?(.cameraFlipPressed, nil)
        case .cameraZoom(let factor):
            state.lastHardwareEvent = String(format: "Zoom Wheel %.2f×", factor)
            onHardwareAction?(.zoomWheelChanged, factor)
        case .button(let id, let pressed):
            guard pressed else { return }
            state.lastHardwareEvent = "Gimbal Button #\(id)"
            onHardwareAction?(.customButtonPressed, Double(id))
        @unknown default:
            break
        }
        onStateUpdated?(self.state)
    }
    #endif
}
