import XCTest
@testable import CameraDuoCore

final class CinemaProControlsTests: XCTestCase {
    func testShutterAngleDurationAndFormatting() {
        XCTAssertNil(CinemaShutterAngle.auto.exposureDurationSeconds(forFrameRate: 30))
        XCTAssertEqual(CinemaShutterAngle.auto.formattedShutterSpeed(forFrameRate: 30), "AUTO")

        // 180° shutter rule: 1/60s at 30fps, 1/120s at 60fps
        XCTAssertEqual(CinemaShutterAngle.deg180.exposureDurationSeconds(forFrameRate: 30) ?? 0, 1.0 / 60.0, accuracy: 0.0001)
        XCTAssertEqual(CinemaShutterAngle.deg180.formattedShutterSpeed(forFrameRate: 30), "1/60")
        XCTAssertEqual(CinemaShutterAngle.deg180.exposureDurationSeconds(forFrameRate: 60) ?? 0, 1.0 / 120.0, accuracy: 0.0001)
        XCTAssertEqual(CinemaShutterAngle.deg180.formattedShutterSpeed(forFrameRate: 60), "1/120")

        XCTAssertEqual(CinemaShutterAngle.deg90.formattedShutterSpeed(forFrameRate: 30), "1/120")
        XCTAssertEqual(CinemaShutterAngle.deg360.formattedShutterSpeed(forFrameRate: 30), "1/30")
    }

    func testCinemaControlsClampingCyclesAndReset() {
        var cinema = CinemaProControlsState()
        XCTAssertFalse(cinema.isManualExposure)
        XCTAssertFalse(cinema.isManualWhiteBalance)
        XCTAssertFalse(cinema.hasActiveOverrides)
        XCTAssertEqual(cinema.formattedISO, "AUTO")
        XCTAssertEqual(cinema.formattedWB, "AWB")

        // Setting manual ISO automatically locks 180° cinema shutter rule
        cinema.setManualISO(643)
        XCTAssertTrue(cinema.isManualExposure)
        XCTAssertEqual(cinema.shutterAngle, .deg180)
        XCTAssertEqual(cinema.manualISO, 640, accuracy: 0.1)
        XCTAssertEqual(cinema.formattedISO, "ISO 640")

        cinema.setManualISO(9999)
        XCTAssertEqual(cinema.manualISO, 3200, accuracy: 0.1)
        cinema.setManualISO(5)
        XCTAssertEqual(cinema.manualISO, 50, accuracy: 0.1)

        // White balance presets & custom Kelvin clamping
        cinema.cycleWhiteBalancePreset()
        XCTAssertEqual(cinema.whiteBalancePreset, .daylight5600K)
        XCTAssertEqual(cinema.whiteBalanceKelvin, 5600)
        XCTAssertEqual(cinema.formattedWB, "5600K")

        cinema.setWhiteBalanceKelvin(3188)
        XCTAssertEqual(cinema.whiteBalancePreset, .custom)
        XCTAssertEqual(cinema.whiteBalanceKelvin, 3200)
        cinema.setWhiteBalanceTint(90)
        XCTAssertEqual(cinema.whiteBalanceTint, 50)

        // Frame guide & color space cycles
        cinema.cycleFrameGuide()
        XCTAssertEqual(cinema.frameGuide, .scope239)
        XCTAssertEqual(cinema.frameGuide.aspectRatio ?? 0, 2.39, accuracy: 0.01)

        cinema.cycleColorSpace()
        XCTAssertEqual(cinema.colorSpace, .appleLog)
        XCTAssertEqual(cinema.colorSpace.shortLabel, "LOG")
        XCTAssertTrue(cinema.hasActiveOverrides)

        // Audio level normalization (-60..0 dBFS -> 0..1)
        XCTAssertEqual(CinemaProControlsState.normalizedAudioLevel(decibels: -60), 0.0, accuracy: 0.001)
        XCTAssertEqual(CinemaProControlsState.normalizedAudioLevel(decibels: -30), 0.5, accuracy: 0.001)
        XCTAssertEqual(CinemaProControlsState.normalizedAudioLevel(decibels: 0), 1.0, accuracy: 0.001)
        XCTAssertEqual(CinemaProControlsState.normalizedAudioLevel(decibels: -90), 0.0, accuracy: 0.001)

        // Reset restores clean auto native defaults
        cinema.resetToAuto()
        XCTAssertFalse(cinema.hasActiveOverrides)
        XCTAssertEqual(cinema.shutterAngle, .auto)
        XCTAssertEqual(cinema.whiteBalancePreset, .auto)
        XCTAssertEqual(cinema.frameGuide, .off)
        XCTAssertEqual(cinema.colorSpace, .hlgHDR)
    }
}
