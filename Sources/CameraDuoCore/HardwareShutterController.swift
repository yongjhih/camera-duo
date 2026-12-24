import Foundation

/// Identifies the physical hardware source of a camera shutter button event.
public enum HardwareShutterSource: String, Codable, Sendable, Equatable {
    /// iPhone Volume Up/Down, Bluetooth HID shutter remote, AirPods stem click, or Camera Control (`AVCaptureEventInteraction`).
    case systemCaptureEvent
    /// Motorized gimbal physical shutter button (`DockAccessory.AccessoryEvent.cameraShutter`).
    case dockKitGimbal
}

/// Phase reported by a hardware shutter button event.
public enum HardwareShutterPhase: String, Codable, Sendable, Equatable {
    case began
    case ended
    case cancelled
    /// Instant pulse-only hardware button (no separate key-down/key-up release, e.g. DockKit `.cameraShutter`).
    case instantPulse
}

/// Snapshot of camera capture state needed by `HardwareShutterStateMachine`.
public struct HardwareShutterContext: Equatable, Sendable {
    public let mediaKind: CaptureMediaKind
    public let isRecording: Bool
    public let isPaused: Bool
    public let isCountdownActive: Bool

    public var isRecordingOrPaused: Bool { isRecording || isPaused }

    public init(
        mediaKind: CaptureMediaKind,
        isRecording: Bool,
        isPaused: Bool,
        isCountdownActive: Bool = false
    ) {
        self.mediaKind = mediaKind
        self.isRecording = isRecording
        self.isPaused = isPaused
        self.isCountdownActive = isCountdownActive
    }
}

/// Deterministic actions emitted by `HardwareShutterStateMachine` for the host app to execute.
public enum HardwareShutterEffect: Equatable, Sendable {
    case startVideoOrCountdown
    case capturePhotoOrCountdown
    case cancelCountdown
    case pauseRecording
    case resumeRecording
    case captureStillWhileRecording
    case stopAndSaveRecording
    case scheduleLongPressCheck(delaySeconds: TimeInterval, token: UInt64)
    case scheduleSingleClickCommit(delaySeconds: TimeInterval, token: UInt64)
    case cancelLongPressCheck
    case cancelSingleClickCommit
}

/// Pure-Swift, deterministic state machine governing Bluetooth shutter remotes, iPhone Volume buttons,
/// AirPods stem clicks, and DockKit gimbal shutter buttons:
///
/// - **Video Mode — Idle**: Single press starts recording immediately with a `0.65s` post-start bounce shield
///   so Bluetooth key-release / repeat pulses NEVER prematurely stop a clip after ~1s!
/// - **Video Mode — Recording**:
///   - **Single click**: Pauses recording (committed after a `0.36s` double-click check).
///   - **Double click (within `0.36s`)**: Captures an in-recording photo **without pausing or stopping** the video!
///   - **Long press (`>= 1.0s` hold, or continuous Bluetooth key-repeat `>= 0.90s`)**: Stops & saves the video!
/// - **Video Mode — Paused**:
///   - **Single click**: Resumes recording.
///   - **Double click**: Captures a still photo while remaining paused.
///   - **Long press (`>= 1.0s`)**: Stops & saves the video!
/// - **Photo Mode — Idle**: Instant single-press photo capture with `0.25s` bounce protection.
/// - **Cross-Source Dedupe**: Simultaneous DockKit + Bluetooth HID shutter triggers within `0.15s` are merged cleanly.
public struct HardwareShutterStateMachine: Sendable {
    public static let longPressDurationSeconds: TimeInterval = 1.0
    public static let doubleClickWindowSeconds: TimeInterval = 0.46
    public static let postStartBounceShieldSeconds: TimeInterval = 0.65
    public static let crossSourceDedupeSeconds: TimeInterval = 0.15
    public static let sameSourceBounceSeconds: TimeInterval = 0.06
    public static let photoDebounceSeconds: TimeInterval = 0.25
    public static let keyRepeatHoldThresholdSeconds: TimeInterval = 0.90
    public static let keyRepeatMaxGapSeconds: TimeInterval = 0.28
    public static let keyRepeatMinPulseCount: Int = 5

    private var isButtonHeld: Bool = false
    private var activeHoldSource: HardwareShutterSource?
    private var startedRecordingOnCurrentHold: Bool = false
    private var longPressFiredOnCurrentHold: Bool = false
    private var consumedByDoubleClickOnCurrentHold: Bool = false

    private var suppressPostStartUntil: TimeInterval = 0
    private var lastPhotoTriggerAt: TimeInterval = -10
    private var lastPressAt: TimeInterval = -10
    private var lastPressSource: HardwareShutterSource?

