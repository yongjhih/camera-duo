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

    /// Corresponding `AVCaptureConnection.videoRotationAngle` (degrees clockwise) for back cameras.
    public var backCameraVideoRotationAngle: Double {
        switch self {
        case .landscapeLeft: return 0
        case .portrait: return 90
        case .landscapeRight: return 180
        case .portraitUpsideDown: return 270
        }
    }

    /// Smooth SwiftUI HUD control icon rotation angle (degrees) when the iPhone camera preview
    /// remains locked to a portrait window (Apple Native Camera & Spatialify UX).
    public var portraitWindowHUDRotationDegrees: Double {
        switch self {
        case .portrait: return 0
        case .landscapeLeft: return 90
        case .landscapeRight: return -90
        case .portraitUpsideDown: return 180
        }
    }
}

/// Normalized gravity vector sampled from CoreMotion accelerometer (`g` units).
public struct GravityVector: Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let z: Double

    public init(x: Double, y: Double, z: Double) {
        self.x = x
        self.y = y
        self.z = z
    }
}

/// Deterministic multi-sensor orientation resolver that accurately detects physical landscape
/// posture even when iOS Portrait Orientation Lock is enabled or the phone is tilted flat.
public enum OrientationResolver {
    /// Maps `UIInterfaceOrientation` (which swaps left/right relative to `UIDeviceOrientation` on iOS)
    /// into physical `DeviceOrientation` so `backCameraVideoRotationAngle` is never inverted 180° upside down.
    public static func fromUIInterfaceOrientation(
        isLandscapeLeft: Bool = false,
        isLandscapeRight: Bool = false,
        isPortrait: Bool = false,
        isPortraitUpsideDown: Bool = false
    ) -> DeviceOrientation? {
        if isLandscapeRight { return .landscapeLeft }   // Dynamic Island left -> sensor native 0°
        if isLandscapeLeft { return .landscapeRight }   // Dynamic Island right -> sensor 180°
        if isPortrait { return .portrait }              // 90°
        if isPortraitUpsideDown { return .portraitUpsideDown } // 270°
        return nil
    }

    public static func resolve(
        gravity: GravityVector? = nil,
        interfaceOrientation: DeviceOrientation? = nil,
        viewportIsLandscape: Bool = false,
        deviceOrientation: DeviceOrientation? = nil,
        previous: DeviceOrientation = .landscapeLeft
    ) -> DeviceOrientation {
        // 1. If the iOS window scene or SwiftUI viewport is already laid out in landscape,
        //    trust that immediately so recording is never falsely blocked.
        if let iface = interfaceOrientation, iface.isHorizontalStereoAligned {
            return iface
        }
        if viewportIsLandscape {
            if let dev = deviceOrientation, dev.isHorizontalStereoAligned {
                return dev
            }
            return previous.isHorizontalStereoAligned ? previous : .landscapeLeft
        }

        // 2. Physical accelerometer gravity vector — works even when Portrait Orientation Lock is ON!
        if let g = gravity {
            if abs(g.z) < 0.85 {
                if abs(g.x) >= 0.42 && abs(g.x) >= abs(g.y) {
                    return g.x < 0 ? .landscapeLeft : .landscapeRight
                }
                if abs(g.y) >= 0.55 && abs(g.y) > abs(g.x) {
                    return g.y > 0 ? .portraitUpsideDown : .portrait
                }
            } else {
                // Held flat (tabletop / overhead): preserve last orientation rather than flipping.
                return previous
            }
        }

        // 3. Explicit UIDeviceOrientation signal (when available and non-flat/non-unknown).
        if let dev = deviceOrientation {
            return dev
        }

        // 4. Interface orientation fallback if known, otherwise preserve previous.
        return interfaceOrientation ?? previous
    }
}

/// Real-time optical spirit-level reading mirroring Apple's native iPhone Camera horizon level.
public struct HorizonLevelReading: Equatable, Sendable {
    /// Roll tilt away from true horizontal in degrees (`-45...45`). Zero means perfectly level.
    public let rollDegrees: Double
    /// True when within ±1.0° of perfect horizontal alignment (snaps to yellow + haptic tick).
    public let isLevel: Bool
    /// True when phone is held flat pointing straight down/up (`|gravity.z| >= 0.85`).
    public let isTopDownFlat: Bool
    /// Normalized X/Y offset (`-1...1`) for the twin-crosshair top-down level indicator.
    public let topDownOffsetX: Double
    public let topDownOffsetY: Double

