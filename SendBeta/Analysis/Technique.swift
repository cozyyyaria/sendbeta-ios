import Foundation

/// Climbing technique read from the skeleton: which moves were used (flags, drop knees, high
/// feet, dynos, presses), and how efficiently (straight arms, hips turned in, quiet feet, flow,
/// feet-before-hands, over-gripping).
///
/// Everything is measured in "torso lengths" (neck to hips) rather than fractions of the video,
/// so it doesn't matter how close the camera was. x is corrected for the video's aspect ratio so
/// angles are real angles. Video is 2D, so this can't see depth (how close the hips are to the
/// wall), shoe edges, smears, toe hooks or grip type.
struct TechniqueReport {

    enum Side: String { case left, right }

    struct Event: Identifiable, Equatable {
        enum Kind: String, CaseIterable {
            case flag, dropKnee, highFoot, dyno, press, bentArms, overGrip, footReadjust, hesitation

            var label: String {
                switch self {
                case .flag: "Flag"
                case .dropKnee: "Drop knee"
                case .highFoot: "High foot / heel hook"
                case .dyno: "Dynamic move"
                case .press: "Press / mantle"
                case .bentArms: "Bent arms"
                case .overGrip: "Paused on bent arms"
                case .footReadjust: "Foot re-adjust"
                case .hesitation: "Hesitation"
                }
            }

            /// Moves you chose (good to show) vs habits to work on.
            var isHabit: Bool { [.bentArms, .overGrip, .footReadjust, .hesitation].contains(self) }
        }

        let kind: Kind
        let startMs: Int
        let endMs: Int
        let side: Side?
        var id: String { "\(kind.rawValue)-\(startMs)-\(side?.rawValue ?? "")" }
        var midMs: Int { (startMs + endMs) / 2 }
        var title: String { side.map { "\($0.rawValue.capitalized) \(kind.label.lowercased())" } ?? kind.label }
    }

    /// Body angles at one moment (e.g. the moment you came off).
    struct Snapshot: Equatable {
        let timeMs: Int
        let leftElbow: Double?, rightElbow: Double?
        let leftKnee: Double?, rightKnee: Double?
        /// Hips sideways from the middle of the feet, in torso lengths (+ = to the right in the video).
        let hipOffset: Double?
        /// Body turned side-on to the camera (a hip twisted into the wall).
        let turned: Bool
    }

    /// Share of hanging time with straight arms (0…1); nil if the arms were never clearly loaded.
    let straightArms: Double?
    /// Share of time with the body turned side-on to the camera (a hip twisted into the wall).
    let hipsTurned: Double
    /// Share of time with the hips far to one side of the feet (off balance, "barn door" risk).
    let offBalance: Double
    /// Hip path straightness: height gained ÷ distance travelled (1 = perfectly direct).
    let flow: Double?
    /// Foot moves to a new spot, and small corrections right after placing a foot.
    let footMoves: Int
    let footReadjusts: Int
    /// Hand moves, and how many of them came after the feet had moved up (feet first).
    let handMoves: Int
    let feetFirstMoves: Int
    /// Time spent still with bent, loaded arms (deciding where to go while gripping hard).
    let overGripMs: Int
    /// Idle bent-arm time (stationary hips + elbow < 150° for > 1.5s; never penalizes active pulls).
    let idleBentArmMs: Int
    let events: [Event]

    private let samples: [Sample]
    private let squareShoulders: Double

    func count(_ kind: Event.Kind) -> Int { events.filter { $0.kind == kind }.count }
    func first(_ kind: Event.Kind) -> Event? { events.first { $0.kind == kind } }
    var moves: [Event] { events.filter { !$0.kind.isHabit } }
    var habits: [Event] { events.filter { $0.kind.isHabit } }
    var feetFirstShare: Double? { handMoves >= 3 ? Double(feetFirstMoves) / Double(handMoves) : nil }

    // MARK: Tuning (in torso lengths, degrees and milliseconds)

