import Foundation

enum TripodAttemptOutcome: String, Equatable, Sendable {
    case sent
    case fell
}

enum TripodStopReason: Equatable, Sendable {
    case fallDetected(fallTimeMs: Int)
    case sendDetected(topTimeMs: Int)
    case climberLeftFrame
    case maxDuration
    case manualStop
}

struct TripodCompletedClip: Sendable {
    let url: URL
    let durationMs: Int
    let outcome: TripodAttemptOutcome
    let stopReason: TripodStopReason
    let highPoint: Double?
    let fallTimeMs: Int?
    let fallPoint: NormPoint?
    let topTimeMs: Int?
    let topPoint: NormPoint?
    let hipTrackJSON: String?
}

/// Pure, stateful live pose evaluator used by `TripodRecorder` during Continuous Session Mode.
/// Ingests live Vision `PoseFrame`s (~5 fps) and determines:
///  - whether the climber has climbed up onto the wall (`hasClimbed`),
///  - whether the climber **fell** (all 3 fall conditions: simultaneous 4-limb detachment,
///    sustained downward hip acceleration, and termination in the lower mat zone),
///  - whether the climber **sent** the problem (matching a user-tapped Finish Hold target for ≥1.2s,
///    or controlling the upper wall zone without falling before stepping down / leaving).
struct TripodAttemptDetector: Sendable {
    /// Optional user-tapped finish hold in normalized screen coordinates (0…1, origin top-left).
    var finishHoldTarget: NormPoint?

    // Tuning
    static let finishHoldRadius: Double = 0.12
    static let finishHoldMatchMs: Int = 1200
    static let autoTopZoneY: Double = 0.18
    static let autoTopHoldMs: Int = 1400
    static let minClimbRise: Double = 0.12
    static let postEventTailMs: Int = 800

    private(set) var frames: [PoseFrame] = []
    private(set) var startHipY: Double?
    private(set) var minHipY: Double?
    private(set) var highestHandY: Double?

    private var finishMatchStartMs: Int?
    private(set) var sendConfirmedAtMs: Int?
    private(set) var sendPoint: NormPoint?

    private(set) var fallDetectedAtMs: Int?
    private(set) var fallPoint: NormPoint?
    private var stopTriggerMs: Int?
    private var pendingReason: TripodStopReason?

    init(finishHoldTarget: NormPoint? = nil) {
        self.finishHoldTarget = finishHoldTarget
    }

    mutating func reset() {
        frames.removeAll()
        startHipY = nil
        minHipY = nil
        highestHandY = nil
        finishMatchStartMs = nil
        sendConfirmedAtMs = nil
        sendPoint = nil
        fallDetectedAtMs = nil
        fallPoint = nil
        stopTriggerMs = nil
        pendingReason = nil
    }

    var hipRise: Double {
        guard let start = startHipY, let top = minHipY else { return 0 }
        return max(start - top, 0)
    }

    var hasClimbed: Bool {
        hipRise >= Self.minClimbRise || (highestHandY.map { $0 <= 0.38 } ?? false)
    }

    var highPoint: Double? {
        guard let reach = highestHandY ?? minHipY else { return nil }
        return min(max(1 - reach, 0), 1)
    }

    /// Feeds the next live pose frame during a recording.
    /// Returns a `TripodStopReason` once the post-event tail completes and the recorder should cut the clip.
    mutating func ingest(_ frame: PoseFrame) -> TripodStopReason? {
        frames.append(frame)

        if let hip = frame.hipCenter {
            if startHipY == nil { startHipY = hip.y }
            minHipY = min(minHipY ?? hip.y, hip.y)
        }
        if let handY = frame.highestHandY {
            highestHandY = min(highestHandY ?? handY, handY)
        }

        // If a fall or send already triggered, wait for a brief tail so the clip captures the finish/landing cleanly.
        if let triggerMs = stopTriggerMs, let reason = pendingReason {
            if frame.timeMs - triggerMs >= Self.postEventTailMs {
                return reason
            }
            return nil
        }

        // 1. Check Send (finish hold match OR controlled upper-wall finish)
        checkSend(frame)

        // If the climber confirmed a finish hold match, end the clip cleanly once they start descending
        // or after holding the finish cleanly for an extra moment.
        if let topMs = sendConfirmedAtMs {
            let descendedAfterSend: Bool = {
                guard let topHip = minHipY, let currHip = frame.hipCenter else { return false }
                return (currHip.y - topHip) >= 0.15
            }()
            if descendedAfterSend || (frame.timeMs - topMs >= 1600 && finishHoldTarget != nil) {
                stopTriggerMs = frame.timeMs
                pendingReason = .sendDetected(topTimeMs: topMs)
                return nil
            }
        }

        // 2. Check Verified Fall (only if not already sent and climber actually climbed up)
        if sendConfirmedAtMs == nil, hasClimbed, frames.count >= 4 {
            let tail = Array(frames.suffix(10))
            let fallCheck = ContextualCoachingReport.detectVerifiedFall(frames: tail)
            if let fallMs = fallCheck.fallTimeMs {
                fallDetectedAtMs = fallMs
                fallPoint = tail.min(by: { abs($0.timeMs - fallMs) < abs($1.timeMs - fallMs) })?.hipCenter
                stopTriggerMs = frame.timeMs
                pendingReason = .fallDetected(fallTimeMs: fallMs)
            }
        }

        return nil
    }

