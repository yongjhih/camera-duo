import XCTest
@testable import CameraDuoCore

final class RecordingSessionStateTests: XCTestCase {
    func testNormalRecordingLifecycleAndTelemetry() {
        var controller = RecordingSessionController(
            profile: .routeB4K30HDR,
            capabilities: .iPhone15ProIOS18
        )
        XCTAssertTrue(controller.canStartRecording)
        XCTAssertTrue(controller.warnings.isEmpty)

        XCTAssertTrue(controller.startRecording(at: 100.0))
        XCTAssertTrue(controller.phase.isRecording)
        XCTAssertFalse(controller.canStartRecording)

        // Selecting a different profile while recording is ignored.
        controller.selectProfile(.routeB1080p60HDR)
        XCTAssertEqual(controller.activeProfile, .routeB4K30HDR)

        XCTAssertEqual(controller.elapsedSeconds(at: 160.0), 60.0, accuracy: 0.001)
        let est = controller.currentStorageEstimate(at: 160.0)
        XCTAssertEqual(est.estimatedMegabytes, 450.0, accuracy: 0.5)

        let duration = controller.stopRecording(at: 160.0)
        XCTAssertEqual(duration, 60.0, accuracy: 0.001)
        XCTAssertEqual(controller.phase, .finishing)
        XCTAssertEqual(controller.elapsedSeconds(at: 200.0), 60.0, accuracy: 0.001)

        controller.completeFinishing()
        XCTAssertEqual(controller.phase, .idle)
    }

    func testOrientationThermalAndStorageGuardrails() {
        var controller = RecordingSessionController(
            profile: .routeB4K30HDR,
            capabilities: .iPhone15ProIOS18
        )

        // Default mode: Portrait seamlessly falls back to standard 2D recording without blocking
        controller.updateOrientation(.portrait)
        XCTAssertTrue(controller.canStartRecording)
        XCTAssertFalse(controller.isCapturingSpatial3D)
        XCTAssertFalse(controller.warnings.contains(.portraitOrientationBlocked))

        // Strict Spatial-only mode: Portrait blocks start with warning
        var strictController = RecordingSessionController(
            profile: .routeB4K30HDR,
            capabilities: .iPhone15ProIOS18,
            allowPortrait2DFallback: false
        )
        strictController.updateOrientation(.portrait)
        XCTAssertFalse(strictController.canStartRecording)
        XCTAssertTrue(strictController.warnings.contains(.portraitOrientationBlocked))
        XCTAssertFalse(strictController.startRecording(at: 10.0))

        // Landscape switches seamlessly into true 3D Spatial capture
        controller.updateOrientation(.landscapeRight)
        XCTAssertTrue(controller.isCapturingSpatial3D)
        XCTAssertTrue(controller.canStartRecording)
        XCTAssertTrue(controller.startRecording(at: 10.0))

        // Serious thermal adds warning but keeps recording
        controller.updateThermalLevel(.serious, now: 30.0)
        XCTAssertTrue(controller.warnings.contains(.thermalWarning))
        XCTAssertTrue(controller.phase.isRecording)
        XCTAssertEqual(ThermalLevel.serious.label, "Hot")
        XCTAssertEqual(ThermalLevel.nominal.label, "Nominal")
        XCTAssertEqual(ThermalLevel.fair.label, "Warm")
        XCTAssertEqual(ThermalLevel.critical.label, "Critical")

        // Critical thermal surfaces warning while still allowing recording (matching Apple Native Camera)
        controller.updateThermalLevel(.critical, now: 45.0)
        XCTAssertTrue(controller.phase.isRecording)
        XCTAssertTrue(controller.warnings.contains(.thermalCriticalStop))

        _ = controller.stopRecording(at: 45.0)
        XCTAssertEqual(controller.lastElapsedSeconds, 35.0, accuracy: 0.001)
        controller.completeFinishing()
        XCTAssertTrue(controller.canStartRecording, "Critical thermal warns & throttles bitrate without hard-blocking the shutter")
        controller.updateThermalLevel(.nominal, now: 50.0)
        controller.updateAvailableStorage(1_600_000_000) // ~100 MB usable < 2 min
        XCTAssertTrue(controller.warnings.contains(.lowStorageWarning))
        XCTAssertFalse(controller.canStartRecording)
    }

