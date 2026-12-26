import XCTest
@testable import CameraDuoCore

final class WatchRemoteProtocolTests: XCTestCase {
    func testAllWatchRemoteCommandsRoundTripDictionaries() {
        let commands: [WatchRemoteCommand] = [
            .triggerShutter,
            .triggerCountdown3s,
            .togglePauseRecording,
            .captureStillDuringRecording,
            .capturePhoto,
            .setMediaKind(.spatialPhoto),
            .setMediaKind(.spatialVideo),
            .setZoomFactor(2.0),
            .setZoomFactor(0.5),
            .setZoomFactor(6.5),
            .toggleHDR,
            .toggleFocusLock,
            .pinTrackingTarget(x: 0.42, y: 0.58),
            .clearTrackingTarget,
            .toggleSubjectTracking,
            .dockKitRecenter,
            .dockKitNudge(yawSpeedRadPerSec: 0.45, pitchSpeedRadPerSec: -0.20),
            .toggleViewfinderBlackout,
            .requestSync
        ]

        for command in commands {
            let dict = command.toMessageDictionary()
            let decoded = WatchRemoteCommand.from(messageDictionary: dict)
            XCTAssertEqual(decoded, command, "Command \(command) failed dictionary round-trip")
        }

        XCTAssertNil(WatchRemoteCommand.from(messageDictionary: [:]))
        XCTAssertNil(WatchRemoteCommand.from(messageDictionary: ["cmd": "unknown"]))
        XCTAssertNil(WatchRemoteCommand.from(messageDictionary: ["cmd": "setMediaKind", "mediaKind": "bad"]))
        XCTAssertNil(WatchRemoteCommand.from(messageDictionary: ["cmd": "setZoomFactor"]))
        XCTAssertNil(WatchRemoteCommand.from(messageDictionary: ["cmd": "pinTrackingTarget", "x": 0.5]))
    }

    func testStatusSnapshotRoundTripAndFormatting() {
        let targetBox = NormalizedRect(x: 0.35, y: 0.25, width: 0.24, height: 0.38)
        let snapshot = WatchRemoteStatusSnapshot(
            mediaKind: .spatialVideo,
            isSpatial3D: true,
            isRecording: true,
            isPaused: false,
            elapsedSeconds: 83,
            activeCountdownSeconds: 3,
            profileShortLabel: "4K 30",
            isHDR: true,
            zoomFactor: 0.5,
            isFocusLocked: true,
            thermalCompactBadge: "9-12m",
            isThermalWarning: true,
            supportsUltraWideZoom: true,
            supportsManualZoom: false,
            isDockKitConnected: true,
            isSubjectTrackingEnabled: true,
            isSubjectPinned: true,
            trackedTargetLabel: "Face",
            trackedTargetBox: targetBox,
            isViewfinderBlackoutActive: true
        )

        XCTAssertTrue(snapshot.isRecordingOrPaused)
        XCTAssertEqual(snapshot.formattedElapsed, "01:23")
        XCTAssertEqual(snapshot.formattedZoom, ".5×")

        let dict = snapshot.toMessageDictionary()
        let decoded = WatchRemoteStatusSnapshot.from(messageDictionary: dict)
        XCTAssertEqual(decoded, snapshot)

        let zoom2 = WatchRemoteStatusSnapshot(zoomFactor: 2.0)
        XCTAssertEqual(zoom2.formattedZoom, "2×")
        let zoom15 = WatchRemoteStatusSnapshot(zoomFactor: 1.5)
        XCTAssertEqual(zoom15.formattedZoom, "1.5×")

        XCTAssertNil(WatchRemoteStatusSnapshot.from(messageDictionary: ["kind": "other"]))
    }

    func testPreviewThrottlePolicySavesBatteryAndThermalHeadroom() {
        // Never send when Watch is not reachable
        XCTAssertFalse(
            WatchPreviewThrottlePolicy.shouldSendFrame(
                now: 100.0,
                lastSentAt: nil,
                isRecording: false,
                isWatchReachable: false
            )
        )

        // First frame sends immediately when Watch is reachable
        XCTAssertTrue(
            WatchPreviewThrottlePolicy.shouldSendFrame(
                now: 100.0,
                lastSentAt: nil,
                isRecording: false,
                isWatchReachable: true
            )
        )

        // Idle throttles at 0.25s (~4 FPS)
        XCTAssertFalse(
            WatchPreviewThrottlePolicy.shouldSendFrame(
                now: 100.15,
                lastSentAt: 100.0,
                isRecording: false,
                isWatchReachable: true
            )
        )
        XCTAssertTrue(
            WatchPreviewThrottlePolicy.shouldSendFrame(
                now: 100.26,
                lastSentAt: 100.0,
                isRecording: false,
                isWatchReachable: true
            )
        )

        // Recording throttles at 0.65s (~1.5 FPS) with smaller JPEG spec
        XCTAssertFalse(
            WatchPreviewThrottlePolicy.shouldSendFrame(
                now: 100.40,
                lastSentAt: 100.0,
                isRecording: true,
                isWatchReachable: true
            )
        )
        XCTAssertTrue(
            WatchPreviewThrottlePolicy.shouldSendFrame(
                now: 100.70,
                lastSentAt: 100.0,
                isRecording: true,
                isWatchReachable: true
            )
        )

        let idleSpec = WatchPreviewThrottlePolicy.encodingSpec(isRecording: false)
        let recSpec = WatchPreviewThrottlePolicy.encodingSpec(isRecording: true)
        XCTAssertGreaterThan(idleSpec.maxDimension, recSpec.maxDimension)
        XCTAssertGreaterThan(idleSpec.jpegQuality, recSpec.jpegQuality)
    }

    func testWatchPreviewCoordinateMapperRoundTripAllOrientations() {
        let vpAspect = 393.0 / 852.0 // iPhone 15 Pro Portrait viewfinder
        let vfRect = NormalizedRect(x: 0.20, y: 0.12, width: 0.24, height: 0.18)

        for orientation: DeviceOrientation in [.portrait, .portraitUpsideDown, .landscapeLeft, .landscapeRight] {
            let previewRect = WatchPreviewCoordinateMapper.viewfinderRectToPreviewRect(
                vfRect,
                previewRotationAngle: 90,
                viewportAspect: vpAspect,
                outputOrientation: orientation
            )
            // Center of previewRect must map back cleanly to center of vfRect!
            let backPt = WatchPreviewCoordinateMapper.previewPointToViewfinderPoint(
                previewRect.center,
                outputOrientation: orientation,
                previewRotationAngle: 90,
                viewportAspect: vpAspect
            )
            XCTAssertEqual(backPt.x, vfRect.center.x, accuracy: 0.002, "X mismatch for \(orientation)")
            XCTAssertEqual(backPt.y, vfRect.center.y, accuracy: 0.002, "Y mismatch for \(orientation)")
        }

        // Verify LandscapeLeft maps top of Portrait viewfinder (y=0.12) to LEFT side of Landscape Watch JPEG!
        let landscapeBox = WatchPreviewCoordinateMapper.viewfinderRectToPreviewRect(
            vfRect,
            previewRotationAngle: 90,
            viewportAspect: vpAspect,
            outputOrientation: .landscapeLeft
        )
        XCTAssertEqual(landscapeBox.x, vfRect.y, accuracy: 0.001)
        XCTAssertEqual(landscapeBox.width, vfRect.height, accuracy: 0.001)
    }
}
