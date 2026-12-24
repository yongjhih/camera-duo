import XCTest
@testable import CameraDuoCore

final class HardwareShutterControllerTests: XCTestCase {
    func testVideoIdleStartIgnoresReleaseAndBluetoothPostStartBounce() {
        var sm = HardwareShutterStateMachine()
        let idleVideo = HardwareShutterContext(mediaKind: .spatialVideo, isRecording: false, isPaused: false)
        let recordingVideo = HardwareShutterContext(mediaKind: .spatialVideo, isRecording: true, isPaused: false)

        // 1. Press Bluetooth shutter while idle -> immediately starts recording
        let startEffects = sm.handleEvent(source: .systemCaptureEvent, phase: .began, at: 10.0, context: idleVideo)
        XCTAssertTrue(startEffects.contains(.startVideoOrCountdown))

        // 2. Release 0.15s later -> MUST NOT pause or stop!
        let releaseEffects = sm.handleEvent(source: .systemCaptureEvent, phase: .ended, at: 10.15, context: recordingVideo)
        XCTAssertTrue(releaseEffects.isEmpty, "Releasing start button must never pause or stop a fresh recording")

        // 3. Bluetooth remote bounce / DockKit duplicate pulse 0.30s after start -> MUST NOT stop at 1s!
        let bounceEffects = sm.handleEvent(source: .systemCaptureEvent, phase: .began, at: 10.30, context: recordingVideo)
        XCTAssertTrue(bounceEffects.isEmpty, "Post-start bounce shield must prevent premature 1s recording stops")
    }

    func testVideoRecordingSingleClickPausesAndNextSingleClickResumes() {
        var sm = HardwareShutterStateMachine()
        let idleVideo = HardwareShutterContext(mediaKind: .spatialVideo, isRecording: false, isPaused: false)
        let recordingVideo = HardwareShutterContext(mediaKind: .spatialVideo, isRecording: true, isPaused: false)
        let pausedVideo = HardwareShutterContext(mediaKind: .spatialVideo, isRecording: false, isPaused: true)

        // Start recording at t = 0
        _ = sm.handleEvent(source: .systemCaptureEvent, phase: .began, at: 0.0, context: idleVideo)
        _ = sm.handleEvent(source: .systemCaptureEvent, phase: .ended, at: 0.1, context: recordingVideo)

        // Click #1 at t = 2.0s while recording -> schedules single-click commit after 0.36s
        _ = sm.handleEvent(source: .systemCaptureEvent, phase: .began, at: 2.0, context: recordingVideo)
        let end1 = sm.handleEvent(source: .systemCaptureEvent, phase: .ended, at: 2.1, context: recordingVideo)
        guard case .scheduleSingleClickCommit(_, let pauseToken)? = end1.first(where: {
            if case .scheduleSingleClickCommit = $0 { return true }; return false
        }) else {
            return XCTFail("Expected scheduleSingleClickCommit after single click")
        }

        // No 2nd click arrives -> timeout fires PAUSE
        let pauseEffects = sm.handleSingleClickTimeout(token: pauseToken, at: 2.46, context: recordingVideo)
        XCTAssertEqual(pauseEffects, [.pauseRecording])

        // Click #2 at t = 5.0s while paused -> timeout fires RESUME
        _ = sm.handleEvent(source: .systemCaptureEvent, phase: .began, at: 5.0, context: pausedVideo)
        let end2 = sm.handleEvent(source: .systemCaptureEvent, phase: .ended, at: 5.1, context: pausedVideo)
        guard case .scheduleSingleClickCommit(_, let resumeToken)? = end2.first(where: {
            if case .scheduleSingleClickCommit = $0 { return true }; return false
        }) else {
            return XCTFail("Expected scheduleSingleClickCommit after paused click")
        }
        let resumeEffects = sm.handleSingleClickTimeout(token: resumeToken, at: 5.46, context: pausedVideo)
        XCTAssertEqual(resumeEffects, [.resumeRecording])
    }

