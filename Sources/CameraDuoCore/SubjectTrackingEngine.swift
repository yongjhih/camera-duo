import Foundation

/// Subject categories supported by Camera Duo's Apple Vision + DockKit Auto-Follow tracker.
public enum TrackableSubjectCategory: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case face = "face"
    case animal = "animal"
    case vehicle = "vehicle"
    case ball = "ball"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .face: return "Face"
        case .animal: return "Animal"
        case .vehicle: return "Vehicle"
        case .ball: return "Ball"
        }
    }

    public var shortLocalizedName: String {
        switch self {
        case .face: return "人臉"
        case .animal: return "動物"
        case .vehicle: return "載具"
        case .ball: return "球體"
        }
    }

    public var systemImage: String {
        switch self {
        case .face: return "face.smiling"
        case .animal: return "pawprint.fill"
        case .vehicle: return "car.fill"
        case .ball: return "soccerball"
        }
    }

    /// Maps Apple `VNClassifyImageRequest` / `VNRecognizeAnimalsRequest` taxonomy identifiers
    /// into Camera Duo's four high-signal DockKit tracking categories.
    public static func classify(visionIdentifier: String) -> TrackableSubjectCategory? {
        let key = visionIdentifier.lowercased()
        let ballTokens = [
            "ball", "soccer", "basketball", "tennis", "baseball", "volleyball",
            "football", "golf", "bowling", "billiard", "ping_pong", "rugby"
        ]
        if ballTokens.contains(where: { key.contains($0) }) {
            return .ball
        }

        let vehicleTokens = [
            "car", "vehicle", "automobile", "truck", "bus", "van", "suv",
            "motorcycle", "motorbike", "bicycle", "bike", "scooter", "train",
            "airplane", "aircraft", "boat", "ship", "yacht", "helicopter", "drone"
        ]
        if vehicleTokens.contains(where: { key.contains($0) }) {
            return .vehicle
        }

        let animalTokens = [
            "cat", "dog", "animal", "pet", "bird", "horse", "puppy", "kitten",
            "wildlife", "mammal", "rabbit", "deer", "bear", "fox", "duck", "seal"
        ]
        if animalTokens.contains(where: { key.contains($0) }) {
            return .animal
        }

        let faceTokens = ["face", "person", "human", "portrait", "head"]
        if faceTokens.contains(where: { key.contains($0) }) {
            return .face
        }

        return nil
    }
}

public extension NormalizedPoint {
    /// Converts a visible `.resizeAspectFill` viewfinder normalized point into raw back-camera
    /// `AVCaptureDevice.focusPointOfInterest` / `exposurePointOfInterest` sensor coordinates (`0...1`).
    func viewfinderToCaptureDevicePoint(
        previewRotationAngle: Double,
        bufferAspect: Double,
        viewportAspect: Double
    ) -> NormalizedPoint {
        var bufX = x
        var bufY = y
        if bufferAspect > 0, viewportAspect > 0 {
            if bufferAspect > viewportAspect {
                let visW = viewportAspect / bufferAspect
                let marginX = (1.0 - visW) / 2.0
                bufX = marginX + x * visW
            } else if bufferAspect < viewportAspect {
                let visH = bufferAspect / viewportAspect
                let marginY = (1.0 - visH) / 2.0
                bufY = marginY + y * visH
            }
        }
        let normalizedAngle = ((Int(previewRotationAngle.rounded()) % 360) + 360) % 360
        let sensorX: Double
        let sensorY: Double
        switch normalizedAngle {
        case 90:
            // Portrait-locked iPhone preview (90° CW): portrait (x, y) -> landscape sensor (y, 1 - x)
            sensorX = bufY
            sensorY = 1.0 - bufX
        case 270:
            sensorX = 1.0 - bufY
            sensorY = bufX
        case 180:
            sensorX = 1.0 - bufX
            sensorY = 1.0 - bufY
        default:
            sensorX = bufX
            sensorY = bufY
        }
        return NormalizedPoint(
            x: min(max(sensorX, 0.0), 1.0),
            y: min(max(sensorY, 0.0), 1.0)
        )
    }
}

