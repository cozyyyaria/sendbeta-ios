import SwiftUI
import SwiftData

/// A route photo with the beta drawn on it:
/// - Supports shared-hold sequencing (`betaPayload`): holds with split/stacked step badges (e.g. `1:LH`, `5:LF`)
///   connected in order by a dashed line.
/// - Also renders legacy `RouteMark` tags (Start / Crux / Top / notes / legacy hand & foot marks) so existing routes stay intact.
struct RoutePhotoCanvas: View {
    let image: UIImage?
    let marks: [RouteMark]
    var betaPayload: RouteBetaPayload = RouteBetaPayload(holds: [], steps: [])
    var compact = false
    var editable = false
    var tool: RouteMarkKind? = nil
    var activeLimb: LimbCode? = nil
    var onPlace: (RouteMarkKind, NormPoint) -> Void = { _, _ in }
    var onPlaceHoldStep: (NormPoint) -> Void = { _ in }
    var onTapHold: (ScannedHold) -> Void = { _ in }
    var onMoveHold: (ScannedHold, NormPoint) -> Void = { _, _ in }
    var onTapMark: (RouteMark) -> Void = { _ in }
    var onMoveMark: (RouteMark, NormPoint) -> Void = { _, _ in }

    // Drag state
    @State private var began = false
    @State private var touchedMarkID: Int?
    @State private var touchedHoldID: String?
    @State private var dragging = false
    @State private var dragPoint: NormPoint?

    var body: some View {
        GeometryReader { geo in
            let rect = imageRect(in: geo.size)
            Canvas { ctx, size in
                draw(&ctx, size: size, rect: rect)
            }
            .contentShape(Rectangle())
            .gesture(dragGesture(rect: rect), including: editable ? .all : .none)
        }
        .background(Color.ink)
    }

    private var shownMarks: [RouteMark] {
        guard dragging, let id = touchedMarkID, let p = dragPoint else { return marks }
        return marks.map { $0.id == id ? RouteMark(id: $0.id, kind: $0.kind, point: p, text: $0.text) : $0 }
    }

    private var shownHolds: [ScannedHold] {
        guard dragging, let id = touchedHoldID, let p = dragPoint else { return betaPayload.holds }
        return betaPayload.holds.map { h in
            guard h.id == id else { return h }
            var copy = h
            copy.x = p.x
            copy.y = p.y
            return copy
        }
    }

    /// Fit-centre area of the photo inside the view.
    private func imageRect(in size: CGSize) -> CGRect {
        guard let image, image.size.width > 0, image.size.height > 0 else { return CGRect(origin: .zero, size: size) }
        let scale = min(size.width / image.size.width, size.height / image.size.height)
        let w = image.size.width * scale, h = image.size.height * scale
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }

    private func toScreen(_ p: NormPoint, _ r: CGRect) -> CGPoint {
        CGPoint(x: r.minX + p.x * r.width, y: r.minY + p.y * r.height)
    }

    private func toPoint(_ location: CGPoint, _ r: CGRect) -> NormPoint {
        NormPoint(x: min(max((location.x - r.minX) / r.width, 0), 1),
                  y: min(max((location.y - r.minY) / r.height, 0), 1))
    }

    private func holdID(at location: CGPoint, _ r: CGRect) -> String? {
        betaPayload.holds.last { hold in
            let p = toScreen(NormPoint(x: hold.x, y: hold.y), r)
            return hypot(p.x - location.x, p.y - location.y) <= 28
        }?.id
    }

    private func markID(at location: CGPoint, _ r: CGRect) -> Int? {
        marks.last { mark in
            let p = toScreen(mark.point, r)
            return hypot(p.x - location.x, p.y - location.y) <= 24
        }?.id
    }

