import XCTest
@testable import SpatiallyCore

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

        // Portrait blocks start
        controller.updateOrientation(.portrait)
        XCTAssertFalse(controller.canStartRecording)
        XCTAssertTrue(controller.warnings.contains(.portraitOrientationBlocked))
        XCTAssertFalse(controller.startRecording(at: 10.0))

        // Landscape unblocks start
        controller.updateOrientation(.landscapeRight)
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

        // Critical thermal forces safe stop
        controller.updateThermalLevel(.critical, now: 45.0)
        XCTAssertEqual(controller.phase, .finishing)
        XCTAssertEqual(controller.lastElapsedSeconds, 35.0, accuracy: 0.001)
        XCTAssertTrue(controller.warnings.contains(.thermalCriticalStop))

        controller.completeFinishing()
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

        // Route A on iOS 18 succeeds without fallback
        let ios18RouteA = RecordingSessionController(
            profile: .routeANative1080p30,
            capabilities: .iPhone15ProIOS18
        )
        XCTAssertEqual(ios18RouteA.activeProfile, .routeANative1080p30)
        XCTAssertTrue(ios18RouteA.canStartRecording)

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
}