    func testVideoRecordingDoubleClickCapturesPhotoWithoutPausing() {
        var sm = HardwareShutterStateMachine()
        let recordingVideo = HardwareShutterContext(mediaKind: .spatialVideo, isRecording: true, isPaused: false)

        // Click 1 at t = 2.0s -> releases at 2.08s, schedules single-click pause check
        _ = sm.handleEvent(source: .systemCaptureEvent, phase: .began, at: 2.0, context: recordingVideo)
        let end1 = sm.handleEvent(source: .systemCaptureEvent, phase: .ended, at: 2.08, context: recordingVideo)
        guard case .scheduleSingleClickCommit(_, let oldToken)? = end1.first(where: {
            if case .scheduleSingleClickCommit = $0 { return true }; return false
        }) else {
            return XCTFail("Expected pending single-click commit")
        }

        // Click 2 arrives 0.18s later -> cancels pause and immediately captures still photo!
        let click2Began = sm.handleEvent(source: .systemCaptureEvent, phase: .began, at: 2.26, context: recordingVideo)
        XCTAssertTrue(click2Began.contains(.cancelSingleClickCommit))
        XCTAssertTrue(click2Began.contains(.captureStillWhileRecording))
        XCTAssertFalse(click2Began.contains(.pauseRecording))

        // Release of Click 2 must NOT schedule another pause!
        let click2End = sm.handleEvent(source: .systemCaptureEvent, phase: .ended, at: 2.34, context: recordingVideo)
        XCTAssertFalse(click2End.contains {
            if case .scheduleSingleClickCommit = $0 { return true }; return false
        })

        // Stale timer callback for oldToken must be ignored
        XCTAssertTrue(sm.handleSingleClickTimeout(token: oldToken, at: 2.50, context: recordingVideo).isEmpty)

        // Realistic Bluetooth remote double-click with 0.36s BLE latency (> 0.28s, <= 0.46s) MUST STILL capture photo!
        _ = sm.handleEvent(source: .systemCaptureEvent, phase: .began, at: 5.00, context: recordingVideo)
        _ = sm.handleEvent(source: .systemCaptureEvent, phase: .ended, at: 5.06, context: recordingVideo)
        let btClick2 = sm.handleEvent(source: .systemCaptureEvent, phase: .began, at: 5.42, context: recordingVideo)
        XCTAssertTrue(btClick2.contains(.cancelSingleClickCommit))
        XCTAssertTrue(btClick2.contains(.captureStillWhileRecording), "Bluetooth double-click with 0.36s BLE gap must trigger in-recording photo")
    }

    func testVideoLongPressOneSecondStopsAndSavesRecording() {
        var sm = HardwareShutterStateMachine()
        let recordingVideo = HardwareShutterContext(mediaKind: .spatialVideo, isRecording: true, isPaused: false)

        let began = sm.handleEvent(source: .systemCaptureEvent, phase: .began, at: 3.0, context: recordingVideo)
        guard case .scheduleLongPressCheck(let delay, let holdToken)? = began.first(where: {
            if case .scheduleLongPressCheck = $0 { return true }; return false
        }) else {
            return XCTFail("Expected 1.0s long-press schedule")
        }
        XCTAssertEqual(delay, 1.0, accuracy: 0.001)

        // Held for 1.0s -> fires stopAndSaveRecording immediately
        let holdEffects = sm.handleLongPressTimeout(token: holdToken, at: 4.0, context: recordingVideo)
        XCTAssertEqual(holdEffects, [.stopAndSaveRecording])

        // Releasing afterwards does nothing
        let release = sm.handleEvent(source: .systemCaptureEvent, phase: .ended, at: 4.3, context: HardwareShutterContext(mediaKind: .spatialVideo, isRecording: false, isPaused: false))
        XCTAssertTrue(release.isEmpty)
    }