    static let straightArmDegrees = 150.0
    static let bentArmDegrees = 120.0
    static let bentArmMinMs = 1500
    static let overGripMinMs = 800
    static let turnedRatio = 0.6           // shoulder width below 60% of its square-on width = turned
    static let flagReach = 0.9             // foot this far sideways from the hips…
    static let flagKneeDegrees = 145.0     // …with a fairly straight leg
    static let dropKneeDegrees = 100.0
    static let moveMinMs = 400
    static let highFootMinMs = 300
    static let dynoSpeed = 3.0             // hips rising this many torso lengths per second
    static let limbMovingSpeed = 0.6
    static let readjustMaxDistance = 0.35  // a correction is a small move…
    static let readjustWindowMs = 1500     // …soon after placing the foot
    static let feetFirstWindowMs = 2500
    static let stillSpeed = 0.15
    static let hesitationMs = 600...2000   // longer than this is a rest (see ClipInsights)
    static let offBalanceReach = 0.6

    // MARK: Analysis

    /// [frames]: smoothed pose frames, oldest first. [aspect]: video width ÷ height.
    init?(frames: [PoseFrame], aspect: Double) {
        let samples = frames.compactMap { Sample(frame: $0, aspect: aspect > 0 ? aspect : 1) }
        guard samples.count >= 5, let firstT = samples.first?.t, let lastT = samples.last?.t else { return nil }
        self.samples = samples
        var events: [Event] = []

        // Hip speed per frame (torso lengths per second), used for stillness and dynos
        var hipStill: [(Int, Bool)] = [(firstT, false)]
        var dynoTimes: [Int] = []
        for i in samples.indices.dropFirst() {
            let a = samples[i - 1], b = samples[i]
            let dt = b.t - a.t
            guard dt > 0, dt <= 400 else { hipStill.append((b.t, false)); continue }
            let seconds = Double(dt) / 1000
            let up = (a.hip.y - b.hip.y) / seconds
            if up >= Self.dynoSpeed, dynoTimes.last.map({ b.t - $0 > 600 }) ?? true { dynoTimes.append(a.t) }
            hipStill.append((b.t, Self.dist(a.hip, b.hip) / seconds < Self.stillSpeed))
        }

        // Straight arms: only arms holding the body up (hand above shoulder) count.
        // Idle bent-arm time only flags elbow < 150° while hips are stationary for > 1.5s (never active pulls).
        var straight = 0, considered = 0
        var bent: [(Int, Bool)] = []
        var overGrip: [(Int, Bool)] = []
        var idleBent: [(Int, Bool)] = []
        for (i, s) in samples.enumerated() {
            let loaded = [Side.left, .right].compactMap { side -> Double? in
                guard let w = s.wrist(side), let sh = s.shoulder(side), w.y < sh.y else { return nil }
                return s.elbowAngle(side)
            }
            let isBent = loaded.contains { $0 < Self.bentArmDegrees }
            let isSubStraight = loaded.contains { $0 < Self.straightArmDegrees }
            if !loaded.isEmpty {
                considered += 1
                if loaded.allSatisfy({ $0 >= Self.straightArmDegrees }) { straight += 1 }
            }
            bent.append((s.t, isBent))
            overGrip.append((s.t, isBent && hipStill[i].1))
            idleBent.append((s.t, isSubStraight && hipStill[i].1))
        }
        straightArms = considered >= 5 ? Double(straight) / Double(considered) : nil
        events += Self.runs(bent, minMs: Self.bentArmMinMs).map { Event(kind: .bentArms, startMs: $0.lowerBound, endMs: $0.upperBound, side: nil) }
        let gripRuns = Self.runs(overGrip, minMs: Self.overGripMinMs)
        events += gripRuns.map { Event(kind: .overGrip, startMs: $0.lowerBound, endMs: $0.upperBound, side: nil) }
        overGripMs = gripRuns.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        idleBentArmMs = Self.runs(idleBent, minMs: Self.bentArmMinMs).reduce(0) { $0 + $1.upperBound - $1.lowerBound }

        // Hips turned in: the shoulders look narrower when the body turns side-on to the camera
        let ratios = samples.compactMap(\.shoulderWidth)
        let square = Self.percentile(ratios, 0.9) ?? 0
        squareShoulders = square
        let turned = square > 0 ? ratios.filter { $0 < square * Self.turnedRatio }.count : 0
        hipsTurned = ratios.isEmpty ? 0 : Double(turned) / Double(ratios.count)

        // Balance: hips far to one side of the feet, suppressing intentional dynos, flags, and heel/toe hooks
        let balance = samples.compactMap { s -> Bool? in
            guard let off = s.hipOffset else { return nil }
            let nearDyno = dynoTimes.contains { abs(s.t - $0) <= 500 }
            let highFoot = [Side.left, .right].contains { side in
                s.ankle(side).map { $0.y < s.hip.y + 0.05 } ?? false
            }
            let wideFlag = [Side.left, .right].contains { side in
                guard let a = s.ankle(side), let knee = s.kneeAngle(side) else { return false }
                return abs(a.x - s.hip.x) > Self.flagReach && knee > Self.flagKneeDegrees
            }
            if nearDyno || highFoot || wideFlag { return false }
            return abs(off) > Self.offBalanceReach
        }
        offBalance = balance.isEmpty ? 0 : Double(balance.filter { $0 }.count) / Double(balance.count)

        // Moves, per side
        var footLandings: [Int] = []
        var handStarts: [Int] = []
        var footMoveCount = 0
        for side in [Side.left, .right] {
            let other: Side = side == .left ? .right : .left
            let flag = samples.map { s -> (Int, Bool) in
                guard let a = s.ankle(side), let knee = s.kneeAngle(side) else { return (s.t, false) }
                let otherUnder = s.ankle(other).map { abs($0.x - s.hip.x) < 0.5 } ?? true
                let out = abs(a.x - s.hip.x) > Self.flagReach && a.y > s.hip.y - 0.2
                return (s.t, out && knee > Self.flagKneeDegrees && otherUnder)
            }
            events += Self.runs(flag, minMs: Self.moveMinMs).map { Event(kind: .flag, startMs: $0.lowerBound, endMs: $0.upperBound, side: side) }

            let drop = samples.map { s -> (Int, Bool) in
                guard let k = s.knee(side), let a = s.ankle(side), let angle = s.kneeAngle(side) else { return (s.t, false) }
                let kneeInside = abs(k.x - s.hip.x) < abs(a.x - s.hip.x) - 0.15
                return (s.t, angle < Self.dropKneeDegrees && k.y > s.hip.y + 0.2 && k.y >= a.y - 0.1 && kneeInside)
            }
            events += Self.runs(drop, minMs: Self.moveMinMs).map { Event(kind: .dropKnee, startMs: $0.lowerBound, endMs: $0.upperBound, side: side) }

            let high = samples.map { s -> (Int, Bool) in
                guard let a = s.ankle(side) else { return (s.t, false) }
                return (s.t, a.y < s.hip.y - 0.05)
            }
            events += Self.runs(high, minMs: Self.highFootMinMs).map { Event(kind: .highFoot, startMs: $0.lowerBound, endMs: $0.upperBound, side: side) }

            // Pressing down on a hold (mantle): hand below the shoulder, elbow above the hand, hips rising
            let press = samples.indices.map { i -> (Int, Bool) in
                let s = samples[i]
                guard let w = s.wrist(side), let sh = s.shoulder(side), let e = s.elbow(side) else { return (s.t, false) }
                let later = samples[i...].first { $0.t >= s.t + 500 }
                let rising = later.map { s.hip.y - $0.hip.y > 0.3 } ?? false
                return (s.t, w.y > sh.y + 0.25 && w.y < s.hip.y && e.y < w.y && rising)
            }
            events += Self.runs(press, minMs: Self.moveMinMs).map { Event(kind: .press, startMs: $0.lowerBound, endMs: $0.upperBound, side: side) }

            // Quiet feet: small corrections right after a foot lands
            var lastLanding: Int?
            for seg in Self.segments(samples, { $0.ankle(side) }) {
                if seg.distance >= Self.readjustMaxDistance {
                    footMoveCount += 1
                    footLandings.append(seg.end)
                } else if let landed = lastLanding, seg.start - landed <= Self.readjustWindowMs {
                    events.append(Event(kind: .footReadjust, startMs: seg.start, endMs: seg.end, side: side))
                }
                lastLanding = seg.end
            }

            // Hand moves (reaches to a new hold)
            handStarts += Self.segments(samples, { $0.wrist(side) })
                .filter { $0.distance >= Self.readjustMaxDistance }
                .map { $0.start }
        }
        footMoves = footMoveCount
        footReadjusts = events.filter { $0.kind == .footReadjust }.count
        handMoves = handStarts.count
        feetFirstMoves = handStarts.filter { start in
            footLandings.contains { start - $0 >= 0 && start - $0 <= Self.feetFirstWindowMs }
        }.count

        events += dynoTimes.map { Event(kind: .dyno, startMs: $0, endMs: $0, side: nil) }
        let edge = 1000
        events += Self.runs(hipStill, minMs: Self.hesitationMs.lowerBound)
            .filter { $0.upperBound - $0.lowerBound <= Self.hesitationMs.upperBound }
            .filter { $0.lowerBound > firstT + edge && $0.upperBound < lastT - edge }
            .map { Event(kind: .hesitation, startMs: $0.lowerBound, endMs: $0.upperBound, side: nil) }

        // Flow: how direct the hip path was
        var length = 0.0
        for i in samples.indices.dropFirst() { length += Self.dist(samples[i].hip, samples[i - 1].hip) }
        let gain = samples[0].hip.y - (samples.map(\.hip.y).min() ?? samples[0].hip.y)
        flow = length > 0.5 ? min(max(gain / length, 0), 1) : nil

        self.events = events.sorted { $0.startMs < $1.startMs }
    }