    func testRouteAFallbackOnIOS17AndUnsupportedHardware() {
        var ios17Controller = RecordingSessionController(
            profile: .routeANative1080p30,
            capabilities: .iPhone15ProIOS17
        )
        XCTAssertEqual(ios17Controller.activeProfile, .routeB4K30HDR)
        XCTAssertTrue(ios17Controller.warnings.contains(.routeAFallbackToRouteB))

        ios17Controller.updateCalibration(StereoCalibrationProfile(baselineMillimeters: 20.0))
        XCTAssertEqual(ios17Controller.calibration.baselineMillimeters, 20.0)

        // Route A on iOS 18 succeeds without fallback; Landscape 1x = 3D Spatial, zoomed 0.5x/2x/3x = 2D!
        var ios18RouteA = RecordingSessionController(
            profile: .routeANative1080p30,
            capabilities: .iPhone15ProIOS18
        )
        XCTAssertEqual(ios18RouteA.activeProfile, .routeANative1080p30)
        XCTAssertTrue(ios18RouteA.canStartRecording)
        XCTAssertTrue(ios18RouteA.isCapturingSpatial3D)
        ios18RouteA.updateZoomFactor(2.0)
        XCTAssertFalse(ios18RouteA.isCapturingSpatial3D, "Landscape zoomed 2x on Route A falls back to 2D")
        // Starting a 2D recording at 2x and zooming through 1x down to 0.5x mid-recording must stay 2D (never lock zoom!)
        XCTAssertTrue(ios18RouteA.startRecording(at: 1.0))
        ios18RouteA.updateZoomFactor(1.0)
        XCTAssertFalse(ios18RouteA.isCapturingSpatial3D, "Passing through 1x mid-2D-recording must stay 2D so user can reach 0.5x")
        ios18RouteA.updateZoomFactor(0.5)
        XCTAssertFalse(ios18RouteA.isCapturingSpatial3D)
        _ = ios18RouteA.stopRecording(at: 4.0)
        ios18RouteA.completeFinishing()
        ios18RouteA.updateZoomFactor(1.0)
        XCTAssertTrue(ios18RouteA.isCapturingSpatial3D, "Landscape at 1x on Route A returns to 3D Spatial once idle")

        // Route B Landscape also uses 1x = 3D Spatial and falls back to 2D whenever zoomed (0.5x / 2x / 3x),
        // latching 2D for the full clip so starting at 2x allows zooming smoothly down to 0.5x mid-recording!
        var routeBCtrl = RecordingSessionController(
            profile: .routeB4K30HDR,
            capabilities: .iPhone15ProIOS18
        )
        XCTAssertTrue(routeBCtrl.isCapturingSpatial3D)
        routeBCtrl.updateZoomFactor(2.0)
        XCTAssertFalse(routeBCtrl.isCapturingSpatial3D)
        XCTAssertTrue(routeBCtrl.startRecording(at: 1.0))
        routeBCtrl.updateZoomFactor(1.0)
        XCTAssertFalse(routeBCtrl.isCapturingSpatial3D)
        routeBCtrl.updateZoomFactor(0.5)
        XCTAssertFalse(routeBCtrl.isCapturingSpatial3D)
        _ = routeBCtrl.stopRecording(at: 3.0)
        routeBCtrl.completeFinishing()
        routeBCtrl.updateZoomFactor(1.0)
        XCTAssertTrue(routeBCtrl.isCapturingSpatial3D)

        // Unsupported Multi-Cam + MV-HEVC
        let unsupported = DeviceCapabilities(
            iosMajorVersion: 17,
            supportsMultiCam: false,
            supportsMVHEVCHardwareEncode: false,
            supportsNativeSpatialAPI: false,
            availableStorageBytes: 64_000_000_000
        )
        var oldDevice = RecordingSessionController(profile: .routeB4K30HDR, capabilities: unsupported)
        XCTAssertFalse(oldDevice.canStartRecording)
        XCTAssertTrue(oldDevice.warnings.contains(.multiCamUnsupported))
        XCTAssertTrue(oldDevice.warnings.contains(.mvhevcUnsupported))

        // Error & recovery path
        oldDevice.fail(reason: "Encoder error")
        XCTAssertEqual(oldDevice.phase, .failed("Encoder error"))
        XCTAssertEqual(oldDevice.stopRecording(at: 10), 0)
        oldDevice.resetAfterError()
        XCTAssertEqual(oldDevice.phase, .idle)

        for warning in [
            RecordingGuardrailWarning.portraitOrientationBlocked,
            .thermalWarning,
            .thermalCriticalStop,
            .lowStorageWarning,
            .routeAFallbackToRouteB,
            .mvhevcUnsupported,
            .multiCamUnsupported
        ] {
            XCTAssertFalse(warning.message.isEmpty)
        }
    }