    private func dragGesture(rect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                if !began {
                    began = true
                    touchedHoldID = holdID(at: value.startLocation, rect)
                    if touchedHoldID == nil {
                        touchedMarkID = markID(at: value.startLocation, rect)
                    }
                }
                guard touchedHoldID != nil || touchedMarkID != nil else { return }
                if !dragging && hypot(value.translation.width, value.translation.height) > 8 { dragging = true }
                if dragging { dragPoint = toPoint(value.location, rect) }
            }
            .onEnded { value in
                if let hid = touchedHoldID, let hold = betaPayload.holds.first(where: { $0.id == hid }) {
                    if dragging, let p = dragPoint { onMoveHold(hold, p) } else { onTapHold(hold) }
                } else if let mid = touchedMarkID, let mark = marks.first(where: { $0.id == mid }) {
                    if dragging, let p = dragPoint { onMoveMark(mark, p) } else { onTapMark(mark) }
                } else if rect.contains(value.location) {
                    if activeLimb != nil {
                        onPlaceHoldStep(toPoint(value.location, rect))
                    } else if let tool {
                        onPlace(tool, toPoint(value.location, rect))
                    }
                }
                began = false
                touchedHoldID = nil
                touchedMarkID = nil
                dragging = false
                dragPoint = nil
            }
    }

    // MARK: Drawing

    private func draw(_ ctx: inout GraphicsContext, size: CGSize, rect: CGRect) {
        guard let image else {
            ctx.fill(Path(rect), with: .color(.ink))
            return
        }
        ctx.draw(Image(uiImage: image), in: rect)

        let r: CGFloat = compact ? 9 : 14
        let holds = shownHolds
        let holdMap = Dictionary(uniqueKeysWithValues: holds.map { ($0.id, $0) })

        // 1. Shared-hold sequence path (ordered BetaSteps)
        let orderedSteps = betaPayload.steps.sorted { $0.stepNumber < $1.stepNumber }
        if orderedSteps.count >= 2 {
            var path = Path()
            var started = false
            for step in orderedSteps {
                guard let h = holdMap[step.holdId] else { continue }
                let pt = toScreen(NormPoint(x: h.x, y: h.y), rect)
                if !started {
                    path.move(to: pt)
                    started = true
                } else {
                    path.addLine(to: pt)
                }
            }
            if started {
                var lineCtx = ctx
                lineCtx.addFilter(.shadow(color: .black.opacity(0.6), radius: 3))
                lineCtx.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 2.5, dash: [7, 6]))
            }
        }

        // 2. Scanned/manual holds reshaped to their actual hold contour + split/stacked step badges (e.g., 1:LH + 5:LF)
        for hold in holds {
            let p = toScreen(NormPoint(x: hold.x, y: hold.y), rect)
            let stepsForHold = betaPayload.steps(for: hold.id)
            let lifted = dragging && hold.id == touchedHoldID

            // Draw real hold contour silhouette underneath any step badges
            if hold.contour != nil || stepsForHold.isEmpty {
                let shape = hold.shapePath(in: rect)
                ctx.fill(shape, with: .color(Color(hex: hold.colorHex).opacity(hold.inActiveRoute ? 0.28 : 0.12)))
                ctx.stroke(shape, with: .color(hold.inActiveRoute ? Color.lime : .white.opacity(0.55)), lineWidth: hold.inActiveRoute ? 2 : 1)
            }

            if stepsForHold.isEmpty {
                continue
            } else if stepsForHold.count == 1, let step = stepsForHold.first {
                drawStepPill(ctx, at: p, step: step, compact: compact, lifted: lifted)
            } else {
                // Shared hold referenced by multiple steps: render stacked/split badges
                let pillH: CGFloat = compact ? 15 : 20
                let spacing: CGFloat = 2
                let totalH = CGFloat(stepsForHold.count) * pillH + CGFloat(stepsForHold.count - 1) * spacing
                let startY = p.y - totalH / 2 + pillH / 2
                // Small anchor dot on the hold itself
                let dot = Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8))
                ctx.fill(dot, with: .color(.white))
                ctx.stroke(dot, with: .color(.ink), lineWidth: 1.5)
                for (idx, step) in stepsForHold.enumerated() {
                    let badgePoint = CGPoint(x: p.x, y: startY + CGFloat(idx) * (pillH + spacing))
                    drawStepPill(ctx, at: badgePoint, step: step, compact: compact, lifted: lifted)
                }
            }
        }

        // 3. Legacy RouteMarks (Start / Crux / Top / notes / legacy numbered hand & foot marks)
        let marks = shownMarks
        let numbers = RouteMarks.moveNumbers(marks)

        let moves = marks.filter { $0.kind.isMove }
        if moves.count >= 2 {
            var path = Path()
            path.move(to: toScreen(moves[0].point, rect))
            for m in moves.dropFirst() { path.addLine(to: toScreen(m.point, rect)) }
            var lineCtx = ctx
            lineCtx.addFilter(.shadow(color: .black.opacity(0.6), radius: 3))
            lineCtx.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 2.5, dash: [7, 6]))
        }

        let isLifted: (RouteMark) -> Bool = { dragging && $0.id == touchedMarkID }
        let ordered = marks.filter { !isLifted($0) } + marks.filter(isLifted)
        for m in ordered {
            let p = toScreen(m.point, rect)
            let lifted = dragging && m.id == touchedMarkID
            let radius = lifted ? r * 1.3 : r
            if m.kind.isMove {
                let circle = Path(ellipseIn: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
                ctx.fill(circle, with: .color(m.kind.color))
                ctx.stroke(circle, with: .color(.ink), lineWidth: 2)
                let label = (m.kind == .foot ? "F" : "") + (numbers[m.id].map(String.init) ?? "")
                let text = ctx.resolve(Text(label).font(.system(size: radius * 0.95, weight: .heavy)).foregroundColor(.ink))
                ctx.draw(text, at: p)
            } else {
                drawTag(ctx, at: p, mark: m, r: radius, bounds: size)
            }
        }
    }

    private func drawStepPill(_ ctx: GraphicsContext, at p: CGPoint, step: BetaStep, compact: Bool, lifted: Bool) {
        let fontSize: CGFloat = compact ? 9 : (lifted ? 12 : 10.5)
        let text = ctx.resolve(
            Text(step.shortBadge)
                .font(.system(size: fontSize, weight: .heavy, design: .rounded))
                .foregroundColor(step.limb.textColor)
        )
        let textSize = text.measure(in: CGSize(width: 120, height: 30))
        let padX: CGFloat = compact ? 5 : 7
        let h: CGFloat = compact ? 15 : (lifted ? 23 : 20)
        let w = max(textSize.width + padX * 2, h)
        let pillRect = CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h)
        let pill = Path(roundedRect: pillRect, cornerRadius: h / 2)
        ctx.fill(pill, with: .color(step.limb.badgeColor))
        ctx.stroke(pill, with: .color(.ink), lineWidth: 1.8)
        ctx.draw(text, at: p)
    }

    /// Start / Crux / Top / note: a dot on the hold with a labelled tag above it.
    private func drawTag(_ ctx: GraphicsContext, at p: CGPoint, mark m: RouteMark, r: CGFloat, bounds: CGSize) {
        let dotR = r * 0.55
        let dot = Path(ellipseIn: CGRect(x: p.x - dotR, y: p.y - dotR, width: dotR * 2, height: dotR * 2))
        ctx.fill(dot, with: .color(m.kind.color))
        ctx.stroke(dot, with: .color(.white), lineWidth: 2)

        let label = m.kind == .note ? String((m.text ?? "Note").prefix(28)) : m.kind.label.uppercased()
        let textColor: Color = (m.kind == .crux || m.kind == .top) ? .ink : .white
        let text = ctx.resolve(Text(label).font(.system(size: r * 0.95, weight: .heavy)).foregroundColor(textColor))
        let textSize = text.measure(in: CGSize(width: 400, height: 100))
        let w = textSize.width + r * 1.4
        let h = r * 1.9
        var tag = CGRect(x: p.x - w / 2, y: p.y - r * 0.8 - h, width: w, height: h)
        if tag.minX < 0 { tag.origin.x = 0 }
        if tag.maxX > bounds.width { tag.origin.x = bounds.width - w }
        if tag.minY < 0 { tag.origin.y += r * 1.6 + h }
        ctx.fill(Path(roundedRect: tag, cornerRadius: h / 2), with: .color(m.kind.color))
        ctx.draw(text, at: CGPoint(x: tag.midX, y: tag.midY))
    }
}