    /// Body angles at the analysed frame nearest to [timeMs].
    func snapshot(at timeMs: Int) -> Snapshot? {
        guard let s = samples.min(by: { abs($0.t - timeMs) < abs($1.t - timeMs) }), abs(s.t - timeMs) <= 500 else { return nil }
        return Snapshot(timeMs: s.t,
                        leftElbow: s.elbowAngle(.left), rightElbow: s.elbowAngle(.right),
                        leftKnee: s.kneeAngle(.left), rightKnee: s.kneeAngle(.right),
                        hipOffset: s.hipOffset,
                        turned: s.shoulderWidth.map { squareShoulders > 0 && $0 < squareShoulders * Self.turnedRatio } ?? false)
    }

    /// The best-looking moves to freeze and show off (flags first, longest holds first).
    func highlights(max count: Int = 3) -> [Event] {
        let rank: [Event.Kind: Int] = [.flag: 0, .dropKnee: 1, .highFoot: 2, .press: 3, .dyno: 4]
        return moves
            .sorted { (rank[$0.kind] ?? 9, $1.endMs - $1.startMs) < (rank[$1.kind] ?? 9, $0.endMs - $0.startMs) }
            .prefix(count)
            .sorted { $0.startMs < $1.startMs }
    }

    // MARK: Coaching