    /// Evaluates the final outcome when recording ends (either from fall/send trigger, leaving frame, or manual stop).
    func finalizeOutcome(reason: TripodStopReason) -> (outcome: TripodAttemptOutcome, reason: TripodStopReason) {
        switch reason {
        case .sendDetected:
            return (.sent, reason)
        case .fallDetected:
            return (.fell, reason)
        case .climberLeftFrame, .maxDuration, .manualStop:
            if let topMs = sendConfirmedAtMs {
                return (.sent, .sendDetected(topTimeMs: topMs))
            }
            if let fallMs = fallDetectedAtMs {
                return (.fell, .fallDetected(fallTimeMs: fallMs))
            }
            return (.fell, reason)
        }
    }

    /// Compact hip track JSON built from the live frames so saved attempts immediately support Compare & Progress charts.
    func hipTrackJSON() -> String? {
        guard frames.count >= 2 else { return nil }
        return HipTrack(frames: frames).toJSON()
    }

    // MARK: - Private Send Detection

    private mutating func checkSend(_ frame: PoseFrame) {
        guard sendConfirmedAtMs == nil else { return }

        let lw = frame.landmarks[.leftWrist]
        let rw = frame.landmarks[.rightWrist]

        if let target = finishHoldTarget {
            let lNear = lw.map { hypot($0.x - target.x, $0.y - target.y) <= Self.finishHoldRadius } ?? false
            let rNear = rw.map { hypot($0.x - target.x, $0.y - target.y) <= Self.finishHoldRadius } ?? false
            let bothNear = lNear && rNear
            let anyNear = lNear || rNear

            if bothNear || (anyNear && finishMatchStartMs != nil) {
                if finishMatchStartMs == nil { finishMatchStartMs = frame.timeMs }
                let needed = bothNear ? Self.finishHoldMatchMs : Self.finishHoldMatchMs + 400
                if let start = finishMatchStartMs, frame.timeMs - start >= needed {
                    sendConfirmedAtMs = frame.timeMs
                    sendPoint = target
                }
            } else {
                finishMatchStartMs = nil
            }
        } else {
            // Auto Top-Zone fallback when no explicit Finish Hold was tapped:
            // climber rises onto the wall and controls hands steadily at the top of the wall.
            guard hasClimbed else { return }
            let topHands = [lw, rw].compactMap { $0 }.filter { $0.y <= Self.autoTopZoneY }
            let prevHipY = frames.count >= 2 ? frames[frames.count - 2].hipCenter?.y : nil
            let hipControlled: Bool = {
                guard let currY = frame.hipCenter?.y, let prevY = prevHipY else { return true }
                return abs(currY - prevY) < 0.035
            }()
            if !topHands.isEmpty && hipControlled {
                if finishMatchStartMs == nil { finishMatchStartMs = frame.timeMs }
                if let start = finishMatchStartMs, frame.timeMs - start >= Self.autoTopHoldMs {
                    sendConfirmedAtMs = frame.timeMs
                    let avgX = topHands.map(\.x).reduce(0, +) / Double(topHands.count)
                    let avgY = topHands.map(\.y).reduce(0, +) / Double(topHands.count)
                    sendPoint = NormPoint(x: avgX, y: avgY)
                }
            } else {
                finishMatchStartMs = nil
            }
        }
    }
}
