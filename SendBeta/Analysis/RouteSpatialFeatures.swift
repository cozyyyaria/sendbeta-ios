import Foundation
import CoreGraphics

/// Reference-point calibration on a wall photo (e.g., two adjacent T-nuts spaced 20 cm / 8 in apart)
/// so hold distances and reach spans are normalized across different camera distances.
struct WallScaleReference: Equatable, Codable, Sendable {
    var pointA: NormPoint
    var pointB: NormPoint
    /// Known real-world distance between `pointA` and `pointB` in centimeters (standard T-nut grid ≈ 20 cm).
    var knownDistanceCm: Double

    /// Standard bouldering gym T-nut spacing options (cm).
    static let standardTNutCm: Double = 20.0
    static let presetsCm: [Double] = [15.0, 20.0, 25.0, 40.0]

    var normalizedSpan: Double {
        hypot(pointB.x - pointA.x, pointB.y - pointA.y)
    }

    /// Centimeters per 1.0 normalized photo unit (nil if the two points are too close).
    var cmPerNormUnit: Double? {
        guard normalizedSpan > 0.005, knownDistanceCm > 0 else { return nil }
        return knownDistanceCm / normalizedSpan
    }

    func distanceCm(from a: NormPoint, to b: NormPoint) -> Double? {
        guard let scale = cmPerNormUnit else { return nil }
        return hypot(b.x - a.x, b.y - a.y) * scale
    }
}

/// Direction of a step-to-step movement between two holds.
enum MoveDirection: String, Codable, Equatable, Sendable {
    case straightUp = "Up"
    case upLeft = "Up-Left"
    case upRight = "Up-Right"
    case traverseLeft = "Left"
    case traverseRight = "Right"
    case downStep = "Down-Step"
    case match = "Match"

    static func classify(dx: Double, dy: Double) -> MoveDirection {
        // Screen coordinates: +x is right, -y is up
        let dist = hypot(dx, dy)
        guard dist > 0.01 else { return .match }
        let angleDeg = atan2(-dy, dx) * 180.0 / .pi // 90° = straight up, 0° = right, 180° = left
        switch angleDeg {
        case 70...110: return .straightUp
        case 25..<70: return .upRight
        case 110.0001...155: return .upLeft
        case -25..<25: return .traverseRight
        case 155.0001...180, -180 ..< -155: return .traverseLeft
        default: return .downStep
        }
    }
}

/// One step-to-step transition computed from hold spatial coordinates.
struct HoldTransition: Identifiable, Equatable, Sendable {
    let fromHoldId: String
    let toHoldId: String
    let normalizedDistance: Double
    let distanceCm: Double?
    let direction: MoveDirection
    let isDynamicReach: Bool

    var id: String { "\(fromHoldId)->\(toHoldId)" }
}

/// Spatial summary of a candidate route (inspired by bouldering route classification features:
/// hold positions, pairwise step distances, movement directions, and reference-scaled reach).
struct RouteSpatialSummary: Equatable, Sendable {
    let orderedHolds: [ScannedHold]
    let transitions: [HoldTransition]
    let averageMoveNorm: Double
    let maxMoveNorm: Double
    let averageMoveCm: Double?
    let maxMoveCm: Double?
    let heightSpanNorm: Double
    let lateralSpreadNorm: Double
    let estimatedGrade: String
}

enum RouteSpatialAnalyzer {

