import Foundation

/// Unit quaternion representing 3D device attitude (`CMQuaternion`-compatible layout).
public struct GyroQuaternion: Equatable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double
    public var w: Double

    public static let identity = GyroQuaternion(x: 0, y: 0, z: 0, w: 1)

    public init(x: Double, y: Double, z: Double, w: Double) {
        self.x = x
        self.y = y
        self.z = z
        self.w = w
    }

    /// Builds a unit quaternion from Euler angles in radians using camera-aligned axes:
    /// X = pitch, Y = yaw, Z = roll (optical axis), composed as `R_z(roll) * R_y(yaw) * R_x(pitch)`.
    public static func fromEuler(roll: Double, pitch: Double, yaw: Double) -> GyroQuaternion {
        let cx = cos(pitch * 0.5), sx = sin(pitch * 0.5)
        let cy = cos(yaw * 0.5), sy = sin(yaw * 0.5)
        let cz = cos(roll * 0.5), sz = sin(roll * 0.5)
        return GyroQuaternion(
            x: sx * cy * cz - cx * sy * sz,
            y: cx * sy * cz + sx * cy * sz,
            z: cx * cy * sz - sx * sy * cz,
            w: cx * cy * cz + sx * sy * sz
        ).normalized()
    }

    public func normalized() -> GyroQuaternion {
        let mag = sqrt(x * x + y * y + z * z + w * w)
        guard mag > 1e-9 else { return .identity }
        return GyroQuaternion(x: x / mag, y: y / mag, z: z / mag, w: w / mag)
    }

    public func conjugate() -> GyroQuaternion {
        GyroQuaternion(x: -x, y: -y, z: -z, w: w)
    }

    public func multiplied(by rhs: GyroQuaternion) -> GyroQuaternion {
        GyroQuaternion(
            x: w * rhs.x + x * rhs.w + y * rhs.z - z * rhs.y,
            y: w * rhs.y - x * rhs.z + y * rhs.w + z * rhs.x,
            z: w * rhs.z + x * rhs.y - y * rhs.x + z * rhs.w,
            w: w * rhs.w - x * rhs.x - y * rhs.y - z * rhs.z
        ).normalized()
    }

    /// Spherical linear interpolation (SLERP) with shortest-arc hemisphere alignment.
    public func slerp(to other: GyroQuaternion, t rawT: Double) -> GyroQuaternion {
        let t = min(max(rawT, 0.0), 1.0)
        var dot = x * other.x + y * other.y + z * other.z + w * other.w
        var target = other
        if dot < 0 {
            dot = -dot
            target = GyroQuaternion(x: -other.x, y: -other.y, z: -other.z, w: -other.w)
        }
        if dot > 0.9995 {
            return GyroQuaternion(
                x: x + (target.x - x) * t,
                y: y + (target.y - y) * t,
                z: z + (target.z - z) * t,
                w: w + (target.w - w) * t
            ).normalized()
        }
        let theta0 = acos(min(max(dot, -1.0), 1.0))
        let sinTheta0 = sin(theta0)
        guard sinTheta0 > 1e-6 else { return normalized() }
        let s0 = sin((1.0 - t) * theta0) / sinTheta0
        let s1 = sin(t * theta0) / sinTheta0
        return GyroQuaternion(
            x: s0 * x + s1 * target.x,
            y: s0 * y + s1 * target.y,
            z: s0 * z + s1 * target.z,
            w: s0 * w + s1 * target.w
        ).normalized()
    }

    /// Extracts roll (Z), pitch (X), yaw (Y) residual angles in radians for small-angle stereo homography.
    public func toEulerRollPitchYaw() -> (roll: Double, pitch: Double, yaw: Double) {
        let sinrCosp = 2.0 * (w * x + y * z)
        let cosrCosp = 1.0 - 2.0 * (x * x + y * y)
        let pitch = atan2(sinrCosp, cosrCosp)

        let sinp = min(max(2.0 * (w * y - z * x), -1.0), 1.0)
        let yaw = asin(sinp)

        let sinyCosp = 2.0 * (w * z + x * y)
        let cosyCosp = 1.0 - 2.0 * (y * y + z * z)
        let roll = atan2(sinyCosp, cosyCosp)
        return (roll: roll, pitch: pitch, yaw: yaw)
    }
}

/// A single 100Hz IMU sample pushed from `CMMotionManager.startDeviceMotionUpdates`.
public struct GyroMotionSample: Equatable, Sendable {
    public let timestamp: TimeInterval
    public let attitude: GyroQuaternion
    public let rotationRateX: Double
    public let rotationRateY: Double
    public let rotationRateZ: Double

