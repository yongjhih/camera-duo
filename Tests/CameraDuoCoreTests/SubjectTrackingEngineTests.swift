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
        let cmd = tracker.updatePinnedObjectBox(movedBox, confidence: 0.89, applySmoothing: false)
        XCTAssertEqual(tracker.activeTarget?.boundingBox, movedBox)
        XCTAssertNotNil(cmd)
        // Object is left of center (0.34 < 0.50) -> gimbal pans left (negative velocity)
        XCTAssertLessThan(cmd?.panVelocityDegPerSec ?? 1, 0)

        // Micro-jitter below deadband (<0.7% center, <1.5% size) must hold rock-steady with ZERO vibration
        let jittered = NormalizedRect(x: 0.253, y: 0.302, width: 0.182, height: 0.141)
        _ = tracker.updatePinnedObjectBox(jittered, confidence: 0.89, applySmoothing: true)
        XCTAssertEqual(tracker.activeTarget?.boundingBox, movedBox)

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

        // Group Center-Stage behavior: second person enters near the right edge while zoomed at 2.0x -> smoothly zooms OUT!
        let mainPerson = NormalizedRect(x: 0.25, y: 0.30, width: 0.22, height: 0.32)
        let friendEntering = DetectedSubject(
            id: "friend-1",
            category: .face,
            regionKind: .humanFace,
            boundingBox: NormalizedRect(x: 0.80, y: 0.32, width: 0.16, height: 0.22),
            confidence: 0.92,
            label: "Face"
        )
        let groupZoomOut = SubjectTrackerState.computeAutoZoomTarget(
            currentZoom: 2.0,
            subjectBox: mainPerson,
            otherSubjects: [friendEntering],
            minZoom: 0.5
        )
        XCTAssertNotNil(groupZoomOut, "When a second character enters near frame edge, Auto-Zoom must widen to fit everyone")
        XCTAssertLessThan(groupZoomOut ?? 9.0, 1.90)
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

        // Re-tapping a brand-new area while already pinned must NOT get sucked back to the old bottle!
        let retapped = tracker.pinTarget(at: NormalizedPoint(x: 0.78, y: 0.22))
        XCTAssertEqual(retapped.id, SubjectTrackerState.pinnedCustomTargetID)
        XCTAssertEqual(retapped.center.x, 0.78, accuracy: 0.01)
        XCTAssertEqual(retapped.center.y, 0.22, accuracy: 0.01)
    }

    func testDockKitManualMotionOverrideDetectionIgnoresLagAndCatchesJoystick() {
        // 1. Stationary command (0, 0) + user twists gimbal or pushes joystick -> TRUE
        XCTAssertTrue(DockKitGimbalState.isManualMotionOverride(
            commandedPitchRad: 0, commandedYawRad: 0,
            actualPitchRad: 0, actualYawRad: 0.35
        ))
        // 2. Stationary command + tiny sensor noise (0.05 rad/s) -> FALSE
        XCTAssertFalse(DockKitGimbalState.isManualMotionOverride(
            commandedPitchRad: 0, commandedYawRad: 0,
            actualPitchRad: 0.04, actualYawRad: -0.05
        ))
        // 3. Active follow commanding +0.40 rad/s while motor is ramping up at +0.20 rad/s -> FALSE (normal lag!)
        XCTAssertFalse(DockKitGimbalState.isManualMotionOverride(
            commandedPitchRad: 0.0, commandedYawRad: 0.40,
            actualPitchRad: 0.0, actualYawRad: 0.20
        ))
        // 4. Active follow commanding +0.40 rad/s, user pushes joystick OPPOSITE at -0.30 rad/s -> TRUE!
        XCTAssertTrue(DockKitGimbalState.isManualMotionOverride(
            commandedPitchRad: 0.0, commandedYawRad: 0.40,
            actualPitchRad: 0.0, actualYawRad: -0.30
        ))
        // 5. Active follow commanding +0.30 rad/s, user cranks joystick fast at +1.10 rad/s -> TRUE!
        XCTAssertTrue(DockKitGimbalState.isManualMotionOverride(
            commandedPitchRad: 0.0, commandedYawRad: 0.30,
            actualPitchRad: 0.0, actualYawRad: 1.10
        ))
    }

    func testSmallFigurineAntiBreathingAndSilkyAutoZoomPrecision() {
        // 1. Small figurine box (9% x 11%): oscillating +/-3% width/height while moving across frame
        //    must track position snappily WITHOUT breathing size!
        let start = NormalizedRect(x: 0.45, y: 0.45, width: 0.09, height: 0.11)
        let movedSlightlyNoisySize = NormalizedRect(x: 0.51, y: 0.48, width: 0.12, height: 0.14)
        let smoothed = SubjectTrackerState.smoothBoundingBox(previous: start, incoming: movedSlightlyNoisySize)
        XCTAssertGreaterThan(smoothed.center.x, start.center.x + 0.025, "Position must snap tightly to moving figurine")
        XCTAssertEqual(smoothed.width, start.width, accuracy: 0.0001, "Size delta < 4.5% must hold exact width (zero breathing)")
        XCTAssertEqual(smoothed.height, start.height, accuracy: 0.0001, "Size delta < 4.5% must hold exact height (zero breathing)")

        // 2. Spurious huge jump (e.g. hand merges behind figurine 3x larger) -> heavily damped by 0.08!
        let handBlowup = NormalizedRect(x: 0.40, y: 0.40, width: 0.27, height: 0.30)
        let damped = SubjectTrackerState.smoothBoundingBox(previous: start, incoming: handBlowup)
        XCTAssertLessThan(damped.width, start.width + 0.02, "Spurious blowup must be heavily damped so box never pulses big")

        // 3. Silky Auto-Zoom emits smooth fine-grained (0.01) targets instead of coarse stepped jumps
        let smallFigurineBox = NormalizedRect(x: 0.44, y: 0.43, width: 0.12, height: 0.14)
        let zoomTarget = SubjectTrackerState.computeAutoZoomTarget(
            currentZoom: 1.0,
            subjectBox: smallFigurineBox,
            otherSubjects: [],
            minZoom: 0.5,
            maxZoom: 3.0
        )
        XCTAssertNotNil(zoomTarget)
        XCTAssertGreaterThan(zoomTarget ?? 0, 1.04)
        XCTAssertLessThanOrEqual(zoomTarget ?? 9, 2.0, "Auto-zoom target should stay well-clamped for continuous cinema ramp")
    }

    func testZoomedROICropMappingAndHardAntiInflationScaleLock() {
        // 1. Center ROI crop + mapping back to full buffer
        let roi = SubjectTrackerState.roiPatchRect(around: NormalizedPoint(x: 0.50, y: 0.50), patchScale: 0.38)
        XCTAssertEqual(roi.x, 0.31, accuracy: 0.0001)
        XCTAssertEqual(roi.y, 0.31, accuracy: 0.0001)
        XCTAssertEqual(roi.width, 0.38, accuracy: 0.0001)

        // Small figurine occupying center 25% of the zoomed ROI -> ~9.5% of full frame!
        let roiFigurine = NormalizedRect(x: 0.375, y: 0.375, width: 0.25, height: 0.25)
        let fullFigurine = SubjectTrackerState.mapROIBoxToFullBuffer(roiFigurine, roiPatch: roi)
        XCTAssertEqual(fullFigurine.center.x, 0.50, accuracy: 0.001)
        XCTAssertEqual(fullFigurine.center.y, 0.50, accuracy: 0.001)
        XCTAssertEqual(fullFigurine.width, 0.095, accuracy: 0.001)
        XCTAssertEqual(fullFigurine.height, 0.095, accuracy: 0.001)

        // Edge tap clamps ROI cleanly inside [0, 1] without shrinking patchScale
        let edgeROI = SubjectTrackerState.roiPatchRect(around: NormalizedPoint(x: 0.04, y: 0.96), patchScale: 0.38)
        XCTAssertEqual(edgeROI.x, 0.0, accuracy: 0.0001)
        XCTAssertEqual(edgeROI.y, 0.62, accuracy: 0.0001)
        XCTAssertEqual(edgeROI.width, 0.38, accuracy: 0.0001)

        // 2. Hard Anti-Inflation Scale Lock: KCF tries to self-inflate 2.5x onto desk -> clamped & triggers re-seed!
        let locked = (width: 0.095, height: 0.11)
        let bloatedRaw = NormalizedRect(x: 0.42, y: 0.38, width: 0.24, height: 0.28)
        let result = SubjectTrackerState.clampTrackedTemplateBox(raw: bloatedRaw, lockedSize: locked)
        XCTAssertTrue(result.didExceedInflationLimit, "2.5x KCF bloat MUST trigger immediate clean re-seed")
        XCTAssertEqual(result.box.center.x, bloatedRaw.center.x, accuracy: 0.001, "Center must stay responsive")
        XCTAssertEqual(result.box.center.y, bloatedRaw.center.y, accuracy: 0.001)
        XCTAssertLessThanOrEqual(result.box.width, locked.width * 1.15, "Width MUST NEVER self-inflate")
        XCTAssertLessThanOrEqual(result.box.height, locked.height * 1.15, "Height MUST NEVER self-inflate")

        // 3. 4-tier selector prefers tight zoomed-ROI contour over giant desk saliency blob!
        let tap = NormalizedPoint(x: 0.50, y: 0.50)
        let tightContour = NormalizedRect(x: 0.46, y: 0.45, width: 0.08, height: 0.10)
        let giantDeskSaliency = NormalizedRect(x: 0.15, y: 0.20, width: 0.70, height: 0.60)
        let picked = SubjectTrackerState.selectBestSegmentedObjectBox(
            at: tap,
            instanceBox: nil,
            rectangleBoxes: [],
            roiContourBoxes: [tightContour],
            salientBoxes: [giantDeskSaliency]
        )
        XCTAssertEqual(picked, tightContour)

        // Even with NO contour, giant 42% saliency blob is rejected (>0.28 cap) instead of swallowing the desk!
        let rejectedGiant = SubjectTrackerState.selectBestSegmentedObjectBox(
            at: tap,
            instanceBox: nil,
            rectangleBoxes: [],
            roiContourBoxes: [],
            salientBoxes: [giantDeskSaliency]
        )
        XCTAssertNil(rejectedGiant)
    }

    func testPinnedObjectHintIsNeverHijackedByCategoryIngestOrGiantDeskBlob() {
        var tracker = SubjectTrackerState(isEnabled: true)
        // 1. Pre-tap hint boxes: a small figurine hint + a giant 40% desk blob
        let smallFigurineHint = DetectedSubject(
            id: "object-hint-0",
            category: .face,
            regionKind: .salientObject,
            boundingBox: NormalizedRect(x: 0.45, y: 0.45, width: 0.10, height: 0.12),
            confidence: 0.86,
            label: "Object"
        )
        let giantDeskHint = DetectedSubject(
            id: "object-hint-1",
            category: .face,
            regionKind: .salientObject,
            boundingBox: NormalizedRect(x: 0.05, y: 0.40, width: 0.70, height: 0.55),
            confidence: 0.86,
            label: "Object"
        )
        _ = tracker.ingest(detections: [smallFigurineHint, giantDeskHint])

        // Tapping the small figurine locks onto it
        let locked = tracker.pinTarget(at: NormalizedPoint(x: 0.50, y: 0.51))
        XCTAssertEqual(locked.id, "object-hint-0")
        XCTAssertTrue(tracker.isUserPinned)

        // 0.55s later, object-hint-0 disappears from category ingest while a giant human-body appears in bottom-left!
        // ingest() MUST NEVER hijack the user's pinned object-hint-0!
        let bottomLeftBody = DetectedSubject(
            id: "human-body-0",
            category: .face,
            regionKind: .humanBody,
            boundingBox: NormalizedRect(x: 0.02, y: 0.50, width: 0.45, height: 0.48),
            confidence: 0.95,
            label: "Person"
        )
        _ = tracker.ingest(detections: [bottomLeftBody])
        XCTAssertEqual(tracker.activeTarget?.id, "object-hint-0", "Pinned object-hint MUST NEVER be hijacked by unrelated category detections!")
        XCTAssertEqual(tracker.activeTarget?.boundingBox, smallFigurineHint.boundingBox)

        // Re-tapping inside ONLY the giant 38.5% desk blob (outside smallFigurineHint) must NOT lock onto giantDeskHint —
        // it must create a compact 0.11x0.11 custom target ready for 2.6x zoomed ROI segmentation!
        _ = tracker.ingest(detections: [giantDeskHint])
        let retappedSmall = tracker.pinTarget(at: NormalizedPoint(x: 0.25, y: 0.70))
        XCTAssertEqual(retappedSmall.id, SubjectTrackerState.pinnedCustomTargetID)
        XCTAssertEqual(retappedSmall.boundingBox.width, 0.11, accuracy: 0.001)
    }

    func testNoForcedTagWhenNoFacePresentAndPassiveObjectHintsNeverAutoLock() {
        var tracker = SubjectTrackerState(isEnabled: true, enabledCategories: [.face])
        let passiveDeskHint = DetectedSubject(
            id: "object-hint-0",
            category: .face,
            regionKind: .salientObject,
            boundingBox: NormalizedRect(x: 0.40, y: 0.40, width: 0.14, height: 0.14),
            confidence: 0.86,
            label: "Object"
        )
        let cmd = tracker.ingest(detections: [passiveDeskHint])
        XCTAssertNil(tracker.activeTarget, "Passive object hints must NEVER auto-lock when no real face is present!")
        XCTAssertNil(cmd, "Gimbal must stay still when no face is found")
        // Passive hint is still available in detectedSubjects if the user explicitly taps it
        XCTAssertEqual(tracker.detectedSubjects.count, 1)
    }

    func testHybridNeuralForegroundReIDRescuesPlushieFromMergedHandInstance() {
        // 1. Appearance signature distinguishes white+blue plushie from warm skin hand and dark laptop
        func makeSolidPatch(r1: UInt8, g1: UInt8, b1: UInt8, r2: UInt8, g2: UInt8, b2: UInt8) -> SubjectAppearanceSignature {
            let side = 16
            var rgba = [UInt8](repeating: 255, count: side * side * 4)
            for y in 0..<side {
                for x in 0..<side {
                    let i = (y * side + x) * 4
                    let useFirst = (x < side / 2)
                    rgba[i] = useFirst ? r1 : r2
                    rgba[i + 1] = useFirst ? g1 : g2
                    rgba[i + 2] = useFirst ? b1 : b2
                }
            }
            return rgba.withUnsafeBufferPointer { ptr in
                SubjectAppearanceSignature.extract(rgbaBytes: ptr.baseAddress!, width: side, height: side, bytesPerRow: side * 4)
            }
        }
        let plushieRef = makeSolidPatch(r1: 235, g1: 235, b1: 238, r2: 30, g2: 95, b2: 195) // white + blue jersey
        let plushieRotated = makeSolidPatch(r1: 28, g1: 92, b1: 190, r2: 230, g2: 232, b2: 235) // rotated 180 deg!
        let handPatch = makeSolidPatch(r1: 195, g1: 145, b1: 118, r2: 175, g2: 125, b2: 98) // warm skin tone
        let laptopPatch = makeSolidPatch(r1: 42, g1: 44, b1: 48, r2: 75, g2: 78, b2: 82) // dark gray laptop

        XCTAssertGreaterThan(plushieRef.similarity(to: plushieRotated), 0.92, "Color signature must be rotation-invariant!")
        XCTAssertLessThan(plushieRef.similarity(to: handPatch), 0.35, "Warm hand must score low against white+blue plushie")
        XCTAssertLessThan(plushieRef.similarity(to: laptopPatch), 0.35, "Dark laptop must score low against white+blue plushie")

        // 2. When ForegroundInstanceMask merges hand + plushie into a wide (0.00, 0.01, 1.00 x 0.33) blob,
        //    generateForegroundReIDProposalBoxes MUST slide locked-size sub-windows across the blob!
        let mergedHandAndPlushie = NormalizedRect(x: 0.00, y: 0.01, width: 1.00, height: 0.33)
        let lastBox = NormalizedRect(x: 0.02, y: 0.22, width: 0.56, height: 0.28)
        let proposals = SubjectTrackerState.generateForegroundReIDProposalBoxes(
            foregroundInstances: [mergedHandAndPlushie],
            lockedSize: (width: 0.56, height: 0.28),
            lastKnownBox: lastBox
        )
        XCTAssertGreaterThanOrEqual(proposals.count, 3, "Merged hand+plushie blob must generate sliding sub-windows")
        XCTAssertTrue(proposals.contains(where: { $0.x >= 0.40 }), "Must propose right-side sub-window over plushie")

        // 3. Hybrid Re-ID selector picks the right-side plushie sub-window over the left-side hand!
        let handCand = HybridReIDCandidate(
            box: NormalizedRect(x: 0.00, y: 0.03, width: 0.56, height: 0.28),
            colorSimilarity: 0.17,
            featureDistance: 0.92,
            isForegroundInstance: true
        )
        let plushieCand = HybridReIDCandidate(
            box: NormalizedRect(x: 0.44, y: 0.03, width: 0.56, height: 0.28),
            colorSimilarity: 0.72,
            featureDistance: 0.45,
            isForegroundInstance: true
        )
        let match = SubjectTrackerState.selectBestHybridReIDMatch(
            candidates: [handCand, plushieCand],
            lastKnownBox: lastBox,
            baselineBox: lastBox
        )
        XCTAssertEqual(match?.candidate.box, plushieCand.box, "Must rescue the plushie instead of snapping to hand")
        XCTAssertGreaterThan(match?.score ?? 0, 0.65)
    }

    func testViTTrackOcclusionGateBlocksForegroundPassThroughHijackAndRecoversInstantly() {
        let lockedSize = (width: 0.30, height: 0.28)
        let lastBox = NormalizedRect(x: 0.35, y: 0.35, width: 0.30, height: 0.28)

        // 1. Steady tracking on plushie -> locked cleanly
        let steady = ViTTrackOcclusionGate.evaluate(
            rawConfidence: 0.92,
            hanningConfidence: 0.89,
            colorSimilarity: 0.78,
            rawBox: NormalizedRect(x: 0.37, y: 0.36, width: 0.31, height: 0.29),
            lastVerifiedBox: lastBox,
            lockedSize: lockedSize,
            isCurrentlyOccluded: false
        )
        guard case .locked(let steadyBox, let steadyConf) = steady else {
            return XCTFail("Expected steady plushie frame to stay locked")
        }
        XCTAssertGreaterThan(steadyConf, 0.85)
        XCTAssertEqual(steadyBox.width, 0.30, accuracy: 0.04)

        // 2. Foreground hand sweeps in front (drops transformer confidence to 0.22) -> occluded (freeze!)
        let fullOcclusion = ViTTrackOcclusionGate.evaluate(
            rawConfidence: 0.22,
            hanningConfidence: 0.20,
            colorSimilarity: 0.18,
            rawBox: NormalizedRect(x: 0.42, y: 0.35, width: 0.45, height: 0.40),
            lastVerifiedBox: lastBox,
            lockedSize: lockedSize,
            isCurrentlyOccluded: false
        )
        XCTAssertEqual(fullOcclusion, .occluded, "Low ViTTrack confidence during foreground sweep must freeze as occluded")

        // 3. Foreground hand gets medium false score (0.50) with low color similarity (0.19) -> blocked from hijacking!
        let handHijack = ViTTrackOcclusionGate.evaluate(
            rawConfidence: 0.50,
            hanningConfidence: 0.45,
            colorSimilarity: 0.19,
            rawBox: NormalizedRect(x: 0.50, y: 0.35, width: 0.32, height: 0.30),
            lastVerifiedBox: lastBox,
            lockedSize: lockedSize,
            isCurrentlyOccluded: false
        )
        XCTAssertEqual(handHijack, .occluded, "Passing foreground hand with mismatched appearance must NEVER hijack lock")

        // 4. Foreground clears -> plushie re-emerges slightly shifted with high confidence & matching color -> instant re-lock!
        let recovered = ViTTrackOcclusionGate.evaluate(
            rawConfidence: 0.76,
            hanningConfidence: 0.62,
            colorSimilarity: 0.74,
            rawBox: NormalizedRect(x: 0.44, y: 0.32, width: 0.30, height: 0.28),
            lastVerifiedBox: lastBox,
            lockedSize: lockedSize,
            isCurrentlyOccluded: true
        )
        guard case .locked(let recBox, _) = recovered else {
            return XCTFail("Must instantly re-lock once foreground occluder clears")
        }
        XCTAssertGreaterThan(recBox.x, lastBox.x)

        // 5. Hand-exclusion filter strips proposals overlapping a passing hand while keeping the plushie proposal
        let handProp = NormalizedRect(x: 0.02, y: 0.03, width: 0.40, height: 0.28)
        let plushProp = NormalizedRect(x: 0.48, y: 0.03, width: 0.44, height: 0.28)
        let detectedHand = NormalizedRect(x: 0.00, y: 0.02, width: 0.42, height: 0.30)
        let kept = SubjectTrackerState.filterHandExcludedProposals(
            proposals: [handProp, plushProp],
            handBoxes: [detectedHand]
        )
        XCTAssertEqual(kept, [plushProp], "Hand-exclusion must remove passing/holding hand proposal and keep plushie")

        // 6. 4% outlier trim strips thin stray clear-bag edges while preserving the whole plushie body!
        let mw = 100, mh = 100
        var plushMask = [UInt8](repeating: 0, count: mw * mh)
        // Main whole plushie body: x=18..76, y=32..68 (58x36 = 2088 px)
        for y in 32..<68 {
            for x in 18..<76 { plushMask[y * mw + x] = 1 }
        }
        // Thin stray bag edge pixels at x=0..4 and x=95..99 (~30 px total, < 2%)
        for y in 45..<51 {
            for x in 0..<4 { plushMask[y * mw + x] = 1 }
            for x in 96..<100 { plushMask[y * mw + x] = 1 }
        }
        let trimmedBox = plushMask.withUnsafeBufferPointer { ptr in
            SubjectTrackerState.extractInstanceBoundingBox(
                maskBytes: ptr.baseAddress!,
                width: mw,
                height: mh,
                bytesPerRow: mw,
                tapBufferPoint: NormalizedPoint(x: 0.48, y: 0.50),
                outlierTrimPercent: 4
            )
        }
        XCTAssertNotNil(trimmedBox)
        XCTAssertLessThan(trimmedBox?.width ?? 1.0, 0.68, "4% outlier trim must strip thin clear-bag tails")
        XCTAssertGreaterThan(trimmedBox?.width ?? 0.0, 0.50, "4% outlier trim must keep the whole plushie body, not just face")

        // 7. Border-clipped plushie at physical gimbal pitch stop (y=0.00, height shrunk to 32% of lockedSize) stays locked!
        let edgeClipped = ViTTrackOcclusionGate.evaluate(
            rawConfidence: 0.68,
            hanningConfidence: 0.55,
            colorSimilarity: 0.65,
            rawBox: NormalizedRect(x: 0.36, y: 0.00, width: 0.28, height: 0.10),
            lastVerifiedBox: NormalizedRect(x: 0.36, y: 0.05, width: 0.30, height: 0.28),
            lockedSize: (width: 0.30, height: 0.28),
            isCurrentlyOccluded: false
        )
        guard case .locked = edgeClipped else {
            return XCTFail("Partially visible border-clipped target at gimbal pitch stop must stay locked")
        }

        // 8. Pitch velocity ramps briskly near top/bottom edges so vertical motion doesn't outrun the gimbal
        let topEdgeFollow = SubjectTrackerState.computeFollowCommand(
            subjectCenter: NormalizedPoint(x: 0.50, y: 0.12),
            maxVelocityDegPerSec: 58.0,
            orientation: .portrait
        )
        XCTAssertGreaterThan(topEdgeFollow.tiltVelocityDegPerSec, 45.0, "Edge tilt speed must ramp briskly to keep up with vertical motion")

        // 9. Hand-severing BFS separates a warm skin forearm/fingers holding a white+blue plushie!
        let gw = 64, gh = 64
        var fgMask = [UInt8](repeating: 0, count: gw * gh)
        var rgba = [UInt8](repeating: 255, count: gw * gh * 4)
        for y in 0..<gh {
            for x in 0..<gw {
                let o = (y * gw + x) * 4
                // Arm/hand above (y=8..28, x=14..48) in warm skin tone, touching plushie below (y=29..46, x=10..50)
                if y >= 8 && y <= 28 && x >= 14 && x <= 48 {
                    fgMask[y * gw + x] = 1
                    rgba[o] = 195; rgba[o + 1] = 142; rgba[o + 2] = 115 // human skin
                } else if y >= 29 && y <= 46 && x >= 10 && x <= 50 {
                    fgMask[y * gw + x] = 1
                    rgba[o] = 235; rgba[o + 1] = 238; rgba[o + 2] = 245 // white plushie
                } else {
                    rgba[o] = 60; rgba[o + 1] = 62; rgba[o + 2] = 65 // background desk
                }
            }
        }
        let severed = fgMask.withUnsafeBufferPointer { mPtr in
            rgba.withUnsafeBufferPointer { rPtr in
                SubjectTrackerState.extractHandSeparatedInstanceBox(
                    maskBytes: mPtr.baseAddress!,
                    maskWidth: gw,
                    maskHeight: gh,
                    maskBytesPerRow: gw,
                    rgbaBytes: rPtr.baseAddress!,
                    rgbaWidth: gw,
                    rgbaHeight: gh,
                    rgbaBytesPerRow: gw * 4,
                    tapBufferPoint: NormalizedPoint(x: 0.45, y: 0.58)
                )
            }
        }
        XCTAssertNotNil(severed)
        XCTAssertGreaterThan(severed?.y ?? 0, 0.38, "Hand-severing BFS must detach the holding arm/hand above the plushie!")
        XCTAssertLessThan(severed?.height ?? 1.0, 0.40, "Box height must hug only the plushie, not the holding arm!")

        // 10. Distant zoo animal (~3% x 3% of frame) is accepted by extractInstanceBoundingBox & selectBestSegmentedObjectBox
        var zooMask = [UInt8](repeating: 0, count: 100 * 100)
        for y in 48..<51 { for x in 48..<51 { zooMask[y * 100 + x] = 1 } } // 3% x 3% = 0.0009 area
        let distantAnimal = zooMask.withUnsafeBufferPointer { ptr in
            SubjectTrackerState.extractInstanceBoundingBox(
                maskBytes: ptr.baseAddress!,
                width: 100,
                height: 100,
                bytesPerRow: 100,
                tapBufferPoint: NormalizedPoint(x: 0.49, y: 0.49)
            )
        }
        XCTAssertNotNil(distantAnimal, "Distant 3%x3% zoo animal must not be filtered out by minimum area threshold")

        // 11. Cinematic CNObjectTracker + Hand-Severed Mask fusion:
        //     (a) Mid-distance handheld plushie: CNObjectTracker returns exact (0.54,0.52 0.30x0.13) without arm/shirt,
        //         while mask bled vertically (0.36x0.31) -> prefers crisp Cinematic box!
        let midCN = NormalizedRect(x: 0.54, y: 0.52, width: 0.30, height: 0.13)
        let midMaskWithShirt = NormalizedRect(x: 0.52, y: 0.32, width: 0.36, height: 0.31)
        XCTAssertEqual(
            SubjectTrackerState.fuseCinematicAndMaskBox(cinematicBox: midCN, cinematicConfidence: 0.835, maskBox: midMaskWithShirt),
            midCN,
            "Mid-distance handheld plushie must pick crisp Cinematic box over taller background-bleeding mask"
        )
        //     (b) Close-up plushie: CNObjectTracker locked on face (0.20x0.20) inside clean same-height whole-plushie mask (0.59x0.20)
        //         -> expands to whole plushie!
        let closeCNHead = NormalizedRect(x: 0.41, y: 0.37, width: 0.20, height: 0.20)
        let closeMaskWholePlushie = NormalizedRect(x: 0.08, y: 0.41, width: 0.59, height: 0.20)
        XCTAssertEqual(
            SubjectTrackerState.fuseCinematicAndMaskBox(cinematicBox: closeCNHead, cinematicConfidence: 0.966, maskBox: closeMaskWholePlushie),
            closeMaskWholePlushie,
            "Close-up plushie must expand face-only Cinematic box to clean same-height whole-plushie mask"
        )
    }

    func testCinematicTrackingGateAndResponsiveScaleSmoothing() {
        let initialBox = NormalizedRect(x: 0.40, y: 0.37, width: 0.15, height: 0.31)

        // 1. Healthy CNObjectTracker frame -> locked with reset lowColorStreak
        let ok = CinematicTrackingGate.evaluatePrimary(
            predictedBox: NormalizedRect(x: 0.45, y: 0.40, width: 0.18, height: 0.33),
            confidence: 0.85,
            colorSimilarity: 0.92,
            previousLowColorStreak: 1,
            initialArea: initialBox.area
        )
        if case let .locked(box, conf, streak) = ok {
            XCTAssertEqual(box.width, 0.18, accuracy: 0.001)
            XCTAssertEqual(conf, 0.85, accuracy: 0.001)
            XCTAssertEqual(streak, 0)
        } else {
            XCTFail("Expected locked verdict, got \(ok)")
        }

        // 2. Nil / NaN / low-confidence CNObjectTracker frame -> cleanly dropped
        XCTAssertEqual(
            CinematicTrackingGate.evaluatePrimary(
                predictedBox: nil,
                confidence: nil,
                colorSimilarity: nil,
                previousLowColorStreak: 0,
                initialArea: initialBox.area
            ),
            .dropped
        )
        XCTAssertEqual(
            CinematicTrackingGate.evaluatePrimary(
                predictedBox: initialBox,
                confidence: Double.nan,
                colorSimilarity: 0.90,
                previousLowColorStreak: 0,
                initialArea: initialBox.area
            ),
            .dropped
        )

        // 3. Background yellow-shirt drift: 2 transient frames tolerated, 3rd consecutive low-color frame -> hijacked!
        let transient = CinematicTrackingGate.evaluatePrimary(
            predictedBox: initialBox,
            confidence: 0.72,
            colorSimilarity: 0.32,
            previousLowColorStreak: 1,
            initialArea: initialBox.area
        )
        if case let .locked(_, _, streak) = transient {
            XCTAssertEqual(streak, 2)
        } else {
            XCTFail("Expected transient low-color frame to increment streak to 2")
        }
        XCTAssertEqual(
            CinematicTrackingGate.evaluatePrimary(
                predictedBox: initialBox,
                confidence: 0.72,
                colorSimilarity: 0.32,
                previousLowColorStreak: 2,
                initialArea: initialBox.area
            ),
            .hijacked
        )

        // 4. Reacquire gate: accepts distant plushie (vit 0.45 + color 0.85) & close plushie (vit 0.56 + color 0.67),
        //    strictly rejects background yellow cup/shirt (low color or low ViT)!
        XCTAssertTrue(CinematicTrackingGate.shouldAcceptReacquire(vitConfidence: 0.45, colorSimilarity: 0.85))
        XCTAssertTrue(CinematicTrackingGate.shouldAcceptReacquire(vitConfidence: 0.56, colorSimilarity: 0.67))
        XCTAssertFalse(CinematicTrackingGate.shouldAcceptReacquire(vitConfidence: 0.58, colorSimilarity: 0.35))
        XCTAssertFalse(CinematicTrackingGate.shouldAcceptReacquire(vitConfidence: 0.38, colorSimilarity: 0.85))

        // 5. Responsive Z-depth scaling for Apple CNObjectTracker tracks approach/retreat immediately
        let pulledBack = NormalizedRect(x: 0.43, y: 0.40, width: 0.10, height: 0.21)
        let responsive = SubjectTrackerState.smoothBoundingBox(
            previous: initialBox,
            incoming: pulledBack,
            responsiveScale: true
        )
        XCTAssertLessThan(responsive.width, initialBox.width - 0.015, "Responsive Z-depth scaling must shrink promptly")
        XCTAssertLessThan(responsive.height, initialBox.height - 0.030, "Responsive Z-depth scaling must shrink height promptly")

        // 6. Structural ViTTrack audit catches background drift even on neutral/similar-brightness backgrounds
        //    (a) Aligned strong ViT -> confirmed
        XCTAssertEqual(
            CinematicTrackingGate.evaluateStructuralAudit(
                cnBox: initialBox,
                vitBox: NormalizedRect(x: 0.41, y: 0.38, width: 0.15, height: 0.30),
                vitConfidence: 0.76,
                vitColorSimilarity: 0.91,
                previousFailStreak: 0
            ),
            .confirmed
        )
        //    (b) CN drifted onto yellow shirt while ViT clearly sees the real plushie nearby -> selfHeal!
        let driftedShirt = NormalizedRect(x: 0.12, y: 0.48, width: 0.18, height: 0.32)
        let realPlushie = NormalizedRect(x: 0.58, y: 0.44, width: 0.16, height: 0.31)
        XCTAssertEqual(
            CinematicTrackingGate.evaluateStructuralAudit(
                cnBox: driftedShirt,
                vitBox: realPlushie,
                vitConfidence: 0.72,
                vitColorSimilarity: 0.88,
                previousFailStreak: 0
            ),
            .selfHeal(correctedBox: realPlushie, confidence: 0.72)
        )
        //    (c) CN stuck on plain wall/desk (low ViT 0.21) -> immediate hijacked!
        XCTAssertEqual(
            CinematicTrackingGate.evaluateStructuralAudit(
                cnBox: driftedShirt,
                vitBox: driftedShirt,
                vitConfidence: 0.21,
                vitColorSimilarity: 0.52,
                previousFailStreak: 0
            ),
            .hijacked
        )

        // 7. Re-acquire temporal confirmation: borderline match requires 2 consistent frames; high conf wakes in 1!
        let cand1 = NormalizedRect(x: 0.30, y: 0.40, width: 0.12, height: 0.24)
        let cand2 = NormalizedRect(x: 0.32, y: 0.41, width: 0.12, height: 0.24)
        XCTAssertEqual(
            CinematicTrackingGate.evaluateReacquireConfirmation(
                candidateBox: cand1,
                vitConfidence: 0.56,
                colorSimilarity: 0.68,
                previousPendingBox: nil
            ),
            .pendingConfirmation(box: cand1)
        )
        XCTAssertEqual(
            CinematicTrackingGate.evaluateReacquireConfirmation(
                candidateBox: cand2,
                vitConfidence: 0.56,
                colorSimilarity: 0.68,
                previousPendingBox: cand1
            ),
            .wake(box: cand2, confidence: 0.56)
        )
        XCTAssertEqual(
            CinematicTrackingGate.evaluateReacquireConfirmation(
                candidateBox: cand1,
                vitConfidence: 0.71,
                colorSimilarity: 0.84,
                previousPendingBox: nil
            ),
            .wake(box: cand1, confidence: 0.71)
        )

        // 8. Strict findObject snap guard rejects huge background chair box expanding a clean plushie re-acquire!
        let hugeBackgroundChair = NormalizedRect(x: 0.22, y: 0.25, width: 0.42, height: 0.52)
        XCTAssertFalse(
            CinematicTrackingGate.shouldUseFindObjectSnap(
                snapBox: hugeBackgroundChair,
                snapConfidence: 0.70,
                snapColorSimilarity: 0.60,
                vitCandidateBox: cand1
            )
        )
        XCTAssertTrue(
            CinematicTrackingGate.shouldUseFindObjectSnap(
                snapBox: NormalizedRect(x: 0.29, y: 0.39, width: 0.13, height: 0.25),
                snapConfidence: 0.78,
                snapColorSimilarity: 0.82,
                vitCandidateBox: cand1
            )
        )
    }

    func testOcclusionFocusFreezePolicyAndStereoDisparityDepthCliffGuard() {
        // 1. Occlusion AF Freeze Policy: engages during pinned tracking unless user manually locked focus/AEAF
        XCTAssertTrue(
            OcclusionFocusFreezePolicy.shouldEngageFreeze(
                isTrackingPinned: true,
                isUserFocusLocked: false,
                isUserAEAFLocked: false,
                isAlreadyFrozen: false
            )
        )
        XCTAssertFalse(
            OcclusionFocusFreezePolicy.shouldEngageFreeze(
                isTrackingPinned: true,
                isUserFocusLocked: true,
                isUserAEAFLocked: false,
                isAlreadyFrozen: false
            ),
            "Manual Focus Lock must not be touched by transient occlusion freeze"
        )
        // Releases immediately on reacquire, tracking stop, or 1.25s timeout (never overriding user manual lock)
        XCTAssertTrue(
            OcclusionFocusFreezePolicy.shouldReleaseFreeze(
                isCurrentlyFrozen: true,
                isUserFocusLocked: false,
                isUserAEAFLocked: false,
                elapsedSeconds: 0.2,
                didReacquireTarget: true,
                didStopTracking: false
            )
        )
        XCTAssertTrue(
            OcclusionFocusFreezePolicy.shouldReleaseFreeze(
                isCurrentlyFrozen: true,
                isUserFocusLocked: false,
                isUserAEAFLocked: false,
                elapsedSeconds: OcclusionFocusFreezePolicy.maxFreezeSeconds,
                didReacquireTarget: false,
                didStopTracking: false
            )
        )
        XCTAssertFalse(
            OcclusionFocusFreezePolicy.shouldReleaseFreeze(
                isCurrentlyFrozen: true,
                isUserFocusLocked: true,
                isUserAEAFLocked: false,
                elapsedSeconds: 2.0,
                didReacquireTarget: true,
                didStopTracking: true
            )
        )

        // 2. Real Stereo Disparity Estimator: textured foreground shifted by 6px parallax vs 0px background wall
        let w = 64, h = 36
        var left = [UInt8](repeating: 140, count: w * h)
        var right = [UInt8](repeating: 140, count: w * h)
        // Draw rich non-periodic textured foreground object at x=24..<38, y=10..<26 (shifted -6px in right eye!)
        for y in 10..<26 {
            for x in 24..<38 {
                let hash = ((x * 73) ^ (y * 137) ^ ((x - 24) * (y - 10) * 19)) & 0xFF
                let v = UInt8(20 + (hash % 220))
                left[y * w + x] = v
                right[y * w + (x - 6)] = v
            }
        }
        let dispMap = StereoDisparityEstimator.computeDisparityMap(
            leftLuma: left,
            rightLuma: right,
            width: w,
            height: h,
            isVerticalBaseline: false,
            maxDisparityPixels: 10
        )
        let fgBox = NormalizedRect(x: 24.0 / 64.0, y: 10.0 / 36.0, width: 14.0 / 64.0, height: 16.0 / 36.0)
        let bgBox = NormalizedRect(x: 0.05, y: 0.05, width: 0.20, height: 0.30)
        let fgDisp = StereoDisparityEstimator.medianDisparity(in: fgBox, disparityMap: dispMap, width: w, height: h) ?? 0
        let bgDisp = StereoDisparityEstimator.medianDisparity(in: bgBox, disparityMap: dispMap, width: w, height: h) ?? 0
        XCTAssertGreaterThan(fgDisp, 1.4, "Close foreground object with 6px stereo parallax must yield high disparity (got \(fgDisp))")
        XCTAssertLessThan(bgDisp, 0.55, "Textureless distant wall must stay near low background disparity (got \(bgDisp))")
        XCTAssertGreaterThan(fgDisp, bgDisp * 2.5, "Foreground disparity must cleanly separate from background wall")

        // 3. Sudden foreground -> distant background depth cliff guard
        XCTAssertTrue(
            CinematicTrackingGate.isSuddenBackgroundDepthCliff(
                priorDisparity: fgDisp,
                currentDisparity: bgDisp,
                colorSimilarity: 0.62
            ),
            "Sudden jump from close foreground plushie to distant background wall must trigger depth-cliff guard"
        )
        XCTAssertFalse(
            CinematicTrackingGate.isSuddenBackgroundDepthCliff(
                priorDisparity: 2.0,
                currentDisparity: 1.65,
                colorSimilarity: 0.85
            ),
            "Smooth Z-depth retreat must NOT false-trigger depth-cliff guard"
        )

        // 4. Native sensor-landscape coordinate round-trip across all 4 rotations (0°, 90°, 180°, 270°)
        let sampleRect = NormalizedRect(x: 0.28, y: 0.45, width: 0.44, height: 0.22)
        let samplePt = NormalizedPoint(x: 0.34, y: 0.62)
        for angle in [0.0, 90.0, 180.0, 270.0] {
            let roundRect = sampleRect.orientedToSensor(rotationDegrees: angle).sensorToOriented(rotationDegrees: angle)
            XCTAssertEqual(roundRect.x, sampleRect.x, accuracy: 0.0001, "Rect x round-trip failed for \(angle)°")
            XCTAssertEqual(roundRect.y, sampleRect.y, accuracy: 0.0001, "Rect y round-trip failed for \(angle)°")
            XCTAssertEqual(roundRect.width, sampleRect.width, accuracy: 0.0001, "Rect width round-trip failed for \(angle)°")
            XCTAssertEqual(roundRect.height, sampleRect.height, accuracy: 0.0001, "Rect height round-trip failed for \(angle)°")

            let roundPt = samplePt.orientedToSensor(rotationDegrees: angle).sensorToOriented(rotationDegrees: angle)
            XCTAssertEqual(roundPt.x, samplePt.x, accuracy: 0.0001, "Point x round-trip failed for \(angle)°")
            XCTAssertEqual(roundPt.y, samplePt.y, accuracy: 0.0001, "Point y round-trip failed for \(angle)°")
        }

        // 5. Anti-blowup guard rejects vertical laptop-screen expansion (height 2.6x initial) immediately!
        let blownUpLaptop = NormalizedRect(x: 0.22, y: 0.20, width: 0.55, height: 0.60)
        XCTAssertEqual(
            CinematicTrackingGate.evaluatePrimary(
                predictedBox: blownUpLaptop,
                confidence: 0.86,
                colorSimilarity: 0.68,
                previousLowColorStreak: 0,
                initialArea: sampleRect.area,
                initialWidth: sampleRect.width,
                initialHeight: sampleRect.height
            ),
            .hijacked,
            "Vertical blowup onto background laptop screen (> 1.9x height) must be rejected immediately as hijacked"
        )
    }
}
