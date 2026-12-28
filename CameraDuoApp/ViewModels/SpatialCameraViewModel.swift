import AVFoundation
import Combine
import CoreMotion
import Foundation
import ImageIO
import LocalAuthentication
import Security
import CameraDuoCore
import SwiftUI
import UIKit
import VideoToolbox

public struct LatestCapturedMedia: Identifiable {
    public let id: UUID
    public let url: URL
    public let isVideo: Bool
    public let createdAt: Date
    public let thumbnail: UIImage?
    public let verificationBadge: String
    public let clip: RecordedSpatialClip?

    public init(
        id: UUID = UUID(),
        url: URL,
        isVideo: Bool,
        createdAt: Date = Date(),
        thumbnail: UIImage?,
        verificationBadge: String,
        clip: RecordedSpatialClip? = nil
    ) {
        self.id = id
        self.url = url
        self.isVideo = isVideo
        self.createdAt = createdAt
        self.thumbnail = thumbnail
        self.verificationBadge = verificationBadge
        self.clip = clip
    }
}

public struct RecordedSpatialClip: Identifiable, Hashable {
    public let id: UUID
    public let url: URL
    public let createdAt: Date
    public let profile: SpatialCaptureProfile
    public let descriptor: MVHEVCDescriptor
    public let durationSeconds: TimeInterval

    public var filename: String { url.lastPathComponent }

    public var fileSizeBytes: UInt64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return UInt64(values?.fileSize ?? 0)
    }
}

/// Dedicated lightweight observable store for 15–25 Hz moving tracking reticles so
/// box coordinate updates NEVER trigger full `CameraStudioView` Liquid Glass HUD re-renders!
@MainActor
public final class TrackingOverlayStore: ObservableObject {
    @Published public var isEnabled: Bool = false
    @Published public var isUserPinned: Bool = false
    @Published public var isReacquiring: Bool = false
    @Published public var activeTarget: DetectedSubject?
    @Published public var detectedSubjects: [DetectedSubject] = []
}

/// Lock-protected snapshot read directly on `videoQueue` so 30fps preview frames
/// never spam `Task { @MainActor }` hops just to dispatch Vision tracking!
private struct VisionDispatchConfig: Sendable {
    var isTrackingEnabled: Bool = false
    var isFakeCameraActive: Bool = false
    var fakeCameraUseRealVisionPipeline: Bool = false
    var enabledCategories: Set<TrackableSubjectCategory> = Set(TrackableSubjectCategory.allCases)
    var previewRotationAngle: CGFloat = 90
    var viewportSize: CGSize = .zero
    var skipBackgroundDiscoveryWhenPinned: Bool = true
    var isThermallyThrottled: Bool = false
    var rightEyeCropScale: Double = StereoCalibrationProfile.iPhone15ProDefault.ultraWideCropScale
}

@MainActor
public final class SpatialCameraViewModel: ObservableObject {
    @Published public var sessionController: RecordingSessionController
    @Published public var viewfinderTools = ViewfinderToolsState()
    @Published public var cinemaControls = CinemaProControlsState()

    /// Lightweight store observed ONLY by the tracking reticle overlay (zero button/HUD re-render lag!).
    public let trackingOverlayStore = TrackingOverlayStore()
    private var _subjectTracker = SubjectTrackerState()
    public var subjectTracker: SubjectTrackerState {
        get { _subjectTracker }
        set {
            let old = _subjectTracker
            let hudChanged =
                old.isEnabled != newValue.isEnabled
                || old.isUserPinned != newValue.isUserPinned
                || old.autoFollowDockKit != newValue.autoFollowDockKit
                || old.autoZoomEnabled != newValue.autoZoomEnabled
                || old.enabledCategories != newValue.enabledCategories
                || old.activeTarget?.id != newValue.activeTarget?.id
                || old.activeTarget?.regionKind != newValue.activeTarget?.regionKind
                || (old.activeTarget == nil) != (newValue.activeTarget == nil)
            if hudChanged {
                objectWillChange.send()
            }
            _subjectTracker = newValue
            syncTrackingOverlayAndVisionConfig()
        }
    }

    private let visionConfigLock = NSLock()
    private nonisolated(unsafe) var visionDispatchConfig = VisionDispatchConfig()

    private func syncTrackingOverlayAndVisionConfig() {
        let t = _subjectTracker
        // Skip 25Hz SwiftUI box publishing while OLED AOD blackout is active so LTPO ProMotion
        // stays strictly at 1Hz UI commit cadence (Vision tracking & AF/AE continue 100% live!).
        if !isPreviewLayerHiddenForPowerSaving {
            if trackingOverlayStore.isEnabled != t.isEnabled {
                trackingOverlayStore.isEnabled = t.isEnabled
            }
            if trackingOverlayStore.isUserPinned != t.isUserPinned {
                trackingOverlayStore.isUserPinned = t.isUserPinned
            }
            if trackingOverlayStore.isReacquiring != t.isReacquiring {
                trackingOverlayStore.isReacquiring = t.isReacquiring
            }
            if trackingOverlayStore.activeTarget != t.activeTarget {
                trackingOverlayStore.activeTarget = t.activeTarget
            }
            if trackingOverlayStore.detectedSubjects != t.detectedSubjects {
                trackingOverlayStore.detectedSubjects = t.detectedSubjects
            }
        }
        let thermallyWarm = (sessionController.thermalLevel == .serious || sessionController.thermalLevel == .critical)
        visionConfigLock.lock()
        visionDispatchConfig = VisionDispatchConfig(
            isTrackingEnabled: t.isEnabled,
            isFakeCameraActive: isFakeCameraActive,
            fakeCameraUseRealVisionPipeline: fakeCameraUseRealVisionPipeline,
            enabledCategories: t.enabledCategories,
            previewRotationAngle: previewVideoRotationAngle,
            viewportSize: lastViewportSize,
            skipBackgroundDiscoveryWhenPinned: !t.autoZoomEnabled,
            isThermallyThrottled: thermallyWarm,
            rightEyeCropScale: calibration.ultraWideCropScale
        )
        visionConfigLock.unlock()
    }

    private nonisolated func snapshotVisionDispatchConfig() -> VisionDispatchConfig {
        visionConfigLock.lock()
        defer { visionConfigLock.unlock() }
        return visionDispatchConfig
    }
    @Published public private(set) var isFakeCameraActive: Bool = false
    /// When `true`, `FakeCameraCaptureEngine` pixel buffers are routed directly through the REAL
    /// `VisionSubjectDetector` (`CNObjectTracker` + `ViTTrack` + `CinematicTrackingGate`) instead of
    /// short-circuiting with hardcoded synthetic bounding boxes — enabling true end-to-end tracking self-tests!
    public var fakeCameraUseRealVisionPipeline: Bool = false {
        didSet { syncTrackingOverlayAndVisionConfig() }
    }
    /// Telemetry counter incremented every time `VisionSubjectDetector` triggers an instant DockKit velocity brake
    /// (occlusion / offscreen drop / anti-hijack). Used by automated E2E tests to verify zero-overshoot braking!
    public private(set) var trackingBrakeEventCount: Int = 0
    /// True while Apple Cinematic-style transient occlusion AF freeze is holding hardware lens position
    /// so passing hands/obstacles never cause focus hunting to the background wall (auto-releases <= 1.25s).
    public private(set) var isOcclusionFocusFrozen: Bool = false
    public private(set) var occlusionFocusFreezeCount: Int = 0
    private var occlusionFocusFreezeTask: Task<Void, Never>?
    @Published public private(set) var fakeCameraPreviewImage: UIImage?
    /// Frosted freeze-frame snapshot displayed over `AVCaptureVideoPreviewLayer` during camera
    /// reconfiguration (e.g. Portrait 2D <-> Landscape Spatial 3D or Route A <-> B) to eliminate any black blink!
    @Published public private(set) var previewTransitionSnapshot: UIImage?
    /// Optical scale target (`0.90...1.15`) animated during camera mode / orientation transitions
    /// so the freeze-frame smoothly scales toward the destination FOV while cross-dissolving!
    @Published public private(set) var previewTransitionScale: CGFloat = 1.0
    private var previewTransitionDismissTask: Task<Void, Never>?
    private var routeASpatialArmTask: Task<Void, Never>?
    private var lastAppliedRouteASpatialEnabled: Bool?
    /// Lazy unlock flag: stays `false` at default 1x so Portrait 1x <-> Landscape Spatial 1x rotation
    /// NEVER triggers AVFoundation `beginConfiguration()` (100% silky live rotation + 0% record zoom-out!).
    /// Flips to `true` lazily the moment the user requests non-1x zoom (0.5x/2x/3x) or Photo mode!
    private var hasUnlockedRouteAZoomInNonSpatial: Bool = false
    @Published public private(set) var liveAudioLevelDB: Double = -60.0
    @Published public var previewMode: StereoPreviewMode = .sideBySide
    @Published public var bitrateMbps: Double
    @Published public var recordedClips: [RecordedSpatialClip] = []
    @Published public var selectedClipIDs: Set<UUID> = []
    @Published public var statusMessage: String?
    @Published public var isExporting = false
    @Published public var batchExportProgress: String?
    @Published public var elapsedDisplay: TimeInterval = 0
    @Published public var autoSaveToPhotos = true
    @Published public var mcpServerEnabled = true
    @Published public var mcpAllowLAN = true
    @Published public var mcpPort: UInt16 = 8790
    @Published public var mcpHTTPSPort: UInt16 = 8791
    @Published public var mcpSessionToken: String = CameraDuoMCPServer.generateSessionToken()
    @Published public var mcpRecentLogs: [String] = []
    @Published public private(set) var mcpWriteUnlockExpiresAt: Date?
    @Published public private(set) var mcpPendingAuthClient: String?
    @Published public private(set) var mcpAuthorizedClientName: String?
    private var pendingMCPUnlockTask: Task<MCPWriteUnlockResult, Never>?

    public var isMCPWriteUnlocked: Bool {
        guard let exp = mcpWriteUnlockExpiresAt else { return false }
        return exp > Date()
    }