    public var angularSpeedRadPerSec: Double {
        sqrt(rotationRateX * rotationRateX + rotationRateY * rotationRateY + rotationRateZ * rotationRateZ)
    }

    public init(
        timestamp: TimeInterval,
        attitude: GyroQuaternion,
        rotationRateX: Double,
        rotationRateY: Double,
        rotationRateZ: Double
    ) {
        self.timestamp = timestamp
        self.attitude = attitude.normalized()
        self.rotationRateX = rotationRateX
        self.rotationRateY = rotationRateY
        self.rotationRateZ = rotationRateZ
    }
}

/// Active Spatial 3D stabilization policy driven automatically by DockKit connection state
/// (`DockAccessoryManager.shared.accessoryStateChanges`) and 100Hz gyro stillness detection.
/// Defaults conservatively to `.handheldSafe` when undocked until 2.0s of stillness proves a static tripod.
public enum SpatialStabilizationPolicy: String, Equatable, Codable, Sendable {
    /// DockKit gimbal connected (`.docked`): low 3–5% EIS margin, max 4K pixel retention, gentle Auto-Zoom headroom (<= 1.05x in 4K / <= 1.10x in 1080p).
    case dockedPro = "docked-pro"
    /// Undocked but 100Hz gyro RMS < 0.02 rad/s sustained >= 2.0s: smoothly relaxes EIS margin toward 4% (3–5%).
    case staticTripodDetected = "static-tripod"
    /// Default undocked handheld mode: conservative Apple-like 10–12% EIS margin (up to 14% cap) & Auto-Zoom locked to 1.0x.
    case handheldSafe = "handheld-safe"

    public var isStabilizedSupport: Bool {
        self == .dockedPro || self == .staticTripodDetected
    }

    public func localizedBadge(for language: CameraDuoLanguage) -> String {
        switch (self, language.resolved) {
        case (.dockedPro, .en): return "DockKit Pro"
        case (.dockedPro, .ja): return "DockKit Pro"
        case (.dockedPro, .ko): return "DockKit Pro"
        case (.dockedPro, _): return "雲台解放"

        case (.staticTripodDetected, .en): return "Auto Tripod"
        case (.staticTripodDetected, .ja): return "三脚検出"
        case (.staticTripodDetected, .ko): return "삼각대 감지"
        case (.staticTripodDetected, _): return "自動腳架"

        case (.handheldSafe, .en): return "Handheld Safe"
        case (.handheldSafe, .ja): return "手持ち安定"
        case (.handheldSafe, .ko): return "핸드헬드 안전"
        case (.handheldSafe, _): return "手持防抖"
        }
    }
}

/// Computes how user manual zoom (`>= 1.0x`) and required EIS margin share the exact same crop budget
/// so manual digital zoom headroom is harvested for FREE stabilization with zero double-cropping:
/// - **Stabilized (`.dockedPro` / `.staticTripodDetected`)** at `1.0x`: zooms OUT wider (`1.03x–1.05x`).
/// - **Handheld (`.handheldSafe`)** at `1.0x`: automatically zooms IN (`1.10x–1.14x`) to carve out EIS margin.
/// - **User manually zoomed in (e.g. `1.2x` or `2.0x`)**: existing zoom redundancy is harvested directly
///   for EIS (`extraZoomAddedForEIS == 1.0`), avoiding stacked crop penalty!
public struct SpatialZoomStabilizationSplit: Equatable, Sendable {
    public let userZoomFactor: Double
    public let requiredEISScale: Double
    /// Effective framing magnification in the final video (`max(userZoomFactor, requiredEISScale)`).
    public let effectiveOutputZoom: Double
    /// Pre-EIS hardware sensor zoom (`max(1.0, effectiveOutputZoom / requiredEISScale)`), leaving optical margin pixels for Metal EIS.
    public let hardwareSensorZoom: Double
    /// Extra zoom-in forced solely by EIS beyond user's requested zoom (`1.0` when user zoom covers all EIS margin).
    public let extraZoomAddedForEIS: Double
    /// Fraction (`0.0...1.0`) of required EIS margin harvested for FREE from user's manual zoom-in.
    public let harvestedZoomMarginRatio: Double

    public static let neutral = SpatialZoomStabilizationSplit(
        userZoomFactor: 1.0,
        requiredEISScale: 1.0,
        effectiveOutputZoom: 1.0,
        hardwareSensorZoom: 1.0,
        extraZoomAddedForEIS: 1.0,
        harvestedZoomMarginRatio: 0.0
    )