    func testBluetoothKeyRepeatingHoldStopsAndSavesAndCrossSourceDedupeWorks() {
        var sm = HardwareShutterStateMachine()
        let recordingVideo = HardwareShutterContext(mediaKind: .spatialVideo, isRecording: true, isPaused: false)

        // Cross-source delayed echo (Flow 3 Pro firing DockKit at t=5.00 + BT HID echo at t=5.25s!)
        // MUST NEVER trigger a phantom photo or second pause — only the single Pause after 0.46s!
        let dockPress = sm.handleEvent(source: .dockKitGimbal, phase: .instantPulse, at: 5.00, context: recordingVideo)
        guard case .scheduleSingleClickCommit(_, let pauseToken)? = dockPress.first(where: {
            if case .scheduleSingleClickCommit = $0 { return true }; return false
        }) else {
            return XCTFail("Expected single-click pause schedule from DockKit press")
        }
        let delayedBTEchoBegan = sm.handleEvent(source: .systemCaptureEvent, phase: .began, at: 5.25, context: recordingVideo)
        XCTAssertFalse(delayedBTEchoBegan.contains(.captureStillWhileRecording), "Cross-source BT echo must NEVER trigger phantom photo!")
        let delayedBTEchoEnded = sm.handleEvent(source: .systemCaptureEvent, phase: .ended, at: 5.31, context: recordingVideo)
        XCTAssertFalse(delayedBTEchoEnded.contains {
            if case .scheduleSingleClickCommit = $0 { return true }; return false
        }, "Cross-source BT echo release must NOT schedule a second click")
        // Original DockKit single-click commits cleanly to Pause
        XCTAssertEqual(sm.handleSingleClickTimeout(token: pauseToken, at: 5.46, context: recordingVideo), [.pauseRecording])

        // Gimbal sending BOTH Primary (VolumeUp) + Secondary (VolumeDown) on a single physical click
        // MUST NEVER trigger phantom photo + pause!
        var smDual = HardwareShutterStateMachine()
        _ = smDual.handleEvent(source: .systemPrimary, phase: .began, at: 2.00, context: recordingVideo)
        let primaryEnd = smDual.handleEvent(source: .systemPrimary, phase: .ended, at: 2.05, context: recordingVideo)
        guard case .scheduleSingleClickCommit(_, let dualPauseToken)? = primaryEnd.first(where: {
            if case .scheduleSingleClickCommit = $0 { return true }; return false
        }) else {
            return XCTFail("Expected single-click pause schedule from primary press")
        }
        let secEcho = smDual.handleEvent(source: .systemSecondary, phase: .began, at: 2.12, context: recordingVideo)
        XCTAssertFalse(secEcho.contains(.captureStillWhileRecording), "Primary+Secondary gimbal burst must NEVER trigger phantom photo")
        _ = smDual.handleEvent(source: .systemSecondary, phase: .ended, at: 2.16, context: recordingVideo)
        XCTAssertEqual(smDual.handleSingleClickTimeout(token: dualPauseToken, at: 2.55, context: recordingVideo), [.pauseRecording])

        // Sub-80ms same-source BLE double-packet burst must NOT trigger photo OR pause twice!
        var smBurst = HardwareShutterStateMachine()
        _ = smBurst.handleEvent(source: .systemPrimary, phase: .began, at: 8.00, context: recordingVideo)
        _ = smBurst.handleEvent(source: .systemPrimary, phase: .ended, at: 8.03, context: recordingVideo)
        let fastBurst = smBurst.handleEvent(source: .systemPrimary, phase: .began, at: 8.06, context: recordingVideo)
        XCTAssertTrue(fastBurst.isEmpty, "Sub-80ms BLE multi-packet burst must be ignored as bounce")

        // Key-repeating BT remote held for ~1.0s (6 rapid pulses at 0.20s interval) -> stops & saves!
        var sm2 = HardwareShutterStateMachine()
        var stopped = false
        for i in 0..<6 {
            let t = 10.0 + Double(i) * 0.20
            let eff = sm2.handleEvent(source: .systemCaptureEvent, phase: .instantPulse, at: t, context: recordingVideo)
            if eff.contains(.stopAndSaveRecording) {
                stopped = true
            }
        }
        XCTAssertTrue(stopped, "Continuous key-repeating BT remote hold >= 0.90s must stop & save recording")
    }

    func testPhotoModeSinglePressCapturesImmediatelyWithBounceGuard() {
        var sm = HardwareShutterStateMachine()
        let photoIdle = HardwareShutterContext(mediaKind: .spatialPhoto, isRecording: false, isPaused: false)

        XCTAssertEqual(
            sm.handleEvent(source: .systemCaptureEvent, phase: .began, at: 1.0, context: photoIdle),
            [.capturePhotoOrCountdown]
        )
        // Bounce 0.08s later ignored
        XCTAssertTrue(
            sm.handleEvent(source: .systemCaptureEvent, phase: .began, at: 1.08, context: photoIdle).isEmpty
        )
        // Next real press 0.40s later fires
        XCTAssertEqual(
            sm.handleEvent(source: .systemCaptureEvent, phase: .began, at: 1.40, context: photoIdle),
            [.capturePhotoOrCountdown]
        )
    }