    public var mcpWriteUnlockRemainingSeconds: Int {
        guard let exp = mcpWriteUnlockExpiresAt else { return 0 }
        return max(0, Int(exp.timeIntervalSinceNow.rounded(.up)))
    }
    @Published public var dockKitState = DockKitGimbalState()
    @Published public var chatConfig = AIChatBackendConfig()
    @Published public var chatMessages: [AIChatMessage] = []
    @Published public var isChatResponding = false
    @Published public var horizonLevel = HorizonLevelReading.level
    @Published public var previewVideoRotationAngle: CGFloat = 90
    @Published public var hudControlRotationDegrees: Double = 0
    @Published public private(set) var spatialLandscapeProximity: Double = 0
    @Published public private(set) var continuousTiltDegrees: Double = 0
    @Published public var isQuickTakeRecording = false
    @Published public var captureFlashToken: Int = 0
    @Published public var latestCapturedMedia: LatestCapturedMedia?
    @Published public var isAutoQualityEnabled: Bool = true
    /// One-tap Apple Native Spatial Guardrail Mode:
    /// Matches Apple Camera's exact optical & thermal limits (1080p 30fps SDR Route A native EIS,
    /// zoom locked at 1.0x, framing Auto-Zoom OFF), differing ONLY by keeping our Apple Cinematic
    /// subject tracking (`CNObjectTracker + ViTTrack`) + tracked focus/AE metering + DockKit follow!
    @Published public private(set) var isAppleNativeGuardrailMode: Bool = false
    @Published public private(set) var ambientLightLevel: AmbientLightLevel = .moderateOrLow
    @Published public private(set) var smartAutoDecision: SmartAutoDecision = SmartAutoCapturePolicy.resolve(
        ambientLight: .moderateOrLow,
        thermalLevel: .nominal,
        preferHDR: true,
        isDocked: false
    )
    @Published public var language: CameraDuoLanguage = .system {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: Self.languageDefaultsKey)
        }
    }
    @Published public var autoDimScreenDuringRecording: Bool = true {
        didSet {
            UserDefaults.standard.set(autoDimScreenDuringRecording, forKey: Self.autoDimDefaultsKey)
            if !autoDimScreenDuringRecording {
                cancelIdlePreviewAutoDim()
                restoreScreenBrightnessAfterCoolingDim()
            } else if !sessionController.phase.isRecordingOrPaused && isCaptureTabActive {
                scheduleIdlePreviewAutoDim()
            }
        }
    }
    @Published public var autoDisableEISForCooling: Bool = true {
        didSet {
            UserDefaults.standard.set(autoDisableEISForCooling, forKey: Self.autoEISDefaultsKey)
            syncCoolingStabilization()
        }
    }
    /// Default OFF (opt-in): gentle 100Hz accelerometer double-knock ("叩叩") on phone back or side rails wakes OLED blackout.
    /// Keeping it OFF by default eliminates handheld-sway false wakes and allows CoreMotion to throttle from 100Hz -> 4Hz during blackout!
    @Published public var doubleKnockToWakeEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(doubleKnockToWakeEnabled, forKey: Self.doubleKnockWakeDefaultsKey)
            syncBlackoutWakeDetectorState()
        }
    }
    /// Default OFF (opt-in): 5-gate anti-wind close-range double-puff ("呼-呼") blow-to-wake.
    @Published public var blowToWakeEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(blowToWakeEnabled, forKey: Self.blowWakeDefaultsKey)
            syncBlackoutWakeDetectorState()
            syncIdlePowerSavingState()
        }
    }
    /// Default OFF: when enabled, entering OLED dark screen automatically engages Locked Dark-Screen Mode
    /// (requiring horizontal Slide-to-Unlock to prevent accidental wake or accidental stop).
    @Published public var autoLockDarkScreenEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(autoLockDarkScreenEnabled, forKey: Self.autoLockDarkScreenDefaultsKey)
        }
    }
    /// Background Camera Picture-in-Picture (PiP): allows swiping away to browse Safari or reply to messages
    /// while Camera Duo stays alive in a floating PiP window and continues recording seamlessly (iOS 18+).
    @Published public var isBackgroundPiPEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(isBackgroundPiPEnabled, forKey: Self.backgroundPiPDefaultsKey)
            pipController.setEnabled(isBackgroundPiPEnabled)
            routeAEngine.setMultitaskingCameraAccessEnabled(isBackgroundPiPEnabled)
            routeBEngine.setMultitaskingCameraAccessEnabled(isBackgroundPiPEnabled)
            syncIdlePowerSavingState()
            syncPiPOverlayStatus()
        }
    }
    @Published public private(set) var isPictureInPictureActive: Bool = false
    public let pipController = CameraPiPController()
    private var backgroundPiPVerifyTask: Task<Void, Never>?

    public var isBackgroundPiPSupported: Bool {
        pipController.isSupportedOnDevice
    }

    public var isMultitaskingCameraSupported: Bool {
        activeProfile.route == .routeANativeAPI
            ? routeAEngine.isMultitaskingCameraSupportedNow
            : routeBEngine.isMultitaskingCameraSupportedNow
    }
    /// True when Locked Dark-Screen Mode is active: pure `#000000` OLED LTPO 1Hz screen where single-tap,
    /// Stop/Pause buttons, double-knock, blow-to-wake, and phone-body Volume buttons are all disabled
    /// until the user completes the horizontal Slide-to-Unlock gesture (or unlocks via authenticated MCP).
    @Published public private(set) var isBlackoutScreenLocked: Bool = false {
        didSet {
            syncBlackoutWakeDetectorState()
            syncIdlePowerSavingState()
        }
    }
    public enum PausedViewfinderSleepState: Equatable {
        case awake
        case dimmingWarning
        case asleep
    }

    public enum ViewfinderPowerSavePhase: Equatable {
        case awake
        case dimming
        case alwaysOn
    }

    @Published public private(set) var isViewfinderBlackoutEnabled: Bool = false {
        didSet {
            syncBlackoutWakeDetectorState()
            syncIdlePowerSavingState()
        }
    }
    /// User-adjustable live viewfinder preview brightness (`0.0...1.0`, default `1.0`).
    /// Dims ONLY the OLED preview & screen brightness without affecting recorded camera exposure;
    /// sliding to `0.0` (`<= 0.02`) seamlessly enters Always-On OLED Blackout (`isViewfinderBlackoutEnabled = true`).
    @Published public private(set) var viewfinderPreviewBrightness: Double = 1.0
    /// True once the user manually slides the Preview Brightness seekbar: pauses automatic idle/recording
    /// dimming so the chosen brightness stays locked until the user taps the lock indicator to return to Auto!
    @Published public private(set) var isPreviewBrightnessLocked: Bool = false
    private var lastAwakePreviewBrightness: Double = 1.0
    /// Remembers whether the user was already in manual dark screen before locking,
    /// so Slide-to-Unlock stays in unlocked manual dark screen (if previously manual)
    /// or restores pre-dim brightness (if previously only auto-dimmed / bright).
    private var wasManuallyBlackedOutBeforeLock: Bool = false
    @Published public private(set) var isRecordingDimmingWarning: Bool = false
    @Published public private(set) var isScreenDimmedForCooling: Bool = false {
        didSet {
            syncBlackoutWakeDetectorState()
            syncIdlePowerSavingState()
        }
    }
    @Published public private(set) var isIdlePreviewDimming: Bool = false
    @Published public private(set) var isIdlePreviewAsleep: Bool = false {
        didSet {
            syncBlackoutWakeDetectorState()
            syncIdlePowerSavingState()
        }
    }
    @Published public private(set) var pausedViewfinderSleep: PausedViewfinderSleepState = .awake {
        didSet {
            syncBlackoutWakeDetectorState()
            syncIdlePowerSavingState()
        }
    }

    /// Unified 3-stage OLED power-saving phase: `.awake` -> `.dimming` (gentle preview dim warning) -> `.alwaysOn` (pure #000000 LTPO 1Hz AOD).
    public var viewfinderPowerSavePhase: ViewfinderPowerSavePhase {
        if isViewfinderBlackoutEnabled || isScreenDimmedForCooling || isIdlePreviewAsleep || pausedViewfinderSleep == .asleep {
            return .alwaysOn
        }
        if isRecordingDimmingWarning || isIdlePreviewDimming || pausedViewfinderSleep == .dimmingWarning {
            return .dimming
        }
        return .awake
    }

    /// True whenever the live `AVCaptureVideoPreviewLayer` and 25Hz HUD overlays should be hidden
    /// behind pure OLED black (0 mW emission, zero preview compositing) while recording, Cinematic
    /// subject tracking, AF/AE metering, and DockKit gimbal follow continue uninterrupted.
    public var isPreviewLayerHiddenForPowerSaving: Bool {
        viewfinderPowerSavePhase == .alwaysOn
    }
    @Published public private(set) var activeCountdownSeconds: Int?
    @Published public private(set) var isCaptureTabActive: Bool = true
    @Published public private(set) var isCameraSuspendedForPowerSaving: Bool = false
    @Published public private(set) var isAppleWatchConnected: Bool = false
    @Published public private(set) var activeDynamicEIS: DynamicEISFrameOutput = .neutral
    @Published public private(set) var spatialSafetyAlerts: [SpatialSafetyAlert] = []
    @Published public private(set) var thermalStateEnteredAt: TimeInterval = Date().timeIntervalSince1970
    @Published public private(set) var thermalHistory: [ThermalTransitionSample] = []

    private static let languageDefaultsKey = "cameraduo.preferredLanguage"
    private static let autoDimDefaultsKey = "cameraduo.autoDimScreenDuringRecording"
    private static let autoEISDefaultsKey = "cameraduo.autoDisableEISForCooling"
    private static let doubleKnockWakeDefaultsKey = "cameraduo.doubleKnockToWakeEnabled.v2"
    private static let blowWakeDefaultsKey = "cameraduo.blowToWakeEnabled"
    private static let autoLockDarkScreenDefaultsKey = "cameraduo.autoLockDarkScreenEnabled"
    private static let backgroundPiPDefaultsKey = "cameraduo.backgroundPiPEnabled"
    private static let nativeGuardrailDefaultsKey = "cameraduo.appleNativeGuardrailMode"
    private static let mcpServerEnabledDefaultsKey = "cameraduo.mcpServerEnabled"
    private static let mcpAllowLANDefaultsKey = "cameraduo.mcpAllowLAN"
    private static let mcpSessionTokenDefaultsKey = "cameraduo.mcpSessionToken"
    private static let pendingPhotosImportDefaultsKey = "cameraduo.pendingPhotosImportFilenames"
    private static let aiChatModeDefaultsKey = "cameraduo.aiChat.mode"
    private static let aiChatEndpointPrefixKey = "cameraduo.aiChat.endpoint."
    private static let aiChatModelPrefixKey = "cameraduo.aiChat.model."
    private static let aiKeychainService = "com.github.yongjhih.cameraduo.ai"
    private var profileBeforeNativeGuardrail: SpatialCaptureProfile = .routeB4K30HDR
    private var autoQualityBeforeNativeGuardrail: Bool = true
    private var coolingDimTask: Task<Void, Never>?
    private var alwaysOnBackoffTask: Task<Void, Never>?
    private var idlePreviewDimTask: Task<Void, Never>?
    private var pausedViewfinderSleepTask: Task<Void, Never>?
    private var countdownTask: Task<Void, Never>?
    private var hardwareShutterStateMachine = HardwareShutterStateMachine()
    private var hardwareLongPressTask: Task<Void, Never>?
    private var hardwareSingleClickTask: Task<Void, Never>?
    private var brightnessFadeTask: Task<Void, Never>?
    private var savedBrightnessBeforeCoolingDim: CGFloat?
    private var lastAppliedEISEnabled: Bool?

    public let routeAEngine = RouteASpatialCaptureEngine()
    public let routeBEngine = RouteBMultiCamCaptureEngine()
    public let fakeCameraEngine = FakeCameraCaptureEngine()
    public let visionDetector = VisionSubjectDetector()
    public let dockKitController = DockKitGimbalController()
    public let watchManager = WatchConnectivityManager()
    private var lastDockKitFollowTimestamp: TimeInterval = 0
    private var lastTrackedAFTimestamp: TimeInterval = 0
    private var lastAutoZoomTimestamp: TimeInterval = 0
    private var lastAutoZoomTarget: Double?
    private var lastExplicitTapFocusAt: TimeInterval = 0
    private var hasPendingTapFocusReset: Bool = false
    private var lastTrackedAFBox: NormalizedRect?
    private var wasTrackingActivatedByQuickDoubleTap = false
    private var pinRequestGeneration: UInt64 = 0
    fileprivate var lastViewportSize: CGSize = CGSize(width: 393, height: 852)
    private let previewCIContext = CIContext(options: [.useSoftwareRenderer: false])
    private let exporter = Stereo3DExporter()
    private let spatialPhotoWriter = SpatialPhotoWriter()
    private var mcpServer: CameraDuoMCPServer?
    private var configureTask: Task<Void, Never>?
    private var recordingSaveBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var opticalSyncTask: Task<Void, Never>?
    private var orientationDebounceTask: Task<Void, Never>?
    private var pendingOrientationCandidate: DeviceOrientation?
    private var lastAppliedOpticalTools: ViewfinderToolsState?
    private var lastAppliedCinemaControls: CinemaProControlsState?
    private var lastAppliedRouteBRotation: CGFloat?
    private var lastAppliedRouteARotation: CGFloat?
    private var lastConfiguredProfile: SpatialCaptureProfile?
    private var timer: Timer?
    private var autoPolicyTimer: Timer?
    private let motionManager = CMMotionManager()
    private let motionQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "dev.cameraduo.motion.background"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .utility
        return q
    }()
    private let levelHaptic = UIImpactFeedbackGenerator(style: .light)
    private var wasPreviouslyLevel = false
    private var latestGravity: GravityVector?
    private var latestViewportIsLandscape = false
    private let dynamicEISLock = NSLock()
    private nonisolated(unsafe) var dynamicEISController = SpatialDynamicEISController()
    private let wakeDetectorLock = NSLock()
    private nonisolated(unsafe) var knockWakeDetector = DoubleKnockWakeDetector()
    private nonisolated(unsafe) var blowWakeDetector = BlowWakeDetector()
    private nonisolated(unsafe) var cachedPreviewHiddenForWake: Bool = false
    private nonisolated(unsafe) var cachedDoubleKnockWakeEnabled: Bool = true
    private nonisolated(unsafe) var cachedBlowWakeEnabled: Bool = false
    private nonisolated(unsafe) var cachedIsDockedForMotion: Bool = false
    private nonisolated(unsafe) var cachedDockKitSpeedDegPerSec: Double = 0.0
    private nonisolated(unsafe) var cachedUserZoomForMotion: Double = 1.0
    private nonisolated(unsafe) var cachedOrientationForMotion: DeviceOrientation = .portrait
    private nonisolated(unsafe) var lastMotionHUDPushTimestamp: TimeInterval = 0
    private var dockKitVelocityDamper = SpatialDockKitVelocityDamper()
    private var spatialSafetyMonitor = SpatialSafetyMonitor()

    public init() {
        let caps = Self.probeDeviceCapabilities()
        // Default undocked handheld starts conservatively on Apple Native 1080p 30fps SDR
        // (preserving Apple's anti-nausea EIS & 30m endurance). Connecting a DockKit gimbal
        // automatically unlocks 4K 30fps 10-bit HLG HDR!
        let initialProfile: SpatialCaptureProfile = caps.supportsNativeSpatialAPI
            ? .routeANative1080p30
            : SpatialCaptureProfile.forTier(.standard, hdr: false)
        self.sessionController = RecordingSessionController(
            profile: initialProfile,
            calibration: .iPhone15ProDefault,
            capabilities: caps
        )
        self.bitrateMbps = initialProfile.targetBitrateMbps
        if UserDefaults.standard.object(forKey: Self.autoDimDefaultsKey) != nil {
            self.autoDimScreenDuringRecording = UserDefaults.standard.bool(forKey: Self.autoDimDefaultsKey)
        }
        if UserDefaults.standard.object(forKey: Self.autoEISDefaultsKey) != nil {
            self.autoDisableEISForCooling = UserDefaults.standard.bool(forKey: Self.autoEISDefaultsKey)
        }
        if UserDefaults.standard.object(forKey: Self.doubleKnockWakeDefaultsKey) != nil {
            self.doubleKnockToWakeEnabled = UserDefaults.standard.bool(forKey: Self.doubleKnockWakeDefaultsKey)
        }
        if UserDefaults.standard.object(forKey: Self.blowWakeDefaultsKey) != nil {
            self.blowToWakeEnabled = UserDefaults.standard.bool(forKey: Self.blowWakeDefaultsKey)
        }
        if UserDefaults.standard.object(forKey: Self.autoLockDarkScreenDefaultsKey) != nil {
            self.autoLockDarkScreenEnabled = UserDefaults.standard.bool(forKey: Self.autoLockDarkScreenDefaultsKey)
        }
        if UserDefaults.standard.object(forKey: Self.backgroundPiPDefaultsKey) != nil {
            self.isBackgroundPiPEnabled = UserDefaults.standard.bool(forKey: Self.backgroundPiPDefaultsKey)
        }
        if UserDefaults.standard.object(forKey: Self.mcpAllowLANDefaultsKey) != nil {
            self.mcpAllowLAN = UserDefaults.standard.bool(forKey: Self.mcpAllowLANDefaultsKey)
        }
        if let savedToken = UserDefaults.standard.string(forKey: Self.mcpSessionTokenDefaultsKey), !savedToken.isEmpty {
            self.mcpSessionToken = savedToken
        } else {
            UserDefaults.standard.set(self.mcpSessionToken, forKey: Self.mcpSessionTokenDefaultsKey)
        }
        loadPersistedChatConfig()
        syncBlackoutWakeDetectorState()
        if let savedCode = UserDefaults.standard.string(forKey: Self.languageDefaultsKey),
           let savedLang = CameraDuoLanguage.fromCode(savedCode) {
            self.language = savedLang
        }
        if UserDefaults.standard.bool(forKey: Self.nativeGuardrailDefaultsKey) {
            self.isAppleNativeGuardrailMode = true
            self.isAutoQualityEnabled = false
            let nativeProfile: SpatialCaptureProfile = caps.supportsNativeSpatialAPI
                ? .routeANative1080p30
                : SpatialCaptureProfile.forTier(.standard, hdr: false)
            self.sessionController.selectProfile(nativeProfile)
            self.bitrateMbps = nativeProfile.targetBitrateMbps
        }
        #if targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-ui-lang"), idx + 1 < args.count,
           let forcedLang = CameraDuoLanguage.fromCode(args[idx + 1]) {
            self.language = forcedLang
        }
        #endif
        let nowTs = Date().timeIntervalSince1970
        self.thermalStateEnteredAt = nowTs
        self.thermalHistory = [ThermalTransitionSample(timestamp: nowTs, level: self.sessionController.thermalLevel)]
        observeSystemEvents()
        setupPiPController()
        startSmartAutoPolicyMonitor()
        setupDockKit()
        setupWatchRemote()
        setupFakeCameraCallbacks()
        seedWelcomeChat()
        refreshClipLibrary()
        let launchArgs = ProcessInfo.processInfo.arguments
        if let scenarioIdx = launchArgs.firstIndex(of: "-ui-fake-camera-scenario"),
           scenarioIdx + 1 < launchArgs.count,
           let parsed = FakeCameraScenario(rawValue: launchArgs[scenarioIdx + 1]) {
            fakeCameraEngine.scenario = parsed
        }
        if launchArgs.contains("-ui-fake-camera-vision-live") {
            fakeCameraUseRealVisionPipeline = true
        }
        #if targetEnvironment(simulator)
        if launchArgs.contains("-ui-fake-camera") || launchArgs.contains("-ui-track-open") {
            setFakeCameraEnabled(true)
        }
        if launchArgs.contains("-ui-track-open") {
            subjectTracker.isEnabled = true
        }
        #else
        if launchArgs.contains("-ui-fake-camera") {
            setFakeCameraEnabled(true)
        }
        #endif
        routeBEngine.onAudioLevelSampled = { [weak self] db in
            Task { @MainActor [weak self] in
                guard let self, self.cinemaControls.showCinemaHUD || self.sessionController.phase.isRecording else { return }
                let quantized = (db * 2.0).rounded() / 2.0
                if abs(quantized - self.liveAudioLevelDB) >= 1.0 {
                    self.liveAudioLevelDB = quantized
                }
            }
        }
        let handleBlowSamples: ([Float], Double) -> Void = { [weak self] samples, sampleRate in
            guard let self else { return }
            let now = Date().timeIntervalSinceReferenceDate
            self.wakeDetectorLock.lock()
            let shouldListen = self.cachedPreviewHiddenForWake && self.cachedBlowWakeEnabled
            let triggered = shouldListen ? self.blowWakeDetector.ingest(samples: samples, sampleRate: sampleRate, timestamp: now) : false
            self.wakeDetectorLock.unlock()
            if triggered {
                Task { @MainActor [weak self] in
                    guard let self, self.isPreviewLayerHiddenForPowerSaving, self.blowToWakeEnabled else { return }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    self.wakeFromViewfinderBlackout()
                }
            }
        }
        routeAEngine.onAudioSamplesForBlowWake = handleBlowSamples
        routeBEngine.onAudioSamplesForBlowWake = handleBlowSamples
        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        let savedMCPEnabled: Bool = {
            if UserDefaults.standard.object(forKey: Self.mcpServerEnabledDefaultsKey) != nil {
                return UserDefaults.standard.bool(forKey: Self.mcpServerEnabledDefaultsKey)
            }
            return true // Default ON so AI agents can connect to POST /mcp and GET /mcp.html immediately!
        }()
        self.mcpServerEnabled = savedMCPEnabled
        if !isRunningTests && savedMCPEnabled {
            restartMCPServer()
        }
        if !isRunningTests && autoDimScreenDuringRecording {
            scheduleIdlePreviewAutoDim()
        }
    }

    private func syncBlackoutWakeDetectorState() {
        let hidden = isPreviewLayerHiddenForPowerSaving
        let locked = isBlackoutScreenLocked
        let knockOn = doubleKnockToWakeEnabled && DarkScreenLockPolicy.allowsWake(source: .doubleKnock, isLocked: locked)
        let blowOn = blowToWakeEnabled && DarkScreenLockPolicy.allowsWake(source: .blowPuff, isLocked: locked)
        wakeDetectorLock.lock()
        let becameHidden = hidden && !cachedPreviewHiddenForWake
        cachedPreviewHiddenForWake = hidden
        cachedDoubleKnockWakeEnabled = knockOn
        cachedBlowWakeEnabled = blowOn
        if becameHidden || !hidden || locked {
            knockWakeDetector.reset()
            blowWakeDetector.reset()
        }
        wakeDetectorLock.unlock()

        // Power/CPU win during OLED blackout: when double-knock wake is OFF and Route B 100Hz Metal Dynamic EIS
        // isn't actively recording, throttle CoreMotion from 100Hz -> 4Hz (96% fewer IMU wakeups)!
        let needs100HzIMU = !hidden
            || knockOn
            || (sessionController.phase.isRecording && activeProfile.route == .routeBCustomMultiCam)
        let targetIMUInterval: TimeInterval = needs100HzIMU ? 0.01 : 0.25
        if motionManager.isDeviceMotionActive,
           abs(motionManager.deviceMotionUpdateInterval - targetIMUInterval) > 0.005 {
            motionManager.deviceMotionUpdateInterval = targetIMUInterval
        }
    }

    public func t(_ key: L10nKey) -> String {
        language.string(key)
    }

    public func tf(_ key: L10nKey, _ args: CVarArg...) -> String {
        let template = language.string(key)
        return String(format: template, arguments: args)
    }

    /// Live thermal overheat & remaining safe recording time prediction (incorporating active software cooling).
    public var thermalForecast: ThermalEnduranceForecast {
        let nowTs = Date().timeIntervalSince1970
        let elapsedInState = sessionController.phase.isRecording
            ? max(0, nowTs - thermalStateEnteredAt)
            : 0
        let eisDisabled = ThermalCoolingPolicy.shouldDisableEIS(
            isDocked: dockKitState.isDocked,
            isFocusLocked: viewfinderTools.isFocusLocked,
            thermalLevel: sessionController.thermalLevel,
            autoDisableEnabled: autoDisableEISForCooling
        )
        let baselineMbps = SpatialCaptureProfile.forTier(activeProfile.qualityTier, hdr: activeProfile.hdrMode.isHDR).targetBitrateMbps
        let cooling = ThermalCoolingPolicy.effectiveCoolingFactor(
            autoDimEnabled: autoDimScreenDuringRecording,
            eisDisabled: eisDisabled,
            bitrateMbps: activeProfile.targetBitrateMbps,
            baselineBitrateMbps: baselineMbps
        )
        return ThermalEndurancePredictor.predict(
            profile: activeProfile,
            thermalLevel: sessionController.thermalLevel,
            availableStorageBytes: sessionController.capabilities.availableStorageBytes,
            elapsedInCurrentStateSeconds: elapsedInState,
            thermalHistory: thermalHistory,
            isTorchOn: viewfinderTools.torchMode != .off,
            coolingFactor: cooling
        )
    }

    public func syncCoolingStabilization() {
        // ZERO Double-EIS & ZERO 1-Frame Hardware Crop Jolt on Portrait <-> Landscape rotation:
        // - Route A manages its own native Spatial `.cinematicExtendedEnhanced` ISP EIS — never touch Route B.
        // - Route B keeps hardware ISP EIS `.off` consistently across Portrait & Landscape so rotating
        //   NEVER triggers a 1-frame ~10% hardware EIS FOV jump (Metal 100Hz gyro Dynamic EIS handles stabilization smoothly).
        guard activeProfile.route == .routeBCustomMultiCam else { return }
        let enableHardwareEIS = false
        guard lastAppliedEISEnabled != enableHardwareEIS else { return }
        lastAppliedEISEnabled = enableHardwareEIS
        routeBEngine.setVideoStabilizationEnabled(enableHardwareEIS)
    }

    /// Sets viewfinder preview brightness (`0.0...1.0`) without altering camera sensor exposure.
    /// - `<= 0.02`: smoothly enters Always-On OLED Blackout (`isPreviewLayerHiddenForPowerSaving == true`).
    /// - `> 0.02`: by default (`lockManual == true`) locks manual brightness and pauses automatic idle/recording
    ///   dimming until the user taps the lock indicator (`unlockPreviewBrightnessToAuto()`).
    public func setViewfinderPreviewBrightness(_ value: Double, lockManual: Bool = true) {
        let clamped = min(max(value, 0.0), 1.0)
        if clamped <= 0.02 {
            viewfinderPreviewBrightness = 0.0
            isPreviewBrightnessLocked = false
            if !isViewfinderBlackoutEnabled {
                setViewfinderBlackoutEnabled(true)
            }
            return
        }
        lastAwakePreviewBrightness = clamped
        viewfinderPreviewBrightness = clamped
        if lockManual {
            isPreviewBrightnessLocked = true
        }
        if isViewfinderBlackoutEnabled || isScreenDimmedForCooling || isRecordingDimmingWarning || isIdlePreviewDimming || isIdlePreviewAsleep || pausedViewfinderSleep != .awake {
            isViewfinderBlackoutEnabled = false
            isRecordingDimmingWarning = false
            isScreenDimmedForCooling = false
            cancelIdlePreviewAutoDim()
            cancelPausedViewfinderSleep()
            coolingDimTask?.cancel()
            coolingDimTask = nil
            cancelAlwaysOnBrightnessBackoff()
            syncTrackingOverlayAndVisionConfig()
        }
        if isPreviewBrightnessLocked {
            cancelIdlePreviewAutoDim()
            cancelPausedViewfinderSleep()
            coolingDimTask?.cancel()
            coolingDimTask = nil
            brightnessFadeTask?.cancel()
            brightnessFadeTask = nil
            if savedBrightnessBeforeCoolingDim == nil {
                savedBrightnessBeforeCoolingDim = UIScreen.main.brightness
            }
            let base = savedBrightnessBeforeCoolingDim ?? UIScreen.main.brightness
            if clamped >= 0.99 {
                viewfinderPreviewBrightness = 1.0
                lastAwakePreviewBrightness = 1.0
                UIScreen.main.brightness = base
            } else {
                UIScreen.main.brightness = max(0.04, base * CGFloat(clamped))
            }
            return
        }
        if clamped >= 0.99 {
            viewfinderPreviewBrightness = 1.0
            lastAwakePreviewBrightness = 1.0
            restoreScreenBrightnessAfterCoolingDim()
            if sessionController.phase.isRecording && autoDimScreenDuringRecording {
                scheduleCoolingScreenDim()
            } else if sessionController.phase.isPaused {
                schedulePausedViewfinderSleep()
            } else if isCaptureTabActive && autoDimScreenDuringRecording {
                scheduleIdlePreviewAutoDim()
            }
        } else {
            cancelIdlePreviewAutoDim()
            if savedBrightnessBeforeCoolingDim == nil {
                savedBrightnessBeforeCoolingDim = UIScreen.main.brightness
            }
            let base = savedBrightnessBeforeCoolingDim ?? UIScreen.main.brightness
            brightnessFadeTask?.cancel()
            brightnessFadeTask = nil
            UIScreen.main.brightness = max(0.04, base * CGFloat(clamped))
            if !sessionController.phase.isRecordingOrPaused && isCaptureTabActive && autoDimScreenDuringRecording {
                scheduleIdlePreviewAutoDim()
            }
        }
    }

    /// Unlocks manually locked preview brightness while preserving the current brightness slider level,
    /// simply re-enabling automatic idle/recording dimming.
    public func unlockPreviewBrightnessToAuto() {
        UISelectionFeedbackGenerator().selectionChanged()
        isPreviewBrightnessLocked = false
        if sessionController.phase.isRecording && autoDimScreenDuringRecording {
            scheduleCoolingScreenDim()
        } else if sessionController.phase.isPaused {
            schedulePausedViewfinderSleep()
        } else if isCaptureTabActive && autoDimScreenDuringRecording {
            scheduleIdlePreviewAutoDim()
        }
    }

    /// Enters Locked Dark-Screen Mode directly (pure OLED `#000000` + Slide-to-Unlock guard).
    public func enterLockedDarkScreen() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        wasManuallyBlackedOutBeforeLock = isViewfinderBlackoutEnabled
        isBlackoutScreenLocked = true
        setViewfinderBlackoutEnabled(true, preserveLockState: true)
    }

    /// Locks an already-active OLED blackout screen so accidental taps cannot wake or stop recording.
    public func lockActiveBlackoutScreen() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        wasManuallyBlackedOutBeforeLock = isViewfinderBlackoutEnabled
        isBlackoutScreenLocked = true
        if !isViewfinderBlackoutEnabled {
            setViewfinderBlackoutEnabled(true, preserveLockState: true)
        }
    }

    /// Releases Locked Dark-Screen Mode (invoked strictly by completing Slide-to-Unlock or authenticated MCP):
    /// - If previously in manual dark screen (`wasManuallyBlackedOutBeforeLock == true`): unlocks controls
    ///   while staying calmly in unlocked manual dark screen (zero blinding bright flash!).
    /// - If previously only in automatic dark screen or entered directly from bright screen: wakes cleanly
    ///   back to the exact pre-auto-dim brightness.
    public func unlockDarkScreenAndWake() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        let keepManualDarkScreen = wasManuallyBlackedOutBeforeLock
        wasManuallyBlackedOutBeforeLock = false
        isBlackoutScreenLocked = false
        if keepManualDarkScreen {
            // Stay in unlocked manual dark screen so user can tap shutter / mode / eye without blinding flash
            isViewfinderBlackoutEnabled = true
            syncBlackoutWakeDetectorState()
            syncIdlePowerSavingState()
        } else {
            wakeFromViewfinderBlackout(forceUnlock: true)
        }
    }

    /// Toggles 1-tap OLED Viewfinder Blackout Power-Saving mode (hides preview layer + pure black OLED
    /// + minimum brightness while keeping recording, Cinematic focus/metering, and DockKit follow 100% live).
    public func toggleViewfinderBlackout() {
        if isBlackoutScreenLocked {
            return
        }
        setViewfinderBlackoutEnabled(!isViewfinderBlackoutEnabled)
    }

    public func setViewfinderBlackoutEnabled(_ enabled: Bool, preserveLockState: Bool = false) {
        if enabled {
            UISelectionFeedbackGenerator().selectionChanged()
            coolingDimTask?.cancel()
            coolingDimTask = nil
            cancelIdlePreviewAutoDim()
            if viewfinderPreviewBrightness > 0.02 {
                lastAwakePreviewBrightness = viewfinderPreviewBrightness
            }
            viewfinderPreviewBrightness = 0.0
            if savedBrightnessBeforeCoolingDim == nil {
                savedBrightnessBeforeCoolingDim = UIScreen.main.brightness
            }
            UIApplication.shared.isIdleTimerDisabled = true
            if !preserveLockState && autoLockDarkScreenEnabled {
                wasManuallyBlackedOutBeforeLock = true
                isBlackoutScreenLocked = true
            }
            isViewfinderBlackoutEnabled = true
            let base = savedBrightnessBeforeCoolingDim ?? UIScreen.main.brightness
            startAlwaysOnBrightnessBackoff(baseBrightness: base)
        } else {
            let wasActive = isViewfinderBlackoutEnabled || isScreenDimmedForCooling || isRecordingDimmingWarning || pausedViewfinderSleep != .awake
            isBlackoutScreenLocked = false
            isViewfinderBlackoutEnabled = false
            cancelAlwaysOnBrightnessBackoff()
            cancelPausedViewfinderSleep()
            let restoredLevel = max(0.35, lastAwakePreviewBrightness)
            viewfinderPreviewBrightness = restoredLevel >= 0.99 ? 1.0 : restoredLevel
            if viewfinderPreviewBrightness >= 0.99 {
                restoreScreenBrightnessAfterCoolingDim()
            } else {
                coolingDimTask?.cancel()
                coolingDimTask = nil
                brightnessFadeTask?.cancel()
                brightnessFadeTask = nil
                isRecordingDimmingWarning = false
                isScreenDimmedForCooling = false
                let base = savedBrightnessBeforeCoolingDim ?? UIScreen.main.brightness
                UIScreen.main.brightness = max(0.04, base * CGFloat(viewfinderPreviewBrightness))
            }
            if !sessionController.phase.isRecordingOrPaused {
                UIApplication.shared.isIdleTimerDisabled = false
            }
            if wasActive {
                syncTrackingOverlayAndVisionConfig()
                if sessionController.phase.isRecording && autoDimScreenDuringRecording {
                    scheduleCoolingScreenDim()
                } else if sessionController.phase.isPaused {
                    schedulePausedViewfinderSleep()
                } else if isCaptureTabActive && autoDimScreenDuringRecording {
                    scheduleIdlePreviewAutoDim()
                }
            }
        }
    }

    /// Unified 0ms tap-to-wake handler for manual blackout, 12s auto cooling blackout, 15s idle preview dim/sleep, and paused OLED sleep.
    /// Blocked when `isBlackoutScreenLocked == true` unless `forceUnlock == true` (Slide-to-Unlock / authenticated MCP / Face ID prompt).
    public func wakeFromViewfinderBlackout(forceUnlock: Bool = false) {
        if isBlackoutScreenLocked && !forceUnlock {
            return
        }
        if forceUnlock {
            isBlackoutScreenLocked = false
        }
        if isViewfinderBlackoutEnabled {
            setViewfinderBlackoutEnabled(false)
        } else if pausedViewfinderSleep != .awake {
            wakePausedViewfinder()
        } else if isIdlePreviewDimming || isIdlePreviewAsleep {
            cancelIdlePreviewAutoDim()
            restoreScreenBrightnessAfterCoolingDim()
            if !sessionController.phase.isRecordingOrPaused {
                UIApplication.shared.isIdleTimerDisabled = false
            }
            syncTrackingOverlayAndVisionConfig()
            if !sessionController.phase.isRecordingOrPaused && isCaptureTabActive && autoDimScreenDuringRecording {
                scheduleIdlePreviewAutoDim()
            }
        } else if isScreenDimmedForCooling || isRecordingDimmingWarning {
            wakeScreenFromCoolingDim()
        }
    }

    /// Resets the 15s idle preview auto-dim timer whenever the user actively interacts with the viewfinder.
    public func registerViewfinderUserInteraction() {
        guard !sessionController.phase.isRecordingOrPaused,
              isCaptureTabActive,
              autoDimScreenDuringRecording,
              !isViewfinderBlackoutEnabled else { return }
        if isIdlePreviewDimming || isIdlePreviewAsleep {
            wakeFromViewfinderBlackout()
        } else {
            scheduleIdlePreviewAutoDim()
        }
    }

    /// Idle live-preview auto power-saver: dims smoothly at 15s (`.dimming`) and transitions into
    /// pure `#000000` LTPO 1Hz Always-On Display at 20s (`.alwaysOn`) while keeping camera/MCP ready.
    public func scheduleIdlePreviewAutoDim() {
        idlePreviewDimTask?.cancel()
        isIdlePreviewDimming = false
        isIdlePreviewAsleep = false
        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        guard !isRunningTests,
              autoDimScreenDuringRecording,
              isCaptureTabActive,
              !sessionController.phase.isRecordingOrPaused,
              !isViewfinderBlackoutEnabled,
              !isPreviewBrightnessLocked else { return }
        idlePreviewDimTask = Task { @MainActor [weak self] in
            // Stage 1 (15s idle): Smooth dimming warning so user knows preview is entering power-saver
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled, let self,
                  self.autoDimScreenDuringRecording,
                  self.isCaptureTabActive,
                  !self.sessionController.phase.isRecordingOrPaused,
                  !self.isViewfinderBlackoutEnabled
            else { return }
            if self.savedBrightnessBeforeCoolingDim == nil {
                self.savedBrightnessBeforeCoolingDim = UIScreen.main.brightness
            }
            let current = self.savedBrightnessBeforeCoolingDim ?? UIScreen.main.brightness
            self.isIdlePreviewDimming = true
            self.fadeScreenBrightness(to: min(current, 0.45), durationSeconds: 1.4)

            // Stage 2 (+5s -> 20s idle): Glide into Always-On OLED Blackout with 5-minute brightness backoff!
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled,
                  self.autoDimScreenDuringRecording,
                  self.isCaptureTabActive,
                  !self.sessionController.phase.isRecordingOrPaused,
                  !self.isViewfinderBlackoutEnabled
            else { return }
            UIApplication.shared.isIdleTimerDisabled = true
            self.isIdlePreviewDimming = false
            self.isIdlePreviewAsleep = true
            self.startAlwaysOnBrightnessBackoff(baseBrightness: current)
        }
    }

    public func cancelIdlePreviewAutoDim() {
        idlePreviewDimTask?.cancel()
        idlePreviewDimTask = nil
        if isIdlePreviewDimming {
            isIdlePreviewDimming = false
        }
        if isIdlePreviewAsleep {
            isIdlePreviewAsleep = false
        }
    }

    public func wakeScreenFromCoolingDim() {
        restoreScreenBrightnessAfterCoolingDim()
        syncTrackingOverlayAndVisionConfig()
        if sessionController.phase.isRecording && autoDimScreenDuringRecording {
            scheduleCoolingScreenDim()
        } else if sessionController.phase.isPaused {
            schedulePausedViewfinderSleep()
        }
    }

    /// Wakes the viewfinder immediately when user taps the dimmed/sleeping paused screen,
    /// then schedules another automatic cool-down sleep after a short idle window.
    /// Never mutates `AVCaptureMultiCamSession` or `AVCaptureConnection` so Pause -> Resume is 100% rock-solid!
    public func wakePausedViewfinder() {
        pausedViewfinderSleepTask?.cancel()
        pausedViewfinderSleepTask = nil
        pausedViewfinderSleep = .awake
        restoreScreenBrightnessAfterCoolingDim()
        syncTrackingOverlayAndVisionConfig()
        if sessionController.phase.isPaused {
            schedulePausedViewfinderSleep()
        }
    }

    private func schedulePausedViewfinderSleep() {
        pausedViewfinderSleepTask?.cancel()
        guard sessionController.phase.isPaused, !isViewfinderBlackoutEnabled, !isPreviewBrightnessLocked else { return }
        // Keep iOS idle auto-lock disabled while paused so dimmed OLED sleep NEVER kills the capture session!
        UIApplication.shared.isIdleTimerDisabled = true
        pausedViewfinderSleep = .awake
        pausedViewfinderSleepTask = Task { @MainActor [weak self] in
            // 1. Keep viewfinder live for 4s so user can check framing right after pausing
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, let self, self.sessionController.phase.isPaused else { return }
            // 2. Smooth 3s gradual dim warning ("即將關閉觀景窗降溫 · 輕觸保持開啟")
            if self.savedBrightnessBeforeCoolingDim == nil {
                self.savedBrightnessBeforeCoolingDim = UIScreen.main.brightness
            }
            let base = self.savedBrightnessBeforeCoolingDim ?? UIScreen.main.brightness
            self.pausedViewfinderSleep = .dimmingWarning
            self.fadeScreenBrightness(to: min(base, 0.45), durationSeconds: 1.5)
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, self.sessionController.phase.isPaused else { return }
            // 3. Smooth fade into pure OLED black (0 mW pixel emission) with 5-minute brightness backoff
            self.pausedViewfinderSleep = .asleep
            self.startAlwaysOnBrightnessBackoff(baseBrightness: base)
        }
    }

    private func cancelPausedViewfinderSleep() {
        pausedViewfinderSleepTask?.cancel()
        pausedViewfinderSleepTask = nil
        if pausedViewfinderSleep != .awake {
            pausedViewfinderSleep = .awake
        }
    }

    private func scheduleCoolingScreenDim() {
        coolingDimTask?.cancel()
        isRecordingDimmingWarning = false
        guard autoDimScreenDuringRecording, sessionController.phase.isRecording, !isViewfinderBlackoutEnabled, !isPreviewBrightnessLocked else { return }
        coolingDimTask = Task { @MainActor [weak self] in
            // Stage 1 (8s): Keep viewfinder live while user frames shot, then enter smooth `.dimming` prelude!
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled, let self,
                  self.autoDimScreenDuringRecording,
                  self.sessionController.phase.isRecording,
                  !self.isViewfinderBlackoutEnabled
            else { return }
            if self.savedBrightnessBeforeCoolingDim == nil {
                self.savedBrightnessBeforeCoolingDim = UIScreen.main.brightness
            }
            let current = self.savedBrightnessBeforeCoolingDim ?? UIScreen.main.brightness
            self.isRecordingDimmingWarning = true
            self.fadeScreenBrightness(to: min(current, 0.45), durationSeconds: 1.4)

            // Stage 2 (+4s -> 12s total): Glide seamlessly into pure OLED Always-On Display with 5-minute backoff!
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled,
                  self.autoDimScreenDuringRecording,
                  self.sessionController.phase.isRecording,
                  !self.isViewfinderBlackoutEnabled
            else { return }
            self.isRecordingDimmingWarning = false
            self.isScreenDimmedForCooling = true
            self.startAlwaysOnBrightnessBackoff(baseBrightness: current)
        }
    }

    /// Runs the 5-minute progressive Always-On brightness backoff (`0s: 0.42 -> 1m: 0.28 -> 2.5m: 0.14 -> 5m: 0.03`)
    /// so the AOD timer & hairline buttons stay comfortably readable at first and gradually dim to minimum floor.
    private func startAlwaysOnBrightnessBackoff(baseBrightness: CGFloat) {
        alwaysOnBackoffTask?.cancel()
        alwaysOnBackoffTask = nil
        let base = Double(baseBrightness)
        let steps = AlwaysOnBrightnessBackoff.steps
        guard let first = steps.first else { return }

        let initialTarget = CGFloat(AlwaysOnBrightnessBackoff.targetBrightness(elapsedSeconds: first.elapsedSeconds, baseBrightness: base))
        fadeScreenBrightness(to: initialTarget, durationSeconds: first.fadeDurationSeconds)

        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        guard !isRunningTests, steps.count > 1 else { return }

        alwaysOnBackoffTask = Task { @MainActor [weak self] in
            var previousElapsed: TimeInterval = first.elapsedSeconds
            for step in steps.dropFirst() {
                let delta = max(0, step.elapsedSeconds - previousElapsed)
                previousElapsed = step.elapsedSeconds
                if delta > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(delta * 1_000_000_000))
                }
                guard !Task.isCancelled, let self, self.isPreviewLayerHiddenForPowerSaving else { return }
                let target = CGFloat(AlwaysOnBrightnessBackoff.targetBrightness(elapsedSeconds: step.elapsedSeconds, baseBrightness: base))
                self.fadeScreenBrightness(to: target, durationSeconds: step.fadeDurationSeconds)
            }
        }
    }

    private func cancelAlwaysOnBrightnessBackoff() {
        alwaysOnBackoffTask?.cancel()
        alwaysOnBackoffTask = nil
    }

    public func restoreScreenBrightnessAfterCoolingDim() {
        coolingDimTask?.cancel()
        coolingDimTask = nil
        cancelAlwaysOnBrightnessBackoff()
        brightnessFadeTask?.cancel()
        brightnessFadeTask = nil
        if let saved = savedBrightnessBeforeCoolingDim {
            UIScreen.main.brightness = saved
            savedBrightnessBeforeCoolingDim = nil
        }
        if isRecordingDimmingWarning {
            isRecordingDimmingWarning = false
        }
        if isScreenDimmedForCooling {
            isScreenDimmedForCooling = false
        }
    }

    /// Smoothly ramps `UIScreen.main.brightness` in small steps so dimming feels silky and never flickers.
    private func fadeScreenBrightness(to target: CGFloat, durationSeconds: TimeInterval) {
        brightnessFadeTask?.cancel()
        let start = UIScreen.main.brightness
        let clampedTarget = min(max(target, 0.02), 1.0)
        guard abs(start - clampedTarget) > 0.01 else { return }
        let steps = 12
        let stepNs = UInt64((durationSeconds / Double(steps)) * 1_000_000_000)
        brightnessFadeTask = Task { @MainActor in
            for step in 1...steps {
                try? await Task.sleep(nanoseconds: stepNs)
                guard !Task.isCancelled else { return }
                let t = CGFloat(step) / CGFloat(steps)
                UIScreen.main.brightness = start + (clampedTarget - start) * t
            }
        }
    }

    public var activeProfile: SpatialCaptureProfile {
        sessionController.activeProfile
    }

    public var calibration: StereoCalibrationProfile {
        get { sessionController.calibration }
        set {
            sessionController.updateCalibration(newValue)
            routeBEngine.calibration = newValue
        }
    }

    public func selectProfile(_ preset: SpatialCaptureProfile) {
        // Distinct guard: ignore no-op profile transitions
        guard preset != sessionController.activeProfile else { return }
        if isAppleNativeGuardrailMode && preset.id != SpatialCaptureProfile.routeANative1080p30.id {
            isAppleNativeGuardrailMode = false
            UserDefaults.standard.set(false, forKey: Self.nativeGuardrailDefaultsKey)
        }
        sessionController.selectProfile(preset)
        bitrateMbps = sessionController.activeProfile.targetBitrateMbps
        configureActiveEngine(debounced: true)
    }

    /// One-tap toggle matching Apple Native Camera's exact Spatial Video guardrails
    /// (`1080p 30fps SDR` native Apple EIS, `1.0x` zoom lock, framing Auto-Zoom OFF),
    /// keeping ONLY our Apple Cinematic subject tracking + tracked AF/AE metering + DockKit follow!
    /// True when undocked on Route A in idle Spatial 3D and 100Hz gyro stayed steady >= 4.0s,
    /// offering a non-intrusive 1-tap pill to switch to Route B 4K 30fps HDR (never auto-switching!).
    public var shouldSuggestRouteB4KWhenSteady: Bool {
        !dockKitState.isDocked
            && !isAppleNativeGuardrailMode
            && activeProfile.route == .routeANativeAPI
            && sessionController.isCapturingSpatial3D
            && !sessionController.phase.isRecordingOrPaused
            && activeDynamicEIS.suggestsRouteB4KPrompt
    }

    /// One-tap action from the steady-camera HUD prompt: switches cleanly from Route A to Route B 4K 30fps HDR.
    public func acceptSteadyRouteB4KSuggestion() {
        guard !sessionController.phase.isRecordingOrPaused else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        isAutoQualityEnabled = false
        let target = SpatialCaptureProfile.routeB4K30HDR.withBitrateMbps(
            ThermalCoolingPolicy.coolingOptimizedBitrateMbps(for: .routeB4K30HDR, thermalLevel: sessionController.thermalLevel)
        )
        selectProfile(target)
    }

    public func toggleAppleNativeGuardrailMode() {
        setAppleNativeGuardrailMode(!isAppleNativeGuardrailMode)
    }

    public func setAppleNativeGuardrailMode(_ enabled: Bool) {
        guard !sessionController.phase.isRecordingOrPaused else { return }
        guard enabled != isAppleNativeGuardrailMode else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        if enabled {
            profileBeforeNativeGuardrail = activeProfile
            autoQualityBeforeNativeGuardrail = isAutoQualityEnabled
            isAppleNativeGuardrailMode = true
            isAutoQualityEnabled = false
            UserDefaults.standard.set(true, forKey: Self.nativeGuardrailDefaultsKey)
            // Enforce Apple native constraints: framing Auto-Zoom OFF + 1.0x zoom in 3D + 1080p 30fps SDR native EIS
            subjectTracker.autoZoomEnabled = false
            if sessionController.isCapturingSpatial3D && abs(viewfinderTools.zoomFactor - 1.0) > 0.005 {
                viewfinderTools.setZoomFactor(1.0)
                dynamicEISLock.lock()
                cachedUserZoomForMotion = 1.0
                dynamicEISLock.unlock()
                syncHardwareOpticalControls(debounced: false, animateZoom: true)
            }
            let targetProfile: SpatialCaptureProfile = sessionController.capabilities.supportsNativeSpatialAPI
                ? .routeANative1080p30
                : SpatialCaptureProfile.forTier(.standard, hdr: false)
            sessionController.selectProfile(targetProfile)
            bitrateMbps = targetProfile.targetBitrateMbps
            configureActiveEngine(debounced: false)
        } else {
            isAppleNativeGuardrailMode = false
            UserDefaults.standard.set(false, forKey: Self.nativeGuardrailDefaultsKey)
            isAutoQualityEnabled = autoQualityBeforeNativeGuardrail
            if isAutoQualityEnabled {
                evaluateSmartAutoPolicy(forceApply: true)
            } else {
                selectProfile(profileBeforeNativeGuardrail)
            }
        }
    }

    public func cycleQuickResolution() {
        registerViewfinderUserInteraction()
        guard !sessionController.phase.isRecordingOrPaused else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        if isAppleNativeGuardrailMode {
            isAppleNativeGuardrailMode = false
            UserDefaults.standard.set(false, forKey: Self.nativeGuardrailDefaultsKey)
        }
        if isAutoQualityEnabled {
            isAutoQualityEnabled = false
            let next = SpatialCaptureProfile.forTier(
                activeProfile.qualityTier.next,
                hdr: activeProfile.hdrMode.isHDR
            )
            selectProfile(next)
        } else if activeProfile.qualityTier == .standard {
            // Return cleanly to Smart Auto HDR after cycling through 4K -> 60 -> 1K
            enableSmartAutoQuality()
        } else {
            let next = SpatialCaptureProfile.forTier(
                activeProfile.qualityTier.next,
                hdr: activeProfile.hdrMode.isHDR
            )
            selectProfile(next)
        }
    }

    public func enableSmartAutoQuality() {
        registerViewfinderUserInteraction()
        guard !sessionController.phase.isRecordingOrPaused else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        if isAppleNativeGuardrailMode {
            isAppleNativeGuardrailMode = false
            UserDefaults.standard.set(false, forKey: Self.nativeGuardrailDefaultsKey)
        }
        isAutoQualityEnabled = true
        evaluateSmartAutoPolicy(forceApply: true)
    }

    public func toggleQuickHDR() {
        registerViewfinderUserInteraction()
        guard !sessionController.phase.isRecordingOrPaused else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        let nextHDR = !activeProfile.hdrMode.isHDR
        if isAutoQualityEnabled && dockKitState.isDocked {
            let decision = SmartAutoCapturePolicy.resolve(
                ambientLight: ambientLightLevel,
                thermalLevel: sessionController.thermalLevel,
                elapsedInCurrentStateSeconds: max(0, Date().timeIntervalSince1970 - thermalStateEnteredAt),
                preferHDR: nextHDR,
                isDocked: true
            )
            smartAutoDecision = decision
            selectProfile(decision.profile)
        } else {
            isAutoQualityEnabled = false
            let next = SpatialCaptureProfile.forTier(
                activeProfile.qualityTier,
                hdr: nextHDR
            )
            selectProfile(next)
        }
    }

    public func selectPowerTier(_ tier: ThermalPowerTier) {
        guard !sessionController.phase.isRecordingOrPaused else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        isAutoQualityEnabled = false
        selectProfile(tier.recommendedProfile)
    }

    public var qualityLadderIndex: Int {
        activeProfile.qualityLadderIndex
    }

    public func setQualityLadderIndex(_ index: Int) {
        registerViewfinderUserInteraction()
        guard !sessionController.phase.isRecordingOrPaused else { return }
        let clamped = min(max(index, 0), SpatialCaptureProfile.qualityHeatLadder.count - 1)
        let target = SpatialCaptureProfile.forQualityLadderIndex(clamped)
        guard target.id != activeProfile.id || isAutoQualityEnabled else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        isAutoQualityEnabled = false
        selectProfile(target)
    }

    public func stepQualityDown() {
        setQualityLadderIndex(qualityLadderIndex - 1)
    }

    public func stepQualityUp() {
        setQualityLadderIndex(qualityLadderIndex + 1)
    }

    private func startSmartAutoPolicyMonitor() {
        autoPolicyTimer?.invalidate()
        autoPolicyTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.evaluateSmartAutoPolicy(forceApply: false)
            }
        }
    }

    public func evaluateSmartAutoPolicy(forceApply: Bool = false) {
        let metrics = activeProfile.route == .routeANativeAPI
            ? routeAEngine.currentAmbientExposureMetrics()
            : routeBEngine.currentAmbientExposureMetrics()
        if let metrics {
            ambientLightLevel = AmbientLightLevel.classify(
                iso: metrics.iso,
                exposureSeconds: metrics.exposureSeconds,
                lensAperture: metrics.lensAperture,
                previous: ambientLightLevel
            )
        }
        refreshSpatialSafetyAlerts()
        // Keep Ultra-Wide right-eye white balance locked to Wide's live AWB during Spatial 3D to prevent color rivalry
        if !isFakeCameraActive,
           sessionController.isCapturingSpatial3D,
           !cinemaControls.isManualWhiteBalance {
            routeBEngine.syncWideWhiteBalanceToUltraWide()
        }
        guard isAutoQualityEnabled && !isAppleNativeGuardrailMode else { return }
        let elapsedInState = max(0, Date().timeIntervalSince1970 - thermalStateEnteredAt)
        let isDocked = dockKitState.isDocked
        let rawDecision = SmartAutoCapturePolicy.resolve(
            ambientLight: ambientLightLevel,
            thermalLevel: sessionController.thermalLevel,
            elapsedInCurrentStateSeconds: elapsedInState,
            preferHDR: isDocked ? true : activeProfile.hdrMode.isHDR,
            isDocked: isDocked
        )
        let resolvedProfile: SpatialCaptureProfile = (!isDocked && !sessionController.capabilities.supportsNativeSpatialAPI)
            ? SpatialCaptureProfile.forTier(.standard, hdr: false)
            : rawDecision.profile
        let decision = SmartAutoDecision(
            profile: resolvedProfile,
            reason: rawDecision.reason,
            ambientLight: rawDecision.ambientLight
        )
        smartAutoDecision = decision
        // Never interrupt an active recording mid-file; apply cleanly whenever idle
        guard !sessionController.phase.isRecordingOrPaused else { return }
        if forceApply || decision.profile.id != activeProfile.id {
            selectProfile(decision.profile)
        }
    }

    private func refreshSpatialSafetyAlerts() {
        let uwISO = isFakeCameraActive ? nil : routeBEngine.currentUltraWideISO()
        let nextAlerts = spatialSafetyMonitor.evaluate(
            isSpatial3D: sessionController.isCapturingSpatial3D,
            isHDR: activeProfile.hdrMode.isHDR,
            ultraWideISO: uwISO,
            trackedSubjectBox: subjectTracker.isEnabled ? subjectTracker.activeTarget?.boundingBox : nil,
            eisOutput: activeDynamicEIS,
            now: Date().timeIntervalSinceReferenceDate
        )
        if nextAlerts != spatialSafetyAlerts {
            spatialSafetyAlerts = nextAlerts
        }
    }

    private func currentActiveLensPosition() -> Double? {
        activeProfile.route == .routeANativeAPI
            ? routeAEngine.currentLensPosition()
            : routeBEngine.currentWideLensPosition()
    }

    public func focusViewfinder(at point: NormalizedPoint, lockAEAF: Bool) {
        if lockAEAF, let livePos = currentActiveLensPosition() {
            viewfinderTools.manualLensPosition = (livePos * 100.0).rounded() / 100.0
        } else if !lockAEAF {
            viewfinderTools.setExposureBias(0.0)
        }
        viewfinderTools.focus(at: point, lockAEAF: lockAEAF)
        lastExplicitTapFocusAt = Date().timeIntervalSinceReferenceDate
        hasPendingTapFocusReset = !lockAEAF
        // Always force immediate hardware one-shot PDAF + AE scan onto the tapped point (Apple AVCam pattern)
        lastAppliedOpticalTools = nil
        syncHardwareOpticalControls(debounced: false, explicitTapFocus: !lockAEAF)
        if statusMessage != nil { statusMessage = nil }
        if dockKitState.isDocked && subjectTracker.isEnabled && subjectTracker.autoFollowDockKit && dockKitState.trackingMode == .systemTracking {
            Task {
                await dockKitController.selectSubject(at: point)
            }
        }
    }

    public func toggleFocusLock() {
        if viewfinderTools.isFocusLocked {
            viewfinderTools.unlockFocus()
            statusMessage = nil
        } else {
            if let livePos = currentActiveLensPosition() {
                viewfinderTools.manualLensPosition = (livePos * 100.0).rounded() / 100.0
            }
            // Freeze cameras at their exact current sharp autofocus position (never jump to 0.75!)
            viewfinderTools.lockFocus()
            statusMessage = nil
        }
        syncHardwareOpticalControls()
        syncCoolingStabilization()
    }

    public func setManualFocusPosition(_ position: Double) {
        viewfinderTools.setManualLensPosition(position)
        syncHardwareOpticalControls()
    }

    public func setExposureBias(_ ev: Double) {
        registerViewfinderUserInteraction()
        viewfinderTools.setExposureBias(ev)
        syncHardwareOpticalControls()
    }

    /// True when the `0.5×` Ultra-Wide zoom stop is available:
    /// - Always `true` in both Portrait & Landscape (zooming to `0.5×` in Landscape smoothly switches to 2D capture!),
    ///   EXCEPT when Apple Safe Guardrail Mode is active in Landscape OR actively recording 3D Spatial Video.
    public var supportsUltraWideZoom: Bool {
        if sessionController.phase.isRecordingOrPaused && sessionController.isCapturingSpatial3D {
            return false
        }
        if isAppleNativeGuardrailMode && sessionController.orientation.isHorizontalStereoAligned {
            return false
        }
        return true
    }

    /// True whenever hardware zoom (`0.5× / 1× / 2× / 3×`) is available:
    /// - Always `true` in Portrait & Landscape idle (both Video & Photo, Route A & Route B)!
    ///   In Landscape, `1×` captures 3D Spatial while zooming to `0.5× / 2× / 3×` seamlessly switches to 2D
    ///   (latched for the full clip so starting at `2×` allows zooming smoothly down to `0.5×` mid-recording).
    /// - Locked to `1×` (showing `visionpro.fill 1×` badge) when Apple Safe Guardrail Mode is active in Landscape,
    ///   OR while actively recording a 3D Spatial Video.
    public var supportsManualZoom: Bool {
        if sessionController.phase.isRecordingOrPaused {
            // While actively recording 2D (even if user rotates into Landscape mid-recording!),
            // NEVER lock or hide zoom! Active 3D Spatial Video locks zoom at 1x.
            return !sessionController.isCapturingSpatial3D
        }
        if isAppleNativeGuardrailMode && sessionController.orientation.isHorizontalStereoAligned {
            return false
        }
        return true
    }

    /// Keep `isSpatialVideoCaptureEnabled = false` during ALL idle preview (both Portrait & Landscape!)
    /// so rotating Portrait <-> Landscape at ANY zoom (`0.5x / 1x / 2x / 3x`) AND switching `1x -> 2x -> 3x -> 0.5x`
    /// NEVER call `AVCaptureSession.beginConfiguration()` / `commitConfiguration()` (0ms freeze, 100% live 60fps optical glide!).
    /// Native Spatial MV-HEVC (`isSpatialVideoCaptureEnabled = true`) arms seamlessly inside `startRecording()`
    /// behind a pixel-exact 1:1 snapshot and restores cleanly when recording finishes.
    public var shouldEnableRouteASpatialVideo: Bool {
        false
    }

    /// Captures a fast ~1.5ms GPU-scaled 1:1 snapshot of the EXACT visible `AVCaptureVideoPreviewLayer`
    /// sensor crop (using `captureDevicePointConverted(fromLayerPoint:)`) so transition snapshots match
    /// the live viewfinder pixel-for-pixel with zero zoom-out or aspect mismatch!
    /// Strips CoreVideo clean-aperture margins AND any ISP `CLAMP_TO_EDGE` replicated padding
    /// (observed on the right ~12.5% of iOS 18 `builtInDualWideCamera` `videoDataOutput` buffers when
    /// `isSpatialVideoCaptureEnabled == true`). Runs in < 0.01ms by sampling 8 rows/columns of luma.
    private static func cleanActiveImageRect(for buffer: CVPixelBuffer, stripClampedEdges: Bool) -> CGRect {
        let fullW = CVPixelBufferGetWidth(buffer)
        let fullH = CVPixelBufferGetHeight(buffer)
        guard fullW > 32, fullH > 32 else {
            return CGRect(x: 0, y: 0, width: fullW, height: fullH)
        }
        var clean = CVImageBufferGetCleanRect(buffer)
        if clean.width <= 16 || clean.height <= 16 || clean.width > CGFloat(fullW) || clean.height > CGFloat(fullH) {
            clean = CGRect(x: 0, y: 0, width: fullW, height: fullH)
        }
        var minX = Int(clean.minX.rounded(.up))
        var maxX = Int(clean.maxX.rounded(.down))
        var topY = Int(clean.minY.rounded(.up))
        var botY = Int(clean.maxY.rounded(.down))

        if stripClampedEdges, CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess {
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let isPlanar = CVPixelBufferIsPlanar(buffer)
            let pixFmt = CVPixelBufferGetPixelFormatType(buffer)
            let is10BitPlanar = isPlanar && (
                pixFmt == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                    || pixFmt == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
            )
            let rawPtr: UnsafeMutableRawPointer?
            let bytesPerRow: Int
            let bytesPerPixel: Int
            let lumaOffset: Int
            if isPlanar {
                rawPtr = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)
                bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
                bytesPerPixel = is10BitPlanar ? 2 : 1
                lumaOffset = is10BitPlanar ? 1 : 0
            } else {
                rawPtr = CVPixelBufferGetBaseAddress(buffer)
                bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
                bytesPerPixel = 4
                lumaOffset = 1 // Green channel in BGRA/ARGB
            }
            if let raw = rawPtr, bytesPerRow >= fullW * bytesPerPixel {
                let base = raw.assumingMemoryBound(to: UInt8.self)
                let sampleRows = (1...8).map { topY + ((botY - topY) * $0) / 9 }
                let maxTrimX = (maxX - minX) / 4

                // Right edge clamp detection
                var rightX = maxX - 1
                var trimmedRight = 0
                while rightX > minX + 16 && trimmedRight < maxTrimX {
                    var allClamped = true
                    for y in sampleRows {
                        let rowBase = y * bytesPerRow
                        let a = Int(base[rowBase + rightX * bytesPerPixel + lumaOffset])
                        let b = Int(base[rowBase + (rightX - 1) * bytesPerPixel + lumaOffset])
                        if abs(a - b) > 1 {
                            allClamped = false
                            break
                        }
                    }
                    if allClamped {
                        rightX -= 1
                        trimmedRight += 1
                    } else {
                        break
                    }
                }
                if trimmedRight >= 8 {
                    maxX = max(minX + 16, rightX - 2)
                }

                // Left edge clamp detection
                var leftX = minX
                var trimmedLeft = 0
                while leftX + 16 < maxX && trimmedLeft < maxTrimX {
                    var allClamped = true
                    for y in sampleRows {
                        let rowBase = y * bytesPerRow
                        let a = Int(base[rowBase + leftX * bytesPerPixel + lumaOffset])
                        let b = Int(base[rowBase + (leftX + 1) * bytesPerPixel + lumaOffset])
                        if abs(a - b) > 1 {
                            allClamped = false
                            break
                        }
                    }
                    if allClamped {
                        leftX += 1
                        trimmedLeft += 1
                    } else {
                        break
                    }
                }
                if trimmedLeft >= 8 {
                    minX = min(maxX - 16, leftX + 2)
                }

                // Bottom / Top edge clamp detection
                let sampleCols = (1...8).map { minX + ((maxX - minX) * $0) / 9 }
                let maxTrimY = (botY - topY) / 4
                var bottomRow = botY - 1
                var trimmedBot = 0
                while bottomRow > topY + 16 && trimmedBot < maxTrimY {
                    var allClamped = true
                    let rowA = bottomRow * bytesPerRow
                    let rowB = (bottomRow - 1) * bytesPerRow
                    for x in sampleCols {
                        let colOff = x * bytesPerPixel + lumaOffset
                        if abs(Int(base[rowA + colOff]) - Int(base[rowB + colOff])) > 1 {
                            allClamped = false
                            break
                        }
                    }
                    if allClamped {
                        bottomRow -= 1
                        trimmedBot += 1
                    } else {
                        break
                    }
                }
                if trimmedBot >= 8 {
                    botY = max(topY + 16, bottomRow - 2)
                }
            }
        }

        let ciY = CGFloat(fullH - botY)
        return CGRect(
            x: CGFloat(minX),
            y: ciY,
            width: CGFloat(max(16, maxX - minX)),
            height: CGFloat(max(16, botY - topY))
        )
    }

    private func capturePreviewTransitionSnapshot() -> UIImage? {
        let isRouteA = activeProfile.route == .routeANativeAPI
        guard isRouteA ? routeAEngine.session.isRunning : routeBEngine.session.isRunning else {
            return nil
        }
        let activeBuffer: CVPixelBuffer? = isRouteA
            ? routeAEngine.latestCapturedBuffer()
            : (routeBEngine.latestCapturedWideBuffer() ?? routeBEngine.latestCapturedStereoBuffers()?.0)
        guard let buffer = activeBuffer else { return nil }
        let normAngle = ((Int(previewVideoRotationAngle.rounded()) % 360) + 360) % 360
        let cgOrientation: CGImagePropertyOrientation
        switch normAngle {
        case 90: cgOrientation = .right
        case 270: cgOrientation = .left
        case 180: cgOrientation = .down
        default: cgOrientation = .up
        }
        var ci = CIImage(cvPixelBuffer: buffer)
        let sensorRect: CGRect? = isRouteA
            ? routeAEngine.visiblePreviewNormalizedSensorRect()
            : routeBEngine.visiblePreviewNormalizedSensorRect(useUltraWide: viewfinderTools.zoomFactor < 0.99)
        if let sensorRect {
            // Map AVFoundation normalized sensor rect directly onto the raw sensor extent FIRST
            // (preserving exact 393/852 screen aspect and center alignment with ZERO 6% horizontal shift!),
            // then clamp against cleanRect only if any edge extends into Spatial EIS clamped overscan.
            let w = ci.extent.width
            let h = ci.extent.height
            var ciCrop = CGRect(
                x: ci.extent.minX + sensorRect.minX * w,
                y: ci.extent.minY + (1.0 - sensorRect.maxY) * h,
                width: sensorRect.width * w,
                height: sensorRect.height * h
            ).intersection(ci.extent)
            if isRouteA && routeAEngine.isSpatialCaptureEnabledNow {
                let cleanRect = Self.cleanActiveImageRect(for: buffer, stripClampedEdges: true)
                let safeCrop = ciCrop.intersection(cleanRect)
                if safeCrop.width > 16, safeCrop.height > 16 {
                    ciCrop = safeCrop
                }
            }
            if ciCrop.width > 16, ciCrop.height > 16 {
                ci = ci.cropped(to: ciCrop)
            }
        } else if isRouteA && routeAEngine.isSpatialCaptureEnabledNow {
            let cleanRect = Self.cleanActiveImageRect(for: buffer, stripClampedEdges: true).intersection(ci.extent)
            if cleanRect.width > 16, cleanRect.height > 16 {
                ci = ci.cropped(to: cleanRect)
            }
        }
        ci = ci.oriented(cgOrientation)
        let scale = min(1.0, 1080.0 / max(1.0, max(ci.extent.width, ci.extent.height)))
        let scaled = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = previewCIContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    private func beginPreviewTransitionSnapshot(
        fromZoom: Double? = nil,
        toZoom: Double? = nil,
        maxHoldSeconds: Double = 0.65
    ) {
        guard !isFakeCameraActive, !isPreviewLayerHiddenForPowerSaving else { return }
        if previewTransitionSnapshot == nil, let snapshot = capturePreviewTransitionSnapshot() {
            previewTransitionSnapshot = snapshot
            // Match optical focal-length morph without ever revealing edges (< 1.0):
            // - Zooming IN (e.g. 0.5x -> 1.0x): smoothly scale the sharp frame up to match destination FOV
            // - Same focal length (1.0x -> 1.0x) or zooming OUT: stay crisp at 1.0x and cross-dissolve seamlessly!
            if let fromZoom, let toZoom, fromZoom > 0.01, toZoom > fromZoom + 0.05 {
                let ratio = CGFloat(toZoom / fromZoom)
                previewTransitionScale = min(ratio, 2.0)
            } else {
                previewTransitionScale = 1.0
            }
        }
        previewTransitionDismissTask?.cancel()
        previewTransitionDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(maxHoldSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.endPreviewTransitionSnapshot()
        }
    }

    private func endPreviewTransitionSnapshot() {
        previewTransitionDismissTask?.cancel()
        previewTransitionDismissTask = nil
        if previewTransitionSnapshot != nil {
            previewTransitionSnapshot = nil
            previewTransitionScale = 1.0
        }
    }

    public func syncRouteASpatialVideoEnabledState() {
        if !supportsManualZoom && abs(viewfinderTools.zoomFactor - 1.0) > 0.005 {
            viewfinderTools.setZoomFactor(1.0)
            sessionController.updateZoomFactor(1.0)
            // Invalidate optical dedupe cache! Otherwise rotating Portrait(3x) -> Landscape(1x) -> Portrait
            // and tapping 3x again sees `lastAppliedOpticalTools.zoomFactor == 3.0` and drops the tap!
            lastAppliedOpticalTools = nil
            dynamicEISLock.lock()
            cachedUserZoomForMotion = 1.0
            dynamicEISLock.unlock()
            if activeProfile.route == .routeANativeAPI, !isFakeCameraActive {
                // Pure 60fps live optical glide on the SAME Dual-Wide lens (ZERO beginConfiguration, ZERO freeze!)
                routeAEngine.rampZoomImmediately(to: 1.0)
            } else {
                syncHardwareOpticalControls(debounced: false, animateZoom: true)
            }
        }
        guard activeProfile.route == .routeANativeAPI, !isFakeCameraActive else { return }
        let wantSpatial = shouldEnableRouteASpatialVideo
        routeASpatialArmTask?.cancel()
        routeASpatialArmTask = nil
        guard lastAppliedRouteASpatialEnabled != wantSpatial else { return }
        commitRouteASpatialToggle(wantSpatial: wantSpatial, restoreZoom: viewfinderTools.zoomFactor)
    }

    private func commitRouteASpatialToggle(wantSpatial: Bool, restoreZoom: Double) {
        lastAppliedRouteASpatialEnabled = wantSpatial
        // Both sides of the toggle sit at matched 1.0x FOV -> zero ghosting, zero scale jump!
        beginPreviewTransitionSnapshot(fromZoom: 1.0, toZoom: 1.0, maxHoldSeconds: 0.45)
        routeAEngine.setSpatialVideoEnabled(
            wantSpatial,
            restoreZoomFactor: restoreZoom
        ) { [weak self] in
            Task { @MainActor [weak self] in
                self?.endPreviewTransitionSnapshot()
            }
        }
    }

    /// Mirrors Apple Native Camera's low-power idle preview:
    /// Gates off unused `AVCaptureVideoDataOutput` DMA streams, microphone DSP, and the unused lens
    /// preview layer whenever not recording, not capturing a photo, Watch is disconnected, and AI tracking is off.
    public func syncIdlePowerSavingState(forceWakeVideoData: Bool = false, forceWakeStereo: Bool = false) {
        guard !isFakeCameraActive else { return }
        let isRec = sessionController.phase.isRecording
        let isRecOrPaused = sessionController.phase.isRecordingOrPaused
        let isSpatial3D = sessionController.isCapturingSpatial3D
        let previewingUW = viewfinderTools.zoomFactor < 0.99
        let needsVideoData = forceWakeVideoData
            || isRec
            || isAppleWatchConnected
            || isBackgroundPiPEnabled
            || isPictureInPictureActive
            || subjectTracker.isEnabled
        let needsStereoRightEye = forceWakeStereo
            || (isRec && isSpatial3D)
        // Keep audio connection continuously enabled across Pause -> Resume (and off whenever idle!)
        // so pausing/resuming or taking a photo while paused never causes a mic timeline discontinuity.
        // Also enable opt-in blow-to-wake audio DSP strictly when blowToWakeEnabled && blackout is active & NOT locked!
        let needsBlowWakeAudio = blowToWakeEnabled
            && isPreviewLayerHiddenForPowerSaving
            && DarkScreenLockPolicy.allowsWake(source: .blowPuff, isLocked: isBlackoutScreenLocked)
        let needsAudio = isRecOrPaused || cinemaControls.showCinemaHUD || needsBlowWakeAudio
        routeBEngine.setIdlePowerSavingState(
            needsVideoData: needsVideoData,
            needsStereoRightEye: needsStereoRightEye,
            needsAudio: needsAudio,
            previewingUltraWide: previewingUW
        )
        routeBEngine.setBlowWakeCallbackEnabled(needsBlowWakeAudio)
        routeAEngine.setVisionFrameCallbackEnabled(subjectTracker.isEnabled)
        routeAEngine.setBlowWakeCallbackEnabled(needsBlowWakeAudio)
    }

    public func setZoomFactor(_ zoom: Double, animated: Bool = true) {
        registerViewfinderUserInteraction()
        lastAutoZoomTarget = nil
        if !supportsManualZoom {
            // Apple Safe Guardrail Mode or active Route A Spatial recording locks zoom strictly at 1.0x
            if abs(viewfinderTools.zoomFactor - 1.0) > 0.005 {
                viewfinderTools.setZoomFactor(1.0)
                sessionController.updateZoomFactor(1.0)
                dynamicEISLock.lock()
                cachedUserZoomForMotion = 1.0
                dynamicEISLock.unlock()
                syncHardwareOpticalControls(debounced: false, animateZoom: animated)
            }
            return
        }
        let minAllowed = supportsUltraWideZoom ? ViewfinderToolsState.zoomRange.lowerBound : 1.0
        let maxAllowed: Double = {
            if isFakeCameraActive { return ViewfinderToolsState.zoomRange.upperBound }
            switch activeProfile.route {
            case .routeANativeAPI: return routeAEngine.maxUserZoomFactor
            case .routeBCustomMultiCam: return routeBEngine.maxUserZoomFactor
            }
        }()
        let clampedInput = min(max(zoom, minAllowed), maxAllowed)
        let before = viewfinderTools.zoomFactor
        viewfinderTools.setZoomFactor(clampedInput)
        guard viewfinderTools.zoomFactor != before else { return }
        sessionController.updateZoomFactor(viewfinderTools.zoomFactor)
        refreshSpatialSafetyAlerts()
        dynamicEISLock.lock()
        cachedUserZoomForMotion = viewfinderTools.zoomFactor
        dynamicEISLock.unlock()
        syncIdlePowerSavingState()
        // Discrete button taps (0.5x / 1x / 2x / 3x) start immediately (0ms debounce!) with cinema optical ramp;
        // continuous pinch/scrub coalesces smoothly at 16ms intervals.
        if animated {
            syncHardwareOpticalControls(debounced: false, animateZoom: true)
        } else {
            syncHardwareOpticalControls(debounced: true, debounceMilliseconds: 16, animateZoom: false)
        }
    }

    public func cancelShutterCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        activeCountdownSeconds = nil
    }

    /// Handles physical hardware shutter presses from Bluetooth HID shutter remotes, iPhone Volume buttons,
    /// AirPods stem clicks, Camera Control (`AVCaptureEventInteraction`), and DockKit gimbals:
    /// - Video Idle -> Start recording (with 0.65s bounce shield so BT remotes never stop at 1s!)
    /// - Video Recording -> Single click: Pause | Double click: Capture photo WITHOUT pausing | Long press 1s: Stop & Save
    /// - Video Paused -> Single click: Resume | Double click: Capture photo | Long press 1s: Stop & Save
    /// - Photo Idle -> Instant photo capture
    public func handleHardwareShutterEvent(
        source: HardwareShutterSource,
        phase: HardwareShutterPhase
    ) {
        if (source == .systemPrimary || source == .systemSecondary)
            && !DarkScreenLockPolicy.allowsWake(source: .volumeButton, isLocked: isBlackoutScreenLocked) {
            return
        }
        let now = Date().timeIntervalSinceReferenceDate
        let effects = hardwareShutterStateMachine.handleEvent(
            source: source,
            phase: phase,
            at: now,
            context: currentHardwareShutterContext()
        )
        applyHardwareShutterEffects(effects)
    }

    private func currentHardwareShutterContext() -> HardwareShutterContext {
        HardwareShutterContext(
            mediaKind: viewfinderTools.mediaKind,
            isRecording: sessionController.phase.isRecording,
            isPaused: sessionController.phase.isPaused,
            isCountdownActive: activeCountdownSeconds != nil
        )
    }

    private func applyHardwareShutterEffects(_ effects: [HardwareShutterEffect]) {
        for effect in effects {
            switch effect {
            case .startVideoOrCountdown:
                triggerPrimaryShutter()
            case .capturePhotoOrCountdown:
                triggerPrimaryShutter()
            case .cancelCountdown:
                cancelShutterCountdown()
            case .pauseRecording:
                if sessionController.phase.isRecording {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    togglePauseRecording()
                }
            case .resumeRecording:
                if sessionController.phase.isPaused {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    togglePauseRecording()
                }
            case .captureStillWhileRecording:
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                captureSpatialPhoto()
            case .stopAndSaveRecording:
                if sessionController.phase.isRecordingOrPaused {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    stopRecording()
                }
            case .cancelLongPressCheck:
                hardwareLongPressTask?.cancel()
                hardwareLongPressTask = nil
            case .cancelSingleClickCommit:
                hardwareSingleClickTask?.cancel()
                hardwareSingleClickTask = nil
            case .scheduleLongPressCheck(let delaySeconds, let token):
                hardwareLongPressTask?.cancel()
                hardwareLongPressTask = Task { @MainActor [weak self] in
                    let ns = UInt64(max(0.05, delaySeconds) * 1_000_000_000)
                    try? await Task.sleep(nanoseconds: ns)
                    guard !Task.isCancelled, let self else { return }
                    let followUp = self.hardwareShutterStateMachine.handleLongPressTimeout(
                        token: token,
                        at: Date().timeIntervalSinceReferenceDate,
                        context: self.currentHardwareShutterContext()
                    )
                    self.applyHardwareShutterEffects(followUp)
                }
            case .scheduleSingleClickCommit(let delaySeconds, let token):
                hardwareSingleClickTask?.cancel()
                hardwareSingleClickTask = Task { @MainActor [weak self] in
                    let ns = UInt64(max(0.05, delaySeconds) * 1_000_000_000)
                    try? await Task.sleep(nanoseconds: ns)
                    guard !Task.isCancelled, let self else { return }
                    let followUp = self.hardwareShutterStateMachine.handleSingleClickTimeout(
                        token: token,
                        at: Date().timeIntervalSinceReferenceDate,
                        context: self.currentHardwareShutterContext()
                    )
                    self.applyHardwareShutterEffects(followUp)
                }
            }
        }
    }

    /// Unified shutter entrypoint used by on-screen shutter button AND hardware triggers:
    /// - If recording or paused: stops immediately
    /// - If countdown is running: cancels countdown
    /// - If 3s/10s timer is selected: counts down with haptic ticks before shooting/recording
    public func triggerPrimaryShutter() {
        if sessionController.phase.isRecordingOrPaused {
            stopRecording()
            return
        }
        if activeCountdownSeconds != nil {
            cancelShutterCountdown()
            return
        }
        let delay = viewfinderTools.timerOption.rawValue
        guard delay > 0 else {
            executeImmediatePrimaryCapture()
            return
        }
        countdownTask?.cancel()
        countdownTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let haptic = UIImpactFeedbackGenerator(style: .light)
            haptic.prepare()
            for remaining in stride(from: delay, through: 1, by: -1) {
                guard !Task.isCancelled else { return }
                self.activeCountdownSeconds = remaining
                haptic.impactOccurred()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard !Task.isCancelled else { return }
            self.activeCountdownSeconds = nil
            self.countdownTask = nil
            self.executeImmediatePrimaryCapture()
        }
    }

    private func executeImmediatePrimaryCapture() {
        if viewfinderTools.mediaKind == .spatialPhoto {
            captureSpatialPhoto()
        } else {
            startRecording()
        }
    }

    public func cycleTorch() {
        viewfinderTools.cycleTorch()
        syncHardwareOpticalControls()
    }

    public func unlockAEAF() {
        viewfinderTools.unlockAEAF()
        syncHardwareOpticalControls()
        statusMessage = "Continuous Auto Focus & Exposure"
    }

    public func cycleCinemaShutterAngle() {
        UISelectionFeedbackGenerator().selectionChanged()
        cinemaControls.cycleShutterAngle()
        syncHardwareOpticalControls()
    }

    public func setCinemaManualISO(_ iso: Double) {
        cinemaControls.setManualISO(iso)
        syncHardwareOpticalControls()
    }

    public func cycleCinemaWhiteBalance() {
        UISelectionFeedbackGenerator().selectionChanged()
        cinemaControls.cycleWhiteBalancePreset()
        syncHardwareOpticalControls()
    }

    public func setCinemaWhiteBalanceKelvin(_ kelvin: Double) {
        cinemaControls.setWhiteBalanceKelvin(kelvin)
        syncHardwareOpticalControls()
    }

    public func cycleCinemaFrameGuide() {
        UISelectionFeedbackGenerator().selectionChanged()
        cinemaControls.cycleFrameGuide()
    }

    public func cycleCinemaColorSpace() {
        guard !sessionController.phase.isRecordingOrPaused else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        cinemaControls.cycleColorSpace()
        routeBEngine.preferAppleLog = (cinemaControls.colorSpace == .appleLog)
        let targetHDR = cinemaControls.colorSpace != .rec709
        if activeProfile.hdrMode.isHDR != targetHDR {
            isAutoQualityEnabled = false
            selectProfile(SpatialCaptureProfile.forTier(activeProfile.qualityTier, hdr: targetHDR))
        } else {
            lastConfiguredProfile = nil
            configureActiveEngine(debounced: true)
        }
    }

    public func resetCinemaControls() {
        UISelectionFeedbackGenerator().selectionChanged()
        let wasLog = cinemaControls.colorSpace == .appleLog
        cinemaControls.resetToAuto()
        routeBEngine.preferAppleLog = false
        syncHardwareOpticalControls()
        if wasLog {
            lastConfiguredProfile = nil
            configureActiveEngine(debounced: true)
        }
    }

    public func syncHardwareOpticalControls(
        debounced: Bool = true,
        debounceMilliseconds: UInt64 = 80,
        animateZoom: Bool = true,
        explicitTapFocus: Bool = false
    ) {
        let tools = viewfinderTools
        let cinema = cinemaControls
        // Distinct guard: avoid redundant AVCaptureDevice lock/unlock when optical & cinema states haven't changed
        if let last = lastAppliedOpticalTools,
           lastAppliedCinemaControls == cinema,
           last.focusPoint == tools.focusPoint,
           last.isFocusLocked == tools.isFocusLocked,
           last.useManualLensPosition == tools.useManualLensPosition,
           last.manualLensPosition == tools.manualLensPosition,
           last.isAEAFLocked == tools.isAEAFLocked,
           last.exposureBiasEV == tools.exposureBiasEV,
           last.torchMode == tools.torchMode,
           last.zoomFactor == tools.zoomFactor {
            return
        }
        opticalSyncTask?.cancel()
        opticalSyncTask = Task { @MainActor in
            if debounced {
                try? await Task.sleep(nanoseconds: debounceMilliseconds * 1_000_000)
                guard !Task.isCancelled else { return }
            }
            let current = self.viewfinderTools
            let currentCinema = self.cinemaControls
            self.lastAppliedOpticalTools = current
            self.lastAppliedCinemaControls = currentCinema
            // Pass custom lensPosition ONLY when the user explicitly drags the Manual Focus slider;
            // plain Focus Lock freezes both lenses at their exact current sharp autofocus position!
            let lensPos: Double? = (current.isFocusLocked && current.useManualLensPosition) ? current.manualLensPosition : nil
            let devicePt = self.resolvedCaptureDevicePoint(for: current.focusPoint)
            let fastTrackAF = self.subjectTracker.isEnabled && self.subjectTracker.isUserPinned
            self.routeBEngine.applyOpticalControls(
                focusPoint: current.focusPoint,
                deviceFocusPoint: devicePt,
                fastTrackingAF: fastTrackAF,
                explicitTapFocus: explicitTapFocus,
                lockFocus: current.isFocusLocked,
                manualLensPosition: lensPos,
                lockExposure: current.isAEAFLocked,
                exposureBiasEV: current.exposureBiasEV,
                torchMode: current.torchMode,
                zoomFactor: current.zoomFactor,
                animateZoom: animateZoom,
                cinema: currentCinema,
                frameRate: self.activeProfile.frameRate
            )
            self.syncCoolingStabilization()
            self.routeAEngine.applyOpticalControls(
                focusPoint: current.focusPoint,
                deviceFocusPoint: devicePt,
                fastTrackingAF: fastTrackAF,
                explicitTapFocus: explicitTapFocus,
                lockFocus: current.isFocusLocked,
                manualLensPosition: lensPos,
                lockExposure: current.isAEAFLocked,
                exposureBiasEV: current.exposureBiasEV,
                torchMode: current.torchMode,
                zoomFactor: current.zoomFactor,
                animateZoom: animateZoom,
                cinema: currentCinema,
                frameRate: self.activeProfile.frameRate
            )
        }
    }

    public func toggleClipSelection(_ id: UUID) {
        if selectedClipIDs.contains(id) {
            selectedClipIDs.remove(id)
        } else {
            selectedClipIDs.insert(id)
        }
    }

    public func batchExportSelectedClips(format: StereoExportFormat, swapEyes: Bool = false) {
        let targets = recordedClips.filter { selectedClipIDs.contains($0.id) }
        guard !targets.isEmpty else { return }
        isExporting = true
        batchExportProgress = "Converting 0/\(targets.count)…"

        Task {
            defer {
                isExporting = false
                batchExportProgress = nil
            }
            var succeeded = 0
            for (index, clip) in targets.enumerated() {
                batchExportProgress = "Converting \(index + 1)/\(targets.count) (\(format.displayName))…"
                let exportURL = clip.url
                    .deletingPathExtension()
                    .appendingPathExtension("\(format.rawValue).\(format.fileExtension)")
                do {
                    _ = try await exporter.exportStereoVideo(
                        sourceURL: clip.url,
                        destinationURL: exportURL,
                        format: format,
                        swapEyes: swapEyes
                    )
                    succeeded += 1
                } catch {
                    statusMessage = "Skipped \(clip.filename): \(error.localizedDescription)"
                }
            }
            selectedClipIDs.removeAll()
            statusMessage = "Batch converted \(succeeded)/\(targets.count) clips to \(format.displayName)."
        }
    }

    public func updateBitrate(_ value: Double) {
        bitrateMbps = value
        let tuned = sessionController.activeProfile.withBitrateMbps(value)
        sessionController.selectProfile(tuned)
    }

    /// Suspends or resumes camera hardware & accelerometer when switching away from / back to
    /// the Capture tab so browsing Library, AI Copilot, or Optics Settings draws zero camera power.
    public func setCaptureTabActive(_ active: Bool) {
        if !active {
            guard !sessionController.phase.isRecordingOrPaused else { return }
            isCaptureTabActive = false
            cancelIdlePreviewAutoDim()
            restoreScreenBrightnessAfterCoolingDim()
            suspendCameraHardwareForPowerSaving()
        } else {
            let needsResume = !isCaptureTabActive || isCameraSuspendedForPowerSaving
            isCaptureTabActive = true
            if needsResume || lastConfiguredProfile == nil {
                resumeCameraHardwareIfNeeded()
            }
            if !sessionController.phase.isRecordingOrPaused && autoDimScreenDuringRecording {
                scheduleIdlePreviewAutoDim()
            }
        }
    }

    public func suspendCameraHardwareForPowerSaving() {
        guard !sessionController.phase.isRecordingOrPaused,
              !isPictureInPictureActive else { return }
        configureTask?.cancel()
        configureTask = nil
        cancelShutterCountdown()
        if motionManager.isDeviceMotionActive {
            motionManager.stopDeviceMotionUpdates()
        }
        if motionManager.isAccelerometerActive {
            motionManager.stopAccelerometerUpdates()
        }
        if isFakeCameraActive {
            fakeCameraEngine.stopRunning()
        }
        isCameraSuspendedForPowerSaving = true
        lastConfiguredProfile = nil
        Task { [weak self] in
            guard let self else { return }
            await self.routeBEngine.stopRunning()
            await self.routeAEngine.stopRunning()
        }
    }

    public func resumeCameraHardwareIfNeeded() {
        guard isCaptureTabActive else { return }
        isCameraSuspendedForPowerSaving = false
        if isFakeCameraActive {
            fakeCameraEngine.startRunning()
            return
        }
        startAccelerometerMonitoringIfNeeded()
        configureActiveEngine(debounced: false)
    }

    public func configureActiveEngine(debounced: Bool = false) {
        if isFakeCameraActive {
            if isCaptureTabActive && !fakeCameraEngine.isRunning {
                fakeCameraEngine.startRunning()
            }
            return
        }
        configureTask?.cancel()
        // Never spin up dual-camera sensors while the user is browsing Library / AI Chat / Optics tabs
        guard isCaptureTabActive || sessionController.phase.isRecordingOrPaused else {
            return
        }
        let profile = sessionController.activeProfile
        if debounced, lastConfiguredProfile == profile {
            return
        }
        configureTask = Task { [weak self] in
            guard let self else { return }
            if debounced {
                try? await Task.sleep(nanoseconds: 140_000_000) // 140ms debounce coalesces Seekbar / rapid taps
                guard !Task.isCancelled else { return }
            }

            let videoStatus = AVCaptureDevice.authorizationStatus(for: .video)
            let granted: Bool
            if videoStatus == .notDetermined {
                granted = await AVCaptureDevice.requestAccess(for: .video)
            } else {
                granted = (videoStatus == .authorized)
            }

            guard !Task.isCancelled else { return }
            guard granted else {
                statusMessage = "Camera permission is required to preview and record Spatial Video."
                return
            }

            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
            }

            guard !Task.isCancelled else { return }
            do {
                switch profile.route {
                case .routeANativeAPI:
                    // Always finish stopping Multi-Cam BEFORE acquiring Dual Wide hardware for Route A
                    beginPreviewTransitionSnapshot(maxHoldSeconds: 0.85)
                    await routeBEngine.stopRunning()
                    guard !Task.isCancelled else {
                        endPreviewTransitionSnapshot()
                        return
                    }
                    let wantSpatial = shouldEnableRouteASpatialVideo
                    lastAppliedRouteASpatialEnabled = wantSpatial
                    try await routeAEngine.configure(
                        profile: profile,
                        enableSpatialVideo: wantSpatial
                    )
                    guard !Task.isCancelled else {
                        endPreviewTransitionSnapshot()
                        return
                    }
                    await routeAEngine.startRunning()
                    try? await Task.sleep(nanoseconds: 140_000_000)
                    endPreviewTransitionSnapshot()
                case .routeBCustomMultiCam:
                    beginPreviewTransitionSnapshot(maxHoldSeconds: 0.85)
                    // Only stop Route A if it is actually running; otherwise hot-swap Route B in-place with zero stutter!
                    if routeAEngine.session.isRunning {
                        await routeAEngine.stopRunning()
                    }
                    guard !Task.isCancelled else {
                        endPreviewTransitionSnapshot()
                        return
                    }
                    routeBEngine.calibration = sessionController.calibration
                    routeBEngine.previewMode = previewMode
                    try await routeBEngine.configure(profile: profile)
                    guard !Task.isCancelled else {
                        endPreviewTransitionSnapshot()
                        return
                    }
                    if !routeBEngine.session.isRunning {
                        await routeBEngine.startRunning()
                    }
                    try? await Task.sleep(nanoseconds: 140_000_000)
                    endPreviewTransitionSnapshot()
                }
                lastConfiguredProfile = profile
                syncCoolingStabilization()
                syncIdlePowerSavingState()
                if statusMessage != nil { statusMessage = nil }
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    public func captureSpatialPhoto() {
        if pausedViewfinderSleep != .awake {
            wakePausedViewfinder()
        }
        captureFlashToken += 1
        let photoTimestamp = Date()
        let isUltraWideSub1x = viewfinderTools.zoomFactor < 0.99
        let isSpatial3D = sessionController.isCapturingSpatial3D
        let activeOrientation = sessionController.orientation
        let zoomLabel = viewfinderTools.formattedZoom
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withYear, .withMonth, .withDay, .withTime, .withFractionalSeconds]
        let stamp = formatter.string(from: photoTimestamp)
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: ".", with: "-")
        let prefix = isSpatial3D ? "CameraDuo_Photo_" : "CameraDuo_2D_Photo_"
        let outURL = docs.appendingPathComponent("\(prefix)\(stamp).heic")
        let isRunningTestsOrFake = isFakeCameraActive
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        let shouldSaveToPhotos = !isRunningTestsOrFake && (autoSaveToPhotos || viewfinderTools.saveDestination == .photosLibrary)
        let activeCal = calibration

        Task {
            if !isFakeCameraActive {
                // Momentarily wake data output(s) to grab a crisp frame, then immediately sleep again!
                syncIdlePowerSavingState(forceWakeVideoData: true, forceWakeStereo: isSpatial3D)
            }
            defer {
                syncIdlePowerSavingState()
            }
            let captureRouteB3DStereo = isSpatial3D && (isFakeCameraActive || activeProfile.route == .routeBCustomMultiCam)
            let captureRouteA3DStereo = isSpatial3D && !isFakeCameraActive && activeProfile.route == .routeANativeAPI && routeAEngine.isSpatialPhotoSupportedNow
            if captureRouteA3DStereo,
               let constituentPair = await routeAEngine.captureStereoPhotoPair(orientation: activeOrientation) {
                // Landscape (1×) on Route A Native Dual-Wide: genuine Apple StereoPair 3D Spatial Photo (.heic)!
                do {
                    _ = try spatialPhotoWriter.writeRectifiedSpatialPhoto(
                        wideImage: constituentPair.wide,
                        ultraWideImage: constituentPair.ultraWide,
                        orientation: activeOrientation,
                        calibration: activeCal,
                        to: outURL
                    )
                    let report = try SpatialMediaVerifier.verifySpatialPhoto(at: outURL)
                    let thumb = Self.makeImageThumbnail(from: outURL)
                    if latestCapturedMedia == nil || (latestCapturedMedia?.createdAt ?? .distantPast) <= photoTimestamp {
                        latestCapturedMedia = LatestCapturedMedia(
                            url: outURL,
                            isVideo: false,
                            createdAt: photoTimestamp,
                            thumbnail: thumb,
                            verificationBadge: report.summaryBadge
                        )
                    }
                    if shouldSaveToPhotos {
                        try await spatialPhotoWriter.saveSpatialPhotoToPhotosLibrary(fileURL: outURL)
                    }
                    if !(statusMessage?.hasPrefix("⚠️") ?? false) && !sessionController.phase.isPaused {
                        statusMessage = nil
                    }
                } catch {
                    statusMessage = "⚠️ 空間照片儲存失敗：\(error.localizedDescription)"
                }
            } else if captureRouteB3DStereo {
                // Landscape (>= 1x) on Route B Multi-Cam: capture genuine Apple StereoPair 3D Spatial Photo (.heic)
                var pair: (CVPixelBuffer, CVPixelBuffer)?
                if isFakeCameraActive {
                    pair = fakeCameraEngine.latestCapturedStereoBuffers()
                        ?? fakeCameraEngine.stepFrameSynchronously().map { ($0.left, $0.right) }
                } else {
                    pair = routeBEngine.latestCapturedStereoBuffers()
                    if pair == nil {
                        for _ in 0..<8 {
                            try? await Task.sleep(nanoseconds: 50_000_000)
                            pair = routeBEngine.latestCapturedStereoBuffers()
                            if pair != nil { break }
                        }
                    }
                }

                guard let (leftBuf, rightBuf) = pair else {
                    #if targetEnvironment(simulator)
                    statusMessage = "Simulator 預覽模式：請於實體 iPhone 拍攝空間照片並自動存入照片"
                    #else
                    statusMessage = "⚠️ 雙鏡頭尚未就緒（請切至 Route B 並稍候 1 秒再拍）"
                    #endif
                    return
                }

                do {
                    _ = try spatialPhotoWriter.writeSpatialPhoto(
                        leftBuffer: leftBuf,
                        rightBuffer: rightBuf,
                        calibration: activeCal,
                        to: outURL
                    )
                    let report = try SpatialMediaVerifier.verifySpatialPhoto(at: outURL)
                    let thumb = Self.makeImageThumbnail(from: outURL)
                    if latestCapturedMedia == nil || (latestCapturedMedia?.createdAt ?? .distantPast) <= photoTimestamp {
                        latestCapturedMedia = LatestCapturedMedia(
                            url: outURL,
                            isVideo: false,
                            createdAt: photoTimestamp,
                            thumbnail: thumb,
                            verificationBadge: report.summaryBadge
                        )
                    }
                    if shouldSaveToPhotos {
                        try await spatialPhotoWriter.saveSpatialPhotoToPhotosLibrary(fileURL: outURL)
                    }
                    if !(statusMessage?.hasPrefix("⚠️") ?? false) && !sessionController.phase.isPaused {
                        statusMessage = nil
                    }
                } catch {
                    statusMessage = "⚠️ 空間照片儲存失敗：\(error.localizedDescription)"
                }
            } else {
                // Portrait, 0.5x Ultra-Wide, OR Route A Native Spatial session: capture crisp upright HEIC photo!
                var buf: CVPixelBuffer?
                if isFakeCameraActive {
                    buf = fakeCameraEngine.latestCapturedWideBuffer()
                        ?? fakeCameraEngine.stepFrameSynchronously()?.left
                } else if activeProfile.route == .routeANativeAPI {
                    buf = routeAEngine.latestCapturedBuffer()
                    if buf == nil {
                        for _ in 0..<8 {
                            try? await Task.sleep(nanoseconds: 50_000_000)
                            buf = routeAEngine.latestCapturedBuffer()
                            if buf != nil { break }
                        }
                    }
                } else {
                    buf = isUltraWideSub1x
                        ? (routeBEngine.latestCapturedUltraWideBuffer() ?? routeBEngine.latestCapturedStereoBuffers()?.1)
                        : (routeBEngine.latestCapturedWideBuffer() ?? routeBEngine.latestCapturedStereoBuffers()?.0)
                    if buf == nil {
                        for _ in 0..<8 {
                            try? await Task.sleep(nanoseconds: 50_000_000)
                            buf = isUltraWideSub1x
                                ? (routeBEngine.latestCapturedUltraWideBuffer() ?? routeBEngine.latestCapturedStereoBuffers()?.1)
                                : (routeBEngine.latestCapturedWideBuffer() ?? routeBEngine.latestCapturedStereoBuffers()?.0)
                            if buf != nil { break }
                        }
                    }
                }

                guard let photoBuf = buf else {
                    #if targetEnvironment(simulator)
                    statusMessage = "Simulator 預覽模式：請於實體 iPhone 拍攝照片並自動存入照片"
                    #else
                    statusMessage = "⚠️ 鏡頭尚未就緒，請稍候 1 秒再拍"
                    #endif
                    return
                }

                do {
                    _ = try spatialPhotoWriter.writeStandard2DPhoto(
                        buffer: photoBuf,
                        orientation: activeOrientation,
                        to: outURL
                    )
                    let thumb = Self.makeImageThumbnail(from: outURL)
                    if latestCapturedMedia == nil || (latestCapturedMedia?.createdAt ?? .distantPast) <= photoTimestamp {
                        latestCapturedMedia = LatestCapturedMedia(
                            url: outURL,
                            isVideo: false,
                            createdAt: photoTimestamp,
                            thumbnail: thumb,
                            verificationBadge: isUltraWideSub1x ? "Ultra-Wide \(zoomLabel) Photo · HEIC" : "2D \(zoomLabel) Photo · HEIC"
                        )
                    }
                    if shouldSaveToPhotos {
                        try await spatialPhotoWriter.saveSpatialPhotoToPhotosLibrary(fileURL: outURL)
                    }
                    if !(statusMessage?.hasPrefix("⚠️") ?? false) && !sessionController.phase.isPaused {
                        statusMessage = nil
                    }
                } catch {
                    statusMessage = "⚠️ 照片儲存失敗：\(error.localizedDescription)"
                }
            }
        }
    }

    /// Starts Apple Camera-style QuickTake Spatial Video recording when user presses & holds the Photo shutter.
    public func startQuickTakeSpatialVideo() {
        guard !sessionController.phase.isRecording else { return }
        isQuickTakeRecording = true
        startRecording()
        if !sessionController.phase.isRecording {
            isQuickTakeRecording = false
        }
    }

    /// Ends QuickTake Spatial Video recording on finger release and returns cleanly to Spatial Photo mode.
    public func stopQuickTakeSpatialVideo() {
        guard isQuickTakeRecording else { return }
        isQuickTakeRecording = false
        if sessionController.phase.isRecording {
            stopRecording()
        }
    }

    public func toggleRecording() {
        if sessionController.phase.isRecordingOrPaused {
            stopRecording()
        } else {
            startRecording()
        }
    }

    public func togglePauseRecording() {
        if sessionController.phase.isPaused {
            resumeRecording()
        } else if sessionController.phase.isRecording {
            pauseRecording()
        }
    }

    public func pauseRecording() {
        let now = Date().timeIntervalSince1970
        guard sessionController.pauseRecording(at: now) else { return }
        elapsedDisplay = sessionController.elapsedSeconds(at: now)
        if !isViewfinderBlackoutEnabled && !isScreenDimmedForCooling {
            restoreScreenBrightnessAfterCoolingDim()
            schedulePausedViewfinderSleep()
        } else {
            // Stay smoothly inside AOD OLED blackout without blinding flash when pausing from blackout UI!
            isViewfinderBlackoutEnabled = true
            isScreenDimmedForCooling = false
            coolingDimTask?.cancel()
            coolingDimTask = nil
        }
        if isFakeCameraActive {
            fakeCameraEngine.pauseRecording()
        } else {
            switch activeProfile.route {
            case .routeANativeAPI:
                routeAEngine.pauseRecording()
            case .routeBCustomMultiCam:
                routeBEngine.pauseRecording()
            }
        }
        syncIdlePowerSavingState()
        statusMessage = t(.hintRecordingPaused)
    }

    public func resumeRecording() {
        let now = Date().timeIntervalSince1970
        guard sessionController.resumeRecording(at: now) else { return }
        cancelPausedViewfinderSleep()
        if !isViewfinderBlackoutEnabled {
            restoreScreenBrightnessAfterCoolingDim()
            scheduleCoolingScreenDim()
        }
        if isFakeCameraActive {
            fakeCameraEngine.resumeRecording()
        } else {
            switch activeProfile.route {
            case .routeANativeAPI:
                routeAEngine.resumeRecording()
            case .routeBCustomMultiCam:
                routeBEngine.resumeRecording()
            }
        }
        syncIdlePowerSavingState()
        statusMessage = t(.hintRecordingActive)
    }

    public func startRecording() {
        let now = Date().timeIntervalSince1970
        guard sessionController.startRecording(at: now) else {
            statusMessage = sessionController.warnings.first?.message ?? "Cannot start recording."
            return
        }

        let outputURL = makeClipURL(profile: activeProfile)
        let isRunningTestsOrFake = isFakeCameraActive
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if !isRunningTestsOrFake && (autoSaveToPhotos || viewfinderTools.saveDestination == .photosLibrary) {
            markFilenamePendingPhotosImport(outputURL.lastPathComponent)
        }
        do {
            if isFakeCameraActive {
                if !fakeCameraEngine.isRunning {
                    fakeCameraEngine.startRunning()
                }
                try fakeCameraEngine.startRecording(to: outputURL)
            } else {
                switch activeProfile.route {
                case .routeANativeAPI:
                    let thermalSafeRouteABitrate = ThermalBitrateGuard.adjustedBitrateMbps(
                        baseMbps: activeProfile.targetBitrateMbps,
                        thermalLevel: sessionController.thermalLevel
                    )
                    // Keep `AVCaptureVideoPreviewLayer` clean without overlaying a delayed `videoOutput`
                    // snapshot (which can flash stale tilted frames or mismatched EIS scale).
                    routeAEngine.onPostSpatialResetReady = nil
                    routeAEngine.startRecording(
                        to: outputURL,
                        orientation: sessionController.orientation,
                        enableSpatialVideo: sessionController.isCapturingSpatial3D,
                        targetBitrateMbps: thermalSafeRouteABitrate,
                        onLiveFrameReady: nil
                    ) { [weak self] result in
                        Task { @MainActor in
                            self?.handleFinishedClip(result: result)
                        }
                    }
                case .routeBCustomMultiCam:
                    // Thermal Dynamic Bitrate Guard: under .serious/.critical load (e.g. DockKit MagSafe + 4K HDR),
                    // preserve full 4K 30fps HDR resolution by stepping down encoder bitrate 35%–50%!
                    let thermalSafeBitrate = ThermalBitrateGuard.adjustedBitrateMbps(
                        baseMbps: activeProfile.targetBitrateMbps,
                        thermalLevel: sessionController.thermalLevel
                    )
                    let thermalSafeProfile = activeProfile.withBitrateMbps(thermalSafeBitrate)
                    try routeBEngine.startRecording(
                        to: outputURL,
                        profile: thermalSafeProfile,
                        orientation: sessionController.orientation,
                        isSpatial3D: sessionController.isCapturingSpatial3D
                    )
                    if sessionController.isCapturingSpatial3D && !cinemaControls.isManualWhiteBalance {
                        routeBEngine.syncWideWhiteBalanceToUltraWide()
                    }
                    if sessionController.isCapturingSpatial3D && viewfinderTools.zoomFactor > 1.01 {
                        // Immediately apply ISP/Metal zoom split so pre-selected manual zoom harvests FREE EIS margin!
                        lastAppliedOpticalTools = nil
                        syncHardwareOpticalControls(debounced: false, animateZoom: false)
                    }
                }
            }
            startElapsedTimer()
            cancelIdlePreviewAutoDim()
            UIApplication.shared.isIdleTimerDisabled = true
            scheduleCoolingScreenDim()
            syncCoolingStabilization()
            syncBlackoutWakeDetectorState()
            syncIdlePowerSavingState()
            statusMessage = nil
        } catch {
            sessionController.fail(reason: error.localizedDescription)
            statusMessage = error.localizedDescription
        }
    }

    private func beginRecordingSaveBackgroundTask() {
        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        guard !isRunningTests, recordingSaveBackgroundTask == .invalid else { return }
        recordingSaveBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "CameraDuo.FinalizeAndSaveClip") { [weak self] in
            Task { @MainActor [weak self] in
                self?.endRecordingSaveBackgroundTask()
            }
        }
    }

    private func endRecordingSaveBackgroundTask() {
        guard recordingSaveBackgroundTask != .invalid else { return }
        let id = recordingSaveBackgroundTask
        recordingSaveBackgroundTask = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }

    public func stopRecording() {
        guard sessionController.phase.isRecordingOrPaused else { return }
        beginRecordingSaveBackgroundTask()
        stopElapsedTimer()
        hardwareLongPressTask?.cancel()
        hardwareLongPressTask = nil
        hardwareSingleClickTask?.cancel()
        hardwareSingleClickTask = nil
        hardwareShutterStateMachine.onRecordingStopped()
        cancelPausedViewfinderSleep()
        if isViewfinderBlackoutEnabled {
            // Preserve manual dark-screen state & brightness across recording stop (zero blinding wake!).
            // Cancel only recording-specific auto-dim timers while keeping manual AOD blackout alive.
            coolingDimTask?.cancel()
            coolingDimTask = nil
            isRecordingDimmingWarning = false
            isScreenDimmedForCooling = false
            UIApplication.shared.isIdleTimerDisabled = true
        } else {
            // If only automatic cooling/paused dimming was active, restore brightness to its exact pre-auto-dim level.
            UIApplication.shared.isIdleTimerDisabled = false
            restoreScreenBrightnessAfterCoolingDim()
            if isCaptureTabActive && autoDimScreenDuringRecording && !isPreviewBrightnessLocked {
                scheduleIdlePreviewAutoDim()
            }
        }
        let duration = sessionController.stopRecording(at: Date().timeIntervalSince1970)
        elapsedDisplay = duration
        syncIdlePowerSavingState()

        if isFakeCameraActive {
            Task {
                do {
                    if let url = try await fakeCameraEngine.stopRecording() {
                        handleFinishedClip(result: .success(url))
                    } else {
                        sessionController.completeFinishing()
                        endRecordingSaveBackgroundTask()
                    }
                } catch {
                    handleFinishedClip(result: .failure(error))
                }
            }
            return
        }

        switch activeProfile.route {
        case .routeANativeAPI:
            lastAppliedOpticalTools = nil
            routeAEngine.stopRecording()
        case .routeBCustomMultiCam:
            Task {
                do {
                    if let url = try await routeBEngine.stopRecording() {
                        handleFinishedClip(result: .success(url))
                    } else {
                        sessionController.completeFinishing()
                        endRecordingSaveBackgroundTask()
                    }
                } catch {
                    handleFinishedClip(result: .failure(error))
                }
            }
        }
    }

    public func saveClipToPhotos(_ clip: RecordedSpatialClip) {
        beginRecordingSaveBackgroundTask()
        Task {
            defer { endRecordingSaveBackgroundTask() }
            do {
                try await exporter.saveToPhotosLibrary(videoURL: clip.url)
                clearFilenamePendingPhotosImport(clip.url.lastPathComponent)
                statusMessage = nil
            } catch {
                statusMessage = "⚠️ 無法存入「照片」：\(error.localizedDescription)"
            }
        }
    }

    public func markFilenamePendingPhotosImport(_ filename: String) {
        var pending = Set(UserDefaults.standard.stringArray(forKey: Self.pendingPhotosImportDefaultsKey) ?? [])
        pending.insert(filename)
        UserDefaults.standard.set(Array(pending), forKey: Self.pendingPhotosImportDefaultsKey)
    }

    public func clearFilenamePendingPhotosImport(_ filename: String) {
        var pending = Set(UserDefaults.standard.stringArray(forKey: Self.pendingPhotosImportDefaultsKey) ?? [])
        guard pending.remove(filename) != nil else { return }
        UserDefaults.standard.set(Array(pending), forKey: Self.pendingPhotosImportDefaultsKey)
    }

    /// Scans Documents on launch for any valid fragmented `.mov` left behind if the user swiped the app away
    /// or lost power before `PHPhotoLibrary` import completed, and automatically finishes importing them!
    public func recoverPendingPhotosImportsOnLaunch(
        skipPhotosUploadForTests: Bool = false
    ) async -> [URL] {
        let pending = UserDefaults.standard.stringArray(forKey: Self.pendingPhotosImportDefaultsKey) ?? []
        guard !pending.isEmpty else { return [] }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        var recovered: [URL] = []

        for filename in pending {
            let url = docs.appendingPathComponent(filename)
            guard FileManager.default.fileExists(atPath: url.path),
                  let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = attrs[.size] as? NSNumber,
                  size.int64Value > 1024 else {
                // Prune missing or empty 0-byte stubs from aborted starts
                clearFilenamePendingPhotosImport(filename)
                continue
            }
            let tracks = (try? await AVURLAsset(url: url).loadTracks(withMediaType: .video)) ?? []
            guard !tracks.isEmpty else {
                clearFilenamePendingPhotosImport(filename)
                continue
            }
            recovered.append(url)
            if !skipPhotosUploadForTests {
                do {
                    try await exporter.saveToPhotosLibrary(videoURL: url)
                    clearFilenamePendingPhotosImport(filename)
                } catch {
                    // Keep in pending list so a subsequent launch (after Photos permission is granted) retries!
                }
            }
        }
        return recovered
    }

    public var mcpBaseURLString: String {
        let host = CameraDuoMCPServer.localIPv4Address(preferLAN: mcpAllowLAN)
        return "http://\(host):\(mcpPort)"
    }

    public var mcpHTTPSBaseURLString: String {
        let host = CameraDuoMCPServer.localIPv4Address(preferLAN: mcpAllowLAN)
        return "https://\(host):\(mcpHTTPSPort)"
    }

    public var mcpServiceEndpointURL: String {
        "\(mcpBaseURLString)/mcp"
    }

    public var mcpPageEndpointURL: String {
        "\(mcpBaseURLString)/mcp.html"
    }

    public var mcpClientConfigJSON: String {
        """
        {
          "mcpServers": {
            "cameraduo-iphone": {
              "url": "\(mcpServiceEndpointURL)"
            }
          }
        }
        """
    }

    /// Client-triggered biometric authorization: invoked when an external AI client pokes `POST /mcp`,
    /// `POST /api/v1/command`, or `POST /api/v1/authorize`. Wakes OLED blackout automatically and presents
    /// a single coalesced Face ID / Touch ID / Passcode prompt on the iPhone — no pre-unlock in the app required!
    public func requestMCPWriteUnlock(client: String? = nil, reason: String, durationSeconds: TimeInterval = 900) async -> MCPWriteUnlockResult {
        if isMCPWriteUnlocked {
            return MCPWriteUnlockResult(
                unlocked: true,
                expiresInSeconds: mcpWriteUnlockRemainingSeconds,
                method: "biometric-lease",
                message: "MCP write access is already authorized on iPhone."
            )
        }
        if let existing = pendingMCPUnlockTask {
            return await existing.value
        }
        let callerLabel = (client?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "AI Client"
        let task = Task { @MainActor [weak self] () -> MCPWriteUnlockResult in
            guard let self else {
                return MCPWriteUnlockResult(unlocked: false, expiresInSeconds: 0, method: "cancelled", message: "App unavailable")
            }
            self.mcpPendingAuthClient = callerLabel
            defer {
                self.pendingMCPUnlockTask = nil
                self.mcpPendingAuthClient = nil
            }
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
                return MCPWriteUnlockResult(
                    unlocked: false,
                    expiresInSeconds: 0,
                    method: "xctest-non-interactive",
                    message: "Biometric prompt skipped in non-interactive XCTest."
                )
            }
            // Wake from OLED blackout / dim so the user immediately sees the client's authorization request.
            if self.isPreviewLayerHiddenForPowerSaving || self.isRecordingDimmingWarning || self.isIdlePreviewDimming {
                self.wakeFromViewfinderBlackout(forceUnlock: true)
            }
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            self.statusMessage = "🔐 \(callerLabel) 請求授權操作相機…"

            let context = LAContext()
            var error: NSError?
            guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
                return MCPWriteUnlockResult(
                    unlocked: false,
                    expiresInSeconds: 0,
                    method: "unavailable",
                    message: error?.localizedDescription ?? "Face ID / Touch ID / Passcode unavailable."
                )
            }
            let clampedDuration = max(60, min(durationSeconds, 3600))
            let minutes = max(1, Int((clampedDuration / 60.0).rounded()))
            let localizedReason = "\(callerLabel): \(reason) (\(minutes) min)"
            let approved: (Bool, String?) = await withCheckedContinuation { continuation in
                context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: localizedReason) { ok, err in
                    continuation.resume(returning: (ok, err?.localizedDescription))
                }
            }
            if approved.0 {
                self.mcpWriteUnlockExpiresAt = Date().addingTimeInterval(clampedDuration)
                self.mcpAuthorizedClientName = callerLabel
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                self.statusMessage = "🔓 已授權 \(callerLabel)（\(minutes) 分鐘）"
                return MCPWriteUnlockResult(
                    unlocked: true,
                    expiresInSeconds: Int(clampedDuration),
                    method: "device-owner-biometric",
                    message: "Authorized \(callerLabel) via Face ID / Touch ID / Passcode for \(minutes) minutes."
                )
            } else {
                self.statusMessage = "🔒 已拒絕 \(callerLabel) 的授權請求"
                return MCPWriteUnlockResult(
                    unlocked: false,
                    expiresInSeconds: 0,
                    method: "denied",
                    message: approved.1 ?? "User canceled biometric authorization on iPhone."
                )
            }
        }
        pendingMCPUnlockTask = task
        return await task.value
    }

    public func lockMCPWriteAccess() {
        mcpWriteUnlockExpiresAt = nil
        mcpAuthorizedClientName = nil
        statusMessage = "🔒 已撤銷 AI 寫入授權"
    }

    /// Rich live state snapshot for MCP `get_camera_state` and all mutating MCP tool responses.
    public func makeMCPAppStateSnapshot() -> MCPAppStateSnapshot {
        if !UIDevice.current.isBatteryMonitoringEnabled {
            UIDevice.current.isBatteryMonitoringEnabled = true
        }
        let phaseString: String = {
            switch viewfinderPowerSavePhase {
            case .awake: return "awake"
            case .dimming: return "dimming"
            case .alwaysOn: return "alwaysOn"
            }
        }()
        let batteryStateString: String = {
            switch UIDevice.current.batteryState {
            case .charging: return "charging"
            case .full: return "full"
            case .unplugged: return "unplugged"
            default: return "unknown"
            }
        }()
        let rawBattery = Double(UIDevice.current.batteryLevel)
        let roundedBattery = rawBattery >= 0 ? (rawBattery * 100.0).rounded() / 100.0 : -1.0
        let screenBright = (Double(UIScreen.main.brightness) * 1000.0).rounded() / 1000.0
        let isRouteA = activeProfile.route == .routeANativeAPI
        let exposureMetrics = isRouteA
            ? routeAEngine.currentAmbientExposureMetrics()
            : routeBEngine.currentAmbientExposureMetrics()
        let liveLensPos = (isRouteA
            ? routeAEngine.currentLensPosition()
            : routeBEngine.currentWideLensPosition()) ?? viewfinderTools.manualLensPosition
        let focusModeStr: String = {
            if viewfinderTools.isFocusLocked { return "locked-manual" }
            if viewfinderTools.isAEAFLocked { return "aeaf-locked" }
            if subjectTracker.isEnabled && (subjectTracker.isUserPinned || subjectTracker.activeTarget != nil) {
                return "tracked-continuous-af"
            }
            return "continuous-af"
        }()
        let meteringModeStr: String = {
            if cinemaControls.isManualExposure { return "manual-cinema" }
            if viewfinderTools.isAEAFLocked { return "aeaf-locked" }
            if subjectTracker.isEnabled && (subjectTracker.isUserPinned || subjectTracker.activeTarget != nil) {
                return "tracked-subject-ae"
            }
            return "center-weighted-continuous"
        }()
        let activeLensStr: String = {
            if viewfinderTools.zoomFactor < 0.99 { return "ultra-wide-0.5x" }
            if viewfinderTools.zoomFactor >= 1.95 {
                return String(format: "wide-%.1fx", viewfinderTools.zoomFactor)
            }
            if sessionController.isCapturingSpatial3D && viewfinderTools.mediaKind == .spatialVideo {
                return isRouteA ? "dual-wide-spatial-3d" : "multicam-wide+ultrawide-3d"
            }
            return "wide-1x"
        }()
        return MCPAppStateSnapshot(
            controller: sessionController,
            tools: viewfinderTools,
            previewMode: previewMode,
            clipCount: recordedClips.count,
            appleNativeGuardrailMode: isAppleNativeGuardrailMode,
            previewBrightness: viewfinderPreviewBrightness,
            isPreviewBrightnessLocked: isPreviewBrightnessLocked,
            screenBrightness: screenBright,
            viewfinderPowerSavePhase: phaseString,
            isPreviewBlackoutActive: isPreviewLayerHiddenForPowerSaving,
            isBlackoutScreenLocked: isBlackoutScreenLocked,
            autoLockDarkScreenEnabled: autoLockDarkScreenEnabled,
            isIdleTimerDisabled: UIApplication.shared.isIdleTimerDisabled,
            autoDimScreenDuringRecording: autoDimScreenDuringRecording,
            autoDisableEISForCooling: autoDisableEISForCooling,
            doubleKnockToWakeEnabled: doubleKnockToWakeEnabled,
            blowToWakeEnabled: blowToWakeEnabled,
            autoSaveToPhotos: autoSaveToPhotos,
            isAutoQualityEnabled: isAutoQualityEnabled,
            qualityLadderIndex: qualityLadderIndex,
            language: language.rawValue,
            batteryLevel: roundedBattery,
            batteryState: batteryStateString,
            isLowPowerModeEnabled: ProcessInfo.processInfo.isLowPowerModeEnabled,
            supportsManualZoom: supportsManualZoom,
            supportsUltraWideZoom: supportsUltraWideZoom,
            isRouteASpatialCaptureEnabled: routeAEngine.isSpatialCaptureEnabledNow,
            isRouteASpatialCaptureSupported: routeAEngine.isSpatialCaptureSupportedNow,
            isDocked: dockKitState.isDocked,
            dynamicEISMarginPercent: activeDynamicEIS.marginPercent,
            subjectTrackingEnabled: subjectTracker.isEnabled,
            isSubjectPinned: subjectTracker.isUserPinned,
            activeTrackedSubject: subjectTracker.activeTarget?.regionKind.rawValue,
            hudTiltDegrees: continuousTiltDegrees,
            activeLens: activeLensStr,
            focusMode: focusModeStr,
            liveLensPosition: (liveLensPos * 1000.0).rounded() / 1000.0,
            meteringMode: meteringModeStr,
            liveISO: exposureMetrics?.iso,
            liveExposureDurationSeconds: exposureMetrics?.exposureSeconds,
            lensApertureFNumber: exposureMetrics?.lensAperture,
            ambientLightLevel: ambientLightLevel.rawValue,
            cameraHardwareSuspended: isCameraSuspendedForPowerSaving,
            mcpWriteUnlocked: isMCPWriteUnlocked,
            mcpWriteUnlockRemainingSeconds: mcpWriteUnlockRemainingSeconds
        )
    }

    public func setDockKitTrackingMode(_ mode: DockKitTrackingMode) {
        let shouldFollow = DockKitGimbalState.resolvedFollowEnabled(for: mode)
        subjectTracker.autoFollowDockKit = shouldFollow
        if mode == .customStereoTracking && !subjectTracker.isEnabled {
            subjectTracker.isEnabled = true
            syncIdlePowerSavingState()
            if isFakeCameraActive {
                ingestSubjectDetections(fakeCameraEngine.latestSyntheticDetections())
            }
        }
        Task {
            if !shouldFollow {
                await dockKitController.stopVelocityImmediately()
            }
            await dockKitController.setTrackingMode(mode)
        }
    }

    public func setDockKitFraming(_ position: DockKitFramingPosition) {
        Task {
            await dockKitController.setFramingPosition(position)
        }
    }

    public func recenterDockKitGimbal() {
        Task {
            await dockKitController.recenter()
        }
    }

    public func animateDockKitGimbal(_ preset: DockKitAnimationPreset) {
        Task {
            await dockKitController.animate(preset)
        }
    }

    public func setDockKitStereoSafeLimit(_ enabled: Bool) {
        dockKitController.applyStereoSafeLimits(enabled: enabled)
    }

    public func sendChatPrompt(_ prompt: String) {
        let userMsg = AIChatMessage(role: .user, text: prompt, timestamp: Date().timeIntervalSince1970)
        chatMessages.append(userMsg)
        isChatResponding = true

        Task {
            defer { isChatResponding = false }
            let bridge = ViewModelMCPBridge(viewModel: self)
            let router = CameraDuoMCPRouter(handler: bridge)
            let engine = CameraDuoAIChatEngine(router: router)

            if chatConfig.mode != .onDeviceMCP {
                let remoteReply = await callRemoteLLMChat(prompt: prompt, engine: engine)
                chatMessages.append(remoteReply)
            } else {
                let reply = await engine.respondOnDevice(to: prompt, timestamp: Date().timeIntervalSince1970)
                chatMessages.append(reply)
            }
        }
    }

    public func selectChatBackendMode(_ newMode: AIChatBackendMode) {
        persistChatConfig()
        var next = AIChatBackendConfig(mode: newMode)
        next.applyProviderDefaults(for: newMode)
        if newMode != .onDeviceMCP {
            if let savedEndpoint = UserDefaults.standard.string(forKey: Self.aiChatEndpointPrefixKey + newMode.rawValue), !savedEndpoint.isEmpty {
                next.endpointURL = savedEndpoint
            }
            if let savedModel = UserDefaults.standard.string(forKey: Self.aiChatModelPrefixKey + newMode.rawValue), !savedModel.isEmpty {
                next.model = savedModel
            }
            next.apiKey = readKeychainSecret(account: newMode.rawValue) ?? ""
        }
        chatConfig = next
        UserDefaults.standard.set(newMode.rawValue, forKey: Self.aiChatModeDefaultsKey)
    }

    public func persistChatConfig() {
        let mode = chatConfig.mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.aiChatModeDefaultsKey)
        guard mode != .onDeviceMCP else { return }
        UserDefaults.standard.set(chatConfig.endpointURL, forKey: Self.aiChatEndpointPrefixKey + mode.rawValue)
        UserDefaults.standard.set(chatConfig.model, forKey: Self.aiChatModelPrefixKey + mode.rawValue)
        writeKeychainSecret(chatConfig.apiKey, account: mode.rawValue)
    }

    private func loadPersistedChatConfig() {
        guard let rawMode = UserDefaults.standard.string(forKey: Self.aiChatModeDefaultsKey),
              let mode = AIChatBackendMode(rawValue: rawMode) else { return }
        var loaded = AIChatBackendConfig(mode: mode)
        loaded.applyProviderDefaults(for: mode)
        if mode != .onDeviceMCP {
            if let savedEndpoint = UserDefaults.standard.string(forKey: Self.aiChatEndpointPrefixKey + mode.rawValue), !savedEndpoint.isEmpty {
                loaded.endpointURL = savedEndpoint
            }
            if let savedModel = UserDefaults.standard.string(forKey: Self.aiChatModelPrefixKey + mode.rawValue), !savedModel.isEmpty {
                loaded.model = savedModel
            }
            loaded.apiKey = readKeychainSecret(account: mode.rawValue) ?? ""
        }
        chatConfig = loaded
    }

    private func writeKeychainSecret(_ secret: String, account: String) {
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.aiKeychainService,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(baseQuery as CFDictionary)
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return }
        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(addQuery as CFDictionary, nil)
    }

    private func readKeychainSecret(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.aiKeychainService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// 1-tap connection test inside AI Copilot Settings for Gemini, Claude, LiteLLM, or OpenAI endpoints.
    public func testChatBackendConnection() async -> (ok: Bool, message: String) {
        guard let spec = CameraDuoAIChatEngine.makeRequest(
            config: chatConfig,
            history: [],
            userPrompt: "Reply with OK only."
        ), let url = URL(string: spec.urlString) else {
            return (false, "Invalid endpoint URL.")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        for (k, v) in spec.headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        req.httpBody = spec.body
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let parsed = CameraDuoAIChatEngine.parseProviderResponse(mode: chatConfig.mode, data: data)
            if (200..<300).contains(code), parsed.errorMessage == nil {
                return (true, "✓ Connected to \(chatConfig.mode.displayName) (\(chatConfig.model))")
            }
            return (false, "HTTP \(code): \(parsed.errorMessage ?? "Unexpected response")")
        } catch {
            return (false, "Network error: \(error.localizedDescription)")
        }
    }

    public func resetChatConversation() {
        chatMessages.removeAll()
        seedWelcomeChat()
    }

    private func setupWatchRemote() {
        watchManager.onReachabilityChanged = { [weak self] reachable in
            guard let self else { return }
            self.isAppleWatchConnected = reachable
            self.syncIdlePowerSavingState()
            if reachable {
                self.pushWatchStatusSnapshot(force: true)
            }
        }
        watchManager.onCommandReceived = { [weak self] command in
            guard let self else { return }
            self.handleWatchRemoteCommand(command)
        }
        routeAEngine.onPreviewBufferForWatch = { [weak self] pixelBuffer in
            self?.watchManager.submitPreviewPixelBufferFromCaptureQueue(pixelBuffer)
            self?.pipController.enqueueFrameFromCaptureQueue(pixelBuffer)
        }
        routeBEngine.onPreviewBufferForWatch = { [weak self] pixelBuffer in
            self?.watchManager.submitPreviewPixelBufferFromCaptureQueue(pixelBuffer)
            self?.pipController.enqueueFrameFromCaptureQueue(pixelBuffer)
        }
        routeAEngine.onPreviewBufferForVision = { [weak self] buffer in
            self?.dispatchLiveVisionFrame(leftBuffer: buffer, rightBuffer: nil)
        }
        routeBEngine.onPreviewStereoPairForVision = { [weak self] leftBuffer, rightBuffer in
            self?.dispatchLiveVisionFrame(leftBuffer: leftBuffer, rightBuffer: rightBuffer)
        }
        // Push lightweight Watch status sync whenever Watch is connected (~4Hz while tracking so box glides smoothly, distinct-guarded!)
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.watchManager.isWatchReachable else { return }
                self.pushWatchStatusSnapshot(force: false)
            }
        }
    }

    /// Shared nonisolated Vision frame dispatcher for both Route A & Route B capture queues (ZERO 30Hz MainActor hops!).
    private nonisolated func dispatchLiveVisionFrame(leftBuffer: CVPixelBuffer, rightBuffer: CVPixelBuffer?) {
        let cfg = snapshotVisionDispatchConfig()
        guard cfg.isTrackingEnabled, !cfg.isFakeCameraActive else { return }
        visionDetector.processFrame(
            pixelBuffer: leftBuffer,
            rightEyePixelBuffer: rightBuffer,
            rightEyeCropScale: rightBuffer == nil ? 1.0 : cfg.rightEyeCropScale,
            enabledCategories: cfg.enabledCategories,
            previewRotationAngle: cfg.previewRotationAngle,
            viewportSize: cfg.viewportSize,
            skipBackgroundDiscoveryWhenPinned: cfg.skipBackgroundDiscoveryWhenPinned,
            isThermallyThrottled: cfg.isThermallyThrottled,
            onTrackedObjectUpdate: { [weak self] vfRect, confidence in
                Task { @MainActor [weak self] in
                    self?.handleTrackedObjectBoxUpdate(vfRect, confidence: confidence)
                }
            },
            onTrackedObjectReacquiring: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.trackingBrakeEventCount += 1
                    if self.subjectTracker.isUserPinned {
                        self.subjectTracker.isReacquiring = true
                    }
                    self.engageTransientOcclusionFocusFreezeIfNeeded()
                    self.resetDockKitVelocityDamper()
                    guard self.dockKitState.isDocked else { return }
                    await self.dockKitController.stopVelocityImmediately()
                }
            },
            onTrackedObjectLost: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.clearPinnedTrackingTarget()
                }
            },
            onDetections: { [weak self] detections in
                Task { @MainActor [weak self] in
                    self?.ingestSubjectDetections(detections)
                }
            }
        )
    }

    public func makeWatchStatusSnapshot() -> WatchRemoteStatusSnapshot {
        let forecast = thermalForecast
        let tier = activeProfile.qualityTier
        let shortProfile = tier == .uhd4K ? "4K 30" : (tier == .smooth60fps ? "1080p 60" : "1080p 30")
        let activeTarget = subjectTracker.activeTarget
        let mappedWatchBox: NormalizedRect? = activeTarget.map { target in
            if isFakeCameraActive {
                return target.boundingBox
            }
            let vpAspect = lastViewportSize.height > 1
                ? Double(lastViewportSize.width / lastViewportSize.height)
                : (9.0 / 19.5)
            return WatchPreviewCoordinateMapper.viewfinderRectToPreviewRect(
                target.boundingBox,
                previewRotationAngle: Double(previewVideoRotationAngle),
                viewportAspect: vpAspect,
                outputOrientation: sessionController.orientation
            )
        }
        return WatchRemoteStatusSnapshot(
            mediaKind: viewfinderTools.mediaKind,
            isSpatial3D: sessionController.isCapturingSpatial3D,
            isRecording: sessionController.phase.isRecording,
            isPaused: sessionController.phase.isPaused,
            elapsedSeconds: elapsedDisplay,
            activeCountdownSeconds: activeCountdownSeconds,
            profileShortLabel: shortProfile,
            isHDR: activeProfile.hdrMode.isHDR,
            zoomFactor: viewfinderTools.zoomFactor,
            isFocusLocked: viewfinderTools.isFocusLocked,
            thermalCompactBadge: forecast.compactRangeBadge,
            isThermalWarning: forecast.riskLevel != .comfortable,
            supportsUltraWideZoom: supportsUltraWideZoom,
            supportsManualZoom: supportsManualZoom,
            isDockKitConnected: dockKitState.isDocked,
            isSubjectTrackingEnabled: subjectTracker.isEnabled,
            isSubjectPinned: subjectTracker.isUserPinned,
            trackedTargetLabel: activeTarget?.category.displayName,
            trackedTargetBox: mappedWatchBox,
            isViewfinderBlackoutActive: isPreviewLayerHiddenForPowerSaving
        )
    }

    public func pushWatchStatusSnapshot(force: Bool = false) {
        watchManager.updateCaptureContext(
            orientation: sessionController.orientation,
            isRecording: sessionController.phase.isRecording
        )
        watchManager.pushStatus(makeWatchStatusSnapshot(), force: force)
    }

    private var dockKitNudgeWatchdogTask: Task<Void, Never>?

    /// Yields motor ownership cleanly to manual remote joystick / recenter without racing
    /// `setVelocity` against an async `stopVelocityImmediately()` or turning off hardware tracking state.
    public func yieldAutoFollowForManualGimbalControl() {
        pinRequestGeneration &+= 1
        subjectTracker.autoFollowDockKit = false
        if subjectTracker.isUserPinned {
            releaseTransientOcclusionFocusFreezeIfNeeded(didStopTracking: true)
            visionDetector.clearTrackedObject()
            subjectTracker.clearPinnedTarget()
            subjectTracker.isReacquiring = false
            subjectTracker.activeTarget = nil
            subjectTracker.lastFollowCommand = nil
            resetDockKitVelocityDamper()
        }
    }

    public func nudgeDockKitGimbal(yawSpeed: Double, pitchSpeed: Double, durationSeconds: TimeInterval = 0.34) {
        dockKitNudgeWatchdogTask?.cancel()
        dockKitNudgeWatchdogTask = nil
        let isStop = abs(yawSpeed) < 0.005 && abs(pitchSpeed) < 0.005
        dockKitNudgeWatchdogTask = Task { @MainActor [weak self] in
            guard let self else { return }
            self.yieldAutoFollowForManualGimbalControl()
            if isStop {
                await self.dockKitController.stopVelocityImmediately()
                return
            }
            await self.dockKitController.setVelocity(
                yaw: yawSpeed,
                pitch: pitchSpeed,
                isManualRemoteControl: true
            )
            try? await Task.sleep(nanoseconds: UInt64(max(0.08, durationSeconds) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self.dockKitController.stopVelocityImmediately()
        }
    }

    public func handleWatchRemoteCommand(_ command: WatchRemoteCommand) {
        switch command {
        case .triggerShutter:
            triggerPrimaryShutter()
        case .triggerCountdown3s:
            if sessionController.phase.isRecordingOrPaused {
                stopRecording()
            } else {
                let saved = viewfinderTools.timerOption
                viewfinderTools.timerOption = .threeSeconds
                triggerPrimaryShutter()
                viewfinderTools.timerOption = saved
            }
        case .togglePauseRecording:
            togglePauseRecording()
        case .captureStillDuringRecording, .capturePhoto:
            captureSpatialPhoto()
        case .setMediaKind(let kind):
            guard !sessionController.phase.isRecordingOrPaused else { return }
            viewfinderTools.mediaKind = kind
        case .setZoomFactor(let zoom):
            setZoomFactor(zoom)
        case .toggleHDR:
            toggleQuickHDR()
        case .toggleFocusLock:
            toggleFocusLock()
        case .pinTrackingTarget(let x, let y):
            // Map upright Watch preview tap coordinates into iPhone viewfinder coordinates!
            let vfPoint: NormalizedPoint
            if isFakeCameraActive {
                vfPoint = NormalizedPoint(x: x, y: y)
            } else {
                let vpAspect = lastViewportSize.height > 1
                    ? Double(lastViewportSize.width / lastViewportSize.height)
                    : (9.0 / 19.5)
                vfPoint = WatchPreviewCoordinateMapper.previewPointToViewfinderPoint(
                    NormalizedPoint(x: x, y: y),
                    outputOrientation: sessionController.orientation,
                    previewRotationAngle: Double(previewVideoRotationAngle),
                    viewportAspect: vpAspect
                )
            }
            // Enables CNObjectTracker + ViTTrack and drives DockKit gimbal follow immediately!
            _ = quickDoubleTapPinTarget(at: vfPoint)
            syncIdlePowerSavingState()
        case .clearTrackingTarget:
            clearPinnedTrackingTarget()
        case .toggleSubjectTracking:
            toggleSubjectTracker()
        case .dockKitRecenter:
            yieldAutoFollowForManualGimbalControl()
            Task { @MainActor [weak self] in
                await self?.dockKitController.recenter()
            }
        case .dockKitNudge(let yaw, let pitch):
            nudgeDockKitGimbal(yawSpeed: yaw, pitchSpeed: pitch)
        case .toggleViewfinderBlackout:
            if isBlackoutScreenLocked {
                unlockDarkScreenAndWake()
            } else {
                toggleViewfinderBlackout()
            }
        case .requestSync:
            break
        }
        pushWatchStatusSnapshot(force: true)
    }

    // MARK: - FakeCamera Synthetic Stereo Input & Vision Subject Tracking (Face / Animal / Vehicle / Ball)

    /// Injects a simulated 100Hz IMU sample (e.g. from `FakeCameraCaptureEngine` shake profiles or E2E tests)
    /// directly through the REAL production `SpatialDynamicEISController` + HUD safety pipeline!
    public func ingestSimulatedMotionSample(_ sample: GyroMotionSample) {
        dynamicEISLock.lock()
        dynamicEISController.ingest(sample)
        let eisOutput = dynamicEISController.evaluateFrame(
            pts: sample.timestamp,
            isDocked: cachedIsDockedForMotion,
            dockKitCommandedSpeedDegPerSec: cachedDockKitSpeedDegPerSec,
            userZoomFactor: cachedUserZoomForMotion,
            orientation: cachedOrientationForMotion
        )
        dynamicEISLock.unlock()

        routeBEngine.updateDynamicEIS(eisOutput)
        let policyChanged = eisOutput.policy != activeDynamicEIS.policy
        activeDynamicEIS = eisOutput
        if policyChanged {
            syncCoolingStabilization()
        }
        refreshSpatialSafetyAlerts()
    }

    private func setupFakeCameraCallbacks() {
        fakeCameraEngine.onMotionSampleGenerated = { [weak self] sample in
            Task { @MainActor [weak self] in
                guard let self, self.isFakeCameraActive else { return }
                self.ingestSimulatedMotionSample(sample)
            }
        }
        fakeCameraEngine.onFrameGenerated = { [weak self] image, leftBuffer, rightBuffer, detections in
            guard let self else { return }
            self.watchManager.submitPreviewPixelBufferFromCaptureQueue(leftBuffer)
            let cfg = self.snapshotVisionDispatchConfig()
            let runRealVision = cfg.fakeCameraUseRealVisionPipeline
            if runRealVision && cfg.isTrackingEnabled {
                // Route real FakeCamera stereo CVPixelBuffers directly through VisionSubjectDetector.
                // FakeCamera renders `.scaledToFit()` 16:9 upright stereo pairs with overlay directly in image coordinates!
                let vpSize = CGSize(width: CVPixelBufferGetWidth(leftBuffer), height: CVPixelBufferGetHeight(leftBuffer))
                self.visionDetector.processFrame(
                    pixelBuffer: leftBuffer,
                    rightEyePixelBuffer: rightBuffer,
                    rightEyeCropScale: 1.0,
                    enabledCategories: cfg.enabledCategories,
                    previewRotationAngle: 0,
                    viewportSize: vpSize,
                    skipBackgroundDiscoveryWhenPinned: cfg.skipBackgroundDiscoveryWhenPinned,
                    isThermallyThrottled: cfg.isThermallyThrottled,
                    onTrackedObjectUpdate: { [weak self] vfRect, confidence in
                        Task { @MainActor [weak self] in
                            self?.handleTrackedObjectBoxUpdate(vfRect, confidence: confidence)
                        }
                    },
                    onTrackedObjectReacquiring: { [weak self] in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            self.trackingBrakeEventCount += 1
                            self.engageTransientOcclusionFocusFreezeIfNeeded()
                            self.resetDockKitVelocityDamper()
                            guard self.dockKitState.isDocked else { return }
                            await self.dockKitController.stopVelocityImmediately()
                        }
                    },
                    onTrackedObjectLost: { [weak self] in
                        Task { @MainActor [weak self] in
                            self?.clearPinnedTrackingTarget()
                        }
                    },
                    onDetections: { [weak self] liveDetections in
                        Task { @MainActor [weak self] in
                            self?.ingestSubjectDetections(liveDetections)
                        }
                    }
                )
            }
            Task { @MainActor [weak self] in
                guard let self, self.isFakeCameraActive else { return }
                self.fakeCameraPreviewImage = image
                if !runRealVision && self.subjectTracker.isEnabled {
                    self.ingestSubjectDetections(detections)
                }
            }
        }
    }

    /// Enables or disables the deterministic synthetic dual-camera stereo engine (ideal for iOS Simulator E2E & unit testing).
    public func setFakeCameraEnabled(_ enabled: Bool) {
        isFakeCameraActive = enabled
        syncTrackingOverlayAndVisionConfig()
        if enabled {
            // Upgrade capabilities to simulated iPhone 15 Pro so recording/photo guardrails match real hardware
            if !sessionController.capabilities.supportsMultiCam
                || !sessionController.capabilities.supportsMVHEVCHardwareEncode
                || !sessionController.capabilities.supportsNativeSpatialAPI {
                let currentOrient = sessionController.orientation
                var upgraded = RecordingSessionController(
                    profile: activeProfile,
                    calibration: calibration,
                    capabilities: .iPhone15ProIOS18
                )
                upgraded.updateOrientation(currentOrient)
                sessionController = upgraded
            }
            fakeCameraEngine.startRunning()
            _ = fakeCameraEngine.stepFrameSynchronously()
            if let jpeg = fakeCameraEngine.latestPreviewJPEG(), let img = UIImage(data: jpeg) {
                fakeCameraPreviewImage = img
            }
        } else {
            fakeCameraEngine.stopRunning()
            fakeCameraPreviewImage = nil
            configureActiveEngine(debounced: false)
        }
    }

    public func toggleSubjectTracker() {
        UISelectionFeedbackGenerator().selectionChanged()
        wasTrackingActivatedByQuickDoubleTap = false
        if subjectTracker.isEnabled {
            stopAllTrackingAndFollow()
        } else {
            subjectTracker.isEnabled = true
            syncIdlePowerSavingState()
            if subjectTracker.autoFollowDockKit && dockKitState.isDocked {
                Task { await dockKitController.ensureCustomTrackingEnabledForAIFollow() }
            }
            if isFakeCameraActive {
                ingestSubjectDetections(fakeCameraEngine.latestSyntheticDetections())
            }
        }
    }

    public func toggleSubjectCategory(_ category: TrackableSubjectCategory) {
        UISelectionFeedbackGenerator().selectionChanged()
        subjectTracker.toggleCategory(category)
        if !subjectTracker.isEnabled {
            visionDetector.clearTrackedObject()
            syncIdlePowerSavingState()
        } else if isFakeCameraActive {
            ingestSubjectDetections(fakeCameraEngine.latestSyntheticDetections())
        }
    }

    /// Bi-directionally synchronizes the App's Follow toggle (`autoFollowDockKit`) with the docked
    /// DockKit gimbal (`customStereoTracking` <-> `manualLocked` + motor velocity halt).
    public func setDockKitFollowEnabled(_ enabled: Bool, triggeredByHardware: Bool = false) {
        guard dockKitState.isDocked else {
            if !enabled {
                subjectTracker.autoFollowDockKit = false
            }
            return
        }
        if triggeredByHardware {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        } else {
            UISelectionFeedbackGenerator().selectionChanged()
        }
        subjectTracker.autoFollowDockKit = enabled
        if enabled {
            if !subjectTracker.isEnabled {
                subjectTracker.isEnabled = true
                syncIdlePowerSavingState()
                if isFakeCameraActive {
                    ingestSubjectDetections(fakeCameraEngine.latestSyntheticDetections())
                }
            }
            let hasPinnedTarget = subjectTracker.isUserPinned && subjectTracker.activeTarget != nil
            let cmd = subjectTracker.lastFollowCommand
            Task {
                // ALWAYS keep Apple's autonomous `dockkitd` system tracking disabled so turning ON
                // Flow 3 Pro's green tracking ring NEVER makes the gimbal spin wildly on its own!
                // Gimbal stays rock-steady in manual/tap-follow standby until either:
                // (a) a subject is explicitly pinned, or (b) the user drags the Webapp/Watch joystick.
                await dockKitController.ensureCustomTrackingEnabledForAIFollow()
                if hasPinnedTarget, let cmd {
                    dispatchDockKitFollowIfNeeded(cmd, forceImmediate: true)
                } else {
                    await dockKitController.stopVelocityImmediately()
                }
            }
        } else {
            stopAllTrackingAndFollow()
        }
    }

    public func toggleSubjectAutoFollow() {
        guard dockKitState.isDocked else { return }
        let nextEnabled = !(subjectTracker.isEnabled && subjectTracker.autoFollowDockKit)
        setDockKitFollowEnabled(nextEnabled, triggeredByHardware: false)
    }

    public func toggleSubjectAutoZoom() {
        UISelectionFeedbackGenerator().selectionChanged()
        if isAppleNativeGuardrailMode {
            // Framing Auto-Zoom stays OFF in Apple Native Guardrail Mode (matches native camera limits)
            subjectTracker.autoZoomEnabled = false
            return
        }
        subjectTracker.autoZoomEnabled.toggle()
        lastAutoZoomTimestamp = 0
    }

    /// Directly locks onto a tapped candidate hint box with zero coordinate ambiguity.
    @discardableResult
    public func pinTrackingTarget(subject: DetectedSubject) -> DetectedSubject? {
        guard subjectTracker.isEnabled else { return nil }
        pinRequestGeneration &+= 1
        subjectTracker.activeTarget = subject
        subjectTracker.isUserPinned = true
        subjectTracker.isReacquiring = false
        subjectTracker.lastFollowCommand = SubjectTrackerState.computeFollowCommand(
            subjectCenter: subject.center,
            framingTarget: currentDockKitFramingCenter(),
            maxVelocityDegPerSec: currentDockKitMaxVelocity(),
            orientation: sessionController.orientation
        )
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if !isFakeCameraActive {
            let isCustomOrObject = (subject.id == SubjectTrackerState.pinnedCustomTargetID
                || subject.regionKind == .salientObject
                || subject.regionKind == .customPoint)
            visionDetector.startTrackingObject(
                atViewfinderBox: subject.boundingBox,
                viewportSize: lastViewportSize,
                isCustomObject: isCustomOrObject
            )
        }
        applyAutoFocusFollowIfNeeded(targetBox: subject.boundingBox, force: true)
        if dockKitState.isDocked && dockKitState.trackingButtonEnabled {
            subjectTracker.autoFollowDockKit = true
        }
        if subjectTracker.autoFollowDockKit && dockKitState.isDocked {
            let cmd = subjectTracker.lastFollowCommand
            Task {
                await dockKitController.ensureCustomTrackingEnabledForAIFollow()
                dispatchDockKitFollowIfNeeded(cmd, forceImmediate: true)
            }
        }
        return subject
    }

    /// Tap-to-Follow: designates a subject or arbitrary object at `point` to track continuously.
    /// The selection window moves with the object via Vision `VNTrackObjectRequest` (~22 Hz) / FakeCamera
    /// and drives both continuous AF/AE focus tracking and stereo-safe DockKit gimbal auto-follow.
    @discardableResult
    public func pinTrackingTarget(at point: NormalizedPoint) -> DetectedSubject? {
        registerViewfinderUserInteraction()
        guard subjectTracker.isEnabled else { return nil }
        pinRequestGeneration &+= 1
        let capturedPinGen = pinRequestGeneration
        let useRealVision = !isFakeCameraActive || fakeCameraUseRealVisionPipeline
        let latestBuf: CVPixelBuffer? = {
            if !isFakeCameraActive {
                if activeProfile.route == .routeANativeAPI {
                    return routeAEngine.latestCapturedBuffer()
                }
                return routeBEngine.latestCapturedWideBuffer() ?? routeBEngine.latestCapturedStereoBuffers()?.0
            }
            if fakeCameraUseRealVisionPipeline {
                return fakeCameraEngine.latestCapturedWideBuffer()
            }
            return nil
        }()
        let activeRotationAngle: CGFloat = isFakeCameraActive ? 0 : previewVideoRotationAngle
        let activeViewportSize: CGSize = {
            if isFakeCameraActive, let buf = latestBuf {
                return CGSize(width: CVPixelBufferGetWidth(buf), height: CVPixelBufferGetHeight(buf))
            }
            return lastViewportSize
        }()
        // When live frame is available for ~25ms instance-mask segmentation, start with a crisp tight box
        // right under the finger instead of flashing a coarse saliency blob before snapping to the exact bottle/package!
        let initialSalientBoxes: [NormalizedRect] = (latestBuf == nil && !isFakeCameraActive)
            ? visionDetector.latestSalientObjectBoxes
            : []
        let target = subjectTracker.pinTarget(
            at: point,
            salientObjectBoxes: initialSalientBoxes,
            framingTarget: currentDockKitFramingCenter(),
            maxStereoSafeVelocityDegPerSec: currentDockKitMaxVelocity(),
            orientation: sessionController.orientation
        )
        subjectTracker.isReacquiring = false
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if useRealVision {
            let isNeedsOnDemandSeg = (target.id == SubjectTrackerState.pinnedCustomTargetID
                || target.regionKind == .salientObject
                || target.regionKind == .customPoint)
            let isCustomOrObject = isNeedsOnDemandSeg
            visionDetector.startTrackingObject(
                atViewfinderBox: target.boundingBox,
                viewportSize: activeViewportSize,
                isCustomObject: isCustomOrObject,
                initialPixelBuffer: latestBuf,
                previewRotationAngle: activeRotationAngle
            )
            // Always fire 2.6x Zoomed-ROI Neural Engine Foreground Instance Mask + Contour segmentation
            // (~15-25ms) for custom/salient object taps so small figurines snap tightly to their true contour!
            if isNeedsOnDemandSeg, let latestBuf {
                visionDetector.segmentTappedObject(
                    atViewfinderPoint: point,
                    pixelBuffer: latestBuf,
                    previewRotationAngle: activeRotationAngle,
                    viewportSize: activeViewportSize
                ) { [weak self] segmentedBox in
                    guard let segmentedBox else { return }
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.pinRequestGeneration == capturedPinGen,
                              self.subjectTracker.isEnabled,
                              self.subjectTracker.isUserPinned else { return }
                        if let refined = self.subjectTracker.refinePinnedTargetBox(
                            segmentedBox,
                            regionKind: .salientObject,
                            framingTarget: self.currentDockKitFramingCenter(),
                            maxStereoSafeVelocityDegPerSec: self.currentDockKitMaxVelocity(),
                            orientation: self.sessionController.orientation
                        ) {
                            self.visionDetector.startTrackingObject(
                                atViewfinderBox: refined.boundingBox,
                                viewportSize: activeViewportSize,
                                isCustomObject: true,
                                initialPixelBuffer: latestBuf,
                                previewRotationAngle: activeRotationAngle
                            )
                            self.applyAutoFocusFollowIfNeeded(targetBox: refined.boundingBox, force: true)
                            self.dispatchDockKitFollowIfNeeded(self.subjectTracker.lastFollowCommand, forceImmediate: true)
                        }
                    }
                }
            }
        }
        applyAutoFocusFollowIfNeeded(targetBox: target.boundingBox, force: true)
        if dockKitState.isDocked && dockKitState.trackingButtonEnabled {
            subjectTracker.autoFollowDockKit = true
        }
        if subjectTracker.autoFollowDockKit && dockKitState.isDocked {
            let cmd = subjectTracker.lastFollowCommand
            Task {
                // Switch DockKit out of human-only system tracking into real motorized velocity follow
                // so Insta360 Flow 3 Pro physically pans & tilts to follow ANY tapped cup/bottle/package/pet/face!
                await dockKitController.ensureCustomTrackingEnabledForAIFollow()
                dispatchDockKitFollowIfNeeded(cmd, forceImmediate: true)
            }
        }
        return target
    }

    /// Quick Double-Tap on viewfinder: instantly enables subject tracking (without opening Pro Tools)
    /// and locks onto the exact object/subject under the user's finger!
    @discardableResult
    public func quickDoubleTapPinTarget(at point: NormalizedPoint) -> DetectedSubject? {
        registerViewfinderUserInteraction()
        if !subjectTracker.isEnabled {
            wasTrackingActivatedByQuickDoubleTap = true
            subjectTracker.isEnabled = true
            syncIdlePowerSavingState()
            if isFakeCameraActive {
                ingestSubjectDetections(fakeCameraEngine.latestSyntheticDetections())
            }
        }
        if dockKitState.isDocked {
            subjectTracker.autoFollowDockKit = true
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        return pinTrackingTarget(at: point)
    }

    /// Atomically shuts down ALL tracking & follow pipelines (Vision KCF, ROI segmentation, AF follow,
    /// Auto-Zoom hardware ramp, and DockKit hardware tracking mode) so standard Tap-to-Focus has
    /// zero interference and zero stale async callbacks!
    public func stopAllTrackingAndFollow() {
        pinRequestGeneration &+= 1
        wasTrackingActivatedByQuickDoubleTap = false
        releaseTransientOcclusionFocusFreezeIfNeeded(didStopTracking: true)
        visionDetector.clearTrackedObject()
        subjectTracker.clearPinnedTarget()
        subjectTracker.isEnabled = false
        subjectTracker.isReacquiring = false
        subjectTracker.autoFollowDockKit = false
        subjectTracker.detectedSubjects = []
        subjectTracker.activeTarget = nil
        subjectTracker.lastFollowCommand = nil
        lastTrackedAFBox = nil
        lastTrackedAFTimestamp = 0
        lastAutoZoomTarget = nil
        lastAutoZoomTimestamp = 0
        routeBEngine.cancelActiveZoomRamp()
        routeAEngine.cancelActiveZoomRamp()
        resetDockKitVelocityDamper()
        syncIdlePowerSavingState()
        if dockKitState.isDocked {
            Task {
                await dockKitController.stopVelocityImmediately()
                await dockKitController.setTrackingMode(.manualLocked)
            }
        }
    }

    /// Single-tap on viewfinder while tracking is active: shuts down ALL tracking & follow pipelines
    /// so standard Tap-to-Focus executes with zero interference!
    public func cancelTrackingForSingleTapFocus() {
        guard subjectTracker.isEnabled || subjectTracker.isUserPinned || subjectTracker.autoFollowDockKit else { return }
        stopAllTrackingAndFollow()
    }

    /// Releases a manually pinned tracking target and shuts down all follow pipelines cleanly.
    public func clearPinnedTrackingTarget() {
        stopAllTrackingAndFollow()
    }

    @discardableResult
    public func lockTrackedSubject(at point: NormalizedPoint) -> Bool {
        pinTrackingTarget(at: point) != nil
    }

    public func handleTrackedObjectBoxUpdate(_ boundingBox: NormalizedRect, confidence: Double) {
        guard subjectTracker.isEnabled, subjectTracker.isUserPinned else { return }
        if subjectTracker.isReacquiring {
            subjectTracker.isReacquiring = false
        }
        releaseTransientOcclusionFocusFreezeIfNeeded(didReacquireTarget: true)
        let followCmd = subjectTracker.updatePinnedObjectBox(
            boundingBox,
            confidence: confidence,
            framingTarget: currentDockKitFramingCenter(),
            maxStereoSafeVelocityDegPerSec: currentDockKitMaxVelocity(),
            orientation: sessionController.orientation,
            responsiveScale: true
        )
        applyAutoFocusFollowIfNeeded(targetBox: boundingBox, force: false)
        applyAutoZoomFollowIfNeeded(targetBox: boundingBox)
        dispatchDockKitFollowIfNeeded(followCmd)
    }

    public func ingestSubjectDetections(_ detections: [DetectedSubject]) {
        guard subjectTracker.isEnabled else { return }
        let followCmd = subjectTracker.ingest(
            detections: detections,
            framingTarget: currentDockKitFramingCenter(),
            maxStereoSafeVelocityDegPerSec: currentDockKitMaxVelocity(),
            orientation: sessionController.orientation
        )
        if subjectTracker.isUserPinned, let active = subjectTracker.activeTarget {
            applyAutoFocusFollowIfNeeded(targetBox: active.boundingBox, force: false)
            applyAutoZoomFollowIfNeeded(targetBox: active.boundingBox)
        } else if subjectTracker.autoZoomEnabled, let active = subjectTracker.activeTarget {
            applyAutoZoomFollowIfNeeded(targetBox: active.boundingBox)
        }
        dispatchDockKitFollowIfNeeded(followCmd)
    }

    private func applyAutoZoomFollowIfNeeded(targetBox: NormalizedRect) {
        // In Spatial 3D mode, automatic zoom is owned exclusively by stabilization
        // (wider zoom-out when docked/tripod, zoomed-in EIS margin when handheld, and harvesting manual zoom headroom) —
        // framing Auto-Zoom is disabled in 3D so right-eye Ultra-Wide sharpness and stereo convergence stay rock-solid!
        guard !sessionController.isCapturingSpatial3D,
              subjectTracker.isEnabled,
              subjectTracker.autoZoomEnabled else {
            lastAutoZoomTarget = nil
            return
        }
        let now = Date().timeIntervalSinceReferenceDate
        guard now - lastAutoZoomTimestamp >= 0.60 else { return }
        let minZoom = supportsUltraWideZoom ? ViewfinderToolsState.zoomRange.lowerBound : 1.0
        let maxZoom: Double = 3.0
        let activeID = subjectTracker.activeTarget?.id
        let otherSubjects = subjectTracker.detectedSubjects.filter { $0.id != activeID }
        guard let nextZoom = SubjectTrackerState.computeAutoZoomTarget(
            currentZoom: viewfinderTools.zoomFactor,
            subjectBox: targetBox,
            otherSubjects: otherSubjects,
            minZoom: minZoom,
            maxZoom: maxZoom
        ) else { return }
        let clamped = max(minZoom, min(nextZoom, maxZoom))
        // Do not micro-interrupt an already-gliding cinema ramp unless the new framing target shifted meaningfully
        if let prevTarget = lastAutoZoomTarget, abs(clamped - prevTarget) < 0.09 {
            return
        }
        let isPushingIn = clamped > viewfinderTools.zoomFactor
        // Slow poetic cinema push-in (`0.22` doublings/sec ≈ 4.5s for 1x->2x) & graceful pull-out (`0.34` doublings/sec)
        let cinemaRate: Float = isPushingIn ? 0.22 : 0.34
        lastAutoZoomTimestamp = now
        lastAutoZoomTarget = clamped
        viewfinderTools.setZoomFactor(clamped)
        lastAppliedOpticalTools?.setZoomFactor(clamped)
        routeBEngine.setCinemaAutoZoom(clamped, rampRate: cinemaRate)
        routeAEngine.setCinemaAutoZoom(clamped, rampRate: cinemaRate)
    }

    private func currentDockKitFramingCenter() -> NormalizedPoint {
        switch dockKitState.framingPosition {
        case .left: return NormalizedPoint(x: 0.36, y: 0.50)
        case .right: return NormalizedPoint(x: 0.64, y: 0.50)
        case .automatic, .center: return .center
        }
    }

    private func currentDockKitMaxVelocity() -> Double {
        dockKitState.stereoSafeSpeedLimitEnabled ? 58.0 : 110.0
    }

    private func resolvedCaptureDevicePoint(for viewfinderPoint: NormalizedPoint) -> CGPoint {
        if activeProfile.route == .routeANativeAPI {
            return routeAEngine.captureDevicePoint(
                forViewfinderPoint: viewfinderPoint,
                viewportSize: lastViewportSize,
                previewRotationAngle: previewVideoRotationAngle
            )
        }
        return routeBEngine.captureDevicePoint(
            forViewfinderPoint: viewfinderPoint,
            viewportSize: lastViewportSize,
            previewRotationAngle: previewVideoRotationAngle,
            useUltraWide: viewfinderTools.zoomFactor < 0.99
        )
    }

    /// Drives instant, zero-debounce hardware AF/AE directly onto the tracked object's exact sensor
    /// coordinates whenever it shifts laterally OR changes depth (bounding-box scale/area change!).
    private func applyAutoFocusFollowIfNeeded(targetBox: NormalizedRect, force: Bool) {
        guard !isFakeCameraActive, subjectTracker.isEnabled else { return }
        let tools = viewfinderTools
        let lockFocus = tools.isFocusLocked || tools.isAEAFLocked
        let lockExposure = tools.isAEAFLocked
        guard !(lockFocus && lockExposure) else { return }

        let now = Date().timeIntervalSinceReferenceDate
        let elapsed = now - lastTrackedAFTimestamp
        if !force {
            guard SubjectTrackerState.shouldRefreshTrackedAF(
                previousBox: lastTrackedAFBox,
                currentBox: targetBox,
                elapsedSeconds: elapsed
            ) else { return }
        }

        lastTrackedAFTimestamp = now
        lastTrackedAFBox = targetBox
        viewfinderTools.focusPoint = targetBox.center
        let devicePt = resolvedCaptureDevicePoint(for: targetBox.center)
        routeBEngine.trackFocusAndExposure(
            atDevicePoint: devicePt,
            fastTrackingAF: true,
            forceImmediateFocus: force,
            lockFocus: lockFocus,
            lockExposure: lockExposure,
            isManualCinemaExposure: cinemaControls.isManualExposure
        )
        routeAEngine.trackFocusAndExposure(
            atDevicePoint: devicePt,
            fastTrackingAF: true,
            forceImmediateFocus: force,
            lockFocus: lockFocus,
            lockExposure: lockExposure,
            isManualCinemaExposure: cinemaControls.isManualExposure
        )
    }

    /// Apple Cinematic-style transient AF lens freeze during brief foreground occlusion/reacquire:
    /// freezes hardware lens focus for up to `OcclusionFocusFreezePolicy.maxFreezeSeconds` (1.25s)
    /// so passing hands or brief target exit never cause AF to pump onto the background wall!
    public func engageTransientOcclusionFocusFreezeIfNeeded() {
        guard OcclusionFocusFreezePolicy.shouldEngageFreeze(
            isTrackingPinned: subjectTracker.isEnabled && subjectTracker.isUserPinned,
            isUserFocusLocked: viewfinderTools.isFocusLocked,
            isUserAEAFLocked: viewfinderTools.isAEAFLocked,
            isAlreadyFrozen: isOcclusionFocusFrozen
        ) else { return }

        isOcclusionFocusFrozen = true
        occlusionFocusFreezeCount += 1
        if !isFakeCameraActive {
            routeBEngine.setTransientOcclusionFocusFreeze(true)
            routeAEngine.setTransientOcclusionFocusFreeze(true)
        }
        occlusionFocusFreezeTask?.cancel()
        occlusionFocusFreezeTask = Task { @MainActor [weak self] in
            let ns = UInt64(OcclusionFocusFreezePolicy.maxFreezeSeconds * 1_000_000_000)
            try? await Task.sleep(nanoseconds: ns)
            guard !Task.isCancelled else { return }
            self?.releaseTransientOcclusionFocusFreezeIfNeeded(elapsedTimedOut: true)
        }
    }

    /// Releases transient occlusion AF freeze cleanly (without touching explicit user Focus Lock or AE/AF Lock).
    public func releaseTransientOcclusionFocusFreezeIfNeeded(
        didReacquireTarget: Bool = false,
        didStopTracking: Bool = false,
        elapsedTimedOut: Bool = false
    ) {
        let shouldRelease = OcclusionFocusFreezePolicy.shouldReleaseFreeze(
            isCurrentlyFrozen: isOcclusionFocusFrozen,
            isUserFocusLocked: viewfinderTools.isFocusLocked,
            isUserAEAFLocked: viewfinderTools.isAEAFLocked,
            elapsedSeconds: elapsedTimedOut ? OcclusionFocusFreezePolicy.maxFreezeSeconds : 0,
            didReacquireTarget: didReacquireTarget,
            didStopTracking: didStopTracking
        )
        guard shouldRelease else { return }
        occlusionFocusFreezeTask?.cancel()
        occlusionFocusFreezeTask = nil
        isOcclusionFocusFrozen = false
        if !isFakeCameraActive {
            routeBEngine.setTransientOcclusionFocusFreeze(false)
            routeAEngine.setTransientOcclusionFocusFreeze(false)
        }
    }

    private func resetDockKitVelocityDamper() {
        dockKitVelocityDamper.resetToZero()
        dynamicEISLock.lock()
        cachedDockKitSpeedDegPerSec = 0.0
        dynamicEISLock.unlock()
    }

    private func dispatchDockKitFollowIfNeeded(_ followCmd: GimbalFollowCommand?, forceImmediate: Bool = false) {
        // Only drive physical DockKit motors when the user has EXPLICITLY pinned a follow target!
        // Unpinned background detections must NEVER spin the gimbal autonomously.
        guard subjectTracker.autoFollowDockKit,
              subjectTracker.isUserPinned,
              subjectTracker.activeTarget != nil,
              dockKitState.isDocked,
              let cmd = followCmd else { return }

        let now = Date().timeIntervalSinceReferenceDate
        let minInterval = 0.08
        if !forceImmediate {
            guard now - lastDockKitFollowTimestamp >= minInterval else { return }
        }
        lastDockKitFollowTimestamp = now

        let isSpatial3D = sessionController.isCapturingSpatial3D
        let damped: (yawDegPerSec: Double, pitchDegPerSec: Double)
        if cmd.isCentered {
            resetDockKitVelocityDamper()
            damped = (0.0, 0.0)
        } else {
            damped = dockKitVelocityDamper.step(
                targetYawDegPerSec: cmd.panVelocityDegPerSec,
                targetPitchDegPerSec: cmd.tiltVelocityDegPerSec,
                isSpatial3D: isSpatial3D,
                timestamp: now
            )
            let speedMag = hypot(damped.yawDegPerSec, damped.pitchDegPerSec)
            dynamicEISLock.lock()
            cachedDockKitSpeedDegPerSec = speedMag
            dynamicEISLock.unlock()
        }
        Task {
            await dockKitController.ensureCustomTrackingEnabledForAIFollow()
            // Directly drive physical DockKit brushless pan/tilt motors via S-curve damped velocity
            // to prevent Wide vs Ultra-Wide rolling-shutter stereo skew in Spatial 3D!
            if cmd.isCentered {
                await dockKitController.setVelocity(yaw: 0, pitch: 0)
            } else {
                let yawRad = damped.yawDegPerSec * .pi / 180.0
                let pitchRad = damped.pitchDegPerSec * .pi / 180.0
                await dockKitController.setVelocity(yaw: yawRad, pitch: pitchRad)
            }
        }
    }

    /// Returns an upright, compact JPEG snapshot of the live camera or FakeCamera viewfinder for Phone AI (`GET /api/v1/preview.jpg`).
    public func latestPreviewJPEG() -> Data? {
        if isFakeCameraActive {
            if let jpeg = fakeCameraEngine.latestPreviewJPEG() {
                return jpeg
            }
            _ = fakeCameraEngine.stepFrameSynchronously()
            return fakeCameraEngine.latestPreviewJPEG()
        }
        let isRouteA = activeProfile.route == .routeANativeAPI
        let activeBuffer: CVPixelBuffer? = isRouteA
            ? routeAEngine.latestCapturedBuffer()
            : (routeBEngine.latestCapturedWideBuffer() ?? routeBEngine.latestCapturedStereoBuffers()?.0)
        guard let buffer = activeBuffer else {
            return nil
        }
        let cgOrientation: CGImagePropertyOrientation
        switch sessionController.orientation {
        case .portrait: cgOrientation = .right
        case .portraitUpsideDown: cgOrientation = .left
        case .landscapeLeft: cgOrientation = .up
        case .landscapeRight: cgOrientation = .down
        }
        var ci = CIImage(cvPixelBuffer: buffer)
        // Strip CoreVideo clean-aperture + Apple Spatial EIS CLAMP_TO_EDGE replicated padding
        let cleanRect = Self.cleanActiveImageRect(
            for: buffer,
            stripClampedEdges: isRouteA && routeAEngine.isSpatialCaptureEnabledNow
        ).intersection(ci.extent)
        if cleanRect.width > 16, cleanRect.height > 16 {
            ci = ci.cropped(to: cleanRect)
        }
        ci = ci.oriented(cgOrientation)
        let scale = min(1.0, 640.0 / max(1.0, max(ci.extent.width, ci.extent.height)))
        let scaled = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = previewCIContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg).jpegData(compressionQuality: 0.72)
    }

    /// Handles `cameraduo://` URL Scheme deep links from Apple Shortcuts, Siri, and on-device Phone AI apps.
    public func handleDeepLink(_ url: URL) {
        guard let link = CameraDuoDeepLink.parse(url) else { return }

        if let enableMCP = link.enableMCP, link.host == "mcp" {
            setMCPServerEnabled(enableMCP)
        }
        if let profileId = link.profileId,
           let preset = SpatialCaptureProfile.allPresets.first(where: { $0.id == profileId }) {
            selectProfile(preset)
        }
        if let hdr = link.hdrEnabled, activeProfile.hdrMode.isHDR != hdr {
            toggleQuickHDR()
        }
        if let zoom = link.zoomFactor {
            setZoomFactor(zoom)
        }
        if let focusLock = link.focusLocked, viewfinderTools.isFocusLocked != focusLock {
            toggleFocusLock()
        }
        if let cats = link.trackCategories, !cats.isEmpty {
            subjectTracker.enabledCategories = Set(cats)
        }
        if let trackEnabled = link.trackEnabled {
            subjectTracker.isEnabled = trackEnabled
            if trackEnabled && isFakeCameraActive {
                ingestSubjectDetections(fakeCameraEngine.latestSyntheticDetections())
            }
        }
        if let autoFollow = link.autoFollowDockKit {
            subjectTracker.autoFollowDockKit = autoFollow
        }
        if let shutter = link.cinemaShutterAngle {
            switch shutter {
            case 90: cinemaControls.shutterAngle = .deg90
            case 180: cinemaControls.shutterAngle = .deg180
            case 270: cinemaControls.shutterAngle = .deg270
            case 360: cinemaControls.shutterAngle = .deg360
            default: cinemaControls.shutterAngle = .auto
            }
            syncHardwareOpticalControls()
        }
        if let iso = link.cinemaISO {
            setCinemaManualISO(iso)
        }
        if let wb = link.cinemaKelvin {
            setCinemaWhiteBalanceKelvin(wb)
        }
        if let log = link.cinemaAppleLog {
            cinemaControls.colorSpace = log ? .appleLog : .hlgHDR
            routeBEngine.preferAppleLog = log
        }
        if let guideRaw = link.cinemaFrameGuide, let guide = CinemaFrameGuide(rawValue: guideRaw) {
            cinemaControls.frameGuide = guide
        }

        switch link.action {
        case "photo":
            captureSpatialPhoto()
        case "record", "start":
            startRecording()
        case "stop":
            stopRecording()
        case "pause", "resume":
            togglePauseRecording()
        default:
            break
        }
    }

    private func setupDockKit() {
        dockKitController.onStateUpdated = { [weak self] updated in
            guard let self else { return }
            let wasDocked = self.dockKitState.isDocked
            self.dockKitState = updated
            self.dynamicEISLock.lock()
            self.cachedIsDockedForMotion = updated.isDocked
            if !updated.isDocked {
                self.cachedDockKitSpeedDegPerSec = 0.0
            }
            self.dynamicEISLock.unlock()
            if wasDocked != updated.isDocked {
                if !updated.isDocked {
                    self.resetDockKitVelocityDamper()
                    self.hardwareShutterStateMachine.reset()
                }
                // DockKit connected -> automatically unlocks 4K 30fps 10-bit HLG HDR (when Smart Auto is on & idle)!
                // DockKit disconnected -> returns conservatively to Apple Native 1080p 30fps SDR when idle.
                if self.isAutoQualityEnabled && !self.isAppleNativeGuardrailMode && !self.sessionController.phase.isRecordingOrPaused {
                    self.evaluateSmartAutoPolicy(forceApply: true)
                }
            }
        }
        dockKitController.onManualFollowInterrupted = { [weak self] _ in
            guard let self, self.subjectTracker.autoFollowDockKit else { return }
            self.setDockKitFollowEnabled(false, triggeredByHardware: true)
        }
        dockKitController.onHardwareTrackingButtonChanged = { [weak self] enabled, isInitialDock in
            guard let self else { return }
            if isInitialDock {
                // Sync App's Follow readiness without letting `dockkitd` or unpinned detections spin motors.
                self.subjectTracker.autoFollowDockKit = enabled
                if enabled {
                    Task {
                        await self.dockKitController.ensureCustomTrackingEnabledForAIFollow()
                        if !self.subjectTracker.isUserPinned {
                            await self.dockKitController.stopVelocityImmediately()
                        }
                    }
                }
            } else {
                // Live physical tracking toggle pressed on Flow 3 Pro -> keep calm standby (zero autonomous spin)
                // when enabled, or halt tracking cleanly when disabled!
                self.setDockKitFollowEnabled(enabled, triggeredByHardware: true)
            }
        }
        dockKitController.onHardwareAction = { [weak self] action, value in
            guard let self else { return }
            switch action {
            case .shutterPressed:
                // Apple DockKit `.cameraShutter` emits paired key-down + key-up edges without a `pressed` flag
                self.handleHardwareShutterEvent(source: .dockKitGimbal, phase: .edgeToggle)
            case .cameraFlipPressed:
                let all = StereoPreviewMode.allCases
                if let idx = all.firstIndex(of: self.previewMode) {
                    self.previewMode = all[(idx + 1) % all.count]
                }
            case .zoomWheelChanged:
                if let factor = value {
                    self.calibration.convergenceShiftNormalized = min(max((factor - 1.0) * 0.02, -0.05), 0.05)
                }
            case .trackingButtonToggled, .customButtonPressed:
                let nextEnabled = !(self.subjectTracker.isEnabled && self.subjectTracker.autoFollowDockKit)
                self.setDockKitFollowEnabled(nextEnabled, triggeredByHardware: true)
            }
        }
        dockKitController.startObserving()

        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ui-demo-dockkit") ||
            ProcessInfo.processInfo.arguments.contains("-ui-demo-chat") {
            dockKitController.simulateFlow3ProDocked()
        }
        #endif
    }

    private func seedWelcomeChat() {
        chatMessages = [
            AIChatMessage(
                role: .assistant,
                text: "你好！我是 Camera Duo 內建 AI Copilot，已直連 13 個 MCP 工具與 Apple DockKit（支援 Insta360 Flow 3 Pro NFC 雲台連動）。你可以直接輸入指令切換 4K HDR、調整 EV / 畸變校準、控制雲台追蹤或啟動錄影。",
                timestamp: Date().timeIntervalSince1970
            )
        ]

        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-ui-demo-chat") {
            let now = Date().timeIntervalSince1970
            chatMessages.append(AIChatMessage(
                role: .user,
                text: "切到 4K 30fps HDR，開啟 Flow 3 Pro 雲台追蹤並設為置中構圖",
                timestamp: now + 1
            ))
            chatMessages.append(AIChatMessage(
                role: .assistant,
                text: "已透過內建 MCP Service 完成 2 項操作：\n• `select_capture_profile` 已執行完成\n• `set_dockkit_tracking` 已執行完成",
                timestamp: now + 2,
                toolInvocations: [
                    AIChatToolInvocation(
                        toolName: "select_capture_profile",
                        argumentsJSON: "{\"profileId\":\"route-b-4k30-hdr\"}",
                        resultPreview: "{\"activeProfileName\":\"4K 30fps HDR\",\"bitrateMbps\":60,\"hdrMode\":\"hlg-10bit\"}",
                        succeeded: true
                    ),
                    AIChatToolInvocation(
                        toolName: "set_dockkit_tracking",
                        argumentsJSON: "{\"framingPosition\":\"center\",\"trackingMode\":\"system-tracking\"}",
                        resultPreview: "{\"accessoryName\":\"Insta360 Flow 3 Pro\",\"isDocked\":true,\"trackingMode\":\"system-tracking\"}",
                        succeeded: true
                    )
                ]
            ))
        }
        #endif
    }

    private func callRemoteLLMChat(prompt: String, engine: CameraDuoAIChatEngine) async -> AIChatMessage {
        guard let spec = CameraDuoAIChatEngine.makeRequest(
            config: chatConfig,
            history: Array(chatMessages.dropLast()),
            userPrompt: prompt
        ), let url = URL(string: spec.urlString) else {
            return await engine.respondOnDevice(to: prompt, timestamp: Date().timeIntervalSince1970)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        for (k, v) in spec.headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        req.httpBody = spec.body

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            let parsed = CameraDuoAIChatEngine.parseProviderResponse(mode: chatConfig.mode, data: data)

            if let errMsg = parsed.errorMessage {
                return AIChatMessage(
                    role: .assistant,
                    text: "⚠️ \(chatConfig.mode.displayName) 回應錯誤（HTTP \(statusCode)）：\(errMsg)",
                    timestamp: Date().timeIntervalSince1970
                )
            }
            if !(200..<300).contains(statusCode) {
                return AIChatMessage(
                    role: .assistant,
                    text: "⚠️ \(chatConfig.mode.displayName) HTTP \(statusCode)，請確認 Endpoint、Model 與 API Key。",
                    timestamp: Date().timeIntervalSince1970
                )
            }

            // Execute any live MCP tool calls requested by Gemini / Claude / LiteLLM / OpenAI!
            var invocations: [AIChatToolInvocation] = []
            for call in parsed.plannedCalls {
                let inv = await engine.executeMCPTool(call)
                invocations.append(inv)
            }

            let replyText: String
            if let text = parsed.text, !text.isEmpty {
                replyText = text
            } else if !invocations.isEmpty {
                let lines = invocations.map { inv in
                    inv.succeeded
                        ? "• `\(inv.toolName)` 已執行完成"
                        : "• `\(inv.toolName)` 無法執行：\(inv.resultPreview)"
                }
                replyText = (["已透過 \(chatConfig.mode.displayName) 完成 \(invocations.count) 項 MCP 操作："] + lines).joined(separator: "\n")
            } else {
                return await engine.respondOnDevice(to: prompt, timestamp: Date().timeIntervalSince1970)
            }

            return AIChatMessage(
                role: .assistant,
                text: replyText,
                timestamp: Date().timeIntervalSince1970,
                toolInvocations: invocations
            )
        } catch {
            let fallback = await engine.respondOnDevice(to: prompt, timestamp: Date().timeIntervalSince1970)
            return AIChatMessage(
                role: .assistant,
                text: "（\(chatConfig.mode.displayName) 無法連線，已自動切換離線 On-Device MCP 執行）\n" + fallback.text,
                timestamp: Date().timeIntervalSince1970,
                toolInvocations: fallback.toolInvocations
            )
        }
    }

    public func setMCPServerEnabled(_ enabled: Bool) {
        mcpServerEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.mcpServerEnabledDefaultsKey)
        if enabled {
            restartMCPServer()
        } else {
            mcpServer?.stop()
            mcpServer = nil
            statusMessage = "In-app MCP Service stopped."
        }
    }

    public func setMCPAllowLAN(_ allowLAN: Bool) {
        mcpAllowLAN = allowLAN
        UserDefaults.standard.set(allowLAN, forKey: Self.mcpAllowLANDefaultsKey)
        if mcpServerEnabled {
            restartMCPServer()
        }
    }

    public func rotateMCPSessionToken() {
        mcpSessionToken = CameraDuoMCPServer.generateSessionToken()
        UserDefaults.standard.set(mcpSessionToken, forKey: Self.mcpSessionTokenDefaultsKey)
        if mcpServerEnabled {
            restartMCPServer()
        }
    }

    public func restartMCPServer() {
        mcpServer?.stop()
        let bridge = ViewModelMCPBridge(viewModel: self)
        let server = CameraDuoMCPServer(
            handler: bridge,
            port: mcpPort,
            httpsPort: mcpHTTPSPort,
            sessionToken: mcpSessionToken,
            allowLAN: mcpAllowLAN
        ) { [weak self] line in
            guard let vm = self else { return }
            Task { @MainActor in
                vm.mcpRecentLogs.insert(line, at: 0)
                if vm.mcpRecentLogs.count > 12 {
                    vm.mcpRecentLogs.removeLast()
                }
            }
        }
        do {
            try server.start()
            mcpServer = server
            mcpServerEnabled = true
            statusMessage = "MCP Service listening at \(mcpServiceEndpointURL)"
        } catch {
            mcpServerEnabled = false
            statusMessage = "MCP Server error: \(error.localizedDescription)"
        }
    }

    public func exportClip(_ clip: RecordedSpatialClip, format: StereoExportFormat, swapEyes: Bool = false) {
        isExporting = true
        statusMessage = "Exporting \(format.displayName)…"
        let exportURL = clip.url
            .deletingPathExtension()
            .appendingPathExtension("\(format.rawValue).\(format.fileExtension)")

        Task {
            defer { isExporting = false }
            do {
                let resultURL = try await exporter.exportStereoVideo(
                    sourceURL: clip.url,
                    destinationURL: exportURL,
                    format: format,
                    swapEyes: swapEyes
                )
                statusMessage = "Exported \(resultURL.lastPathComponent)"
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    private func handleFinishedClip(result: Result<URL, Error>) {
        // If iOS stopped the recording asynchronously (e.g. session interruption / phone call / background)
        // before `stopRecording()` was called, clean up recording timers & state so phase NEVER gets stuck!
        if sessionController.phase.isRecordingOrPaused {
            stopElapsedTimer()
            hardwareLongPressTask?.cancel()
            hardwareLongPressTask = nil
            hardwareSingleClickTask?.cancel()
            hardwareSingleClickTask = nil
            hardwareShutterStateMachine.onRecordingStopped()
            UIApplication.shared.isIdleTimerDisabled = false
            if isViewfinderBlackoutEnabled {
                setViewfinderBlackoutEnabled(false)
            }
            cancelPausedViewfinderSleep()
            restoreScreenBrightnessAfterCoolingDim()
            elapsedDisplay = sessionController.stopRecording(at: Date().timeIntervalSince1970)
            syncIdlePowerSavingState()
        }
        sessionController.completeFinishing()
        switch result {
        case .success(let url):
            let descriptor = MVHEVCDescriptor.make(
                profile: activeProfile,
                calibration: sessionController.calibration
            )
            let clip = RecordedSpatialClip(
                id: UUID(),
                url: url,
                createdAt: Date(),
                profile: activeProfile,
                descriptor: descriptor,
                durationSeconds: sessionController.lastElapsedSeconds
            )
            recordedClips.insert(clip, at: 0)
            statusMessage = nil
            Task {
                let thumb = await Self.makeVideoThumbnail(from: url)
                let report = try? await SpatialMediaVerifier.verifySpatialVideo(at: url)
                self.latestCapturedMedia = LatestCapturedMedia(
                    url: url,
                    isVideo: true,
                    createdAt: clip.createdAt,
                    thumbnail: thumb,
                    verificationBadge: report?.summaryBadge ?? "MV-HEVC Spatial Video (\(clip.profile.name))",
                    clip: clip
                )
            }
            let isRunningTestsOrFake = isFakeCameraActive
                || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            if !isRunningTestsOrFake && (autoSaveToPhotos || viewfinderTools.saveDestination == .photosLibrary) {
                saveClipToPhotos(clip)
            } else {
                endRecordingSaveBackgroundTask()
            }
        case .failure(let error):
            sessionController.fail(reason: error.localizedDescription)
            sessionController.resetAfterError()
            statusMessage = "⚠️ 錄影失敗：\(error.localizedDescription)"
            endRecordingSaveBackgroundTask()
        }
    }

    private func makeClipURL(profile: SpatialCaptureProfile) -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withYear, .withMonth, .withDay, .withTime]
        let stamp = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "")
        let unique = UUID().uuidString.prefix(6)
        return docs.appendingPathComponent("CameraDuo_\(profile.id)_\(stamp)_\(unique).mov")
    }

    private func refreshClipLibrary() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: docs,
            includingPropertiesForKeys: [.creationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        recordedClips = urls
            .filter { $0.pathExtension.lowercased() == "mov" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .map { url in
                RecordedSpatialClip(
                    id: UUID(),
                    url: url,
                    createdAt: (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date(),
                    profile: .routeB4K30HDR,
                    descriptor: MVHEVCDescriptor.make(profile: .routeB4K30HDR, calibration: .iPhone15ProDefault),
                    durationSeconds: 0
                )
            }

        if let latestURL = urls
            .filter({ ["mov", "heic"].contains($0.pathExtension.lowercased()) })
            .sorted(by: { $0.lastPathComponent > $1.lastPathComponent })
            .first {
            let isVideo = latestURL.pathExtension.lowercased() == "mov"
            let matchingClip = recordedClips.first(where: { $0.url == latestURL })
            Task {
                let thumb = isVideo
                    ? await Self.makeVideoThumbnail(from: latestURL)
                    : Self.makeImageThumbnail(from: latestURL)
                self.latestCapturedMedia = LatestCapturedMedia(
                    url: latestURL,
                    isVideo: isVideo,
                    createdAt: (try? latestURL.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date(),
                    thumbnail: thumb,
                    verificationBadge: isVideo ? "MV-HEVC Spatial Video" : "StereoPair HEIC Spatial Photo",
                    clip: matchingClip
                )
            }
        }

        #if DEBUG
        if recordedClips.isEmpty && ProcessInfo.processInfo.arguments.contains("-ui-demo-clips") {
            let now = Date()
            recordedClips = [
                RecordedSpatialClip(
                    id: UUID(),
                    url: docs.appendingPathComponent("CameraDuo_4K30_HDR_SunsetPier.mov"),
                    createdAt: now.addingTimeInterval(-1800),
                    profile: .routeB4K30HDR,
                    descriptor: MVHEVCDescriptor.make(profile: .routeB4K30HDR, calibration: .iPhone15ProDefault),
                    durationSeconds: 74
                ),
                RecordedSpatialClip(
                    id: UUID(),
                    url: docs.appendingPathComponent("CameraDuo_1080p60_HDR_Skatepark.mov"),
                    createdAt: now.addingTimeInterval(-7200),
                    profile: .routeB1080p60HDR,
                    descriptor: MVHEVCDescriptor.make(profile: .routeB1080p60HDR, calibration: .iPhone15ProDefault),
                    durationSeconds: 42
                ),
                RecordedSpatialClip(
                    id: UUID(),
                    url: docs.appendingPathComponent("CameraDuo_Native_1080p30_Studio.mov"),
                    createdAt: now.addingTimeInterval(-86400),
                    profile: .routeANative1080p30,
                    descriptor: MVHEVCDescriptor.make(profile: .routeANative1080p30, calibration: .iPhone15ProDefault),
                    durationSeconds: 128
                )
            ]
        }
        #endif
        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if !isRunningTests {
            Task { @MainActor [weak self] in
                _ = await self?.recoverPendingPhotosImportsOnLaunch(skipPhotosUploadForTests: false)
            }
        }
    }

    public func savePhotoFileToPhotos(_ url: URL) {
        Task {
            do {
                try await spatialPhotoWriter.saveSpatialPhotoToPhotosLibrary(fileURL: url)
                statusMessage = nil
            } catch {
                statusMessage = "⚠️ 無法存入「照片」：\(error.localizedDescription)"
            }
        }
    }

    private static func makeImageThumbnail(from url: URL) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return UIImage(contentsOfFile: url.path)
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 320
        ]
        if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) {
            return UIImage(cgImage: cg)
        }
        return UIImage(contentsOfFile: url.path)
    }

    private static func makeVideoThumbnail(from url: URL) async -> UIImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 320)
        return await withCheckedContinuation { continuation in
            generator.generateCGImageAsynchronously(for: .zero) { cgImage, _, _ in
                if let cgImage {
                    continuation.resume(returning: UIImage(cgImage: cgImage))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func startElapsedTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let viewModel = self else { return }
            Task { @MainActor in
                let nextSeconds = viewModel.sessionController.elapsedSeconds(at: Date().timeIntervalSince1970)
                // Quantize UI timer publishes to integer seconds (1Hz instead of 4Hz) so SwiftUI
                // commits strictly <= 1 frame/sec during AOD blackout, letting LTPO ProMotion stay at 10Hz!
                if Int(nextSeconds) != Int(viewModel.elapsedDisplay) {
                    viewModel.elapsedDisplay = nextSeconds
                    viewModel.syncPiPOverlayStatus()
                }
            }
        }
    }

    private func stopElapsedTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func setupPiPController() {
        pipController.onPiPStateChanged = { [weak self] active in
            guard let self else { return }
            self.isPictureInPictureActive = active
            self.syncIdlePowerSavingState()
            self.syncPiPOverlayStatus()
        }
        pipController.onPiPClosedInBackground = { [weak self] in
            guard let self else { return }
            // User explicitly tapped ✕ to close the floating PiP window while still in the background:
            // immediately finalize & save any active recording and power down camera hardware cleanly!
            if self.sessionController.phase.isRecordingOrPaused {
                self.stopRecording()
            } else {
                self.suspendCameraHardwareForPowerSaving()
            }
            UIApplication.shared.isIdleTimerDisabled = false
        }
        pipController.setEnabled(isBackgroundPiPEnabled)
        routeAEngine.setMultitaskingCameraAccessEnabled(isBackgroundPiPEnabled)
        routeBEngine.setMultitaskingCameraAccessEnabled(isBackgroundPiPEnabled)
    }

    public func togglePictureInPicture() {
        UISelectionFeedbackGenerator().selectionChanged()
        if !isBackgroundPiPEnabled {
            isBackgroundPiPEnabled = true
        }
        syncPiPOverlayStatus()
        pipController.togglePictureInPicture()
    }

    public func syncPiPOverlayStatus() {
        guard isBackgroundPiPEnabled || isPictureInPictureActive else { return }
        pipController.updateOverlayStatus(
            orientation: sessionController.orientation,
            isRecording: sessionController.phase.isRecording,
            isPaused: sessionController.phase.isPaused,
            elapsedSeconds: elapsedDisplay,
            isSpatial3D: sessionController.isCapturingSpatial3D,
            zoomLabel: viewfinderTools.formattedZoom
        )
    }

    private func observeSystemEvents() {
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()

        NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let viewModel = self else { return }
            Task { @MainActor in
                viewModel.syncThermalState()
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                // During active recording/blackout, do NOT clear `isIdleTimerDisabled` on transient system
                // banners/Control Center pulls (otherwise iOS auto-locks 30s later and interrupts the clip!).
                if !self.sessionController.phase.isRecordingOrPaused {
                    self.cancelPausedViewfinderSleep()
                    self.restoreScreenBrightnessAfterCoolingDim()
                    UIApplication.shared.isIdleTimerDisabled = false
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.backgroundPiPVerifyTask?.cancel()
                self.backgroundPiPVerifyTask = nil
                self.pipController.stopPictureInPictureIfActive()
                if self.sessionController.phase.isRecordingOrPaused || self.isViewfinderBlackoutEnabled {
                    UIApplication.shared.isIdleTimerDisabled = true
                }
                // iOS suspends/cancels NWListener sockets after backgrounding; cleanly re-bind if EITHER :8790 or :8791 dropped!
                if self.mcpServerEnabled,
                   self.mcpServer?.isListening != true || (self.mcpServer?.httpsPort != nil && self.mcpServer?.isHTTPSListening != true) {
                    self.restartMCPServer()
                }
            }
        }

        // Safely finalize & save any active recording (both Route A MovieFileOutput and Route B AVAssetWriter)
        // under a UIBackgroundTask if the user locks the phone, switches apps, or receives a phone call —
        // UNLESS Background Camera PiP is enabled and actively keeping the capture session live in PiP!
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.endPreviewTransitionSnapshot()
                if self.isBackgroundPiPEnabled && self.pipController.isArmedForBackgroundPiP {
                    // Give iOS up to 650ms to finish automatic inline PiP handoff (`canStartPictureInPictureAutomaticallyFromInline`)
                    // before assuming PiP did not engage (e.g., user locked the screen instead of switching apps).
                    self.backgroundPiPVerifyTask?.cancel()
                    self.backgroundPiPVerifyTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 650_000_000)
                        guard !Task.isCancelled, let self,
                              UIApplication.shared.applicationState == .background else { return }
                        if !self.pipController.isPictureInPictureActive && !self.pipController.isStartingPictureInPicture {
                            if self.sessionController.phase.isRecordingOrPaused {
                                self.stopRecording()
                            } else {
                                self.cancelPausedViewfinderSleep()
                                if !self.isViewfinderBlackoutEnabled {
                                    self.restoreScreenBrightnessAfterCoolingDim()
                                }
                                self.routeAEngine.clearCachedFrames()
                                self.routeBEngine.clearCachedFrames()
                                self.suspendCameraHardwareForPowerSaving()
                            }
                            UIApplication.shared.isIdleTimerDisabled = false
                        }
                    }
                    return
                }
                if self.sessionController.phase.isRecordingOrPaused {
                    self.stopRecording()
                    UIApplication.shared.isIdleTimerDisabled = false
                } else {
                    self.cancelPausedViewfinderSleep()
                    if !self.isViewfinderBlackoutEnabled {
                        self.restoreScreenBrightnessAfterCoolingDim()
                    }
                    UIApplication.shared.isIdleTimerDisabled = false
                    self.routeAEngine.clearCachedFrames()
                    self.routeBEngine.clearCachedFrames()
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                guard self.sessionController.phase.isRecordingOrPaused else { return }
                if !self.isFakeCameraActive && self.activeProfile.route == .routeBCustomMultiCam {
                    // Flush trailing fragment synchronously before iOS terminates the process!
                    _ = self.routeBEngine.stopRecordingSynchronously(timeoutSeconds: 1.5)
                }
                self.stopRecording()
            }
        }

        NotificationCenter.default.addObserver(
            forName: AVCaptureSession.wasInterruptedNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let interruptedSession = notification.object as? AVCaptureSession
            Task { @MainActor in
                guard let self, self.sessionController.phase.isRecordingOrPaused else { return }
                let activeSession: AVCaptureSession = (self.activeProfile.route == .routeANativeAPI)
                    ? self.routeAEngine.session
                    : self.routeBEngine.session
                guard interruptedSession == nil || interruptedSession === activeSession else { return }
                self.stopRecording()
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIDevice.orientationDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let viewModel = self else { return }
            Task { @MainActor in
                viewModel.syncOrientation()
            }
        }

        // Apple Native Camera pattern: ONLY after an explicit tap-to-focus (`.autoFocus`), once the user pans
        // to a new scene, resume centered `.continuousAutoFocus` + `.continuousAutoExposure` ONCE (never re-triggering
        // on every gentle handheld motion, which would cause repeated optical micro-jolts!).
        NotificationCenter.default.addObserver(
            forName: AVCaptureDevice.subjectAreaDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let viewModel = self else { return }
            Task { @MainActor in
                guard viewModel.hasPendingTapFocusReset else { return }
                let elapsed = Date().timeIntervalSinceReferenceDate - viewModel.lastExplicitTapFocusAt
                guard elapsed >= 2.5,
                      !viewModel.viewfinderTools.isFocusLocked,
                      !viewModel.viewfinderTools.isAEAFLocked,
                      !(viewModel.subjectTracker.isEnabled && viewModel.subjectTracker.isUserPinned) else { return }
                viewModel.hasPendingTapFocusReset = false
                viewModel.viewfinderTools.focusPoint = .center
                viewModel.lastAppliedOpticalTools = nil
                viewModel.syncHardwareOpticalControls(debounced: false, explicitTapFocus: false)
            }
        }

        startAccelerometerMonitoringIfNeeded()
        syncThermalState()
        syncOrientation()
    }

    private func startAccelerometerMonitoringIfNeeded() {
        // 100Hz CoreMotion DeviceMotion runs on a dedicated background OperationQueue:
        // - Feeds exact gyro quaternions + angular rates into `SpatialDynamicEISController` at 100Hz
        //   for stereo-locked Metal EIS with ZERO Main Thread spam.
        // - Throttles Horizon Level + Dynamic EIS HUD telemetry updates to ~12.5Hz (0.08s).
        if motionManager.isDeviceMotionAvailable {
            guard !motionManager.isDeviceMotionActive else { return }
            motionManager.deviceMotionUpdateInterval = 0.01 // 100Hz IMU for crisp SLERP interpolation
            levelHaptic.prepare()
            motionManager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: motionQueue) { [weak self] motion, _ in
                guard let viewModel = self, let motion else { return }
                let q = motion.attitude.quaternion
                let rate = motion.rotationRate
                let sample = GyroMotionSample(
                    timestamp: motion.timestamp,
                    attitude: GyroQuaternion(x: q.x, y: q.y, z: q.z, w: q.w),
                    rotationRateX: rate.x,
                    rotationRateY: rate.y,
                    rotationRateZ: rate.z
                )

                viewModel.dynamicEISLock.lock()
                viewModel.dynamicEISController.ingest(sample)
                let eisOutput = viewModel.dynamicEISController.evaluateFrame(
                    pts: motion.timestamp,
                    isDocked: viewModel.cachedIsDockedForMotion,
                    dockKitCommandedSpeedDegPerSec: viewModel.cachedDockKitSpeedDegPerSec,
                    userZoomFactor: viewModel.cachedUserZoomForMotion,
                    orientation: viewModel.cachedOrientationForMotion
                )
                let shouldPushHUD = (motion.timestamp - viewModel.lastMotionHUDPushTimestamp) >= 0.08
                if shouldPushHUD {
                    viewModel.lastMotionHUDPushTimestamp = motion.timestamp
                }
                viewModel.dynamicEISLock.unlock()

                viewModel.routeBEngine.updateDynamicEIS(eisOutput)

                // Zero-power 100Hz double-knock ("叩叩") wake detector during OLED AOD blackout!
                viewModel.wakeDetectorLock.lock()
                let listenKnock = viewModel.cachedPreviewHiddenForWake && viewModel.cachedDoubleKnockWakeEnabled
                var wokeByKnock = false
                if listenKnock {
                    // Use raw total acceleration (`gravity + userAcceleration`) so Apple's attitude-fusion
                    // low-pass filter NEVER attenuates crisp <10ms fingertip taps on the titanium side rail!
                    let gVec = motion.gravity
                    let ua = motion.userAcceleration
                    let angSpeed = sqrt(rate.x * rate.x + rate.y * rate.y + rate.z * rate.z)
                    wokeByKnock = viewModel.knockWakeDetector.ingest(
                        KnockMotionSample(
                            timestamp: motion.timestamp,
                            userAccelX: gVec.x + ua.x,
                            userAccelY: gVec.y + ua.y,
                            userAccelZ: gVec.z + ua.z,
                            angularSpeedRadPerSec: angSpeed
                        )
                    )
                }
                viewModel.wakeDetectorLock.unlock()
                if wokeByKnock {
                    Task { @MainActor in
                        guard viewModel.isPreviewLayerHiddenForPowerSaving, viewModel.doubleKnockToWakeEnabled else { return }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        viewModel.wakeFromViewfinderBlackout()
                    }
                }

                guard shouldPushHUD else { return }
                let g = GravityVector(x: motion.gravity.x, y: motion.gravity.y, z: motion.gravity.z)
                Task { @MainActor in
                    viewModel.applyMotionHUDUpdate(gravity: g, eisOutput: eisOutput)
                }
            }
            return
        }

        // Fallback for environments without DeviceMotion (e.g., Simulator)
        guard motionManager.isAccelerometerAvailable, !motionManager.isAccelerometerActive else { return }
        motionManager.accelerometerUpdateInterval = 0.08
        levelHaptic.prepare()
        motionManager.startAccelerometerUpdates(to: motionQueue) { [weak self] data, _ in
            guard let viewModel = self, let accel = data?.acceleration else { return }
            let g = GravityVector(x: accel.x, y: accel.y, z: accel.z)
            Task { @MainActor in
                viewModel.applyMotionHUDUpdate(gravity: g, eisOutput: nil)
            }
        }
    }

    private func applyMotionHUDUpdate(gravity g: GravityVector, eisOutput: DynamicEISFrameOutput?) {
        latestGravity = g
        syncOrientation(debounced: true)
        // During AOD OLED blackout, skip all 20–30Hz horizon/tilt/EIS HUD `@Published` writes so
        // SwiftUI performs ZERO motion-driven redraws and iPhone 15 Pro LTPO stays in minimum refresh!
        if isPreviewLayerHiddenForPowerSaving {
            return
        }
        if let eisOutput {
            let quantizedEIS = DynamicEISFrameOutput(
                policy: eisOutput.policy,
                cropScale: (eisOutput.cropScale * 100.0).rounded() / 100.0,
                zoomSplit: eisOutput.zoomSplit,
                compRollRadians: eisOutput.compRollRadians,
                compShiftX: eisOutput.compShiftX,
                compShiftY: eisOutput.compShiftY,
                rmsAngularSpeedRadPerSec: (eisOutput.rmsAngularSpeedRadPerSec * 20.0).rounded() / 20.0,
                isHighShakeWarning: eisOutput.isHighShakeWarning,
                suggestsRouteB4KPrompt: eisOutput.suggestsRouteB4KPrompt
            )
            let policyChanged = quantizedEIS.policy != activeDynamicEIS.policy
            let promptChanged = quantizedEIS.suggestsRouteB4KPrompt != activeDynamicEIS.suggestsRouteB4KPrompt
            if policyChanged
                || promptChanged
                || quantizedEIS.marginPercent != activeDynamicEIS.marginPercent
                || quantizedEIS.isHighShakeWarning != activeDynamicEIS.isHighShakeWarning {
                activeDynamicEIS = quantizedEIS
                refreshSpatialSafetyAlerts()
            }
        }
        let raw = HorizonLevelReading.compute(
            gravity: g,
            orientation: sessionController.orientation
        )
        let quantized = HorizonLevelReading(
            rollDegrees: (raw.rollDegrees * 2.0).rounded() / 2.0,
            isLevel: raw.isLevel,
            isTopDownFlat: raw.isTopDownFlat,
            topDownOffsetX: (raw.topDownOffsetX * 50.0).rounded() / 50.0,
            topDownOffsetY: (raw.topDownOffsetY * 50.0).rounded() / 50.0
        )
        if quantized.isLevel && !wasPreviouslyLevel && viewfinderTools.showHorizonLevel {
            levelHaptic.impactOccurred()
        }
        wasPreviouslyLevel = quantized.isLevel
        if quantized != horizonLevel {
            horizonLevel = quantized
        }
        if abs(g.z) < 0.85 {
            let rawTilt = atan2(-g.x, -g.y) * 180.0 / .pi
            let clampedTilt = rawTilt.rounded()
            let tiltDelta = ((clampedTilt - continuousTiltDegrees).truncatingRemainder(dividingBy: 360.0) + 540.0)
                .truncatingRemainder(dividingBy: 360.0) - 180.0
            if abs(tiltDelta) >= 1.0 {
                continuousTiltDegrees += tiltDelta
            }
            let rawProximity = min(max(atan2(abs(g.x), abs(g.y)) / (.pi / 2.0), 0.0), 1.0)
            let quantizedProximity = (rawProximity * 50.0).rounded() / 50.0
            if quantizedProximity != spatialLandscapeProximity {
                spatialLandscapeProximity = quantizedProximity
            }
        }
    }

    public func updateViewportSize(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        lastViewportSize = size
        syncTrackingOverlayAndVisionConfig()
        let isLandscape = size.width > size.height
        if isLandscape != latestViewportIsLandscape {
            latestViewportIsLandscape = isLandscape
            syncOrientation()
        }
    }

    private func syncThermalState() {
        let mapped: ThermalLevel
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: mapped = .nominal
        case .fair: mapped = .fair
        case .serious: mapped = .serious
        case .critical: mapped = .critical
        @unknown default: mapped = .nominal
        }
        let nowTs = Date().timeIntervalSince1970
        if mapped != sessionController.thermalLevel {
            thermalStateEnteredAt = nowTs
            thermalHistory.append(ThermalTransitionSample(timestamp: nowTs, level: mapped))
            if thermalHistory.count > 12 {
                thermalHistory.removeFirst(thermalHistory.count - 12)
            }
        }
        sessionController.updateThermalLevel(mapped, now: nowTs)
        syncTrackingOverlayAndVisionConfig()
        syncCoolingStabilization()
        evaluateSmartAutoPolicy(forceApply: false)
    }

    private func currentWindowInterfaceOrientation() -> DeviceOrientation? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        let orientation: UIInterfaceOrientation?
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            orientation = activeScene?.effectiveGeometry.interfaceOrientation
        } else {
            orientation = activeScene?.interfaceOrientation
        }
        #else
        orientation = activeScene?.interfaceOrientation
        #endif
        guard let orientation else { return nil }
        // IMPORTANT: UIInterfaceOrientation.landscapeRight == UIDeviceOrientation.landscapeLeft (0° native sensor),
        // and UIInterfaceOrientation.landscapeLeft == UIDeviceOrientation.landscapeRight (180°).
        return OrientationResolver.fromUIInterfaceOrientation(
            isLandscapeLeft: orientation == .landscapeLeft,
            isLandscapeRight: orientation == .landscapeRight,
            isPortrait: orientation == .portrait,
            isPortraitUpsideDown: orientation == .portraitUpsideDown
        )
    }

    private func currentUIDeviceOrientation() -> DeviceOrientation? {
        switch UIDevice.current.orientation {
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        case .portrait: return .portrait
        case .portraitUpsideDown: return .portraitUpsideDown
        default: return nil
        }
    }

    private func syncOrientation(debounced: Bool = false) {
        let interfaceDeviceOrientation = currentWindowInterfaceOrientation()
        let resolved = OrientationResolver.resolve(
            gravity: latestGravity,
            interfaceOrientation: interfaceDeviceOrientation,
            viewportIsLandscape: latestViewportIsLandscape,
            deviceOrientation: currentUIDeviceOrientation(),
            previous: sessionController.orientation
        )

        if debounced && resolved != sessionController.orientation {
            // Short 70ms debounce suppresses boundary jitter while feeling immediate and silky
            if pendingOrientationCandidate != resolved {
                pendingOrientationCandidate = resolved
                orientationDebounceTask?.cancel()
                orientationDebounceTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 70_000_000)
                    guard !Task.isCancelled, let self else { return }
                    self.pendingOrientationCandidate = nil
                    self.applyResolvedOrientation(resolved, interfaceDeviceOrientation: self.currentWindowInterfaceOrientation())
                }
            }
            return
        }

        pendingOrientationCandidate = nil
        orientationDebounceTask?.cancel()
        applyResolvedOrientation(resolved, interfaceDeviceOrientation: interfaceDeviceOrientation)
    }

    private func applyResolvedOrientation(
        _ resolved: DeviceOrientation,
        interfaceDeviceOrientation: DeviceOrientation?
    ) {
        if resolved != sessionController.orientation || sessionController.warnings.contains(.portraitOrientationBlocked) == resolved.isHorizontalStereoAligned {
            sessionController.updateOrientation(resolved)
            dynamicEISLock.lock()
            cachedOrientationForMotion = resolved
            dynamicEISLock.unlock()
            // Never alter Route A spatial state or snap zoom while a recording is actively in progress!
            if !sessionController.phase.isRecordingOrPaused {
                syncRouteASpatialVideoEnabledState()
            }
            syncCoolingStabilization()
            refreshSpatialSafetyAlerts()
        }
        // Preview layer stays rock-solid matching the UIWindowScene's orientation (90° on portrait-locked iPhone,
        // matching Apple Native Camera & Spatialify — ZERO rotation flash or upside-down flip).
        // Meanwhile, HUD control icons smoothly rotate to match the physical orientation!
        let previewOrientation = interfaceDeviceOrientation ?? .portrait
        let previewAngle = CGFloat(previewOrientation.backCameraVideoRotationAngle)
        if previewVideoRotationAngle != previewAngle {
            previewVideoRotationAngle = previewAngle
            syncTrackingOverlayAndVisionConfig()
        }
        var targetHUDRotation = previewOrientation == .portrait
            ? resolved.portraitWindowHUDRotationDegrees
            : 0.0
        #if targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-ui-hud-rotate"), idx + 1 < args.count,
           let forced = Double(args[idx + 1]) {
            targetHUDRotation = forced
            if abs(forced.truncatingRemainder(dividingBy: 180.0)) > 1.0 && !sessionController.orientation.isHorizontalStereoAligned {
                sessionController.updateOrientation(forced > 0 ? .landscapeLeft : .landscapeRight)
            }
        }
        #endif
        // Shortest-arc angle unwrapping so rotating e.g. -90° -> 180° glides -90° instead of spinning +270°
        let delta = ((targetHUDRotation - hudControlRotationDegrees).truncatingRemainder(dividingBy: 360.0) + 540.0)
            .truncatingRemainder(dividingBy: 360.0) - 180.0
        if abs(delta) > 0.5 {
            hudControlRotationDegrees += delta
        }
        if latestGravity == nil {
            let isSimulatedLandscape = abs(targetHUDRotation.truncatingRemainder(dividingBy: 180.0)) > 1.0
                || resolved.isHorizontalStereoAligned
            let fallbackProx = isSimulatedLandscape ? 1.0 : 0.0
            if spatialLandscapeProximity != fallbackProx {
                spatialLandscapeProximity = fallbackProx
            }
            if abs(continuousTiltDegrees - targetHUDRotation) > 0.5 {
                continuousTiltDegrees = targetHUDRotation
            }
        }
        // Distinct guard: keep preview layer aligned to UIWindowScene (90° on portrait-locked iPhone)
        // while keeping Route A movieOutput aligned to physical device orientation!
        if lastAppliedRouteBRotation != previewAngle {
            lastAppliedRouteBRotation = previewAngle
            routeBEngine.updateVideoRotationAngle(previewAngle)
            routeAEngine.updatePreviewRotationAngle(previewAngle)
        }
        let routeAAngle = CGFloat(resolved.backCameraVideoRotationAngle)
        if lastAppliedRouteARotation != routeAAngle {
            lastAppliedRouteARotation = routeAAngle
            routeAEngine.updateVideoRotationAngle(routeAAngle)
        }
    }

    private static func probeDeviceCapabilities() -> DeviceCapabilities {
        let iosMajor = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        let availableBytes = availableDiskBytes()
        return DeviceCapabilities(
            iosMajorVersion: iosMajor,
            supportsMultiCam: AVCaptureMultiCamSession.isMultiCamSupported,
            supportsMVHEVCHardwareEncode: VTIsStereoMVHEVCEncodeSupported(),
            supportsNativeSpatialAPI: RouteASpatialCaptureEngine.isRuntimeSupported,
            availableStorageBytes: availableBytes
        )
    }

    private static func availableDiskBytes() -> UInt64 {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let cap = values?.volumeAvailableCapacityForImportantUsage, cap > 0 {
            return UInt64(cap)
        }
        return 32_000_000_000
    }
}