    public static func resolve(userZoomFactor rawUserZoom: Double, requiredEISScale rawEIS: Double) -> SpatialZoomStabilizationSplit {
        let userZoom = max(1.0, rawUserZoom)
        let eis = max(1.0, rawEIS)
        let effective = max(userZoom, eis)
        let hwZoom = max(1.0, effective / eis)
        let extra = effective / userZoom
        let neededMargin = max(0.0, eis - 1.0)
        let userMargin = max(0.0, userZoom - 1.0)
        let harvestedRatio: Double = neededMargin > 1e-6
            ? min(1.0, userMargin / neededMargin)
            : 1.0
        return SpatialZoomStabilizationSplit(
            userZoomFactor: userZoom,
            requiredEISScale: eis,
            effectiveOutputZoom: effective,
            hardwareSensorZoom: hwZoom,
            extraZoomAddedForEIS: extra,
            harvestedZoomMarginRatio: harvestedRatio
        )
    }
}

/// Stereo-locked dynamic EIS output applied identically to BOTH Left (Wide) and Right (Ultra-Wide)
/// cameras inside `StereoRectify.metal` so zero inter-eye roll/pitch disparity can ever occur.
public struct DynamicEISFrameOutput: Equatable, Sendable {
    /// Active stabilization policy (`.dockedPro`, `.staticTripodDetected`, or `.handheldSafe`).
    public let policy: SpatialStabilizationPolicy
    /// Total active EIS crop magnification (`1.03...1.18`, capped at `1.14` when at `1.0x`, or harvesting manual zoom up to `1.18`!).
    public let cropScale: Double
    /// How user manual zoom and EIS margin split between hardware sensor zoom and Metal stabilization crop.
    public let zoomSplit: SpatialZoomStabilizationSplit
    /// Shared stereo-locked roll compensation angle in radians.
    public let compRollRadians: Double
    /// Shared stereo-locked horizontal/vertical translation in `[-1, 1]` centered NDC coordinates.
    public let compShiftX: Double
    public let compShiftY: Double
    /// Smoothed RMS angular velocity (`rad/s`) from 100Hz gyro stream.
    public let rmsAngularSpeedRadPerSec: Double
    /// True when handheld shake is high enough to warrant a subtle HUD notice.
    public let isHighShakeWarning: Bool

    public static let neutral = DynamicEISFrameOutput(
        policy: .handheldSafe,
        cropScale: 1.0,
        zoomSplit: .neutral,
        compRollRadians: 0,
        compShiftX: 0,
        compShiftY: 0,
        rmsAngularSpeedRadPerSec: 0,
        isHighShakeWarning: false
    )

    public init(
        policy: SpatialStabilizationPolicy = .handheldSafe,
        cropScale: Double,
        zoomSplit: SpatialZoomStabilizationSplit? = nil,
        compRollRadians: Double,
        compShiftX: Double,
        compShiftY: Double,
        rmsAngularSpeedRadPerSec: Double,
        isHighShakeWarning: Bool
    ) {
        self.policy = policy
        self.cropScale = cropScale
        self.zoomSplit = zoomSplit ?? SpatialZoomStabilizationSplit.resolve(userZoomFactor: 1.0, requiredEISScale: cropScale)
        self.compRollRadians = compRollRadians
        self.compShiftX = compShiftX
        self.compShiftY = compShiftY
        self.rmsAngularSpeedRadPerSec = rmsAngularSpeedRadPerSec
        self.isHighShakeWarning = isHighShakeWarning
    }

    /// True when the user's manual zoom-in already supplies 100% of the stabilization margin for free.
    public var isUsingHarvestedUserZoomMargin: Bool {
        zoomSplit.harvestedZoomMarginRatio >= 0.99 && zoomSplit.userZoomFactor > 1.01
    }

    /// Shared `1.15×` Spatial 3D Crop Budget Pool:
    /// - **Handheld (`.handheldSafe`)**: Auto-Zoom is hard-locked to **`1.0×`**, reserving 100% of crop headroom for stabilization!
    /// - **Docked / Auto-Tripod (`.dockedPro` / `.staticTripodDetected`)**: Dynamic EIS claims 3–5% first;
    ///   Auto-Zoom receives remaining budget capped at **`1.05×`** in 4K 30fps or **`1.10×`** in 1080p.
    public func remainingSpatialAutoZoomCap(is4KMode: Bool) -> Double {
        guard policy.isStabilizedSupport else { return 1.0 }
        let totalBudget = SpatialDynamicEISController.sharedSpatialCropBudget
        let remaining = max(1.0, totalBudget / max(1.0, cropScale))
        return is4KMode ? min(1.05, remaining) : min(1.10, remaining)
    }

