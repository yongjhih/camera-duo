import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import CameraDuoCore
import Metal
import Vision
#if canImport(Cinematic)
import Cinematic
#endif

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
    // Dedicated high-priority queue EXCLUSIVELY for 30Hz VNTrackObjectRequest(.fast) (~2-4ms)
    // so heavy multi-request category discovery / Neural Engine masks NEVER stall optical object tracking!
    private let trackQueue = DispatchQueue(label: "dev.cameraduo.vision.track", qos: .userInteractive)
    private let detectQueue = DispatchQueue(label: "dev.cameraduo.vision.detect", qos: .userInitiated)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let stateLock = NSLock()
    #if canImport(Cinematic)
    // Dedicated one-shot Cinematic neural object finder owned strictly by `detectQueue` (tap segmentation).
    private lazy var cinematicTapFinder: CNObjectTracker? = {
        guard CNObjectTracker.isSupported,
              let dev = MTLCreateSystemDefaultDevice(),
              let queue = dev.makeCommandQueue() else { return nil }
        return CNObjectTracker(commandQueue: queue)
    }()

    // Dedicated continuous Cinematic primary live tracker owned strictly by `trackQueue`
    // (`startTracking` + `continueTracking` at ~25 Hz, ~4–8 ms Metal/ANE, native Z-depth scaling).
    private lazy var cinematicLiveTracker: CNObjectTracker? = {
        guard CNObjectTracker.isSupported,
              let dev = MTLCreateSystemDefaultDevice(),
              let queue = dev.makeCommandQueue() else { return nil }
        return CNObjectTracker(commandQueue: queue)
    }()

    // Zero-allocation reusable Metal buffers & real monotonic CMTime clock owned strictly by `trackQueue`.
    private var reusableLiveMetalPB: CVPixelBuffer?
    private var reusableLiveMetalW: Int = 0
    private var reusableLiveMetalH: Int = 0
    private var reusableDisparityPB: CVPixelBuffer?
    private var reusableStereoDispPB: CVPixelBuffer?
    private var reusableStereoDispW: Int = 0
    private var reusableStereoDispH: Int = 0
    private var stereoLeftLuma: [UInt8] = []
    private var stereoRightLuma: [UInt8] = []
    private var lastCNTimestampSeconds: TimeInterval = 0
    #endif

    // Apple Cinematic primary live-tracking state (protected by `stateLock`)
    private var cnNeedsStart = false
    private var cnIsActive = false
    private var cnLowColorStreak = 0
    private var cnActiveFrameCounter = 0
    private var cnAuditFailStreak = 0
    private var cnPendingReacquireBox: CameraDuoCore.NormalizedRect?
    private var cnInitialBufferBox: CameraDuoCore.NormalizedRect?
    private var cnLastBufferBox: CameraDuoCore.NormalizedRect?
    private var cnAnchorColorSignature: SubjectAppearanceSignature?
    private var cnPriorSubjectDisparity: Double?

    // Heavy multi-region discovery cadence (~7 Hz while scanning, ~1.8 Hz while actively locked on a target)
    private var isDetecting = false
    private var lastDetectAt: TimeInterval = 0
    private let minDetectIntervalSeconds: TimeInterval = 0.14
    private let pinnedDetectIntervalSeconds: TimeInterval = 0.55

    // Ultra-fast 440 KB CoreML Vision-Transformer tracker (immutable anchor template, ~0.7-1.5ms on ANE)
    // with automatic fallback to Apple Vision VNTrackObjectRequest(.accurate) if unavailable.
    private let vitTracker = ViTTrackCoreMLTracker()
    private var vitSearchBufferBox: CameraDuoCore.NormalizedRect?
    private var needsViTTemplateInit = false
    private var isCurrentlyOccluded = false

    // Smooth optical object tracking cadence (~25 Hz)
    private var isTrackingFrame = false
    private var lastTrackAt: TimeInterval = 0
    private let minTrackIntervalSeconds: TimeInterval = 0.038
    private var sequenceHandler = VNSequenceRequestHandler()
    private var activeTrackObservation: VNDetectedObjectObservation?
    private var trackGeneration: UInt64 = 0
    private var consecutiveTrackMisses = 0
    /// 12.0-second persistence window (~300 frames @ 25Hz) so foreground pass-through occlusion,
    /// rapid plushie movement, or rising beyond the gimbal's mechanical pitch limit NEVER drops the lock!
    private let maxConsecutiveMissesBeforeDrop = 300

    // Hybrid Neural Foreground/Depth + Rotation-Invariant Appearance Re-ID gallery (up to 3 diverse views)
    private var isTrackingCustomObject = false
    private var isReanchoring = false
    private var lastReanchorAt: TimeInterval = 0
    private let minRescueIntervalSeconds: TimeInterval = 0.30
    private let healthyDepthSyncIntervalSeconds: TimeInterval = 2.40
    private var lastTrackConfidence: Double = 1.0
    private var lockedVisionTemplateSize: CGSize?
    private var initialTrackedViewfinderBox: CameraDuoCore.NormalizedRect?
    private var lastTrackedViewfinderBox: CameraDuoCore.NormalizedRect?
    private var referenceColorSignatures: [SubjectAppearanceSignature] = []
    private var referenceFeaturePrints: [VNFeaturePrintObservation] = []
    private var lastAppearanceRefreshAt: TimeInterval = 0
    private var needsInitialAppearanceCapture = false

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

    /// Latest measured stereo disparity (`higher = closer`, ~`0.3...3.2`) of the actively tracked subject,
    /// populated whenever synchronized Left + Right stereo frames are available.
    public var latestMeasuredTargetDisparity: Double? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return cnPriorSubjectDisparity
    }

    /// Initializes real-time `VNTrackObjectRequest` tracking for a tapped viewfinder bounding box and
    /// immediately seeds the Hybrid Neural Foreground + Color/FeaturePrint Re-ID reference gallery.
    public func startTrackingObject(
        atViewfinderBox rect: CameraDuoCore.NormalizedRect,
        viewportSize: CGSize,
        isCustomObject: Bool = false,
        initialPixelBuffer: CVPixelBuffer? = nil,
        previewRotationAngle: CGFloat = 90
    ) {
        let initialOrientation: CGImagePropertyOrientation?
        let initialExactBufAspect: Double?
        if let pixelBuffer = initialPixelBuffer {
            let orient = Self.cgOrientation(forPreviewRotationAngle: previewRotationAngle)
            let rawW = Double(CVPixelBufferGetWidth(pixelBuffer))
            let rawH = Double(CVPixelBufferGetHeight(pixelBuffer))
            let isQuarterTurn = (orient == .right || orient == .left)
            let orientedW = isQuarterTurn ? rawH : rawW
            let orientedH = isQuarterTurn ? rawW : rawH
            initialOrientation = orient
            initialExactBufAspect = orientedH > 0 ? (orientedW / orientedH) : nil
        } else {
            initialOrientation = nil
            initialExactBufAspect = nil
        }

        stateLock.lock()
        let vpAspect = viewportSize.height > 0 ? Double(viewportSize.width / viewportSize.height) : lastKnownViewportAspect
        if vpAspect > 0 { lastKnownViewportAspect = vpAspect }
        if let exact = initialExactBufAspect, exact > 0 {
            lastKnownBufferAspect = exact
        }
        let bufAspect = lastKnownBufferAspect
        let bufRect = rect.viewfinderToBuffer(bufferAspect: bufAspect, viewportAspect: lastKnownViewportAspect)
        let visionBox = CGRect(
            x: bufRect.x,
            y: max(0.0, 1.0 - bufRect.y - bufRect.height),
            width: max(0.022, bufRect.width),
            height: max(0.022, bufRect.height)
        )
        activeTrackObservation = VNDetectedObjectObservation(boundingBox: visionBox)
        lockedVisionTemplateSize = visionBox.size
        vitSearchBufferBox = bufRect
        cnInitialBufferBox = bufRect
        cnLastBufferBox = bufRect
        cnNeedsStart = true
        cnIsActive = false
        cnLowColorStreak = 0
        cnActiveFrameCounter = 0
        cnAuditFailStreak = 0
        cnPendingReacquireBox = nil
        cnAnchorColorSignature = nil
        cnPriorSubjectDisparity = nil
        isCurrentlyOccluded = false
        needsViTTemplateInit = vitTracker.isAvailable
        vitTracker.reset()
        sequenceHandler = VNSequenceRequestHandler()
        trackGeneration &+= 1
        let capturedGen = trackGeneration
        consecutiveTrackMisses = 0
        lastTrackConfidence = 1.0
        lastTrackAt = 0
        isTrackingCustomObject = isCustomObject
        initialTrackedViewfinderBox = rect
        lastTrackedViewfinderBox = rect
        lastReanchorAt = Date().timeIntervalSinceReferenceDate
        referenceColorSignatures = []
        referenceFeaturePrints = []
        lastAppearanceRefreshAt = 0
        needsInitialAppearanceCapture = (initialPixelBuffer == nil)
        stateLock.unlock()

        if let pixelBuffer = initialPixelBuffer, let cgOrientation = initialOrientation {
            let exactBufRect = bufRect

            // Seed Apple Cinematic `CNObjectTracker` + immutable Frame-1 `ViTTrack` anchor on `trackQueue`
            trackQueue.async { [weak self] in
                guard let self else { return }
                self.stateLock.lock()
                let stillValid = (self.trackGeneration == capturedGen && self.activeTrackObservation != nil)
                self.stateLock.unlock()
                guard stillValid else { return }

                var bgraAnchorSig: SubjectAppearanceSignature?
                var cnStarted = false
                #if canImport(Cinematic)
                if let cnTracker = self.cinematicLiveTracker,
                   let metalPB = self.renderIntoReusableLiveMetalBuffer(
                       pixelBuffer: pixelBuffer,
                       cgOrientation: cgOrientation,
                       maxDimension: 640.0
                   ),
                   let dispPB = self.obtainReusableDisparityBuffer() {
                    bgraAnchorSig = Self.extractColorSignatureFromBGRA(metalPB, normalizedBox: exactBufRect)
                    cnTracker.resetDetectionTrack()
                    let cnBounds = CGRect(
                        x: min(max(exactBufRect.x, 0.0), 0.98),
                        y: min(max(exactBufRect.y, 0.0), 0.98),
                        width: min(max(exactBufRect.width, 0.02), 1.0),
                        height: min(max(exactBufRect.height, 0.02), 1.0)
                    )
                    cnStarted = cnTracker.startTracking(
                        at: self.nextCinematicTimestamp(),
                        within: cnBounds,
                        sourceImage: metalPB,
                        sourceDisparity: dispPB
                    )
                }
                #endif

                var vitAnchorSig: SubjectAppearanceSignature?
                if self.vitTracker.isAvailable {
                    vitAnchorSig = self.vitTracker.initializeAnchorTemplate(
                        pixelBuffer: pixelBuffer,
                        cgOrientation: cgOrientation,
                        bufferBox: exactBufRect
                    )
                }

                self.stateLock.lock()
                if self.trackGeneration == capturedGen {
                    self.cnInitialBufferBox = exactBufRect
                    self.cnLastBufferBox = exactBufRect
                    self.cnNeedsStart = !cnStarted
                    self.cnIsActive = cnStarted
                    self.cnLowColorStreak = 0
                    if let bgraAnchorSig, !bgraAnchorSig.bins.isEmpty {
                        self.cnAnchorColorSignature = bgraAnchorSig
                    }
                    self.vitSearchBufferBox = exactBufRect
                    self.needsViTTemplateInit = false
                    let fallbackSig = bgraAnchorSig ?? vitAnchorSig
                    if let fallbackSig, !fallbackSig.bins.isEmpty, self.referenceColorSignatures.isEmpty {
                        self.referenceColorSignatures = [fallbackSig]
                    }
                }
                self.stateLock.unlock()
            }

            if !vitTracker.isAvailable {
                detectQueue.async { [weak self] in
                    self?.captureReferenceAppearance(
                        pixelBuffer: pixelBuffer,
                        cgOrientation: cgOrientation,
                        bufferBox: exactBufRect,
                        generation: capturedGen,
                        isInitial: true
                    )
                }
            }
        }
    }

    public func clearTrackedObject() {
        stateLock.lock()
        activeTrackObservation = nil
        lockedVisionTemplateSize = nil
        vitSearchBufferBox = nil
        cnInitialBufferBox = nil
        cnLastBufferBox = nil
        cnNeedsStart = false
        cnIsActive = false
        cnLowColorStreak = 0
        cnActiveFrameCounter = 0
        cnAuditFailStreak = 0
        cnPendingReacquireBox = nil
        cnAnchorColorSignature = nil
        cnPriorSubjectDisparity = nil
        needsViTTemplateInit = false
        isCurrentlyOccluded = false
        vitTracker.reset()
        sequenceHandler = VNSequenceRequestHandler()
        trackGeneration &+= 1
        consecutiveTrackMisses = 0
        isTrackingCustomObject = false
        initialTrackedViewfinderBox = nil
        lastTrackedViewfinderBox = nil
        referenceColorSignatures = []
        referenceFeaturePrints = []
        needsInitialAppearanceCapture = false
        stateLock.unlock()

        #if canImport(Cinematic)
        trackQueue.async { [weak self] in
            self?.cinematicLiveTracker?.resetDetectionTrack()
        }
        #endif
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

        detectQueue.async { [weak self] in
            guard let self else {
                completion(nil)
                return
            }

            func mapVisionBox(_ b: CGRect) -> CameraDuoCore.NormalizedRect {
                CameraDuoCore.NormalizedRect.fromVisionBottomLeft(
                    x: Double(b.origin.x),
                    y: Double(b.origin.y),
                    width: Double(b.size.width),
                    height: Double(b.size.height)
                ).bufferToViewfinder(bufferAspect: bufferAspect, viewportAspect: viewportAspect)
            }

            let tapBufRect = CameraDuoCore.NormalizedRect(
                x: viewfinderPoint.x,
                y: viewfinderPoint.y,
                width: 0,
                height: 0
            ).viewfinderToBuffer(bufferAspect: bufferAspect, viewportAspect: viewportAspect)
            let tapBufPt = CameraDuoCore.NormalizedPoint(x: tapBufRect.x, y: tapBufRect.y)

            // Tier 0: Apple's First-Party Cinematic Mode Neural Object Finder (`CNObjectTracker.findObject`, ~2.6ms, 0 MB!)
            // Precisely isolates a tapped plushie/toy/animal from holding arms, fingers, and cluttered backgrounds!
            var cinematicVFBox: CameraDuoCore.NormalizedRect?
            var cinematicConfidence: Double = 0.0
            #if canImport(Cinematic)
            if let cnTracker = self.cinematicTapFinder,
               let orientedPB = self.renderOrientedMetalPixelBuffer(
                   pixelBuffer: pixelBuffer,
                   cgOrientation: cgOrientation,
                   maxDimension: 640.0
               ),
               let pred = cnTracker.findObject(
                   at: CGPoint(x: tapBufPt.x, y: tapBufPt.y),
                   sourceImage: orientedPB
               ) {
                let b = pred.normalizedBounds
                let cnBufBox = CameraDuoCore.NormalizedRect(
                    x: Double(b.origin.x),
                    y: Double(b.origin.y),
                    width: Double(b.size.width),
                    height: Double(b.size.height)
                )
                cinematicVFBox = cnBufBox.bufferToViewfinder(
                    bufferAspect: bufferAspect,
                    viewportAspect: viewportAspect
                )
                cinematicConfidence = Double(pred.confidence)
            }
            #endif

            // Tier 1A & 1B: Multi-scale Zoomed Local ROI Crops around the tap!
            // - 38% (2.6× zoom) handles small desktop figurines & mid-distance subjects.
            // - 22% (4.5× micro-zoom from full 4K buffer) magnifies distant zoo animals (2%–6% of frame!)
            //   so Apple's Neural Engine Foreground Mask & Contour Detector lock onto distant lions/pandas/birds!
            var instanceVFBox: CameraDuoCore.NormalizedRect?
            var roiContourVFBoxes: [CameraDuoCore.NormalizedRect] = []
            let roiScales: [Double] = [0.58, 0.36, 0.22]
            for patchScale in roiScales {
                if instanceVFBox != nil { break }
                let roiPatch = SubjectTrackerState.roiPatchRect(around: tapBufPt, patchScale: patchScale)
                guard let roiCG = self.renderZoomedROICGImage(
                    pixelBuffer: pixelBuffer,
                    cgOrientation: cgOrientation,
                    roiPatch: roiPatch
                ) else { continue }

                let roiMaskReq = VNGenerateForegroundInstanceMaskRequest()
                let roiContourReq = VNDetectContoursRequest()
                roiContourReq.contrastAdjustment = 1.85
                roiContourReq.detectsDarkOnLight = true
                roiContourReq.maximumImageDimension = 512

                let roiHandler = VNImageRequestHandler(cgImage: roiCG, orientation: .up, options: [:])
                do {
                    try roiHandler.perform([roiMaskReq, roiContourReq])
                } catch {
                    try? roiHandler.perform([roiContourReq])
                }

                let tapInROI = CameraDuoCore.NormalizedPoint(
                    x: min(max((tapBufPt.x - roiPatch.x) / roiPatch.width, 0.0), 1.0),
                    y: min(max((tapBufPt.y - roiPatch.y) / roiPatch.height, 0.0), 1.0)
                )

                if let obs = roiMaskReq.results?.first {
                    let maskBuf = obs.instanceMask
                    if CVPixelBufferGetPixelFormatType(maskBuf) == kCVPixelFormatType_OneComponent8 {
                        CVPixelBufferLockBaseAddress(maskBuf, .readOnly)
                        defer { CVPixelBufferUnlockBaseAddress(maskBuf, .readOnly) }
                        if let base = CVPixelBufferGetBaseAddress(maskBuf),
                           let roiBox = self.extractHandSeveredBox(
                               maskBytes: base.assumingMemoryBound(to: UInt8.self),
                               maskWidth: CVPixelBufferGetWidth(maskBuf),
                               maskHeight: CVPixelBufferGetHeight(maskBuf),
                               maskBytesPerRow: CVPixelBufferGetBytesPerRow(maskBuf),
                               referenceCGImage: roiCG,
                               tapPoint: tapInROI
                           ),
                           roiBox.width <= 0.84 && roiBox.height <= 0.84 {
                            let fullBufBox = SubjectTrackerState.mapROIBoxToFullBuffer(roiBox, roiPatch: roiPatch)
                            let candidateVF = fullBufBox.bufferToViewfinder(
                                bufferAspect: bufferAspect,
                                viewportAspect: viewportAspect
                            )
                            if candidateVF.area <= 0.30 {
                                instanceVFBox = candidateVF
                            }
                        }
                    }
                }

                if let contourObs = roiContourReq.results?.first {
                    for contour in contourObs.topLevelContours {
                        let bb = contour.normalizedPath.boundingBox
                        guard bb.width >= 0.08 && bb.height >= 0.08 && bb.width <= 0.84 && bb.height <= 0.84 else {
                            continue
                        }
                        let roiBox = CameraDuoCore.NormalizedRect.fromVisionBottomLeft(
                            x: Double(bb.origin.x),
                            y: Double(bb.origin.y),
                            width: Double(bb.size.width),
                            height: Double(bb.size.height)
                        )
                        let fullBufBox = SubjectTrackerState.mapROIBoxToFullBuffer(roiBox, roiPatch: roiPatch)
                        let vfBox = fullBufBox.bufferToViewfinder(
                            bufferAspect: bufferAspect,
                            viewportAspect: viewportAspect
                        )
                        if vfBox.contains(viewfinderPoint) {
                            roiContourVFBoxes.append(vfBox)
                        }
                    }
                }
            }

            // Tier 2: Full-frame Foreground Instance Mask (with hand-severing BFS!) + Rectangles + Saliency
            var rectBoxes: [CameraDuoCore.NormalizedRect] = []
            var salientBoxes: [CameraDuoCore.NormalizedRect] = []
            if instanceVFBox == nil {
                let fullCGForHandSever = self.renderOrientedFullFrameCGImage(
                    pixelBuffer: pixelBuffer,
                    cgOrientation: cgOrientation,
                    maxDimension: 256.0
                )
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
                    try? handler.perform([rectReq, saliencyReq])
                }

                if let obs = maskReq.results?.first {
                    let maskBuf = obs.instanceMask
                    if CVPixelBufferGetPixelFormatType(maskBuf) == kCVPixelFormatType_OneComponent8 {
                        CVPixelBufferLockBaseAddress(maskBuf, .readOnly)
                        defer { CVPixelBufferUnlockBaseAddress(maskBuf, .readOnly) }
                        if let base = CVPixelBufferGetBaseAddress(maskBuf) {
                            let extracted: CameraDuoCore.NormalizedRect?
                            if let fullCG = fullCGForHandSever {
                                extracted = self.extractHandSeveredBox(
                                    maskBytes: base.assumingMemoryBound(to: UInt8.self),
                                    maskWidth: CVPixelBufferGetWidth(maskBuf),
                                    maskHeight: CVPixelBufferGetHeight(maskBuf),
                                    maskBytesPerRow: CVPixelBufferGetBytesPerRow(maskBuf),
                                    referenceCGImage: fullCG,
                                    tapPoint: tapBufPt
                                )
                            } else {
                                extracted = SubjectTrackerState.extractInstanceBoundingBox(
                                    maskBytes: base.assumingMemoryBound(to: UInt8.self),
                                    width: CVPixelBufferGetWidth(maskBuf),
                                    height: CVPixelBufferGetHeight(maskBuf),
                                    bytesPerRow: CVPixelBufferGetBytesPerRow(maskBuf),
                                    tapBufferPoint: tapBufPt,
                                    outlierTrimPercent: 4
                                )
                            }
                            if let bufBox = extracted {
                                let candidateVF = bufBox.bufferToViewfinder(
                                    bufferAspect: bufferAspect,
                                    viewportAspect: viewportAspect
                                )
                                // Allow close-up whole plushies/objects up to 56% frame area (with hand cleanly severed!)
                                if candidateVF.area <= 0.56 && candidateVF.width <= 0.90 && candidateVF.height <= 0.85 {
                                    instanceVFBox = candidateVF
                                }
                            }
                        }
                    }
                }

                rectBoxes = (rectReq.results ?? []).map { mapVisionBox($0.boundingBox) }
                salientBoxes = (saliencyReq.results?.first?.salientObjects ?? []).map { mapVisionBox($0.boundingBox) }
            }

            let maskOrFallbackBox = SubjectTrackerState.selectBestSegmentedObjectBox(
                at: viewfinderPoint,
                instanceBox: instanceVFBox,
                rectangleBoxes: rectBoxes,
                roiContourBoxes: roiContourVFBoxes,
                salientBoxes: salientBoxes
            )
            let bestBox = SubjectTrackerState.fuseCinematicAndMaskBox(
                cinematicBox: cinematicVFBox,
                cinematicConfidence: cinematicConfidence,
                maskBox: maskOrFallbackBox
            )
            completion(bestBox)
        }
    }

    /// Processes a live camera `CVPixelBuffer` for both:
    /// 1. Smooth 25Hz `VNTrackObjectRequest(.accurate)` + Hybrid Neural Foreground/Depth & Appearance Re-ID rescue
    /// 2. Multi-region discovery (~7 Hz while scanning; skipped while pinned with Auto-Zoom OFF to cut heat ~75%!)
    public func processFrame(
        pixelBuffer: CVPixelBuffer,
        rightEyePixelBuffer: CVPixelBuffer? = nil,
        rightEyeCropScale: Double = 1.0,
        enabledCategories: Set<TrackableSubjectCategory>,
        previewRotationAngle: CGFloat,
        viewportSize: CGSize,
        skipBackgroundDiscoveryWhenPinned: Bool = true,
        isThermallyThrottled: Bool = false,
        onTrackedObjectUpdate: (@Sendable (CameraDuoCore.NormalizedRect, Double) -> Void)? = nil,
        onTrackedObjectReacquiring: (@Sendable () -> Void)? = nil,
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

        let hasPinnedTarget = activeTrackObservation != nil
        let effectiveTrackInterval = isThermallyThrottled ? 0.065 : minTrackIntervalSeconds
        let shouldTrack = hasPinnedTarget
            && !isTrackingFrame
            && (now - lastTrackAt) >= effectiveTrackInterval
        if shouldTrack {
            isTrackingFrame = true
            lastTrackAt = now
        }

        let usingCinematicPrimary: Bool = {
            #if canImport(Cinematic)
            return CNObjectTracker.isSupported
            #else
            return false
            #endif
        }()
        let needLegacyAppearance = !usingCinematicPrimary || !vitTracker.isAvailable

        let needInitialAppearance = hasPinnedTarget && needLegacyAppearance && needsInitialAppearanceCapture
        let needDiverseViewSample = hasPinnedTarget
            && needLegacyAppearance
            && !needInitialAppearance
            && consecutiveTrackMisses == 0
            && lastTrackConfidence >= 0.85
            && referenceColorSignatures.count < 3
            && (now - lastAppearanceRefreshAt) >= 2.2
        if needInitialAppearance || needDiverseViewSample {
            needsInitialAppearanceCapture = false
            lastAppearanceRefreshAt = now
        }
        let appearanceGen = trackGeneration
        let appearanceVFBox = lastTrackedViewfinderBox

        // Major thermal win: when Apple Cinematic `CNObjectTracker` + `ViTTrack` hybrid is active,
        // Z-depth scaling is handled natively by `CNObjectTracker` (~4–8 ms) and multi-scale/global
        // re-acquisition runs directly on `trackQueue` (~2 ms), eliminating expensive 2.4s 4K foreground mask scans!
        let isNeedingRescue = hasPinnedTarget && (consecutiveTrackMisses >= 3 || lastTrackConfidence < 0.52)
        let allowHealthyDepthSync = !usingCinematicPrimary && isTrackingCustomObject && !isThermallyThrottled
        let allowLegacyRescue = !(usingCinematicPrimary && vitTracker.isAvailable)
        let rescueCadence = isNeedingRescue ? minRescueIntervalSeconds : healthyDepthSyncIntervalSeconds
        let shouldReanchor = hasPinnedTarget
            && allowLegacyRescue
            && !isReanchoring
            && (isNeedingRescue || allowHealthyDepthSync)
            && (now - lastReanchorAt) >= rescueCadence
        if shouldReanchor {
            isReanchoring = true
            lastReanchorAt = now
        }

        // Major thermal optimization: when already locked on a pinned target and Auto-Zoom is OFF,
        // skip running the 5 background category neural networks completely!
        let allowCategoryDiscovery = !(hasPinnedTarget && skipBackgroundDiscoveryWhenPinned)
        let effectiveDetectInterval = hasPinnedTarget
            ? pinnedDetectIntervalSeconds
            : minDetectIntervalSeconds
        let shouldDetect = allowCategoryDiscovery
            && !enabledCategories.isEmpty
            && !isDetecting
            && (now - lastDetectAt) >= effectiveDetectInterval
        if shouldDetect {
            isDetecting = true
            lastDetectAt = now
        }
        stateLock.unlock()

        if (needInitialAppearance || needDiverseViewSample), let vfBox = appearanceVFBox {
            let bufBox = vfBox.viewfinderToBuffer(bufferAspect: bufferAspect, viewportAspect: viewportAspect)
            detectQueue.async { [weak self] in
                self?.captureReferenceAppearance(
                    pixelBuffer: pixelBuffer,
                    cgOrientation: cgOrientation,
                    bufferBox: bufBox,
                    generation: appearanceGen,
                    isInitial: needInitialAppearance
                )
            }
        }

        if shouldTrack {
            trackQueue.async { [weak self] in
                guard let self else { return }
                defer {
                    self.stateLock.lock()
                    self.isTrackingFrame = false
                    self.stateLock.unlock()
                }
                self.runObjectTrackStep(
                    pixelBuffer: pixelBuffer,
                    rightEyePixelBuffer: rightEyePixelBuffer,
                    rightEyeCropScale: rightEyeCropScale,
                    cgOrientation: cgOrientation,
                    bufferAspect: bufferAspect,
                    viewportAspect: viewportAspect,
                    onUpdate: onTrackedObjectUpdate,
                    onReacquiring: onTrackedObjectReacquiring,
                    onLost: onTrackedObjectLost
                )
            }
        }

        if shouldReanchor {
            detectQueue.async { [weak self] in
                guard let self else { return }
                defer {
                    self.stateLock.lock()
                    self.isReanchoring = false
                    self.stateLock.unlock()
                }
                self.runHybridNeuralReIDRescueStep(
                    pixelBuffer: pixelBuffer,
                    cgOrientation: cgOrientation,
                    bufferAspect: bufferAspect,
                    viewportAspect: viewportAspect,
                    isActiveRescue: isNeedingRescue,
                    onUpdate: onTrackedObjectUpdate
                )
            }
        }

        if shouldDetect {
            detectQueue.async { [weak self] in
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

    /// Deterministic synchronous frame-stepping hook for automated E2E tests (runs `runObjectTrackStep` directly
    /// on `trackQueue.sync` with zero wall-clock sleep or race conditions).
    public func stepTrackedObjectSynchronouslyForTesting(
        pixelBuffer: CVPixelBuffer,
        rightEyePixelBuffer: CVPixelBuffer? = nil,
        rightEyeCropScale: Double = 1.0,
        previewRotationAngle: CGFloat = 0,
        viewportSize: CGSize,
        onTrackedObjectUpdate: (@Sendable (CameraDuoCore.NormalizedRect, Double) -> Void)? = nil,
        onTrackedObjectReacquiring: (@Sendable () -> Void)? = nil,
        onTrackedObjectLost: (@Sendable () -> Void)? = nil
    ) {
        let cgOrientation = Self.cgOrientation(forPreviewRotationAngle: previewRotationAngle)
        let rawW = Double(CVPixelBufferGetWidth(pixelBuffer))
        let rawH = Double(CVPixelBufferGetHeight(pixelBuffer))
        let isQuarterTurn = (cgOrientation == .right || cgOrientation == .left)
        let orientedW = isQuarterTurn ? rawH : rawW
        let orientedH = isQuarterTurn ? rawW : rawH
        let bufferAspect = orientedH > 0 ? (orientedW / orientedH) : (16.0 / 9.0)
        let viewportAspect = viewportSize.height > 0 ? Double(viewportSize.width / viewportSize.height) : bufferAspect
        stateLock.lock()
        lastKnownBufferAspect = bufferAspect
        lastKnownViewportAspect = viewportAspect
        stateLock.unlock()

        trackQueue.sync {
            self.runObjectTrackStep(
                pixelBuffer: pixelBuffer,
                rightEyePixelBuffer: rightEyePixelBuffer,
                rightEyeCropScale: rightEyeCropScale,
                cgOrientation: cgOrientation,
                bufferAspect: bufferAspect,
                viewportAspect: viewportAspect,
                onUpdate: onTrackedObjectUpdate,
                onReacquiring: onTrackedObjectReacquiring,
                onLost: onTrackedObjectLost
            )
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
        rightEyePixelBuffer: CVPixelBuffer? = nil,
        rightEyeCropScale: Double = 1.0,
        cgOrientation: CGImagePropertyOrientation,
        bufferAspect: Double,
        viewportAspect: Double,
        onUpdate: (@Sendable (CameraDuoCore.NormalizedRect, Double) -> Void)?,
        onReacquiring: (@Sendable () -> Void)?,
        onLost: (@Sendable () -> Void)?
    ) {
        stateLock.lock()
        guard let currentObs = activeTrackObservation else {
            stateLock.unlock()
            return
        }
        let capturedGen = trackGeneration
        let seq = sequenceHandler
        let useViT = vitTracker.isAvailable
        let needInitViT = needsViTTemplateInit
        let currentSearchBox = vitSearchBufferBox ?? CameraDuoCore.NormalizedRect.fromVisionBottomLeft(
            x: Double(currentObs.boundingBox.origin.x),
            y: Double(currentObs.boundingBox.origin.y),
            width: Double(currentObs.boundingBox.size.width),
            height: Double(currentObs.boundingBox.size.height)
        )
        let lockedSizeCG = lockedVisionTemplateSize
        let occludedNow = isCurrentlyOccluded
        let refSigs = referenceColorSignatures
        let localCNNeedsStart = cnNeedsStart
        let localCNIsActive = cnIsActive
        let localCNLowColorStreak = cnLowColorStreak
        let localCNActiveFrames = cnActiveFrameCounter
        let localCNAuditFailStreak = cnAuditFailStreak
        let localCNPendingReacquire = cnPendingReacquireBox
        let localCNInitialBox = cnInitialBufferBox ?? currentSearchBox
        let localCNLastBox = cnLastBufferBox ?? currentSearchBox
        let localCNAnchorSig = cnAnchorColorSignature
        let localPriorDisp = cnPriorSubjectDisparity
        let localMissedStreak = consecutiveTrackMisses
        stateLock.unlock()

        // Tier 0 Primary Path: Apple First-Party Cinematic Mode `CNObjectTracker` (~4–8 ms Metal/ANE)
        // + Real Stereo Disparity (`DisparityFloat16`) + Immutable Frame-1 `ViTTrack` Structural Audit & Re-Acquirer!
        #if canImport(Cinematic)
        if let cnTracker = cinematicLiveTracker,
           let metalPB = renderIntoReusableLiveMetalBuffer(
               pixelBuffer: pixelBuffer,
               cgOrientation: cgOrientation,
               maxDimension: 640.0
           ),
           let dispBundle = obtainTrackingDisparityBuffer(
               leftMetalPB: metalPB,
               rightEyePixelBuffer: rightEyePixelBuffer,
               cgOrientation: cgOrientation,
               rightEyeCropScale: rightEyeCropScale
           ) {
            let dispPB = dispBundle.pixelBuffer
            // 1. Lazy initialization when `startTrackingObject` didn't receive an initial pixel buffer
            if localCNNeedsStart {
                let anchorSig = localCNAnchorSig ?? Self.extractColorSignatureFromBGRA(metalPB, normalizedBox: localCNInitialBox)
                if useViT && (needInitViT || !vitTracker.isInitialized) {
                    _ = vitTracker.initializeAnchorTemplate(
                        pixelBuffer: pixelBuffer,
                        cgOrientation: cgOrientation,
                        bufferBox: localCNInitialBox
                    )
                }
                cnTracker.resetDetectionTrack()
                let cnBounds = CGRect(
                    x: min(max(localCNInitialBox.x, 0.0), 0.98),
                    y: min(max(localCNInitialBox.y, 0.0), 0.98),
                    width: min(max(localCNInitialBox.width, 0.02), 1.0),
                    height: min(max(localCNInitialBox.height, 0.02), 1.0)
                )
                let started = cnTracker.startTracking(
                    at: nextCinematicTimestamp(),
                    within: cnBounds,
                    sourceImage: metalPB,
                    sourceDisparity: dispPB
                )
                stateLock.lock()
                if trackGeneration == capturedGen && activeTrackObservation != nil {
                    cnNeedsStart = false
                    cnIsActive = started
                    cnLastBufferBox = localCNInitialBox
                    cnLowColorStreak = 0
                    if !anchorSig.bins.isEmpty {
                        cnAnchorColorSignature = anchorSig
                    }
                    needsViTTemplateInit = false
                }
                stateLock.unlock()
                return
            }

            // 2. Active Apple Cinematic `continueTracking` with native Z-depth scaling + 0.05ms color anti-hijack guard
            if localCNIsActive {
                let pred = cnTracker.continueTracking(
                    at: nextCinematicTimestamp(),
                    sourceImage: metalPB,
                    sourceDisparity: dispPB
                )
                let predRect: CameraDuoCore.NormalizedRect? = pred.map {
                    let b = $0.normalizedBounds
                    return CameraDuoCore.NormalizedRect(
                        x: Double(b.origin.x),
                        y: Double(b.origin.y),
                        width: Double(b.size.width),
                        height: Double(b.size.height)
                    )
                }
                let predConf: Double? = pred.map { Double($0.confidence) }
                let colorSim: Double? = {
                    guard let predRect,
                          let anchor = localCNAnchorSig,
                          !anchor.bins.isEmpty,
                          predRect.width >= 0.012,
                          predRect.height >= 0.012 else { return nil }
                    let curSig = Self.extractColorSignatureFromBGRA(metalPB, normalizedBox: predRect)
                    return curSig.bins.isEmpty ? nil : anchor.similarity(to: curSig)
                }()

                let verdict = CinematicTrackingGate.evaluatePrimary(
                    predictedBox: predRect,
                    confidence: predConf,
                    colorSimilarity: colorSim,
                    previousLowColorStreak: localCNLowColorStreak,
                    initialArea: localCNInitialBox.area
                )

                switch verdict {
                case .locked(let verifiedBufBox, let conf, let nextStreak):
                    let nextActiveFrame = localCNActiveFrames + 1
                    var finalBufBox = verifiedBufBox
                    var finalConf = conf
                    var nextAuditFail = localCNAuditFailStreak
                    var structuralHijacked = false

                    // Measure real physical stereo disparity inside the tracked box when stereo pair is active
                    let measuredDisparity: Double? = {
                        guard dispBundle.isRealStereo else { return nil }
                        let normRect = CGRect(
                            x: verifiedBufBox.x,
                            y: verifiedBufBox.y,
                            width: verifiedBufBox.width,
                            height: verifiedBufBox.height
                        )
                        let priorF = localPriorDisp.map { Float($0) } ?? Float.nan
                        let appleDisp = CNDetection.disparity(
                            in: normRect,
                            sourceDisparity: dispPB,
                            detectionType: .custom,
                            priorDisparity: priorF
                        )
                        if appleDisp.isFinite && appleDisp > 0.05 {
                            return Double(appleDisp)
                        }
                        if let map = dispBundle.disparityMap {
                            return StereoDisparityEstimator.medianDisparity(
                                in: verifiedBufBox,
                                disparityMap: map,
                                width: dispBundle.width,
                                height: dispBundle.height
                            )
                        }
                        return nil
                    }()
                    let depthCliffDetected = CinematicTrackingGate.isSuddenBackgroundDepthCliff(
                        priorDisparity: localPriorDisp,
                        currentDisparity: measuredDisparity,
                        colorSimilarity: colorSim
                    )

                    // Periodic 0.7ms immutable Frame-1 `ViTTrack` structural audit (every 3rd frame, or IMMEDIATELY
                    // whenever CN confidence/color softens OR stereo depth shows a sudden foreground -> background cliff!)
                    let shouldRunStructuralAudit = useViT
                        && vitTracker.isInitialized
                        && (nextActiveFrame % 3 == 0 || conf < 0.72 || (colorSim ?? 1.0) < 0.72 || depthCliffDetected)
                    if shouldRunStructuralAudit,
                       let auditStep = vitTracker.trackStep(
                           pixelBuffer: pixelBuffer,
                           cgOrientation: cgOrientation,
                           searchAroundBox: verifiedBufBox,
                           isOccluded: false,
                           searchFactorOverride: 3.2
                       ) {
                        let vitColorSim: Double? = {
                            guard let anchor = localCNAnchorSig, !anchor.bins.isEmpty else { return nil }
                            let curSig = Self.extractColorSignatureFromBGRA(metalPB, normalizedBox: auditStep.rawBufferBox)
                            return curSig.bins.isEmpty ? nil : anchor.similarity(to: curSig)
                        }()
                        let auditVerdict = CinematicTrackingGate.evaluateStructuralAudit(
                            cnBox: verifiedBufBox,
                            vitBox: auditStep.rawBufferBox,
                            vitConfidence: auditStep.rawConfidence,
                            vitColorSimilarity: vitColorSim,
                            previousFailStreak: localCNAuditFailStreak
                        )
                        switch auditVerdict {
                        case .confirmed:
                            nextAuditFail = 0
                        case .uncertain(let failCount):
                            nextAuditFail = failCount
                        case .selfHeal(let correctedBox, let vitConf):
                            // CN drifted onto adjacent background while ViT clearly sees our real Frame-1 target nearby ->
                            // restart CNObjectTracker right back onto the real target without losing lock!
                            let healRect = CGRect(
                                x: min(max(correctedBox.x, 0.0), 0.98),
                                y: min(max(correctedBox.y, 0.0), 0.98),
                                width: min(max(correctedBox.width, 0.02), 1.0),
                                height: min(max(correctedBox.height, 0.02), 1.0)
                            )
                            cnTracker.resetDetectionTrack()
                            if cnTracker.startTracking(
                                at: nextCinematicTimestamp(),
                                within: healRect,
                                sourceImage: metalPB,
                                sourceDisparity: dispPB
                            ) {
                                finalBufBox = correctedBox
                                finalConf = max(conf, vitConf)
                                nextAuditFail = 0
                            } else {
                                structuralHijacked = true
                            }
                        case .hijacked:
                            cnTracker.resetDetectionTrack()
                            structuralHijacked = true
                        }
                    }

                    if structuralHijacked {
                        var brakeNow = false
                        stateLock.lock()
                        if trackGeneration == capturedGen && activeTrackObservation != nil {
                            cnIsActive = false
                            cnLowColorStreak = 0
                            cnAuditFailStreak = 0
                            cnPendingReacquireBox = nil
                            isCurrentlyOccluded = true
                            consecutiveTrackMisses = 1
                            lastTrackConfidence = 0.0
                            brakeNow = true
                        }
                        stateLock.unlock()
                        if brakeNow {
                            onReacquiring?()
                        }
                        return
                    }

                    let vfRect = finalBufBox.bufferToViewfinder(
                        bufferAspect: bufferAspect,
                        viewportAspect: viewportAspect
                    )
                    var stillCurrent = false
                    stateLock.lock()
                    if trackGeneration == capturedGen && activeTrackObservation != nil {
                        stillCurrent = true
                        consecutiveTrackMisses = 0
                        isCurrentlyOccluded = false
                        cnActiveFrameCounter = nextActiveFrame
                        cnAuditFailStreak = nextAuditFail
                        cnPendingReacquireBox = nil
                        cnLastBufferBox = finalBufBox
                        vitSearchBufferBox = finalBufBox
                        cnLowColorStreak = nextStreak
                        if let measuredDisparity, measuredDisparity.isFinite {
                            if let prevDisp = cnPriorSubjectDisparity {
                                cnPriorSubjectDisparity = prevDisp * 0.85 + measuredDisparity * 0.15
                            } else {
                                cnPriorSubjectDisparity = measuredDisparity
                            }
                        }
                        lastTrackedViewfinderBox = vfRect
                        lastTrackConfidence = finalConf
                    }
                    stateLock.unlock()
                    if stillCurrent {
                        onUpdate?(vfRect, finalConf)
                    }
                    return

                case .dropped, .hijacked:
                    if verdict == .hijacked {
                        cnTracker.resetDetectionTrack()
                    }
                    var brakeNow = false
                    stateLock.lock()
                    if trackGeneration == capturedGen && activeTrackObservation != nil {
                        cnIsActive = false
                        cnLowColorStreak = 0
                        cnAuditFailStreak = 0
                        cnPendingReacquireBox = nil
                        isCurrentlyOccluded = true
                        consecutiveTrackMisses = 1
                        lastTrackConfidence = 0.0
                        brakeNow = true
                    }
                    stateLock.unlock()
                    if brakeNow {
                        // Instant Frame-1 DockKit velocity brake (0ms inertia overshoot!)
                        onReacquiring?()
                    }
                    return
                }
            }

            // 3. Re-Acquiring State (`cnIsActive == false`):
            //    Run immutable Frame-1 `ViTTrack` multi-scale local + 3-point horizontal global probe (~2ms total),
            //    verify against Frame-1 BGRA color signature + 2-frame temporal confirmation, strictly validate
            //    optional `CNObjectTracker.findObject` snap, and wake `CNObjectTracker.startTracking` seamlessly!
            let nextMissCount = localMissedStreak + 1
            if nextMissCount >= maxConsecutiveMissesBeforeDrop {
                var lost = false
                stateLock.lock()
                if trackGeneration == capturedGen && activeTrackObservation != nil {
                    activeTrackObservation = nil
                    vitSearchBufferBox = nil
                    cnInitialBufferBox = nil
                    cnLastBufferBox = nil
                    cnNeedsStart = false
                    cnIsActive = false
                    cnLowColorStreak = 0
                    cnActiveFrameCounter = 0
                    cnAuditFailStreak = 0
                    cnPendingReacquireBox = nil
                    cnAnchorColorSignature = nil
                    isCurrentlyOccluded = false
                    vitTracker.reset()
                    sequenceHandler = VNSequenceRequestHandler()
                    trackGeneration &+= 1
                    consecutiveTrackMisses = 0
                    lost = true
                }
                stateLock.unlock()
                cnTracker.resetDetectionTrack()
                if lost {
                    onLost?()
                }
                return
            }

            var nextPendingReacquire: CameraDuoCore.NormalizedRect? = nil
            if useViT && vitTracker.isInitialized {
                let smallLast = CameraDuoCore.NormalizedRect(
                    x: max(0.0, localCNLastBox.center.x - localCNLastBox.width * 0.30),
                    y: max(0.0, localCNLastBox.center.y - localCNLastBox.height * 0.30),
                    width: max(0.05, localCNLastBox.width * 0.60),
                    height: max(0.05, localCNLastBox.height * 0.60)
                )
                var probes: [(CameraDuoCore.NormalizedRect, Double)] = [
                    (localCNLastBox, 5.2),
                    (smallLast, 4.5)
                ]
                if nextMissCount % 2 == 0 {
                    let sw = max(0.09, localCNInitialBox.width * 0.75)
                    let sh = max(0.09, localCNInitialBox.height * 0.75)
                    for cx in [0.20, 0.50, 0.80] {
                        probes.append((
                            CameraDuoCore.NormalizedRect(
                                x: min(max(cx - sw / 2.0, 0.0), 1.0 - sw),
                                y: min(max(0.50 - sh / 2.0, 0.0), 1.0 - sh),
                                width: sw,
                                height: sh
                            ),
                            5.0
                        ))
                    }
                }

                var bestCand: (box: CameraDuoCore.NormalizedRect, conf: Double, csim: Double?)?
                for (probeBox, factor) in probes {
                    if let step = vitTracker.trackStep(
                        pixelBuffer: pixelBuffer,
                        cgOrientation: cgOrientation,
                        searchAroundBox: probeBox,
                        isOccluded: true,
                        searchFactorOverride: factor
                    ) {
                        let csim: Double? = {
                            guard let anchor = localCNAnchorSig, !anchor.bins.isEmpty else { return nil }
                            let curSig = Self.extractColorSignatureFromBGRA(metalPB, normalizedBox: step.rawBufferBox)
                            return curSig.bins.isEmpty ? nil : anchor.similarity(to: curSig)
                        }()
                        if CinematicTrackingGate.shouldAcceptReacquire(
                            vitConfidence: step.rawConfidence,
                            colorSimilarity: csim
                        ) {
                            if bestCand == nil || step.rawConfidence > bestCand!.conf {
                                bestCand = (step.rawBufferBox, step.rawConfidence, csim)
                            }
                        }
                    }
                }

                if let cand = bestCand {
                    let decision = CinematicTrackingGate.evaluateReacquireConfirmation(
                        candidateBox: cand.box,
                        vitConfidence: cand.conf,
                        colorSimilarity: cand.csim,
                        previousPendingBox: localCNPendingReacquire
                    )
                    switch decision {
                    case .reject:
                        nextPendingReacquire = nil
                    case .pendingConfirmation(let pendingBox):
                        nextPendingReacquire = pendingBox
                    case .wake(let confirmedBox, let confirmedConf):
                        var wakeBox = confirmedBox
                        let snapPt = CGPoint(
                            x: min(max(confirmedBox.center.x, 0.02), 0.98),
                            y: min(max(confirmedBox.center.y, 0.02), 0.98)
                        )
                        if let snap = cnTracker.findObject(at: snapPt, sourceImage: metalPB) {
                            let sb = snap.normalizedBounds
                            let snapRect = CameraDuoCore.NormalizedRect(
                                x: Double(sb.origin.x),
                                y: Double(sb.origin.y),
                                width: Double(sb.size.width),
                                height: Double(sb.size.height)
                            )
                            let snapSim: Double? = {
                                guard let anchor = localCNAnchorSig, !anchor.bins.isEmpty else { return nil }
                                let s = Self.extractColorSignatureFromBGRA(metalPB, normalizedBox: snapRect)
                                return s.bins.isEmpty ? nil : anchor.similarity(to: s)
                            }()
                            if CinematicTrackingGate.shouldUseFindObjectSnap(
                                snapBox: snapRect,
                                snapConfidence: Double(snap.confidence),
                                snapColorSimilarity: snapSim,
                                vitCandidateBox: confirmedBox
                            ) {
                                wakeBox = snapRect
                            }
                        }

                        let wakeCGRect = CGRect(
                            x: min(max(wakeBox.x, 0.0), 0.98),
                            y: min(max(wakeBox.y, 0.0), 0.98),
                            width: min(max(wakeBox.width, 0.02), 1.0),
                            height: min(max(wakeBox.height, 0.02), 1.0)
                        )
                        cnTracker.resetDetectionTrack()
                        if cnTracker.startTracking(
                            at: nextCinematicTimestamp(),
                            within: wakeCGRect,
                            sourceImage: metalPB,
                            sourceDisparity: dispPB
                        ) {
                            let vfRect = wakeBox.bufferToViewfinder(
                                bufferAspect: bufferAspect,
                                viewportAspect: viewportAspect
                            )
                            let wakeConf = max(0.85, confirmedConf)
                            var committed = false
                            stateLock.lock()
                            if trackGeneration == capturedGen && activeTrackObservation != nil {
                                cnIsActive = true
                                cnLastBufferBox = wakeBox
                                vitSearchBufferBox = wakeBox
                                cnLowColorStreak = 0
                                cnActiveFrameCounter = 0
                                cnAuditFailStreak = 0
                                cnPendingReacquireBox = nil
                                isCurrentlyOccluded = false
                                consecutiveTrackMisses = 0
                                lastTrackConfidence = wakeConf
                                lastTrackedViewfinderBox = vfRect
                                committed = true
                            }
                            stateLock.unlock()
                            if committed {
                                onUpdate?(vfRect, wakeConf)
                            }
                            return
                        }
                    }
                }
            }

            stateLock.lock()
            if trackGeneration == capturedGen && activeTrackObservation != nil {
                consecutiveTrackMisses = nextMissCount
                cnPendingReacquireBox = nextPendingReacquire
                isCurrentlyOccluded = true
                lastTrackConfidence = 0.0
            }
            stateLock.unlock()
            return
        }
        #endif

        // Fallback Path 1: 440 KB CoreML Vision-Transformer Tracker (`ViTTrack`, ~0.7–1.5 ms on ANE)
        // Uses an IMMUTABLE Frame-1 anchor template + foreground occlusion & color anti-hijack gate!
        if useViT {
            if needInitViT || !vitTracker.isInitialized {
                let anchorSig = vitTracker.initializeAnchorTemplate(
                    pixelBuffer: pixelBuffer,
                    cgOrientation: cgOrientation,
                    bufferBox: currentSearchBox
                )
                stateLock.lock()
                if trackGeneration == capturedGen {
                    needsViTTemplateInit = false
                    vitSearchBufferBox = currentSearchBox
                    if let anchorSig, !anchorSig.bins.isEmpty, referenceColorSignatures.isEmpty {
                        referenceColorSignatures = [anchorSig]
                    }
                }
                stateLock.unlock()
                return
            }

            if let step = vitTracker.trackStep(
                pixelBuffer: pixelBuffer,
                cgOrientation: cgOrientation,
                searchAroundBox: currentSearchBox,
                isOccluded: occludedNow
            ) {
                let colorSim: Double? = refSigs.isEmpty
                    ? nil
                    : refSigs.map { $0.similarity(to: step.candidateSignature) }.max()
                let lockedPair = (
                    width: Double(lockedSizeCG?.width ?? CGFloat(currentSearchBox.width)),
                    height: Double(lockedSizeCG?.height ?? CGFloat(currentSearchBox.height))
                )
                let verdict = ViTTrackOcclusionGate.evaluate(
                    rawConfidence: step.rawConfidence,
                    hanningConfidence: step.hanningConfidence,
                    colorSimilarity: colorSim,
                    rawBox: step.rawBufferBox,
                    lastVerifiedBox: currentSearchBox,
                    lockedSize: lockedPair,
                    isCurrentlyOccluded: occludedNow
                )

                switch verdict {
                case .locked(let verifiedBufBox, let conf):
                    let vfRect = verifiedBufBox.bufferToViewfinder(
                        bufferAspect: bufferAspect,
                        viewportAspect: viewportAspect
                    )
                    var stillCurrent = false
                    stateLock.lock()
                    if trackGeneration == capturedGen && activeTrackObservation != nil {
                        stillCurrent = true
                        consecutiveTrackMisses = 0
                        isCurrentlyOccluded = false
                        vitSearchBufferBox = verifiedBufBox
                        lastTrackedViewfinderBox = vfRect
                        lastTrackConfidence = conf
                        // Gently adapt locked size only on strong high-confidence matches (Z-depth approach/retreat)
                        if step.rawConfidence >= 0.72, let curLocked = lockedVisionTemplateSize {
                            lockedVisionTemplateSize = CGSize(
                                width: curLocked.width + (CGFloat(verifiedBufBox.width) - curLocked.width) * 0.12,
                                height: curLocked.height + (CGFloat(verifiedBufBox.height) - curLocked.height) * 0.12
                            )
                        }
                    }
                    stateLock.unlock()
                    if stillCurrent {
                        onUpdate?(vfRect, conf)
                    }
                    return

                case .occluded:
                    // Foreground object passed in front or target left local window:
                    // FREEZE vitSearchBufferBox AND brake DockKit gimbal on FRAME 1 (0ms inertia overshoot!)
                    var enteredReacquire = false
                    var lost = false
                    stateLock.lock()
                    if trackGeneration == capturedGen && activeTrackObservation != nil {
                        consecutiveTrackMisses += 1
                        isCurrentlyOccluded = true
                        lastTrackConfidence = min(step.rawConfidence, 0.25)
                        if consecutiveTrackMisses == 2 {
                            enteredReacquire = true
                        }
                        if consecutiveTrackMisses >= maxConsecutiveMissesBeforeDrop {
                            activeTrackObservation = nil
                            vitSearchBufferBox = nil
                            isCurrentlyOccluded = false
                            vitTracker.reset()
                            sequenceHandler = VNSequenceRequestHandler()
                            trackGeneration &+= 1
                            consecutiveTrackMisses = 0
                            lost = true
                        }
                    }
                    stateLock.unlock()
                    if enteredReacquire {
                        onReacquiring?()
                    }
                    if lost {
                        onLost?()
                    }
                    return
                }
            }
        }

        // Fallback Path: Apple Vision VNTrackObjectRequest(.accurate) if CoreML model unavailable
        let request = VNTrackObjectRequest(detectedObjectObservation: currentObs)
        request.trackingLevel = .accurate

        do {
            try seq.perform([request], on: pixelBuffer, orientation: cgOrientation)
        } catch {
            return
        }

        if let nextObs = request.results?.first as? VNDetectedObjectObservation,
           nextObs.confidence >= 0.24 {
            let b = nextObs.boundingBox
            let rawBufferRect = CameraDuoCore.NormalizedRect.fromVisionBottomLeft(
                x: Double(b.origin.x),
                y: Double(b.origin.y),
                width: Double(b.size.width),
                height: Double(b.size.height)
            )

            // HARD Anti-Inflation Scale Lock:
            // - Emits clamped width/height strictly within 0.86x...1.14x of lockedSize centered on rawBufferRect.center.
            // - NEVER blindly resets `sequenceHandler` onto background pixels (which would make KCF forget the plushie
            //   and lock onto empty desk!). Only rejects catastrophic >2.2x runaway blowups as a missed frame.
            stateLock.lock()
            let lockedSize = lockedVisionTemplateSize
            let stillCurrent = (trackGeneration == capturedGen && activeTrackObservation != nil)
            var catastrophicBlowup = false
            let effectiveBufferRect: CameraDuoCore.NormalizedRect
            if let lockedSize {
                let scaleW = rawBufferRect.width / max(0.03, Double(lockedSize.width))
                let scaleH = rawBufferRect.height / max(0.03, Double(lockedSize.height))
                if scaleW > 2.2 || scaleH > 2.2 || scaleW < 0.35 || scaleH < 0.35 {
                    catastrophicBlowup = true
                }
                let clamped = SubjectTrackerState.clampTrackedTemplateBox(
                    raw: rawBufferRect,
                    lockedSize: (width: Double(lockedSize.width), height: Double(lockedSize.height))
                )
                effectiveBufferRect = clamped.box
                if stillCurrent && !catastrophicBlowup {
                    consecutiveTrackMisses = 0
                    activeTrackObservation = nextObs
                }
            } else {
                effectiveBufferRect = rawBufferRect
                if stillCurrent {
                    activeTrackObservation = nextObs
                    consecutiveTrackMisses = 0
                }
            }
            stateLock.unlock()
            guard stillCurrent else { return }

            if catastrophicBlowup {
                // Treat runaway blowup as a low-confidence miss so Hybrid Neural Re-ID can recover cleanly
                stateLock.lock()
                let shouldNotifyReacquire: Bool
                if trackGeneration == capturedGen {
                    lastTrackConfidence = 0.20
                    consecutiveTrackMisses += 1
                    shouldNotifyReacquire = (consecutiveTrackMisses == 3)
                } else {
                    shouldNotifyReacquire = false
                }
                stateLock.unlock()
                if shouldNotifyReacquire {
                    onReacquiring?()
                }
                return
            }

            let vfRect = effectiveBufferRect.bufferToViewfinder(
                bufferAspect: bufferAspect,
                viewportAspect: viewportAspect
            )
            stateLock.lock()
            if trackGeneration == capturedGen {
                lastTrackedViewfinderBox = vfRect
                lastTrackConfidence = Double(nextObs.confidence)
            }
            stateLock.unlock()
            onUpdate?(vfRect, Double(nextObs.confidence))
        } else {
            var lost = false
            var enteredReacquire = false
            stateLock.lock()
            if trackGeneration == capturedGen && activeTrackObservation != nil {
                consecutiveTrackMisses += 1
                lastTrackConfidence = 0.0
                if consecutiveTrackMisses == 4 {
                    enteredReacquire = true
                }
                // Keep lock alive for ~6.0s while Hybrid Neural Foreground + Appearance Re-ID searches the frame!
                if consecutiveTrackMisses >= maxConsecutiveMissesBeforeDrop {
                    activeTrackObservation = nil
                    sequenceHandler = VNSequenceRequestHandler()
                    trackGeneration &+= 1
                    consecutiveTrackMisses = 0
                    lost = true
                }
            }
            stateLock.unlock()
            if enteredReacquire {
                onReacquiring?()
            }
            if lost {
                onLost?()
            }
        }
    }

    /// Renders an upright, Metal-compatible `32BGRA` `CVPixelBuffer` (`<= maxDimension`) for Apple's
    /// `Cinematic.CNObjectTracker.findObject(at:sourceImage:)` (~1.5 ms on GPU, one-shot on tap only!).
    private func renderOrientedMetalPixelBuffer(
        pixelBuffer: CVPixelBuffer,
        cgOrientation: CGImagePropertyOrientation,
        maxDimension: CGFloat = 640.0
    ) -> CVPixelBuffer? {
        let oriented = CIImage(cvPixelBuffer: pixelBuffer).oriented(cgOrientation)
        let extent = oriented.extent
        guard extent.width > 16, extent.height > 16 else { return nil }
        let shifted = (extent.origin.x != 0 || extent.origin.y != 0)
            ? oriented.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
            : oriented
        let maxDim = max(shifted.extent.width, shifted.extent.height)
        let scale = min(1.0, maxDimension / max(1.0, maxDim))
        let finalImg = scale < 0.99
            ? shifted.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            : shifted
        let outW = max(16, Int(finalImg.extent.width.rounded()))
        let outH = max(16, Int(finalImg.extent.height.rounded()))
        var outPB: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:]
        ]
        guard CVPixelBufferCreate(
            kCFAllocatorDefault,
            outW,
            outH,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &outPB
        ) == kCVReturnSuccess, let pb = outPB else {
            return nil
        }
        ciContext.render(finalImg, to: pb)
        return pb
    }

    #if canImport(Cinematic)
    /// Real wall-clock monotonic `CMTime` clock (`timescale = 600`, Apple CoreMedia standard) owned strictly
    /// by `trackQueue` so `CNObjectTracker`'s internal velocity prior matches true 15Hz / 25Hz / 30Hz deltas!
    private func nextCinematicTimestamp() -> CMTime {
        let now = ProcessInfo.processInfo.systemUptime
        let monotonic = max(lastCNTimestampSeconds + (1.0 / 120.0), now)
        lastCNTimestampSeconds = monotonic
        return CMTime(seconds: monotonic, preferredTimescale: 600)
    }

    private struct TrackingDisparityBundle {
        let pixelBuffer: CVPixelBuffer
        let isRealStereo: Bool
        let disparityMap: [Float]?
        let width: Int
        let height: Int
    }

    /// Produces a real physical `DisparityFloat16` buffer from synchronized Left (Wide) + Right (Ultra-Wide)
    /// stereo frames (~0.45 ms on GPU+CPU, zero extra camera bandwidth!), falling back cleanly to a constant
    /// `1.0` disparity buffer whenever only a single camera eye is active (e.g. 0.5x Ultra-Wide or Route A).
    private func obtainTrackingDisparityBuffer(
        leftMetalPB: CVPixelBuffer,
        rightEyePixelBuffer: CVPixelBuffer?,
        cgOrientation: CGImagePropertyOrientation,
        rightEyeCropScale: Double
    ) -> TrackingDisparityBundle? {
        if let rightPB = rightEyePixelBuffer,
           let stereo = buildRealStereoDisparityBuffer(
               leftMetalPB: leftMetalPB,
               rightEyePixelBuffer: rightPB,
               cgOrientation: cgOrientation,
               rightEyeCropScale: rightEyeCropScale
           ) {
            return stereo
        }
        guard let fallback = obtainReusableDisparityBuffer() else { return nil }
        return TrackingDisparityBundle(
            pixelBuffer: fallback,
            isRealStereo: false,
            disparityMap: nil,
            width: 64,
            height: 64
        )
    }

    /// Computes a lightweight `64×36` (landscape) / `36×64` (portrait) real stereo `DisparityFloat16` map
    /// using our synchronized Wide + Ultra-Wide stereo pair (~0.45 ms total, zero steady-state allocations).
    private func buildRealStereoDisparityBuffer(
        leftMetalPB: CVPixelBuffer,
        rightEyePixelBuffer: CVPixelBuffer,
        cgOrientation: CGImagePropertyOrientation,
        rightEyeCropScale: Double
    ) -> TrackingDisparityBundle? {
        let leftW = CVPixelBufferGetWidth(leftMetalPB)
        let leftH = CVPixelBufferGetHeight(leftMetalPB)
        let isPortrait = leftH > leftW
        let outW = isPortrait ? 36 : 64
        let outH = isPortrait ? 64 : 36
        let pixelCount = outW * outH

        if stereoLeftLuma.count != pixelCount {
            stereoLeftLuma = [UInt8](repeating: 0, count: pixelCount)
            stereoRightLuma = [UInt8](repeating: 0, count: pixelCount)
        }

        let grayCS = CGColorSpaceCreateDeviceGray()
        let outBounds = CGRect(x: 0, y: 0, width: outW, height: outH)

        // 1. Render downscaled upright Left eye luma (`64×36`)
        let leftCI = CIImage(cvPixelBuffer: leftMetalPB)
        let leftScaled = leftCI.transformed(by: CGAffineTransform(
            scaleX: CGFloat(outW) / max(1, leftCI.extent.width),
            y: CGFloat(outH) / max(1, leftCI.extent.height)
        ))
        stereoLeftLuma.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            ciContext.render(leftScaled, toBitmap: base, rowBytes: outW, bounds: outBounds, format: .L8, colorSpace: grayCS)
        }

        // 2. Orient + FOV-crop Right eye (Ultra-Wide -> Wide FOV via `rightEyeCropScale`) into matching `64×36` luma
        var rightCI = CIImage(cvPixelBuffer: rightEyePixelBuffer).oriented(cgOrientation)
        let rExt = rightCI.extent
        guard rExt.width > 16, rExt.height > 16 else { return nil }
        if rExt.origin.x != 0 || rExt.origin.y != 0 {
            rightCI = rightCI.transformed(by: CGAffineTransform(translationX: -rExt.origin.x, y: -rExt.origin.y))
        }
        let cropScale = max(1.0, rightEyeCropScale)
        if cropScale > 1.02 {
            let cw = rightCI.extent.width / CGFloat(cropScale)
            let ch = rightCI.extent.height / CGFloat(cropScale)
            let cx = (rightCI.extent.width - cw) / 2.0
            let cy = (rightCI.extent.height - ch) / 2.0
            rightCI = rightCI
                .cropped(to: CGRect(x: cx, y: cy, width: cw, height: ch))
                .transformed(by: CGAffineTransform(translationX: -cx, y: -cy))
        }
        let rightScaled = rightCI.transformed(by: CGAffineTransform(
            scaleX: CGFloat(outW) / max(1, rightCI.extent.width),
            y: CGFloat(outH) / max(1, rightCI.extent.height)
        ))
        stereoRightLuma.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            ciContext.render(rightScaled, toBitmap: base, rowBytes: outW, bounds: outBounds, format: .L8, colorSpace: grayCS)
        }

        // 3. Fast SAD stereo disparity along the camera's physical epipolar baseline (vertical in portrait, horizontal in landscape)
        let dispMap = StereoDisparityEstimator.computeDisparityMap(
            leftLuma: stereoLeftLuma,
            rightLuma: stereoRightLuma,
            width: outW,
            height: outH,
            isVerticalBaseline: isPortrait,
            maxDisparityPixels: 10
        )

        // 4. Write metric-scaled disparity values into reusable Metal-compatible `DisparityFloat16` CVPixelBuffer
        if reusableStereoDispPB == nil || reusableStereoDispW != outW || reusableStereoDispH != outH {
            var created: CVPixelBuffer?
            let attrs: [CFString: Any] = [
                kCVPixelBufferMetalCompatibilityKey: true,
                kCVPixelBufferIOSurfacePropertiesKey: [:]
            ]
            guard CVPixelBufferCreate(
                kCFAllocatorDefault,
                outW,
                outH,
                kCVPixelFormatType_DisparityFloat16,
                attrs as CFDictionary,
                &created
            ) == kCVReturnSuccess, let pb = created else {
                return nil
            }
            reusableStereoDispPB = pb
            reusableStereoDispW = outW
            reusableStereoDispH = outH
        }
        guard let pb = reusableStereoDispPB else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        if let base = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt16.self) {
            let stride = CVPixelBufferGetBytesPerRow(pb) / 2
            for y in 0..<outH {
                let dstRow = y * stride
                let srcRow = y * outW
                for x in 0..<outW {
                    base[dstRow + x] = Self.floatToFloat16Bits(dispMap[srcRow + x])
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        return TrackingDisparityBundle(
            pixelBuffer: pb,
            isRealStereo: true,
            disparityMap: dispMap,
            width: outW,
            height: outH
        )
    }

    /// Portable IEEE-754 Float32 -> Float16 bit-pattern encoder (works on arm64 & x86_64 without arch guards).
    private static func floatToFloat16Bits(_ value: Float) -> UInt16 {
        let bits = value.bitPattern
        let sign = UInt16((bits >> 16) & 0x8000)
        let exp = Int((bits >> 23) & 0xFF) - 127 + 15
        let frac = (bits >> 13) & 0x03FF
        if exp <= 0 { return sign }
        if exp >= 31 { return sign | 0x7BFF }
        return sign | UInt16(exp << 10) | UInt16(frac)
    }

    /// Zero-allocation reusable Metal-compatible `32BGRA` `CVPixelBuffer` (`<= maxDimension`) owned strictly by `trackQueue`.
    private func renderIntoReusableLiveMetalBuffer(
        pixelBuffer: CVPixelBuffer,
        cgOrientation: CGImagePropertyOrientation,
        maxDimension: CGFloat = 640.0
    ) -> CVPixelBuffer? {
        let oriented = CIImage(cvPixelBuffer: pixelBuffer).oriented(cgOrientation)
        let extent = oriented.extent
        guard extent.width > 16, extent.height > 16 else { return nil }
        let shifted = (extent.origin.x != 0 || extent.origin.y != 0)
            ? oriented.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
            : oriented
        let maxDim = max(shifted.extent.width, shifted.extent.height)
        let scale = min(1.0, maxDimension / max(1.0, maxDim))
        let finalImg = scale < 0.99
            ? shifted.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            : shifted
        let outW = max(16, Int(finalImg.extent.width.rounded()))
        let outH = max(16, Int(finalImg.extent.height.rounded()))
        if reusableLiveMetalPB == nil || reusableLiveMetalW != outW || reusableLiveMetalH != outH {
            var created: CVPixelBuffer?
            let attrs: [CFString: Any] = [
                kCVPixelBufferMetalCompatibilityKey: true,
                kCVPixelBufferIOSurfacePropertiesKey: [:]
            ]
            guard CVPixelBufferCreate(
                kCFAllocatorDefault,
                outW,
                outH,
                kCVPixelFormatType_32BGRA,
                attrs as CFDictionary,
                &created
            ) == kCVReturnSuccess, let pb = created else {
                return nil
            }
            reusableLiveMetalPB = pb
            reusableLiveMetalW = outW
            reusableLiveMetalH = outH
        }
        guard let pb = reusableLiveMetalPB else { return nil }
        ciContext.render(finalImg, to: pb)
        return pb
    }

    /// Zero-allocation `64×64` constant `DisparityFloat16` buffer owned strictly by `trackQueue` for `CNObjectTracker`.
    private func obtainReusableDisparityBuffer() -> CVPixelBuffer? {
        if let existing = reusableDisparityPB { return existing }
        let side = 64
        var created: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:]
        ]
        guard CVPixelBufferCreate(
            kCFAllocatorDefault,
            side,
            side,
            kCVPixelFormatType_DisparityFloat16,
            attrs as CFDictionary,
            &created
        ) == kCVReturnSuccess, let pb = created else {
            return nil
        }
        CVPixelBufferLockBaseAddress(pb, [])
        if let base = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt16.self) {
            // IEEE-754 Float16 bit pattern for 1.0 = 0x3C00 (works universally on iOS & macOS without arch guards)
            let oneF16Bits: UInt16 = 0x3C00
            let stride = CVPixelBufferGetBytesPerRow(pb) / 2
            for y in 0..<side {
                let rowOff = y * stride
                for x in 0..<side {
                    base[rowOff + x] = oneF16Bits
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        reusableDisparityPB = pb
        return pb
    }
    #endif

    /// Ultra-fast (~0.05 ms) direct CPU HSV+Luma appearance signature sampled straight from the inner 76% core
    /// of our already-rendered 640px `32BGRA` Metal pixel buffer (zero GPU readback or extra memory allocation!).
    private static func extractColorSignatureFromBGRA(
        _ bgraBuffer: CVPixelBuffer,
        normalizedBox box: CameraDuoCore.NormalizedRect
    ) -> SubjectAppearanceSignature {
        CVPixelBufferLockBaseAddress(bgraBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(bgraBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(bgraBuffer)?.assumingMemoryBound(to: UInt8.self) else {
            return SubjectAppearanceSignature(bins: [])
        }
        let w = CVPixelBufferGetWidth(bgraBuffer)
        let h = CVPixelBufferGetHeight(bgraBuffer)
        guard w >= 4, h >= 4 else { return SubjectAppearanceSignature(bins: []) }
        let bpr = CVPixelBufferGetBytesPerRow(bgraBuffer)

        let x0 = max(0, min(w - 2, Int(((box.x + box.width * 0.12) * Double(w)).rounded(.down))))
        let y0 = max(0, min(h - 2, Int(((box.y + box.height * 0.12) * Double(h)).rounded(.down))))
        let bw = max(2, min(w - x0, Int((box.width * 0.76 * Double(w)).rounded(.up))))
        let bh = max(2, min(h - y0, Int((box.height * 0.76 * Double(h)).rounded(.up))))
        let stepX = max(1, bw / 14)
        let stepY = max(1, bh / 14)

        var hist = [Double](repeating: 0, count: 20)
        var y = y0
        while y < y0 + bh {
            let row = y * bpr
            var x = x0
            while x < x0 + bw {
                let o = row + x * 4
                // 32BGRA layout: B = 0, G = 1, R = 2
                let b = Double(base[o]) / 255.0
                let g = Double(base[o + 1]) / 255.0
                let r = Double(base[o + 2]) / 255.0
                let mx = max(r, max(g, b))
                let mn = min(r, min(g, b))
                let delta = mx - mn
                let sat = mx > 0.001 ? (delta / mx) : 0.0
                if sat >= 0.22 && mx >= 0.15 {
                    var hue = 0.0
                    if delta > 0.0001 {
                        if mx == r {
                            hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6.0)
                        } else if mx == g {
                            hue = (b - r) / delta + 2.0
                        } else {
                            hue = (r - g) / delta + 4.0
                        }
                        if hue < 0 { hue += 6.0 }
                    }
                    let bin = min(11, max(0, Int((hue / 6.0) * 12.0)))
                    hist[bin] += 1.6
                } else {
                    let luma = 0.299 * r + 0.587 * g + 0.114 * b
                    let bin = min(7, max(0, Int(luma * 8.0)))
                    hist[12 + bin] += 1.0
                }
                x += stepX
            }
            y += stepY
        }
        let norm = sqrt(hist.reduce(0.0) { $0 + $1 * $1 })
        guard norm > 0 else { return SubjectAppearanceSignature(bins: []) }
        return SubjectAppearanceSignature(bins: hist.map { $0 / norm })
    }

    /// Renders a tiny 128×128 RGBA thumbnail of `referenceCGImage` and runs connected-component non-skin BFS
    /// so holding arms/fingers are cleanly severed from plushies, bottles, or toys (~2–3 ms, 0 MB).
    private func extractHandSeveredBox(
        maskBytes: UnsafePointer<UInt8>,
        maskWidth: Int,
        maskHeight: Int,
        maskBytesPerRow: Int,
        referenceCGImage: CGImage,
        tapPoint: CameraDuoCore.NormalizedPoint
    ) -> CameraDuoCore.NormalizedRect? {
        let side = 128
        var rgba = [UInt8](repeating: 0, count: side * side * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return SubjectTrackerState.extractInstanceBoundingBox(
                maskBytes: maskBytes,
                width: maskWidth,
                height: maskHeight,
                bytesPerRow: maskBytesPerRow,
                tapBufferPoint: tapPoint,
                outlierTrimPercent: 4
            )
        }
        ctx.interpolationQuality = .low
        ctx.draw(referenceCGImage, in: CGRect(x: 0, y: 0, width: side, height: side))
        return rgba.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return nil }
            return SubjectTrackerState.extractHandSeparatedInstanceBox(
                maskBytes: maskBytes,
                maskWidth: maskWidth,
                maskHeight: maskHeight,
                maskBytesPerRow: maskBytesPerRow,
                rgbaBytes: base,
                rgbaWidth: side,
                rgbaHeight: side,
                rgbaBytesPerRow: side * 4,
                tapBufferPoint: tapPoint
            )
        }
    }

    /// Renders a downscaled (`<= maxDimension`) GPU-oriented full-frame CGImage for fast Neural Foreground Mask + Re-ID.
    private func renderOrientedFullFrameCGImage(
        pixelBuffer: CVPixelBuffer,
        cgOrientation: CGImagePropertyOrientation,
        maxDimension: CGFloat = 512.0
    ) -> CGImage? {
        let oriented = CIImage(cvPixelBuffer: pixelBuffer).oriented(cgOrientation)
        let extent = oriented.extent
        guard extent.width > 16, extent.height > 16 else { return nil }
        let shifted = (extent.origin.x != 0 || extent.origin.y != 0)
            ? oriented.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
            : oriented
        let maxDim = max(shifted.extent.width, shifted.extent.height)
        let scale = min(1.0, maxDimension / max(1.0, maxDim))
        let finalImg = scale < 0.99
            ? shifted.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            : shifted
        return ciContext.createCGImage(finalImg, from: finalImg.extent)
    }

    /// Extracts our 20-bin rotation-invariant HSV+Luma appearance signature from the inner 80% core of a CGImage crop.
    private static func extractAppearanceSignature(from cgImage: CGImage, coreInset: Double = 0.10) -> SubjectAppearanceSignature {
        let w = Double(cgImage.width)
        let h = Double(cgImage.height)
        let cropRect = CGRect(
            x: w * coreInset,
            y: h * coreInset,
            width: max(8.0, w * (1.0 - 2.0 * coreInset)),
            height: max(8.0, h * (1.0 - 2.0 * coreInset))
        )
        let target = cgImage.cropping(to: cropRect) ?? cgImage
        let side = 24
        var rgba = [UInt8](repeating: 0, count: side * side * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return SubjectAppearanceSignature(bins: [])
        }
        ctx.interpolationQuality = .low
        ctx.draw(target, in: CGRect(x: 0, y: 0, width: side, height: side))
        return rgba.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return SubjectAppearanceSignature(bins: []) }
            return SubjectAppearanceSignature.extract(rgbaBytes: base, width: side, height: side, bytesPerRow: side * 4)
        }
    }

    /// Runs Apple Neural Engine `VNGenerateImageFeaturePrintRequest` (Revision 2) on a cropped object image (~4ms).
    private static func extractFeaturePrint(from cgImage: CGImage) -> VNFeaturePrintObservation? {
        let req = VNGenerateImageFeaturePrintRequest()
        req.revision = VNGenerateImageFeaturePrintRequestRevision2
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        do {
            try handler.perform([req])
            return req.results?.first
        } catch {
            return nil
        }
    }

    /// Captures and appends a reference appearance view (HSV+Luma color signature + Neural FeaturePrint)
    /// into our rolling 3-view gallery so rotating a plushie still matches cleanly!
    private func captureReferenceAppearance(
        pixelBuffer: CVPixelBuffer,
        cgOrientation: CGImagePropertyOrientation,
        bufferBox: CameraDuoCore.NormalizedRect,
        generation: UInt64,
        isInitial: Bool
    ) {
        guard let cropCG = renderZoomedROICGImage(
            pixelBuffer: pixelBuffer,
            cgOrientation: cgOrientation,
            roiPatch: bufferBox
        ) else { return }

        let sig = Self.extractAppearanceSignature(from: cropCG, coreInset: 0.10)
        let fp = Self.extractFeaturePrint(from: cropCG)

        stateLock.lock()
        defer { stateLock.unlock() }
        guard trackGeneration == generation, activeTrackObservation != nil else { return }
        if isInitial {
            if !sig.bins.isEmpty { referenceColorSignatures = [sig] }
            if let fp { referenceFeaturePrints = [fp] }
        } else {
            if !sig.bins.isEmpty && referenceColorSignatures.count < 3 {
                referenceColorSignatures.append(sig)
            }
            if let fp, referenceFeaturePrints.count < 3 {
                referenceFeaturePrints.append(fp)
            }
        }
    }

    /// Renders a zoomed, properly oriented local ROI patch (`<= 512px` longest edge) via GPU Core Image
    /// so Vision's Neural Engine sees small figurines at 2.6× magnification.
    private func renderZoomedROICGImage(
        pixelBuffer: CVPixelBuffer,
        cgOrientation: CGImagePropertyOrientation,
        roiPatch: CameraDuoCore.NormalizedRect
    ) -> CGImage? {
        let oriented = CIImage(cvPixelBuffer: pixelBuffer).oriented(cgOrientation)
        let extent = oriented.extent
        guard extent.width > 16, extent.height > 16 else { return nil }
        // Core Image origin is bottom-left; roiPatch is top-left normalized (0...1)
        let cropRect = CGRect(
            x: extent.origin.x + CGFloat(roiPatch.x) * extent.width,
            y: extent.origin.y + CGFloat(1.0 - roiPatch.y - roiPatch.height) * extent.height,
            width: max(16, CGFloat(roiPatch.width) * extent.width),
            height: max(16, CGFloat(roiPatch.height) * extent.height)
        ).intersection(extent)
        guard cropRect.width > 16, cropRect.height > 16 else { return nil }
        let cropped = oriented
            .cropped(to: cropRect)
            .transformed(by: CGAffineTransform(translationX: -cropRect.origin.x, y: -cropRect.origin.y))
        let maxDim = max(cropped.extent.width, cropped.extent.height)
        let scale = min(1.0, 512.0 / max(1.0, maxDim))
        let finalImg = scale < 0.99
            ? cropped.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            : cropped
        return ciContext.createCGImage(finalImg, from: finalImg.extent)
    }

    /// Hybrid 3-Layer Rescue & Z-Depth Sync:
    /// 1. When KCF is healthy (`!isActiveRescue`): gently refreshes Z-depth scale via Zoomed-ROI foreground mask (~0.4 Hz).
    /// 2. When KCF slips/misses (`isActiveRescue`): runs full-frame Apple Neural Engine Foreground/Depth Instance Mask
    ///    (`VNGenerateForegroundInstanceMaskRequest`) + sliding sub-windows over merged `hand + plushie` foreground blobs
    ///    + 1ms rotation-invariant HSV+Luma color matching + top-3 `VNFeaturePrintObservation` (Rev 2) neural verification
    ///    to instantly re-lock the plushie anywhere in the frame!
    private func runHybridNeuralReIDRescueStep(
        pixelBuffer: CVPixelBuffer,
        cgOrientation: CGImagePropertyOrientation,
        bufferAspect: Double,
        viewportAspect: Double,
        isActiveRescue: Bool,
        onUpdate: (@Sendable (CameraDuoCore.NormalizedRect, Double) -> Void)?
    ) {
        stateLock.lock()
        guard activeTrackObservation != nil,
              let currentVFBox = lastTrackedViewfinderBox else {
            stateLock.unlock()
            return
        }
        let capturedGen = trackGeneration
        let baselineVFBox = initialTrackedViewfinderBox ?? currentVFBox
        let lockedSize = lockedVisionTemplateSize
        let refColorSigs = referenceColorSignatures
        let refPrints = referenceFeaturePrints
        stateLock.unlock()

        let currentBufBox = currentVFBox.viewfinderToBuffer(
            bufferAspect: bufferAspect,
            viewportAspect: viewportAspect
        )
        let baselineBufBox = baselineVFBox.viewfinderToBuffer(
            bufferAspect: bufferAspect,
            viewportAspect: viewportAspect
        )
        let targetW = Double(lockedSize?.width ?? CGFloat(currentBufBox.width))
        let targetH = Double(lockedSize?.height ?? CGFloat(currentBufBox.height))

        // Path A: Active Neural Foreground/Depth + Appearance Re-ID Rescue (when ViTTrack/KCF slipped or occluded!)
        if isActiveRescue, !refColorSigs.isEmpty {
            // For tiny distant subjects (e.g. zoo animals < 1.8% frame area), run a 2.2× zoomed local crop
            // around the last known position so Apple's Neural Engine sees crisp animal silhouettes!
            let isDistantSmallTarget = baselineBufBox.area < 0.018
            let rescuePatch: CameraDuoCore.NormalizedRect = isDistantSmallTarget
                ? SubjectTrackerState.roiPatchRect(around: currentBufBox.center, patchScale: 0.46)
                : CameraDuoCore.NormalizedRect(x: 0, y: 0, width: 1, height: 1)

            guard let fullCG = isDistantSmallTarget
                ? renderZoomedROICGImage(pixelBuffer: pixelBuffer, cgOrientation: cgOrientation, roiPatch: rescuePatch)
                : renderOrientedFullFrameCGImage(pixelBuffer: pixelBuffer, cgOrientation: cgOrientation, maxDimension: 512.0)
            else { return }

            let maskReq = VNGenerateForegroundInstanceMaskRequest()
            let handReq = VNDetectHumanHandPoseRequest()
            handReq.maximumHandCount = 2
            let handler = VNImageRequestHandler(cgImage: fullCG, orientation: .up, options: [:])
            do {
                try handler.perform([maskReq, handReq])
            } catch {
                try? handler.perform([maskReq])
            }

            // Extract passing/holding human hand bounding boxes (~3ms ANE) so Re-ID never locks onto a passing hand!
            var handBufBoxes: [CameraDuoCore.NormalizedRect] = []
            if let hands = handReq.results {
                for hand in hands {
                    if let pts = try? hand.recognizedPoints(.all).values.filter({ $0.confidence >= 0.40 }),
                       pts.count >= 4 {
                        let minX = pts.map { Double($0.location.x) }.min() ?? 0
                        let maxX = pts.map { Double($0.location.x) }.max() ?? 0
                        let minY = pts.map { Double($0.location.y) }.min() ?? 0
                        let maxY = pts.map { Double($0.location.y) }.max() ?? 0
                        let pad = 0.03
                        let rawHandBox = CameraDuoCore.NormalizedRect.fromVisionBottomLeft(
                            x: max(0.0, minX - pad),
                            y: max(0.0, minY - pad),
                            width: min(1.0, (maxX - minX) + pad * 2),
                            height: min(1.0, (maxY - minY) + pad * 2)
                        )
                        let visionHandBox = isDistantSmallTarget
                            ? SubjectTrackerState.mapROIBoxToFullBuffer(rawHandBox, roiPatch: rescuePatch)
                            : rawHandBox
                        handBufBoxes.append(visionHandBox)
                    }
                }
            }

            var fgBufBoxes: [CameraDuoCore.NormalizedRect] = []
            if let obs = maskReq.results?.first,
               CVPixelBufferGetPixelFormatType(obs.instanceMask) == kCVPixelFormatType_OneComponent8 {
                let maskBuf = obs.instanceMask
                CVPixelBufferLockBaseAddress(maskBuf, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(maskBuf, .readOnly) }
                if let base = CVPixelBufferGetBaseAddress(maskBuf) {
                    let rawPatchBoxes = SubjectTrackerState.extractAllInstanceBoundingBoxes(
                        maskBytes: base.assumingMemoryBound(to: UInt8.self),
                        width: CVPixelBufferGetWidth(maskBuf),
                        height: CVPixelBufferGetHeight(maskBuf),
                        bytesPerRow: CVPixelBufferGetBytesPerRow(maskBuf),
                        maxInstances: 6
                    )
                    fgBufBoxes = isDistantSmallTarget
                        ? rawPatchBoxes.map { SubjectTrackerState.mapROIBoxToFullBuffer($0, roiPatch: rescuePatch) }
                        : rawPatchBoxes
                }
            }

            let isFromForegroundMask = !fgBufBoxes.isEmpty
            let rawProposals = SubjectTrackerState.generateForegroundReIDProposalBoxes(
                foregroundInstances: fgBufBoxes,
                lockedSize: (width: targetW, height: targetH),
                lastKnownBox: currentBufBox,
                maxProposals: 14
            )
            let proposalBufBoxes = SubjectTrackerState.filterHandExcludedProposals(
                proposals: rawProposals,
                handBoxes: handBufBoxes,
                targetWasHand: false
            )

            // Fast Stage 1 (~5ms total): evaluate rotation-invariant HSV+Luma color signature on all proposals
            let imgW = Double(fullCG.width)
            let imgH = Double(fullCG.height)
            var scoredStage1: [(box: CameraDuoCore.NormalizedRect, crop: CGImage, colorSim: Double)] = []
            scoredStage1.reserveCapacity(proposalBufBoxes.count)

            for box in proposalBufBoxes {
                // Convert full-buffer proposal box into `fullCG` local coordinates (handles zoomed distant rescue!)
                let localX = (box.x - rescuePatch.x) / rescuePatch.width
                let localY = (box.y - rescuePatch.y) / rescuePatch.height
                let localW = box.width / rescuePatch.width
                let localH = box.height / rescuePatch.height
                let pxRect = CGRect(
                    x: localX * imgW,
                    y: localY * imgH,
                    width: max(8.0, localW * imgW),
                    height: max(8.0, localH * imgH)
                ).intersection(CGRect(x: 0, y: 0, width: imgW, height: imgH))
                guard pxRect.width >= 8, pxRect.height >= 8, let crop = fullCG.cropping(to: pxRect) else {
                    continue
                }
                let sig = Self.extractAppearanceSignature(from: crop, coreInset: 0.10)
                let bestColorSim = refColorSigs.map { $0.similarity(to: sig) }.max() ?? 0.0
                if bestColorSim >= 0.44 {
                    scoredStage1.append((box: box, crop: crop, colorSim: bestColorSim))
                }
            }

            // Stage 2 (~12ms max): run Apple Neural Engine FeaturePrint (Rev 2) ONLY on top 3 color matches!
            let topColorCandidates = scoredStage1.sorted { $0.colorSim > $1.colorSim }.prefix(3)
            var hybridCandidates: [HybridReIDCandidate] = []
            hybridCandidates.reserveCapacity(topColorCandidates.count)

            for item in topColorCandidates {
                var minFPDist: Double?
                if !refPrints.isEmpty, let candPrint = Self.extractFeaturePrint(from: item.crop) {
                    var bestDist: Double?
                    for refPrint in refPrints {
                        var d: Float = 0
                        if (try? refPrint.computeDistance(&d, to: candPrint)) != nil {
                            let val = Double(d)
                            if bestDist == nil || val < bestDist! {
                                bestDist = val
                            }
                        }
                    }
                    minFPDist = bestDist
                }
                hybridCandidates.append(
                    HybridReIDCandidate(
                        box: item.box,
                        colorSimilarity: item.colorSim,
                        featureDistance: minFPDist,
                        isForegroundInstance: isFromForegroundMask
                    )
                )
            }

            if let winner = SubjectTrackerState.selectBestHybridReIDMatch(
                candidates: hybridCandidates,
                lastKnownBox: currentBufBox,
                baselineBox: baselineBufBox
            ) {
                var matchedBufBox = winner.candidate.box
                var matchedScore = max(0.88, winner.score)

                // Cross-frame global re-entry boost: refine the rescued foreground candidate through ViTTrack's
                // immutable Frame-1 anchor template (~0.7ms) so an object re-entering on the opposite side of the
                // viewfinder snaps tightly to its exact boundary!
                if vitTracker.isAvailable && vitTracker.isInitialized {
                    let vitRefined: ViTTrackStepOutput? = trackQueue.sync {
                        self.vitTracker.trackStep(
                            pixelBuffer: pixelBuffer,
                            cgOrientation: cgOrientation,
                            searchAroundBox: matchedBufBox,
                            isOccluded: true
                        )
                    }
                    if let vitRefined, vitRefined.rawConfidence >= 0.40 {
                        let clamped = SubjectTrackerState.clampTrackedTemplateBox(
                            raw: vitRefined.rawBufferBox,
                            lockedSize: (width: targetW, height: targetH)
                        ).box
                        matchedBufBox = clamped
                        matchedScore = max(matchedScore, vitRefined.rawConfidence)
                    }
                }

                let matchedVFBox = matchedBufBox.bufferToViewfinder(
                    bufferAspect: bufferAspect,
                    viewportAspect: viewportAspect
                )
                let visionBox = CGRect(
                    x: matchedBufBox.x,
                    y: max(0.0, 1.0 - matchedBufBox.y - matchedBufBox.height),
                    width: max(0.04, matchedBufBox.width),
                    height: max(0.04, matchedBufBox.height)
                )
                var committed = false
                stateLock.lock()
                if trackGeneration == capturedGen && activeTrackObservation != nil {
                    activeTrackObservation = VNDetectedObjectObservation(boundingBox: visionBox)
                    vitSearchBufferBox = matchedBufBox
                    isCurrentlyOccluded = false
                    // Keep baseline scale & ViTTrack's immutable Frame-1 anchor template intact!
                    if let curLocked = lockedVisionTemplateSize {
                        lockedVisionTemplateSize = CGSize(
                            width: curLocked.width + (visionBox.width - curLocked.width) * 0.15,
                            height: curLocked.height + (visionBox.height - curLocked.height) * 0.15
                        )
                    }
                    sequenceHandler = VNSequenceRequestHandler()
                    consecutiveTrackMisses = 0
                    lastTrackConfidence = matchedScore
                    lastTrackedViewfinderBox = matchedVFBox
                    committed = true
                }
                stateLock.unlock()

                if committed {
                    onUpdate?(matchedVFBox, matchedScore)
                }
            }
            return
        }

        // Path B: Healthy slow Z-depth size adaptation for custom objects (every 2.4s)
        guard isTrackingCustomObject else { return }
        let patchScale = min(0.58, max(0.34, max(currentBufBox.width, currentBufBox.height) * 2.8))
        let roiPatch = SubjectTrackerState.roiPatchRect(around: currentBufBox.center, patchScale: patchScale)

        let extractedBufBox: CameraDuoCore.NormalizedRect?
        if let roiCG = renderZoomedROICGImage(
            pixelBuffer: pixelBuffer,
            cgOrientation: cgOrientation,
            roiPatch: roiPatch
        ) {
            let maskReq = VNGenerateForegroundInstanceMaskRequest()
            let handler = VNImageRequestHandler(cgImage: roiCG, orientation: .up, options: [:])
            try? handler.perform([maskReq])
            if let obs = maskReq.results?.first,
               CVPixelBufferGetPixelFormatType(obs.instanceMask) == kCVPixelFormatType_OneComponent8 {
                let maskBuf = obs.instanceMask
                CVPixelBufferLockBaseAddress(maskBuf, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(maskBuf, .readOnly) }
                if let base = CVPixelBufferGetBaseAddress(maskBuf) {
                    let centerInROI = CameraDuoCore.NormalizedPoint(
                        x: min(max((currentBufBox.center.x - roiPatch.x) / roiPatch.width, 0.0), 1.0),
                        y: min(max((currentBufBox.center.y - roiPatch.y) / roiPatch.height, 0.0), 1.0)
                    )
                    if let roiBox = SubjectTrackerState.extractInstanceBoundingBox(
                        maskBytes: base.assumingMemoryBound(to: UInt8.self),
                        width: CVPixelBufferGetWidth(maskBuf),
                        height: CVPixelBufferGetHeight(maskBuf),
                        bytesPerRow: CVPixelBufferGetBytesPerRow(maskBuf),
                        tapBufferPoint: centerInROI
                    ),
                       roiBox.width <= 0.82 && roiBox.height <= 0.82 {
                        extractedBufBox = SubjectTrackerState.mapROIBoxToFullBuffer(roiBox, roiPatch: roiPatch)
                    } else {
                        extractedBufBox = nil
                    }
                } else {
                    extractedBufBox = nil
                }
            } else {
                extractedBufBox = nil
            }
        } else {
            extractedBufBox = nil
        }

        guard let bufBox = extractedBufBox else { return }
        let instVFBox = bufBox.bufferToViewfinder(bufferAspect: bufferAspect, viewportAspect: viewportAspect)
        let iou = instVFBox.iou(with: currentVFBox)
        let areaRatio = instVFBox.area / max(0.0005, currentVFBox.area)
        let baselineRatio = instVFBox.area / max(0.0005, baselineVFBox.area)
        guard iou >= 0.35 && areaRatio >= 0.65 && areaRatio <= 1.50 && baselineRatio >= 0.50 && baselineRatio <= 2.0 else {
            return
        }

        stateLock.lock()
        if trackGeneration == capturedGen && activeTrackObservation != nil && isTrackingCustomObject {
            if let curLocked = lockedVisionTemplateSize {
                lockedVisionTemplateSize = CGSize(
                    width: curLocked.width + (CGFloat(bufBox.width) - curLocked.width) * 0.22,
                    height: curLocked.height + (CGFloat(bufBox.height) - curLocked.height) * 0.22
                )
            }
        }
        stateLock.unlock()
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

        // 1. Human Faces & Human Bodies (strict confidence & size gating so empty rooms/furniture NEVER get force-tagged!)
        if enabledCategories.contains(.face) {
            if let faces = faceReq.results {
                for (idx, obs) in faces.prefix(4).enumerated() {
                    let box = mapBox(obs.boundingBox)
                    guard obs.confidence >= 0.72, box.width >= 0.04, box.height >= 0.04 else { continue }
                    results.append(DetectedSubject(
                        id: "human-face-\(idx)",
                        category: .face,
                        regionKind: .humanFace,
                        boundingBox: box,
                        confidence: Double(obs.confidence),
                        label: "Face"
                    ))
                }
            }
            if let bodies = humanBodyReq.results {
                for (idx, obs) in bodies.prefix(4).enumerated() {
                    let box = mapBox(obs.boundingBox)
                    guard obs.confidence >= 0.80, box.width >= 0.08, box.height >= 0.14 else { continue }
                    results.append(DetectedSubject(
                        id: "human-body-\(idx)",
                        category: .face,
                        regionKind: .humanBody,
                        boundingBox: box,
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
                    guard obs.confidence >= 0.65 else { continue }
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