    func testMultiSensorOrientationResolverHandlesRotationLockAndLandscape() {
        // 1. Portrait Orientation Lock ON: interface stays portrait, but accelerometer gravity is horizontal
        let landscapeLeftViaGravity = OrientationResolver.resolve(
            gravity: GravityVector(x: -0.96, y: 0.05, z: -0.10),
            interfaceOrientation: .portrait,
            viewportIsLandscape: false,
            deviceOrientation: .portrait,
            previous: .portrait
        )
        XCTAssertEqual(landscapeLeftViaGravity, .landscapeLeft)
        XCTAssertTrue(landscapeLeftViaGravity.isHorizontalStereoAligned)
        XCTAssertEqual(landscapeLeftViaGravity.backCameraVideoRotationAngle, 0)

        let landscapeRightViaGravity = OrientationResolver.resolve(
            gravity: GravityVector(x: 0.94, y: -0.08, z: 0.12),
            interfaceOrientation: .portrait,
            viewportIsLandscape: false,
            deviceOrientation: .portrait,
            previous: .portrait
        )
        XCTAssertEqual(landscapeRightViaGravity, .landscapeRight)
        XCTAssertEqual(landscapeRightViaGravity.backCameraVideoRotationAngle, 180)

        // 2. UI WindowScene already rotated to landscape -> immediate landscape regardless of sensor jitter
        let viaInterface = OrientationResolver.resolve(
            gravity: GravityVector(x: 0.0, y: -0.98, z: 0.0),
            interfaceOrientation: .landscapeLeft,
            viewportIsLandscape: true,
            deviceOrientation: nil,
            previous: .portrait
        )
        XCTAssertEqual(viaInterface, .landscapeLeft)

        // 3. SwiftUI viewport is landscape -> resolves to horizontal alignment
        let viaViewport = OrientationResolver.resolve(
            gravity: nil,
            interfaceOrientation: nil,
            viewportIsLandscape: true,
            deviceOrientation: .landscapeRight,
            previous: .portrait
        )
        XCTAssertEqual(viaViewport, .landscapeRight)

        // 4. Held flat on table (|z| >= 0.85) preserves previous landscape posture
        let flatPreserved = OrientationResolver.resolve(
            gravity: GravityVector(x: 0.02, y: -0.05, z: -0.98),
            interfaceOrientation: .portrait,
            viewportIsLandscape: false,
            deviceOrientation: nil,
            previous: .landscapeLeft
        )
        XCTAssertEqual(flatPreserved, .landscapeLeft)

        // 5. Upright portrait detected accurately
        let uprightPortrait = OrientationResolver.resolve(
            gravity: GravityVector(x: 0.03, y: -0.96, z: -0.12),
            interfaceOrientation: .portrait,
            viewportIsLandscape: false,
            deviceOrientation: .portrait,
            previous: .landscapeLeft
        )
        XCTAssertEqual(uprightPortrait, .portrait)
        XCTAssertEqual(uprightPortrait.backCameraVideoRotationAngle, 90)
        XCTAssertEqual(DeviceOrientation.portraitUpsideDown.backCameraVideoRotationAngle, 270)

        // 6. UIInterfaceOrientation swaps left/right relative to UIDeviceOrientation:
        //    UIInterfaceOrientation.landscapeRight -> UIDeviceOrientation.landscapeLeft -> 0° (NOT 180° upside down!)
        let uiLandscapeRight = OrientationResolver.fromUIInterfaceOrientation(isLandscapeRight: true)
        XCTAssertEqual(uiLandscapeRight, .landscapeLeft)
        XCTAssertEqual(uiLandscapeRight?.backCameraVideoRotationAngle, 0)

        let uiLandscapeLeft = OrientationResolver.fromUIInterfaceOrientation(isLandscapeLeft: true)
        XCTAssertEqual(uiLandscapeLeft, .landscapeRight)
        XCTAssertEqual(uiLandscapeLeft?.backCameraVideoRotationAngle, 180)
        XCTAssertEqual(OrientationResolver.fromUIInterfaceOrientation(isPortrait: true)?.backCameraVideoRotationAngle, 90)
        XCTAssertEqual(OrientationResolver.fromUIInterfaceOrientation(isPortraitUpsideDown: true)?.backCameraVideoRotationAngle, 270)

        // 7. Apple Camera / Spatialify portrait-locked preview HUD rotation angles
        XCTAssertEqual(DeviceOrientation.portrait.portraitWindowHUDRotationDegrees, 0)
        XCTAssertEqual(DeviceOrientation.landscapeLeft.portraitWindowHUDRotationDegrees, 90)
        XCTAssertEqual(DeviceOrientation.landscapeRight.portraitWindowHUDRotationDegrees, -90)
        XCTAssertEqual(DeviceOrientation.portraitUpsideDown.portraitWindowHUDRotationDegrees, 180)
    }