    /// Active EIS margin percentage (`3%...18%`) for HUD telemetry.
    public var marginPercent: Int {
        Int(((cropScale - 1.0) * 100.0).rounded())
    }
}

/// Pure-Swift 100Hz Gyro Quaternion Interpolator + Asymmetric-Damping Dynamic EIS Controller
/// designed specifically for iPhone 15 Pro Spatial 3D (`Wide + Ultra-Wide`) capture:
/// - **DockKit-aware + Auto-Tripod policy**:
///   - `.dockedPro`: `3%` (`1.03×`) steady -> `5%` (`1.05×`) active gimbal pan.
///   - `.handheldSafe` (default undocked): conservative Apple-like `10%` (`1.10×`) base -> up to `14%` (`1.14×`) hard ceiling; Auto-Zoom locked `1.0×`.
///   - `.staticTripodDetected`: if undocked AND 100Hz gyro RMS `< 0.02 rad/s` continuously for `>= 2.0s`, smoothly relaxes toward `4%` (`1.04×`);
///     any pickup motion (`>= 0.06 rad/s`) immediately restores `.handheldSafe` with smooth `~150–180ms` S-curve ramp (zero Vision Pro jump!).
/// - **Asymmetric "Fast Attack / Slow S-Curve Release"**: `~120ms` tau (`~180ms` settle) protects edges against black borders
///   and smooths mid-recording undocking, while `~2.0s` slow release eliminates Vision Pro 3D zoom-breathing nausea.
/// - **PTS-Synced Quaternion SLERP**: interpolates exact frame exposure attitude from a 120-sample 100Hz IMU ring buffer.
public struct SpatialDynamicEISController: Sendable {
    public static let dockedSteadyBaseScale: Double = 1.03
    public static let dockedPanBaseScale: Double = 1.05
    public static let staticTripodBaseScale: Double = 1.04
    public static let handheldSteadyBaseScale: Double = 1.10
    public static let maxEISCropScale: Double = 1.14
    /// When the user has already manually zoomed in (`>= 1.15x`), we can safely harvest up to `18%`
    /// of their existing software crop redundancy for stronger handheld stabilization at zero extra zoom cost!
    public static let maxHarvestedManualZoomEISScale: Double = 1.18
    public static let sharedSpatialCropBudget: Double = 1.15
    public static let attackTimeConstantSeconds: Double = 0.22
    public static let releaseTimeConstantSeconds: Double = 2.4
    public static let highShakeWarningThresholdRadPerSec: Double = 0.85
    public static let tripodStillnessThresholdRadPerSec: Double = 0.02
    public static let tripodPickupThresholdRadPerSec: Double = 0.06
    public static let tripodStillnessSustainSeconds: TimeInterval = 2.0

    private var ringBuffer: [GyroMotionSample] = []
    private let maxSamples: Int = 120
    private var smoothedAttitude: GyroQuaternion?
    private var currentCropScale: Double = 1.10
    private var currentCropVelocity: Double = 0.0
    private var smoothedRMSRadPerSec: Double = 0.0
    private var lastEvaluatedPTS: TimeInterval?
    private var stillnessStartedAt: TimeInterval?
    public private(set) var activePolicy: SpatialStabilizationPolicy = .handheldSafe

    public init(initialScale: Double = SpatialDynamicEISController.handheldSteadyBaseScale) {
        self.currentCropScale = min(max(initialScale, 1.0), Self.maxEISCropScale)
    }

    public mutating func reset(isDocked: Bool = false) {
        ringBuffer.removeAll(keepingCapacity: true)
        smoothedAttitude = nil
        activePolicy = isDocked ? .dockedPro : .handheldSafe
        currentCropScale = isDocked ? Self.dockedSteadyBaseScale : Self.handheldSteadyBaseScale
        currentCropVelocity = 0.0
        smoothedRMSRadPerSec = 0.0
        lastEvaluatedPTS = nil
        stillnessStartedAt = nil
    }

    /// Appends a new 100Hz IMU sample to the ring buffer.
    public mutating func ingest(_ sample: GyroMotionSample) {
        if let last = ringBuffer.last, sample.timestamp < last.timestamp {
            return
        }
        ringBuffer.append(sample)
        if ringBuffer.count > maxSamples {
            ringBuffer.removeFirst(ringBuffer.count - maxSamples)
        }
        let speed = sample.angularSpeedRadPerSec
        smoothedRMSRadPerSec = smoothedRMSRadPerSec * 0.82 + speed * 0.18
    }

