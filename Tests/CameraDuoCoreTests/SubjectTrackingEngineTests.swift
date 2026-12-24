import XCTest
@testable import CameraDuoCore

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
        XCTAssertFalse(tracker.isUserPinned)
    }

    func testTapToPinArbitraryObjectMovesSelectionWindowAndResistsHijack() {
        var tracker = SubjectTrackerState(isEnabled: true, enabledCategories: [.face, .animal, .vehicle, .ball])

        let farFace = DetectedSubject(
            id: "face-far",
            category: .face,
            boundingBox: NormalizedRect(x: 0.02, y: 0.05, width: 0.12, height: 0.16),
            confidence: 0.95,
            label: "Face"
        )
        _ = tracker.ingest(detections: [farFace])
        XCTAssertEqual(tracker.activeTarget?.id, "face-far")
        XCTAssertFalse(tracker.isUserPinned)

        // Tap an arbitrary object far from the face (e.g. a coffee mug at 0.72, 0.62)
        let pinned = tracker.pinTarget(at: NormalizedPoint(x: 0.72, y: 0.62))
        XCTAssertEqual(pinned.id, SubjectTrackerState.pinnedCustomTargetID)
        XCTAssertTrue(tracker.isUserPinned)
        XCTAssertTrue(tracker.isPinnedCustomTarget)
        XCTAssertEqual(tracker.activeTarget?.center.x ?? 0, 0.72, accuracy: 0.001)
        XCTAssertEqual(tracker.activeTarget?.center.y ?? 0, 0.62, accuracy: 0.001)

        // Subsequent category detection frame must NOT hijack the user's pinned object
        _ = tracker.ingest(detections: [farFace])
        XCTAssertEqual(tracker.activeTarget?.id, SubjectTrackerState.pinnedCustomTargetID)

        // Vision VNTrackObjectRequest reports the tapped object moved toward left-top
        let movedBox = NormalizedRect(x: 0.25, y: 0.30, width: 0.18, height: 0.14)
        let cmd = tracker.updatePinnedObjectBox(movedBox, confidence: 0.89)
        XCTAssertEqual(tracker.activeTarget?.boundingBox, movedBox)
        XCTAssertNotNil(cmd)
        // Object is left of center (0.34 < 0.50) -> gimbal pans left (negative velocity)
        XCTAssertLessThan(cmd?.panVelocityDegPerSec ?? 1, 0)

        // Releasing pin cleanly clears custom target
        tracker.clearPinnedTarget()
        XCTAssertFalse(tracker.isUserPinned)
        XCTAssertNil(tracker.activeTarget)
    }

    func testAspectFillViewfinderToBufferRoundTrip() {
        let vfRect = NormalizedRect(x: 0.22, y: 0.31, width: 0.18, height: 0.14)
        // Portrait iPhone viewport (9:19.5) cropping 9:16 video horizontally
        let bufAspectPortrait = 9.0 / 16.0
        let vpAspectPortrait = 393.0 / 852.0
        let bufRect = vfRect.viewfinderToBuffer(bufferAspect: bufAspectPortrait, viewportAspect: vpAspectPortrait)
        let roundTripped = bufRect.bufferToViewfinder(bufferAspect: bufAspectPortrait, viewportAspect: vpAspectPortrait)
        XCTAssertEqual(roundTripped.x, vfRect.x, accuracy: 0.0001)
        XCTAssertEqual(roundTripped.y, vfRect.y, accuracy: 0.0001)
        XCTAssertEqual(roundTripped.width, vfRect.width, accuracy: 0.0001)
        XCTAssertEqual(roundTripped.height, vfRect.height, accuracy: 0.0001)

        // Landscape viewport cropping vertically
        let bufRect2 = vfRect.viewfinderToBuffer(bufferAspect: 4.0 / 3.0, viewportAspect: 16.0 / 9.0)
        let roundTripped2 = bufRect2.bufferToViewfinder(bufferAspect: 4.0 / 3.0, viewportAspect: 16.0 / 9.0)
        XCTAssertEqual(roundTripped2.x, vfRect.x, accuracy: 0.0001)
        XCTAssertEqual(roundTripped2.y, vfRect.y, accuracy: 0.0001)
        XCTAssertEqual(roundTripped2.width, vfRect.width, accuracy: 0.0001)
        XCTAssertEqual(roundTripped2.height, vfRect.height, accuracy: 0.0001)
    }

    func testTapAutoSelectsHumanFaceVsBodyAnimalFaceVsBodyAndSalientObject() {
        var tracker = SubjectTrackerState(isEnabled: true, enabledCategories: [.face, .animal, .vehicle, .ball])

        let humanBody = DetectedSubject(
            id: "human-body-0",
            category: .face,
            regionKind: .humanBody,
            boundingBox: NormalizedRect(x: 0.15, y: 0.10, width: 0.24, height: 0.50),
            confidence: 0.94,
            label: "Body"
        )
        let humanFace = DetectedSubject(
            id: "human-face-0",
            category: .face,
            regionKind: .humanFace,
            boundingBox: NormalizedRect(x: 0.21, y: 0.12, width: 0.12, height: 0.14),
            confidence: 0.96,
            label: "Face"
        )
        let animalBody = DetectedSubject(
            id: "animal-body-0",
            category: .animal,
            regionKind: .animalBody,
            boundingBox: NormalizedRect(x: 0.58, y: 0.48, width: 0.26, height: 0.28),
            confidence: 0.92,
            label: "Cat"
        )
        let animalFace = DetectedSubject(
            id: "animal-face-0",
            category: .animal,
            regionKind: .animalFace,
            boundingBox: NormalizedRect(x: 0.60, y: 0.50, width: 0.10, height: 0.11),
            confidence: 0.90,
            label: "Pet Face"
        )
        _ = tracker.ingest(detections: [humanBody, humanFace, animalBody, animalFace])

        // 1. Tap on person's face (inside BOTH humanBody & humanFace) -> auto-selects tighter humanFace!
        let pickedFace = tracker.pinTarget(at: NormalizedPoint(x: 0.27, y: 0.19))
        XCTAssertEqual(pickedFace.regionKind, .humanFace)
        XCTAssertEqual(pickedFace.id, "human-face-0")

        // 2. Tap on person's torso (inside humanBody, outside humanFace) -> auto-selects humanBody!
        let pickedBody = tracker.pinTarget(at: NormalizedPoint(x: 0.27, y: 0.45))
        XCTAssertEqual(pickedBody.regionKind, .humanBody)
        XCTAssertEqual(pickedBody.id, "human-body-0")

        // 3. Tap on animal's head (inside BOTH animalBody & animalFace) -> auto-selects animalFace!
        let pickedAnimalFace = tracker.pinTarget(at: NormalizedPoint(x: 0.65, y: 0.55))
        XCTAssertEqual(pickedAnimalFace.regionKind, .animalFace)
        XCTAssertEqual(pickedAnimalFace.id, "animal-face-0")

        // 4. Tap on animal's back/body (inside animalBody, outside animalFace) -> auto-selects animalBody!
        let pickedAnimalBody = tracker.pinTarget(at: NormalizedPoint(x: 0.78, y: 0.68))
        XCTAssertEqual(pickedAnimalBody.regionKind, .animalBody)
        XCTAssertEqual(pickedAnimalBody.id, "animal-body-0")

        // 5. Tap an arbitrary object covered by a Vision salient box -> auto-snaps to that salient box!
        let mugSalientBox = NormalizedRect(x: 0.42, y: 0.72, width: 0.12, height: 0.15)
        let pickedSalient = tracker.pinTarget(
            at: NormalizedPoint(x: 0.47, y: 0.79),
            salientObjectBoxes: [mugSalientBox]
        )
        XCTAssertEqual(pickedSalient.regionKind, .salientObject)
        XCTAssertEqual(pickedSalient.boundingBox, mugSalientBox)
    }

    func testViewfinderToCaptureDevicePointRotationAndDepthRefocusPolicy() {
        // Portrait 90° CW: top-left of screen (0, 0) maps to bottom-left of landscape sensor (0, 1)
        let tl90 = NormalizedPoint(x: 0.0, y: 0.0).viewfinderToCaptureDevicePoint(
            previewRotationAngle: 90,
            bufferAspect: 9.0 / 16.0,
            viewportAspect: 9.0 / 16.0
        )
        XCTAssertEqual(tl90.x, 0.0, accuracy: 0.0001)
        XCTAssertEqual(tl90.y, 1.0, accuracy: 0.0001)

        // Portrait 90° CW: bottom-left of screen (0, 1) maps to bottom-right of landscape sensor (1, 1)
        let bl90 = NormalizedPoint(x: 0.0, y: 1.0).viewfinderToCaptureDevicePoint(
            previewRotationAngle: 90,
            bufferAspect: 9.0 / 16.0,
            viewportAspect: 9.0 / 16.0
        )
        XCTAssertEqual(bl90.x, 1.0, accuracy: 0.0001)
        XCTAssertEqual(bl90.y, 1.0, accuracy: 0.0001)

        // Center always maps to center across all rotations & aspect ratios
        for angle in [0.0, 90.0, 180.0, 270.0] {
            let center = NormalizedPoint.center.viewfinderToCaptureDevicePoint(
                previewRotationAngle: angle,
                bufferAspect: 9.0 / 16.0,
                viewportAspect: 393.0 / 852.0
            )
            XCTAssertEqual(center.x, 0.5, accuracy: 0.0001)
            XCTAssertEqual(center.y, 0.5, accuracy: 0.0001)
        }

        // Cup moving straight toward camera: center stays at (0.5, 0.5), but bounding box grows by 21% in area -> MUST refocus!
        let cupFar = NormalizedRect(x: 0.43, y: 0.43, width: 0.14, height: 0.14)
        let cupCloser = NormalizedRect(x: 0.42, y: 0.42, width: 0.16, height: 0.16)
        XCTAssertTrue(
            SubjectTrackerState.shouldRefreshTrackedAF(previousBox: cupFar, currentBox: cupCloser, elapsedSeconds: 0.25),
            "Z-axis depth approach (cup growing larger at same center) must trigger immediate AF/AE refresh"
        )
        // Stationary cup inside 0.25s throttle should NOT spam refocus
        XCTAssertFalse(
            SubjectTrackerState.shouldRefreshTrackedAF(previousBox: cupFar, currentBox: cupFar, elapsedSeconds: 0.25)
        )
        // Heartbeat at >= 0.75s refreshes focus/metering smoothly even for subtle depth changes
        XCTAssertTrue(
            SubjectTrackerState.shouldRefreshTrackedAF(previousBox: cupFar, currentBox: cupFar, elapsedSeconds: 0.80)
        )
    }

    func testInstanceMaskSeparatesAdjacentBottlesAndThreeTierWrapperSelection() {
        // Build a 100x100 synthetic Vision instanceMask with two side-by-side bottles:
        // Bottle 1 (instance = 1): x in 20...34, y in 30...79
        // Bottle 2 (instance = 2): x in 42...56, y in 25...79
        let w = 100
        let h = 100
        var mask = [UInt8](repeating: 0, count: w * h)
        for y in 30..<80 {
            for x in 20..<35 {
                mask[y * w + x] = 1
            }
        }
        for y in 25..<80 {
            for x in 42..<57 {
                mask[y * w + x] = 2
            }
        }

        // 1. Tap Bottle 1 -> extracts ONLY Bottle 1's tight bounding box (never merges Bottle 2!)
        let bottle1Box = mask.withUnsafeBufferPointer { ptr in
            SubjectTrackerState.extractInstanceBoundingBox(
                maskBytes: ptr.baseAddress!,
                width: w,
                height: h,
                bytesPerRow: w,
                tapBufferPoint: NormalizedPoint(x: 0.27, y: 0.55)
            )
        }
        XCTAssertNotNil(bottle1Box)
        XCTAssertEqual(bottle1Box?.x ?? 0, 0.20, accuracy: 0.03)
        XCTAssertEqual(bottle1Box?.width ?? 0, 0.15, accuracy: 0.04)
        XCTAssertEqual(bottle1Box?.height ?? 0, 0.50, accuracy: 0.05)

        // 2. Tap 2 pixels outside Bottle 2's rim -> edge tolerance still locks cleanly onto Bottle 2!
        let bottle2Box = mask.withUnsafeBufferPointer { ptr in
            SubjectTrackerState.extractInstanceBoundingBox(
                maskBytes: ptr.baseAddress!,
                width: w,
                height: h,
                bytesPerRow: w,
                tapBufferPoint: NormalizedPoint(x: 0.58, y: 0.50)
            )
        }
        XCTAssertNotNil(bottle2Box)
        XCTAssertEqual(bottle2Box?.x ?? 0, 0.42, accuracy: 0.03)
        XCTAssertEqual(bottle2Box?.width ?? 0, 0.15, accuracy: 0.04)

        // 3. Tap empty background far from both bottles -> returns nil
        let bgBox = mask.withUnsafeBufferPointer { ptr in
            SubjectTrackerState.extractInstanceBoundingBox(
                maskBytes: ptr.baseAddress!,
                width: w,
                height: h,
                bytesPerRow: w,
                tapBufferPoint: NormalizedPoint(x: 0.90, y: 0.10)
            )
        }
        XCTAssertNil(bgBox)

        // 4. 3-tier selector: flat snack wrapper (instanceBox == nil) snaps to tightest containing Rectangle!
        let outerTableRect = NormalizedRect(x: 0.05, y: 0.20, width: 0.85, height: 0.65)
        let snackWrapperRect = NormalizedRect(x: 0.60, y: 0.45, width: 0.22, height: 0.16)
        let coarseSaliency = NormalizedRect(x: 0.40, y: 0.30, width: 0.55, height: 0.50)
        let chosenWrapper = SubjectTrackerState.selectBestSegmentedObjectBox(
            at: NormalizedPoint(x: 0.70, y: 0.52),
            instanceBox: nil,
            rectangleBoxes: [outerTableRect, snackWrapperRect],
            salientBoxes: [coarseSaliency]
        )
        XCTAssertEqual(chosenWrapper, snackWrapperRect)

        // 5. refinePinnedTargetBox snaps pinned target cleanly to segmented bottle box
        var tracker = SubjectTrackerState(isEnabled: true)
        _ = tracker.pinTarget(at: NormalizedPoint(x: 0.27, y: 0.55))
        let refined = tracker.refinePinnedTargetBox(bottle1Box!, regionKind: .salientObject)
        XCTAssertEqual(refined?.boundingBox, bottle1Box)
        XCTAssertEqual(refined?.regionKind, .salientObject)
        XCTAssertTrue(tracker.isPinnedCustomTarget)
    }

    func testOrientationAwareDockKitFollowAxesForPortraitAndLandscape() {
        // Portrait: subject at right-top (0.80, 0.25) -> pan RIGHT (>0) & tilt UP (>0)
        let portraitCmd = SubjectTrackerState.computeFollowCommand(
            subjectCenter: NormalizedPoint(x: 0.80, y: 0.25),
            orientation: .portrait
        )
        XCTAssertGreaterThan(portraitCmd.panVelocityDegPerSec, 0)
        XCTAssertGreaterThan(portraitCmd.tiltVelocityDegPerSec, 0)

        // Landscape-Left (Spatial Video mounting on gimbal):
        // Portrait screen +Y (0.80) is physical RIGHT -> pan RIGHT (>0)
        // Portrait screen -X (0.20) is physical UP -> tilt UP (>0)
        let landscapeLeftCmd = SubjectTrackerState.computeFollowCommand(
            subjectCenter: NormalizedPoint(x: 0.20, y: 0.80),
            orientation: .landscapeLeft
        )
        XCTAssertGreaterThan(landscapeLeftCmd.panVelocityDegPerSec, 0)
        XCTAssertGreaterThan(landscapeLeftCmd.tiltVelocityDegPerSec, 0)

        // Landscape-Right: -Y (0.20) is physical RIGHT, +X (0.80) is physical UP
        let landscapeRightCmd = SubjectTrackerState.computeFollowCommand(
            subjectCenter: NormalizedPoint(x: 0.80, y: 0.20),
            orientation: .landscapeRight
        )
        XCTAssertGreaterThan(landscapeRightCmd.panVelocityDegPerSec, 0)
        XCTAssertGreaterThan(landscapeRightCmd.tiltVelocityDegPerSec, 0)
    }

    func testOptInAutoZoomDefaultsOffAndMaintainsAntiHuntingFramingBand() {
        let defaultTracker = SubjectTrackerState()
        XCTAssertFalse(defaultTracker.autoZoomEnabled, "Auto-zoom must default OFF")

        // Subject comfortably framed at 30% height -> returns nil (no zoom hunting)
        let comfortable = NormalizedRect(x: 0.35, y: 0.35, width: 0.26, height: 0.30)
        XCTAssertNil(SubjectTrackerState.computeAutoZoomTarget(currentZoom: 1.0, subjectBox: comfortable, minZoom: 1.0))

        // Far small subject (12%) -> gently nudges zoom IN above 1.0x
        let farSmall = NormalizedRect(x: 0.44, y: 0.44, width: 0.10, height: 0.12)
        let zoomedIn = SubjectTrackerState.computeAutoZoomTarget(currentZoom: 1.0, subjectBox: farSmall, minZoom: 1.0)
        XCTAssertNotNil(zoomedIn)
        XCTAssertGreaterThan(zoomedIn ?? 0, 1.05)
        XCTAssertLessThanOrEqual(zoomedIn ?? 9, 3.0)

        // Close large subject (68%) at 2.0x -> gently pulls zoom OUT, respecting minZoom = 1.0 in 3D mode
        let closeLarge = NormalizedRect(x: 0.16, y: 0.16, width: 0.62, height: 0.68)
        let zoomedOut = SubjectTrackerState.computeAutoZoomTarget(currentZoom: 2.0, subjectBox: closeLarge, minZoom: 1.0)
        XCTAssertNotNil(zoomedOut)
        XCTAssertLessThan(zoomedOut ?? 9, 1.95)
        XCTAssertGreaterThanOrEqual(zoomedOut ?? 0, 1.0)

        // Close large subject at 1.0x in 2D mode (minZoom = 0.5) -> can pull out toward 0.5x Ultra-Wide
        let zoomedOut2D = SubjectTrackerState.computeAutoZoomTarget(currentZoom: 1.0, subjectBox: closeLarge, minZoom: 0.5)
        XCTAssertNotNil(zoomedOut2D)
        XCTAssertLessThan(zoomedOut2D ?? 9, 0.95)
        XCTAssertGreaterThanOrEqual(zoomedOut2D ?? 0, 0.5)
    }

    func testMultiInstanceHintExtractionAndTapLockResistsHijack() {
        // Synthetic 100x100 mask with a plushie (id=1), bottle (id=2), and snack package (id=3)
        let w = 100
        let h = 100
        var mask = [UInt8](repeating: 0, count: w * h)
        for y in 20..<55 { for x in 10..<35 { mask[y * w + x] = 1 } }
        for y in 30..<80 { for x in 45..<60 { mask[y * w + x] = 2 } }
        for y in 55..<85 { for x in 70..<92 { mask[y * w + x] = 3 } }

        let hints = mask.withUnsafeBufferPointer { ptr in
            SubjectTrackerState.extractAllInstanceBoundingBoxes(
                maskBytes: ptr.baseAddress!,
                width: w,
                height: h,
                bytesPerRow: w,
                maxInstances: 5
            )
        }
        XCTAssertEqual(hints.count, 3, "Must extract all 3 distinct foreground object hint boxes")

        var tracker = SubjectTrackerState(isEnabled: true)
        let hintSubjects = hints.enumerated().map { idx, rect in
            DetectedSubject(
                id: "object-hint-\(idx)",
                category: .face,
                regionKind: .salientObject,
                boundingBox: rect,
                confidence: 0.86,
                label: "Object"
            )
        }
        _ = tracker.ingest(detections: hintSubjects)
        XCTAssertEqual(tracker.detectedSubjects.count, 3)

        // Tap on the bottle hint box (x=0.52, y=0.55) -> locks onto bottle and marks isPinnedCustomTarget = true
        let locked = tracker.pinTarget(at: NormalizedPoint(x: 0.52, y: 0.55))
        XCTAssertEqual(locked.regionKind, .salientObject)
        XCTAssertTrue(tracker.isUserPinned)
        XCTAssertTrue(tracker.isPinnedCustomTarget)

        // Even when an unrelated face appears on the next frame, lock stays strictly on the tapped bottle!
        let distractingFace = DetectedSubject(
            id: "human-face-0",
            category: .face,
            regionKind: .humanFace,
            boundingBox: NormalizedRect(x: 0.05, y: 0.05, width: 0.12, height: 0.12),
            confidence: 0.99,
            label: "Face"
        )
        _ = tracker.ingest(detections: [distractingFace])
        XCTAssertEqual(tracker.activeTarget?.id, locked.id)
    }
}