/// Normalized bounding rectangle in top-left SwiftUI viewfinder coordinates (`0...1`).
public struct NormalizedRect: Equatable, Codable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        let clampedX = min(max(x, 0.0), 1.0)
        let clampedY = min(max(y, 0.0), 1.0)
        self.x = clampedX
        self.y = clampedY
        self.width = min(max(width, 0.0), 1.0 - clampedX)
        self.height = min(max(height, 0.0), 1.0 - clampedY)
    }

    /// Converts an Apple Vision bottom-left normalized rect into top-left viewfinder coordinates.
    public static func fromVisionBottomLeft(x: Double, y: Double, width: Double, height: Double) -> NormalizedRect {
        NormalizedRect(x: x, y: 1.0 - y - height, width: width, height: height)
    }

    /// Converts a top-left Vision/buffer normalized rect into visible `.resizeAspectFill` viewfinder coordinates.
    public func bufferToViewfinder(bufferAspect: Double, viewportAspect: Double) -> NormalizedRect {
        guard bufferAspect > 0, viewportAspect > 0 else { return self }
        if bufferAspect > viewportAspect {
            let visW = viewportAspect / bufferAspect
            let marginX = (1.0 - visW) / 2.0
            let left = (x - marginX) / visW
            let right = ((x + width) - marginX) / visW
            let clampedLeft = min(max(left, 0.0), 1.0)
            let clampedRight = min(max(right, clampedLeft), 1.0)
            return NormalizedRect(x: clampedLeft, y: y, width: clampedRight - clampedLeft, height: height)
        } else if bufferAspect < viewportAspect {
            let visH = bufferAspect / viewportAspect
            let marginY = (1.0 - visH) / 2.0
            let top = (y - marginY) / visH
            let bottom = ((y + height) - marginY) / visH
            let clampedTop = min(max(top, 0.0), 1.0)
            let clampedBottom = min(max(bottom, clampedTop), 1.0)
            return NormalizedRect(x: x, y: clampedTop, width: width, height: clampedBottom - clampedTop)
        }
        return self
    }

    /// Converts a top-left `.resizeAspectFill` viewfinder normalized rect into oriented buffer coordinates.
    public func viewfinderToBuffer(bufferAspect: Double, viewportAspect: Double) -> NormalizedRect {
        guard bufferAspect > 0, viewportAspect > 0 else { return self }
        if bufferAspect > viewportAspect {
            let visW = viewportAspect / bufferAspect
            let marginX = (1.0 - visW) / 2.0
            return NormalizedRect(x: marginX + x * visW, y: y, width: width * visW, height: height)
        } else if bufferAspect < viewportAspect {
            let visH = bufferAspect / viewportAspect
            let marginY = (1.0 - visH) / 2.0
            return NormalizedRect(x: x, y: marginY + y * visH, width: width, height: height * visH)
        }
        return self
    }

    public var center: NormalizedPoint {
        NormalizedPoint(x: x + width / 2.0, y: y + height / 2.0)
    }

    public var area: Double {
        width * height
    }

    public func contains(_ point: NormalizedPoint) -> Bool {
        point.x >= x && point.x <= (x + width) && point.y >= y && point.y <= (y + height)
    }

    public func iou(with other: NormalizedRect) -> Double {
        let interLeft = max(x, other.x)
        let interTop = max(y, other.y)
        let interRight = min(x + width, other.x + other.width)
        let interBottom = min(y + height, other.y + other.height)
        let interW = max(0.0, interRight - interLeft)
        let interH = max(0.0, interBottom - interTop)
        let interArea = interW * interH
        let unionArea = area + other.area - interArea
        guard unionArea > 0 else { return 0 }
        return interArea / unionArea
    }
}

/// Fine-grained tracking region automatically selected when tapping a subject or object.
public enum SubjectTrackingRegionKind: String, Codable, CaseIterable, Hashable, Sendable {
    case humanFace = "human_face"
    case humanBody = "human_body"
    case animalFace = "animal_face"
    case animalBody = "animal_body"
    case vehicle = "vehicle"
    case ball = "ball"
    case salientObject = "salient_object"
    case customPoint = "custom_point"

    public var systemImage: String {
        switch self {
        case .humanFace: return "face.smiling"
        case .humanBody: return "figure.stand"
        case .animalFace: return "pawprint.circle.fill"
        case .animalBody: return "pawprint.fill"
        case .vehicle: return "car.fill"
        case .ball: return "soccerball"
        case .salientObject: return "viewfinder"
        case .customPoint: return "scope"
        }
    }

    public func localizedName(for language: CameraDuoLanguage) -> String {
        switch (self, language.resolved) {
        case (.humanFace, .en): return "Face"
        case (.humanBody, .en): return "Body"
        case (.animalFace, .en): return "Pet Face"
        case (.animalBody, .en): return "Pet Body"
        case (.vehicle, .en): return "Vehicle"
        case (.ball, .en): return "Ball"
        case (.salientObject, .en): return "Object"
        case (.customPoint, .en): return "Target"

        case (.humanFace, .ja): return "人顔"
        case (.humanBody, .ja): return "人物"
        case (.animalFace, .ja): return "動物の顔"
        case (.animalBody, .ja): return "動物の体"
        case (.vehicle, .ja): return "乗物"
        case (.ball, .ja): return "ボール"
        case (.salientObject, .ja): return "被写体"
        case (.customPoint, .ja): return "対象"

        case (.humanFace, .ko): return "얼굴"
        case (.humanBody, .ko): return "인물"
        case (.animalFace, .ko): return "동물 얼굴"
        case (.animalBody, .ko): return "동물 몸"
        case (.vehicle, .ko): return "차량"
        case (.ball, .ko): return "공"
        case (.salientObject, .ko): return "피사체"
        case (.customPoint, .ko): return "대상"

        case (.humanFace, _): return "人臉"
        case (.humanBody, _): return "人體"
        case (.animalFace, _): return "動物臉"
        case (.animalBody, _): return "動物身體"
        case (.vehicle, _): return "載具"
        case (.ball, _): return "球體"
        case (.salientObject, _): return "物件"
        case (.customPoint, _): return "目標"
        }
    }