    func testPrecisionHorizonLevelAndTopDownFlatCrosshair() {
        // Perfectly horizontal in landscapeLeft -> 0° & isLevel == true
        let perfect = HorizonLevelReading.compute(
            gravity: GravityVector(x: -1.0, y: 0.0, z: 0.0),
            orientation: .landscapeLeft
        )
        XCTAssertTrue(perfect.isLevel)
        XCTAssertFalse(perfect.isTopDownFlat)
        XCTAssertEqual(perfect.rollDegrees, 0.0, accuracy: 0.05)

        // Tilted ~14° -> not level
        let tilted = HorizonLevelReading.compute(
            gravity: GravityVector(x: -0.97, y: 0.24, z: 0.0),
            orientation: .landscapeLeft
        )
        XCTAssertFalse(tilted.isLevel)
        XCTAssertGreaterThan(abs(tilted.rollDegrees), 10.0)

        // LandscapeRight & Portrait & PortraitUpsideDown
        let rightLevel = HorizonLevelReading.compute(
            gravity: GravityVector(x: 1.0, y: 0.0, z: 0.0),
            orientation: .landscapeRight
        )
        XCTAssertTrue(rightLevel.isLevel)

        let portraitLevel = HorizonLevelReading.compute(
            gravity: GravityVector(x: 0.0, y: -1.0, z: 0.0),
            orientation: .portrait
        )
        XCTAssertTrue(portraitLevel.isLevel)

        let upsideDownLevel = HorizonLevelReading.compute(
            gravity: GravityVector(x: 0.0, y: 1.0, z: 0.0),
            orientation: .portraitUpsideDown
        )
        XCTAssertTrue(upsideDownLevel.isLevel)

        // Flat tabletop / overhead shooting -> twin-crosshair mode
        let topDown = HorizonLevelReading.compute(
            gravity: GravityVector(x: 0.12, y: -0.08, z: -0.98),
            orientation: .landscapeLeft
        )
        XCTAssertTrue(topDown.isTopDownFlat)
        XCTAssertFalse(topDown.isLevel)
        XCTAssertGreaterThan(topDown.topDownOffsetX, 0)
        XCTAssertLessThan(topDown.topDownOffsetY, 0)
    }