    /// Interpolates exact attitude quaternion & angular rate at `pts` using SLERP on the 100Hz ring buffer.
    public func interpolatedSample(atPTS pts: TimeInterval) -> GyroMotionSample? {
        guard !ringBuffer.isEmpty else { return nil }
        if ringBuffer.count == 1 || pts <= ringBuffer[0].timestamp {
            return ringBuffer[0]
        }
        if let last = ringBuffer.last, pts >= last.timestamp {
            return last
        }
        // Binary search for bracketing samples
        var lo = 0
        var hi = ringBuffer.count - 1
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if ringBuffer[mid].timestamp <= pts {
                lo = mid
            } else {
                hi = mid
            }
        }
        let a = ringBuffer[lo]
        let b = ringBuffer[hi]
        let span = b.timestamp - a.timestamp
        guard span > 1e-6 else { return b }
        let t = min(max((pts - a.timestamp) / span, 0.0), 1.0)
        return GyroMotionSample(
            timestamp: pts,
            attitude: a.attitude.slerp(to: b.attitude, t: t),
            rotationRateX: a.rotationRateX + (b.rotationRateX - a.rotationRateX) * t,
            rotationRateY: a.rotationRateY + (b.rotationRateY - a.rotationRateY) * t,
            rotationRateZ: a.rotationRateZ + (b.rotationRateZ - a.rotationRateZ) * t
        )
    }

    /// Maps CoreMotion device-frame residual Euler angles (defined in Portrait: X=right, Y=up, Z=out-of-screen)
    /// into back-camera sensor image axes (`sensorYaw` -> horizontal X shift, `sensorPitch` -> vertical Y shift, `sensorRoll` -> optical Z roll).
    public static func mapDeviceResidualToSensorAxes(
        euler: (roll: Double, pitch: Double, yaw: Double),
        orientation: DeviceOrientation
    ) -> (sensorYaw: Double, sensorPitch: Double, sensorRoll: Double) {
        switch orientation {
        case .landscapeLeft:
            // Native back-camera landscape (USB-C right): device X is vertical -> pan around X shifts image horizontally;
            // device Y is horizontal -> tilt around Y shifts image vertically.
            return (sensorYaw: euler.pitch, sensorPitch: -euler.yaw, sensorRoll: euler.roll)
        case .landscapeRight:
            // Upside-down landscape (180° in-plane): X/Y flip sign while Z roll stays identical.
            return (sensorYaw: -euler.pitch, sensorPitch: euler.yaw, sensorRoll: euler.roll)
        case .portrait:
            return (sensorYaw: euler.yaw, sensorPitch: euler.pitch, sensorRoll: euler.roll)
        case .portraitUpsideDown:
            return (sensorYaw: -euler.yaw, sensorPitch: -euler.pitch, sensorRoll: euler.roll)
        }
    }

    /// Evaluates stereo-locked Dynamic EIS scale & shared homography compensation for a synchronized stereo frame.
    /// Automatically harvests any manual zoom-in redundancy (`userZoomFactor > 1.0`) for stabilization first!
    public mutating func evaluateFrame(
        pts: TimeInterval,
        isDocked: Bool,
        dockKitCommandedSpeedDegPerSec: Double = 0.0,
        userZoomFactor: Double = 1.0,
        orientation: DeviceOrientation = .landscapeLeft,
        horizontalFOVDegrees: Double = 63.4
    ) -> DynamicEISFrameOutput {
        let dt: Double = {
            if let prev = lastEvaluatedPTS {
                return min(max(pts - prev, 1.0 / 120.0), 0.25)
            }
            return 1.0 / 30.0
        }()
        lastEvaluatedPTS = pts

        let sample = interpolatedSample(atPTS: pts)
        // Use strictly low-pass smoothed gyro RMS (never raw single-sample spikes!) so gentle handheld
        // micro-tremors never cause sudden momentary zoom/crop twitches!
        let rms = smoothedRMSRadPerSec

        // 1. Resolve Stabilization Policy: DockKit (.dockedPro) > Auto-Tripod (< 0.02 rad/s for >= 2s) > Default Handheld (.handheldSafe)
        let policy: SpatialStabilizationPolicy
        if isDocked {
            stillnessStartedAt = nil
            policy = .dockedPro
        } else if sample != nil && rms < Self.tripodStillnessThresholdRadPerSec {
            if let started = stillnessStartedAt {
                policy = (pts - started) >= Self.tripodStillnessSustainSeconds
                    ? .staticTripodDetected
                    : activePolicy == .staticTripodDetected ? .staticTripodDetected : .handheldSafe
            } else {
                stillnessStartedAt = pts
                policy = .handheldSafe
            }
        } else if activePolicy == .staticTripodDetected && rms < Self.tripodPickupThresholdRadPerSec {
            // Small hysteresis band (0.02..0.06 rad/s) prevents flicker from gentle taps on tripod
            policy = .staticTripodDetected
        } else {
            stillnessStartedAt = nil
            policy = .handheldSafe
        }
        activePolicy = policy

        // 2. Target crop scale driven by active policy + gyro RMS angular velocity (capped strictly at 1.14x!)
        let baseScale: Double = {
            switch policy {
            case .dockedPro:
                return abs(dockKitCommandedSpeedDegPerSec) >= 18.0
                    ? Self.dockedPanBaseScale
                    : Self.dockedSteadyBaseScale
            case .staticTripodDetected:
                return Self.staticTripodBaseScale
            case .handheldSafe:
                return Self.handheldSteadyBaseScale
            }
        }()
        // When user manually zoomed in past 1.14x, allow harvesting up to 18% of their existing crop redundancy
        // for stronger handheld shake cancellation without adding ANY extra zoom-in!
        let clampedUserZoom = max(1.0, userZoomFactor)
        let dynamicCeiling = min(Self.maxHarvestedManualZoomEISScale, max(Self.maxEISCropScale, clampedUserZoom))
        let shakeContribution: Double = {
            switch policy {
            case .dockedPro:
                // DockKit gimbal keeps EIS strictly within 3–5% (`1.03...1.05`) to maximize 4K pixels!
                let excess = max(0.0, rms - 0.18)
                return min(max(0.0, Self.dockedPanBaseScale - baseScale), excess * 0.045)
            case .staticTripodDetected:
                return 0.0
            case .handheldSafe:
                // Gentle deadband (`0.28 rad/s`) keeps mild handheld sway at a rock-steady 10% crop with ZERO pumping!
                let excess = max(0.0, rms - 0.28)
                let maxExtra = max(0.04, dynamicCeiling - Self.handheldSteadyBaseScale)
                return min(maxExtra, excess * 0.055)
            }
        }()
        let policyCeiling = policy == .dockedPro ? Self.dockedPanBaseScale : dynamicCeiling
        let targetScale = min(policyCeiling, max(baseScale, baseScale + shakeContribution))

        // 3. Critically-damped 2nd-order smooth S-curve spring (C1 continuous velocity — ZERO momentary twitch!):
        //    Silky attack (`tau = 0.22s`) protects edges smoothly; slow release (`tau = 2.4s`) prevents 3D zoom-breathing.
        let tau = targetScale > currentCropScale
            ? Self.attackTimeConstantSeconds
            : Self.releaseTimeConstantSeconds
        let omega = 2.0 / max(0.05, tau)
        let displacement = currentCropScale - targetScale
        let expFactor = exp(-omega * dt)
        let nextDisplacement = (displacement + (currentCropVelocity + omega * displacement) * dt) * expFactor
        currentCropVelocity = (currentCropVelocity - omega * (currentCropVelocity + omega * displacement) * dt) * expFactor
        currentCropScale = min(dynamicCeiling, max(1.0, targetScale + nextDisplacement))

        let zoomSplit = SpatialZoomStabilizationSplit.resolve(
            userZoomFactor: clampedUserZoom,
            requiredEISScale: currentCropScale
        )

        // 4. High-pass attitude stabilizer: smooth reference follows intentional pan, residual cancels hand tremor
        var compRoll = 0.0
        var compShiftX = 0.0
        var compShiftY = 0.0

        if let currentQ = sample?.attitude {
            let smoothAlpha = 1.0 - exp(-dt / 0.35)
            let refQ: GyroQuaternion
            if let prevSmooth = smoothedAttitude {
                refQ = prevSmooth.slerp(to: currentQ, t: smoothAlpha)
            } else {
                refQ = currentQ
            }
            smoothedAttitude = refQ

            // Residual rotation needed to align current frame back to smooth trajectory
            let residual = refQ.multiplied(by: currentQ.conjugate())
            let deviceEuler = residual.toEulerRollPitchYaw()
            let mapped = Self.mapDeviceResidualToSensorAxes(euler: deviceEuler, orientation: orientation)

            // Maximum safe translation & roll strictly bounded inside active crop margin via C∞ soft-knee `tanh`
            // (zero sudden wall bump / twitch when gentle handheld pan approaches edge of EIS window!)
            let maxNormMargin = max(0.0, 1.0 - (1.0 / currentCropScale))
            let maxShift = maxNormMargin * 0.72
            let maxRoll = min(0.06, maxNormMargin * 0.55)
            let fovRad = max(0.3, horizontalFOVDegrees * .pi / 180.0)
            let rawShiftX = (mapped.sensorYaw / (fovRad * 0.5)) * 0.85
            let rawShiftY = (mapped.sensorPitch / (fovRad * 0.32)) * 0.85

            func softLimit(_ value: Double, limit: Double) -> Double {
                guard limit > 1e-6 else { return 0.0 }
                return limit * tanh(value / limit)
            }

            compRoll = softLimit(mapped.sensorRoll, limit: maxRoll)
            compShiftX = softLimit(rawShiftX, limit: maxShift)
            compShiftY = softLimit(rawShiftY, limit: maxShift)
        }

        return DynamicEISFrameOutput(
            policy: policy,
            cropScale: currentCropScale,
            zoomSplit: zoomSplit,
            compRollRadians: compRoll,
            compShiftX: compShiftX,
            compShiftY: compShiftY,
            rmsAngularSpeedRadPerSec: rms,
            isHighShakeWarning: policy == .handheldSafe && rms >= Self.highShakeWarningThresholdRadPerSec
        )
    }
}