    /// Higher value wins tie-breaks when two overlapping boxes have nearly identical area.
    public var specificityRank: Int {
        switch self {
        case .humanFace: return 7
        case .animalFace: return 6
        case .ball: return 5
        case .humanBody: return 4
        case .animalBody: return 3
        case .vehicle: return 2
        case .salientObject: return 1
        case .customPoint: return 0
        }
    }

    public static func defaultKind(for category: TrackableSubjectCategory) -> SubjectTrackingRegionKind {
        switch category {
        case .face: return .humanFace
        case .animal: return .animalBody
        case .vehicle: return .vehicle
        case .ball: return .ball
        }
    }
}

/// A single recognized subject ready for viewfinder overlay and DockKit gimbal tracking.
public struct DetectedSubject: Equatable, Codable, Sendable, Identifiable {
    public let id: String
    public let category: TrackableSubjectCategory
    public let regionKind: SubjectTrackingRegionKind
    public let boundingBox: NormalizedRect
    public let confidence: Double
    public let label: String

    public init(
        id: String,
        category: TrackableSubjectCategory,
        regionKind: SubjectTrackingRegionKind? = nil,
        boundingBox: NormalizedRect,
        confidence: Double,
        label: String
    ) {
        self.id = id
        self.category = category
        self.regionKind = regionKind ?? SubjectTrackingRegionKind.defaultKind(for: category)
        self.boundingBox = boundingBox
        self.confidence = min(max(confidence, 0.0), 1.0)
        self.label = label
    }

    public var center: NormalizedPoint {
        boundingBox.center
    }
}

/// Stereo-safe DockKit gimbal follow command computed from the locked subject's viewport offset.
public struct GimbalFollowCommand: Equatable, Codable, Sendable {
    public let targetPoint: NormalizedPoint
    public let panVelocityDegPerSec: Double
    public let tiltVelocityDegPerSec: Double
    public let isCentered: Bool

    public init(
        targetPoint: NormalizedPoint,
        panVelocityDegPerSec: Double,
        tiltVelocityDegPerSec: Double,
        isCentered: Bool
    ) {
        self.targetPoint = targetPoint
        self.panVelocityDegPerSec = panVelocityDegPerSec
        self.tiltVelocityDegPerSec = tiltVelocityDegPerSec
        self.isCentered = isCentered
    }
}

/// Pure-Swift deterministic multi-category subject tracking & DockKit follow state machine.
public struct SubjectTrackerState: Equatable, Codable, Sendable {
    public static let pinnedCustomTargetID = "pinned-target"

    public var isEnabled: Bool = false
    public var enabledCategories: Set<TrackableSubjectCategory> = Set(TrackableSubjectCategory.allCases)
    public var autoFollowDockKit: Bool = true
    public var autoZoomEnabled: Bool = false
    public var detectedSubjects: [DetectedSubject] = []
    public var activeTarget: DetectedSubject?
    public var isUserPinned: Bool = false
    public var lastFollowCommand: GimbalFollowCommand?

    public var isPinnedCustomTarget: Bool {
        guard isUserPinned, let active = activeTarget else { return false }
        return active.id == Self.pinnedCustomTargetID
            || active.regionKind == .salientObject
            || active.regionKind == .customPoint
    }

    public init(
        isEnabled: Bool = false,
        enabledCategories: Set<TrackableSubjectCategory> = Set(TrackableSubjectCategory.allCases),
        autoFollowDockKit: Bool = true,
        autoZoomEnabled: Bool = false,
        detectedSubjects: [DetectedSubject] = [],
        activeTarget: DetectedSubject? = nil,
        isUserPinned: Bool = false,
        lastFollowCommand: GimbalFollowCommand? = nil
    ) {
        self.isEnabled = isEnabled
        self.enabledCategories = enabledCategories
        self.autoFollowDockKit = autoFollowDockKit
        self.autoZoomEnabled = autoZoomEnabled
        self.detectedSubjects = detectedSubjects
        self.activeTarget = activeTarget
        self.isUserPinned = isUserPinned
        self.lastFollowCommand = lastFollowCommand
    }

    public mutating func toggleCategory(_ category: TrackableSubjectCategory) {
        if enabledCategories.contains(category) {
            enabledCategories.remove(category)
        } else {
            enabledCategories.insert(category)
            isEnabled = true
        }
        if enabledCategories.isEmpty {
            isEnabled = false
            detectedSubjects = []
            activeTarget = nil
            isUserPinned = false
            lastFollowCommand = nil
        }
    }

