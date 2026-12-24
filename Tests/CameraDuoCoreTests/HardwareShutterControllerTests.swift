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

        // Cross-source simultaneous firing (DockKit + BT HID within 0.08s) counts as ONE press, NOT double-click
        let dockPress = sm.handleEvent(source: .dockKitGimbal, phase: .instantPulse, at: 5.00, context: recordingVideo)
        XCTAssertTrue(dockPress.contains {
            if case .scheduleSingleClickCommit = $0 { return true }; return false
        })
        let dupBT = sm.handleEvent(source: .systemCaptureEvent, phase: .began, at: 5.08, context: recordingVideo)
        XCTAssertTrue(dupBT.isEmpty, "Simultaneous DockKit + BT HID trigger must be deduplicated")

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
}