    /// For kids and beginners: one bit of praise and exactly one simple, visual cue.
    func kidsFeedback() -> (praise: String, cue: String) {
        let praise: String
        if let best = highlights(max: 1).first {
            switch best.kind {
            case .flag: praise = "Superhero flag! Your leg stuck out to keep you balanced, like a tightrope walker's pole."
            case .dropKnee: praise = "Awesome drop knee! You turned your knee down to lock yourself onto the wall."
            case .highFoot: praise = "Big high step! You brought your foot way up to push yourself higher."
            case .press: praise = "Strong mantle! You pushed down on the hold like climbing out of a pool."
            default: praise = "Big powerful move! You went for it."
            }
        } else if let straightArms, straightArms >= 0.6 {
            praise = "Long monkey arms! You hung on straight arms and saved your energy."
        } else {
            praise = "Great effort! You kept climbing all the way."
        }

        let cue: String
        if offBalance > 0.25 {
            cue = "Make a triangle: keep your feet wide and your belly button between them, so you don't swing off like a door."
        } else if let straightArms, straightArms < 0.5 {
            cue = "Monkey arms: hang long and straight, and push with your legs instead of pulling with your arms."
        } else if hipsTurned < 0.15 {
            cue = "Turn your hip: twist so your belt buckle gets close to the wall when you reach. See how much further you can go!"
        } else if footReadjusts >= 3 {
            cue = "Ninja feet: look at the foothold and place your foot quietly, first time, like stepping on a sleeping cat."
        } else {
            cue = "Try it again with ninja feet: as quiet as you can!"
        }
        return (praise, cue)
    }

