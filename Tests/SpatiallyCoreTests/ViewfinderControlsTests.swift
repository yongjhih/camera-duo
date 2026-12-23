import XCTest
@testable import SpatiallyCore

final class ViewfinderControlsTests: XCTestCase {
    func testViewfinderToolsFocusExposureAndCycles() {
        var tools = ViewfinderToolsState()
        XCTAssertEqual(tools.formattedEV, "0.0 EV")
        XCTAssertFalse(tools.isAEAFLocked)

        tools.setExposureBias(3.5)
        XCTAssertEqual(tools.exposureBiasEV, 2.0)
        XCTAssertEqual(tools.formattedEV, "+2.0 EV")

        tools.setExposureBias(-5.0)
        XCTAssertEqual(tools.exposureBiasEV, -2.0)
        XCTAssertEqual(tools.formattedEV, "-2.0 EV")

        tools.focus(at: NormalizedPoint(x: 1.5, y: -0.2), lockAEAF: true)
        XCTAssertEqual(tools.focusPoint, NormalizedPoint(x: 1.0, y: 0.0))
        XCTAssertTrue(tools.isAEAFLocked)

        tools.unlockAEAF()
        XCTAssertFalse(tools.isAEAFLocked)
        XCTAssertEqual(tools.focusPoint, .center)

        XCTAssertEqual(tools.timerOption, .off)
        tools.cycleTimer()
        XCTAssertEqual(tools.timerOption, .threeSeconds)
        tools.cycleTimer()
        XCTAssertEqual(tools.timerOption, .tenSeconds)
        tools.cycleTimer()
        XCTAssertEqual(tools.timerOption, .off)

        XCTAssertEqual(tools.torchMode, .off)
        tools.cycleTorch()
        XCTAssertEqual(tools.torchMode, .auto)
        tools.cycleTorch()
        XCTAssertEqual(tools.torchMode, .on)
        tools.cycleTorch()
        XCTAssertEqual(tools.torchMode, .off)
    }

    func testQuickPresetAndHDRToggles() {
        XCTAssertEqual(
            ViewfinderToolsState.togglingHDR(from: .routeB4K30HDR),
            .routeB4K30SDR
        )
        XCTAssertEqual(
            ViewfinderToolsState.togglingHDR(from: .routeB4K30SDR),
            .routeB4K30HDR
        )
        XCTAssertEqual(
            ViewfinderToolsState.togglingHDR(from: .routeB1080p60HDR),
            .routeANative1080p30
        )
        XCTAssertEqual(
            ViewfinderToolsState.togglingHDR(from: .routeANative1080p30),
            .routeB4K30HDR
        )

        var current = SpatialCaptureProfile.routeB4K30HDR
        current = ViewfinderToolsState.cyclingQuickPreset(from: current)
        XCTAssertEqual(current, .routeB1080p60HDR)
        current = ViewfinderToolsState.cyclingQuickPreset(from: current)
        XCTAssertEqual(current, .routeB4K30SDR)
        current = ViewfinderToolsState.cyclingQuickPreset(from: current)
        XCTAssertEqual(current, .routeANative1080p30)
        current = ViewfinderToolsState.cyclingQuickPreset(from: current)
        XCTAssertEqual(current, .routeB4K30HDR)

        let custom = SpatialCaptureProfile(
            id: "custom",
            name: "Custom",
            route: .routeBCustomMultiCam,
            dimensions: VideoDimensions(width: 1920, height: 1080),
            frameRate: 24,
            hdrMode: .sdr8Bit,
            targetBitrateMbps: 25,
            minIOSMajorVersion: 17,
            recommendedMaxClipMinutes: 10,
            summary: "Custom"
        )
        XCTAssertEqual(ViewfinderToolsState.cyclingQuickPreset(from: custom), .routeB4K30HDR)
    }

    func testEnumsLabelsAndMetadata() {
        for kind in CaptureMediaKind.allCases {
            XCTAssertFalse(kind.displayName.isEmpty)
            XCTAssertFalse(kind.accessibilityName.isEmpty)
            XCTAssertEqual(kind.id, kind.rawValue)
        }
        for timer in ShutterTimerOption.allCases {
            XCTAssertFalse(timer.label.isEmpty)
            XCTAssertEqual(timer.id, timer.rawValue)
        }
        for torch in TorchAssistMode.allCases {
            XCTAssertFalse(torch.label.isEmpty)
            XCTAssertEqual(torch.id, torch.rawValue)
        }
        for dest in SaveDestination.allCases {
            XCTAssertFalse(dest.displayName.isEmpty)
            XCTAssertFalse(dest.shortLabel.isEmpty)
            XCTAssertEqual(dest.id, dest.rawValue)
        }
        for mode in SpatialPlaybackMode.allCases {
            XCTAssertFalse(mode.displayName.isEmpty)
            XCTAssertFalse(mode.subtitle.isEmpty)
            XCTAssertEqual(mode.id, mode.rawValue)
        }
    }
}