/// `@MainActor` adapter allowing the embedded `CameraDuoMCPServer` to inspect and control `SpatialCameraViewModel`.
final class ViewModelMCPBridge: CameraDuoMCPActionHandler, @unchecked Sendable {
    private weak var viewModel: SpatialCameraViewModel?

    init(viewModel: SpatialCameraViewModel) {
        self.viewModel = viewModel
    }

    func getAppState() async -> MCPAppStateSnapshot {
        await MainActor.run {
            guard let vm = viewModel else {
                return MCPAppStateSnapshot(
                    controller: RecordingSessionController(),
                    tools: ViewfinderToolsState(),
                    previewMode: .sideBySide,
                    clipCount: 0
                )
            }
            return vm.makeMCPAppStateSnapshot()
        }
    }

    func getCalibration() async -> StereoCalibrationProfile {
        await MainActor.run {
            viewModel?.calibration ?? .iPhone15ProDefault
        }
    }

    func listClips() async -> [MCPClipSummary] {
        await MainActor.run {
            (viewModel?.recordedClips ?? []).map { clip in
                MCPClipSummary(
                    id: clip.id.uuidString,
                    filename: clip.filename,
                    profileId: clip.profile.id,
                    profileName: clip.profile.name,
                    durationSeconds: clip.durationSeconds,
                    fileSizeBytes: clip.fileSizeBytes
                )
            }
        }
    }

