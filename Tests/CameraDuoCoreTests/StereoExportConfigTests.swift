import XCTest
@testable import CameraDuoCore

final class StereoExportConfigTests: XCTestCase {
    func testAllExportLayoutsAndEyeSwap() {
        let src = VideoDimensions(width: 1920, height: 1080)

        let mvhevc = StereoExportLayout.make(sourcePerEye: src, format: .mvhevcNative)
        XCTAssertEqual(mvhevc.outputDimensions, src)
        XCTAssertEqual(mvhevc.format.fileExtension, "mov")
        XCTAssertEqual(mvhevc.format.stereoBoxMode, "mv-hevc")

        let sbsFull = StereoExportLayout.make(sourcePerEye: src, format: .sideBySideFull)
        XCTAssertEqual(sbsFull.outputDimensions, VideoDimensions(width: 3840, height: 1080))
        XCTAssertEqual(sbsFull.leftEyeRect, PixelRect(x: 0, y: 0, width: 1920, height: 1080))
        XCTAssertEqual(sbsFull.rightEyeRect, PixelRect(x: 1920, y: 0, width: 1920, height: 1080))
        XCTAssertEqual(sbsFull.format.fileExtension, "mp4")
        XCTAssertEqual(sbsFull.format.stereoBoxMode, "left-right")

        let sbsHalfSwapped = StereoExportLayout.make(
            sourcePerEye: src,
            format: .sideBySideHalf,
            swapEyes: true
        )
        XCTAssertEqual(sbsHalfSwapped.outputDimensions, src)
        XCTAssertEqual(sbsHalfSwapped.leftEyeRect, PixelRect(x: 960, y: 0, width: 960, height: 1080))
        XCTAssertEqual(sbsHalfSwapped.rightEyeRect, PixelRect(x: 0, y: 0, width: 960, height: 1080))
        XCTAssertTrue(sbsHalfSwapped.swapsEyes)

        let ouFull = StereoExportLayout.make(sourcePerEye: src, format: .overUnderFull)
        XCTAssertEqual(ouFull.outputDimensions, VideoDimensions(width: 1920, height: 2160))
        XCTAssertEqual(ouFull.rightEyeRect, PixelRect(x: 0, y: 1080, width: 1920, height: 1080))
        XCTAssertEqual(ouFull.format.stereoBoxMode, "top-bottom")

        let ouHalf = StereoExportLayout.make(sourcePerEye: src, format: .overUnderHalf)
        XCTAssertEqual(ouHalf.outputDimensions, src)
        XCTAssertEqual(ouHalf.leftEyeRect, PixelRect(x: 0, y: 0, width: 1920, height: 540))
        XCTAssertEqual(ouHalf.rightEyeRect, PixelRect(x: 0, y: 540, width: 1920, height: 540))

        for format in StereoExportFormat.allCases {
            XCTAssertFalse(format.displayName.isEmpty)
            XCTAssertEqual(format.id, format.rawValue)
        }
    }
}
