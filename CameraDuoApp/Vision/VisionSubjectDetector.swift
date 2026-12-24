import CoreGraphics
import CoreVideo
import Foundation
import CameraDuoCore
import Vision

/// On-device Apple Neural Engine `Vision` multi-region subject detector & real-time optical object tracker:
/// - **Tap-to-Follow Any Region / Object** (`VNSequenceRequestHandler` + `VNTrackObjectRequest` at ~22 Hz):
///   automatically selects **Human Face**, **Human Body**, **Animal Face**, **Animal Body**, **Vehicle**,
///   **Ball**, or **Salient Object** box at the tapped coordinate and moves the tracking reticle continuously!
/// - **Human Face** (`VNDetectFaceRectanglesRequest`) + **Human Body** (`VNDetectHumanRectanglesRequest`)
/// - **Animal Body** (`VNRecognizeAnimalsRequest`) + **Animal Face** (`VNDetectAnimalBodyPoseRequest` head keypoints)
/// - **Vehicle / Ball / Salient Object** (`VNGenerateObjectnessBasedSaliencyImageRequest` + `VNClassifyImageRequest` + `VNDetectContoursRequest`)
///
/// Aligns coordinates strictly with the preview layer's `videoRotationAngle` and `.resizeAspectFill` crop,
/// and runs asynchronously on a dedicated background queue with frame-drop protection so 4K 30fps / 1080p 60fps
/// capture never stalls.
public final class VisionSubjectDetector: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.cameraduo.vision.tracker", qos: .userInitiated)
    private let stateLock = NSLock()

    // Heavy multi-region discovery cadence (~7 Hz)
    private var isDetecting = false
    private var lastDetectAt: TimeInterval = 0
    private let minDetectIntervalSeconds: TimeInterval = 0.14

    // Lightweight optical object tracking cadence (~22 Hz) via VNTrackObjectRequest
    private var isTrackingFrame = false
    private var lastTrackAt: TimeInterval = 0
    private let minTrackIntervalSeconds: TimeInterval = 0.045
    private var sequenceHandler = VNSequenceRequestHandler()
    private var activeTrackObservation: VNDetectedObjectObservation?
    private var trackGeneration: UInt64 = 0
    private var consecutiveTrackMisses = 0

    // Periodic Foreground Instance Mask re-anchor (~2.8 Hz) for bottles, jars, cups & packages:
    // prevents KCF drift when shiny/round objects rotate, scale in depth, or when the DockKit gimbal pans!
    private var isTrackingCustomObject = false
    private var isReanchoring = false
    private var lastReanchorAt: TimeInterval = 0
    private let minReanchorIntervalSeconds: TimeInterval = 0.36
    private var lastTrackedViewfinderBox: CameraDuoCore.NormalizedRect?

    private var lastKnownBufferAspect: Double = 9.0 / 16.0
    private var lastKnownViewportAspect: Double = 9.0 / 19.5
    private var cachedSalientBoxes: [CameraDuoCore.NormalizedRect] = []
    private var cachedObjectHintBoxes: [CameraDuoCore.NormalizedRect] = []
    private var lastObjectHintScanAt: TimeInterval = 0
    private let minObjectHintIntervalSeconds: TimeInterval = 0.42

    public init() {}

    /// Latest detected Vision salient object bounding boxes in visible viewfinder coordinates
    /// (used to auto-snap tracking boxes when the user taps an arbitrary non-category object).
    public var latestSalientObjectBoxes: [CameraDuoCore.NormalizedRect] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return cachedSalientBoxes
    }

    /// Initializes real-time `VNTrackObjectRequest` tracking for a tapped viewfinder bounding box.
    /// When `isCustomObject` is true (bottles, jars, cups, packages), seeds KCF with an 86% core inset
    /// to avoid grabbing background wall/desk pixels AND enables ~2.8 Hz foreground instance-mask re-anchoring!
    public func startTrackingObject(
        atViewfinderBox rect: CameraDuoCore.NormalizedRect,
        viewportSize: CGSize,
        isCustomObject: Bool = false
    ) {
        stateLock.lock()
        let vpAspect = viewportSize.height > 0 ? Double(viewportSize.width / viewportSize.height) : lastKnownViewportAspect
        if vpAspect > 0 { lastKnownViewportAspect = vpAspect }
        let bufAspect = lastKnownBufferAspect
        let seedRect: CameraDuoCore.NormalizedRect = isCustomObject
            ? Self.insetCoreRect(rect, scale: 0.86)
            : rect
        let bufRect = seedRect.viewfinderToBuffer(bufferAspect: bufAspect, viewportAspect: lastKnownViewportAspect)
        let visionBox = CGRect(
            x: bufRect.x,
            y: max(0.0, 1.0 - bufRect.y - bufRect.height),
            width: max(0.04, bufRect.width),
            height: max(0.04, bufRect.height)
        )
        activeTrackObservation = VNDetectedObjectObservation(boundingBox: visionBox)
        sequenceHandler = VNSequenceRequestHandler()
        trackGeneration &+= 1
        consecutiveTrackMisses = 0
        lastTrackAt = 0
        isTrackingCustomObject = isCustomObject
        lastTrackedViewfinderBox = rect
        lastReanchorAt = Date().timeIntervalSinceReferenceDate
        stateLock.unlock()
    }

    public func clearTrackedObject() {
        stateLock.lock()
        activeTrackObservation = nil
        sequenceHandler = VNSequenceRequestHandler()
        trackGeneration &+= 1
        consecutiveTrackMisses = 0
        isTrackingCustomObject = false
        lastTrackedViewfinderBox = nil
        stateLock.unlock()
    }

    private static func insetCoreRect(_ rect: CameraDuoCore.NormalizedRect, scale: Double) -> CameraDuoCore.NormalizedRect {
        let newW = max(0.05, rect.width * scale)
        let newH = max(0.05, rect.height * scale)
        let dx = (rect.width - newW) / 2.0
        let dy = (rect.height - newH) / 2.0
        return CameraDuoCore.NormalizedRect(x: rect.x + dx, y: rect.y + dy, width: newW, height: newH)
    }

    public var hasActiveTrackedObject: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return activeTrackObservation != nil
    }

    /// On-demand one-shot Neural Engine 3-tier object segmentation executed ONLY when the user taps
    /// an arbitrary object (bottles, cans, jars, cups, snack wrappers, boxes, products — ~20–35 ms, zero idle heat):
    /// 1. `VNGenerateForegroundInstanceMaskRequest` (iOS 17+): pixel-exact per-instance mask separating adjacent bottles/jars!
    /// 2. `VNDetectRectanglesRequest`: perspective-tolerant wrapper/pouch/box/carton contour detection!
    /// 3. `VNGenerateObjectnessBasedSaliencyImageRequest`: general foreground fallback!
    public func segmentTappedObject(
        atViewfinderPoint viewfinderPoint: CameraDuoCore.NormalizedPoint,
        pixelBuffer: CVPixelBuffer,
        previewRotationAngle: CGFloat,
        viewportSize: CGSize,
        completion: @escaping @Sendable (CameraDuoCore.NormalizedRect?) -> Void
    ) {
        let cgOrientation = Self.cgOrientation(forPreviewRotationAngle: previewRotationAngle)
        let rawW = Double(CVPixelBufferGetWidth(pixelBuffer))
        let rawH = Double(CVPixelBufferGetHeight(pixelBuffer))
        let isQuarterTurn = (cgOrientation == .right || cgOrientation == .left)
        let orientedW = isQuarterTurn ? rawH : rawW
        let orientedH = isQuarterTurn ? rawW : rawH
        let bufferAspect = orientedH > 0 ? (orientedW / orientedH) : (9.0 / 16.0)
        let viewportAspect = viewportSize.height > 0 ? Double(viewportSize.width / viewportSize.height) : bufferAspect

        queue.async {
            let maskReq = VNGenerateForegroundInstanceMaskRequest()
            let rectReq = VNDetectRectanglesRequest()
            rectReq.maximumObservations = 10
            rectReq.minimumConfidence = 0.42
            rectReq.minimumAspectRatio = 0.18
            rectReq.maximumAspectRatio = 1.0
            rectReq.minimumSize = 0.045
            rectReq.quadratureTolerance = 35
            let saliencyReq = VNGenerateObjectnessBasedSaliencyImageRequest()

            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: cgOrientation, options: [:])
            do {
                try handler.perform([maskReq, rectReq, saliencyReq])
            } catch {
                // Retry lightweight rectangle + saliency if instance mask isn't available on this runtime (e.g. simulator)
                try? handler.perform([rectReq, saliencyReq])
            }

            func mapVisionBox(_ b: CGRect) -> CameraDuoCore.NormalizedRect {
                CameraDuoCore.NormalizedRect.fromVisionBottomLeft(
                    x: Double(b.origin.x),
                    y: Double(b.origin.y),
                    width: Double(b.size.width),
                    height: Double(b.size.height)
                ).bufferToViewfinder(bufferAspect: bufferAspect, viewportAspect: viewportAspect)
            }

            // Tier 1: Pixel-exact Foreground Instance Mask for bottles, cans, jars, cups & 3D items
            var instanceVFBox: CameraDuoCore.NormalizedRect?
            if let obs = maskReq.results?.first {
                let maskBuf = obs.instanceMask
                if CVPixelBufferGetPixelFormatType(maskBuf) == kCVPixelFormatType_OneComponent8 {
                    CVPixelBufferLockBaseAddress(maskBuf, .readOnly)
                    defer { CVPixelBufferUnlockBaseAddress(maskBuf, .readOnly) }
                    if let base = CVPixelBufferGetBaseAddress(maskBuf) {
                        let maskW = CVPixelBufferGetWidth(maskBuf)
                        let maskH = CVPixelBufferGetHeight(maskBuf)
                        let bpr = CVPixelBufferGetBytesPerRow(maskBuf)
                        let tapBufRect = CameraDuoCore.NormalizedRect(
                            x: viewfinderPoint.x,
                            y: viewfinderPoint.y,
                            width: 0,
                            height: 0
                        ).viewfinderToBuffer(bufferAspect: bufferAspect, viewportAspect: viewportAspect)
                        let tapBufPt = CameraDuoCore.NormalizedPoint(x: tapBufRect.x, y: tapBufRect.y)
                        if let bufBox = SubjectTrackerState.extractInstanceBoundingBox(
                            maskBytes: base.assumingMemoryBound(to: UInt8.self),
                            width: maskW,
                            height: maskH,
                            bytesPerRow: bpr,
                            tapBufferPoint: tapBufPt
                        ) {
                            instanceVFBox = bufBox.bufferToViewfinder(
                                bufferAspect: bufferAspect,
                                viewportAspect: viewportAspect
                            )
                        }
                    }
                }
            }

            // Tier 2: Perspective-tolerant Rectangles for flat snack wrappers, pouches, boxes & cartons
            let rectBoxes = (rectReq.results ?? []).map { mapVisionBox($0.boundingBox) }

            // Tier 3: Objectness Saliency fallback
            let salientBoxes = (saliencyReq.results?.first?.salientObjects ?? []).map { mapVisionBox($0.boundingBox) }

            let bestBox = SubjectTrackerState.selectBestSegmentedObjectBox(
                at: viewfinderPoint,
                instanceBox: instanceVFBox,
                rectangleBoxes: rectBoxes,
                salientBoxes: salientBoxes
            )
            completion(bestBox)
        }
    }

    /// Processes a live camera `CVPixelBuffer` for both:
    /// 1. High-frequency (~22 Hz) `VNTrackObjectRequest` updates when a target is pinned by tap
    /// 2. Multi-region discovery (~7 Hz) for Human Face / Human Body / Animal Face / Animal Body / Vehicle / Ball / Salient Objects
    public func processFrame(
        pixelBuffer: CVPixelBuffer,
        enabledCategories: Set<TrackableSubjectCategory>,
        previewRotationAngle: CGFloat,
        viewportSize: CGSize,
        onTrackedObjectUpdate: (@Sendable (CameraDuoCore.NormalizedRect, Double) -> Void)? = nil,
        onTrackedObjectLost: (@Sendable () -> Void)? = nil,
        onDetections: @escaping @Sendable ([DetectedSubject]) -> Void
    ) {
        let cgOrientation = Self.cgOrientation(forPreviewRotationAngle: previewRotationAngle)
        let rawW = Double(CVPixelBufferGetWidth(pixelBuffer))
        let rawH = Double(CVPixelBufferGetHeight(pixelBuffer))
        let isQuarterTurn = (cgOrientation == .right || cgOrientation == .left)
        let orientedW = isQuarterTurn ? rawH : rawW
        let orientedH = isQuarterTurn ? rawW : rawH
        let bufferAspect = orientedH > 0 ? (orientedW / orientedH) : (9.0 / 16.0)
        let viewportAspect = viewportSize.height > 0 ? Double(viewportSize.width / viewportSize.height) : bufferAspect

        let now = Date().timeIntervalSinceReferenceDate
        stateLock.lock()
        lastKnownBufferAspect = bufferAspect
        lastKnownViewportAspect = viewportAspect

        let shouldTrack = activeTrackObservation != nil
            && !isTrackingFrame
            && (now - lastTrackAt) >= minTrackIntervalSeconds
        if shouldTrack {
            isTrackingFrame = true
            lastTrackAt = now
        }

        let shouldReanchor = isTrackingCustomObject
            && activeTrackObservation != nil
            && !isReanchoring
            && (now - lastReanchorAt) >= minReanchorIntervalSeconds
        if shouldReanchor {
            isReanchoring = true
            lastReanchorAt = now
        }

        let shouldDetect = !enabledCategories.isEmpty
            && !isDetecting
            && (now - lastDetectAt) >= minDetectIntervalSeconds
        if shouldDetect {
            isDetecting = true
            lastDetectAt = now
        }
        stateLock.unlock()

        if shouldReanchor {
            queue.async { [weak self] in
                guard let self else { return }
                defer {
                    self.stateLock.lock()
                    self.isReanchoring = false
                    self.stateLock.unlock()
                }
                self.runInstanceMaskReanchorStep(
                    pixelBuffer: pixelBuffer,
                    cgOrientation: cgOrientation,
                    bufferAspect: bufferAspect,
                    viewportAspect: viewportAspect,
                    onUpdate: onTrackedObjectUpdate
                )
            }
        }

        if shouldTrack {
            queue.async { [weak self] in
                guard let self else { return }
                defer {
                    self.stateLock.lock()
                    self.isTrackingFrame = false
                    self.stateLock.unlock()
                }
                self.runObjectTrackStep(
                    pixelBuffer: pixelBuffer,
                    cgOrientation: cgOrientation,
                    bufferAspect: bufferAspect,
                    viewportAspect: viewportAspect,
                    onUpdate: onTrackedObjectUpdate,
                    onLost: onTrackedObjectLost
                )
            }
        }

        if shouldDetect {
            queue.async { [weak self] in
                guard let self else { return }
                defer {
                    self.stateLock.lock()
                    self.isDetecting = false
                    self.stateLock.unlock()
                }
                let results = self.runCategoryDetection(
                    pixelBuffer: pixelBuffer,
                    enabledCategories: enabledCategories,
                    cgOrientation: cgOrientation,
                    bufferAspect: bufferAspect,
                    viewportAspect: viewportAspect
                )
                onDetections(results)
            }
        }
    }

    /// Backwards-compatible wrapper retained for any existing callers.
    public func detect(
        pixelBuffer: CVPixelBuffer,
        enabledCategories: Set<TrackableSubjectCategory>,
        orientation: DeviceOrientation,
        completion: @escaping @Sendable ([DetectedSubject]) -> Void
    ) {
        let angle = CGFloat(orientation.backCameraVideoRotationAngle)
        processFrame(
            pixelBuffer: pixelBuffer,
            enabledCategories: enabledCategories,
            previewRotationAngle: angle,
            viewportSize: .zero,
            onDetections: completion
        )
    }

    // MARK: - Private Vision Pipelines

    private func runObjectTrackStep(
        pixelBuffer: CVPixelBuffer,
        cgOrientation: CGImagePropertyOrientation,
        bufferAspect: Double,
        viewportAspect: Double,
        onUpdate: (@Sendable (CameraDuoCore.NormalizedRect, Double) -> Void)?,
        onLost: (@Sendable () -> Void)?
    ) {
        stateLock.lock()
        guard let currentObs = activeTrackObservation else {
            stateLock.unlock()
            return
        }
        let capturedGen = trackGeneration
        let seq = sequenceHandler
        stateLock.unlock()

        let request = VNTrackObjectRequest(detectedObjectObservation: currentObs)
        request.trackingLevel = .accurate

        do {
            try seq.perform([request], on: pixelBuffer, orientation: cgOrientation)
        } catch {
            return
        }

        if let nextObs = request.results?.first as? VNDetectedObjectObservation,
           nextObs.confidence >= 0.18 {
            stateLock.lock()
            let stillCurrent = (trackGeneration == capturedGen && activeTrackObservation != nil)
            if stillCurrent {
                activeTrackObservation = nextObs
                consecutiveTrackMisses = 0
            }
            stateLock.unlock()
            guard stillCurrent else { return }

            let b = nextObs.boundingBox
            let bufferRect = CameraDuoCore.NormalizedRect.fromVisionBottomLeft(
                x: Double(b.origin.x),
                y: Double(b.origin.y),
                width: Double(b.size.width),
                height: Double(b.size.height)
            )
            let vfRect = bufferRect.bufferToViewfinder(
                bufferAspect: bufferAspect,
                viewportAspect: viewportAspect
            )
            stateLock.lock()
            if trackGeneration == capturedGen {
                lastTrackedViewfinderBox = vfRect
            }
            stateLock.unlock()
            onUpdate?(vfRect, Double(nextObs.confidence))
        } else {
            var lost = false
            stateLock.lock()
            if trackGeneration == capturedGen && activeTrackObservation != nil {
                consecutiveTrackMisses += 1
                // Allow ~1.2s grace window so rapid close-up depth focus pulls never drop the tracked object
                if consecutiveTrackMisses >= 26 {
                    activeTrackObservation = nil
                    sequenceHandler = VNSequenceRequestHandler()
                    trackGeneration &+= 1
                    consecutiveTrackMisses = 0
                    lost = true
                }
            }
            stateLock.unlock()
            if lost {
                onLost?()
            }
        }
    }

    /// Periodic (~2.8 Hz) Foreground Instance Mask re-anchor for custom tracked objects (bottles, cans,
    /// jars, cups, snack packages): re-locks onto the exact foreground silhouette near the current tracked
    /// center so specular highlights, rotation, depth scaling, or DockKit gimbal panning never cause drift!
    private func runInstanceMaskReanchorStep(
        pixelBuffer: CVPixelBuffer,
        cgOrientation: CGImagePropertyOrientation,
        bufferAspect: Double,
        viewportAspect: Double,
        onUpdate: (@Sendable (CameraDuoCore.NormalizedRect, Double) -> Void)?
    ) {
        stateLock.lock()
        guard isTrackingCustomObject,
              activeTrackObservation != nil,
              let currentVFBox = lastTrackedViewfinderBox else {
            stateLock.unlock()
            return
        }
        let capturedGen = trackGeneration
        stateLock.unlock()

        let maskReq = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: cgOrientation, options: [:])
        do {
            try handler.perform([maskReq])
        } catch {
            return
        }
        guard let obs = maskReq.results?.first else { return }
        let maskBuf = obs.instanceMask
        guard CVPixelBufferGetPixelFormatType(maskBuf) == kCVPixelFormatType_OneComponent8 else { return }

        CVPixelBufferLockBaseAddress(maskBuf, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(maskBuf, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(maskBuf) else { return }

        let maskW = CVPixelBufferGetWidth(maskBuf)
        let maskH = CVPixelBufferGetHeight(maskBuf)
        let bpr = CVPixelBufferGetBytesPerRow(maskBuf)
        let centerBufRect = CameraDuoCore.NormalizedRect(
            x: currentVFBox.center.x,
            y: currentVFBox.center.y,
            width: 0,
            height: 0
        ).viewfinderToBuffer(bufferAspect: bufferAspect, viewportAspect: viewportAspect)
        let centerBufPt = CameraDuoCore.NormalizedPoint(x: centerBufRect.x, y: centerBufRect.y)

        guard let bufBox = SubjectTrackerState.extractInstanceBoundingBox(
            maskBytes: base.assumingMemoryBound(to: UInt8.self),
            width: maskW,
            height: maskH,
            bytesPerRow: bpr,
            tapBufferPoint: centerBufPt
        ) else { return }

        let instVFBox = bufBox.bufferToViewfinder(bufferAspect: bufferAspect, viewportAspect: viewportAspect)
        let iou = instVFBox.iou(with: currentVFBox)
        let centerDist = hypot(instVFBox.center.x - currentVFBox.center.x, instVFBox.center.y - currentVFBox.center.y)
        // Guard against jumping to an unrelated distant object across the room
        guard iou >= 0.10 || centerDist <= 0.16 else { return }

        let coreSeedBuf = Self.insetCoreRect(instVFBox, scale: 0.86)
            .viewfinderToBuffer(bufferAspect: bufferAspect, viewportAspect: viewportAspect)
        let visionBox = CGRect(
            x: coreSeedBuf.x,
            y: max(0.0, 1.0 - coreSeedBuf.y - coreSeedBuf.height),
            width: max(0.04, coreSeedBuf.width),
            height: max(0.04, coreSeedBuf.height)
        )

        var committed = false
        stateLock.lock()
        if trackGeneration == capturedGen && activeTrackObservation != nil && isTrackingCustomObject {
            activeTrackObservation = VNDetectedObjectObservation(boundingBox: visionBox)
            sequenceHandler = VNSequenceRequestHandler()
            consecutiveTrackMisses = 0
            lastTrackedViewfinderBox = instVFBox
            committed = true
        }
        stateLock.unlock()

        if committed {
            onUpdate?(instVFBox, 0.96)
        }
    }

    private func runCategoryDetection(
        pixelBuffer: CVPixelBuffer,
        enabledCategories: Set<TrackableSubjectCategory>,
        cgOrientation: CGImagePropertyOrientation,
        bufferAspect: Double,
        viewportAspect: Double
    ) -> [DetectedSubject] {
        var results: [DetectedSubject] = []
        var requests: [VNRequest] = []

        let faceReq = VNDetectFaceRectanglesRequest()
        let humanBodyReq = VNDetectHumanRectanglesRequest()
        humanBodyReq.upperBodyOnly = false
        let animalReq = VNRecognizeAnimalsRequest()
        let animalPoseReq = VNDetectAnimalBodyPoseRequest()
        let classifyReq = VNClassifyImageRequest()
        let saliencyReq = VNGenerateObjectnessBasedSaliencyImageRequest()
        let contourReq = VNDetectContoursRequest()
        contourReq.contrastAdjustment = 1.6
        contourReq.detectsDarkOnLight = true

        if enabledCategories.contains(.face) {
            requests.append(faceReq)
            requests.append(humanBodyReq)
        }
        if enabledCategories.contains(.animal) {
            requests.append(animalReq)
            requests.append(animalPoseReq)
        }
        // Always include fast objectness saliency so tapping ANY arbitrary object snaps to its true bounding box
        requests.append(saliencyReq)
        let needVehicleOrBall = enabledCategories.contains(.vehicle) || enabledCategories.contains(.ball)
        if needVehicleOrBall {
            requests.append(classifyReq)
        }
        if enabledCategories.contains(.ball) {
            requests.append(contourReq)
        }

        // While scanning (no locked object yet), run Foreground Instance Mask at ~2.4 Hz so plushies,
        // bottles, jars & packages appear as clean tappable candidate hint boxes!
        let now = Date().timeIntervalSinceReferenceDate
        stateLock.lock()
        let shouldScanObjectHints = (activeTrackObservation == nil)
            && ((now - lastObjectHintScanAt) >= minObjectHintIntervalSeconds)
        if shouldScanObjectHints {
            lastObjectHintScanAt = now
        }
        stateLock.unlock()

        let hintMaskReq = VNGenerateForegroundInstanceMaskRequest()
        if shouldScanObjectHints {
            requests.append(hintMaskReq)
        }

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: cgOrientation, options: [:])
        do {
            try handler.perform(requests)
        } catch {
            if shouldScanObjectHints {
                // Retry without instance mask if unavailable on current runtime (e.g. Simulator)
                let fallbackReqs = requests.filter { $0 !== hintMaskReq }
                do {
                    try handler.perform(fallbackReqs)
                } catch {
                    return []
                }
            } else {
                return []
            }
        }

        func mapBox(_ b: CGRect) -> CameraDuoCore.NormalizedRect {
            CameraDuoCore.NormalizedRect.fromVisionBottomLeft(
                x: Double(b.origin.x),
                y: Double(b.origin.y),
                width: Double(b.size.width),
                height: Double(b.size.height)
            ).bufferToViewfinder(bufferAspect: bufferAspect, viewportAspect: viewportAspect)
        }

        // Cache salient object boxes for instant arbitrary-object tap snapping
        let salientBoxes = (saliencyReq.results?.first?.salientObjects ?? []).map { mapBox($0.boundingBox) }
        stateLock.lock()
        cachedSalientBoxes = salientBoxes
        stateLock.unlock()

        // 1. Human Faces & Human Bodies
        if enabledCategories.contains(.face) {
            if let faces = faceReq.results {
                for (idx, obs) in faces.prefix(4).enumerated() {
                    results.append(DetectedSubject(
                        id: "human-face-\(idx)",
                        category: .face,
                        regionKind: .humanFace,
                        boundingBox: mapBox(obs.boundingBox),
                        confidence: Double(obs.confidence),
                        label: "Face"
                    ))
                }
            }
            if let bodies = humanBodyReq.results {
                for (idx, obs) in bodies.prefix(4).enumerated() {
                    results.append(DetectedSubject(
                        id: "human-body-\(idx)",
                        category: .face,
                        regionKind: .humanBody,
                        boundingBox: mapBox(obs.boundingBox),
                        confidence: Double(obs.confidence),
                        label: "Body"
                    ))
                }
            }
        }

        // 2. Animal Bodies (Cats / Dogs / Pets) + Animal Faces (Head Keypoints via VNDetectAnimalBodyPoseRequest)
        if enabledCategories.contains(.animal) {
            if let animals = animalReq.results {
                for (idx, obs) in animals.prefix(4).enumerated() {
                    let topLabel = obs.labels.first?.identifier.capitalized ?? "Animal"
                    results.append(DetectedSubject(
                        id: "animal-body-\(idx)",
                        category: .animal,
                        regionKind: .animalBody,
                        boundingBox: mapBox(obs.boundingBox),
                        confidence: Double(obs.confidence),
                        label: topLabel
                    ))
                }
            }
            if let poses = animalPoseReq.results {
                let headJoints: [VNAnimalBodyPoseObservation.JointName] = [
                    .nose, .leftEye, .rightEye,
                    .leftEarTop, .rightEarTop,
                    .leftEarMiddle, .rightEarMiddle,
                    .leftEarBottom, .rightEarBottom
                ]
                for (idx, pose) in poses.prefix(4).enumerated() {
                    var pts: [CGPoint] = []
                    var confSum: Double = 0
                    for joint in headJoints {
                        if let p = try? pose.recognizedPoint(joint), p.confidence >= 0.25 {
                            pts.append(p.location)
                            confSum += Double(p.confidence)
                        }
                    }
                    guard pts.count >= 2 else { continue }
                    let minX = pts.map(\.x).min() ?? 0
                    let maxX = pts.map(\.x).max() ?? 0
                    let minY = pts.map(\.y).min() ?? 0
                    let maxY = pts.map(\.y).max() ?? 0
                    let span = max(0.08, max(maxX - minX, maxY - minY))
                    let pad = span * 0.35
                    let x0 = max(0.0, minX - pad)
                    let y0 = max(0.0, minY - pad)
                    let x1 = min(1.0, maxX + pad)
                    let y1 = min(1.0, maxY + pad)
                    let visionHeadRect = CGRect(x: x0, y: y0, width: max(0.06, x1 - x0), height: max(0.06, y1 - y0))
                    let avgConf = min(1.0, confSum / Double(pts.count))
                    results.append(DetectedSubject(
                        id: "animal-face-\(idx)",
                        category: .animal,
                        regionKind: .animalFace,
                        boundingBox: mapBox(visionHeadRect),
                        confidence: max(0.65, avgConf),
                        label: "Pet Face"
                    ))
                }
            }
        }

        // 3. Vehicles & Balls via Vision Classification + Objectness Saliency
        if needVehicleOrBall,
           let classifications = classifyReq.results,
           let salient = saliencyReq.results?.first?.salientObjects,
           !salient.isEmpty {
            let topClasses = classifications.filter { $0.confidence >= 0.28 }.prefix(12)
            let matchedVehicle = enabledCategories.contains(.vehicle)
                ? topClasses.first(where: { TrackableSubjectCategory.classify(visionIdentifier: $0.identifier) == .vehicle })
                : nil
            let matchedBall = enabledCategories.contains(.ball)
                ? topClasses.first(where: { TrackableSubjectCategory.classify(visionIdentifier: $0.identifier) == .ball })
                : nil

            if let veh = matchedVehicle, let bestObj = salient.first {
                results.append(DetectedSubject(
                    id: "vehicle-0",
                    category: .vehicle,
                    regionKind: .vehicle,
                    boundingBox: mapBox(bestObj.boundingBox),
                    confidence: Double(veh.confidence),
                    label: veh.identifier.replacingOccurrences(of: "_", with: " ").capitalized
                ))
            }

            if let ball = matchedBall, let bestObj = salient.first {
                results.append(DetectedSubject(
                    id: "ball-salient-0",
                    category: .ball,
                    regionKind: .ball,
                    boundingBox: mapBox(bestObj.boundingBox),
                    confidence: Double(ball.confidence),
                    label: ball.identifier.replacingOccurrences(of: "_", with: " ").capitalized
                ))
            }
        }

        // 4. Geometric circular ball fallback via Vision Contours
        if enabledCategories.contains(.ball),
           !results.contains(where: { $0.category == .ball }),
           let contourObs = contourReq.results?.first {
            for idx in 0..<min(contourObs.topLevelContourCount, 12) {
                guard let contour = try? contourObs.contour(at: idx) else { continue }
                let box = contour.normalizedPath.boundingBox
                let w = Double(box.width)
                let h = Double(box.height)
                guard w >= 0.04, w <= 0.45, h >= 0.04, h <= 0.45 else { continue }
                let aspect = w / max(0.001, h)
                if aspect >= 0.72 && aspect <= 1.38 && contour.pointCount >= 16 {
                    results.append(DetectedSubject(
                        id: "ball-circle-\(idx)",
                        category: .ball,
                        regionKind: .ball,
                        boundingBox: mapBox(box),
                        confidence: 0.78,
                        label: "Ball"
                    ))
                    break
                }
            }
        }

        // 5. Foreground Object Hint Boxes (plushies, packages, bottles, jars, cups) for 1-tap follow lock!
        if shouldScanObjectHints {
            var freshHints: [CameraDuoCore.NormalizedRect] = []
            if let obs = hintMaskReq.results?.first {
                let maskBuf = obs.instanceMask
                if CVPixelBufferGetPixelFormatType(maskBuf) == kCVPixelFormatType_OneComponent8 {
                    CVPixelBufferLockBaseAddress(maskBuf, .readOnly)
                    defer { CVPixelBufferUnlockBaseAddress(maskBuf, .readOnly) }
                    if let base = CVPixelBufferGetBaseAddress(maskBuf) {
                        let bufBoxes = SubjectTrackerState.extractAllInstanceBoundingBoxes(
                            maskBytes: base.assumingMemoryBound(to: UInt8.self),
                            width: CVPixelBufferGetWidth(maskBuf),
                            height: CVPixelBufferGetHeight(maskBuf),
                            bytesPerRow: CVPixelBufferGetBytesPerRow(maskBuf),
                            maxInstances: 4
                        )
                        freshHints = bufBoxes.map {
                            $0.bufferToViewfinder(bufferAspect: bufferAspect, viewportAspect: viewportAspect)
                        }
                    }
                }
            }
            stateLock.lock()
            cachedObjectHintBoxes = freshHints
            stateLock.unlock()
        }

        stateLock.lock()
        let activeHintBoxes = (activeTrackObservation == nil) ? cachedObjectHintBoxes : []
        stateLock.unlock()

        for (idx, objBox) in activeHintBoxes.enumerated() {
            // Skip if this foreground instance is already covered by a Face/Body/Animal/Vehicle/Ball box
            let overlapsExisting = results.contains { $0.boundingBox.iou(with: objBox) >= 0.42 }
            if !overlapsExisting {
                results.append(DetectedSubject(
                    id: "object-hint-\(idx)",
                    category: enabledCategories.first ?? .face,
                    regionKind: .salientObject,
                    boundingBox: objBox,
                    confidence: 0.86,
                    label: "Object"
                ))
            }
        }

        return results
    }

    private static func cgOrientation(forPreviewRotationAngle angle: CGFloat) -> CGImagePropertyOrientation {
        let normalized = ((Int(angle.rounded()) % 360) + 360) % 360
        switch normalized {
        case 90: return .right
        case 270: return .left
        case 180: return .down
        default: return .up
        }
    }
}
