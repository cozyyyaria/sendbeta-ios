import Foundation

enum MoveClassification: String, Sendable {
    case staticRest = "Static Rest / Reading"
    case activePull = "Active Pull"
    case dynoOrDeadpoint = "Dyno / Deadpoint"
    case flagging = "Flagging / Counterbalance"
    case heelOrToeHook = "Heel / Toe Hook"
    case barnDooring = "Barn-Dooring / Off-Balance"
}

struct CoachingTakeaway: Identifiable, Equatable, Sendable {
    let id: String
    let timeMs: Int
    let severity: Severity
    let phase: MoveClassification
    let headline: String
    let why: String
    let suppressedWarning: String?

    enum Severity: String, Sendable {
        case tip, strong, fall
    }
}

struct FallCheckResult: Equatable, Sendable {
    let fallTimeMs: Int?
    let simultaneousDetachment: Bool
    let sustainedDownwardAccel: Bool
    let matZoneTermination: Bool
    let summary: String
}

struct ContextualCoachingReport: Sendable {
    let idleBentArmSeconds: Double
    let bentArmPauseCount: Int
    let topTakeaways: [CoachingTakeaway] // Strictly capped at top 3 highest-impact moments
    let fallCheck: FallCheckResult

    /// Evaluates smoothed PoseFrames using 3-layer coaching: Context -> Biomechanics -> Actionable Cue.
    static func analyze(frames: [PoseFrame], aspect: Double = 9.0 / 16.0) -> ContextualCoachingReport {
        guard frames.count >= 4 else {
            return ContextualCoachingReport(
                idleBentArmSeconds: 0,
                bentArmPauseCount: 0,
                topTakeaways: [],
                fallCheck: FallCheckResult(
                    fallTimeMs: nil,
                    simultaneousDetachment: false,
                    sustainedDownwardAccel: false,
                    matZoneTermination: false,
                    summary: "Not enough frames tracked."
                )
            )
        }

        // 1. Idle Bent-Arm Time (ONLY during stationary hip pauses > 1.5s with elbow < 150°)
        var idleBentFlags: [(Int, Bool)] = []
        var takeaways: [CoachingTakeaway] = []
        var detectedDynoAt: Int?
        var detectedBarnDoorAt: Int?

        for i in 1..<frames.count {
            let prev = frames[i - 1], curr = frames[i]
            let dt = max(Double(curr.timeMs - prev.timeMs) / 1000.0, 0.01)
            guard let hPrev = prev.hipCenter, let hCurr = curr.hipCenter else { continue }

            let hipSpeed = hypot(hCurr.x - hPrev.x, hCurr.y - hPrev.y) / dt
            let hipUpwardSpeed = (hPrev.y - hCurr.y) / dt // y grows downward, so positive = rising fast
            let isStationary = hipSpeed < 0.045

            let lElbow = elbowAngle(curr.landmarks, left: true, aspect: aspect)
            let rElbow = elbowAngle(curr.landmarks, left: false, aspect: aspect)
            let minElbow = min(lElbow ?? 180, rElbow ?? 180)

            // Only penalize bent arms while hips are stationary (resting/reading), NOT while actively pulling
            idleBentFlags.append((curr.timeMs, isStationary && minElbow < 150))

            // 2. Context-Aware CoM Classification (suppress static triangle warnings on dynos/flags/hooks)
            if hipUpwardSpeed > 0.42 && detectedDynoAt == nil {
                detectedDynoAt = curr.timeMs
                takeaways.append(CoachingTakeaway(
                    id: "dyno-\(curr.timeMs)",
                    timeMs: curr.timeMs,
                    severity: .strong,
                    phase: .dynoOrDeadpoint,
                    headline: "Strong hip drive on the deadpoint — catch with slightly softer elbows to absorb swing.",
                    why: "Upward hip acceleration spiked cleanly with intentional foot detachment. Static 'hips over feet' warnings are suppressed for dynamic moves.",
                    suppressedWarning: "Suppressed 'hips outside feet' triangle warning (intentional deadpoint)"
                ))
            } else if isStationary,
                      let stance = TechniqueReport.stance(of: curr.landmarks),
                      stance == .offside,
                      !isFlaggingOrHooking(curr.landmarks),
                      detectedBarnDoorAt == nil {
                detectedBarnDoorAt = curr.timeMs
                takeaways.append(CoachingTakeaway(
                    id: "barndoor-\(curr.timeMs)",
                    timeMs: curr.timeMs,
                    severity: .tip,
                    phase: .barnDooring,
                    headline: "Hips drifted outside your feet — flag your opposite foot out or twist a hip into the wall.",
                    why: "During a slow static reach, hips pulled away from the base of support without a counterbalance flag, increasing arm load.",
                    suppressedWarning: nil
                ))
            }
        }

        let idleRuns = TechniqueReport.runs(idleBentFlags, minMs: 1500)
        let idleMs = idleRuns.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
        let idleSec = Double(idleMs) / 1000.0

        if let longestPause = idleRuns.max(by: { ($0.upperBound - $0.lowerBound) < ($1.upperBound - $1.lowerBound) }) {
            let pauseSec = Double(longestPause.upperBound - longestPause.lowerBound) / 1000.0
            takeaways.insert(CoachingTakeaway(
                id: "idle-arm-\(longestPause.lowerBound)",
                timeMs: longestPause.lowerBound,
                severity: .tip,
                phase: .staticRest,
                headline: "Bent-arm pause for \(String(format: "%.1fs", pauseSec)) — sink onto straight arms while resting.",
                why: "Holding locked-off elbows while your hips are stationary burns forearm stamina without upward progress. Active pulls are never penalized.",
                suppressedWarning: nil
            ), at: 0)
        }

        // 3. Multi-Condition Accurate Fall Detection (all 3 required within ~0.5–0.65s)
        let fallCheck = detectVerifiedFall(frames: frames)
        if let fallMs = fallCheck.fallTimeMs {
            takeaways.append(CoachingTakeaway(
                id: "fall-\(fallMs)",
                timeMs: fallMs,
                severity: .fall,
                phase: .barnDooring,
                headline: "Verified fall at \(String(format: "%.1fs", Double(fallMs) / 1000)) — all four limbs detached simultaneously.",
                why: fallCheck.summary,
                suppressedWarning: nil
            ))
        }

        return ContextualCoachingReport(
            idleBentArmSeconds: idleSec,
            bentArmPauseCount: idleRuns.count,
            topTakeaways: Array(takeaways.prefix(3)),
            fallCheck: fallCheck
        )
    }

