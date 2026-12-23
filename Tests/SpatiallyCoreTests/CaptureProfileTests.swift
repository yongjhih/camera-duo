import XCTest
@testable import SpatiallyCore

final class CaptureProfileTests: XCTestCase {
    func testBuiltInPresetsAndBitrateMetrics() {
        let p4k = SpatialCaptureProfile.routeB4K30HDR
        XCTAssertEqual(p4k.route, .routeBCustomMultiCam)
        XCTAssertEqual(p4k.dimensions.label, "4K UHD")
        XCTAssertEqual(p4k.dimensions.pixelCount, 3840 * 2160)
        XCTAssertEqual(p4k.dimensions.aspectRatio, 16.0 / 9.0, accuracy: 0.001)
        XCTAssertTrue(p4k.hdrMode.isHDR)
        XCTAssertEqual(p4k.hdrMode.bitDepth, 10)
        XCTAssertEqual(p4k.hdrMode.label, "10-bit HLG HDR")
        XCTAssertEqual(p4k.megabytesPerMinute, 450.0, accuracy: 0.01)
        XCTAssertEqual(p4k.gigabytesPerHour, 27.0, accuracy: 0.01)

        let p1080 = SpatialCaptureProfile.routeB1080p60HDR
        XCTAssertEqual(p1080.dimensions.label, "1080p HD")
        XCTAssertEqual(p1080.frameRate, 60)
        XCTAssertEqual(p1080.megabytesPerMinute, 300.0, accuracy: 0.01)

        let pNative = SpatialCaptureProfile.routeANative1080p30
        XCTAssertEqual(pNative.route, .routeANativeAPI)
        XCTAssertEqual(pNative.route.shortLabel, "Route A")
        XCTAssertEqual(p4k.route.shortLabel, "Route B")
        XCTAssertTrue(pNative.route.displayName.contains("iOS 18+"))
        XCTAssertTrue(p4k.route.displayName.contains("Multi-Cam"))
        XCTAssertFalse(pNative.hdrMode.isHDR)
        XCTAssertEqual(pNative.hdrMode.bitDepth, 8)
        XCTAssertEqual(HDRMode.dolbyVision10Bit.label, "10-bit PQ / Dolby HDR")
        XCTAssertEqual(HDRMode.sdr8Bit.label, "8-bit SDR")
        XCTAssertEqual(HDRMode.hlg10Bit.id, "hlg-10bit")
        XCTAssertEqual(CaptureRoute.routeANativeAPI.id, "route-a-native")
        XCTAssertEqual(SpatialCaptureProfile.allPresets.count, 4)
    }

    func testVideoDimensionsLabelsAndClamping() {
        XCTAssertEqual(VideoDimensions(width: 8160, height: 7200).label, "8K Immersive")
        XCTAssertEqual(VideoDimensions(width: 2560, height: 1440).label, "2560×1440")
        let clamped = VideoDimensions(width: -10, height: 0)
        XCTAssertEqual(clamped.width, 16)
        XCTAssertEqual(clamped.height, 16)
    }

    func testBitrateClampingAcrossProfiles() {
        let boosted = SpatialCaptureProfile.routeB4K30HDR.withBitrateMbps(500)
        XCTAssertEqual(boosted.targetBitrateMbps, 100.0)

        let lowered = SpatialCaptureProfile.routeB4K30HDR.withBitrateMbps(1)
        XCTAssertEqual(lowered.targetBitrateMbps, 35.0)

        let sdr4k = SpatialCaptureProfile.routeB4K30SDR.withBitrateMbps(10)
        XCTAssertEqual(sdr4k.targetBitrateMbps, 25.0)

        let hd60HDR = SpatialCaptureProfile.routeB1080p60HDR.withBitrateMbps(100)
        XCTAssertEqual(hd60HDR.targetBitrateMbps, 70.0)

        let hd60SDR = SpatialCaptureProfile(
            id: "test-1080p60-sdr",
            name: "1080p60 SDR",
            route: .routeBCustomMultiCam,
            dimensions: VideoDimensions(width: 1920, height: 1080),
            frameRate: 60,
            hdrMode: .sdr8Bit,
            targetBitrateMbps: 30,
            minIOSMajorVersion: 17,
            recommendedMaxClipMinutes: 15,
            summary: "Test"
        ).withBitrateMbps(10)
        XCTAssertEqual(hd60SDR.targetBitrateMbps, 18.0)

        let native = SpatialCaptureProfile.routeANative1080p30.withBitrateMbps(99)
        XCTAssertEqual(native.targetBitrateMbps, 40.0)
    }

    func testStorageEstimatorAndHardwareBenchmarks() {
        let estimate = StorageEstimator.estimate(
            profile: .routeB4K30HDR,
            durationSeconds: 120,
            availableStorageBytes: 10_500_000_000
        )
        XCTAssertEqual(estimate.estimatedMegabytes, 900.0, accuracy: 0.5)
        XCTAssertEqual(estimate.estimatedGigabytes, 0.9, accuracy: 0.001)
        // 10.5GB - 1.5GB reserve = 9GB usable -> 9000MB / 450MB per min = 20 minutes
        XCTAssertEqual(estimate.maxMinutesForAvailableStorage, 20.0, accuracy: 0.05)

        let lowSpace = StorageEstimator.estimate(
            profile: .routeB4K30HDR,
            durationSeconds: -5,
            availableStorageBytes: 500_000_000
        )
        XCTAssertEqual(lowSpace.durationSeconds, 0)
        XCTAssertEqual(lowSpace.estimatedBytes, 0)
        XCTAssertEqual(lowSpace.maxMinutesForAvailableStorage, 0)

        XCTAssertEqual(HardwareBenchmarkTier.referenceTiers.count, 5)
        XCTAssertEqual(HardwareBenchmarkTier.referenceTiers.first?.id, "ursa-cine-immersive")
    }

    func testPixelFormatNegotiatorPreventsUnsupportedFormatCrash() {
        let x420 = PixelFormatNegotiator.yCbCr10BiPlanarVideoRange
        let f420 = PixelFormatNegotiator.yCbCr8BiPlanarFullRange
        let v420 = PixelFormatNegotiator.yCbCr8BiPlanarVideoRange
        let bgra = PixelFormatNegotiator.bgra32

        // HDR picks x420 when available
        XCTAssertEqual(PixelFormatNegotiator.selectFormat(preferHDR: true, availableFormats: [v420, f420, bgra, x420]), x420)
        // HDR gracefully falls back to 420f when hardware output only offers 8-bit formats (prevents NSInvalidArgumentException!)
        XCTAssertEqual(PixelFormatNegotiator.selectFormat(preferHDR: true, availableFormats: [v420, f420, bgra]), f420)
        // SDR prefers BGRA for Metal shader compatibility
        XCTAssertEqual(PixelFormatNegotiator.selectFormat(preferHDR: false, availableFormats: [v420, f420, bgra]), bgra)
        // Falls back to first available unknown format rather than returning an unsupported one
        XCTAssertEqual(PixelFormatNegotiator.selectFormat(preferHDR: true, availableFormats: [0x12345678]), 0x12345678)
        // Empty returns nil (caller omits kCVPixelBufferPixelFormatTypeKey)
        XCTAssertNil(PixelFormatNegotiator.selectFormat(preferHDR: true, availableFormats: []))
    }
}