    func selectProfile(profileId: String, customBitrateMbps: Double?) async throws -> MCPAppStateSnapshot {
        try await MainActor.run {
            guard let vm = viewModel else {
                throw CameraDuoMCPError.actionBlocked("Camera controller unavailable")
            }
            guard var preset = SpatialCaptureProfile.allPresets.first(where: { $0.id == profileId }) else {
                throw CameraDuoMCPError.invalidParameter("Unknown profileId: \(profileId)")
            }
            if let customBitrateMbps {
                preset = preset.withBitrateMbps(customBitrateMbps)
            }
            vm.isAutoQualityEnabled = false
            vm.selectProfile(preset)
            return vm.makeMCPAppStateSnapshot()
        }
    }

    func updateViewfinderTools(_ patch: [String: MCPJSONValue]) async throws -> MCPAppStateSnapshot {
        try await MainActor.run {
            guard let vm = viewModel else {
                throw CameraDuoMCPError.actionBlocked("Camera controller unavailable")
            }
            if let kindRaw = patch["mediaKind"]?.stringValue {
                let normalizedKind: CaptureMediaKind? = {
                    if let exact = CaptureMediaKind(rawValue: kindRaw) { return exact }
                    switch kindRaw.lowercased() {
                    case "spatialphoto", "photo": return .spatialPhoto
                    case "spatialvideo", "video": return .spatialVideo
                    default: return nil
                    }
                }()
                if let kind = normalizedKind {
                    guard !vm.sessionController.phase.isRecordingOrPaused else {
                        throw CameraDuoMCPError.actionBlocked("Cannot switch capture mode while recording or paused")
                    }
                    vm.viewfinderTools.mediaKind = kind
                    vm.pushWatchStatusSnapshot(force: true)
                }
            }
            if let fx = patch["focusX"]?.doubleValue, let fy = patch["focusY"]?.doubleValue {
                let vfPoint: NormalizedPoint
                if vm.isFakeCameraActive {
                    vfPoint = NormalizedPoint(x: fx, y: fy)
                } else {
                    let vpAspect = vm.lastViewportSize.height > 1
                        ? Double(vm.lastViewportSize.width / vm.lastViewportSize.height)
                        : (9.0 / 19.5)
                    vfPoint = WatchPreviewCoordinateMapper.previewPointToViewfinderPoint(
                        NormalizedPoint(x: fx, y: fy),
                        outputOrientation: vm.sessionController.orientation,
                        previewRotationAngle: Double(vm.previewVideoRotationAngle),
                        viewportAspect: vpAspect
                    )
                }
                vm.focusViewfinder(at: vfPoint, lockAEAF: patch["lockAEAF"]?.boolValue ?? false)
            }
            if let ev = patch["exposureBiasEV"]?.doubleValue {
                vm.setExposureBias(ev)
            }
            if let torchRaw = patch["torchMode"]?.stringValue, let torch = TorchAssistMode(rawValue: torchRaw) {
                vm.viewfinderTools.torchMode = torch
                vm.syncHardwareOpticalControls()
            }
            if let timerSec = patch["timerSeconds"]?.intValue, let timer = ShutterTimerOption(rawValue: timerSec) {
                vm.viewfinderTools.timerOption = timer
            }
            if let zebra = patch["showZebraOverexposure"]?.boolValue {
                vm.viewfinderTools.showZebraOverexposure = zebra
            }
            if let peaking = patch["showFocusPeaking"]?.boolValue {
                vm.viewfinderTools.showFocusPeaking = peaking
            }
            if let grid = patch["showHorizonGrid"]?.boolValue {
                vm.viewfinderTools.showHorizonGrid = grid
            }
            if let level = patch["showHorizonLevel"]?.boolValue {
                vm.viewfinderTools.showHorizonLevel = level
            }
            if let destRaw = patch["saveDestination"]?.stringValue, let dest = SaveDestination(rawValue: destRaw) {
                vm.viewfinderTools.saveDestination = dest
            }
            if let lensPos = patch["manualLensPosition"]?.doubleValue {
                vm.setManualFocusPosition(lensPos)
            }
            if let lockFocus = patch["lockFocus"]?.boolValue {
                if lockFocus {
                    vm.viewfinderTools.lockFocus()
                } else {
                    vm.viewfinderTools.unlockFocus()
                }
                vm.syncHardwareOpticalControls()
            }
            if let lock = patch["lockAEAF"]?.boolValue {
                if lock {
                    vm.focusViewfinder(at: vm.viewfinderTools.focusPoint, lockAEAF: true)
                } else {
                    vm.unlockAEAF()
                }
            }
            if let brightness = patch["previewBrightness"]?.doubleValue {
                vm.setViewfinderPreviewBrightness(brightness)
            }
            if let brightnessLocked = patch["previewBrightnessLocked"]?.boolValue {
                if brightnessLocked {
                    vm.setViewfinderPreviewBrightness(max(0.05, vm.viewfinderPreviewBrightness), lockManual: true)
                } else {
                    vm.unlockPreviewBrightnessToAuto()
                }
            }
            if let autoLock = patch["autoLockDarkScreenEnabled"]?.boolValue {
                vm.autoLockDarkScreenEnabled = autoLock
            }
            if let blackout = patch["viewfinderBlackout"]?.boolValue {
                if blackout {
                    vm.setViewfinderBlackoutEnabled(true)
                } else {
                    vm.wakeFromViewfinderBlackout(forceUnlock: true)
                }
            }
            if let locked = patch["blackoutScreenLocked"]?.boolValue {
                if locked {
                    vm.enterLockedDarkScreen()
                } else {
                    vm.unlockDarkScreenAndWake()
                }
            }
            if let guardrail = patch["appleNativeGuardrailMode"]?.boolValue {
                vm.setAppleNativeGuardrailMode(guardrail)
            }
            if let knockWake = patch["doubleKnockToWakeEnabled"]?.boolValue {
                vm.doubleKnockToWakeEnabled = knockWake
            }
            if let blowWake = patch["blowToWakeEnabled"]?.boolValue {
                vm.blowToWakeEnabled = blowWake
            }
            if let screenB = patch["screenBrightness"]?.doubleValue {
                UIScreen.main.brightness = CGFloat(min(max(screenB, 0.02), 1.0))
            }
            if let autoDim = patch["autoDimScreenDuringRecording"]?.boolValue {
                vm.autoDimScreenDuringRecording = autoDim
            }
            if let autoEIS = patch["autoDisableEISForCooling"]?.boolValue {
                vm.autoDisableEISForCooling = autoEIS
            }
            if let autoSave = patch["autoSaveToPhotos"]?.boolValue {
                vm.autoSaveToPhotos = autoSave
            }
            if let langRaw = patch["language"]?.stringValue,
               let lang = CameraDuoLanguage.fromCode(langRaw) {
                vm.language = lang
            }
            if let autoQual = patch["autoQualityEnabled"]?.boolValue {
                if autoQual {
                    vm.enableSmartAutoQuality()
                } else {
                    vm.setQualityLadderIndex(vm.qualityLadderIndex)
                }
            }
            if let ladderIdx = patch["qualityLadderIndex"]?.intValue {
                vm.setQualityLadderIndex(ladderIdx)
            }
            if let mbps = patch["bitrateMbps"]?.doubleValue {
                vm.updateBitrate(mbps)
            }
            if let modeRaw = patch["previewMode"]?.stringValue?.lowercased() {
                switch modeRaw {
                case "sbs", "sidebyside": vm.previewMode = .sideBySide
                case "anaglyph": vm.previewMode = .anaglyphRedCyan
                case "left": vm.previewMode = .leftEyeOnly
                case "right": vm.previewMode = .rightEyeOnly
                case "split": vm.previewMode = .splitCompare
                default: break
                }
            }
            if patch["resetCalibrationDefaults"]?.boolValue == true {
                vm.calibration = .iPhone15ProDefault
            }
            return vm.makeMCPAppStateSnapshot()
        }
    }