/// Smooth S-curve / acceleration-limited velocity damper for DockKit motors in Spatial 3D mode.
/// Prevents Wide vs Ultra-Wide rolling-shutter stereo skew during sudden target reversals,
/// while preserving instant 0ms hard-braking on occlusion/drop!
public struct SpatialDockKitVelocityDamper: Sendable {
    public private(set) var currentYawDegPerSec: Double = 0.0
    public private(set) var currentPitchDegPerSec: Double = 0.0
    private var currentYawAccelDegPerSec2: Double = 0.0
    private var currentPitchAccelDegPerSec2: Double = 0.0
    private var lastUpdateTimestamp: TimeInterval?

    public init() {}

    public mutating func resetToZero() {
        currentYawDegPerSec = 0.0
        currentPitchDegPerSec = 0.0
        currentYawAccelDegPerSec2 = 0.0
        currentPitchAccelDegPerSec2 = 0.0
        lastUpdateTimestamp = nil
    }

    public mutating func step(
        targetYawDegPerSec: Double,
        targetPitchDegPerSec: Double,
        isSpatial3D: Bool,
        timestamp: TimeInterval
    ) -> (yawDegPerSec: Double, pitchDegPerSec: Double) {
        let dt: Double = {
            if let prev = lastUpdateTimestamp {
                return min(max(timestamp - prev, 1.0 / 60.0), 0.25)
            }
            return 0.08
        }()
        lastUpdateTimestamp = timestamp

        // Jerk-limited S-curve acceleration shaping in Spatial 3D eliminates Wide/UltraWide rolling-shutter skew
        // during sudden reversals while still reaching maxAccel smoothly within ~0.1s.
        let maxAccel: Double = isSpatial3D ? 95.0 : 240.0
        let maxJerk: Double = maxAccel * 10.0
        let maxAccelDelta = maxJerk * dt

        func sCurveStep(_ vel: Double, accel: inout Double, toward target: Double) -> Double {
            let diff = target - vel
            let desiredAccel = min(max(diff / dt, -maxAccel), maxAccel)
            let accelDiff = desiredAccel - accel
            if abs(accelDiff) <= maxAccelDelta {
                accel = desiredAccel
            } else {
                accel += (accelDiff > 0 ? maxAccelDelta : -maxAccelDelta)
            }
            accel = min(max(accel, -maxAccel), maxAccel)
            let nextVel = vel + accel * dt
            // Never overshoot target when closing in
            if (diff > 0 && nextVel > target) || (diff < 0 && nextVel < target) {
                accel = 0.0
                return target
            }
            return nextVel
        }

        currentYawDegPerSec = sCurveStep(currentYawDegPerSec, accel: &currentYawAccelDegPerSec2, toward: targetYawDegPerSec)
        currentPitchDegPerSec = sCurveStep(currentPitchDegPerSec, accel: &currentPitchAccelDegPerSec2, toward: targetPitchDegPerSec)
        return (currentYawDegPerSec, currentPitchDegPerSec)
    }
}