    func testDroppedBluetoothReleaseNeverFreezesSubsequentGimbalClicks() {
        var sm = HardwareShutterStateMachine()
        let recordingVideo = HardwareShutterContext(mediaKind: .spatialVideo, isRecording: true, isPaused: false)

        // 1. DockKit single click at t=1.0, followed by BT echo `.began` at t=1.20 whose `.ended` is DROPPED!
        let p1 = sm.handleEvent(source: .dockKitGimbal, phase: .instantPulse, at: 1.00, context: recordingVideo)
        guard case .scheduleSingleClickCommit(_, let tok1)? = p1.first(where: {
            if case .scheduleSingleClickCommit = $0 { return true }; return false
        }) else { return XCTFail("Expected pause schedule") }
        let echoBegan = sm.handleEvent(source: .systemPrimary, phase: .began, at: 1.20, context: recordingVideo)
        XCTAssertTrue(echoBegan.isEmpty, "Cross-source echo must be dropped cleanly without mutating hold state")
        // Timeout still fires cleanly even though BT echo never sent `.ended`!
        XCTAssertEqual(sm.handleSingleClickTimeout(token: tok1, at: 1.46, context: recordingVideo), [.pauseRecording])

        // 2. Direct BT `.began` with dropped `.ended` auto-expires after 4.0s so subsequent clicks still work!
        _ = sm.handleEvent(source: .systemPrimary, phase: .began, at: 5.00, context: recordingVideo)
        // No `.ended` ever arrives; 4.5 seconds later user clicks again -> auto-expires stale hold and works cleanly!
        _ = sm.handleEvent(source: .systemPrimary, phase: .began, at: 9.50, context: recordingVideo)
        let end2 = sm.handleEvent(source: .systemPrimary, phase: .ended, at: 9.58, context: recordingVideo)
        guard case .scheduleSingleClickCommit(_, let tok2)? = end2.first(where: {
            if case .scheduleSingleClickCommit = $0 { return true }; return false
        }) else { return XCTFail("Subsequent click after dropped release must still schedule pause cleanly") }
        XCTAssertEqual(sm.handleSingleClickTimeout(token: tok2, at: 10.05, context: recordingVideo), [.pauseRecording])
    }