/// Full-screen editor for a route's reference photo:
/// - Place shared-hold beta steps (`LH`, `RH`, `LF`, `RF`) with grip type, notes, and auto-cropped hold close-ups.
/// - Tap an existing hold to add another step to the SAME hold (e.g. `1:LH` then `5:LF` heel hook) or inspect its close-up.
/// - Place Start / Crux / Top / Note tags on the wall.
struct RoutePhotoEditorView: View {
    let route: Route

    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss

    @State private var image: UIImage?
    @State private var marks: [RouteMark] = []
    @State private var payload = RouteBetaPayload(holds: [], steps: [])
    @State private var history: [([RouteMark], RouteBetaPayload)] = []
    @State private var changed = false

    // Active tool: either a LimbCode for shared-hold sequencing OR a RouteMarkKind tag (Start/Crux/Top/Note)
    @State private var activeLimb: LimbCode? = .lh
    @State private var activeGrip: GripType = .crimp
    @State private var tagTool: RouteMarkKind? = nil

    @State private var selectedHold: ScannedHold?
    @State private var selectedMark: RouteMark?
    @State private var notePrompt: NotePrompt?
    @State private var noteDraft = ""
    @State private var confirmClear = false
    @State private var confirmLeave = false
    @State private var loaded = false
    @State private var watching: AppRoute?
    @State private var runningGuidedScan = false