    /// Updates detections from Vision or FakeCamera, maintaining sticky lock on the active subject
    /// and computing a smooth stereo-safe DockKit gimbal follow command.
    @discardableResult
    public mutating func ingest(
        detections: [DetectedSubject],
        framingTarget: NormalizedPoint = .center,
        maxStereoSafeVelocityDegPerSec: Double = 32.0,
        orientation: DeviceOrientation = .portrait
    ) -> GimbalFollowCommand? {
        guard isEnabled else {
            detectedSubjects = []
            activeTarget = nil
            isUserPinned = false
            lastFollowCommand = nil
            return nil
        }

        let filtered = detections
            .filter { det in
                guard det.confidence >= 0.35 else { return false }
                // Always surface foreground object hint boxes (bottles, packages, plushies, cups) when tracking is enabled
                if det.regionKind == .salientObject {
                    return true
                }
                return enabledCategories.contains(det.category)
            }
            .sorted { lhs, rhs in
                if lhs.confidence != rhs.confidence {
                    return lhs.confidence > rhs.confidence
                }
                return lhs.boundingBox.area > rhs.boundingBox.area
            }
        detectedSubjects = filtered

        // When the user explicitly tapped an arbitrary object (tracked via Vision VNTrackObjectRequest),
        // preserve that pinned target instead of letting unrelated auto-detections hijack it.
        if isPinnedCustomTarget, let pinned = activeTarget {
            let cmd = Self.computeFollowCommand(
                subjectCenter: pinned.center,
                framingTarget: framingTarget,
                maxVelocityDegPerSec: maxStereoSafeVelocityDegPerSec,
                orientation: orientation
            )
            lastFollowCommand = cmd
            return cmd
        }

        guard !filtered.isEmpty else {
            if !isUserPinned {
                activeTarget = nil
                lastFollowCommand = nil
            }
            return nil
        }

        // Sticky lock: prefer the detection best matching the previous active target (exact ID or IoU + proximity)
        if let previous = activeTarget {
            if let exactID = filtered.first(where: { $0.id == previous.id }) {
                activeTarget = exactID
            } else {
                let bestSticky = filtered.max { a, b in
                    scoreStickyMatch(candidate: a, previous: previous) < scoreStickyMatch(candidate: b, previous: previous)
                }
                if let bestSticky, scoreStickyMatch(candidate: bestSticky, previous: previous) >= 0.25 {
                    activeTarget = bestSticky
                } else if !isUserPinned {
                    activeTarget = pickPrimaryTarget(from: filtered, near: framingTarget)
                }
            }
        } else {
            activeTarget = pickPrimaryTarget(from: filtered, near: framingTarget)
        }

        guard let locked = activeTarget else {
            lastFollowCommand = nil
            return nil
        }

        let cmd = Self.computeFollowCommand(
            subjectCenter: locked.center,
            framingTarget: framingTarget,
            maxVelocityDegPerSec: maxStereoSafeVelocityDegPerSec,
            orientation: orientation
        )
        lastFollowCommand = cmd
        return cmd
    }

    /// Locks onto whichever currently detected subject region best matches a user tap on the viewfinder.
    /// When nested boxes both contain `point` (e.g., `humanFace` inside `humanBody`, or `animalFace` inside
    /// `animalBody`), automatically selects the tightest, most specific region so tapping a face locks the
    /// face while tapping the torso locks the body!
    @discardableResult
    public mutating func lockTarget(near point: NormalizedPoint) -> DetectedSubject? {
        guard !detectedSubjects.isEmpty else { return nil }
        let containing = detectedSubjects.filter { $0.boundingBox.contains(point) }
        if !containing.isEmpty {
            let best = containing.min { a, b in
                let areaRatio = a.boundingBox.area / max(0.0001, b.boundingBox.area)
                if areaRatio > 0.85 && areaRatio < 1.18 {
                    if a.regionKind.specificityRank != b.regionKind.specificityRank {
                        return a.regionKind.specificityRank > b.regionKind.specificityRank
                    }
                    return a.confidence > b.confidence
                }
                return a.boundingBox.area < b.boundingBox.area
            }
            if let best {
                activeTarget = best
                isUserPinned = true
                return best
            }
        }
        let nearest = detectedSubjects.min { a, b in
            Self.distance(from: point, to: a.boundingBox) < Self.distance(from: point, to: b.boundingBox)
        }
        if let nearest,
           Self.distance(from: point, to: nearest.boundingBox) <= 0.07
            || hypot(nearest.center.x - point.x, nearest.center.y - point.y) <= 0.16 {
            activeTarget = nearest
            isUserPinned = true
            return nearest
        }
        return nil
    }