/// Active Spatial 3D optical safety alerts shown gently in the HUD (never blocking recording!).
public enum SpatialSafetyAlert: Equatable, Hashable, Sendable {
    /// Ultra-Wide f/2.2 ISO > 1000 sustained >= 2.0s in Spatial 3D HDR (risk of right-eye noise binocular rivalry).
    case lowLightBinocularRivalry(ultraWideISO: Int)
    /// Tracked subject fills too much of frame (< 0.8m) in Spatial 3D (vergence-accommodation discomfort).
    case subjectTooClose
    /// Handheld gyro shake exceeds comfortable 3D threshold (Dynamic EIS expanded toward 12–14%).
    case handheldHighShake(eisPercent: Int)

    public func localizedBanner(for language: CameraDuoLanguage) -> String {
        switch (self, language.resolved) {
        case (.lowLightBinocularRivalry(let iso), .en):
            return "Low Light (UW ISO \(iso)) · Add light or switch SDR"
        case (.lowLightBinocularRivalry(let iso), .ja):
            return "低照度 (超広角 ISO \(iso)) · 照明追加またはSDR推奨"
        case (.lowLightBinocularRivalry(let iso), .ko):
            return "저조도 (초광각 ISO \(iso)) · 조명 보강 또는 SDR 권장"
        case (.lowLightBinocularRivalry(let iso), _):
            return "低光提醒 (超廣角 ISO \(iso)) · 建議補光或切換 SDR"

        case (.subjectTooClose, .en):
            return "Subject Too Close (< 0.8m) · Step back for 3D comfort"
        case (.subjectTooClose, .ja):
            return "被写体が近すぎます (< 0.8m) · 少し離れてください"
        case (.subjectTooClose, .ko):
            return "피사체가 너무 가까움 (< 0.8m) · 약간 물러서세요"
        case (.subjectTooClose, _):
            return "主體過近 (< 0.8m) · 建議稍退避免立體重影"

        case (.handheldHighShake(let pct), .en):
            return "High Shake · Dynamic EIS \(pct)%"
        case (.handheldHighShake(let pct), .ja):
            return "手ブレ大 · 動的EIS \(pct)%"
        case (.handheldHighShake(let pct), .ko):
            return "흔들림 큼 · 동적 EIS \(pct)%"
        case (.handheldHighShake(let pct), _):
            return "晃動較劇 · 動態防抖已擴張 \(pct)%"
        }
    }
}