    /// Up to four tips, most useful first, in the words of common technique advice.
    func tips(routeTags: [String] = []) -> [String] {
        var tips: [String] = []
        let steep = routeTags.contains { $0 == "Overhang" || $0 == "Dynamic" }
        if overGripMs >= 3000 {
            let at = first(.overGrip).map { " (e.g. \(Fmt.clock($0.startMs)))" } ?? ""
            tips.append("Over-gripping: you spent \(Fmt.seconds(overGripMs)) still on bent arms\(at), deciding where to go. Find your feet on straight arms, then move.")
        }
        if let straightArms, straightArms < 0.5 {
            let at = first(.bentArms).map { " (e.g. \(Fmt.clock($0.startMs)))" } ?? ""
            tips.append("Straight arms: only \(Int(straightArms * 100))% of hanging time was on straight arms\(at). Hang off your skeleton and move your feet before you pull.")
        }
        if let share = feetFirstShare, share < 0.5 {
            tips.append("Feet first: only \(feetFirstMoves) of your \(handMoves) reaches came after moving your feet up. Step up, then reach.")
        }
        if footReadjusts >= 3 {
            tips.append("Quiet feet: you re-adjusted a foot \(footReadjusts) times after placing it. Watch each foothold until your shoe is on it. The Quiet Feet drill builds this.")
        }
        if hipsTurned < 0.15 {
            tips.append("You climbed mostly square to the wall. Try twisting a hip in (back step on the outside edge) as you reach: it brings your weight closer to the wall and adds reach.")
        }
        if offBalance > 0.25 && count(.flag) == 0 {
            tips.append("Your hips were often off to one side of your feet (barn-door risk). Shift your hips over your foot before reaching, or flag the free leg as a counterweight.")
        }
        if steep && count(.dropKnee) == 0 {
            tips.append("On steep moves, try a drop knee: turn the knee down and in to lock your hips to the wall and take weight off your arms.")
        }
        if count(.hesitation) >= 3 {
            tips.append("You paused \(count(.hesitation)) times mid-move. Read the sequence from the ground first so you can climb it in one flow.")
        }
        if tips.isEmpty {
            tips.append("Solid technique on this go: straight arms, quiet feet and good hip position. Try the One-Foot drill on an easy problem to sharpen balance even more.")
        }
        return Array(tips.prefix(4))
    }

    // MARK: Drills

    enum Drill: String, CaseIterable, Identifiable {
        case straightArms = "Straight arms"
        case quietFeet = "Quiet feet"
        case feetFirst = "Feet first"
        var id: String { rawValue }
    }

    struct DrillResult {
        let passed: Bool
        let headline: String
        /// Moments where the drill slipped, to jump to.
        let slips: [Event]
    }

    /// Did you actually do the drill? Holds you to it, with the moments it slipped.
    func verify(_ drill: Drill) -> DrillResult {
        switch drill {
        case .straightArms:
            guard let straightArms else {
                return DrillResult(passed: false, headline: "Your arms weren't clearly holding you in this clip: film the whole body.", slips: [])
            }
            let slips = events.filter { $0.kind == .bentArms || $0.kind == .overGrip }
            return DrillResult(passed: straightArms >= 0.75 && slips.isEmpty,
                               headline: "\(Int(straightArms * 100))% of hanging time on straight arms (aim for 75%+), \(slips.count) bent-arm \(slips.count == 1 ? "spell" : "spells").",
                               slips: slips)
        case .quietFeet:
            let slips = events.filter { $0.kind == .footReadjust }
            return DrillResult(passed: slips.isEmpty,
                               headline: slips.isEmpty ? "Every foot went on first time across \(footMoves) foot moves."
                                   : "\(slips.count) foot \(slips.count == 1 ? "re-adjust" : "re-adjusts") across \(footMoves) foot moves.",
                               slips: slips)
        case .feetFirst:
            guard let share = feetFirstShare else {
                return DrillResult(passed: false, headline: "Not enough reaches in this clip to judge.", slips: [])
            }
            return DrillResult(passed: share >= 0.7,
                               headline: "\(feetFirstMoves) of \(handMoves) reaches came after moving the feet up (aim for 70%+).",
                               slips: [])
        }
    }

    // MARK: Base of support (the "triangle")

    enum Stance: Equatable {
        /// Feet apart with the hips between them: a stable triangle.
        case triangle
        /// Feet close together: a narrow "pencil", easy to swing off.
        case narrow
        /// Hips outside the feet: off balance, ready to barn-door.
        case offside
    }