    func configureAppSettings(_ patch: [String: MCPJSONValue]) async throws -> MCPAppStateSnapshot {
        try await updateViewfinderTools(patch)
    }

    func updateCalibration(_ patch: [String: MCPJSONValue]) async throws -> StereoCalibrationProfile {
        try await MainActor.run {
            guard let vm = viewModel else {
                throw CameraDuoMCPError.actionBlocked("Camera controller unavailable")
            }
            var cal = vm.calibration
            if let scale = patch["ultraWideCropScale"]?.doubleValue {
                cal.ultraWideCropScale = scale
            }
            if let vertical = patch["verticalRectificationOffset"]?.doubleValue {
                cal.verticalRectificationOffset = vertical
            }
            if let roll = patch["rollCorrectionDegrees"]?.doubleValue {
                cal.rollCorrectionDegrees = roll
            }
            if let conv = patch["convergenceShiftNormalized"]?.doubleValue {
                cal.convergenceShiftNormalized = conv
            }
            vm.calibration = cal
            return cal
        }
    }

    func startRecording() async throws -> MCPAppStateSnapshot {
        try await MainActor.run {
            guard let vm = viewModel else {
                throw CameraDuoMCPError.actionBlocked("Camera controller unavailable")
            }
            guard vm.sessionController.canStartRecording else {
                let reason = vm.sessionController.warnings.first?.message ?? "Guardrail blocked recording start."
                throw CameraDuoMCPError.actionBlocked(reason)
            }
            vm.startRecording()
            return vm.makeMCPAppStateSnapshot()
        }
    }