    /// Orders active holds from bottom (start) to top using a greedy upward-progression path,
    /// then extracts step-to-step distances, movement directions, and an estimated V-grade.
    static func analyze(holds: [ScannedHold], cmPerNormUnit: Double? = nil) -> RouteSpatialSummary {
        let active = holds.filter(\.inActiveRoute)
        guard !active.isEmpty else {
            return RouteSpatialSummary(
                orderedHolds: [],
                transitions: [],
                averageMoveNorm: 0,
                maxMoveNorm: 0,
                averageMoveCm: nil,
                maxMoveCm: nil,
                heightSpanNorm: 0,
                lateralSpreadNorm: 0,
                estimatedGrade: "V1"
            )
        }

        // Start from lowest explicit start candidate, or lowest hold on the wall (largest y)
        var remaining = active
        let startIndex: Int = {
            if let explicit = remaining.enumerated()
                .filter({ $0.element.isStartCandidate })
                .max(by: { $0.element.y < $1.element.y })?.offset {
                return explicit
            }
            return remaining.enumerated().max(by: { $0.element.y < $1.element.y })?.offset ?? 0
        }()

        var ordered: [ScannedHold] = [remaining.remove(at: startIndex)]
        while !remaining.isEmpty {
            let current = ordered.last!
            // Prefer holds that move upward (smaller y) and are close by; penalize stepping downward
            let nextIdx = remaining.enumerated().min { lhs, rhs in
                scoreNext(from: current, to: lhs.element) < scoreNext(from: current, to: rhs.element)
            }?.offset ?? 0
            ordered.append(remaining.remove(at: nextIdx))
        }

        var transitions: [HoldTransition] = []
        for i in 1..<ordered.count {
            let a = ordered[i - 1], b = ordered[i]
            let dx = b.x - a.x
            let dy = b.y - a.y
            let dist = hypot(dx, dy)
            let cm = cmPerNormUnit.map { dist * $0 }
            let isDynamic = cm.map { $0 >= 85.0 } ?? (dist >= 0.24)
            transitions.append(HoldTransition(
                fromHoldId: a.id,
                toHoldId: b.id,
                normalizedDistance: dist,
                distanceCm: cm,
                direction: MoveDirection.classify(dx: dx, dy: dy),
                isDynamicReach: isDynamic
            ))
        }

        let dists = transitions.map(\.normalizedDistance)
        let avgNorm = dists.isEmpty ? 0 : dists.reduce(0, +) / Double(dists.count)
        let maxNorm = dists.max() ?? 0
        let avgCm = cmPerNormUnit.map { avgNorm * $0 }
        let maxCm = cmPerNormUnit.map { maxNorm * $0 }

        let ys = ordered.map(\.y)
        let xs = ordered.map(\.x)
        let heightSpan = (ys.max() ?? 0) - (ys.min() ?? 0)
        let lateralSpread = (xs.max() ?? 0) - (xs.min() ?? 0)

        let grade = estimateGrade(
            holdCount: ordered.count,
            maxMoveNorm: maxNorm,
            maxMoveCm: maxCm,
            dynamicCount: transitions.filter(\.isDynamicReach).count,
            averageHoldSize: ordered.map { ($0.w + $0.h) / 2 }.reduce(0, +) / Double(ordered.count)
        )

        return RouteSpatialSummary(
            orderedHolds: ordered,
            transitions: transitions,
            averageMoveNorm: avgNorm,
            maxMoveNorm: maxNorm,
            averageMoveCm: avgCm,
            maxMoveCm: maxCm,
            heightSpanNorm: heightSpan,
            lateralSpreadNorm: lateralSpread,
            estimatedGrade: grade
        )
    }

    /// Generates an initial ordered hand sequence (`LH`/`RH`) from spatial ordering,
    /// annotating each step with its movement direction and calibrated reach in cm (if available).
    static func suggestedSteps(from summary: RouteSpatialSummary) -> [BetaStep] {
        guard !summary.orderedHolds.isEmpty else { return [] }
        let transByTarget = Dictionary(uniqueKeysWithValues: summary.transitions.map { ($0.toHoldId, $0) })

        var steps: [BetaStep] = []
        var prevLimb: LimbCode = .rh

        for (idx, hold) in summary.orderedHolds.enumerated() {
            let transition = transByTarget[hold.id]
            let limb: LimbCode
            if idx == 0 {
                limb = hold.x <= 0.5 ? .lh : .rh
            } else if let t = transition {
                switch t.direction {
                case .upLeft, .traverseLeft:
                    limb = prevLimb == .lh ? .rh : .lh
                case .upRight, .traverseRight:
                    limb = prevLimb == .rh ? .lh : .rh
                default:
                    limb = prevLimb == .lh ? .rh : .lh
                }
            } else {
                limb = prevLimb == .lh ? .rh : .lh
            }
            prevLimb = limb

            let grip = GripType.allCases.first { $0.rawValue.caseInsensitiveCompare(hold.holdType) == .orderedSame } ?? .crimp
            let dirNote: String? = transition.map { t in
                var parts = [t.direction.rawValue]
                if let cm = t.distanceCm { parts.append("\(Int(cm.rounded())) cm") }
                if t.isDynamicReach { parts.append("big reach") }
                return parts.joined(separator: " · ")
            }

            steps.append(BetaStep(
                stepNumber: idx + 1,
                holdId: hold.id,
                limb: limb,
                gripType: grip,
                note: dirNote,
                closeUpFileName: nil,
                linkedVideoTimeMs: nil,
                moveDirection: transition?.direction.rawValue,
                reachCm: transition?.distanceCm
            ))
        }
        return steps
    }

    private static func scoreNext(from a: ScannedHold, to b: ScannedHold) -> Double {
        let dx = b.x - a.x
        let dy = b.y - a.y // negative means moving upward
        let dist = hypot(dx, dy)
        let downwardPenalty = dy > 0.03 ? (dy * 3.0) : 0
        return dist + downwardPenalty
    }

    private static func estimateGrade(
        holdCount: Int,
        maxMoveNorm: Double,
        maxMoveCm: Double?,
        dynamicCount: Int,
        averageHoldSize: Double
    ) -> String {
        var score = 1.0
        if let maxCm = maxMoveCm {
            if maxCm > 95 { score += 2.5 }
            else if maxCm > 75 { score += 1.5 }
            else if maxCm > 55 { score += 0.7 }
        } else {
            if maxMoveNorm > 0.28 { score += 2.0 }
            else if maxMoveNorm > 0.20 { score += 1.0 }
        }
        if averageHoldSize < 0.045 { score += 1.5 }
        else if averageHoldSize < 0.065 { score += 0.7 }
        score += Double(min(dynamicCount, 3)) * 0.5
        if holdCount <= 5 && holdCount >= 2 { score += 0.5 }
        let v = min(max(Int(score.rounded()), 0), 10)
        return "V\(v)"
    }
}