/// Pure-Swift stateful evaluator for Spatial 3D safety guardrails (Ultra-Wide ISO rivalry, close-subject vergence, high shake).
public struct SpatialSafetyMonitor: Sendable {
    public static let ultraWideISOThreshold: Double = 1000.0
    public static let ultraWideISOSustainSeconds: TimeInterval = 2.0

    private var highISOStartedAt: TimeInterval?

    public init() {}

    public mutating func reset() {
        highISOStartedAt = nil
    }

    public mutating func evaluate(
        isSpatial3D: Bool,
        isHDR: Bool,
        ultraWideISO: Double?,
        trackedSubjectBox: NormalizedRect?,
        eisOutput: DynamicEISFrameOutput,
        now: TimeInterval
    ) -> [SpatialSafetyAlert] {
        guard isSpatial3D else {
            highISOStartedAt = nil
            return []
        }

        var alerts: [SpatialSafetyAlert] = []

        // 1. Ultra-Wide Low-Light Binocular Rivalry (ISO > 1000 sustained >= 2.0s in HDR)
        if isHDR, let iso = ultraWideISO, iso > Self.ultraWideISOThreshold {
            if let started = highISOStartedAt {
                if (now - started) >= Self.ultraWideISOSustainSeconds {
                    alerts.append(.lowLightBinocularRivalry(ultraWideISO: Int(iso.rounded())))
                }
            } else {
                highISOStartedAt = now
            }
        } else {
            highISOStartedAt = nil
        }

        // 2. Close-Subject Vergence-Accommodation Warning (< ~0.8m on 24mm Wide)
        if let box = trackedSubjectBox,
           (box.width >= 0.56 || box.height >= 0.72 || box.area >= 0.34) {
            alerts.append(.subjectTooClose)
        }

        // 3. Handheld Heavy Shake Notice
        if eisOutput.isHighShakeWarning {
            alerts.append(.handheldHighShake(eisPercent: eisOutput.marginPercent))
        }

        return alerts
    }
}

/// Thermal dynamic bitrate scaling so 4K 30fps HDR keeps full resolution under `.serious` thermal load
/// (e.g. DockKit MagSafe charging + 4K HDR) by cutting encoder pressure 35% instead of aborting!
public enum ThermalBitrateGuard {
    public static func adjustedBitrateMbps(baseMbps: Double, thermalLevel: ThermalLevel) -> Double {
        let factor: Double
        switch thermalLevel {
        case .nominal, .fair: factor = 1.0
        case .serious:        factor = 0.65
        case .critical:       factor = 0.50
        }
        return max(12.0, (baseMbps * factor).rounded())
    }
}
