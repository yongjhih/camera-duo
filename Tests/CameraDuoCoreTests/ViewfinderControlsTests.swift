import XCTest
@testable import CameraDuoCore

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
        XCTAssertFalse(tools.isFocusLocked)
        XCTAssertEqual(tools.focusPoint, .center)

        // Dedicated Fixed Focus Lock & Manual Lens Position (Tripod / Still-Life Photography)
        tools.lockFocus(lensPosition: 0.12)
        XCTAssertTrue(tools.isFocusLocked)
        XCTAssertFalse(tools.isAEAFLocked)
        XCTAssertEqual(tools.manualLensPosition, 0.12, accuracy: 0.001)
        XCTAssertTrue(tools.formattedFocusDistance.hasPrefix("Macro"))

        tools.setManualLensPosition(0.35)
        XCTAssertTrue(tools.formattedFocusDistance.hasPrefix("Near"))
        tools.setManualLensPosition(0.60)
        XCTAssertTrue(tools.formattedFocusDistance.hasPrefix("Mid"))
        tools.setManualLensPosition(0.85)
        XCTAssertTrue(tools.formattedFocusDistance.hasPrefix("Far"))
        tools.setManualLensPosition(1.50) // clamped to 1.00
        XCTAssertEqual(tools.manualLensPosition, 1.0, accuracy: 0.001)
        XCTAssertTrue(tools.formattedFocusDistance.hasPrefix("∞"))

        tools.unlockFocus()
        XCTAssertFalse(tools.isFocusLocked)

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

        // Multi-lens zoom clamping & formatting (0.5x - 3.0x: .5, 1, 2, 3)
        XCTAssertEqual(tools.zoomFactor, 1.0, accuracy: 0.001)
        XCTAssertEqual(tools.formattedZoom, "1×")
        tools.setZoomFactor(0.5)
        XCTAssertEqual(tools.zoomFactor, 0.5, accuracy: 0.001)
        XCTAssertEqual(tools.formattedZoom, ".5×")
        tools.setZoomFactor(2.0)
        XCTAssertEqual(tools.zoomFactor, 2.0, accuracy: 0.001)
        XCTAssertEqual(tools.formattedZoom, "2×")
        tools.setZoomFactor(3.0)
        XCTAssertEqual(tools.zoomFactor, 3.0, accuracy: 0.001)
        XCTAssertEqual(tools.formattedZoom, "3×")
        tools.setZoomFactor(1.54)
        XCTAssertEqual(tools.zoomFactor, 1.5, accuracy: 0.001)
        XCTAssertEqual(tools.formattedZoom, "1.5×")
        tools.setZoomFactor(5.0)
        XCTAssertEqual(tools.zoomFactor, 5.0, accuracy: 0.001)
        XCTAssertEqual(tools.formattedZoom, "5×")
        tools.setZoomFactor(15.0)
        XCTAssertEqual(tools.zoomFactor, 10.0, accuracy: 0.001)
        XCTAssertEqual(tools.formattedZoom, "10×")
        tools.setZoomFactor(0.2)
        XCTAssertEqual(tools.zoomFactor, 0.5, accuracy: 0.001)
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

    func testStudioFormFactorClassificationAcrossPhoneDuoIPadAndTouchMac() {
        // Standard iPhone Portrait & Landscape
        XCTAssertEqual(
            StudioFormFactor.classify(width: 393, height: 852, isRegularWidth: false, isRegularHeight: true),
            .phonePortrait
        )
        XCTAssertEqual(
            StudioFormFactor.classify(width: 852, height: 393, isRegularWidth: true, isRegularHeight: false),
            .phoneLandscape
        )
        // Foldable iPhone Duo unfolded (near-square large inner display)
        XCTAssertEqual(
            StudioFormFactor.classify(width: 720, height: 780, isRegularWidth: true, isRegularHeight: true),
            .foldableUnfolded
        )
        // iPad Pro wide canvas
        XCTAssertEqual(
            StudioFormFactor.classify(width: 1194, height: 834, isRegularWidth: true, isRegularHeight: true),
            .tabletOrTouchMac
        )
        // Touch MacBook / Apple Silicon Mac
        XCTAssertEqual(
            StudioFormFactor.classify(width: 1280, height: 800, isRegularWidth: true, isRegularHeight: true, isMac: true),
            .tabletOrTouchMac
        )
    }

    func testFocusReticleEVDragAndScrollbarPlacement() {
        var tools = ViewfinderToolsState()
        XCTAssertEqual(tools.normalizedExposureProgress, 0.5, accuracy: 0.001)

        // Portrait drag UP (-45pt Y) brightens by +1.0 EV; drag DOWN (+90pt Y) darkens to -2.0 EV (clamped)
        let brighterPortrait = ViewfinderToolsState.exposureBiasFromReticleDrag(
            startEV: 0.0,
            translationX: 0,
            translationY: -45,
            hudRotationDegrees: 0
        )
        XCTAssertEqual(brighterPortrait, 1.0, accuracy: 0.01)

        let clampedDark = ViewfinderToolsState.exposureBiasFromReticleDrag(
            startEV: -1.0,
            translationX: 0,
            translationY: 120,
            hudRotationDegrees: 0
        )
        XCTAssertEqual(clampedDark, -2.0, accuracy: 0.01)

        // LandscapeLeft (+90° HUD): physical UP is +X in portrait window coordinates
        let brighterLandscapeLeft = ViewfinderToolsState.exposureBiasFromReticleDrag(
            startEV: 0.0,
            translationX: 45,
            translationY: 0,
            hudRotationDegrees: 90
        )
        XCTAssertEqual(brighterLandscapeLeft, 1.0, accuracy: 0.01)

        // LandscapeRight (-90° HUD): physical UP is -X in portrait window coordinates
        let brighterLandscapeRight = ViewfinderToolsState.exposureBiasFromReticleDrag(
            startEV: 0.0,
            translationX: -45,
            translationY: 0,
            hudRotationDegrees: -90
        )
        XCTAssertEqual(brighterLandscapeRight, 1.0, accuracy: 0.01)

        tools.setExposureBias(2.0)
        XCTAssertEqual(tools.normalizedExposureProgress, 1.0, accuracy: 0.001)
        tools.setExposureBias(-2.0)
        XCTAssertEqual(tools.normalizedExposureProgress, 0.0, accuracy: 0.001)

        // Edge-aware scrollbar flip (trailing by default, flips to leading near right/bottom/top edge)
        XCTAssertFalse(ViewfinderToolsState.shouldPlaceEVBarOnLeadingSide(focusPoint: .center, hudRotationDegrees: 0))
        XCTAssertTrue(ViewfinderToolsState.shouldPlaceEVBarOnLeadingSide(focusPoint: NormalizedPoint(x: 0.85, y: 0.5), hudRotationDegrees: 0))
        XCTAssertTrue(ViewfinderToolsState.shouldPlaceEVBarOnLeadingSide(focusPoint: NormalizedPoint(x: 0.5, y: 0.85), hudRotationDegrees: 90))
        XCTAssertTrue(ViewfinderToolsState.shouldPlaceEVBarOnLeadingSide(focusPoint: NormalizedPoint(x: 0.5, y: 0.15), hudRotationDegrees: -90))
    }
}
