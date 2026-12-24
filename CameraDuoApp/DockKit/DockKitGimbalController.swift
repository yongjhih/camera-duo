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

    public var onStateUpdated: ((DockKitGimbalState) -> Void)?
    public var onHardwareAction: ((DockKitHardwareAction, Double?) -> Void)?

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
        stateTask = nil
        eventsTask = nil
        motionTask = nil
    }

    public func setTrackingMode(_ mode: DockKitTrackingMode) async {
        state.trackingMode = mode
        #if canImport(DockKit)
        let wantSystemTracking = (mode == .systemTracking)
        if DockAccessoryManager.shared.isSystemTrackingEnabled != wantSystemTracking {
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
                  positionRange: (-Double.pi / 3)..<(Double.pi / 3),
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
        #if canImport(DockKit)
        if let accessory {
            let wasSystemTracking = DockAccessoryManager.shared.isSystemTrackingEnabled
            if wasSystemTracking {
                try? await DockAccessoryManager.shared.setSystemTrackingEnabled(false)
            }
            if !DockAccessoryManager.shared.isSystemTrackingEnabled {
                _ = try? await accessory.setOrientation(Vector3D(x: 0, y: 0, z: 0), duration: .milliseconds(450), relative: false)
            }
            if wasSystemTracking && state.trackingMode == .systemTracking {
                try? await DockAccessoryManager.shared.setSystemTrackingEnabled(true)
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

    public func setVelocity(yaw: Double, pitch: Double) async {
        let clamped = state.clampedVelocity(yaw: yaw, pitch: pitch)
        state.lastHardwareEvent = String(format: "Velocity yaw %.2f, pitch %.2f rad/s", clamped.yaw, clamped.pitch)
        #if canImport(DockKit)
        if let accessory, !DockAccessoryManager.shared.isSystemTrackingEnabled {
            // DockKit uses right-handed coordinates (+X right, +Y up):
            // Positive pitch tilts UP (+X); turning RIGHT (clockwise around +Y) is NEGATIVE Y!
            try? await accessory.setAngularVelocity(Vector3D(x: clamped.pitch, y: -clamped.yaw, z: 0))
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
        eventsTask?.cancel()
        motionTask?.cancel()

        guard change.state == .docked, let docked = change.accessory else {
            self.accessory = nil
            state.markUndocked()
            onStateUpdated?(state)
            return
        }

        self.accessory = docked
        state.markDocked(
            name: docked.identifier.name,
            model: docked.hardwareModel,
            firmware: docked.firmwareVersion,
            trackingButtonEnabled: change.trackingButtonEnabled
        )
        let wantSystemTracking = (state.trackingMode == .systemTracking)
        if DockAccessoryManager.shared.isSystemTrackingEnabled != wantSystemTracking {
            try? await DockAccessoryManager.shared.setSystemTrackingEnabled(wantSystemTracking)
        }
        if !wantSystemTracking && !DockAccessoryManager.shared.isSystemTrackingEnabled {
            applyStereoSafeLimitsOnHardware()
        }
        onStateUpdated?(state)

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

        // Subscribe to real-time gimbal pan/tilt/roll motion states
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
                    self.onStateUpdated?(self.state)
                }
            } catch {}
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