    func stopRecording() async throws -> MCPAppStateSnapshot {
        try await MainActor.run {
            guard let vm = viewModel else {
                throw CameraDuoMCPError.actionBlocked("Camera controller unavailable")
            }
            vm.stopRecording()
            return vm.makeMCPAppStateSnapshot()
        }
    }

    func exportClip3D(clipId: String, format: StereoExportFormat, swapEyes: Bool) async throws -> String {
        try await MainActor.run {
            guard let vm = viewModel else {
                throw CameraDuoMCPError.actionBlocked("Camera controller unavailable")
            }
            guard let clip = vm.recordedClips.first(where: { $0.id.uuidString == clipId || $0.filename == clipId }) else {
                throw CameraDuoMCPError.clipNotFound(clipId)
            }
            vm.exportClip(clip, format: format, swapEyes: swapEyes)
            return clip.url
                .deletingPathExtension()
                .appendingPathExtension("\(format.rawValue).\(format.fileExtension)")
                .lastPathComponent
        }
    }

    func getDockKitState() async -> DockKitGimbalState {
        await MainActor.run {
            viewModel?.dockKitState ?? DockKitGimbalState()
        }
    }

    func configureDockKit(_ patch: [String: MCPJSONValue]) async throws -> DockKitGimbalState {
        guard let vm = viewModel else {
            throw CameraDuoMCPError.actionBlocked("Camera controller unavailable")
        }
        if let raw = patch["trackingMode"]?.stringValue, let mode = DockKitTrackingMode(rawValue: raw) {
            await vm.dockKitController.setTrackingMode(mode)
        }
        if let raw = patch["framingPosition"]?.stringValue, let pos = DockKitFramingPosition(rawValue: raw) {
            await vm.dockKitController.setFramingPosition(pos)
        }
        if let safe = patch["stereoSafeSpeedLimitEnabled"]?.boolValue {
            await MainActor.run { vm.dockKitController.applyStereoSafeLimits(enabled: safe) }
        }
        return await MainActor.run { vm.dockKitState }
    }