    private enum NotePrompt {
        case add(NormPoint)
        case edit(Int)
    }

    private var totalMoveCount: Int {
        payload.steps.count + marks.filter { $0.kind.isMove }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            RoutePhotoCanvas(
                image: image,
                marks: marks,
                betaPayload: payload,
                editable: true,
                tool: tagTool,
                activeLimb: activeLimb,
                onPlace: { kind, point in placeMark(kind, point) },
                onPlaceHoldStep: { point in addNewHoldWithStep(at: point) },
                onTapHold: { hold in selectedHold = hold },
                onMoveHold: { hold, point in moveHold(hold, to: point) },
                onTapMark: { selectedMark = $0 },
                onMoveMark: { mark, point in
                    update(marks: marks.map { $0.id == mark.id ? RouteMark(id: $0.id, kind: $0.kind, point: point, text: $0.text) : $0 }, payload: payload)
                }
            )
            .frame(maxHeight: .infinity)
            bottomBar
        }
        .background(Color.ink.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .task {
            guard !loaded else { return }
            loaded = true
            marks = RouteMarks.fromJSON(route.photoMarks)
            payload = RouteBetaPayload.decode(route.betaSequenceJSON)
            image = await MediaFiles.loadPhoto(route.photoFileName, maxPixel: MediaFiles.photoMaxSide)
        }
        .sheet(item: $selectedHold) { hold in
            HoldStepsSheet(
                hold: hold,
                steps: payload.steps(for: hold.id),
                wallImage: image,
                nextStepNumber: payload.steps.count + 1,
                defaultLimb: activeLimb ?? .lh,
                defaultGrip: activeGrip,
                latestVideoAttempt: route.sortedAttempts.first { $0.videoFileName != nil },
                onWatchVideo: { attempt, ms in
                    selectedHold = nil
                    watching = .analyzerAt(attempt, ms: ms)
                },
                onAddStep: { limb, grip, note in
                    addStep(to: hold, limb: limb, grip: grip, note: note)
                },
                onDeleteStep: { step in
                    deleteStep(step)
                },
                onDeleteHold: {
                    deleteHold(hold)
                }
            )
            .presentationDetents([.medium, .large])
        }
        .confirmationDialog(title(for: selectedMark),
                            isPresented: Binding(get: { selectedMark != nil }, set: { if !$0 { selectedMark = nil } }),
                            titleVisibility: .visible,
                            presenting: selectedMark) { mark in
            if mark.kind == .note {
                Button("Edit text") {
                    noteDraft = mark.text ?? ""
                    notePrompt = .edit(mark.id)
                }
            }
            if mark.kind.isMove, let link = latestLink(for: mark) {
                Button("Watch in video (attempt #\(link.number), \(Fmt.clock(link.ms)))") {
                    watching = .analyzerAt(link.attempt, ms: link.ms)
                }
            }
            if mark.kind.isMove {
                let other: RouteMarkKind = mark.kind == .hand ? .foot : .hand
                Button("Change to \(other.label.lowercased())") {
                    update(marks: marks.map { $0.id == mark.id ? RouteMark(id: $0.id, kind: other, point: $0.point, text: $0.text) : $0 }, payload: payload)
                }
            }
            Button("Delete", role: .destructive) { update(marks: marks.filter { $0.id != mark.id }, payload: payload) }
            Button("Cancel", role: .cancel) {}
        }
        .alert(notePromptTitle,
               isPresented: Binding(get: { notePrompt != nil }, set: { if !$0 { notePrompt = nil } })) {
            TextField("e.g. heel hook here, drop knee", text: $noteDraft)
            Button("OK") { finishNote() }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Clear all markers?", isPresented: $confirmClear) {
            Button("Clear", role: .destructive) {
                update(marks: [], payload: RouteBetaPayload(holds: [], steps: []))
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You can still undo this before saving.")
        }
        .navigationDestination(item: $watching) { $0.view }
        .confirmationDialog("Save your beta sequence?", isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("Save") { save() }
            Button("Discard", role: .destructive) { dismiss() }
            Button("Keep editing", role: .cancel) {}
        }
    }

    private func latestLink(for mark: RouteMark) -> (attempt: Attempt, number: Int, ms: Int)? {
        let ordered = route.attempts.sorted { $0.createdAt < $1.createdAt }
        for (index, attempt) in ordered.enumerated().reversed() where attempt.videoFileName != nil {
            if let ms = MoveLinks.fromJSON(attempt.moveLinks)[mark.id] {
                return (attempt, index + 1, ms)
            }
        }
        return nil
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button { leave() } label: {
                Image(systemName: "chevron.left")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Color.white.opacity(0.12), in: Circle())
            }
            .accessibilityLabel("Back")
            VStack(alignment: .leading, spacing: 2) {
                Eyebrow("Shared-hold sequence", color: .lime)
                Text("\(route.name) · \(route.grade)").font(.headline).foregroundStyle(.white).lineLimit(1)
            }
            Spacer()
            Button("Save") { save() }
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Color.ink)
                .padding(.horizontal, 18)
                .padding(.vertical, 9)
                .background(Color.lime, in: Capsule())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            // Limb sequence chips (LH, RH, LF, RF) + Tag chips (Start, Crux, Top, Note)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(LimbCode.allCases) { limb in
                        Button {
                            tagTool = nil
                            activeLimb = (activeLimb == limb ? nil : limb)
                        } label: {
                            ChipLabel(text: limb.rawValue, selected: activeLimb == limb, dot: limb.badgeColor, dark: true)
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach([RouteMarkKind.start, .crux, .top, .note], id: \.self) { kind in
                        Button {
                            activeLimb = nil
                            tagTool = (tagTool == kind ? nil : kind)
                        } label: {
                            ChipLabel(text: kind.label, selected: tagTool == kind, dot: kind.color, dark: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }

            if activeLimb != nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text("Grip:")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white.opacity(0.65))
                        ForEach(GripType.allCases) { grip in
                            Button { activeGrip = grip } label: {
                                Text(grip.rawValue)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(activeGrip == grip ? Color.ink : .white.opacity(0.85))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(activeGrip == grip ? Color.lime : Color.white.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }

            HStack {
                Text("\(totalMoveCount) \(totalMoveCount == 1 ? "step" : "steps") · \(payload.holds.count) holds")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.8))
                Spacer()
                Button {
                    Task { await runGuidedMatchFromAnnotations() }
                } label: {
                    Label(runningGuidedScan ? "Matching…" : "Match Holds", systemImage: "wand.and.stars")
                }
                .disabled(runningGuidedScan || image == nil || (payload.holds.isEmpty && marks.isEmpty))
                Button {
                    if let previous = history.popLast() {
                        marks = previous.0
                        payload = previous.1
                        changed = true
                    }
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
                .disabled(history.isEmpty)
                Button {
                    if !marks.isEmpty || !payload.holds.isEmpty || !payload.steps.isEmpty { confirmClear = true }
                } label: {
                    Label("Clear", systemImage: "trash")
                }
                .disabled(marks.isEmpty && payload.holds.isEmpty && payload.steps.isEmpty)
            }
            .font(.subheadline.weight(.semibold))
            .tint(.lime)
            .padding(.horizontal, 16)

            Text(activeLimb != nil
                 ? "Tap wall to place \(activeLimb!.rawValue) (\(activeGrip.rawValue)). Tap an existing hold to stack another move or view its close-up."
                 : tagTool != nil
                 ? "Tap wall to place: \(tagTool!.label.lowercased()). Drag any pin to move it."
                 : "Pick LH/RH/LF/RF or a tag above, or tap any hold to inspect its close-up & steps.")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.6))
                .padding(.horizontal, 16)
        }
        .padding(.vertical, 12)
        .background(Color.ink)
    }

    // MARK: Shared-hold mutations

    private func addNewHoldWithStep(at point: NormPoint) {
        guard let limb = activeLimb else { return }
        let hold = ScannedHold(
            id: "hold-\(UUID().uuidString.prefix(8))",
            x: point.x,
            y: point.y,
            w: 0.06,
            h: 0.06,
            colorName: "Route",
            colorHex: 0xD9FF52,
            holdType: activeGrip.rawValue,
            confidence: 1.0,
            isManual: true,
            inActiveRoute: true
        )
        var nextPayload = payload
        nextPayload.holds.append(hold)
        let cropName = image.flatMap { HoldCropper.cropAndStore(from: $0, hold: hold) }
        let step = BetaStep(
            stepNumber: nextPayload.steps.count + 1,
            holdId: hold.id,
            limb: limb,
            gripType: activeGrip,
            note: nil,
            closeUpFileName: cropName
        )
        nextPayload.steps.append(step)
        update(marks: marks, payload: nextPayload)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func addStep(to hold: ScannedHold, limb: LimbCode, grip: GripType, note: String?) {
        var nextPayload = payload
        let existingCrop = nextPayload.steps(for: hold.id).compactMap(\.closeUpFileName).first
        let cropName = existingCrop ?? image.flatMap { HoldCropper.cropAndStore(from: $0, hold: hold) }
        let step = BetaStep(
            stepNumber: nextPayload.steps.count + 1,
            holdId: hold.id,
            limb: limb,
            gripType: grip,
            note: note?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true ? nil : note,
            closeUpFileName: cropName
        )
        nextPayload.steps.append(step)
        update(marks: marks, payload: nextPayload)
    }

    private func deleteStep(_ step: BetaStep) {
        var nextPayload = payload
        nextPayload.steps.removeAll { $0.id == step.id }
        nextPayload.renumberSteps()
        update(marks: marks, payload: nextPayload)
    }

    private func deleteHold(_ hold: ScannedHold) {
        var nextPayload = payload
        nextPayload.holds.removeAll { $0.id == hold.id }
        nextPayload.steps.removeAll { $0.holdId == hold.id }
        nextPayload.renumberSteps()
        update(marks: marks, payload: nextPayload)
    }

    private func moveHold(_ hold: ScannedHold, to point: NormPoint) {
        var nextPayload = payload
        nextPayload.holds = nextPayload.holds.map { h in
            guard h.id == hold.id else { return h }
            var copy = h
            copy.x = point.x
            copy.y = point.y
            return copy
        }
        update(marks: marks, payload: nextPayload)
    }

    /// Uses the user's annotated holds & Start/Crux/Top marks as seeds to trace exact hold contours
    /// and find all other matching-color holds on this route photo.
    private func runGuidedMatchFromAnnotations() async {
        guard let image else { return }
        let holdSeeds = payload.holds.map { NormPoint(x: $0.x, y: $0.y) }
        let markSeeds = marks.map(\.point)
        let seeds = holdSeeds + markSeeds
        guard !seeds.isEmpty else { return }

        runningGuidedScan = true
        let result = await AutoWallDetector.detectGuided(in: image, seedPoints: seeds, cmPerNormUnit: payload.cmPerNormUnit)
        runningGuidedScan = false

        var nextPayload = payload
        // Reshape existing holds with newly traced contours and append newly discovered matching holds
        for detected in result.holds {
            if let existingIdx = nextPayload.holds.firstIndex(where: { hypot($0.x - detected.x, $0.y - detected.y) <= 0.055 }) {
                nextPayload.holds[existingIdx].contour = detected.contour
                nextPayload.holds[existingIdx].colorHex = detected.colorHex
                nextPayload.holds[existingIdx].colorName = detected.colorName
            } else {
                nextPayload.holds.append(detected)
            }
        }
        update(marks: marks, payload: nextPayload)
        Toast.show("Matched \(result.holds.count) holds from your annotations")
    }

    // MARK: Legacy tag mutations

    private func title(for mark: RouteMark?) -> String {
        guard let mark else { return "" }
        if let number = RouteMarks.moveNumbers(marks)[mark.id] { return "\(mark.kind.label) · move \(number)" }
        if mark.kind == .note { return "Note: \(mark.text ?? "")" }
        return mark.kind.label
    }

    private var notePromptTitle: String {
        if case .edit = notePrompt { return "Edit note" }
        return "Add a note"
    }

    private func placeMark(_ kind: RouteMarkKind, _ point: NormPoint) {
        if kind == .note {
            noteDraft = ""
            notePrompt = .add(point)
        } else {
            addMark(kind, point, nil)
        }
    }

    private func finishNote() {
        let text = noteDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let prompt = notePrompt else { return }
        switch prompt {
        case .add(let point):
            addMark(.note, point, text)
        case .edit(let id):
            update(marks: marks.map { $0.id == id ? RouteMark(id: $0.id, kind: $0.kind, point: $0.point, text: text) : $0 }, payload: payload)
        }
    }

    private func addMark(_ kind: RouteMarkKind, _ point: NormPoint, _ text: String?) {
        let id = (marks.map(\.id).max() ?? 0) + 1
        let kept = kind.single ? marks.filter { $0.kind != kind } : marks
        update(marks: kept + [RouteMark(id: id, kind: kind, point: point, text: text)], payload: payload)
    }

    private func update(marks newMarks: [RouteMark], payload newPayload: RouteBetaPayload) {
        history.append((marks, payload))
        if history.count > 50 { history.removeFirst() }
        marks = newMarks
        payload = newPayload
        changed = true
    }

    private func save() {
        route.photoMarks = RouteMarks.toJSON(marks)
        route.betaSequenceJSON = payload.encode()
        try? ctx.save()
        Toast.show("Beta sequence saved")
        changed = false
        dismiss()
    }

    private func leave() {
        if changed { confirmLeave = true } else { dismiss() }
    }
}

