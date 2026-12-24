import Foundation

/// Identifies the physical hardware source of a camera shutter button event.
public enum HardwareShutterSource: String, Codable, Sendable, Equatable {
    /// Primary hardware capture button (iPhone Volume Up, Bluetooth HID primary shutter, AirPods stem, Camera Control).
    case systemPrimary
    /// Secondary hardware capture button (iPhone Volume Down, Bluetooth HID secondary shutter).
    case systemSecondary
    /// Backwards-compatible alias for generic system capture events.
    public static let systemCaptureEvent: HardwareShutterSource = .systemPrimary
    /// Motorized gimbal physical shutter button (`DockAccessory.AccessoryEvent.cameraShutter`).
    case dockKitGimbal
}

/// Phase reported by a hardware shutter button event.
public enum HardwareShutterPhase: String, Codable, Sendable, Equatable {
    case began
    case ended
    case cancelled
    /// Instant pulse-only hardware button (no separate key-down/key-up release).
    case instantPulse
    /// Alternating edge-only button (e.g. Apple DockKit `AccessoryEvent.cameraShutter` on Insta360 Flow 3 Pro,
    /// which emits one `.cameraShutter` event on physical key-down and a second `.cameraShutter` on key-up
    /// without a `pressed: Bool` payload). Decoded deterministically into `.began` / `.ended` pairs.
    case edgeToggle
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
    /// Gimbal remotes paired over BOTH Apple DockKit and Bluetooth HID often echo a single physical
    /// shutter press across both transports 150–450ms apart; deduplicate cross-source echoes cleanly!
    public static let crossSourceDedupeSeconds: TimeInterval = 0.55
    /// Sub-80ms same-source repeat `.began` pulses are mechanical switch bounce or BLE multi-packet bursts.
    public static let sameSourceBounceSeconds: TimeInterval = 0.08
    /// Sub-15ms edge-toggle release chatter guard (real human thumb taps are >= 40ms, e.g. 87ms on Flow 3 Pro).
    public static let edgeToggleMinHoldSeconds: TimeInterval = 0.015
    /// Cooldown after a double-click photo so a 3rd trailing gimbal/BLE packet NEVER triggers a phantom pause!
    public static let postDoubleClickCooldownSeconds: TimeInterval = 0.55
    /// Auto-expires any stuck hold state if Bluetooth drops a key-up (`.ended`) packet, while comfortably
    /// covering long-press stops (1.0s–3.5s) so releasing after stop NEVER starts a new recording.
    public static let maxHoldDurationSeconds: TimeInterval = 4.0
    public static let photoDebounceSeconds: TimeInterval = 0.25
    public static let keyRepeatHoldThresholdSeconds: TimeInterval = 0.90
    public static let keyRepeatMaxGapSeconds: TimeInterval = 0.28
    public static let keyRepeatMinPulseCount: Int = 5

    private var isButtonHeld: Bool = false
    private var buttonHeldSince: TimeInterval = -10
    private var activeHoldSource: HardwareShutterSource?
    private var startedRecordingOnCurrentHold: Bool = false
    private var longPressFiredOnCurrentHold: Bool = false
    private var consumedByDoubleClickOnCurrentHold: Bool = false

    private var suppressPostStartUntil: TimeInterval = 0
    private var suppressPostDoubleClickUntil: TimeInterval = 0
    private var lastPhotoTriggerAt: TimeInterval = -10
    private var lastPressAt: TimeInterval = -10
    private var lastPressSource: HardwareShutterSource?

    private var activeLongPressToken: UInt64?
    private var pendingSingleClickToken: UInt64?
    private var pendingSingleClickSource: HardwareShutterSource?
    private var nextToken: UInt64 = 1

    // Fallback streak tracker for older Bluetooth HID remotes that emit rapid press+release bursts while held
    private var rapidStreakStartAt: TimeInterval?
    private var rapidStreakLastAt: TimeInterval = -10
    private var rapidStreakCount: Int = 0

    public init() {}

    /// Resets transient press/timer state completely (e.g. when a gimbal undocks or capture resets).
    public mutating func reset() {
        isButtonHeld = false
        buttonHeldSince = -10
        activeHoldSource = nil
        startedRecordingOnCurrentHold = false
        longPressFiredOnCurrentHold = false
        consumedByDoubleClickOnCurrentHold = false
        activeLongPressToken = nil
        pendingSingleClickToken = nil
        pendingSingleClickSource = nil
        rapidStreakStartAt = nil
        rapidStreakCount = 0
    }

