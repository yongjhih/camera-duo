import XCTest
@testable import CameraDuoCore

final class DockKitControlTests: XCTestCase {
    func testDockingAnglesAndStereoSafeVelocityLimits() {
        var state = DockKitGimbalState()
        XCTAssertFalse(state.isDocked)
        XCTAssertEqual(state.statusBadgeText, "NFC Dock")

        state.markDocked(
            name: "Insta360 Flow 3 Pro",
            model: "Flow3Pro",
            firmware: "1.2.4",
            trackingButtonEnabled: true
        )
        XCTAssertTrue(state.isDocked)
        XCTAssertEqual(state.trackingMode, .systemTracking)
        XCTAssertEqual(state.statusBadgeText, "Insta360 Flow 3 Pro · System Track")

        state.updateAngles(yawRadians: .pi / 2, pitchRadians: -.pi / 6, rollRadians: 0)
        XCTAssertEqual(state.yawDegrees, 90.0, accuracy: 0.1)
        XCTAssertEqual(state.pitchDegrees, -30.0, accuracy: 0.1)

        // Stereo-safe speed limiter clamps aggressive pan/tilt
        let clamped = state.clampedVelocity(yaw: 2.0, pitch: -1.8)
        XCTAssertEqual(clamped.yaw, DockKitGimbalState.defaultStereoSafeYawSpeed, accuracy: 0.001)
        XCTAssertEqual(clamped.pitch, -DockKitGimbalState.defaultStereoSafePitchSpeed, accuracy: 0.001)

        state.setStereoSafeLimits(enabled: false, maxYaw: 1.5, maxPitch: 1.2)
        let fast = state.clampedVelocity(yaw: 4.0, pitch: -4.0)
        XCTAssertEqual(fast.yaw, 2.5, accuracy: 0.001)
        XCTAssertEqual(fast.pitch, -2.0, accuracy: 0.001)

        state.markUndocked()
        XCTAssertFalse(state.isDocked)
        XCTAssertEqual(state.yawDegrees, 0)

        for mode in DockKitTrackingMode.allCases {
            XCTAssertFalse(mode.displayName.isEmpty)
            XCTAssertEqual(mode.id, mode.rawValue)
        }
        for pos in DockKitFramingPosition.allCases {
            XCTAssertFalse(pos.displayName.isEmpty)
            XCTAssertEqual(pos.id, pos.rawValue)
        }
        for anim in DockKitAnimationPreset.allCases {
            XCTAssertEqual(anim.id, anim.rawValue)
        }
    }
}