    func testPauseResumeAndStopFromPausedPreservesExactActiveDuration() {
        var ctrl = RecordingSessionController(profile: .routeB4K30HDR)
        ctrl.updateOrientation(.landscapeLeft)
        XCTAssertTrue(ctrl.startRecording(at: 100))
        XCTAssertTrue(ctrl.phase.isRecording)
        XCTAssertTrue(ctrl.phase.isRecordingOrPaused)
        XCTAssertEqual(ctrl.elapsedSeconds(at: 112), 12, accuracy: 0.001)

        // Pause at t=112 -> elapsed freezes at 12s even as clock advances to 130
        XCTAssertTrue(ctrl.pauseRecording(at: 112))
        XCTAssertTrue(ctrl.phase.isPaused)
        XCTAssertFalse(ctrl.phase.isRecording)
        XCTAssertTrue(ctrl.phase.isRecordingOrPaused)
        XCTAssertEqual(ctrl.elapsedSeconds(at: 130), 12, accuracy: 0.001)

        // Resume at t=130 (18s paused gap) -> at t=140 total active duration is 12 + 10 = 22s
        XCTAssertTrue(ctrl.resumeRecording(at: 130))
        XCTAssertTrue(ctrl.phase.isRecording)
        XCTAssertEqual(ctrl.accumulatedPausedSeconds, 18, accuracy: 0.001)
        XCTAssertEqual(ctrl.elapsedSeconds(at: 140), 22, accuracy: 0.001)

        // Pause again at t=140 and stop directly while paused -> final duration stays 22s
        XCTAssertTrue(ctrl.pauseRecording(at: 140))
        let finalDuration = ctrl.stopRecording(at: 165)
        XCTAssertEqual(finalDuration, 22, accuracy: 0.001)
        XCTAssertEqual(ctrl.phase, .finishing)
    }

    func testPauseResumeTimelineAdjusterGuaranteesStrictlyMonotonicVideoAndAudioPTS() {
        var timeline = PauseResumeTimelineAdjuster(frameRate: 30)
        let dt = 1.0 / 30.0
        var videoPTSList: [Double] = []
        var audioPTSList: [Double] = []

        // 1. Record 10 frames before first pause
        for i in 0..<10 {
            let raw = 100.0 + Double(i) * dt
            if let v = timeline.nextVideoPTS(forRawPTS: raw) {
                videoPTSList.append(v)
            }
            if let a = timeline.nextAudioPTS(forRawPTS: raw + 0.010) {
                audioPTSList.append(a)
            }
        }
        XCTAssertEqual(videoPTSList.count, 10)
        let lastBeforePause1 = videoPTSList.last!

        // 2. Pause for 5 seconds (user snaps photos while paused -> writer ignores frames)
        timeline.pause()
        XCTAssertNil(timeline.nextVideoPTS(forRawPTS: 102.0))
        XCTAssertNil(timeline.nextAudioPTS(forRawPTS: 102.01))

        // 3. Resume at t = 105.0 -> first resumed frame MUST be strictly > lastBeforePause1 (never duplicate!)
        timeline.resume()
        let firstAfterPause1 = try! XCTUnwrap(timeline.nextVideoPTS(forRawPTS: 105.0))
        XCTAssertGreaterThan(firstAfterPause1, lastBeforePause1, "Resumed video PTS must be strictly greater than pre-pause PTS")
        XCTAssertEqual(firstAfterPause1 - lastBeforePause1, dt, accuracy: 1e-6)
        videoPTSList.append(firstAfterPause1)

        // Overlapping audio packet slightly behind pre-pause audio (104.97 - 4.6667 = 100.3033 <= 100.310)
        // must be dropped cleanly instead of failing AVAssetWriter
        XCTAssertNil(timeline.nextAudioPTS(forRawPTS: 104.97))
        let resumedAudio = try! XCTUnwrap(timeline.nextAudioPTS(forRawPTS: 105.015))
        XCTAssertGreaterThan(resumedAudio, audioPTSList.last!)
        audioPTSList.append(resumedAudio)

        // 4. Second pause/resume cycle
        timeline.pause()
        timeline.resume()
        let firstAfterPause2 = try! XCTUnwrap(timeline.nextVideoPTS(forRawPTS: 112.0))
        XCTAssertGreaterThan(firstAfterPause2, videoPTSList.last!)
        videoPTSList.append(firstAfterPause2)

        // Verify entire sequence is strictly monotonically increasing
        for idx in 1..<videoPTSList.count {
            XCTAssertGreaterThan(videoPTSList[idx], videoPTSList[idx - 1])
        }
        for idx in 1..<audioPTSList.count {
            XCTAssertGreaterThan(audioPTSList[idx], audioPTSList[idx - 1])
        }
    }
}
