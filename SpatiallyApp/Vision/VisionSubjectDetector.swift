import CoreVideo
import Foundation
import SpatiallyCore
import Vision

/// On-device Apple Neural Engine `Vision` multi-subject detector supporting:
/// - **Face** (`VNDetectFaceRectanglesRequest`)
/// - **Animal** (`VNRecognizeAnimalsRequest` — cats, dogs & pets with exact bounding boxes)
/// - **Vehicle** (`VNGenerateObjectnessBasedSaliencyImageRequest` + `VNClassifyImageRequest`)
/// - **Ball / Sports Sphere** (`VNDetectContoursRequest` circularity + `VNClassifyImageRequest`)
///
/// Runs asynchronously on a dedicated background queue with frame-drop protection so 4K 30fps
/// / 1080p 60fps capture never stalls.
public final class VisionSubjectDetector: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.spatially.vision.tracker", qos: .userInitiated)
    private let stateLock = NSLock()
    private var isProcessing = false
    private var lastRunAt: TimeInterval = 0
    private let minIntervalSeconds: TimeInterval = 0.14 // ~7 Hz real-time tracking cadence

    public init() {}

    public func detect(
        pixelBuffer: CVPixelBuffer,
        enabledCategories: Set<TrackableSubjectCategory>,
        orientation: DeviceOrientation,
        completion: @escaping @Sendable ([DetectedSubject]) -> Void
    ) {
        guard !enabledCategories.isEmpty else {
            completion([])
            return
        }

        let now = Date().timeIntervalSinceReferenceDate
        stateLock.lock()
        let skip = isProcessing || (now - lastRunAt) < minIntervalSeconds
        if !skip {
            isProcessing = true
            lastRunAt = now
        }
        stateLock.unlock()

        guard !skip else { return }

        let cgOrientation: CGImagePropertyOrientation
        switch orientation {
        case .portrait: cgOrientation = .right
        case .portraitUpsideDown: cgOrientation = .left
        case .landscapeLeft: cgOrientation = .up
        case .landscapeRight: cgOrientation = .down
        }

        queue.async { [weak self] in
            guard let self else { return }
            defer {
                self.stateLock.lock()
                self.isProcessing = false
                self.stateLock.unlock()
            }

            var results: [DetectedSubject] = []
            var requests: [VNRequest] = []

            let faceReq = VNDetectFaceRectanglesRequest()
            let animalReq = VNRecognizeAnimalsRequest()
            let classifyReq = VNClassifyImageRequest()
            let saliencyReq = VNGenerateObjectnessBasedSaliencyImageRequest()
            let contourReq = VNDetectContoursRequest()
            contourReq.contrastAdjustment = 1.6
            contourReq.detectsDarkOnLight = true

            if enabledCategories.contains(.face) {
                requests.append(faceReq)
            }
            if enabledCategories.contains(.animal) {
                requests.append(animalReq)
            }
            let needVehicleOrBall = enabledCategories.contains(.vehicle) || enabledCategories.contains(.ball)
            if needVehicleOrBall {
                requests.append(classifyReq)
                requests.append(saliencyReq)
            }
            if enabledCategories.contains(.ball) {
                requests.append(contourReq)
            }

            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: cgOrientation, options: [:])
            do {
                try handler.perform(requests)
            } catch {
                completion([])
                return
            }

            // 1. Faces
            if enabledCategories.contains(.face), let faces = faceReq.results {
                for (idx, obs) in faces.prefix(4).enumerated() {
                    let b = obs.boundingBox
                    results.append(DetectedSubject(
                        id: "face-\(idx)",
                        category: .face,
                        boundingBox: NormalizedRect.fromVisionBottomLeft(
                            x: Double(b.origin.x),
                            y: Double(b.origin.y),
                            width: Double(b.size.width),
                            height: Double(b.size.height)
                        ),
                        confidence: Double(obs.confidence),
                        label: "Face"
                    ))
                }
            }

            // 2. Animals (Cats / Dogs / Pets)
            if enabledCategories.contains(.animal), let animals = animalReq.results {
                for (idx, obs) in animals.prefix(4).enumerated() {
                    let b = obs.boundingBox
                    let topLabel = obs.labels.first?.identifier.capitalized ?? "Animal"
                    results.append(DetectedSubject(
                        id: "animal-\(idx)",
                        category: .animal,
                        boundingBox: NormalizedRect.fromVisionBottomLeft(
                            x: Double(b.origin.x),
                            y: Double(b.origin.y),
                            width: Double(b.size.width),
                            height: Double(b.size.height)
                        ),
                        confidence: Double(obs.confidence),
                        label: topLabel
                    ))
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
                    let b = bestObj.boundingBox
                    results.append(DetectedSubject(
                        id: "vehicle-0",
                        category: .vehicle,
                        boundingBox: NormalizedRect.fromVisionBottomLeft(
                            x: Double(b.origin.x),
                            y: Double(b.origin.y),
                            width: Double(b.size.width),
                            height: Double(b.size.height)
                        ),
                        confidence: Double(veh.confidence),
                        label: veh.identifier.replacingOccurrences(of: "_", with: " ").capitalized
                    ))
                }

                if let ball = matchedBall, let bestObj = salient.first {
                    let b = bestObj.boundingBox
                    results.append(DetectedSubject(
                        id: "ball-salient-0",
                        category: .ball,
                        boundingBox: NormalizedRect.fromVisionBottomLeft(
                            x: Double(b.origin.x),
                            y: Double(b.origin.y),
                            width: Double(b.size.width),
                            height: Double(b.size.height)
                        ),
                        confidence: Double(ball.confidence),
                        label: ball.identifier.replacingOccurrences(of: "_", with: " ").capitalized
                    ))
                }
            }

            // 4. Geometric circular ball fallback via Vision Contours (works on fast sports balls & FakeCamera spheres)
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
                    // Near-circular aspect ratio indicates a sphere/ball
                    if aspect >= 0.72 && aspect <= 1.38 && contour.pointCount >= 16 {
                        results.append(DetectedSubject(
                            id: "ball-circle-\(idx)",
                            category: .ball,
                            boundingBox: NormalizedRect.fromVisionBottomLeft(
                                x: Double(box.origin.x),
                                y: Double(box.origin.y),
                                width: w,
                                height: h
                            ),
                            confidence: 0.78,
                            label: "Ball"
                        ))
                        break
                    }
                }
            }

            completion(results)
        }
    }
}