    /// Tap-to-Follow: automatically determines the best tracking bounding box at `point`:
    /// 1. Tightest containing detected region (`humanFace` vs `humanBody`, `animalFace` vs `animalBody`, `vehicle`, `ball`)
    /// 2. Best containing Vision salient object box (`salientObjectBoxes`) for arbitrary desk/real-world objects
    /// 3. Fallback tight custom tracking box centered on `point` (`customPoint`) to avoid grabbing background
    @discardableResult
    public mutating func pinTarget(
        at point: NormalizedPoint,
        salientObjectBoxes: [NormalizedRect] = [],
        defaultBoxWidth: Double = 0.13,
        defaultBoxHeight: Double = 0.13,
        framingTarget: NormalizedPoint = .center,
        maxStereoSafeVelocityDegPerSec: Double = 32.0,
        orientation: DeviceOrientation = .portrait
    ) -> DetectedSubject {
        if let matched = lockTarget(near: point) {
            let cmd = Self.computeFollowCommand(
                subjectCenter: matched.center,
                framingTarget: framingTarget,
                maxVelocityDegPerSec: maxStereoSafeVelocityDegPerSec,
                orientation: orientation
            )
            lastFollowCommand = cmd
            return matched
        }

        // Auto-snap to the tightest salient object box containing the tap point (ignoring near-fullscreen boxes)
        let matchingSalient = salientObjectBoxes
            .filter { $0.contains(point) && $0.area >= 0.004 && $0.area <= 0.65 }
            .min { $0.area < $1.area }

        let targetBox: NormalizedRect
        let regionKind: SubjectTrackingRegionKind
        let label: String
        if let salient = matchingSalient {
            targetBox = salient
            regionKind = .salientObject
            label = "Object"
        } else {
            let boxW = min(max(defaultBoxWidth, 0.08), 0.50)
            let boxH = min(max(defaultBoxHeight, 0.08), 0.50)
            let clampedX = min(max(point.x - boxW / 2.0, 0.0), 1.0 - boxW)
            let clampedY = min(max(point.y - boxH / 2.0, 0.0), 1.0 - boxH)
            targetBox = NormalizedRect(x: clampedX, y: clampedY, width: boxW, height: boxH)
            regionKind = .customPoint
            label = "Target"
        }

        let custom = DetectedSubject(
            id: Self.pinnedCustomTargetID,
            category: enabledCategories.first ?? .face,
            regionKind: regionKind,
            boundingBox: targetBox,
            confidence: 1.0,
            label: label
        )
        activeTarget = custom
        isUserPinned = true
        lastFollowCommand = Self.computeFollowCommand(
            subjectCenter: custom.center,
            framingTarget: framingTarget,
            maxVelocityDegPerSec: maxStereoSafeVelocityDegPerSec,
            orientation: orientation
        )
        return custom
    }

    private static func distance(from p: NormalizedPoint, to rect: NormalizedRect) -> Double {
        let dx = max(rect.x - p.x, 0.0, p.x - (rect.x + rect.width))
        let dy = max(rect.y - p.y, 0.0, p.y - (rect.y + rect.height))
        return hypot(dx, dy)
    }

    /// Updates the moving bounding box of a user-pinned target from high-frequency Vision `VNTrackObjectRequest`
    /// frames (~20 Hz) so the on-screen selection window glides continuously with the tracked object.
    @discardableResult
    public mutating func updatePinnedObjectBox(
        _ boundingBox: NormalizedRect,
        confidence: Double,
        framingTarget: NormalizedPoint = .center,
        maxStereoSafeVelocityDegPerSec: Double = 32.0,
        orientation: DeviceOrientation = .portrait
    ) -> GimbalFollowCommand? {
        guard isEnabled, isUserPinned, let current = activeTarget else {
            return nil
        }
        let updated = DetectedSubject(
            id: current.id,
            category: current.category,
            regionKind: current.regionKind,
            boundingBox: boundingBox,
            confidence: confidence,
            label: current.label
        )
        activeTarget = updated
        // Keep matching detectedSubjects entry in sync if the pinned target is also in detectedSubjects
        if let idx = detectedSubjects.firstIndex(where: { $0.id == updated.id }) {
            detectedSubjects[idx] = updated
        }
        let cmd = Self.computeFollowCommand(
            subjectCenter: updated.center,
            framingTarget: framingTarget,
            maxVelocityDegPerSec: maxStereoSafeVelocityDegPerSec,
            orientation: orientation
        )
        lastFollowCommand = cmd
        return cmd
    }