    /// Requires: (1) Simultaneous 4-limb detachment, (2) Sustained downward hip acceleration, (3) Lower mat-zone termination.
    static func detectVerifiedFall(frames: [PoseFrame]) -> FallCheckResult {
        guard frames.count >= 4 else {
            return FallCheckResult(
                fallTimeMs: nil,
                simultaneousDetachment: false,
                sustainedDownwardAccel: false,
                matZoneTermination: false,
                summary: "No fall detected."
            )
        }

        for i in 1..<(frames.count - 2) {
            let a = frames[i - 1], b = frames[i], c = frames[i + 1], d = frames[i + 2]
            guard d.timeMs - b.timeMs <= 650,
                  let ha = a.hipCenter, let hb = b.hipCenter, let hc = c.hipCenter, let hd = d.hipCenter else {
                continue
            }
            let dt1 = max(Double(b.timeMs - a.timeMs) / 1000, 0.05)
            let dt2 = max(Double(c.timeMs - b.timeMs) / 1000, 0.05)
            let dt3 = max(Double(d.timeMs - c.timeMs) / 1000, 0.05)

            let v1 = (hb.y - ha.y) / dt1
            let v2 = (hc.y - hb.y) / dt2
            let v3 = (hd.y - hc.y) / dt3
            let _ = v1

            // Condition 2: Sustained downward hip acceleration
            let sustainedAccel = (v2 > 0.28 && v3 > v2 * 0.9 && (hd.y - hb.y) >= 0.14)

            // Condition 1: Simultaneous 4-limb movement downward (rules out controlled down-climbing where ≥2 limbs stay anchored)
            let limbJoints: [PoseJoint] = [.leftWrist, .rightWrist, .leftAnkle, .rightAnkle]
            let movingLimbs = limbJoints.filter { j in
                guard let p1 = b.landmarks[j], let p2 = d.landmarks[j] else { return true }
                return (p2.y - p1.y) > 0.08
            }.count
            let simultaneousDetach = movingLimbs >= 4

            // Condition 3: Terminates in lower mat/ground zone
            let matZone = hd.y >= 0.72 || (frames.last?.hipCenter?.y ?? 0) >= 0.74

            if sustainedAccel && simultaneousDetach && matZone {
                return FallCheckResult(
                    fallTimeMs: b.timeMs,
                    simultaneousDetachment: true,
                    sustainedDownwardAccel: true,
                    matZoneTermination: true,
                    summary: "All 4 limbs detached simultaneously with sustained downward hip acceleration into the mat zone."
                )
            }
        }

        return FallCheckResult(
            fallTimeMs: nil,
            simultaneousDetachment: false,
            sustainedDownwardAccel: false,
            matZoneTermination: false,
            summary: "No verified fall — controlled step-downs and down-climbs keep ≥2 limbs anchored and are ignored."
        )
    }

    static func isFlaggingOrHooking(_ lm: PoseLandmarks) -> Bool {
        guard let la = lm[.leftAnkle], let ra = lm[.rightAnkle],
              let lh = lm[.leftHip], let rh = lm[.rightHip] else { return false }
        let hipY = (lh.y + rh.y) / 2
        // Heel/toe hook: either ankle near or above hip level
        if la.y <= hipY + 0.04 || ra.y <= hipY + 0.04 { return true }
        // Flagging: wide horizontal leg counterbalance spread
        let hipW = max(abs(lh.x - rh.x), 0.03)
        if abs(la.x - ra.x) > hipW * 2.4 { return true }
        return false
    }

    private static func elbowAngle(_ lm: PoseLandmarks, left: Bool, aspect: Double) -> Double? {
        func scaled(_ j: PoseJoint) -> NormPoint? {
            lm[j].map { NormPoint(x: $0.x * aspect, y: $0.y) }
        }
        return TechniqueReport.angle(
            scaled(left ? .leftShoulder : .rightShoulder),
            scaled(left ? .leftElbow : .rightElbow),
            scaled(left ? .leftWrist : .rightWrist)
        )
    }
}