    private var activeLongPressToken: UInt64?
    private var pendingSingleClickToken: UInt64?
    private var nextToken: UInt64 = 1

    // Fallback streak tracker for older Bluetooth HID remotes that emit rapid press+release bursts while held
    private var rapidStreakStartAt: TimeInterval?
    private var rapidStreakLastAt: TimeInterval = -10
    private var rapidStreakCount: Int = 0

    public init() {}

    /// Resets transient press/timer state (e.g. when recording stops via on-screen shutter).
    public mutating func reset() {
        isButtonHeld = false
        activeHoldSource = nil
        startedRecordingOnCurrentHold = false
        longPressFiredOnCurrentHold = false
        consumedByDoubleClickOnCurrentHold = false
        activeLongPressToken = nil
        pendingSingleClickToken = nil
        rapidStreakStartAt = nil
        rapidStreakCount = 0
    }

    public mutating func handleEvent(
        source: HardwareShutterSource,
        phase: HardwareShutterPhase,
        at now: TimeInterval,
        context: HardwareShutterContext
    ) -> [HardwareShutterEffect] {
        switch phase {
        case .began:
            return handlePressBegan(source: source, at: now, context: context, isInstantPulse: false)
        case .ended:
            return handlePressEnded(source: source, at: now, context: context)
        case .cancelled:
            return handlePressCancelled()
        case .instantPulse:
            var effects = handlePressBegan(source: source, at: now, context: context, isInstantPulse: true)
            if isButtonHeld {
                effects.append(contentsOf: handlePressEnded(source: source, at: now, context: context))
            }
            return effects
        }
    }

    /// Invoked when the scheduled `1.0s` hold timer fires while the hardware button is still held down.
    public mutating func handleLongPressTimeout(
        token: UInt64,
        at now: TimeInterval,
        context: HardwareShutterContext
    ) -> [HardwareShutterEffect] {
        guard activeLongPressToken == token,
              isButtonHeld,
              !startedRecordingOnCurrentHold,
              !longPressFiredOnCurrentHold else {
            return []
        }
        activeLongPressToken = nil
        longPressFiredOnCurrentHold = true
        var effects: [HardwareShutterEffect] = []
        if pendingSingleClickToken != nil {
            pendingSingleClickToken = nil
            effects.append(.cancelSingleClickCommit)
        }
        rapidStreakStartAt = nil
        rapidStreakCount = 0
        if context.isRecordingOrPaused {
            effects.append(.stopAndSaveRecording)
        }
        return effects
    }

    /// Invoked when the `0.36s` double-click disambiguation window elapses with no second press.
    public mutating func handleSingleClickTimeout(
        token: UInt64,
        at now: TimeInterval,
        context: HardwareShutterContext
    ) -> [HardwareShutterEffect] {
        guard pendingSingleClickToken == token else { return [] }
        pendingSingleClickToken = nil
        guard !isButtonHeld else { return [] }
        if context.isRecording {
            return [.pauseRecording]
        } else if context.isPaused {
            return [.resumeRecording]
        }
        return []
    }

    // MARK: - Private Transitions