    /// Snaps a user-pinned custom target box to a higher-precision bounding box returned by
    /// on-demand Apple Vision Foreground Instance Segmentation / Rectangle Detection (~25 ms after tap).
    @discardableResult
    public mutating func refinePinnedTargetBox(
        _ boundingBox: NormalizedRect,
        regionKind: SubjectTrackingRegionKind = .salientObject,
        framingTarget: NormalizedPoint = .center,
        maxStereoSafeVelocityDegPerSec: Double = 32.0,
        orientation: DeviceOrientation = .portrait
    ) -> DetectedSubject? {
        guard isEnabled, isPinnedCustomTarget, let current = activeTarget else {
            return nil
        }
        let refined = DetectedSubject(
            id: current.id,
            category: current.category,
            regionKind: regionKind,
            boundingBox: boundingBox,
            confidence: 1.0,
            label: regionKind == .salientObject ? "Object" : current.label
        )
        activeTarget = refined
        lastFollowCommand = Self.computeFollowCommand(
            subjectCenter: refined.center,
            framingTarget: framingTarget,
            maxVelocityDegPerSec: maxStereoSafeVelocityDegPerSec,
            orientation: orientation
        )
        return refined
    }

    /// Single-pass O(W*H) extractor returning pixel-tight bounding boxes for ALL distinct foreground
    /// object instances (`1...255`) in a Vision `VNInstanceMaskObservation.instanceMask` (`OneComponent8`).
    /// Powers live tappable candidate hint boxes for plushies, packages, bottles, jars & cups!
    public static func extractAllInstanceBoundingBoxes(
        maskBytes: UnsafePointer<UInt8>,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        maxInstances: Int = 5
    ) -> [NormalizedRect] {
        guard width > 4, height > 4, bytesPerRow >= width else { return [] }
        let stride = (width >= 256 && height >= 256) ? 2 : 1
        var minX = [Int](repeating: width, count: 256)
        var maxX = [Int](repeating: -1, count: 256)
        var minY = [Int](repeating: height, count: 256)
        var maxY = [Int](repeating: -1, count: 256)
        var present = [Bool](repeating: false, count: 256)

        var y = 0
        while y < height {
            let row = maskBytes.advanced(by: y * bytesPerRow)
            var x = 0
            while x < width {
                let id = Int(row[x])
                if id != 0 {
                    present[id] = true
                    if x < minX[id] { minX[id] = x }
                    if x > maxX[id] { maxX[id] = x }
                    if y < minY[id] { minY[id] = y }
                    if y > maxY[id] { maxY[id] = y }
                }
                x += stride
            }
            y += stride
        }

        var boxes: [NormalizedRect] = []
        for id in 1..<256 where present[id] && maxX[id] >= minX[id] && maxY[id] >= minY[id] {
            let w = Double(maxX[id] - minX[id] + stride) / Double(width)
            let h = Double(maxY[id] - minY[id] + stride) / Double(height)
            let area = w * h
            guard area >= 0.004, area <= 0.72 else { continue }
            let padX = min(0.012, w * 0.05)
            let padY = min(0.012, h * 0.05)
            let left = max(0.0, Double(minX[id]) / Double(width) - padX)
            let top = max(0.0, Double(minY[id]) / Double(height) - padY)
            let right = min(1.0, Double(maxX[id] + stride) / Double(width) + padX)
            let bottom = min(1.0, Double(maxY[id] + stride) / Double(height) + padY)
            boxes.append(NormalizedRect(x: left, y: top, width: right - left, height: bottom - top))
        }

        // Prioritize medium-large centered foreground items first
        boxes.sort { a, b in
            let distA = hypot(a.center.x - 0.5, a.center.y - 0.5)
            let distB = hypot(b.center.x - 0.5, b.center.y - 0.5)
            let scoreA = a.area * 0.5 + max(0.0, 1.0 - distA) * 0.5
            let scoreB = b.area * 0.5 + max(0.0, 1.0 - distB) * 0.5
            return scoreA > scoreB
        }
        return Array(boxes.prefix(maxInstances))
    }