    /// Called when recording stops (via 1s long-press OR on-screen shutter):
    /// Cancels pending session timers while preserving an active physical button hold (marking it already consumed)
    /// so lifting a finger AFTER a 1s long-press stop NEVER triggers a new recording!
    public mutating func onRecordingStopped() {
        activeLongPressToken = nil
        pendingSingleClickToken = nil
        pendingSingleClickSource = nil
        rapidStreakStartAt = nil
        rapidStreakCount = 0
        if isButtonHeld {
            longPressFiredOnCurrentHold = true
        }
    }

    private mutating func expireStaleHoldIfNeeded(at now: TimeInterval) {
        if isButtonHeld && (now - buttonHeldSince) > Self.maxHoldDurationSeconds {
            isButtonHeld = false
            activeHoldSource = nil
            startedRecordingOnCurrentHold = false
            longPressFiredOnCurrentHold = false
            consumedByDoubleClickOnCurrentHold = false
            activeLongPressToken = nil
        }
    }

    public mutating func handleEvent(
        source: HardwareShutterSource,
        phase: HardwareShutterPhase,
        at now: TimeInterval,
        context: HardwareShutterContext
    ) -> [HardwareShutterEffect] {
        expireStaleHoldIfNeeded(at: now)
        switch phase {
        case .began:
            return handlePressBegan(source: source, at: now, context: context, isInstantPulse: false).effects
        case .ended:
            return handlePressEnded(source: source, at: now, context: context)
        case .cancelled:
            return handlePressCancelled()
        case .instantPulse:
            let began = handlePressBegan(source: source, at: now, context: context, isInstantPulse: true)
            var effects = began.effects
            if began.accepted && isButtonHeld && activeHoldSource == source {
                effects.append(contentsOf: handlePressEnded(source: source, at: now, context: context))
            }
            return effects
        case .edgeToggle:
            // Paired key-down / key-up hardware event with no `pressed` flag (Apple DockKit `.cameraShutter`):
            // - While held by this source -> decode as key-up (`.ended`) as long as hold >= 15ms (ignores micro-chatter)
            // - Otherwise -> decode as key-down (`.began`)
            if isButtonHeld && activeHoldSource == source {
                guard (now - buttonHeldSince) >= Self.edgeToggleMinHoldSeconds else { return [] }
                return handlePressEnded(source: source, at: now, context: context)
            } else {
                return handlePressBegan(source: source, at: now, context: context, isInstantPulse: false).effects
            }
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
        expireStaleHoldIfNeeded(at: now)
        guard pendingSingleClickToken == token else { return [] }
        pendingSingleClickToken = nil
        pendingSingleClickSource = nil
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
    ) -> (accepted: Bool, effects: [HardwareShutterEffect]) {
        // 1. Cross-source dual-transport echo deduplication (e.g. Flow 3 Pro firing BOTH DockKit `.cameraShutter`
        //    AND Bluetooth HID VolumeUp/VolumeDown within 0.55s for a single physical press).
        //    Cleanly drop cross-source echoes WITHOUT mutating `isButtonHeld` so a dropped BLE `.ended`
        //    can NEVER freeze subsequent clicks!
        if let prevSource = lastPressSource,
           prevSource != source,
           (now - lastPressAt) <= Self.crossSourceDedupeSeconds {
            return (false, [])
        }
        // 2. Mechanical switch micro-bounce / BLE multi-packet burst filter (< 0.12s)
        if lastPressSource == source && (now - lastPressAt) < Self.sameSourceBounceSeconds {
            return (false, [])
        }
        lastPressAt = now
        lastPressSource = source

        // 3. Countdown active -> cancel countdown immediately; keep hold marked consumed so key-up never restarts!
        if context.isCountdownActive {
            activeLongPressToken = nil
            pendingSingleClickToken = nil
            pendingSingleClickSource = nil
            rapidStreakStartAt = nil
            rapidStreakCount = 0
            isButtonHeld = !isInstantPulse
            buttonHeldSince = isInstantPulse ? -10 : now
            activeHoldSource = isInstantPulse ? nil : source
            startedRecordingOnCurrentHold = !isInstantPulse
            longPressFiredOnCurrentHold = false
            consumedByDoubleClickOnCurrentHold = false
            return (true, [.cancelLongPressCheck, .cancelSingleClickCommit, .cancelCountdown])
        }

        // 4. Photo mode (idle) -> instant photo capture with debounce; preserve hold state so key-up never double-shoots!
        if context.mediaKind == .spatialPhoto && !context.isRecordingOrPaused {
            isButtonHeld = !isInstantPulse
            buttonHeldSince = isInstantPulse ? -10 : now
            activeHoldSource = isInstantPulse ? nil : source
            startedRecordingOnCurrentHold = !isInstantPulse
            longPressFiredOnCurrentHold = false
            consumedByDoubleClickOnCurrentHold = false
            guard (now - lastPhotoTriggerAt) >= Self.photoDebounceSeconds else { return (false, []) }
            lastPhotoTriggerAt = now
            return (true, [.capturePhotoOrCountdown])
        }

        // 5. Video mode — Idle -> start recording immediately & arm post-start bounce shield!
        if !context.isRecordingOrPaused {
            isButtonHeld = !isInstantPulse
            buttonHeldSince = isInstantPulse ? -10 : now
            activeHoldSource = isInstantPulse ? nil : source
            startedRecordingOnCurrentHold = !isInstantPulse
            longPressFiredOnCurrentHold = false
            consumedByDoubleClickOnCurrentHold = false
            suppressPostStartUntil = now + Self.postStartBounceShieldSeconds
            rapidStreakStartAt = nil
            rapidStreakCount = 0
            return (true, [.cancelLongPressCheck, .cancelSingleClickCommit, .startVideoOrCountdown])
        }

        // 6. Video mode — Recording or Paused
        // Guard against immediate Bluetooth release/repeat pulses right after starting recording,
        // while preserving hold parity so any matching key-up arriving after `suppressPostStartUntil` is swallowed!
        if now < suppressPostStartUntil {
            if !isInstantPulse {
                isButtonHeld = true
                buttonHeldSince = now
                activeHoldSource = source
                startedRecordingOnCurrentHold = true
                longPressFiredOnCurrentHold = false
                consumedByDoubleClickOnCurrentHold = false
            }
            return (false, [])
        }

        // Track rapid key-repeat bursts for older Bluetooth remotes that pulse instead of holding `.began`
        if let streakStart = rapidStreakStartAt, (now - rapidStreakLastAt) <= Self.keyRepeatMaxGapSeconds {
            rapidStreakCount += 1
            rapidStreakLastAt = now
            if rapidStreakCount >= Self.keyRepeatMinPulseCount,
               (now - streakStart) >= Self.keyRepeatHoldThresholdSeconds {
                reset()
                return (true, [.cancelLongPressCheck, .cancelSingleClickCommit, .stopAndSaveRecording])
            }
        } else {
            rapidStreakStartAt = now
            rapidStreakLastAt = now
            rapidStreakCount = 1
        }

        isButtonHeld = true
        buttonHeldSince = now
        activeHoldSource = source
        startedRecordingOnCurrentHold = false
        longPressFiredOnCurrentHold = false
        consumedByDoubleClickOnCurrentHold = false

        var effects: [HardwareShutterEffect] = []

        // If a prior single-click from the SAME hardware source is waiting in the 0.46s double-click window -> DOUBLE CLICK!
        // Cancel pending pause/resume and capture an in-recording photo WITHOUT pausing!
        if pendingSingleClickToken != nil && pendingSingleClickSource == source {
            pendingSingleClickToken = nil
            pendingSingleClickSource = nil
            consumedByDoubleClickOnCurrentHold = true
            suppressPostDoubleClickUntil = now + Self.postDoubleClickCooldownSeconds
            effects.append(.cancelSingleClickCommit)
            // Always snap photo on double-click (even when BLE latency puts gap > 0.28s),
            // while avoiding repeated photo spam on 3rd+ pulses of a key-repeating hold!
            if rapidStreakCount <= 2 {
                effects.append(.captureStillWhileRecording)
            }
        }

        // Arm 1.0s long-press timer for true holdable buttons (Volume Up/Down, BT remotes, DockKit edge-toggle)
        if !isInstantPulse && !consumedByDoubleClickOnCurrentHold {
            let token = allocateToken()
            activeLongPressToken = token
            effects.append(.scheduleLongPressCheck(delaySeconds: Self.longPressDurationSeconds, token: token))
        }

        return (true, effects)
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
        buttonHeldSince = -10
        activeHoldSource = nil
        startedRecordingOnCurrentHold = false
        longPressFiredOnCurrentHold = false
        consumedByDoubleClickOnCurrentHold = false

        var effects: [HardwareShutterEffect] = []
        if activeLongPressToken != nil {
            activeLongPressToken = nil
            effects.append(.cancelLongPressCheck)
        }

        // Ignore release if this press started recording, already fired 1s long-press stop, fired double-click photo,
        // OR arrived inside the 0.55s post-double-click cooldown (so a 3rd trailing packet never schedules a phantom Pause!).
        guard !wasStartHold, !wasLongPress, !wasDoubleClick, now >= suppressPostDoubleClickUntil else {
            return effects
        }
        guard context.isRecordingOrPaused else {
            return effects
        }

        // Schedule 0.46s single-click commit (Pause if recording, Resume if paused); cancelled if 2nd click arrives!
        let token = allocateToken()
        pendingSingleClickToken = token
        pendingSingleClickSource = source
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