/// Sheet for inspecting a hold's auto-cropped close-up and adding/removing multiple shared steps on that hold.
private struct HoldStepsSheet: View {
    let hold: ScannedHold
    let steps: [BetaStep]
    let wallImage: UIImage?
    let nextStepNumber: Int
    let defaultLimb: LimbCode
    let defaultGrip: GripType
    var latestVideoAttempt: Attempt? = nil
    var onWatchVideo: (Attempt, Int) -> Void = { _, _ in }
    var onAddStep: (LimbCode, GripType, String?) -> Void
    var onDeleteStep: (BetaStep) -> Void
    var onDeleteHold: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var limb: LimbCode = .lh
    @State private var grip: GripType = .crimp
    @State private var note = ""
    @State private var closeUp: UIImage?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let closeUp {
                        HStack(spacing: 14) {
                            Image(uiImage: closeUp)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 96, height: 96)
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.line, lineWidth: 1))
                            VStack(alignment: .leading, spacing: 4) {
                                Eyebrow("Hold close-up")
                                Text(hold.holdType).font(.headline).foregroundStyle(Color.ink)
                                Text(steps.isEmpty ? "No steps assigned yet" : "\(steps.count) \(steps.count == 1 ? "step uses" : "steps share") this hold")
                                    .font(.caption).foregroundStyle(Color.muted)
                            }
                            Spacer()
                        }
                        .card()
                    }

                    if !steps.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Eyebrow("Steps on this hold")
                            ForEach(steps) { step in
                                HStack(spacing: 10) {
                                    Text(step.shortBadge)
                                        .font(.caption.weight(.heavy))
                                        .foregroundStyle(step.limb.textColor)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(step.limb.badgeColor, in: Capsule())
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(step.limb.label) · \(step.gripType.rawValue)")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(Color.ink)
                                        if let dir = step.moveDirection {
                                            let reachStr = step.reachCm.map { " · \(Int($0.rounded())) cm" } ?? ""
                                            Text("\(dir)\(reachStr)")
                                                .font(.caption2.weight(.bold))
                                                .foregroundStyle(Color.sbGreen)
                                        }
                                        if let note = step.note, !note.isEmpty {
                                            Text(note).font(.caption).foregroundStyle(Color.muted)
                                        }
                                        if let t = step.linkedVideoTimeMs, let attempt = latestVideoAttempt {
                                            Button {
                                                onWatchVideo(attempt, t)
                                            } label: {
                                                Label("Watch in video · \(Fmt.clock(t))", systemImage: "play.circle.fill")
                                                    .font(.caption.weight(.bold))
                                                    .foregroundStyle(Color.sbGreen)
                                            }
                                            .buttonStyle(.plain)
                                            .padding(.top, 2)
                                        }
                                    }
                                    Spacer()
                                    Button(role: .destructive) {
                                        onDeleteStep(step)
                                        dismiss()
                                    } label: {
                                        Image(systemName: "trash").foregroundStyle(Color.danger)
                                    }
                                    .buttonStyle(.plain)
                                }
                                Divider()
                            }
                        }
                        .card()
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Eyebrow("Add step #\(nextStepNumber) to this hold")
                        Picker("Limb", selection: $limb) {
                            ForEach(LimbCode.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)

                        Picker("Grip type", selection: $grip) {
                            ForEach(GripType.allCases) { Text($0.rawValue).tag($0) }
                        }

                        TextField("Micro-note (e.g. bump to thumb catch, match heel)", text: $note)
                            .padding(10)
                            .background(Color.paper, in: RoundedRectangle(cornerRadius: 10))

                        Button("Add Step #\(nextStepNumber) (\(limb.rawValue))") {
                            onAddStep(limb, grip, note)
                            dismiss()
                        }
                        .buttonStyle(PrimaryButtonStyle(compact: true))
                    }
                    .card()

                    Button(role: .destructive) {
                        onDeleteHold()
                        dismiss()
                    } label: {
                        Label("Remove hold & its steps", systemImage: "trash")
                    }
                    .buttonStyle(OutlineButtonStyle(compact: true))
                }
                .padding(16)
            }
            .background(Color.paper)
            .navigationTitle("Hold Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
            .onAppear {
                limb = defaultLimb
                grip = defaultGrip
                if let savedName = steps.compactMap(\.closeUpFileName).first,
                   let img = MediaFiles.loadHoldCrop(savedName) {
                    closeUp = img
                } else if let wallImage {
                    closeUp = HoldCropper.cropCloseUp(from: wallImage, hold: hold)
                }
            }
        }
    }
}