    /// Extracts the pixel-tight bounding box of the exact foreground object instance tapped at
    /// `tapBufferPoint` (top-left normalized `0...1`) from a Vision `VNInstanceMaskObservation.instanceMask`
    /// (`OneComponent8` pixel buffer where `0` = background and `1...255` = distinct object instances).
    ///
    /// Separates adjacent bottles/cans/jars cleanly and searches a tiny edge radius (~3.5%) if the user
    /// tapped slightly off the edge of a thin bottle neck or wrapper corner.
    public static func extractInstanceBoundingBox(
        maskBytes: UnsafePointer<UInt8>,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        tapBufferPoint: NormalizedPoint
    ) -> NormalizedRect? {
        guard width > 4, height > 4, bytesPerRow >= width else { return nil }
        let cx = min(max(Int((tapBufferPoint.x * Double(width - 1)).rounded()), 0), width - 1)
        let cy = min(max(Int((tapBufferPoint.y * Double(height - 1)).rounded()), 0), height - 1)

        var targetInstance = maskBytes[cy * bytesPerRow + cx]
        if targetInstance == 0 {
            let maxRadius = max(3, min(width, height) / 28)
            var found: UInt8 = 0
            outer: for r in 1...maxRadius {
                let minY = max(0, cy - r)
                let maxY = min(height - 1, cy + r)
                let minX = max(0, cx - r)
                let maxX = min(width - 1, cx + r)
                for x in minX...maxX {
                    let topVal = maskBytes[minY * bytesPerRow + x]
                    if topVal != 0 { found = topVal; break outer }
                    let botVal = maskBytes[maxY * bytesPerRow + x]
                    if botVal != 0 { found = botVal; break outer }
                }
                for y in minY...maxY {
                    let leftVal = maskBytes[y * bytesPerRow + minX]
                    if leftVal != 0 { found = leftVal; break outer }
                    let rightVal = maskBytes[y * bytesPerRow + maxX]
                    if rightVal != 0 { found = rightVal; break outer }
                }
            }
            targetInstance = found
        }
        guard targetInstance != 0 else { return nil }

        let stride = (width >= 256 && height >= 256) ? 2 : 1
        var minX = width
        var maxX = -1
        var minY = height
        var maxY = -1

        var y = 0
        while y < height {
            let row = maskBytes.advanced(by: y * bytesPerRow)
            var x = 0
            while x < width {
                if row[x] == targetInstance {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
                x += stride
            }
            y += stride
        }
        guard maxX >= minX, maxY >= minY else { return nil }

        let w = Double(maxX - minX + stride) / Double(width)
        let h = Double(maxY - minY + stride) / Double(height)
        let area = w * h
        guard area >= 0.0025, area <= 0.82 else { return nil }

        // Subtle 1% margin so tracking corner ticks hug the bottle/package without clipping its rim
        let padX = min(0.012, w * 0.05)
        let padY = min(0.012, h * 0.05)
        let left = max(0.0, Double(minX) / Double(width) - padX)
        let top = max(0.0, Double(minY) / Double(height) - padY)
        let right = min(1.0, Double(maxX + stride) / Double(width) + padX)
        let bottom = min(1.0, Double(maxY + stride) / Double(height) + padY)
        return NormalizedRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// 3-tier object box selector for arbitrary tapped items (bottles, jars, snack wrappers, boxes):
    /// 1. Pixel-exact Foreground Instance Mask box (best for bottles, cans, jars, cups & 3D items)
    /// 2. Tightest containing detected Rectangle box (best for flat wrappers, pouches, cartons & cards)
    /// 3. Tightest containing Saliency box (general fallback)
    public static func selectBestSegmentedObjectBox(
        at viewfinderPoint: NormalizedPoint,
        instanceBox: NormalizedRect?,
        rectangleBoxes: [NormalizedRect],
        salientBoxes: [NormalizedRect]
    ) -> NormalizedRect? {
        if let inst = instanceBox, inst.area >= 0.0025, inst.area <= 0.82 {
            return inst
        }
        if let bestRect = rectangleBoxes
            .filter({ $0.contains(viewfinderPoint) && $0.area >= 0.003 && $0.area <= 0.72 })
            .min(by: { $0.area < $1.area }) {
            return bestRect
        }
        if let bestSalient = salientBoxes
            .filter({ $0.contains(viewfinderPoint) && $0.area >= 0.004 && $0.area <= 0.65 })
            .min(by: { $0.area < $1.area }) {
            return bestSalient
        }
        return nil
    }

    /// Releases manual tap-to-follow pin and returns to automatic AI subject selection.
    public mutating func clearPinnedTarget() {
        let wasCustom = isPinnedCustomTarget
        isUserPinned = false
        if wasCustom {
            activeTarget = nil
            lastFollowCommand = nil
        }
    }

    /// Smooth, anti-hunting cinematic auto-zoom framing policy (opt-in, default OFF).
    /// Keeps the tracked subject comfortably sized within `22%...44%` of the viewfinder frame:
    /// - Inside deadband (`0.22...0.44`): returns `nil` (zero zoom hunting)
    /// - Too small (`< 0.22`): smoothly damps zoom IN toward `maxZoom`
    /// - Too large (`> 0.44`): smoothly damps zoom OUT toward `minZoom` (`1.0×` in 3D Spatial mode, `0.5×` in 2D)
    public static func computeAutoZoomTarget(
        currentZoom: Double,
        subjectBox: NormalizedRect,
        minZoom: Double = 1.0,
        maxZoom: Double = 3.0
    ) -> Double? {
        let sizeRatio = max(subjectBox.width, subjectBox.height)
        guard sizeRatio > 0.02 else { return nil }
        let lowerBand = 0.22
        let upperBand = 0.44
        guard sizeRatio < lowerBand || sizeRatio > upperBand else { return nil }

        let targetRatio = sizeRatio < lowerBand ? 0.30 : 0.34
        let rawIdeal = currentZoom * (targetRatio / max(0.08, sizeRatio))
        let damping = sizeRatio < lowerBand ? 0.30 : 0.35
        let blended = currentZoom + (rawIdeal - currentZoom) * damping
        let clamped = min(max(blended, minZoom), maxZoom)
        let rounded = (clamped * 20.0).rounded() / 20.0
        guard abs(rounded - currentZoom) >= 0.08 else { return nil }
        return rounded
    }

    /// Determines whether live hardware AF/AE should immediately refresh on the tracked object.
    /// Triggers on 2D lateral shift, Z-axis depth/scale change (object moving closer/farther while center
    /// stays still), or periodic heartbeat to prevent focus/metering drift on close-up objects.
    public static func shouldRefreshTrackedAF(
        previousBox: NormalizedRect?,
        currentBox: NormalizedRect,
        elapsedSeconds: Double
    ) -> Bool {
        guard let prev = previousBox else { return true }
        guard elapsedSeconds >= 0.20 else { return false }
        let centerMoved = hypot(currentBox.center.x - prev.center.x, currentBox.center.y - prev.center.y)
        if centerMoved >= 0.028 {
            return true
        }
        let prevArea = max(0.0001, prev.area)
        let curArea = max(0.0001, currentBox.area)
        let areaRatio = max(curArea / prevArea, prevArea / curArea)
        if areaRatio >= 1.10 {
            return true
        }
        let wRatio = max(currentBox.width / max(0.001, prev.width), prev.width / max(0.001, currentBox.width))
        let hRatio = max(currentBox.height / max(0.001, prev.height), prev.height / max(0.001, currentBox.height))
        if wRatio >= 1.06 || hRatio >= 1.06 {
            return true
        }
        return elapsedSeconds >= 0.75
    }

    /// Computes stereo-safe DockKit gimbal pan/tilt angular velocity (deg/s) mapped to the phone's
    /// true physical gravity axes (`portrait`, `landscapeLeft`, `landscapeRight`, `portraitUpsideDown`).
    /// Positive `panVelocityDegPerSec` = pan physically RIGHT; positive `tiltVelocityDegPerSec` = tilt physically UP.
    public static func computeFollowCommand(
        subjectCenter: NormalizedPoint,
        framingTarget: NormalizedPoint = .center,
        deadzone: Double = 0.045,
        maxVelocityDegPerSec: Double = 32.0,
        orientation: DeviceOrientation = .portrait
    ) -> GimbalFollowCommand {
        let dx = subjectCenter.x - framingTarget.x
        let dy = subjectCenter.y - framingTarget.y
        let panError: Double
        let tiltError: Double
        switch orientation {
        case .portrait:
            panError = dx
            tiltError = -dy
        case .landscapeLeft:
            // Portrait-locked window rotated 90° CCW physically: +Y is physical RIGHT, -X is physical UP
            panError = dy
            tiltError = -dx
        case .landscapeRight:
            // Portrait-locked window rotated 90° CW physically: -Y is physical RIGHT, +X is physical UP
            panError = -dy
            tiltError = dx
        case .portraitUpsideDown:
            panError = -dx
            tiltError = dy
        }
        let isCentered = abs(panError) <= deadzone && abs(tiltError) <= deadzone
        if isCentered {
            return GimbalFollowCommand(
                targetPoint: subjectCenter,
                panVelocityDegPerSec: 0,
                tiltVelocityDegPerSec: 0,
                isCentered: true
            )
        }
        // Proportional gain clamped strictly to stereo-safe gimbal angular velocity (prevents Vision Pro nausea)
        let rawPan = panError * 95.0
        let rawTilt = tiltError * 70.0
        let pan = min(max(rawPan, -maxVelocityDegPerSec), maxVelocityDegPerSec)
        let tilt = min(max(rawTilt, -maxVelocityDegPerSec * 0.75), maxVelocityDegPerSec * 0.75)
        return GimbalFollowCommand(
            targetPoint: subjectCenter,
            panVelocityDegPerSec: (pan * 10.0).rounded() / 10.0,
            tiltVelocityDegPerSec: (tilt * 10.0).rounded() / 10.0,
            isCentered: false
        )
    }

    private func scoreStickyMatch(candidate: DetectedSubject, previous: DetectedSubject) -> Double {
        let iou = candidate.boundingBox.iou(with: previous.boundingBox)
        let dist = hypot(candidate.center.x - previous.center.x, candidate.center.y - previous.center.y)
        let proximity = max(0.0, 1.0 - dist * 2.5)
        let sameRegionBonus = candidate.regionKind == previous.regionKind ? 0.40 : (candidate.category == previous.category ? 0.12 : 0.0)
        return iou * 0.50 + proximity * 0.40 + sameRegionBonus
    }

    private func pickPrimaryTarget(from list: [DetectedSubject], near target: NormalizedPoint) -> DetectedSubject? {
        list.max { a, b in
            let scoreA = a.confidence * 0.6 + max(0.0, 1.0 - hypot(a.center.x - target.x, a.center.y - target.y)) * 0.4
            let scoreB = b.confidence * 0.6 + max(0.0, 1.0 - hypot(b.center.x - target.x, b.center.y - target.y)) * 0.4
            return scoreA < scoreB
        }
    }
}
