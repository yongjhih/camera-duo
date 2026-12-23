import XCTest
@testable import SpatiallyCore

final class MVHEVCMetadataTests: XCTestCase {
    func testValidDescriptorFromProfileAndCalibration() throws {
        let descriptor = MVHEVCDescriptor.make(
            profile: .routeB4K30HDR,
            calibration: .iPhone15ProDefault
        )
        XCTAssertNoThrow(try descriptor.validate())
        XCTAssertEqual(descriptor.videoLayerIDs, [0, 1])
        XCTAssertEqual(descriptor.viewIDs, [0, 1])
        XCTAssertEqual(descriptor.leftAndRightViewIDs, [0, 1])
        XCTAssertEqual(descriptor.stereoCameraBaselineMicrometers, 19_200)
        XCTAssertEqual(descriptor.horizontalFieldOfViewMillidegrees, 63_400)

        let summary = descriptor.compressionPropertiesSummary()
        XCTAssertEqual(summary["HeroEye"], "Left")
        XCTAssertEqual(summary["ColorProfile"], "ITU_R_2020 / HLG")
        XCTAssertEqual(summary["ExpectedFrameRate"], "30 fps")

        let sdrDescriptor = MVHEVCDescriptor.make(
            profile: .routeB4K30SDR,
            calibration: .iPhone15ProDefault,
            heroEye: .right
        )
        XCTAssertEqual(sdrDescriptor.compressionPropertiesSummary()["ColorProfile"], "ITU_R_709_2")
        XCTAssertEqual(sdrDescriptor.compressionPropertiesSummary()["HeroEye"], "Right")
    }

    func testValidationRejectsInvalidFields() {
        let base = MVHEVCDescriptor.make(profile: .routeB4K30HDR, calibration: .iPhone15ProDefault)

        func makeInvalid(
            layers: [Int] = [0, 1],
            views: [Int] = [0, 1],
            lr: [Int] = [0, 1],
            hasLeft: Bool = true,
            hasRight: Bool = true,
            baseline: UInt32 = 19_200,
            fov: UInt32 = 63_400,
            disparity: Int32 = 0,
            bitrate: Int = 60_000_000
        ) -> MVHEVCDescriptor {
            MVHEVCDescriptor(
                videoLayerIDs: layers,
                viewIDs: views,
                leftAndRightViewIDs: lr,
                hasLeftStereoEyeView: hasLeft,
                hasRightStereoEyeView: hasRight,
                heroEye: base.heroEye,
                stereoCameraBaselineMicrometers: baseline,
                horizontalFieldOfViewMillidegrees: fov,
                horizontalDisparityAdjustment: disparity,
                averageBitRateBitsPerSecond: bitrate,
                dimensions: base.dimensions,
                frameRate: base.frameRate,
                hdrMode: base.hdrMode
            )
        }

        XCTAssertThrowsError(try makeInvalid(layers: [0]).validate()) { error in
            XCTAssertEqual(error as? MVHEVCValidationError, .invalidLayerIDs)
            XCTAssertNotNil(error.localizedDescription)
        }
        XCTAssertThrowsError(try makeInvalid(views: [0, 1], lr: [0, 2]).validate()) { error in
            XCTAssertEqual(error as? MVHEVCValidationError, .invalidViewIDs)
            XCTAssertNotNil(error.localizedDescription)
        }
        XCTAssertThrowsError(try makeInvalid(hasRight: false).validate()) { error in
            XCTAssertEqual(error as? MVHEVCValidationError, .missingStereoEye)
            XCTAssertNotNil(error.localizedDescription)
        }
        XCTAssertThrowsError(try makeInvalid(baseline: 0).validate()) { error in
            XCTAssertEqual(error as? MVHEVCValidationError, .invalidBaseline)
            XCTAssertNotNil(error.localizedDescription)
        }
        XCTAssertThrowsError(try makeInvalid(fov: 5_000).validate()) { error in
            XCTAssertEqual(error as? MVHEVCValidationError, .invalidHorizontalFOV)
            XCTAssertNotNil(error.localizedDescription)
        }
        XCTAssertThrowsError(try makeInvalid(disparity: 12_000).validate()) { error in
            XCTAssertEqual(error as? MVHEVCValidationError, .disparityOutOfRange)
            XCTAssertNotNil(error.localizedDescription)
        }
        XCTAssertThrowsError(try makeInvalid(bitrate: 500_000).validate()) { error in
            XCTAssertEqual(error as? MVHEVCValidationError, .invalidBitrate)
            XCTAssertNotNil(error.localizedDescription)
        }
    }
}
