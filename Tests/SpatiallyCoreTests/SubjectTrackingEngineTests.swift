import XCTest
@testable import SpatiallyCore

final class SubjectTrackingEngineTests: XCTestCase {
    func testVisionIdentifierClassificationCoversFaceAnimalVehicleAndBall() {
        XCTAssertEqual(TrackableSubjectCategory.classify(visionIdentifier: "dog"), .animal)
        XCTAssertEqual(TrackableSubjectCategory.classify(visionIdentifier: "cat"), .animal)
        XCTAssertEqual(TrackableSubjectCategory.classify(visionIdentifier: "sports_car"), .vehicle)
        XCTAssertEqual(TrackableSubjectCategory.classify(visionIdentifier: "motorcycle"), .vehicle)
        XCTAssertEqual(TrackableSubjectCategory.classify(visionIdentifier: "bicycle"), .vehicle)
        XCTAssertEqual(TrackableSubjectCategory.classify(visionIdentifier: "soccer_ball"), .ball)
        XCTAssertEqual(TrackableSubjectCategory.classify(visionIdentifier: "basketball"), .ball)
        XCTAssertEqual(TrackableSubjectCategory.classify(visionIdentifier: "human_face"), .face)
        XCTAssertNil(TrackableSubjectCategory.classify(visionIdentifier: "wooden_table"))
    }

    func testNormalizedRectVisionConversionAndIoU() {
        let converted = NormalizedRect.fromVisionBottomLeft(x: 0.2, y: 0.1, width: 0.4, height: 0.3)
        XCTAssertEqual(converted.x, 0.2, accuracy: 0.001)
        XCTAssertEqual(converted.y, 0.6, accuracy: 0.001)
        XCTAssertEqual(converted.center.x, 0.4, accuracy: 0.001)
        XCTAssertEqual(converted.center.y, 0.75, accuracy: 0.001)
        XCTAssertTrue(converted.contains(NormalizedPoint(x: 0.4, y: 0.75)))
        XCTAssertEqual(converted.iou(with: converted), 1.0, accuracy: 0.001)

        let disjoint = NormalizedRect(x: 0.8, y: 0.0, width: 0.1, height: 0.1)
        XCTAssertEqual(converted.iou(with: disjoint), 0.0, accuracy: 0.001)
    }

    func testStickyTrackingCategoryFilteringTapLockAndStereoSafeGimbalFollow() {
        var tracker = SubjectTrackerState(isEnabled: true, enabledCategories: [.face, .animal, .vehicle, .ball])

        let face = DetectedSubject(
            id: "face-1",
            category: .face,
            boundingBox: NormalizedRect(x: 0.65, y: 0.35, width: 0.16, height: 0.20),
            confidence: 0.94,
            label: "Face"
        )
        let ball = DetectedSubject(
            id: "ball-1",
            category: .ball,
            boundingBox: NormalizedRect(x: 0.12, y: 0.55, width: 0.10, height: 0.10),
            confidence: 0.88,
            label: "Soccer Ball"
        )
        let noise = DetectedSubject(
            id: "low-conf",
            category: .vehicle,
            boundingBox: NormalizedRect(x: 0.05, y: 0.05, width: 0.1, height: 0.1),
            confidence: 0.20,
            label: "Car"
        )

        // Initial frame locks highest-scoring subject (face-1 on the right) and computes stereo-safe right pan
        let cmd1 = tracker.ingest(detections: [face, ball, noise], maxStereoSafeVelocityDegPerSec: 30.0)
        XCTAssertEqual(tracker.detectedSubjects.count, 2)
        XCTAssertEqual(tracker.activeTarget?.id, "face-1")
        XCTAssertNotNil(cmd1)
        XCTAssertFalse(cmd1?.isCentered ?? true)
        XCTAssertGreaterThan(cmd1?.panVelocityDegPerSec ?? 0, 0)
        XCTAssertLessThanOrEqual(abs(cmd1?.panVelocityDegPerSec ?? 99), 30.0)

        // Tap-to-lock onto the soccer ball switches active target cleanly
        let tapped = tracker.lockTarget(near: NormalizedPoint(x: 0.17, y: 0.60))
        XCTAssertEqual(tapped?.id, "ball-1")
        XCTAssertEqual(tracker.activeTarget?.id, "ball-1")

        // Next frame: ball moves slightly; sticky match keeps lock on ball instead of jumping back to face
        let ballMoved = DetectedSubject(
            id: "ball-2",
            category: .ball,
            boundingBox: NormalizedRect(x: 0.45, y: 0.45, width: 0.10, height: 0.10),
            confidence: 0.86,
            label: "Soccer Ball"
        )
        let cmd2 = tracker.ingest(detections: [face, ballMoved])
        XCTAssertEqual(tracker.activeTarget?.id, "ball-2")
        // Centered at (0.50, 0.50) -> gimbal deadzone reports centered with zero velocity
        XCTAssertEqual(cmd2?.isCentered, true)
        XCTAssertEqual(cmd2?.panVelocityDegPerSec, 0)

        // Toggling off all categories disables tracker cleanly
        for cat in TrackableSubjectCategory.allCases {
            tracker.toggleCategory(cat)
        }
        XCTAssertFalse(tracker.isEnabled)
        XCTAssertTrue(tracker.detectedSubjects.isEmpty)
        XCTAssertNil(tracker.activeTarget)
    }
}
