import Foundation

/// Physical device orientation for stereo baseline alignment.
public enum DeviceOrientation: String, Codable, Sendable {
    case portrait
    case portraitUpsideDown
    case landscapeLeft
    case landscapeRight

    /// iPhone 15 Pro's Wide and Ultra-Wide lenses align horizontally only in landscape orientation.
    public var isHorizontalStereoAligned: Bool {
        self == .landscapeLeft || self == .landscapeRight
    }
}

/// Thermal state abstraction mirroring `ProcessInfo.ThermalState`.
public enum ThermalLevel: Int, Comparable, Codable, Sendable {
    case nominal = 0
    case fair = 1
    case serious = 2
    case critical = 3

    public static func < (lhs: ThermalLevel, rhs: ThermalLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .nominal: return "Nominal"
        case .fair: return "Warm"
        case .serious: return "Hot"
        case .critical: return "Critical"
        }
    }
}

/// Hardware & OS capabilities probed from the device.
public struct DeviceCapabilities: Equatable, Sendable {
    public let iosMajorVersion: Int
    public let supportsMultiCam: Bool
    public let supportsMVHEVCHardwareEncode: Bool
    public let supportsNativeSpatialAPI: Bool
    public let availableStorageBytes: UInt64

    public init(
        iosMajorVersion: Int,
        supportsMultiCam: Bool,
        supportsMVHEVCHardwareEncode: Bool,
        supportsNativeSpatialAPI: Bool,
        availableStorageBytes: UInt64
    ) {
        self.iosMajorVersion = iosMajorVersion
        self.supportsMultiCam = supportsMultiCam
        self.supportsMVHEVCHardwareEncode = supportsMVHEVCHardwareEncode
        self.supportsNativeSpatialAPI = supportsNativeSpatialAPI
        self.availableStorageBytes = availableStorageBytes
    }

    public static let iPhone15ProIOS18 = DeviceCapabilities(
        iosMajorVersion: 18,
        supportsMultiCam: true,
        supportsMVHEVCHardwareEncode: true,
        supportsNativeSpatialAPI: true,
        availableStorageBytes: 64_000_000_000
    )

    public static let iPhone15ProIOS17 = DeviceCapabilities(
        iosMajorVersion: 17,
        supportsMultiCam: true,
        supportsMVHEVCHardwareEncode: true,
        supportsNativeSpatialAPI: false,
        availableStorageBytes: 64_000_000_000
    )
}

/// Actionable warnings surfaced to the HUD.
public enum RecordingGuardrailWarning: String, Equatable, Hashable, Sendable {
    case portraitOrientationBlocked
    case thermalWarning
    case thermalCriticalStop
    case lowStorageWarning
    case routeAFallbackToRouteB
    case mvhevcUnsupported
    case multiCamUnsupported

    public var message: String {
        switch self {
        case .portraitOrientationBlocked:
            return "Rotate iPhone to landscape for horizontal stereo baseline."
        case .thermalWarning:
            return "Device is warm. Consider keeping 4K HDR clips under 5 minutes."
        case .thermalCriticalStop:
            return "Thermal limit reached — recording stopped to protect hardware."
        case .lowStorageWarning:
            return "Less than 2 minutes of recording storage remaining."
        case .routeAFallbackToRouteB:
            return "Route A requires iOS 18+. Switched automatically to Route B Multi-Cam."
        case .mvhevcUnsupported:
            return "Hardware MV-HEVC encoding is unavailable on this device."
        case .multiCamUnsupported:
            return "Simultaneous dual-camera capture is unavailable on this device."
        }
    }
}

/// Lifecycle phases of a spatial video capture session.
public enum RecordingPhase: Equatable, Sendable {
    case idle
    case preparing
    case recording(startedAt: TimeInterval)
    case finishing
    case failed(String)

    public var isRecording: Bool {
        if case .recording = self { return true }
        return false
    }
}

/// Pure-Swift deterministic state machine coordinating spatial capture guardrails and telemetry.
public struct RecordingSessionController: Equatable, Sendable {
    public private(set) var phase: RecordingPhase = .idle
    public private(set) var activeProfile: SpatialCaptureProfile
    public private(set) var calibration: StereoCalibrationProfile
    public private(set) var orientation: DeviceOrientation = .landscapeLeft
    public private(set) var thermalLevel: ThermalLevel = .nominal
    public private(set) var capabilities: DeviceCapabilities
    public private(set) var warnings: Set<RecordingGuardrailWarning> = []
    public private(set) var lastElapsedSeconds: TimeInterval = 0

    public init(
        profile: SpatialCaptureProfile = .routeB4K30HDR,
        calibration: StereoCalibrationProfile = .iPhone15ProDefault,
        capabilities: DeviceCapabilities = .iPhone15ProIOS18
    ) {
        self.activeProfile = profile
        self.calibration = calibration
        self.capabilities = capabilities
        reconcileRouteAndWarnings()
    }

