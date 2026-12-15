import Foundation

/// Plain-language facts about one analysed attempt: how long the climber was on the wall,
/// how high they got, where they rested and where (if anywhere) they fell.
/// Pure maths over the pose frames, so it is unit-tested (see ClipInsightsTests).
struct ClipInsights: Equatable, Sendable {
    /// First to last moment the climber was tracked.
    var timeOnWallMs: Int
    /// How far the hips rose from where they started, as a fraction of the frame height (0…1).
    var hipRise: Double
    /// Highest hand position, as a fraction of the frame height from the bottom (0…1).
    var highPoint: Double
    /// Still moments of at least [Self.minRestMs] (shake-outs, chalking, reading the next move).
    var rests: [ClosedRange<Int>]
    /// When a sudden drop of the hips started (the climber came off), if one was found.
    var fallTimeMs: Int?
    /// Verified fall gated on all 3 conditions within ~0.5–0.65s:
    /// simultaneous 4-limb detachment, sustained downward hip acceleration, and mat-zone termination.
    var verifiedFallTimeMs: Int?
    /// Where the hips were just before that drop.
    var fallPoint: NormPoint?
    /// Fraction of sampled frames where a body was found.
    var coverage: Double

    static let minRestMs = 2000
    /// Hips moving less than this (fraction of frame) over a rest window = still.
    static let restTolerance = 0.025
    /// A drop of the hips by at least this much of the frame…
    static let fallDrop = 0.12
    /// …within this long counts as a fall (climbing down is much slower).
    static let fallWindowMs = 700

    var longestRestMs: Int { rests.map { $0.upperBound - $0.lowerBound }.max() ?? 0 }

    init(timeOnWallMs: Int, hipRise: Double, highPoint: Double, rests: [ClosedRange<Int>],
         fallTimeMs: Int?, verifiedFallTimeMs: Int? = nil, fallPoint: NormPoint?, coverage: Double) {
        self.timeOnWallMs = timeOnWallMs
        self.hipRise = hipRise
        self.highPoint = highPoint
        self.rests = rests
        self.fallTimeMs = fallTimeMs
        self.verifiedFallTimeMs = verifiedFallTimeMs ?? fallTimeMs
        self.fallPoint = fallPoint
        self.coverage = coverage
    }

    /// nil when no climber was found at all.
    init?(frames: [PoseFrame], sampledFrames: Int) {
        let hips: [(t: Int, p: NormPoint)] = frames.compactMap { f in f.hipCenter.map { (f.timeMs, $0) } }
        guard let first = frames.first, let last = frames.last else { return nil }
        timeOnWallMs = max(last.timeMs - first.timeMs, 0)
        coverage = Double(frames.count) / Double(max(sampledFrames, 1))

        let verified = ContextualCoachingReport.detectVerifiedFall(frames: frames)
        verifiedFallTimeMs = verified.fallTimeMs
        let fall = Self.detectFall(hips)
        fallTimeMs = fall?.t
        fallPoint = verified.fallTimeMs.flatMap { t in
            hips.min(by: { abs($0.t - t) < abs($1.t - t) })?.p
        } ?? fall?.p

        // High point and rise only count the climb up to the fall (not the drop afterwards).
        let climbFrames = fall.map { f in frames.filter { $0.timeMs <= f.t } } ?? frames
        let climbHips = fall.map { f in hips.filter { $0.t <= f.t } } ?? hips
        if let start = climbHips.first, let top = climbHips.map(\.p.y).min() {
            hipRise = max(start.p.y - top, 0)
        } else {
            hipRise = 0
        }
        let reach = climbFrames.compactMap(\.highestHandY).min()
            ?? climbHips.map(\.p.y).min()
        highPoint = reach.map { min(max(1 - $0, 0), 1) } ?? 0
        rests = Self.detectRests(fall.map { f in hips.filter { $0.t <= f.t } } ?? hips)
    }

    /// First moment the hips drop by [fallDrop] within [fallWindowMs] (y grows downwards).
    static func detectFall(_ hips: [(t: Int, p: NormPoint)]) -> (t: Int, p: NormPoint)? {
        guard hips.count >= 2 else { return nil }
        for i in hips.indices {
            // Look ahead over the window for the lowest point
            var k = i + 1
            while k < hips.count, hips[k].t - hips[i].t <= fallWindowMs {
                if hips[k].p.y - hips[i].p.y >= fallDrop {
                    // The fall starts at the highest point (smallest y) before the drop
                    let s = (i...k).min { hips[$0].p.y < hips[$1].p.y } ?? i
                    return hips[s]
                }
                k += 1
            }
        }
        return nil
    }

    /// Windows of at least [minRestMs] where the hips stay within [restTolerance] of where the window started.
    static func detectRests(_ hips: [(t: Int, p: NormPoint)]) -> [ClosedRange<Int>] {
        var rests: [ClosedRange<Int>] = []
        var i = 0
        while i < hips.count {
            var j = i
            while j + 1 < hips.count,
                  abs(hips[j + 1].p.x - hips[i].p.x) <= restTolerance,
                  abs(hips[j + 1].p.y - hips[i].p.y) <= restTolerance {
                j += 1
            }
            if hips[j].t - hips[i].t >= minRestMs {
                rests.append(hips[i].t...hips[j].t)
                i = j + 1
            } else {
                i += 1
            }
        }
        return rests
    }

    /// Short sentences for the insight card, using the markers when there are some.
    func sentences(markers: [BetaMarker], sent: Bool?) -> [String] {
        var out: [String] = []
        let start = markers.first { $0.type == .start }?.timeMs
        let top = markers.first { $0.type == .top }?.timeMs
        let crux = markers.first { $0.type == .crux }?.timeMs
        if let start, let top, top > start {
            out.append("Start to finish took \(Fmt.seconds(top - start)).")
        }
        if let fallTimeMs, sent != true {
            if let crux, abs(crux - fallTimeMs) <= 1500 {
                out.append("You came off at the crux (\(Fmt.clock(fallTimeMs))).")
            } else if let crux, fallTimeMs < crux {
                out.append("You came off at \(Fmt.clock(fallTimeMs)), before the crux.")
            } else {
                out.append("You came off at \(Fmt.clock(fallTimeMs)), with your hands at \(Int(highPoint * 100))% of the frame height.")
            }
        } else if sent == false {
            out.append("No fall spotted: did you step off or down-climb?")
        }
        if rests.isEmpty {
            out.append(timeOnWallMs > 15_000 ? "No real rests. If you pumped out, look for a shake-out spot." : "Climbed without stopping.")
        } else {
            let where_ = rests.map { Fmt.clock($0.lowerBound) }.joined(separator: ", ")
            out.append("\(rests.count == 1 ? "1 rest" : "\(rests.count) rests") (longest \(Fmt.seconds(longestRestMs))) at \(where_).")
        }
        if let crux, let rest = rests.first(where: { abs($0.lowerBound - crux) <= 4000 || $0.contains(crux) }) {
            out.append("You paused \(Fmt.seconds(rest.upperBound - rest.lowerBound)) around the crux. Rehearse that move on its own.")
        }
        if coverage < 0.5 {
            out.append("The climber was only tracked in \(Int(coverage * 100))% of frames. Film from further back with the whole body in view.")
        }
        return out
    }
}