    func controlDockKitGimbal(action: String, arguments: [String: MCPJSONValue]) async throws -> DockKitGimbalState {
        guard let vm = viewModel else {
            throw CameraDuoMCPError.actionBlocked("Camera controller unavailable")
        }
        switch action {
        case "recenter":
            await MainActor.run { vm.yieldAutoFollowForManualGimbalControl() }
            await vm.dockKitController.recenter()
        case "pan_left":
            await MainActor.run { vm.nudgeDockKitGimbal(yawSpeed: -0.55, pitchSpeed: 0) }
        case "pan_right":
            await MainActor.run { vm.nudgeDockKitGimbal(yawSpeed: 0.55, pitchSpeed: 0) }
        case "tilt_up":
            await MainActor.run { vm.nudgeDockKitGimbal(yawSpeed: 0, pitchSpeed: 0.45) }
        case "tilt_down":
            await MainActor.run { vm.nudgeDockKitGimbal(yawSpeed: 0, pitchSpeed: -0.45) }
        case "animate":
            let raw = arguments["animation"]?.stringValue ?? DockKitAnimationPreset.wakeup.rawValue
            guard let preset = DockKitAnimationPreset(rawValue: raw) else {
                throw CameraDuoMCPError.invalidParameter("Unknown DockKit animation: \(raw)")
            }
            await vm.dockKitController.animate(preset)
        case "velocity":
            let yaw = arguments["yawSpeedRadPerSec"]?.doubleValue ?? 0
            let pitch = arguments["pitchSpeedRadPerSec"]?.doubleValue ?? 0
            await MainActor.run {
                vm.yieldAutoFollowForManualGimbalControl()
            }
            await vm.dockKitController.setVelocity(
                yaw: yaw,
                pitch: pitch,
                isManualRemoteControl: true
            )
        default:
            throw CameraDuoMCPError.invalidParameter("Unsupported DockKit gimbal action: \(action)")
        }
        return await MainActor.run { vm.dockKitState }
    }