    func testDockKitGimbalEdgeToggleFullRealWorldFlow3ProSequence() {
        var sm = HardwareShutterStateMachine()
        let idleVideo = HardwareShutterContext(mediaKind: .spatialVideo, isRecording: false, isPaused: false)
        let recordingVideo = HardwareShutterContext(mediaKind: .spatialVideo, isRecording: true, isPaused: false)
        let pausedVideo = HardwareShutterContext(mediaKind: .spatialVideo, isRecording: false, isPaused: true)
        let photoIdle = HardwareShutterContext(mediaKind: .spatialPhoto, isRecording: false, isPaused: false)

        // 1. Quick click from Video Idle (exact Flow 3 Pro 87ms down->up) -> starts recording, release ignored
        let startDown = sm.handleEvent(source: .dockKitGimbal, phase: .edgeToggle, at: 10.000, context: idleVideo)
        XCTAssertTrue(startDown.contains(.startVideoOrCountdown))
        let startUp = sm.handleEvent(source: .dockKitGimbal, phase: .edgeToggle, at: 10.087, context: recordingVideo)
        XCTAssertTrue(startUp.isEmpty, "87ms key-up after starting recording must not pause or stop")

        // 1b. Accidental tap straddling post-start shield (down at 10.60 < 10.65, up at 10.72 >= 10.65) keeps parity!
        XCTAssertTrue(sm.handleEvent(source: .dockKitGimbal, phase: .edgeToggle, at: 10.600, context: recordingVideo).isEmpty)
        XCTAssertTrue(sm.handleEvent(source: .dockKitGimbal, phase: .edgeToggle, at: 10.720, context: recordingVideo).isEmpty)

        // 2. Slow single click while recording (exact Flow 3 Pro 515ms hold) -> NEVER triggers photo, pauses cleanly!
        let slowDown = sm.handleEvent(source: .dockKitGimbal, phase: .edgeToggle, at: 12.972, context: recordingVideo)
        XCTAssertTrue(slowDown.contains { if case .scheduleLongPressCheck = $0 { return true }; return false })
        XCTAssertFalse(slowDown.contains(.captureStillWhileRecording))
        let slowUp = sm.handleEvent(source: .dockKitGimbal, phase: .edgeToggle, at: 13.487, context: recordingVideo)
        XCTAssertTrue(slowUp.contains(.cancelLongPressCheck))
        guard case .scheduleSingleClickCommit(_, let pauseToken)? = slowUp.first(where: {
            if case .scheduleSingleClickCommit = $0 { return true }; return false
        }) else { return XCTFail("515ms single-click release must schedule pause commit") }
        XCTAssertEqual(sm.handleSingleClickTimeout(token: pauseToken, at: 13.950, context: recordingVideo), [.pauseRecording])

        // 3. Normal single click while paused (180ms hold) -> resumes cleanly, NEVER takes photo!
        _ = sm.handleEvent(source: .dockKitGimbal, phase: .edgeToggle, at: 15.000, context: pausedVideo)
        let resumeUp = sm.handleEvent(source: .dockKitGimbal, phase: .edgeToggle, at: 15.180, context: pausedVideo)
        guard case .scheduleSingleClickCommit(_, let resumeToken)? = resumeUp.first(where: {
            if case .scheduleSingleClickCommit = $0 { return true }; return false
        }) else { return XCTFail("180ms single-click release must schedule resume commit") }
        XCTAssertEqual(sm.handleSingleClickTimeout(token: resumeToken, at: 15.650, context: pausedVideo), [.resumeRecording])

        // 4. Genuine double click on gimbal (two down+up pairs) -> takes photo WITHOUT pausing!
        _ = sm.handleEvent(source: .dockKitGimbal, phase: .edgeToggle, at: 18.000, context: recordingVideo)
        _ = sm.handleEvent(source: .dockKitGimbal, phase: .edgeToggle, at: 18.090, context: recordingVideo)
        let dc2Down = sm.handleEvent(source: .dockKitGimbal, phase: .edgeToggle, at: 18.240, context: recordingVideo)
        XCTAssertTrue(dc2Down.contains(.cancelSingleClickCommit))
        XCTAssertTrue(dc2Down.contains(.captureStillWhileRecording))
        let dc2Up = sm.handleEvent(source: .dockKitGimbal, phase: .edgeToggle, at: 18.330, context: recordingVideo)
        XCTAssertTrue(dc2Up.isEmpty, "Release of 2nd click in double-click must not schedule pause")

        // 5. Long press 1.701s (exact Flow 3 Pro log) -> stops & saves at 1.0s, lifting finger at 1.701s NEVER restarts!
        let holdDown = sm.handleEvent(source: .dockKitGimbal, phase: .edgeToggle, at: 20.188, context: recordingVideo)
        guard case .scheduleLongPressCheck(_, let holdToken)? = holdDown.first(where: {
            if case .scheduleLongPressCheck = $0 { return true }; return false
        }) else { return XCTFail("Long press must arm 1.0s stop timer") }
        XCTAssertEqual(sm.handleLongPressTimeout(token: holdToken, at: 21.188, context: recordingVideo), [.stopAndSaveRecording])
        // Simulate ViewModel calling onRecordingStopped() immediately when recording stops while finger is still held!
        sm.onRecordingStopped()
        // Finger lifts at 21.889 (1.701s after press) while now Video Idle -> MUST NOT start a new recording!
        let holdUp = sm.handleEvent(source: .dockKitGimbal, phase: .edgeToggle, at: 21.889, context: idleVideo)
        XCTAssertTrue(holdUp.isEmpty, "Lifting finger after 1s long-press stop must NEVER start a new recording")

        // 6. Photo mode 400ms hold -> captures ONCE on press-down, release NEVER double-shoots!
        XCTAssertEqual(
            sm.handleEvent(source: .dockKitGimbal, phase: .edgeToggle, at: 25.000, context: photoIdle),
            [.capturePhotoOrCountdown]
        )
        XCTAssertTrue(
            sm.handleEvent(source: .dockKitGimbal, phase: .edgeToggle, at: 25.400, context: photoIdle).isEmpty,
            "Releasing photo shutter after 400ms must NEVER capture a second photo"
        )
    }
}
