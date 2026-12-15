import SwiftUI

/// Who the review is for. Changes how much the Technique card says and how it says it.
enum CoachMode: String, CaseIterable, Identifiable {
    /// Kids and newer climbers: one cheer, one visual cue, the triangle on the video.
    case kids
    /// A coached adult session: effort vs mechanics, over-gripping, feet first, before/after.
    case coached
    /// Self-coaching: joint angles, the moment you came off, drill checks, every move found.
    case solo

    var id: String { rawValue }
    var label: String {
        switch self {
        case .kids: "Kids & new"
        case .coached: "Coached"
        case .solo: "Self-coach"
        }
    }
}

/// Technique read from the skeleton, presented for the chosen coaching style.
struct TechniqueCard: View {
    let model: AnalyzerModel
    @Binding var showStance: Bool
    @AppStorage("coachMode") private var modeRaw = CoachMode.solo.rawValue
    @AppStorage("techniqueDrill") private var drillRaw = TechniqueReport.Drill.straightArms.rawValue

    private var mode: CoachMode { CoachMode(rawValue: modeRaw) ?? .solo }
    private var drill: TechniqueReport.Drill { TechniqueReport.Drill(rawValue: drillRaw) ?? .straightArms }
    private var routeTags: [String] { model.linkRoute?.tagList ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Eyebrow("Technique")
            Picker("Coaching style", selection: $modeRaw) {
                ForEach(CoachMode.allCases) { Text($0.label).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)

            Toggle(isOn: $showStance) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Show the triangle").font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
                    Text("Feet and hips on the video: green when your hips sit between your feet.")
                        .font(.caption).foregroundStyle(Color.muted)
                }
            }
            .tint(.limeDark)