    func setZoomFactor(_ zoom: Double) async throws -> MCPAppStateSnapshot {
        try await MainActor.run {
            guard let vm = viewModel else {
                throw CameraDuoMCPError.actionBlocked("Camera controller unavailable")
            }
            vm.setZoomFactor(zoom)
            return vm.makeMCPAppStateSnapshot()
        }
    }

    func getCinemaControls() async -> CinemaProControlsState {
        await MainActor.run {
            viewModel?.cinemaControls ?? CinemaProControlsState()
        }
    }

    func setCinemaControls(_ patch: [String: MCPJSONValue]) async throws -> CinemaProControlsState {
        try await MainActor.run {
            guard let vm = viewModel else {
                throw CameraDuoMCPError.actionBlocked("Camera controller unavailable")
            }
            if patch["reset"]?.boolValue == true {
                vm.resetCinemaControls()
                return vm.cinemaControls
            }
            if let shutterRaw = patch["shutterAngle"]?.stringValue,
               let shutter = CinemaShutterAngle(rawValue: shutterRaw) {
                vm.cinemaControls.shutterAngle = shutter
            }
            if let iso = patch["manualISO"]?.doubleValue {
                vm.setCinemaManualISO(iso)
            }
            if let wb = patch["whiteBalanceKelvin"]?.doubleValue {
                vm.setCinemaWhiteBalanceKelvin(wb)
            }
            if let colorRaw = patch["colorSpace"]?.stringValue,
               let cs = CinemaColorSpace(rawValue: colorRaw) {
                vm.cinemaControls.colorSpace = cs
                vm.routeBEngine.preferAppleLog = (cs == .appleLog)
            }
            if let guideRaw = patch["frameGuide"]?.stringValue,
               let guide = CinemaFrameGuide(rawValue: guideRaw) {
                vm.cinemaControls.frameGuide = guide
            }
            if let hud = patch["showCinemaHUD"]?.boolValue {
                vm.cinemaControls.showCinemaHUD = hud
            }
            vm.syncHardwareOpticalControls()
            return vm.cinemaControls
        }
    }

    @MainActor
    private func mapTrackerStateToPreviewSpace(_ vm: SpatialCameraViewModel) -> SubjectTrackerState {
        var copy = vm.subjectTracker
        guard !vm.isFakeCameraActive else { return copy }
        let vpAspect = vm.lastViewportSize.height > 1
            ? Double(vm.lastViewportSize.width / vm.lastViewportSize.height)
            : (9.0 / 19.5)
        let rot = Double(vm.previewVideoRotationAngle)
        let orient = vm.sessionController.orientation
        func mapSubject(_ s: DetectedSubject) -> DetectedSubject {
            let mapped = WatchPreviewCoordinateMapper.viewfinderRectToPreviewRect(
                s.boundingBox,
                previewRotationAngle: rot,
                viewportAspect: vpAspect,
                outputOrientation: orient
            )
            return DetectedSubject(
                id: s.id,
                category: s.category,
                regionKind: s.regionKind,
                boundingBox: mapped,
                confidence: s.confidence,
                label: s.label
            )
        }
        copy.detectedSubjects = copy.detectedSubjects.map(mapSubject)
        copy.activeTarget = copy.activeTarget.map(mapSubject)
        return copy
    }

    func getSubjectTrackerState() async -> SubjectTrackerState {
        await MainActor.run {
            guard let vm = viewModel else { return SubjectTrackerState() }
            return mapTrackerStateToPreviewSpace(vm)
        }
    }

    func configureSubjectTracker(_ patch: [String: MCPJSONValue]) async throws -> SubjectTrackerState {
        try await MainActor.run {
            guard let vm = viewModel else {
                throw CameraDuoMCPError.actionBlocked("Camera controller unavailable")
            }
            if case .array(let arr)? = patch["categories"] {
                let parsed = Set(arr.compactMap { $0.stringValue.flatMap(TrackableSubjectCategory.init(rawValue:)) })
                if !parsed.isEmpty {
                    vm.subjectTracker.enabledCategories = parsed
                }
            }
            if let enabled = patch["isEnabled"]?.boolValue ?? patch["enabled"]?.boolValue {
                vm.subjectTracker.isEnabled = enabled
                vm.syncIdlePowerSavingState()
                if !enabled {
                    vm.visionDetector.clearTrackedObject()
                    vm.subjectTracker.detectedSubjects = []
                    vm.subjectTracker.activeTarget = nil
                    vm.subjectTracker.isUserPinned = false
                    vm.subjectTracker.lastFollowCommand = nil
                } else if vm.isFakeCameraActive {
                    vm.ingestSubjectDetections(vm.fakeCameraEngine.latestSyntheticDetections())
                }
            }
            if let autoFollow = patch["autoFollowDockKit"]?.boolValue {
                vm.subjectTracker.autoFollowDockKit = autoFollow
            }
            if let autoZoom = patch["autoZoomEnabled"]?.boolValue {
                vm.subjectTracker.autoZoomEnabled = autoZoom
            }
            if patch["clearPin"]?.boolValue == true {
                vm.clearPinnedTrackingTarget()
            }
            if let px = patch["pinX"]?.doubleValue ?? patch["lockPointX"]?.doubleValue,
               let py = patch["pinY"]?.doubleValue ?? patch["lockPointY"]?.doubleValue {
                let vfPoint: NormalizedPoint
                if vm.isFakeCameraActive {
                    vfPoint = NormalizedPoint(x: px, y: py)
                } else {
                    let vpAspect = vm.lastViewportSize.height > 1
                        ? Double(vm.lastViewportSize.width / vm.lastViewportSize.height)
                        : (9.0 / 19.5)
                    vfPoint = WatchPreviewCoordinateMapper.previewPointToViewfinderPoint(
                        NormalizedPoint(x: px, y: py),
                        outputOrientation: vm.sessionController.orientation,
                        previewRotationAngle: Double(vm.previewVideoRotationAngle),
                        viewportAspect: vpAspect
                    )
                }
                _ = vm.quickDoubleTapPinTarget(at: vfPoint)
            }
            return mapTrackerStateToPreviewSpace(vm)
        }
    }

    func captureStillPhoto() async throws -> String {
        try await MainActor.run {
            guard let vm = viewModel else {
                throw CameraDuoMCPError.actionBlocked("Camera controller unavailable")
            }
            vm.captureSpatialPhoto()
            return vm.latestCapturedMedia?.url.lastPathComponent ?? "photo_capture_triggered"
        }
    }

    func togglePauseRecording() async throws -> MCPAppStateSnapshot {
        try await MainActor.run {
            guard let vm = viewModel else {
                throw CameraDuoMCPError.actionBlocked("Camera controller unavailable")
            }
            vm.togglePauseRecording()
            return vm.makeMCPAppStateSnapshot()
        }
    }

    func latestPreviewJPEG() async -> Data? {
        await MainActor.run {
            viewModel?.latestPreviewJPEG()
        }
    }

    func isWriteAccessUnlocked() async -> Bool {
        await MainActor.run {
            viewModel?.isMCPWriteUnlocked ?? false
        }
    }

    func requestWriteUnlock(reason: String, durationSeconds: TimeInterval) async -> MCPWriteUnlockResult {
        await requestWriteUnlock(client: "AI Client", reason: reason, durationSeconds: durationSeconds)
    }

    func requestWriteUnlock(client: String, reason: String, durationSeconds: TimeInterval) async -> MCPWriteUnlockResult {
        guard let vm = viewModel else {
            return MCPWriteUnlockResult(unlocked: false, expiresInSeconds: 0, method: "unavailable", message: "App unavailable")
        }
        return await vm.requestMCPWriteUnlock(client: client, reason: reason, durationSeconds: durationSeconds)
    }
}