    public init(
        rollDegrees: Double = 0,
        isLevel: Bool = true,
        isTopDownFlat: Bool = false,
        topDownOffsetX: Double = 0,
        topDownOffsetY: Double = 0
    ) {
        self.rollDegrees = rollDegrees
        self.isLevel = isLevel
        self.isTopDownFlat = isTopDownFlat
        self.topDownOffsetX = topDownOffsetX
        self.topDownOffsetY = topDownOffsetY
    }

    public static let level = HorizonLevelReading()

    public static func compute(
        gravity: GravityVector,
        orientation: DeviceOrientation
    ) -> HorizonLevelReading {
        let isFlat = abs(gravity.z) >= 0.85
        if isFlat {
            let ox = min(max(gravity.x * 2.5, -1.0), 1.0)
            let oy = min(max(gravity.y * 2.5, -1.0), 1.0)
            let flatLevel = hypot(gravity.x, gravity.y) <= 0.035
            return HorizonLevelReading(
                rollDegrees: 0,
                isLevel: flatLevel,
                isTopDownFlat: true,
                topDownOffsetX: ox,
                topDownOffsetY: oy
            )
        }

        // Compute roll relative to the active UI/device orientation so 0° is always level.
        let angleRad: Double
        switch orientation {
        case .landscapeLeft:
            // Gravity points along -x when level in landscapeLeft
            angleRad = atan2(gravity.y, -gravity.x)
        case .landscapeRight:
            // Gravity points along +x when level in landscapeRight
            angleRad = atan2(-gravity.y, gravity.x)
        case .portrait:
            // Gravity points along -y when level in portrait
            angleRad = atan2(gravity.x, -gravity.y)
        case .portraitUpsideDown:
            angleRad = atan2(-gravity.x, gravity.y)
        }

        let deg = min(max(angleRad * 180.0 / .pi, -45.0), 45.0)
        return HorizonLevelReading(
            rollDegrees: deg,
            isLevel: abs(deg) <= 1.0,
            isTopDownFlat: false,
            topDownOffsetX: 0,
            topDownOffsetY: 0
        )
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
    case paused(startedAt: TimeInterval, pausedAt: TimeInterval)
    case finishing
    case failed(String)

    public var isRecording: Bool {
        if case .recording = self { return true }
        return false
    }

    public var isPaused: Bool {
        if case .paused = self { return true }
        return false
    }

    /// True whenever a recording session is open (either actively writing frames or paused).
    public var isRecordingOrPaused: Bool {
        isRecording || isPaused
    }
}

/// Pure-Swift deterministic state machine coordinating spatial capture guardrails and telemetry.
public struct RecordingSessionController: Equatable, Sendable {
    public private(set) var phase: RecordingPhase = .idle
    public private(set) var activeProfile: SpatialCaptureProfile
    public private(set) var calibration: StereoCalibrationProfile
    public private(set) var orientation: DeviceOrientation = .landscapeLeft
    public private(set) var zoomFactor: Double = 1.0
    /// Latched at `startRecording()` so a 2D recording started at e.g. 2× never flips to 3D or locks zoom
    /// if the user zooms through 1× down to 0.5× mid-recording!
    public private(set) var activeRecordingIsSpatial3D: Bool?
    public private(set) var thermalLevel: ThermalLevel = .nominal
    public private(set) var capabilities: DeviceCapabilities
    public private(set) var warnings: Set<RecordingGuardrailWarning> = []
    public private(set) var lastElapsedSeconds: TimeInterval = 0
    public private(set) var accumulatedPausedSeconds: TimeInterval = 0
    public var allowPortrait2DFallback: Bool

    /// True when the active zoom factor is at native `1.0×` stereo baseline:
    /// Landscape at `1.0×` captures 3D Spatial Video/Photo; zooming to `0.5× / 2× / 3×`
    /// seamlessly switches to 2D on both Route A and Route B.
    public var isZoomSpatialEligible: Bool {
        abs(zoomFactor - 1.0) <= 0.02
    }

