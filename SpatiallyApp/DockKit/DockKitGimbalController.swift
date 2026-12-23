import AVFoundation
import Foundation
import SpatiallyCore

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
        try? await DockAccessoryManager.shared.setSystemTrackingEnabled(mode == .systemTracking)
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
        if let accessory, state.stereoSafeSpeedLimitEnabled,
           let yawLim = try? DockAccessory.Limits.Limit(
               positionRange: (-.pi)..<(.pi),
               maximumSpeed: state.maxYawSpeedRadPerSec
           ),
           let pitchLim = try? DockAccessory.Limits.Limit(
               positionRange: (-Double.pi / 3)..<(Double.pi / 3),
               maximumSpeed: state.maxPitchSpeedRadPerSec
           ) {
            try? accessory.setLimits(DockAccessory.Limits(yaw: yawLim, pitch: pitchLim, roll: nil))
        }
        #endif
        onStateUpdated?(state)
    }

    public func selectSubject(at normalizedPoint: NormalizedPoint) async {
        #if canImport(DockKit)
        guard let accessory else { return }
        let pt = CGPoint(x: normalizedPoint.x, y: normalizedPoint.y)
        try? await accessory.selectSubject(at: pt)
        #endif
    }

    public func recenter() async {
        state.lastHardwareEvent = "Recentered gimbal"
        #if canImport(DockKit)
        if let accessory {
            _ = try? accessory.setOrientation(Vector3D(x: 0, y: 0, z: 0), duration: .milliseconds(450), relative: false)
        }
        #endif
        state.updateAngles(yawRadians: 0, pitchRadians: 0, rollRadians: 0)
        onStateUpdated?(state)
    }

    public func setVelocity(yaw: Double, pitch: Double) async {
        let clamped = state.clampedVelocity(yaw: yaw, pitch: pitch)
        state.lastHardwareEvent = String(format: "Velocity yaw %.2f, pitch %.2f rad/s", clamped.yaw, clamped.pitch)
        #if canImport(DockKit)
        if let accessory {
            try? await accessory.setAngularVelocity(Vector3D(x: clamped.pitch, y: clamped.yaw, z: 0))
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
            _ = try? await accessory.animate(motion: motion)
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
        applyStereoSafeLimits(enabled: state.stereoSafeSpeedLimitEnabled)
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
        onStateUpdated?(state)
    }
    #endif
}
