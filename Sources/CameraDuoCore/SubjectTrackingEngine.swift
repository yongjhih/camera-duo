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

    /// Maps an upright oriented-buffer normalized point (`0...1` top-left) back into native landscape camera
    /// sensor coordinates (`cgOrientation = .up`, width > height) for `CNObjectTracker` & `ViTTrack`.
    func orientedToSensor(rotationDegrees: Double) -> NormalizedPoint {
        let angle = ((Int(rotationDegrees.rounded()) % 360) + 360) % 360
        switch angle {
        case 90:  return NormalizedPoint(x: y, y: 1.0 - x)
        case 270: return NormalizedPoint(x: 1.0 - y, y: x)
        case 180: return NormalizedPoint(x: 1.0 - x, y: 1.0 - y)
        default:  return self
        }
    }

    /// Inverse of `orientedToSensor(rotationDegrees:)`: maps a native landscape sensor point into upright oriented buffer coordinates.
    func sensorToOriented(rotationDegrees: Double) -> NormalizedPoint {
        let angle = ((Int(rotationDegrees.rounded()) % 360) + 360) % 360
        switch angle {
        case 90:  return NormalizedPoint(x: 1.0 - y, y: x)
        case 270: return NormalizedPoint(x: y, y: 1.0 - x)
        case 180: return NormalizedPoint(x: 1.0 - x, y: 1.0 - y)
        default:  return self
        }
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

    /// Maps an upright oriented-buffer normalized rect (`0...1` top-left) into native landscape camera sensor
    /// coordinates (`cgOrientation = .up`, width > height) so Apple `CNObjectTracker` always runs at full native accuracy!
    public func orientedToSensor(rotationDegrees: Double) -> NormalizedRect {
        let angle = ((Int(rotationDegrees.rounded()) % 360) + 360) % 360
        switch angle {
        case 90:
            return NormalizedRect(x: y, y: max(0.0, 1.0 - (x + width)), width: height, height: width)
        case 270:
            return NormalizedRect(x: max(0.0, 1.0 - (y + height)), y: x, width: height, height: width)
        case 180:
            return NormalizedRect(x: max(0.0, 1.0 - (x + width)), y: max(0.0, 1.0 - (y + height)), width: width, height: height)
        default:
            return self
        }
    }

    /// Inverse of `orientedToSensor(rotationDegrees:)`: maps a native landscape sensor rect into upright oriented buffer coordinates.
    public func sensorToOriented(rotationDegrees: Double) -> NormalizedRect {
        let angle = ((Int(rotationDegrees.rounded()) % 360) + 360) % 360
        switch angle {
        case 90:
            return NormalizedRect(x: max(0.0, 1.0 - (y + height)), y: x, width: height, height: width)
        case 270:
            return NormalizedRect(x: y, y: max(0.0, 1.0 - (x + width)), width: height, height: width)
        case 180:
            return NormalizedRect(x: max(0.0, 1.0 - (x + width)), y: max(0.0, 1.0 - (y + height)), width: width, height: height)
        default:
            return self
        }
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
    public var isReacquiring: Bool = false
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

        // Once the user pins a custom or salient object (small figurine, bottle, package, etc.),
        // Vision's 30Hz VNTrackObjectRequest(.accurate) is the sole owner of `activeTarget.boundingBox`.
        // `ingest(detections:)` still refreshes `detectedSubjects` (for Group Auto-Zoom), but MUST NEVER
        // hijack or overwrite the pinned object with an unrelated face/body/desk detection!
        if isUserPinned,
           let pinned = activeTarget,
           (isPinnedCustomTarget || pinned.regionKind == .salientObject || pinned.regionKind == .customPoint) {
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

        // Sticky lock: prefer the detection best matching the previous active target (exact ID or IoU + proximity).
        // When user-pinned to a semantic region (e.g. face/pet/ball), restrict sticky updates to the SAME regionKind!
        // Passive `.salientObject` hint boxes are NEVER auto-locked when `!isUserPinned` (only locked on explicit user tap),
        // so when no face/pet/vehicle/ball is in frame, the viewfinder stays clean with ZERO forced tags!
        let autoLockPool = filtered.filter { $0.regionKind != .salientObject }
        if let previous = activeTarget {
            let stickyPool = isUserPinned
                ? filtered.filter { $0.regionKind == previous.regionKind }
                : autoLockPool
            if let exactID = stickyPool.first(where: { $0.id == previous.id }) {
                activeTarget = exactID
            } else {
                let bestSticky = stickyPool.max { a, b in
                    scoreStickyMatch(candidate: a, previous: previous) < scoreStickyMatch(candidate: b, previous: previous)
                }
                if let bestSticky, scoreStickyMatch(candidate: bestSticky, previous: previous) >= 0.25 {
                    activeTarget = bestSticky
                } else if !isUserPinned {
                    activeTarget = pickPrimaryTarget(from: autoLockPool, near: framingTarget)
                }
            }
        } else {
            activeTarget = pickPrimaryTarget(from: autoLockPool, near: framingTarget)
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
    ///
    /// When `allowProximityFallback` is `false` (used when re-tapping a new area while ALREADY pinned),
    /// only accepts a direct containing hit on a DIFFERENT candidate so tapping a new bottle/doll/package
    /// never gets magnetically pulled back onto the previously locked target!
    @discardableResult
    public mutating func lockTarget(
        near point: NormalizedPoint,
        excludeTargetID: String? = nil,
        allowProximityFallback: Bool = true
    ) -> DetectedSubject? {
        let pool = detectedSubjects.filter { $0.id != excludeTargetID }
        guard !pool.isEmpty else { return nil }
        let containing = pool.filter { candidate in
            guard candidate.boundingBox.contains(point) else { return false }
            // Never auto-lock onto a huge coarse foreground blob (>22% of screen) on tap — let 2.6x zoomed ROI
            // segmentation isolate the exact small figurine/item right under the user's finger instead!
            if candidate.regionKind == .salientObject && candidate.boundingBox.area > 0.22 {
                return false
            }
            return true
        }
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
        guard allowProximityFallback else { return nil }
        let nearest = pool.min { a, b in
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
    /// 3. Fallback tight custom tracking box centered on `point` (`customPoint`) — immediately refined by
    ///    on-demand Vision Foreground Instance Segmentation + Rectangle Detection (~25ms)!
    ///
    /// If the user is ALREADY pinned and taps a new area, excludes the old target & disables proximity snap
    /// so re-tapping anywhere cleanly searches & locks onto the newly tapped region!
    @discardableResult
    public mutating func pinTarget(
        at point: NormalizedPoint,
        salientObjectBoxes: [NormalizedRect] = [],
        defaultBoxWidth: Double = 0.11,
        defaultBoxHeight: Double = 0.11,
        framingTarget: NormalizedPoint = .center,
        maxStereoSafeVelocityDegPerSec: Double = 32.0,
        orientation: DeviceOrientation = .portrait
    ) -> DetectedSubject {
        let wasAlreadyPinned = isUserPinned
        let previousID = wasAlreadyPinned ? activeTarget?.id : nil
        if let matched = lockTarget(
            near: point,
            excludeTargetID: previousID,
            allowProximityFallback: !wasAlreadyPinned
        ) {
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
    /// Updates the moving bounding box of a user-pinned target from high-frequency Vision `VNTrackObjectRequest`
    /// frames (~20 Hz) with adaptive EMA smoothing + micro-jitter deadband so the on-screen selection window
    /// glides smoothly without vibrating when the object is stationary.
    @discardableResult
    public mutating func updatePinnedObjectBox(
        _ boundingBox: NormalizedRect,
        confidence: Double,
        framingTarget: NormalizedPoint = .center,
        maxStereoSafeVelocityDegPerSec: Double = 32.0,
        orientation: DeviceOrientation = .portrait,
        applySmoothing: Bool = true,
        responsiveScale: Bool = false
    ) -> GimbalFollowCommand? {
        guard isEnabled, isUserPinned, let current = activeTarget else {
            return nil
        }
        let smoothedBox: NormalizedRect
        if applySmoothing {
            smoothedBox = Self.smoothBoundingBox(
                previous: current.boundingBox,
                incoming: boundingBox,
                responsiveScale: responsiveScale
            )
        } else {
            smoothedBox = boundingBox
        }
        let updated = DetectedSubject(
            id: current.id,
            category: current.category,
            regionKind: current.regionKind,
            boundingBox: smoothedBox,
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

    /// Adaptive filter tuned for small handheld figurines & moving subjects:
    /// - Position `(cx, cy)` tracks snappily (`0.50...0.85`) with tight `0.005` (~2pt) deadband so the box sticks like glue
    /// - When `responsiveScale == false`: heavy anti-breathing damping (`0.08`) + `4.5%` deadband for noisy template trackers.
    /// - When `responsiveScale == true`: Apple Cinematic `CNObjectTracker` natively outputs smooth Z-depth scale, so use
    ///   snappy `0.36` scale tracking (`0.008` deadband) so approaching/retreating objects zoom 1:1 with the user's hand!
    public static func smoothBoundingBox(
        previous: NormalizedRect,
        incoming: NormalizedRect,
        responsiveScale: Bool = false
    ) -> NormalizedRect {
        let centerDelta = hypot(incoming.center.x - previous.center.x, incoming.center.y - previous.center.y)
        let sizeDelta = max(abs(incoming.width - previous.width), abs(incoming.height - previous.height))
        let sizeDeadband = responsiveScale ? 0.008 : 0.045
        // Deadband: hold completely still against tiny sub-2pt sensor noise
        if centerDelta < 0.005 && sizeDelta < sizeDeadband {
            return previous
        }
        // Snappy position response so small moving models never outrun the reticle
        let posAlpha = centerDelta < 0.005 ? 0.0 : min(0.85, max(0.50, centerDelta * 6.0))
        let sizeAlpha: Double = {
            guard sizeDelta >= sizeDeadband else { return 0.0 }
            if responsiveScale {
                return sizeDelta > 0.14 ? 0.22 : 0.36
            }
            return 0.08
        }()
        let cx = previous.center.x + (incoming.center.x - previous.center.x) * posAlpha
        let cy = previous.center.y + (incoming.center.y - previous.center.y) * posAlpha
        let w = previous.width + (incoming.width - previous.width) * sizeAlpha
        let h = previous.height + (incoming.height - previous.height) * sizeAlpha
        return NormalizedRect(
            x: min(max(cx - w / 2.0, 0.0), 1.0 - w),
            y: min(max(cy - h / 2.0, 0.0), 1.0 - h),
            width: w,
            height: h
        )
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
        guard isEnabled,
              isUserPinned,
              let current = activeTarget,
              (isPinnedCustomTarget || current.regionKind == .salientObject || current.regionKind == .customPoint) else {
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
            guard area >= 0.012, area <= 0.26 else { continue }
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
        tapBufferPoint: NormalizedPoint,
        outlierTrimPercent: Int = 0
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
        var xHist = outlierTrimPercent > 0 ? [Int](repeating: 0, count: width) : []
        var yHist = outlierTrimPercent > 0 ? [Int](repeating: 0, count: height) : []
        var pixelCount = 0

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
                    if outlierTrimPercent > 0 {
                        xHist[x] += 1
                        yHist[y] += 1
                        pixelCount += 1
                    }
                }
                x += stride
            }
            y += stride
        }
        guard maxX >= minX, maxY >= minY else { return nil }

        // Optional O(W+H) percentile trim removes stray clear-bag edges or thin fingers holding a plushie!
        if outlierTrimPercent > 0, pixelCount >= 40 {
            let trimCount = max(1, (pixelCount * min(outlierTrimPercent, 15)) / 100)
            var acc = 0
            for xi in minX...maxX {
                acc += xHist[xi]
                if acc >= trimCount { minX = xi; break }
            }
            acc = 0
            for xi in (minX...maxX).reversed() {
                acc += xHist[xi]
                if acc >= trimCount { maxX = xi; break }
            }
            acc = 0
            for yi in minY...maxY {
                acc += yHist[yi]
                if acc >= trimCount { minY = yi; break }
            }
            acc = 0
            for yi in (minY...maxY).reversed() {
                acc += yHist[yi]
                if acc >= trimCount { maxY = yi; break }
            }
            guard maxX >= minX, maxY >= minY else { return nil }
        }

        let w = Double(maxX - minX + stride) / Double(width)
        let h = Double(maxY - minY + stride) / Double(height)
        let area = w * h
        guard area >= 0.0005, area <= 0.82 else { return nil }

        // Subtle 1% margin so tracking corner ticks hug the bottle/package without clipping its rim
        let padX = min(0.012, w * 0.05)
        let padY = min(0.012, h * 0.05)
        let left = max(0.0, Double(minX) / Double(width) - padX)
        let top = max(0.0, Double(minY) / Double(height) - padY)
        let right = min(1.0, Double(maxX + stride) / Double(width) + padX)
        let bottom = min(1.0, Double(maxY + stride) / Double(height) + padY)
        return NormalizedRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// Standard YCbCr human skin-tone predicate (robust across indoor/outdoor lighting while sparing white/blue/black/green/yellow objects).
    public static func isHumanSkinPixel(r: UInt8, g: UInt8, b: UInt8) -> Bool {
        guard r > g && r > b else { return false }
        let rf = Double(r), gf = Double(g), bf = Double(b)
        let y  =  0.299 * rf + 0.587 * gf + 0.114 * bf
        let cb = 128.0 - 0.168736 * rf - 0.331264 * gf + 0.5 * bf
        let cr = 128.0 + 0.5 * rf - 0.418688 * gf - 0.081312 * bf
        return y > 38.0 && cb >= 75.0 && cb <= 128.0 && cr >= 131.0 && cr <= 176.0
    }

    /// Hand-severing foreground segmentation (~2–3 ms on a 128×128 grid):
    /// When a user holds a plushie, bottle, or figurine and taps on the object (non-skin pixels),
    /// removes skin-colored hand/finger pixels from the Apple Neural Engine foreground mask and runs a
    /// connected-component BFS from the tap point — completely detaching the holding arm & fingers so
    /// ONLY the whole held object is boxed!
    public static func extractHandSeparatedInstanceBox(
        maskBytes: UnsafePointer<UInt8>,
        maskWidth: Int,
        maskHeight: Int,
        maskBytesPerRow: Int,
        rgbaBytes: UnsafePointer<UInt8>,
        rgbaWidth: Int,
        rgbaHeight: Int,
        rgbaBytesPerRow: Int,
        tapBufferPoint: NormalizedPoint
    ) -> NormalizedRect? {
        guard maskWidth > 4, maskHeight > 4, rgbaWidth >= 16, rgbaHeight >= 16 else { return nil }
        let tapMX = min(max(Int((tapBufferPoint.x * Double(maskWidth - 1)).rounded()), 0), maskWidth - 1)
        let tapMY = min(max(Int((tapBufferPoint.y * Double(maskHeight - 1)).rounded()), 0), maskHeight - 1)
        let targetID = maskBytes[tapMY * maskBytesPerRow + tapMX]
        if targetID == 0 {
            // Fall back to standard radius search if tap landed right on the edge
            return extractInstanceBoundingBox(
                maskBytes: maskBytes,
                width: maskWidth,
                height: maskHeight,
                bytesPerRow: maskBytesPerRow,
                tapBufferPoint: tapBufferPoint,
                outlierTrimPercent: 4
            )
        }

        let gw = rgbaWidth
        let gh = rgbaHeight
        let tapGX = min(max(Int((tapBufferPoint.x * Double(gw - 1)).rounded()), 0), gw - 1)
        let tapGY = min(max(Int((tapBufferPoint.y * Double(gh - 1)).rounded()), 0), gh - 1)

        // Check if the user intentionally tapped on skin (e.g., face/hand) — if so, preserve skin!
        var skinHits = 0
        var tapSamples = 0
        for dy in -3...3 {
            let py = min(max(tapGY + dy, 0), gh - 1)
            let row = rgbaBytes.advanced(by: py * rgbaBytesPerRow)
            for dx in -3...3 {
                let px = min(max(tapGX + dx, 0), gw - 1)
                let o = px * 4
                if isHumanSkinPixel(r: row[o], g: row[o + 1], b: row[o + 2]) {
                    skinHits += 1
                }
                tapSamples += 1
            }
        }
        let tapIsSkin = tapSamples > 0 && (Double(skinHits) / Double(tapSamples)) > 0.35
        if tapIsSkin {
            return extractInstanceBoundingBox(
                maskBytes: maskBytes,
                width: maskWidth,
                height: maskHeight,
                bytesPerRow: maskBytesPerRow,
                tapBufferPoint: tapBufferPoint,
                outlierTrimPercent: 4
            )
        }

        // Build non-skin passable grid on the foreground instance and count raw vs non-skin pixels
        var passable = [Bool](repeating: false, count: gw * gh)
        var rawCount = 0
        for y in 0..<gh {
            let my = min(maskHeight - 1, (y * maskHeight) / gh)
            let mRow = maskBytes.advanced(by: my * maskBytesPerRow)
            let rRow = rgbaBytes.advanced(by: y * rgbaBytesPerRow)
            for x in 0..<gw {
                let mx = min(maskWidth - 1, (x * maskWidth) / gw)
                if mRow[mx] == targetID {
                    rawCount += 1
                    let o = x * 4
                    if !isHumanSkinPixel(r: rRow[o], g: rRow[o + 1], b: rRow[o + 2]) {
                        passable[y * gw + x] = true
                    }
                }
            }
        }

        // Find nearest passable seed near tap (in case tap center grazed a shadow/finger edge)
        var seedIdx: Int?
        if passable[tapGY * gw + tapGX] {
            seedIdx = tapGY * gw + tapGX
        } else {
            outer: for r in 1...4 {
                for dy in -r...r {
                    for dx in -r...r {
                        let nx = tapGX + dx, ny = tapGY + dy
                        if nx >= 0 && nx < gw && ny >= 0 && ny < gh && passable[ny * gw + nx] {
                            seedIdx = ny * gw + nx
                            break outer
                        }
                    }
                }
            }
        }
        guard let startIdx = seedIdx, rawCount >= 12 else {
            return extractInstanceBoundingBox(
                maskBytes: maskBytes,
                width: maskWidth,
                height: maskHeight,
                bytesPerRow: maskBytesPerRow,
                tapBufferPoint: tapBufferPoint,
                outlierTrimPercent: 4
            )
        }

        // Connected-component BFS from the tapped non-skin object -> severs holding arm/fingers cleanly!
        var visited = [Bool](repeating: false, count: gw * gh)
        var queue = [Int]()
        queue.reserveCapacity(min(rawCount, gw * gh))
        queue.append(startIdx)
        visited[startIdx] = true
        var head = 0
        var minX = gw, maxX = -1, minY = gh, maxY = -1
        while head < queue.count {
            let cur = queue[head]
            head += 1
            let cx = cur % gw
            let cy = cur / gw
            if cx < minX { minX = cx }
            if cx > maxX { maxX = cx }
            if cy < minY { minY = cy }
            if cy > maxY { maxY = cy }
            if cx > 0 {
                let ni = cur - 1
                if !visited[ni] && passable[ni] { visited[ni] = true; queue.append(ni) }
            }
            if cx + 1 < gw {
                let ni = cur + 1
                if !visited[ni] && passable[ni] { visited[ni] = true; queue.append(ni) }
            }
            if cy > 0 {
                let ni = cur - gw
                if !visited[ni] && passable[ni] { visited[ni] = true; queue.append(ni) }
            }
            if cy + 1 < gh {
                let ni = cur + gw
                if !visited[ni] && passable[ni] { visited[ni] = true; queue.append(ni) }
            }
        }

        // Only adopt BFS hand-severed box if it kept a meaningful coherent object (>= 12% of raw mask)
        guard queue.count >= max(10, rawCount / 9), maxX >= minX, maxY >= minY else {
            return extractInstanceBoundingBox(
                maskBytes: maskBytes,
                width: maskWidth,
                height: maskHeight,
                bytesPerRow: maskBytesPerRow,
                tapBufferPoint: tapBufferPoint,
                outlierTrimPercent: 4
            )
        }

        let w = Double(maxX - minX + 1) / Double(gw)
        let h = Double(maxY - minY + 1) / Double(gh)
        let area = w * h
        guard area >= 0.0005, area <= 0.82 else { return nil }
        let padX = min(0.018, w * 0.06)
        let padY = min(0.018, h * 0.08)
        let left = max(0.0, Double(minX) / Double(gw) - padX)
        let top = max(0.0, Double(minY) / Double(gh) - padY)
        let right = min(1.0, Double(maxX + 1) / Double(gw) + padX)
        let bottom = min(1.0, Double(maxY + 1) / Double(gh) + padY)
        return NormalizedRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// Computes a clamped local ROI crop rectangle (top-left normalized `0...1`) centered on `center`
    /// so small figurines/models get magnified ~2.6× before Apple Vision Foreground Instance Mask & Contour
    /// segmentation runs!
    public static func roiPatchRect(
        around center: NormalizedPoint,
        patchScale: Double = 0.38
    ) -> NormalizedRect {
        let s = min(max(patchScale, 0.20), 0.85)
        let x = min(max(center.x - s / 2.0, 0.0), 1.0 - s)
        let y = min(max(center.y - s / 2.0, 0.0), 1.0 - s)
        return NormalizedRect(x: x, y: y, width: s, height: s)
    }

    /// Maps a bounding box detected inside a local ROI crop (`0...1` inside `roiPatch`) back to full-frame
    /// normalized buffer coordinates (`0...1`).
    public static func mapROIBoxToFullBuffer(
        _ roiBox: NormalizedRect,
        roiPatch: NormalizedRect
    ) -> NormalizedRect {
        let x = min(max(roiPatch.x + roiBox.x * roiPatch.width, 0.0), 1.0)
        let y = min(max(roiPatch.y + roiBox.y * roiPatch.height, 0.0), 1.0)
        let w = min(max(roiBox.width * roiPatch.width, 0.01), 1.0 - x)
        let h = min(max(roiBox.height * roiPatch.height, 0.01), 1.0 - y)
        return NormalizedRect(x: x, y: y, width: w, height: h)
    }

    /// Hard Anti-Inflation Scale Lock for `VNTrackObjectRequest`:
    /// Keeps the tracker's `(centerX, centerY)` 100% responsive while preventing KCF scale-pyramid drift from
    /// self-inflating a small object's tracking box onto the desk/background.
    /// Returns `didExceedInflationLimit = true` when KCF's internal box bloated or collapsed past safe bounds
    /// so the caller immediately re-seeds KCF with the clean `lockedSize`!
    public static func clampTrackedTemplateBox(
        raw: NormalizedRect,
        lockedSize: (width: Double, height: Double),
        minScale: Double = 0.86,
        maxScale: Double = 1.14
    ) -> (box: NormalizedRect, didExceedInflationLimit: Bool) {
        let safeW = max(0.03, lockedSize.width)
        let safeH = max(0.03, lockedSize.height)
        let ratioW = raw.width / safeW
        let ratioH = raw.height / safeH
        let didExceed = ratioW > (maxScale + 0.04) || ratioH > (maxScale + 0.04)
            || ratioW < (minScale - 0.06) || ratioH < (minScale - 0.06)

        let clampedW = min(max(raw.width, safeW * minScale), safeW * maxScale)
        let clampedH = min(max(raw.height, safeH * minScale), safeH * maxScale)
        let cx = raw.center.x
        let cy = raw.center.y
        let clampedRect = NormalizedRect(
            x: min(max(cx - clampedW / 2.0, 0.0), 1.0 - clampedW),
            y: min(max(cy - clampedH / 2.0, 0.0), 1.0 - clampedH),
            width: clampedW,
            height: clampedH
        )
        return (clampedRect, didExceed)
    }

    /// 4-tier object box selector for arbitrary tapped items (small figurines, bottles, jars, snack wrappers, boxes):
    /// 1. Pixel-exact Foreground Instance Mask box (zoomed ROI for small models, full-frame for large items)
    /// 2. Tightest containing detected Rectangle box (best for flat wrappers, pouches, cartons & cards)
    /// 3. Tightest containing Zoomed-ROI Contour box (silhouette fallback for tiny models on textured desks!)
    /// 4. Compact containing Saliency box (strictly capped at `area <= 0.28` so unrecognized small models never swallow the desk!)
    public static func selectBestSegmentedObjectBox(
        at viewfinderPoint: NormalizedPoint,
        instanceBox: NormalizedRect?,
        rectangleBoxes: [NormalizedRect],
        roiContourBoxes: [NormalizedRect] = [],
        salientBoxes: [NormalizedRect]
    ) -> NormalizedRect? {
        if let inst = instanceBox, inst.area >= 0.0005, inst.area <= 0.82 {
            return inst
        }
        if let bestRect = rectangleBoxes
            .filter({ $0.contains(viewfinderPoint) && $0.area >= 0.001 && $0.area <= 0.72 })
            .min(by: { $0.area < $1.area }) {
            return bestRect
        }
        if let bestContour = roiContourBoxes
            .filter({ $0.contains(viewfinderPoint) && $0.area >= 0.0005 && $0.area <= 0.24 })
            .min(by: { $0.area < $1.area }) {
            return bestContour
        }
        if let bestSalient = salientBoxes
            .filter({ $0.contains(viewfinderPoint) && $0.area >= 0.004 && $0.area <= 0.36 && $0.width <= 0.84 && $0.height <= 0.78 })
            .min(by: { $0.area < $1.area }) {
            return bestSalient
        }
        return nil
    }

    /// Fuses Apple's native Cinematic Mode `CNObjectTracker.findObject` bounding box (2.6ms, ignores holding hands
    /// and background clutter) with our hand-severed foreground mask box:
    /// - If `cinematicBox` is valid and `maskBox` extends significantly into background/arm (`> 1.45×` taller/wider
    ///   in the orthogonal axis or `> 2.2×` larger), prefers the crisp `cinematicBox`.
    /// - If `cinematicBox` locked only onto a plushie's face/head inside a clean, same-height whole-body `maskBox`,
    ///   expands cleanly to the whole-object `maskBox`.
    public static func fuseCinematicAndMaskBox(
        cinematicBox: NormalizedRect?,
        cinematicConfidence: Double,
        maskBox: NormalizedRect?
    ) -> NormalizedRect? {
        guard let cn = cinematicBox, cinematicConfidence >= 0.45, cn.area >= 0.001, cn.area <= 0.65 else {
            return maskBox
        }
        guard let mask = maskBox else {
            return cn
        }
        // Only expand `cn` into `mask` when `cn` locked onto a compact near-square sub-part (e.g. a plushie's
        // round face 0.20×0.20) inside a clean same-thickness whole-object mask (e.g. 0.59×0.20).
        // When `cn` already returned a well-proportioned elongated whole-object box (e.g. 0.30×0.13), trust Cinematic!
        let cnAspect = cn.width / max(0.01, cn.height)
        let isCompactSquareSubpart = (cnAspect >= 0.72 && cnAspect <= 1.38)
        let overlapsCN = mask.iou(with: cn) >= 0.15 || mask.contains(cn.center)
        let widthRatio = mask.width / max(0.02, cn.width)
        let heightRatio = mask.height / max(0.02, cn.height)
        let cleanSingleAxisExpansion = (
            (heightRatio <= 1.35 && widthRatio >= 1.40 && widthRatio <= 3.20)
            || (widthRatio <= 1.35 && heightRatio >= 1.40 && heightRatio <= 3.20)
        )
        if isCompactSquareSubpart && overlapsCN && cleanSingleAxisExpansion && mask.area <= 0.28 {
            return mask
        }
        return cn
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

    /// Smooth, anti-hunting Center-Stage-style auto-zoom framing policy (opt-in, default OFF).
    /// - **Single subject**: keeps the target comfortably framed within `22%...44%` of the viewfinder.
    /// - **Group / Multi-character**: detects when additional people or pets enter the frame, computes the
    ///   union bounding box of all live characters, and smoothly zooms OUT if any character approaches the
    ///   frame edge (`< 10%` margin) or the group span exceeds `72%` — respecting `minZoom` (`1.0×` in 3D, `0.5×` in 2D)!
    public static func computeAutoZoomTarget(
        currentZoom: Double,
        subjectBox: NormalizedRect,
        otherSubjects: [DetectedSubject] = [],
        minZoom: Double = 1.0,
        maxZoom: Double = 3.0
    ) -> Double? {
        // Include any additional live characters (people/pets) with solid confidence to form a group union box
        let companionBoxes = otherSubjects
            .filter { det in
                det.confidence >= 0.50
                    && (det.regionKind == .humanFace
                        || det.regionKind == .humanBody
                        || det.regionKind == .animalFace
                        || det.regionKind == .animalBody)
                    && det.boundingBox.iou(with: subjectBox) < 0.65
            }
            .map(\.boundingBox)

        let allBoxes = [subjectBox] + companionBoxes
        let isGroup = allBoxes.count >= 2

        let unionMinX = allBoxes.map(\.x).min() ?? subjectBox.x
        let unionMinY = allBoxes.map(\.y).min() ?? subjectBox.y
        let unionMaxX = allBoxes.map { $0.x + $0.width }.max() ?? (subjectBox.x + subjectBox.width)
        let unionMaxY = allBoxes.map { $0.y + $0.height }.max() ?? (subjectBox.y + subjectBox.height)
        let unionBox = NormalizedRect(
            x: unionMinX,
            y: unionMinY,
            width: unionMaxX - unionMinX,
            height: unionMaxY - unionMinY
        )

        let sizeRatio = max(unionBox.width, unionBox.height)
        guard sizeRatio > 0.02 else { return nil }

        // Edge breathing-room check: if a second character is near any frame edge, smoothly zoom OUT!
        let nearEdge = isGroup && (
            unionMinX < 0.10 || unionMaxX > 0.90 || unionMinY < 0.10 || unionMaxY > 0.90
        )

        let lowerBand = isGroup ? 0.34 : 0.20
        let upperBand = isGroup ? 0.72 : 0.48

        if !nearEdge && sizeRatio >= lowerBand && sizeRatio <= upperBand {
            return nil
        }

        let desiredZoom: Double
        if nearEdge || sizeRatio > upperBand {
            let targetSpan = isGroup ? 0.54 : 0.34
            let effectiveRatio = max(sizeRatio, nearEdge ? 0.86 : sizeRatio)
            let rawIdeal = currentZoom * (targetSpan / effectiveRatio)
            desiredZoom = currentZoom + (rawIdeal - currentZoom) * 0.60
        } else {
            let targetSpan = isGroup ? 0.46 : 0.29
            let rawIdeal = currentZoom * (targetSpan / max(0.08, sizeRatio))
            desiredZoom = currentZoom + (rawIdeal - currentZoom) * 0.48
        }

        let clamped = min(max(desiredZoom, minZoom), maxZoom)
        let rounded = (clamped * 100.0).rounded() / 100.0
        guard abs(rounded - currentZoom) >= 0.05 else { return nil }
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
        deadzone: Double = 0.06,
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
        // Critically-damped proportional gain with progressive edge acceleration:
        // stays silky near the center while ramping briskly on pitch & pan when the subject nears
        // the narrow vertical or horizontal frame edges so fast up/down movement never outruns the gimbal!
        let effectivePan = abs(panError) <= deadzone ? 0.0 : panError
        let effectiveTilt = abs(tiltError) <= deadzone ? 0.0 : tiltError
        let panEdgeBoost = abs(effectivePan) > 0.16 ? 1.45 : 1.0
        let tiltEdgeBoost = abs(effectiveTilt) > 0.14 ? 1.65 : 1.15
        let rawPan = effectivePan * 82.0 * panEdgeBoost
        let rawTilt = effectiveTilt * 88.0 * tiltEdgeBoost
        let pan = min(max(rawPan, -maxVelocityDegPerSec), maxVelocityDegPerSec)
        let tilt = min(max(rawTilt, -maxVelocityDegPerSec * 0.95), maxVelocityDegPerSec * 0.95)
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

/// Compact 20-bin rotation-invariant HSV + Luma color signature (12 chromatic hue bins + 8 achromatic luma bins).
/// Immune to 90°/180° plushie rotation, deformation, and specular clear-bag reflections while executing in ~1 ms.
public struct SubjectAppearanceSignature: Equatable, Sendable {
    public let bins: [Double]

    public init(bins: [Double]) {
        self.bins = bins
    }

    public static func extract(
        rgbaBytes: UnsafePointer<UInt8>,
        width: Int,
        height: Int,
        bytesPerRow: Int
    ) -> SubjectAppearanceSignature {
        guard width > 0, height > 0 else { return SubjectAppearanceSignature(bins: []) }
        var hist = [Double](repeating: 0, count: 20)
        for y in 0..<height {
            let row = rgbaBytes.advanced(by: y * bytesPerRow)
            for x in 0..<width {
                let offset = x * 4
                let r = Double(row[offset]) / 255.0
                let g = Double(row[offset + 1]) / 255.0
                let b = Double(row[offset + 2]) / 255.0
                let mx = max(r, max(g, b))
                let mn = min(r, min(g, b))
                let delta = mx - mn
                let sat = mx > 0.001 ? (delta / mx) : 0.0
                if sat >= 0.22 && mx >= 0.15 {
                    var hue: Double = 0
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
            }
        }
        let norm = sqrt(hist.reduce(0.0) { $0 + $1 * $1 })
        guard norm > 0 else { return SubjectAppearanceSignature(bins: hist) }
        return SubjectAppearanceSignature(bins: hist.map { $0 / norm })
    }

    /// Cosine similarity (`0...1`, higher = closer visual color match).
    public func similarity(to other: SubjectAppearanceSignature) -> Double {
        guard bins.count == other.bins.count, !bins.isEmpty else { return 0.0 }
        let dot = zip(bins, other.bins).reduce(0.0) { $0 + $1.0 * $1.1 }
        return min(max(dot, 0.0), 1.0)
    }
}

/// Candidate window scored by the Hybrid Neural Foreground + Color/FeaturePrint Re-ID engine.
public struct HybridReIDCandidate: Equatable, Sendable {
    public let box: NormalizedRect
    /// Rotation-invariant HSV+Luma cosine similarity (`0...1`, higher = better).
    public let colorSimilarity: Double
    /// Optional Apple Vision `VNFeaturePrintObservation` (Revision 2) distance (`0...2`, lower = better).
    public let featureDistance: Double?
    /// True when candidate originates from Apple Neural Engine foreground/depth instance segmentation.
    public let isForegroundInstance: Bool

    public init(
        box: NormalizedRect,
        colorSimilarity: Double,
        featureDistance: Double? = nil,
        isForegroundInstance: Bool = true
    ) {
        self.box = box
        self.colorSimilarity = colorSimilarity
        self.featureDistance = featureDistance
        self.isForegroundInstance = isForegroundInstance
    }
}

public extension SubjectTrackerState {
    /// Generates candidate Re-ID windows from Apple Neural Engine foreground/depth instance masks.
    /// Crucial real-world behavior: when a hand holds a plushie or bottle, `VNGenerateForegroundInstanceMaskRequest`
    /// often merges `hand + object` into a single wide/tall blob. Instead of discarding that blob, we slide
    /// `lockedSize`-proportioned sub-windows across the foreground mask so Re-ID cleanly isolates the plushie from the hand!
    static func generateForegroundReIDProposalBoxes(
        foregroundInstances: [NormalizedRect],
        lockedSize: (width: Double, height: Double),
        lastKnownBox: NormalizedRect,
        maxProposals: Int = 14
    ) -> [NormalizedRect] {
        let targetW = min(max(lockedSize.width, 0.06), 0.72)
        let targetH = min(max(lockedSize.height, 0.06), 0.72)
        var proposals: [NormalizedRect] = []

        func appendDeduped(_ rect: NormalizedRect) {
            guard rect.width >= 0.04, rect.height >= 0.04, proposals.count < maxProposals else { return }
            if !proposals.contains(where: { $0.iou(with: rect) >= 0.78 }) {
                proposals.append(rect)
            }
        }

        for inst in foregroundInstances {
            let widerThanLocked = inst.width > targetW * 1.32
            let tallerThanLocked = inst.height > targetH * 1.32

            if !widerThanLocked && !tallerThanLocked {
                // Compact foreground instance (e.g. standalone plushie/bottle) — check plausible scale
                let areaRatio = inst.area / max(0.0005, targetW * targetH)
                if areaRatio >= 0.30 && areaRatio <= 2.80 {
                    appendDeduped(inst)
                }
            } else {
                // Merged foreground blob (e.g. hand holding plushie!): slide lockedSize sub-windows across it!
                let winW = min(inst.width, targetW)
                let winH = min(inst.height, targetH)
                let xSteps = widerThanLocked ? min(5, max(3, Int(ceil(inst.width / max(0.08, winW * 0.45))))) : 1
                let ySteps = tallerThanLocked ? min(4, max(3, Int(ceil(inst.height / max(0.08, winH * 0.45))))) : 1
                let spanX = max(0.0, inst.width - winW)
                let spanY = max(0.0, inst.height - winH)
                for yi in 0..<ySteps {
                    let fracY = ySteps > 1 ? Double(yi) / Double(ySteps - 1) : 0.5
                    let y = inst.y + fracY * spanY
                    for xi in 0..<xSteps {
                        let fracX = xSteps > 1 ? Double(xi) / Double(xSteps - 1) : 0.5
                        let x = inst.x + fracX * spanX
                        appendDeduped(NormalizedRect(x: x, y: y, width: winW, height: winH))
                    }
                }
            }
        }

        // Local motion fallback if foreground mask missed an edge-clipped or flat object
        if proposals.isEmpty {
            let stepX = max(0.08, targetW * 0.55)
            let stepY = max(0.08, targetH * 0.55)
            let offsets: [(Double, Double)] = [
                (0, 0), (-stepX, 0), (stepX, 0), (0, -stepY), (0, stepY)
            ]
            for (dx, dy) in offsets {
                let x = min(max(lastKnownBox.x + dx, 0.0), 1.0 - targetW)
                let y = min(max(lastKnownBox.y + dy, 0.0), 1.0 - targetH)
                appendDeduped(NormalizedRect(x: x, y: y, width: targetW, height: targetH))
            }
        }

        return proposals
    }

    /// Selects the highest-confidence Re-ID rescue match fusing rotation-invariant HSV+Luma color similarity,
    /// Apple Neural Engine `VNFeaturePrintObservation` distance, foreground/depth mask prior, and soft motion proximity.
    static func selectBestHybridReIDMatch(
        candidates: [HybridReIDCandidate],
        lastKnownBox: NormalizedRect,
        baselineBox: NormalizedRect
    ) -> (candidate: HybridReIDCandidate, score: Double)? {
        let baseArea = max(0.0005, baselineBox.area)
        var best: (HybridReIDCandidate, Double)?

        for cand in candidates {
            // Hard color gate: rejects hands, dark keyboards, and mismatched objects even if nearby
            guard cand.colorSimilarity >= 0.48 else { continue }
            let areaRatio = cand.box.area / baseArea
            guard areaRatio >= 0.30 && areaRatio <= 2.80 else { continue }

            let dist = hypot(cand.box.center.x - lastKnownBox.center.x, cand.box.center.y - lastKnownBox.center.y)
            let proximity = max(0.0, 1.0 - dist * 1.15)
            let fgBonus = cand.isForegroundInstance ? 0.07 : 0.0

            let fused: Double
            if let fpDist = cand.featureDistance {
                let fpSim = min(max(1.0 - (fpDist / 1.15), 0.0), 1.0)
                fused = cand.colorSimilarity * 0.58 + fpSim * 0.23 + proximity * 0.12 + fgBonus
            } else {
                fused = cand.colorSimilarity * 0.78 + proximity * 0.15 + fgBonus
            }

            // Require strong visual match (especially stricter if candidate wasn't depth-segmented as foreground)
            let minFused = cand.isForegroundInstance ? 0.52 : 0.62
            guard fused >= minFused else { continue }

            if best == nil || fused > best!.1 {
                best = (cand, min(0.99, fused))
            }
        }
        return best
    }

    /// Removes or down-selects foreground Re-ID proposals that heavily overlap a detected human hand
    /// (`VNDetectHumanHandPoseRequest`), preventing a hand holding or passing in front of a plushie/bottle
    /// from stealing the tracking lock.
    static func filterHandExcludedProposals(
        proposals: [NormalizedRect],
        handBoxes: [NormalizedRect],
        targetWasHand: Bool = false
    ) -> [NormalizedRect] {
        guard !targetWasHand, !handBoxes.isEmpty else { return proposals }
        let filtered = proposals.filter { prop in
            let propArea = max(0.0001, prop.area)
            for hand in handBoxes {
                if prop.iou(with: hand) >= 0.52 {
                    return false
                }
                let interL = max(prop.x, hand.x)
                let interT = max(prop.y, hand.y)
                let interR = min(prop.x + prop.width, hand.x + hand.width)
                let interB = min(prop.y + prop.height, hand.y + hand.height)
                let interArea = max(0.0, interR - interL) * max(0.0, interB - interT)
                if (interArea / propArea) >= 0.62 {
                    return false
                }
            }
            return true
        }
        return filtered.isEmpty ? proposals : filtered
    }
}

/// Decision emitted by `ViTTrackOcclusionGate` after evaluating a single Vision-Transformer frame.
public enum ViTTrackOcclusionVerdict: Equatable, Sendable {
    /// Verified match against the immutable anchor template & appearance gallery.
    case locked(box: NormalizedRect, confidence: Double)
    /// Foreground object passed in front or appearance mismatched: FREEZE last verified box,
    /// brake gimbal velocity, keep immutable template untouched, and widen search window!
    case occluded
}

/// Pure-Swift foreground-occlusion & anti-hijack guardrail for `ViTTrackCoreMLTracker`.
/// Prevents a passing hand, person, or foreground obstacle from hijacking or poisoning the tracking lock,
/// while enabling instant 1-frame (~30 ms) re-lock the moment the occluder clears.
public enum ViTTrackOcclusionGate {
    public static func evaluate(
        rawConfidence: Double,
        hanningConfidence: Double,
        colorSimilarity: Double?,
        rawBox: NormalizedRect,
        lastVerifiedBox: NormalizedRect,
        lockedSize: (width: Double, height: Double),
        isCurrentlyOccluded: Bool
    ) -> ViTTrackOcclusionVerdict {
        // 1. Hard transformer confidence floor (ViTTrack drops sharply on real occlusion: ~0.95 -> ~0.18-0.28)
        let minRaw = isCurrentlyOccluded ? 0.42 : 0.30
        guard rawConfidence >= minRaw else {
            return .occluded
        }
        if !isCurrentlyOccluded && hanningConfidence < 0.24 {
            return .occluded
        }

        // 2. Reject catastrophic scale blowup/collapse (relax lower bound to 0.26 when target is partially clipped
        //    at a screen border, e.g. when the gimbal reaches its physical pitch/tilt stop!)
        let isBorderClipped = rawBox.x < 0.035 || rawBox.y < 0.035
            || (rawBox.x + rawBox.width) > 0.965 || (rawBox.y + rawBox.height) > 0.965
        let minScale = isBorderClipped ? 0.26 : 0.42
        let scaleW = rawBox.width / max(0.03, lockedSize.width)
        let scaleH = rawBox.height / max(0.03, lockedSize.height)
        guard scaleW >= minScale && scaleW <= 2.15 && scaleH >= minScale && scaleH <= 2.15 else {
            return .occluded
        }

        // 3. Appearance anti-hijack gate (blocks passing hand/jacket with low HSV+Luma color similarity!)
        if let colorSim = colorSimilarity {
            if isCurrentlyOccluded {
                // Re-locking after foreground occlusion requires solid visual agreement
                guard colorSim >= 0.48 else { return .occluded }
            } else if rawConfidence < 0.62 {
                // Ambiguous / partial occlusion -> require clear color agreement
                guard colorSim >= 0.50 else { return .occluded }
            } else {
                // High transformer confidence -> light sanity floor (allows shadow/glare without letting a hand hijack)
                guard colorSim >= 0.36 else { return .occluded }
            }
        }

        // 4. Clamp scale smoothly within anti-inflation bounds & apply light EMA damping on position
        let clamped = SubjectTrackerState.clampTrackedTemplateBox(raw: rawBox, lockedSize: lockedSize).box
        let alpha = isCurrentlyOccluded ? 0.72 : (rawConfidence >= 0.72 ? 0.65 : 0.45)
        let smoothedX = lastVerifiedBox.x + (clamped.x - lastVerifiedBox.x) * alpha
        let smoothedY = lastVerifiedBox.y + (clamped.y - lastVerifiedBox.y) * alpha
        let smoothedW = lastVerifiedBox.width + (clamped.width - lastVerifiedBox.width) * 0.35
        let smoothedH = lastVerifiedBox.height + (clamped.height - lastVerifiedBox.height) * 0.35
        let finalBox = NormalizedRect(x: smoothedX, y: smoothedY, width: smoothedW, height: smoothedH)
        let effectiveConf = min(0.99, max(rawConfidence, (colorSimilarity ?? rawConfidence) * 0.85))
        return .locked(box: finalBox, confidence: effectiveConf)
    }
}

/// Decision emitted by `CinematicTrackingGate` for Apple's first-party `Cinematic.CNObjectTracker`
/// primary tracking loop + immutable Frame-1 `ViTTrack` re-acquisition wake-up.
public enum CinematicPrimaryVerdict: Equatable, Sendable {
    /// Apple `CNObjectTracker` returned a healthy, appearance-consistent object box.
    case locked(box: NormalizedRect, confidence: Double, nextLowColorStreak: Int)
    /// `CNObjectTracker` cleanly reported target exit/occlusion (`nil`, NaN, or low confidence).
    case dropped
    /// `CNObjectTracker` drifted onto a visually unrelated background (e.g. solid yellow shirt)
    /// -> reset track, brake DockKit immediately, and hand over to immutable Frame-1 `ViTTrack` re-acquire.
    case hijacked
}

/// Decision emitted by the periodic 0.7ms immutable Frame-1 `ViTTrack` structural audit
/// while Apple's `CNObjectTracker` is actively tracking.
public enum CinematicStructuralAuditVerdict: Equatable, Sendable {
    /// `ViTTrack` confirms `CNObjectTracker`'s box still contains the original Frame-1 target.
    case confirmed
    /// `CNObjectTracker` slipped onto adjacent background while `ViTTrack` clearly sees the real target
    /// nearby -> self-heal immediately by restarting `CNObjectTracker` on `correctedBox`!
    case selfHeal(correctedBox: NormalizedRect, confidence: Double)
    /// Single ambiguous audit miss (e.g. brief motion blur) -> increment fail streak, hold for 1 more audit.
    case uncertain(nextFailStreak: Int)
    /// Confirmed background hijack (2 consecutive failed structural audits) -> brake gimbal & enter re-acquire!
    case hijacked
}

/// Decision emitted by temporal re-acquire confirmation so single-frame background glitches cannot wake `CNObjectTracker`.
public enum CinematicReacquireDecision: Equatable, Sendable {
    /// Ready to wake `CNObjectTracker` immediately.
    case wake(box: NormalizedRect, confidence: Double)
    /// First borderline match observed — wait 1 frame (~40ms) to confirm spatial consistency before waking.
    case pendingConfirmation(box: NormalizedRect)
    /// Rejected (background clutter).
    case reject
}

/// Pure-Swift validation, structural anti-hijack audit, & wake-up thresholds for the Apple Cinematic
/// `CNObjectTracker` + immutable Frame-1 `ViTTrack` hybrid engine.
public enum CinematicTrackingGate {
    /// Evaluates one `CNObjectTracker.continueTracking` output with a 0.05ms Frame-1 color anti-hijack guard.
    public static func evaluatePrimary(
        predictedBox: NormalizedRect?,
        confidence: Double?,
        colorSimilarity: Double?,
        previousLowColorStreak: Int,
        initialArea: Double,
        initialWidth: Double? = nil,
        initialHeight: Double? = nil
    ) -> CinematicPrimaryVerdict {
        guard let box = predictedBox,
              let conf = confidence,
              conf.isFinite,
              conf >= 0.25,
              box.width.isFinite, box.height.isFinite,
              box.width >= 0.012, box.height >= 0.012,
              box.width <= 0.96, box.height <= 0.96 else {
            return .dropped
        }

        var nextStreak = previousLowColorStreak
        if let csim = colorSimilarity {
            if csim < 0.48 {
                nextStreak += 1
            } else {
                nextStreak = 0
            }
            // Reject background hijack after 3 consecutive mismatched frames OR sudden single-axis/area blowup
            // (prevents a tight plushie box from expanding vertically onto a laptop screen or wall behind it!)
            let areaRatio = box.area / max(0.0005, initialArea)
            let widthRatio = initialWidth.map { box.width / max(0.03, $0) } ?? 1.0
            let heightRatio = initialHeight.map { box.height / max(0.03, $0) } ?? 1.0
            let isBlowup = (areaRatio > 2.8 || widthRatio > 1.9 || heightRatio > 1.9) && csim < 0.80
            if nextStreak >= 3 || isBlowup || (areaRatio > 4.0 && csim < 0.56) {
                return .hijacked
            }
        } else {
            nextStreak = 0
        }

        let clampedBox = NormalizedRect(
            x: min(max(box.x, 0.0), 1.0 - box.width),
            y: min(max(box.y, 0.0), 1.0 - box.height),
            width: box.width,
            height: box.height
        )
        return .locked(box: clampedBox, confidence: min(1.0, conf), nextLowColorStreak: nextStreak)
    }

    /// Periodic 0.7ms structural audit comparing `CNObjectTracker`'s active box against the immutable Frame-1 `ViTTrack` anchor.
    /// Prevents `CNObjectTracker` from drifting onto light/neutral backgrounds (walls, shirts, curtains, cups) that share
    /// brightness histograms with the subject, and self-heals immediately if the true target is right next to the drifted box.
    public static func evaluateStructuralAudit(
        cnBox: NormalizedRect,
        vitBox: NormalizedRect,
        vitConfidence: Double,
        vitColorSimilarity: Double?,
        previousFailStreak: Int
    ) -> CinematicStructuralAuditVerdict {
        let overlap = cnBox.iou(with: vitBox)
        let centerDist = hypot(cnBox.center.x - vitBox.center.x, cnBox.center.y - vitBox.center.y)
        let spatiallyAligned = overlap >= 0.22 || centerDist <= max(cnBox.width, cnBox.height) * 0.55

        // 1. Healthy agreement: ViT confirms the Frame-1 subject is right inside CN's box
        if vitConfidence >= 0.38 && spatiallyAligned {
            return .confirmed
        }

        // 2. Self-healing anti-drift: CN slipped onto adjacent background, while ViT clearly locks the real Frame-1 target nearby!
        if !spatiallyAligned && vitConfidence >= 0.56 && (vitColorSimilarity ?? 0.75) >= 0.66 {
            let clamped = NormalizedRect(
                x: min(max(vitBox.x, 0.0), 1.0 - vitBox.width),
                y: min(max(vitBox.y, 0.0), 1.0 - vitBox.height),
                width: vitBox.width,
                height: vitBox.height
            )
            return .selfHeal(correctedBox: clamped, confidence: vitConfidence)
        }

        // 3. Structural mismatch (CN is on empty wall/shirt/background) -> 2 consecutive failed audits = confirmed hijack!
        let nextFail = previousFailStreak + 1
        if nextFail >= 2 || vitConfidence < 0.24 {
            return .hijacked
        }
        return .uncertain(nextFailStreak: nextFail)
    }

    /// Determines whether an immutable Frame-1 `ViTTrack` candidate passes baseline quality to wake `CNObjectTracker`.
    public static func shouldAcceptReacquire(
        vitConfidence: Double,
        colorSimilarity: Double?
    ) -> Bool {
        guard vitConfidence.isFinite else { return false }
        guard let csim = colorSimilarity else {
            return vitConfidence >= 0.64
        }
        // Either strong transformer match + solid color agreement,
        // or moderate transformer match (e.g. object pulled far away) + very strong color match
        return (vitConfidence >= 0.54 && csim >= 0.66) || (vitConfidence >= 0.45 && csim >= 0.78)
    }

    /// Applies 2-frame temporal confirmation for borderline re-acquire candidates so single-frame background
    /// noise can NEVER falsely wake `CNObjectTracker`, while high-confidence re-entries wake in 1 frame (~35 ms).
    public static func evaluateReacquireConfirmation(
        candidateBox: NormalizedRect,
        vitConfidence: Double,
        colorSimilarity: Double?,
        previousPendingBox: NormalizedRect?
    ) -> CinematicReacquireDecision {
        guard shouldAcceptReacquire(vitConfidence: vitConfidence, colorSimilarity: colorSimilarity) else {
            return .reject
        }
        // High-confidence re-entry -> instant 1-frame wake!
        if vitConfidence >= 0.64 && (colorSimilarity ?? 0.75) >= 0.72 {
            return .wake(box: candidateBox, confidence: vitConfidence)
        }
        // Borderline / distant re-entry -> require 2 spatially consistent consecutive frames (~40ms)
        if let prev = previousPendingBox {
            let dist = hypot(candidateBox.center.x - prev.center.x, candidateBox.center.y - prev.center.y)
            if candidateBox.iou(with: prev) >= 0.20 || dist <= 0.14 {
                return .wake(box: candidateBox, confidence: vitConfidence)
            }
        }
        return .pendingConfirmation(box: candidateBox)
    }

    /// Strictly validates whether `CNObjectTracker.findObject` snapped onto the same target as `ViTTrack`
    /// (prevents `findObject` from expanding a clean re-acquired target box onto a larger background chair/shirt/wall!).
    public static func shouldUseFindObjectSnap(
        snapBox: NormalizedRect,
        snapConfidence: Double,
        snapColorSimilarity: Double?,
        vitCandidateBox: NormalizedRect
    ) -> Bool {
        guard snapConfidence.isFinite, snapConfidence >= 0.48 else { return false }
        let overlap = snapBox.iou(with: vitCandidateBox)
        let areaRatio = snapBox.area / max(0.0005, vitCandidateBox.area)
        guard overlap >= 0.35, areaRatio >= 0.45, areaRatio <= 2.0 else { return false }
        if let sim = snapColorSimilarity {
            return sim >= 0.66
        }
        return true
    }

    /// Evaluates physical depth continuity between the target's smoothed `priorDisparity` (`1 / meters`,
    /// higher = closer) and the current box's measured stereo disparity (`CNDetection.disparity` or median).
    /// Returns `true` if a sudden foreground -> distant-background depth cliff occurred (e.g. handheld plushie
    /// slipped onto a distant wall or draped yellow shirt) while visual color confidence is soft.
    public static func isSuddenBackgroundDepthCliff(
        priorDisparity: Double?,
        currentDisparity: Double?,
        colorSimilarity: Double?
    ) -> Bool {
        guard let prior = priorDisparity, let cur = currentDisparity,
              prior.isFinite, cur.isFinite,
              prior >= 1.05, cur >= 0.05 else {
            return false
        }
        // Only flag a sharp sudden drop to less than 48% of prior disparity (e.g. 2.2 -> 0.6 = 0.45m -> 1.7m in 1 frame)
        // combined with softened appearance similarity, so gradual Z-depth retreat never false-triggers!
        let ratio = cur / prior
        if ratio <= 0.42 && (colorSimilarity ?? 0.65) < 0.78 {
            return true
        }
        if ratio <= 0.52 && (colorSimilarity ?? 0.65) < 0.62 {
            return true
        }
        return false
    }
}

/// Pure-Swift Apple Cinematic-style transient occlusion AF freeze policy:
/// When a passing hand/foreground object briefly occludes the tracked subject, freezes the hardware lens
/// at its current sharp focus distance for up to `maxFreezeSeconds` (`1.25s`) so AF never hunts to the
/// background wall, then immediately restores continuous AF on re-lock or timeout (never touching manual AF lock).
public enum OcclusionFocusFreezePolicy {
    public static let maxFreezeSeconds: TimeInterval = 1.25

    public static func shouldEngageFreeze(
        isTrackingPinned: Bool,
        isUserFocusLocked: Bool,
        isUserAEAFLocked: Bool,
        isAlreadyFrozen: Bool
    ) -> Bool {
        guard isTrackingPinned, !isUserFocusLocked, !isUserAEAFLocked, !isAlreadyFrozen else {
            return false
        }
        return true
    }

    public static func shouldReleaseFreeze(
        isCurrentlyFrozen: Bool,
        isUserFocusLocked: Bool,
        isUserAEAFLocked: Bool,
        elapsedSeconds: TimeInterval,
        didReacquireTarget: Bool,
        didStopTracking: Bool
    ) -> Bool {
        guard isCurrentlyFrozen else { return false }
        if isUserFocusLocked || isUserAEAFLocked { return false }
        return didReacquireTarget || didStopTracking || elapsedSeconds >= maxFreezeSeconds
    }
}

/// Ultra-fast (< 0.5 ms in `-O`) real stereo disparity estimator from synchronized Left (Wide) + Right (Ultra-Wide)
/// downscaled luma grids (`64×36`). Produces metric-scaled disparity values (`higher = closer`, ~`0.3...3.2`,
/// compatible with Apple's `kCVPixelFormatType_DisparityFloat16` & `CNObjectTracker` / `CNDetection.disparity`).
public enum StereoDisparityEstimator {
    /// Computes a dense, spatially smoothed stereo disparity map (`Float` per pixel, `0.30` = far background,
    /// up to `3.20` = close foreground) along either the horizontal (`isVerticalBaseline == false`, landscape)
    /// or vertical (`isVerticalBaseline == true`, portrait) epipolar axis using 3×3 SAD block matching with
    /// texture-gradient gating so flat walls never generate noisy false disparity.
    public static func computeDisparityMap(
        leftLuma: [UInt8],
        rightLuma: [UInt8],
        width: Int,
        height: Int,
        isVerticalBaseline: Bool = false,
        maxDisparityPixels: Int = 10
    ) -> [Float] {
        let count = width * height
        guard count > 0, leftLuma.count >= count, rightLuma.count >= count,
              width >= 8, height >= 8, maxDisparityPixels >= 1 else {
            return [Float](repeating: 1.0, count: max(0, count))
        }

        let bgDisparity: Float = 0.35
        let maxDisp = min(maxDisparityPixels, (isVerticalBaseline ? height : width) / 4)
        var raw = [Float](repeating: bgDisparity, count: count)

        for y in 1..<(height - 1) {
            let row = y * width
            for x in 1..<(width - 1) {
                // Fast texture-gradient check on the 3×3 left patch (skip flat uniform walls!)
                let gx = abs(Int(leftLuma[row + x + 1]) - Int(leftLuma[row + x - 1]))
                let gy = abs(Int(leftLuma[(y + 1) * width + x]) - Int(leftLuma[(y - 1) * width + x]))
                let grad = gx + gy
                guard grad >= 14 else {
                    raw[row + x] = bgDisparity
                    continue
                }

                // Search signed shifts [-maxDisp ... +maxDisp] along epipolar axis so both landscape-left/right,
                // portrait, and FakeCamera negative parallax work cleanly with zero sign ambiguity!
                var bestSAD = Int.max
                var secondBestSAD = Int.max
                var bestAbsShift = 0

                for shift in (-maxDisp)...maxDisp {
                    let rx = isVerticalBaseline ? x : (x + shift)
                    let ry = isVerticalBaseline ? (y + shift) : y
                    guard rx >= 1 && rx < (width - 1) && ry >= 1 && ry < (height - 1) else { continue }

                    var sad = 0
                    for dy in -1...1 {
                        let lOff = (y + dy) * width + x
                        let rOff = (ry + dy) * width + rx
                        sad += abs(Int(leftLuma[lOff - 1]) - Int(rightLuma[rOff - 1]))
                        sad += abs(Int(leftLuma[lOff]) - Int(rightLuma[rOff]))
                        sad += abs(Int(leftLuma[lOff + 1]) - Int(rightLuma[rOff + 1]))
                    }
                    if sad < bestSAD {
                        secondBestSAD = bestSAD
                        bestSAD = sad
                        bestAbsShift = abs(shift)
                    } else if sad < secondBestSAD {
                        secondBestSAD = sad
                    }
                }

                // Uniqueness & match-quality gate (rejects ambiguous repetitive patterns)
                if bestSAD <= 210 && (bestAbsShift == 0 || secondBestSAD >= bestSAD + 6) {
                    let normDisp = Float(bestAbsShift) / Float(max(1, maxDisp))
                    raw[row + x] = bgDisparity + normDisp * 2.85
                }
            }
        }

        // Light 3×3 box smooth to remove isolated pixel spikes while preserving foreground silhouette edges
        var smoothed = raw
        for y in 1..<(height - 1) {
            let row = y * width
            for x in 1..<(width - 1) {
                var sum: Float = 0
                for dy in -1...1 {
                    let o = (y + dy) * width + x
                    sum += raw[o - 1] + raw[o] + raw[o + 1]
                }
                smoothed[row + x] = sum / 9.0
            }
        }
        return smoothed
    }

    /// Computes the robust median disparity inside a normalized bounding box (`0...1` top-left origin).
    public static func medianDisparity(
        in box: NormalizedRect,
        disparityMap: [Float],
        width: Int,
        height: Int
    ) -> Double? {
        guard width >= 4, height >= 4, disparityMap.count >= width * height else { return nil }
        let x0 = max(0, min(width - 1, Int(((box.x + box.width * 0.15) * Double(width)).rounded(.down))))
        let y0 = max(0, min(height - 1, Int(((box.y + box.height * 0.15) * Double(height)).rounded(.down))))
        let x1 = max(x0 + 1, min(width, Int(((box.x + box.width * 0.85) * Double(width)).rounded(.up))))
        let y1 = max(y0 + 1, min(height, Int(((box.y + box.height * 0.85) * Double(height)).rounded(.up))))

        var samples: [Float] = []
        samples.reserveCapacity((x1 - x0) * (y1 - y0))
        for y in y0..<y1 {
            let row = y * width
            for x in x0..<x1 {
                let v = disparityMap[row + x]
                if v.isFinite { samples.append(v) }
            }
        }
        guard !samples.isEmpty else { return nil }
        samples.sort()
        // Use 65th percentile (foreground-biased median) so a plushie's foreground pixels dominate small edge bleed
        let idx = min(samples.count - 1, Int(Double(samples.count) * 0.65))
        return Double(samples[idx])
    }
}
