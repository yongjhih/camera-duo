import Foundation

/// Subject categories supported by Spatially's Apple Vision + DockKit Auto-Follow tracker.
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
    /// into Spatially's four high-signal DockKit tracking categories.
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

/// A single recognized subject ready for viewfinder overlay and DockKit gimbal tracking.
public struct DetectedSubject: Equatable, Codable, Sendable, Identifiable {
    public let id: String
    public let category: TrackableSubjectCategory
    public let boundingBox: NormalizedRect
    public let confidence: Double
    public let label: String

    public init(
        id: String,
        category: TrackableSubjectCategory,
        boundingBox: NormalizedRect,
        confidence: Double,
        label: String
    ) {
        self.id = id
        self.category = category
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
    public var isEnabled: Bool = false
    public var enabledCategories: Set<TrackableSubjectCategory> = Set(TrackableSubjectCategory.allCases)
    public var autoFollowDockKit: Bool = true
    public var detectedSubjects: [DetectedSubject] = []
    public var activeTarget: DetectedSubject?
    public var lastFollowCommand: GimbalFollowCommand?

    public init(
        isEnabled: Bool = false,
        enabledCategories: Set<TrackableSubjectCategory> = Set(TrackableSubjectCategory.allCases),
        autoFollowDockKit: Bool = true,
        detectedSubjects: [DetectedSubject] = [],
        activeTarget: DetectedSubject? = nil,
        lastFollowCommand: GimbalFollowCommand? = nil
    ) {
        self.isEnabled = isEnabled
        self.enabledCategories = enabledCategories
        self.autoFollowDockKit = autoFollowDockKit
        self.detectedSubjects = detectedSubjects
        self.activeTarget = activeTarget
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
            lastFollowCommand = nil
        }
    }

    /// Updates detections from Vision or FakeCamera, maintaining sticky lock on the active subject
    /// and computing a smooth stereo-safe DockKit gimbal follow command.
    @discardableResult
    public mutating func ingest(
        detections: [DetectedSubject],
        framingTarget: NormalizedPoint = .center,
        maxStereoSafeVelocityDegPerSec: Double = 32.0
    ) -> GimbalFollowCommand? {
        guard isEnabled else {
            detectedSubjects = []
            activeTarget = nil
            lastFollowCommand = nil
            return nil
        }

        let filtered = detections
            .filter { enabledCategories.contains($0.category) && $0.confidence >= 0.35 }
            .sorted { lhs, rhs in
                if lhs.confidence != rhs.confidence {
                    return lhs.confidence > rhs.confidence
                }
                return lhs.boundingBox.area > rhs.boundingBox.area
            }
        detectedSubjects = filtered

        guard !filtered.isEmpty else {
            activeTarget = nil
            lastFollowCommand = nil
            return nil
        }

        // Sticky lock: prefer the detection best matching the previous active target (IoU + proximity)
        if let previous = activeTarget {
            let bestSticky = filtered.max { a, b in
                scoreStickyMatch(candidate: a, previous: previous) < scoreStickyMatch(candidate: b, previous: previous)
            }
            if let bestSticky, scoreStickyMatch(candidate: bestSticky, previous: previous) >= 0.25 {
                activeTarget = bestSticky
            } else {
                activeTarget = pickPrimaryTarget(from: filtered, near: framingTarget)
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
            maxVelocityDegPerSec: maxStereoSafeVelocityDegPerSec
        )
        lastFollowCommand = cmd
        return cmd
    }

    /// Locks onto whichever currently detected subject is closest to a user tap on the viewfinder.
    @discardableResult
    public mutating func lockTarget(near point: NormalizedPoint) -> DetectedSubject? {
        guard !detectedSubjects.isEmpty else { return nil }
        if let direct = detectedSubjects.first(where: { $0.boundingBox.contains(point) }) {
            activeTarget = direct
            return direct
        }
        let nearest = detectedSubjects.min { a, b in
            hypot(a.center.x - point.x, a.center.y - point.y) < hypot(b.center.x - point.x, b.center.y - point.y)
        }
        if let nearest, hypot(nearest.center.x - point.x, nearest.center.y - point.y) <= 0.22 {
            activeTarget = nearest
            return nearest
        }
        return nil
    }

    public static func computeFollowCommand(
        subjectCenter: NormalizedPoint,
        framingTarget: NormalizedPoint = .center,
        deadzone: Double = 0.045,
        maxVelocityDegPerSec: Double = 32.0
    ) -> GimbalFollowCommand {
        let dx = subjectCenter.x - framingTarget.x
        let dy = subjectCenter.y - framingTarget.y
        let isCentered = abs(dx) <= deadzone && abs(dy) <= deadzone
        if isCentered {
            return GimbalFollowCommand(
                targetPoint: subjectCenter,
                panVelocityDegPerSec: 0,
                tiltVelocityDegPerSec: 0,
                isCentered: true
            )
        }
        // Proportional gain clamped strictly to stereo-safe gimbal angular velocity (prevents Vision Pro nausea)
        let rawPan = dx * 85.0
        let rawTilt = -dy * 65.0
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
        let sameCategoryBonus = candidate.category == previous.category ? 0.35 : 0.0
        return iou * 0.55 + proximity * 0.45 + sameCategoryBonus
    }

    private func pickPrimaryTarget(from list: [DetectedSubject], near target: NormalizedPoint) -> DetectedSubject? {
        list.max { a, b in
            let scoreA = a.confidence * 0.6 + max(0.0, 1.0 - hypot(a.center.x - target.x, a.center.y - target.y)) * 0.4
            let scoreB = b.confidence * 0.6 + max(0.0, 1.0 - hypot(b.center.x - target.x, b.center.y - target.y)) * 0.4
            return scoreA < scoreB
        }
    }
}