    /// The shape made by the feet and hips in one frame. Raw video fractions are fine here:
    /// it only compares horizontal positions with each other.
    static func stance(of pose: PoseLandmarks) -> Stance? {
        guard let la = pose[.leftAnkle], let ra = pose[.rightAnkle],
              let lh = pose[.leftHip], let rh = pose[.rightHip] else { return nil }
        let hipX = (lh.x + rh.x) / 2
        let hipWidth = max(abs(lh.x - rh.x), 0.02)
        let lo = min(la.x, ra.x), hi = max(la.x, ra.x)
        let margin = hipWidth * 0.5
        if hipX < lo - margin || hipX > hi + margin { return .offside }
        if hi - lo < hipWidth * 1.2 { return .narrow }
        return .triangle
    }

    /// Context-aware stance for the live overlay: suppresses `.offside` warnings during intentional
    /// dynamic moves, flags, and heel/toe hooks.
    static func contextualStance(of pose: PoseLandmarks, isDynamic: Bool = false) -> Stance? {
        guard let raw = stance(of: pose) else { return nil }
        if raw == .offside && (isDynamic || ContextualCoachingReport.isFlaggingOrHooking(pose)) {
            return .triangle
        }
        return raw
    }

    // MARK: Helpers

    /// Joint positions in an aspect-corrected space, scaled so the torso (neck to hips) is 1.
    private struct Sample {
        let t: Int
        let hip: NormPoint
        let p: [PoseJoint: NormPoint]
        let shoulderWidth: Double?

        init?(frame: PoseFrame, aspect: Double) {
            let lm = frame.landmarks
            func pt(_ j: PoseJoint) -> NormPoint? { lm[j].map { NormPoint(x: $0.x * aspect, y: $0.y) } }
            guard let lh = pt(.leftHip), let rh = pt(.rightHip) else { return nil }
            let hip = NormPoint(x: (lh.x + rh.x) / 2, y: (lh.y + rh.y) / 2)
            let ls = pt(.leftShoulder), rs = pt(.rightShoulder)
            var neckOrMid = pt(.neck)
            if neckOrMid == nil, let ls, let rs { neckOrMid = NormPoint(x: (ls.x + rs.x) / 2, y: (ls.y + rs.y) / 2) }
            guard let top = neckOrMid else { return nil }
            let torso = TechniqueReport.dist(top, hip)
            guard torso > 0.02 else { return nil }
            var scaled: [PoseJoint: NormPoint] = [:]
            for joint in PoseJoint.allCases {
                if let q = pt(joint) { scaled[joint] = NormPoint(x: q.x / torso, y: q.y / torso) }
            }
            t = frame.timeMs
            self.hip = NormPoint(x: hip.x / torso, y: hip.y / torso)
            p = scaled
            if let ls, let rs { shoulderWidth = TechniqueReport.dist(ls, rs) / torso } else { shoulderWidth = nil }
        }

        func shoulder(_ s: Side) -> NormPoint? { p[s == .left ? .leftShoulder : .rightShoulder] }
        func elbow(_ s: Side) -> NormPoint? { p[s == .left ? .leftElbow : .rightElbow] }
        func wrist(_ s: Side) -> NormPoint? { p[s == .left ? .leftWrist : .rightWrist] }
        func knee(_ s: Side) -> NormPoint? { p[s == .left ? .leftKnee : .rightKnee] }
        func ankle(_ s: Side) -> NormPoint? { p[s == .left ? .leftAnkle : .rightAnkle] }
        func hipJoint(_ s: Side) -> NormPoint? { p[s == .left ? .leftHip : .rightHip] }

        func elbowAngle(_ s: Side) -> Double? { TechniqueReport.angle(shoulder(s), elbow(s), wrist(s)) }
        func kneeAngle(_ s: Side) -> Double? { TechniqueReport.angle(hipJoint(s), knee(s), ankle(s)) }

        /// Hips sideways from the middle of the feet (torso lengths).
        var hipOffset: Double? {
            guard let l = ankle(.left), let r = ankle(.right) else { return nil }
            return hip.x - (l.x + r.x) / 2
        }
    }

    static func dist(_ a: NormPoint, _ b: NormPoint) -> Double { hypot(a.x - b.x, a.y - b.y) }