    public mutating func selectProfile(_ profile: SpatialCaptureProfile) {
        guard !phase.isRecording else { return }
        activeProfile = profile
        reconcileRouteAndWarnings()
    }

    public mutating func updateCalibration(_ calibration: StereoCalibrationProfile) {
        self.calibration = calibration
    }

    public mutating func updateOrientation(_ orientation: DeviceOrientation) {
        self.orientation = orientation
        reconcileRouteAndWarnings()
    }

    public mutating func updateThermalLevel(_ level: ThermalLevel, now: TimeInterval = 0) {
        self.thermalLevel = level
        reconcileRouteAndWarnings()
        if level == .critical, case .recording(let startedAt) = phase {
            lastElapsedSeconds = max(0, now - startedAt)
            phase = .finishing
            warnings.insert(.thermalCriticalStop)
        }
    }

    public mutating func updateAvailableStorage(_ bytes: UInt64) {
        capabilities = DeviceCapabilities(
            iosMajorVersion: capabilities.iosMajorVersion,
            supportsMultiCam: capabilities.supportsMultiCam,
            supportsMVHEVCHardwareEncode: capabilities.supportsMVHEVCHardwareEncode,
            supportsNativeSpatialAPI: capabilities.supportsNativeSpatialAPI,
            availableStorageBytes: bytes
        )
        reconcileRouteAndWarnings()
    }

    /// Evaluates whether recording can safely begin right now.
    public var canStartRecording: Bool {
        guard phase == .idle else { return false }
        guard orientation.isHorizontalStereoAligned else { return false }
        guard thermalLevel < .critical else { return false }
        let estimate = StorageEstimator.estimate(
            profile: activeProfile,
            durationSeconds: 10,
            availableStorageBytes: capabilities.availableStorageBytes
        )
        guard estimate.maxMinutesForAvailableStorage > 0.25 else { return false }

        switch activeProfile.route {
        case .routeANativeAPI:
            return capabilities.supportsNativeSpatialAPI && capabilities.iosMajorVersion >= 18
        case .routeBCustomMultiCam:
            return capabilities.supportsMultiCam && capabilities.supportsMVHEVCHardwareEncode
        }
    }

    /// Attempts to begin recording at timestamp `now`.
    @discardableResult
    public mutating func startRecording(at now: TimeInterval) -> Bool {
        reconcileRouteAndWarnings()
        guard canStartRecording else { return false }
        lastElapsedSeconds = 0
        phase = .recording(startedAt: now)
        return true
    }

    /// Transitions an active recording into `.finishing` and records elapsed duration.
    @discardableResult
    public mutating func stopRecording(at now: TimeInterval) -> TimeInterval {
        guard case .recording(let startedAt) = phase else { return lastElapsedSeconds }
        lastElapsedSeconds = max(0, now - startedAt)
        phase = .finishing
        return lastElapsedSeconds
    }

    public mutating func completeFinishing() {
        if phase == .finishing {
            phase = .idle
        }
    }

    public mutating func fail(reason: String) {
        phase = .failed(reason)
    }

    public mutating func resetAfterError() {
        if case .failed = phase {
            phase = .idle
            reconcileRouteAndWarnings()
        }
    }

    public func elapsedSeconds(at now: TimeInterval) -> TimeInterval {
        if case .recording(let startedAt) = phase {
            return max(0, now - startedAt)
        }
        return lastElapsedSeconds
    }

    public func currentStorageEstimate(at now: TimeInterval) -> StorageEstimate {
        StorageEstimator.estimate(
            profile: activeProfile,
            durationSeconds: elapsedSeconds(at: now),
            availableStorageBytes: capabilities.availableStorageBytes
        )
    }

    private mutating func reconcileRouteAndWarnings() {
        warnings.removeAll()

        if activeProfile.route == .routeANativeAPI &&
            (!capabilities.supportsNativeSpatialAPI || capabilities.iosMajorVersion < 18) {
            if capabilities.supportsMultiCam && capabilities.supportsMVHEVCHardwareEncode {
                activeProfile = .routeB4K30HDR
                warnings.insert(.routeAFallbackToRouteB)
            }
        }

        if activeProfile.route == .routeBCustomMultiCam {
            if !capabilities.supportsMultiCam {
                warnings.insert(.multiCamUnsupported)
            }
            if !capabilities.supportsMVHEVCHardwareEncode {
                warnings.insert(.mvhevcUnsupported)
            }
        }

        if !orientation.isHorizontalStereoAligned {
            warnings.insert(.portraitOrientationBlocked)
        }

        if thermalLevel == .serious {
            warnings.insert(.thermalWarning)
        } else if thermalLevel == .critical {
            warnings.insert(.thermalCriticalStop)
        }

        let est = StorageEstimator.estimate(
            profile: activeProfile,
            durationSeconds: 0,
            availableStorageBytes: capabilities.availableStorageBytes
        )
        if est.maxMinutesForAvailableStorage < 2.0 {
            warnings.insert(.lowStorageWarning)
        }
    }
}