    /// True when held horizontally (Landscape stereo baseline) at a stereo-eligible zoom factor to capture
    /// true 3D Spatial Video/Photo; False in Portrait OR when zoomed away from Spatial focal lengths (2D fallback).
    /// While actively recording/paused, preserves the latched 2D/3D mode of the in-progress clip.
    public var isCapturingSpatial3D: Bool {
        if phase.isRecordingOrPaused, let latched = activeRecordingIsSpatial3D {
            return latched
        }
        return orientation.isHorizontalStereoAligned && isZoomSpatialEligible
    }

    public init(
        profile: SpatialCaptureProfile = .routeB4K30HDR,
        calibration: StereoCalibrationProfile = .iPhone15ProDefault,
        capabilities: DeviceCapabilities = .iPhone15ProIOS18,
        allowPortrait2DFallback: Bool = true
    ) {
        self.activeProfile = profile
        self.calibration = calibration
        self.capabilities = capabilities
        self.allowPortrait2DFallback = allowPortrait2DFallback
        reconcileRouteAndWarnings()
    }

    public mutating func selectProfile(_ profile: SpatialCaptureProfile) {
        guard !phase.isRecordingOrPaused else { return }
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

    public mutating func updateZoomFactor(_ zoom: Double) {
        self.zoomFactor = zoom
    }

    public mutating func updateThermalLevel(_ level: ThermalLevel, now: TimeInterval = 0) {
        self.thermalLevel = level
        reconcileRouteAndWarnings()
        // Match Apple Native Camera: warn & reduce thermal load on `.critical`, NEVER hard-block or
        // forcibly abort the user's take (iOS itself handles true hardware thermal shutdown if ever needed).
        if level == .critical {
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
    /// In Landscape, records true 3D Spatial MV-HEVC; in Portrait (when `allowPortrait2DFallback` is true),
    /// seamlessly captures standard 2D Video without blocking the shutter.
    public var canStartRecording: Bool {
        guard phase == .idle else { return false }
        guard orientation.isHorizontalStereoAligned || allowPortrait2DFallback else { return false }
        let estimate = StorageEstimator.estimate(
            profile: activeProfile,
            durationSeconds: 10,
            availableStorageBytes: capabilities.availableStorageBytes
        )
        guard estimate.maxMinutesForAvailableStorage > 0.25 else { return false }

        if !orientation.isHorizontalStereoAligned && allowPortrait2DFallback {
            // Standard 2D Portrait video only needs a camera & storage (does not require MV-HEVC stereo)
            return capabilities.supportsMultiCam || capabilities.supportsNativeSpatialAPI || capabilities.iosMajorVersion >= 17
        }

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
        accumulatedPausedSeconds = 0
        activeRecordingIsSpatial3D = orientation.isHorizontalStereoAligned && isZoomSpatialEligible
        phase = .recording(startedAt: now)
        return true
    }

    /// Pauses an active recording without closing the `.mov` file, freezing elapsed duration.
    @discardableResult
    public mutating func pauseRecording(at now: TimeInterval) -> Bool {
        guard case .recording(let startedAt) = phase else { return false }
        lastElapsedSeconds = max(0, now - startedAt - accumulatedPausedSeconds)
        phase = .paused(startedAt: startedAt, pausedAt: now)
        return true
    }

    /// Resumes a paused recording, accumulating the paused gap so elapsed time stays continuous.
    @discardableResult
    public mutating func resumeRecording(at now: TimeInterval) -> Bool {
        guard case .paused(let startedAt, let pausedAt) = phase else { return false }
        accumulatedPausedSeconds += max(0, now - pausedAt)
        phase = .recording(startedAt: startedAt)
        return true
    }

    /// Transitions an active or paused recording into `.finishing` and records elapsed duration.
    @discardableResult
    public mutating func stopRecording(at now: TimeInterval) -> TimeInterval {
        switch phase {
        case .recording(let startedAt):
            lastElapsedSeconds = max(0, now - startedAt - accumulatedPausedSeconds)
            activeRecordingIsSpatial3D = nil
            phase = .finishing
            return lastElapsedSeconds
        case .paused(let startedAt, let pausedAt):
            lastElapsedSeconds = max(0, pausedAt - startedAt - accumulatedPausedSeconds)
            activeRecordingIsSpatial3D = nil
            phase = .finishing
            return lastElapsedSeconds
        default:
            return lastElapsedSeconds
        }
    }

    public mutating func completeFinishing() {
        if phase == .finishing {
            activeRecordingIsSpatial3D = nil
            phase = .idle
        }
    }

    public mutating func fail(reason: String) {
        activeRecordingIsSpatial3D = nil
        phase = .failed(reason)
    }

    public mutating func resetAfterError() {
        if case .failed = phase {
            activeRecordingIsSpatial3D = nil
            phase = .idle
            reconcileRouteAndWarnings()
        }
    }

    public func elapsedSeconds(at now: TimeInterval) -> TimeInterval {
        switch phase {
        case .recording(let startedAt):
            return max(0, now - startedAt - accumulatedPausedSeconds)
        case .paused(let startedAt, let pausedAt):
            return max(0, pausedAt - startedAt - accumulatedPausedSeconds)
        default:
            return lastElapsedSeconds
        }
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

        if !orientation.isHorizontalStereoAligned && !allowPortrait2DFallback {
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

/// Pure-Swift deterministic video/audio timestamp offset calculator across Pause -> Resume cycles.
/// Guarantees strictly increasing video and audio PTS so `AVAssetWriter` NEVER fails with duplicate PTS
/// (`-11800 / -16364`) even after multiple pause/photo/resume cycles.
public struct PauseResumeTimelineAdjuster: Sendable, Equatable {
    public let nominalFrameDurationSeconds: Double
    public private(set) var isPaused: Bool = false
    private var pausePendingResumeSync: Bool = false
    public private(set) var sessionStartPTS: Double?
    public private(set) var lastRawVideoPTS: Double?
    public private(set) var lastAppendedVideoPTS: Double?
    public private(set) var lastAppendedAudioPTS: Double?
    public private(set) var accumulatedPausedOffset: Double = 0

    public init(frameRate: Int) {
        self.nominalFrameDurationSeconds = 1.0 / Double(max(1, frameRate))
    }

    public mutating func pause() {
        guard !isPaused else { return }
        isPaused = true
        pausePendingResumeSync = true
    }

    public mutating func resume() {
        isPaused = false
    }

    /// Returns the strictly increasing adjusted video PTS to append, or `nil` if paused / duplicate raw frame.
    public mutating func nextVideoPTS(forRawPTS rawPTS: Double) -> Double? {
        guard rawPTS.isFinite else { return nil }
        if isPaused {
            pausePendingResumeSync = true
            return nil
        }
        if let lastRaw = lastRawVideoPTS, rawPTS <= lastRaw {
            return nil
        }
        if pausePendingResumeSync {
            if let lastAppended = lastAppendedVideoPTS {
                let desiredNext = lastAppended + nominalFrameDurationSeconds
                let newOffset = rawPTS - desiredNext
                if newOffset > accumulatedPausedOffset {
                    accumulatedPausedOffset = newOffset
                }
            }
            pausePendingResumeSync = false
        }
        var adjusted = rawPTS - accumulatedPausedOffset
        if let lastAppended = lastAppendedVideoPTS, adjusted <= lastAppended {
            let bumped = lastAppended + nominalFrameDurationSeconds
            let extraOffset = rawPTS - bumped
            if extraOffset > accumulatedPausedOffset {
                accumulatedPausedOffset = extraOffset
            }
            adjusted = bumped
        }
        if sessionStartPTS == nil {
            sessionStartPTS = adjusted
        }
        lastRawVideoPTS = rawPTS
        lastAppendedVideoPTS = adjusted
        return adjusted
    }

    /// Returns the strictly increasing adjusted audio PTS to append, or `nil` if paused / before session start / overlapping.
    public mutating func nextAudioPTS(forRawPTS rawPTS: Double) -> Double? {
        guard rawPTS.isFinite,
              let sessionStart = sessionStartPTS,
              !isPaused,
              !pausePendingResumeSync
        else {
            return nil
        }
        let shifted = rawPTS - accumulatedPausedOffset
        guard shifted >= sessionStart else { return nil }
        if let lastAudio = lastAppendedAudioPTS, shifted <= lastAudio {
            return nil
        }
        lastAppendedAudioPTS = shifted
        return shifted
    }
}