    private mutating func handlePressBegan(
        source: HardwareShutterSource,
        at now: TimeInterval,
        context: HardwareShutterContext,
        isInstantPulse: Bool
    ) -> [HardwareShutterEffect] {
        // 1. Cross-source simultaneous trigger deduplication (e.g. Flow 3 Pro firing DockKit + BT Volume together)
        if let prevSource = lastPressSource,
           prevSource != source,
           (now - lastPressAt) <= Self.crossSourceDedupeSeconds {
            return []
        }
        // 2. Mechanical switch micro-bounce filter
        if lastPressSource == source && (now - lastPressAt) < Self.sameSourceBounceSeconds {
            return []
        }
        lastPressAt = now
        lastPressSource = source

        // 3. Countdown active -> cancel countdown immediately
        if context.isCountdownActive {
            reset()
            return [.cancelLongPressCheck, .cancelSingleClickCommit, .cancelCountdown]
        }

        // 4. Photo mode (idle) -> instant photo capture with debounce
        if context.mediaKind == .spatialPhoto && !context.isRecordingOrPaused {
            guard (now - lastPhotoTriggerAt) >= Self.photoDebounceSeconds else { return [] }
            lastPhotoTriggerAt = now
            return [.capturePhotoOrCountdown]
        }

        // 5. Video mode — Idle -> start recording immediately & arm post-start bounce shield!
        if !context.isRecordingOrPaused {
            isButtonHeld = !isInstantPulse
            activeHoldSource = isInstantPulse ? nil : source
            startedRecordingOnCurrentHold = !isInstantPulse
            longPressFiredOnCurrentHold = false
            consumedByDoubleClickOnCurrentHold = false
            suppressPostStartUntil = now + Self.postStartBounceShieldSeconds
            rapidStreakStartAt = nil
            rapidStreakCount = 0
            return [.cancelLongPressCheck, .cancelSingleClickCommit, .startVideoOrCountdown]
        }

        // 6. Video mode — Recording or Paused
        // Guard against immediate Bluetooth release/repeat pulses right after starting recording!
        if now < suppressPostStartUntil {
            return []
        }

        // Track rapid key-repeat bursts for older Bluetooth remotes that pulse instead of holding `.began`
        if let streakStart = rapidStreakStartAt, (now - rapidStreakLastAt) <= Self.keyRepeatMaxGapSeconds {
            rapidStreakCount += 1
            rapidStreakLastAt = now
            if rapidStreakCount >= Self.keyRepeatMinPulseCount,
               (now - streakStart) >= Self.keyRepeatHoldThresholdSeconds {
                reset()
                return [.cancelLongPressCheck, .cancelSingleClickCommit, .stopAndSaveRecording]
            }
        } else {
            rapidStreakStartAt = now
            rapidStreakLastAt = now
            rapidStreakCount = 1
        }

        isButtonHeld = true
        activeHoldSource = source
        startedRecordingOnCurrentHold = false
        longPressFiredOnCurrentHold = false
        consumedByDoubleClickOnCurrentHold = false

        var effects: [HardwareShutterEffect] = []

        // If a prior single-click is waiting in the 0.46s double-click window -> DOUBLE CLICK!
        // Cancel pending pause/resume and capture an in-recording photo WITHOUT pausing!
        if pendingSingleClickToken != nil {
            pendingSingleClickToken = nil
            consumedByDoubleClickOnCurrentHold = true
            effects.append(.cancelSingleClickCommit)
            // Always snap photo on double-click (even when BLE latency puts gap > 0.28s),
            // while avoiding repeated photo spam on 3rd+ pulses of a key-repeating hold!
            if rapidStreakCount <= 2 {
                effects.append(.captureStillWhileRecording)
            }
        }

        // Arm 1.0s long-press timer for true holdable buttons (Volume Up/Down, BT remotes with key-down/up)
        if !isInstantPulse {
            let token = allocateToken()
            activeLongPressToken = token
            effects.append(.scheduleLongPressCheck(delaySeconds: Self.longPressDurationSeconds, token: token))
        }

        return effects
    }

    private mutating func handlePressEnded(
        source: HardwareShutterSource,
        at now: TimeInterval,
        context: HardwareShutterContext
    ) -> [HardwareShutterEffect] {
        guard isButtonHeld else { return [] }
        if let activeSrc = activeHoldSource, activeSrc != source {
            return []
        }

        let wasStartHold = startedRecordingOnCurrentHold
        let wasLongPress = longPressFiredOnCurrentHold
        let wasDoubleClick = consumedByDoubleClickOnCurrentHold

        isButtonHeld = false
        activeHoldSource = nil
        startedRecordingOnCurrentHold = false
        longPressFiredOnCurrentHold = false
        consumedByDoubleClickOnCurrentHold = false

        var effects: [HardwareShutterEffect] = []
        if activeLongPressToken != nil {
            activeLongPressToken = nil
            effects.append(.cancelLongPressCheck)
        }

        // Ignore release if this press started recording, already fired 1s long-press stop, or fired double-click photo
        guard !wasStartHold, !wasLongPress, !wasDoubleClick else {
            return effects
        }
        guard context.isRecordingOrPaused else {
            return effects
        }

        // Schedule 0.36s single-click commit (Pause if recording, Resume if paused); cancelled if 2nd click arrives!
        let token = allocateToken()
        pendingSingleClickToken = token
        effects.append(.scheduleSingleClickCommit(delaySeconds: Self.doubleClickWindowSeconds, token: token))
        return effects
    }

    private mutating func handlePressCancelled() -> [HardwareShutterEffect] {
        let hadLong = activeLongPressToken != nil
        let hadSingle = pendingSingleClickToken != nil
        reset()
        var effects: [HardwareShutterEffect] = []
        if hadLong { effects.append(.cancelLongPressCheck) }
        if hadSingle { effects.append(.cancelSingleClickCommit) }
        return effects
    }

    private mutating func allocateToken() -> UInt64 {
        let current = nextToken
        nextToken &+= 1
        return current
    }
}