    /// Angle at [b] between b→a and b→c, in degrees (180 = straight).
    static func angle(_ a: NormPoint?, _ b: NormPoint?, _ c: NormPoint?) -> Double? {
        guard let a, let b, let c else { return nil }
        let v1x = a.x - b.x, v1y = a.y - b.y, v2x = c.x - b.x, v2y = c.y - b.y
        let l1 = hypot(v1x, v1y), l2 = hypot(v2x, v2y)
        guard l1 > 1e-6, l2 > 1e-6 else { return nil }
        let cosine = max(-1, min(1, (v1x * v2x + v1y * v2y) / (l1 * l2)))
        return acos(cosine) * 180 / .pi
    }

    /// Time ranges where [flags] stays true for at least [minMs] (gaps up to 250 ms are bridged).
    static func runs(_ flags: [(Int, Bool)], minMs: Int) -> [ClosedRange<Int>] {
        var out: [ClosedRange<Int>] = []
        var start: Int?
        var lastTrue = 0
        for (t, on) in flags {
            if on {
                if start == nil { start = t }
                lastTrue = t
            } else if let s = start, t - lastTrue > 250 {
                if lastTrue - s >= minMs { out.append(s...lastTrue) }
                start = nil
            }
        }
        if let s = start, lastTrue - s >= minMs { out.append(s...lastTrue) }
        return out
    }

    static func percentile(_ values: [Double], _ p: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p))]
    }

    /// Stretches where a joint moves (faster than [limbMovingSpeed]), with how far it went.
    private static func segments(_ samples: [Sample], _ joint: (Sample) -> NormPoint?) -> [(start: Int, end: Int, distance: Double)] {
        var out: [(start: Int, end: Int, distance: Double)] = []
        var begin: (t: Int, p: NormPoint)?
        for i in samples.indices.dropFirst() {
            guard let a = joint(samples[i - 1]), let b = joint(samples[i]) else { begin = nil; continue }
            let dt = samples[i].t - samples[i - 1].t
            guard dt > 0, dt <= 400 else { begin = nil; continue }
            let speed = dist(a, b) / (Double(dt) / 1000)
            if speed > limbMovingSpeed {
                if begin == nil { begin = (samples[i - 1].t, a) }
            } else if let s = begin {
                out.append((start: s.t, end: samples[i].t, distance: dist(b, s.p)))
                begin = nil
            }
        }
        return out
    }
}

/// Benchmark numbers from a saved hip path alone (no video re-analysis), for comparing attempts
/// filmed weeks apart: time from start, how direct the path was, and how often you stopped.
struct PathStats: Equatable {
    let durationMs: Int
    /// Height gained ÷ distance travelled (1 = straight up).
    let directness: Double
    /// Stops of 0.6 s or more mid-climb.
    let pauses: Int
    /// Average change of direction between samples, in degrees (lower = smoother line).
    let wobble: Double

    init?(track: HipTrack) {
        let s = track.samples
        guard s.count >= 5, let first = s.first, let last = s.last else { return nil }
        durationMs = last.timeMs - first.timeMs
        var length = 0.0
        var still: [(Int, Bool)] = [(first.timeMs, false)]
        var turns = 0.0, turnCount = 0
        for i in s.indices.dropFirst() {
            let d = TechniqueReport.dist(s[i].point, s[i - 1].point)
            length += d
            let dt = Double(max(s[i].timeMs - s[i - 1].timeMs, 1)) / 1000
            still.append((s[i].timeMs, d / dt < 0.02))
            if i >= 2, d > 0.004, TechniqueReport.dist(s[i - 2].point, s[i - 1].point) > 0.004,
               let angle = TechniqueReport.angle(s[i - 2].point, s[i - 1].point, s[i].point) {
                turns += 180 - angle
                turnCount += 1
            }
        }
        let gain = first.point.y - (s.map(\.point.y).min() ?? first.point.y)
        directness = length > 0.01 ? min(max(gain / length, 0), 1) : 0
        pauses = TechniqueReport.runs(still, minMs: 600)
            .filter { $0.lowerBound > first.timeMs + 800 && $0.upperBound < last.timeMs - 800 }
            .count
        wobble = turnCount > 0 ? turns / Double(turnCount) : 0
    }
}