            if let t = model.technique {
                if let coaching = model.coaching, !coaching.topTakeaways.isEmpty {
                    contextualTakeawaysSection(coaching)
                }
                switch mode {
                case .kids: kids(t)
                case .coached: coached(t)
                case .solo: solo(t)
                }
                Text("Read from a 2D skeleton: it can't see edging vs smearing, toe hooks, grip type (crimp, sloper, side pull vs gaston, undercling, layback), or how close your hips are to the wall. Film from the side or 45° behind for the best read.")
                    .font(.caption2)
                    .foregroundStyle(Color.muted)
            } else {
                Text(model.hasVideo ? "Appears when the analysis finishes." : "Import a video to see flags, drop knees, straight arms and quiet feet.")
                    .font(.subheadline)
                    .foregroundStyle(Color.muted)
            }
        }
        .card()
        .onChange(of: modeRaw) { _, raw in
            // Kids learn from the shape: turn the triangle on for them
            if raw == CoachMode.kids.rawValue { showStance = true }
        }
    }

    // MARK: Contextual Coaching (Idle Bent-Arm Time, Context-Aware CoM, Verified Fall)

    @ViewBuilder
    private func contextualTakeawaysSection(_ report: ContextualCoachingReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Top coaching moments").font(.headline).foregroundStyle(Color.ink)
                Spacer()
                Text(String(format: "Idle bent-arm: %.1fs", report.idleBentArmSeconds))
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(report.idleBentArmSeconds >= 2.0 ? Color.coral : Color.sbGreen)
            }
            ForEach(report.topTakeaways) { item in
                let accent: Color = switch item.severity {
                case .tip: .gold
                case .strong: .sbGreen
                case .fall: .coral
                }
                Button { model.jump(to: item.timeMs) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Circle().fill(accent).frame(width: 8, height: 8)
                            Text(item.phase.rawValue.uppercased())
                                .font(.caption2.weight(.heavy))
                                .foregroundStyle(Color.muted)
                            Spacer()
                            Text(Fmt.clock(item.timeMs))
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(Color.ink)
                        }
                        Text(item.headline)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.ink)
                            .multilineTextAlignment(.leading)
                        Text(item.why)
                            .font(.caption)
                            .foregroundStyle(Color.muted)
                            .multilineTextAlignment(.leading)
                        if let suppressed = item.suppressedWarning {
                            Text(suppressed)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.sbGreen)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Kids & beginners: one cheer, one cue

    @ViewBuilder
    private func kids(_ t: TechniqueReport) -> some View {
        let feedback = t.kidsFeedback()
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "star.fill").font(.title2).foregroundStyle(Color.gold)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Superhero moment").font(.headline).foregroundStyle(Color.ink)
                    Text(feedback.praise).font(.subheadline).foregroundStyle(Color.ink)
                    if let best = t.highlights(max: 1).first {
                        Button { model.jump(to: best.midMs) } label: {
                            Label("Freeze the pose · \(Fmt.clock(best.midMs))", systemImage: "pause.circle.fill")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.ink)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(Color.lime, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.gold.opacity(0.15), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "eye.fill").font(.title3).foregroundStyle(Color.limeDark)
                VStack(alignment: .leading, spacing: 4) {
                    Text("One thing to try").font(.headline).foregroundStyle(Color.ink)
                    Text(feedback.cue).font(.subheadline).foregroundStyle(Color.ink)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            Text("Keep it short: show the pose, give one cue, back on the wall.")
                .font(.caption)
                .foregroundStyle(Color.muted)
        }
    }

    // MARK: Coached session: effort vs mechanics

    @ViewBuilder
    private func coached(_ t: TechniqueReport) -> some View {
        HStack(spacing: 8) {
            TechniqueStat(value: t.straightArms.map { "\(Int($0 * 100))%" } ?? "–", caption: "straight arms")
            TechniqueStat(value: Fmt.seconds(t.overGripMs), caption: "over-gripping", tint: t.overGripMs >= 3000 ? .coral : .ink)
            TechniqueStat(value: t.handMoves > 0 ? "\(t.feetFirstMoves)/\(t.handMoves)" : "–", caption: "feet first")
            TechniqueStat(value: t.flow.map { "\(Int($0 * 100))%" } ?? "–", caption: "flow")
        }

        let grips = t.events.filter { $0.kind == .overGrip }
        if !grips.isEmpty {
            section("Over-gripping audit", subtitle: "Still on bent arms while deciding where to put your feet. Tap to see each one.") {
                ForEach(grips) { event in
                    eventRow(event, detail: Fmt.seconds(event.endMs - event.startMs))
                }
            }
        }

        let tips = t.tips(routeTags: routeTags)
        if let fix = tips.first {
            section("Fix one thing", subtitle: nil) {
                bullet(fix, color: .coral)
            }
        }
        if tips.count > 1 {
            section("Also seen", subtitle: nil) {
                ForEach(tips.dropFirst(), id: \.self) { bullet($0, color: .limeDark) }
            }
        }

        section("Before & after", subtitle: nil) {
            Text("Climb a 4–6 move problem, give one adjustment (e.g. \"hips over your right foot before reaching\"), film the second go, then compare the two: watch the hip line smooth out.")
                .font(.subheadline)
                .foregroundStyle(Color.ink)
            if let route = model.savedAttempt?.route, route.attempts.filter({ $0.videoFileName != nil }).count >= 2 {
                NavigationLink(value: AppRoute.compare(route)) {
                    Label("Compare attempts side by side", systemImage: "rectangle.split.2x1")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Color.ink)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.lime, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            Text("Peer review: partners film each other from 45° behind on a warm-up, then spend two minutes spotting one thing to clean up (noisy foot swaps, sagging hips).")
                .font(.caption)
                .foregroundStyle(Color.muted)
        }
    }

    // MARK: Self-coaching: angles, the crux, drills

    @ViewBuilder
    private func solo(_ t: TechniqueReport) -> some View {
        HStack(spacing: 8) {
            TechniqueStat(value: t.straightArms.map { "\(Int($0 * 100))%" } ?? "–", caption: "straight arms")
            TechniqueStat(value: "\(Int(t.hipsTurned * 100))%", caption: "hips turned")
            TechniqueStat(value: "\(t.footReadjusts)", caption: "foot re-adjusts", tint: t.footReadjusts >= 3 ? .coral : .ink)
            TechniqueStat(value: t.flow.map { "\(Int($0 * 100))%" } ?? "–", caption: "flow")
        }

        if let fall = model.insights?.fallTimeMs, let snap = t.snapshot(at: fall) {
            section("The moment you came off", subtitle: "Where your body was at \(Fmt.clock(snap.timeMs)). Compare it with the same move on a send.") {
                ForEach(crux(snap), id: \.self) { bullet($0, color: .coral) }
                Button { model.jump(to: snap.timeMs) } label: {
                    Label("Freeze that frame", systemImage: "pause.circle.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Color.ink)
                }
                .buttonStyle(.plain)
            }
        }

        section("Drill check", subtitle: "Did you really do the drill? Pick it and record a lap.") {
            Picker("Drill", selection: $drillRaw) {
                ForEach(TechniqueReport.Drill.allCases) { Text($0.rawValue).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            let result = t.verify(drill)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: result.passed ? "checkmark.seal.fill" : "xmark.seal.fill")
                    .foregroundStyle(result.passed ? Color.sbGreen : Color.coral)
                Text(result.headline).font(.subheadline).foregroundStyle(Color.ink)
            }
            ForEach(result.slips.prefix(5)) { eventRow($0, detail: nil) }
        }

        if !t.moves.isEmpty {
            section("Moves spotted", subtitle: "Tap one to see it.") {
                ForEach(t.moves.prefix(8)) { eventRow($0, detail: nil) }
            }
        }

        section("Try next", subtitle: nil) {
            ForEach(t.tips(routeTags: routeTags), id: \.self) { bullet($0, color: .limeDark) }
        }

        Text("Benchmark: pick one moderately hard problem at the start of the month and film it; film it again four weeks later and compare the two for a smoother line and fewer pauses.")
            .font(.caption)
            .foregroundStyle(Color.muted)
    }

    private func crux(_ s: TechniqueReport.Snapshot) -> [String] {
        var lines: [String] = []
        if let off = s.hipOffset {
            let amount = abs(off)
            if amount < 0.3 {
                lines.append("Hips were over your feet: balance wasn't the problem here, look at grip or reach.")
            } else {
                let way = off > 0 ? "right" : "left"
                lines.append("Hips were \(String(format: "%.1f", amount)) torso lengths to the \(way) of your feet (as seen in the video). Shift them over your foot before the move.")
            }
        }
        let elbows = [s.leftElbow, s.rightElbow].compactMap { $0 }
        if let bentMost = elbows.min() {
            lines.append(bentMost < 110 ? "Arms were bent (\(Int(bentMost))°): you were pulling, not hanging, when it went."
                         : "Arms were fairly straight (\(Int(bentMost))°+ at the elbow).")
        }
        let knees = [s.leftKnee, s.rightKnee].compactMap { $0 }
        if let deepest = knees.min() {
            lines.append(deepest < 90 ? "A knee was deeply bent (\(Int(deepest))°): you may have had more leg drive to use."
                         : "Legs were fairly extended (\(Int(deepest))°+ at the knee).")
        }
        lines.append(s.turned ? "Your body was turned side-on (hip in)." : "Your body was square to the wall: a hip turn could add reach.")
        return lines
    }

    // MARK: Pieces

    private func section<Content: View>(_ title: String, subtitle: String?, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).foregroundStyle(Color.ink)
            if let subtitle { Text(subtitle).font(.caption).foregroundStyle(Color.muted) }
            content()
        }
    }

    private func bullet(_ text: String, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(.subheadline).foregroundStyle(Color.ink)
        }
    }

    private func eventRow(_ event: TechniqueReport.Event, detail: String?) -> some View {
        Button { model.jump(to: event.kind.isHabit ? event.startMs : event.midMs) } label: {
            HStack {
                Text(Fmt.clock(event.startMs))
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(Color.ink)
                    .frame(width: 44, alignment: .leading)
                Text(event.title).font(.subheadline).foregroundStyle(Color.ink)
                Spacer()
                if let detail { Text(detail).font(.caption).foregroundStyle(Color.muted) }
                Image(systemName: "play.circle").foregroundStyle(Color.muted)
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 10)
            .background(Color.paper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

private struct TechniqueStat: View {
    let value: String
    let caption: String
    var tint: Color = .ink

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(.title3, design: .rounded).weight(.heavy))
                .foregroundStyle(tint)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Text(caption)
                .font(.caption2)
                .foregroundStyle(Color.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
