import XCTest
@testable import CameraDuoCore

final class StereoCalibrationTests: XCTestCase {
    func testCameraIntrinsicsScalingAndFOV() {
        let wide4K = CameraIntrinsics.iPhone15ProWide4K
        let uw4K = CameraIntrinsics.iPhone15ProUltraWide4K
        XCTAssertGreaterThan(uw4K.horizontalFOVDegrees, wide4K.horizontalFOVDegrees)
        XCTAssertEqual(wide4K.horizontalFOVDegrees, 63.36, accuracy: 0.5)

        let wide1080 = wide4K.scaled(to: 1920, height: 1080)
        XCTAssertEqual(wide1080.fx, wide4K.fx / 2.0, accuracy: 0.001)
        XCTAssertEqual(wide1080.cx, 960.0, accuracy: 0.001)
        XCTAssertEqual(wide1080.horizontalFOVDegrees, wide4K.horizontalFOVDegrees, accuracy: 0.001)

        let zeroFX = CameraIntrinsics(fx: 0, fy: 0, cx: 0, cy: 0, referenceWidth: 100, referenceHeight: 100)
        XCTAssertEqual(zeroFX.horizontalFOVDegrees, 0)

        let cropScale = StereoCalibrationProfile.computeCropScale(
            wideIntrinsics: wide4K,
            ultraWideIntrinsics: uw4K
        )
        XCTAssertEqual(cropScale, 3110.0 / 1620.0, accuracy: 0.02)

        let fallbackCrop = StereoCalibrationProfile.computeCropScale(
            wideIntrinsics: zeroFX,
            ultraWideIntrinsics: uw4K
        )
        XCTAssertEqual(fallbackCrop, 1.0)
    }

    func testBrownConradyDistortionRoundTrip() {
        let coeffs = LensDistortionCoefficients.iPhone15ProUltraWide
        let distorted = coeffs.applyDistortion(x: 0.35, y: -0.22)
        let recovered = coeffs.undistort(xd: distorted.x, yd: distorted.y, iterations: 10)
        XCTAssertEqual(recovered.x, 0.35, accuracy: 1e-5)
        XCTAssertEqual(recovered.y, -0.22, accuracy: 1e-5)

        let identity = LensDistortionCoefficients.zero.applyDistortion(x: 0.4, y: 0.5)
        XCTAssertEqual(identity.x, 0.4, accuracy: 1e-9)
        XCTAssertEqual(identity.y, 0.5, accuracy: 1e-9)
    }

    func testCalibrationUnitsAndShaderUniforms() {
        let profile = StereoCalibrationProfile(
            baselineMillimeters: 19.2,
            horizontalFOVDegrees: 63.4,
            ultraWideCropScale: 1.95,
            verticalRectificationOffset: 0.012,
            rollCorrectionDegrees: 1.5,
            convergenceShiftNormalized: 0.025
        )
        XCTAssertEqual(profile.baselineMicrometers, 19_200)
        XCTAssertEqual(profile.horizontalFOVMillidegrees, 63_400)
        XCTAssertEqual(profile.horizontalDisparityAdjustmentInt32, 250)

        let uniforms = profile.makeShaderUniforms(previewMode: .anaglyphRedCyan)
        XCTAssertEqual(uniforms.cropScale, 1.95, accuracy: 1e-5)
        XCTAssertEqual(uniforms.verticalOffset, 0.012, accuracy: 1e-5)
        XCTAssertEqual(uniforms.horizontalShift, 0.025, accuracy: 1e-5)
        XCTAssertEqual(uniforms.previewMode, StereoPreviewMode.anaglyphRedCyan.rawValue)
        XCTAssertEqual(uniforms.cosRoll * uniforms.cosRoll + uniforms.sinRoll * uniforms.sinRoll, 1.0, accuracy: 1e-5)

        for mode in StereoPreviewMode.allCases {
            XCTAssertFalse(mode.displayName.isEmpty)
            XCTAssertEqual(mode.id, mode.rawValue)
        }
    }
}
