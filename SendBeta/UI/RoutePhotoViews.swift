import SwiftUI
import SwiftData

enum HoldDrawTool: String, CaseIterable, Identifiable {
    case wand = "Tap Hold"
    case lasso = "Draw"
    case circle = "Circle"
    var id: String { rawValue }
}

/// A route photo with interactive hold outlines & beta drawn on a native SwiftUI Canvas:
/// - Renders exact hold polygon contours (`ScannedHold.shapePath`) with Crux-style crisp white outlines
///   (Start = green double ring, Hand = crisp white, Foot = blue, Finish = coral double ring) and sequence numbers.
/// - Supports Crux-style single-hold Magic Wand tap, Freehand Lasso trace, and Tap/Drag Circle stamping.
/// - Supports background wall dimming (`dimBackground`) so active route holds pop at 100% brightness.
/// - Uses true polygon hit-testing (`hold.contains(screenPoint:in:)`) with smooth pinch-to-zoom & pan.
struct RoutePhotoCanvas: View {
    let image: UIImage?
    let marks: [RouteMark]
    var betaPayload: RouteBetaPayload = RouteBetaPayload(holds: [], steps: [])
    var compact = false
    var editable = false
    var dimBackground = false
    var showInactiveMasks = false
    var allowZoom = false
    var drawTool: HoldDrawTool = .wand
    var tool: RouteMarkKind? = nil
    var activeRole: HoldRole? = nil
    var activeLimb: LimbCode? = nil
    var onPlace: (RouteMarkKind, NormPoint) -> Void = { _, _ in }
    var onPlaceRoleHold: (HoldRole, NormPoint) -> Void = { _, _ in }
    var onFinishLasso: ([NormPoint]) -> Void = { _ in }
    var onFinishCircle: (NormPoint, Double, Double) -> Void = { _, _, _ in }
    var onPlaceHoldStep: (NormPoint) -> Void = { _ in }
    var onTapHold: (ScannedHold) -> Void = { _ in }
    var onMoveHold: (ScannedHold, NormPoint) -> Void = { _, _ in }
    var onTapMark: (RouteMark) -> Void = { _ in }
    var onMoveMark: (RouteMark, NormPoint) -> Void = { _, _ in }

    // Drag / Freehand / Circle state
    @State private var began = false
    @State private var touchedMarkID: Int?
    @State private var touchedHoldID: String?
    @State private var dragging = false
    @State private var dragPoint: NormPoint?
    @State private var lassoPoints: [NormPoint] = []
    @State private var circleCenter: NormPoint?
    @State private var circleRadiusScreen: CGFloat = 0

    // Zoom & pan state (enabled when allowZoom == true)
    @State private var zoom: CGFloat = 1
    @State private var zoomAtStart: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var offsetAtStart: CGSize = .zero
    @State private var pinching = false
    @State private var panning = false

    private static let maxZoom: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let base = imageRect(in: size)
            let rect = allowZoom ? zoomed(base, in: size) : base

            ZStack(alignment: .topTrailing) {
                Canvas { ctx, canvasSize in
                    draw(&ctx, size: canvasSize, rect: rect)
                }
                .contentShape(Rectangle())
                .gesture(
                    allowZoom
                        ? AnyGesture(pinchGesture(base: base, size: size).simultaneously(with: interactionGesture(base: base, rect: rect, size: size)).map { _ in () })
                        : AnyGesture(interactionGesture(base: base, rect: rect, size: size).map { _ in () }),
                    including: editable ? .all : .none
                )
                .onTapGesture(count: 2) {
                    guard allowZoom else { return }
                    withAnimation(.easeInOut(duration: 0.22)) {
                        if zoom > 1.05 {
                            resetZoom()
                        } else {
                            zoom = 2.5
                            zoomAtStart = 2.5
                        }
                    }
                }

                if allowZoom && zoom > 1.05 {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { resetZoom() }
                    } label: {
                        Text(String(format: "%.1f× · Reset", zoom))
                            .font(.caption2.weight(.heavy).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    .padding(10)
                }
            }
            .clipped()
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
            copy.translate(to: p)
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

    private func zoomed(_ base: CGRect, in size: CGSize) -> CGRect {
        let w = base.width * zoom, h = base.height * zoom
        let cx = size.width / 2 + (base.midX - size.width / 2) * zoom + offset.width
        let cy = size.height / 2 + (base.midY - size.height / 2) * zoom + offset.height
        return CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
    }

    private func clamped(_ o: CGSize, zoom z: CGFloat, base: CGRect, size: CGSize) -> CGSize {
        let maxX = max(0, (base.width * z - size.width) / 2)
        let maxY = max(0, (base.height * z - size.height) / 2)
        return CGSize(width: min(max(o.width, -maxX), maxX), height: min(max(o.height, -maxY), maxY))
    }

    private func resetZoom() {
        zoom = 1
        zoomAtStart = 1
        offset = .zero
        offsetAtStart = .zero
    }

    private func toScreen(_ p: NormPoint, _ r: CGRect) -> CGPoint {
        CGPoint(x: r.minX + p.x * r.width, y: r.minY + p.y * r.height)
    }

    private func toPoint(_ location: CGPoint, _ r: CGRect) -> NormPoint {
        NormPoint(x: min(max((location.x - r.minX) / max(r.width, 1), 0), 1),
                  y: min(max((location.y - r.minY) / max(r.height, 1), 0), 1))
    }

    /// True polygon hit-testing (`shapePath(in:).contains(location)`) first, active holds prioritized.
    private func holdID(at location: CGPoint, _ r: CGRect) -> String? {
        let active = betaPayload.holds.filter(\.inActiveRoute)
        let inactive = betaPayload.holds.filter { !$0.inActiveRoute }
        if let hit = active.last(where: { $0.contains(screenPoint: location, in: r, fallbackRadius: 20) }) {
            return hit.id
        }
        if let hit = inactive.last(where: { $0.contains(screenPoint: location, in: r, fallbackRadius: 16) }) {
            return hit.id
        }
        return nil
    }

    private func markID(at location: CGPoint, _ r: CGRect) -> Int? {
        marks.last { mark in
            let p = toScreen(mark.point, r)
            return hypot(p.x - location.x, p.y - location.y) <= 24
        }?.id
    }

    private func pinchGesture(base: CGRect, size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                pinching = true
                let z = min(max(zoomAtStart * value.magnification, 1), Self.maxZoom)
                let anchor = CGPoint(x: value.startLocation.x - size.width / 2, y: value.startLocation.y - size.height / 2)
                let ratio = z / max(zoomAtStart, 0.01)
                let o = CGSize(
                    width: anchor.x - (anchor.x - offsetAtStart.width) * ratio,
                    height: anchor.y - (anchor.y - offsetAtStart.height) * ratio
                )
                zoom = z
                offset = clamped(o, zoom: z, base: base, size: size)
            }
            .onEnded { _ in
                pinching = false
                zoomAtStart = zoom
                offsetAtStart = offset
                if zoom < 1.05 { resetZoom() }
            }
    }

    private func interactionGesture(base: CGRect, rect: CGRect, size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                guard !pinching else { return }

                // Freehand Lasso drawing mode (Crux trace-around-hold)
                if activeRole != nil && drawTool == .lasso {
                    guard rect.contains(value.location) else { return }
                    let pt = toPoint(value.location, rect)
                    if let last = lassoPoints.last {
                        let lastScr = toScreen(last, rect)
                        if hypot(value.location.x - lastScr.x, value.location.y - lastScr.y) >= 4 {
                            lassoPoints.append(pt)
                        }
                    } else {
                        lassoPoints = [pt]
                    }
                    return
                }

                // Circle Stamp mode (tap for quick foot chip or drag outward to exact diameter)
                if activeRole != nil && drawTool == .circle {
                    if !began {
                        began = true
                        touchedHoldID = holdID(at: value.startLocation, rect)
                        if touchedHoldID == nil, rect.contains(value.startLocation) {
                            circleCenter = toPoint(value.startLocation, rect)
                            circleRadiusScreen = 0
                        }
                    }
                    if touchedHoldID != nil {
                        let dist = hypot(value.translation.width, value.translation.height)
                        if !dragging && dist > 10 { dragging = true }
                        if dragging { dragPoint = toPoint(value.location, rect) }
                    } else if let c = circleCenter {
                        let cScr = toScreen(c, rect)
                        circleRadiusScreen = hypot(value.location.x - cScr.x, value.location.y - cScr.y)
                    }
                    return
                }

                // Default Magic Wand / Limbs / Inspect mode
                if !began {
                    began = true
                    touchedHoldID = holdID(at: value.startLocation, rect)
                    if touchedHoldID == nil {
                        touchedMarkID = markID(at: value.startLocation, rect)
                    }
                }
                let dist = hypot(value.translation.width, value.translation.height)
                if touchedHoldID != nil || touchedMarkID != nil {
                    if !dragging && dist > 10 { dragging = true }
                    if dragging { dragPoint = toPoint(value.location, rect) }
                } else if allowZoom && zoom > 1.02 && dist > 6 {
                    panning = true
                    let o = CGSize(
                        width: offsetAtStart.width + value.translation.width,
                        height: offsetAtStart.height + value.translation.height
                    )
                    offset = clamped(o, zoom: zoom, base: base, size: size)
                }
            }
            .onEnded { value in
                defer {
                    began = false
                    touchedHoldID = nil
                    touchedMarkID = nil
                    dragging = false
                    dragPoint = nil
                    lassoPoints = []
                    circleCenter = nil
                    circleRadiusScreen = 0
                    if panning {
                        offsetAtStart = offset
                        panning = false
                    }
                }
                guard !pinching, !panning else { return }

                // Complete Freehand Lasso loop
                if activeRole != nil && drawTool == .lasso {
                    if lassoPoints.count >= 5 {
                        onFinishLasso(lassoPoints)
                    } else if let hid = holdID(at: value.location, rect),
                              let hold = betaPayload.holds.first(where: { $0.id == hid }) {
                        onTapHold(hold)
                    }
                    return
                }

                // Complete Circle Stamp (either tap-to-stamp or drag-to-size)
                if activeRole != nil && drawTool == .circle {
                    if let hid = touchedHoldID, let hold = betaPayload.holds.first(where: { $0.id == hid }) {
                        if dragging, let p = dragPoint { onMoveHold(hold, p) } else { onTapHold(hold) }
                    } else if let center = circleCenter {
                        let minSide = min(rect.width, rect.height)
                        let defaultR = minSide * (activeRole == .foot ? 0.022 : 0.030)
                        let rScr = circleRadiusScreen >= 8 ? circleRadiusScreen : defaultR
                        let rx = Double(rScr / max(rect.width, 1))
                        let ry = Double(rScr / max(rect.height, 1))
                        onFinishCircle(center, rx, ry)
                    }
                    return
                }

                if let hid = touchedHoldID, let hold = betaPayload.holds.first(where: { $0.id == hid }) {
                    if dragging, let p = dragPoint { onMoveHold(hold, p) } else { onTapHold(hold) }
                } else if let mid = touchedMarkID, let mark = marks.first(where: { $0.id == mid }) {
                    if dragging, let p = dragPoint { onMoveMark(mark, p) } else { onTapMark(mark) }
                } else if rect.contains(value.location) {
                    let pt = toPoint(value.location, rect)
                    if let role = activeRole {
                        onPlaceRoleHold(role, pt)
                    } else if activeLimb != nil {
                        onPlaceHoldStep(pt)
                    } else if let tool {
                        onPlace(tool, pt)
                    }
                }
            }
    }

    // MARK: Drawing

    private func draw(_ ctx: inout GraphicsContext, size: CGSize, rect: CGRect) {
        guard let image else {
            ctx.fill(Path(rect), with: .color(.ink))
            return
        }
        let swiftImg = Image(uiImage: image)
        ctx.draw(swiftImg, in: rect)

        let r: CGFloat = compact ? 9 : 14
        let holds = shownHolds
        let activeHolds = holds.filter(\.inActiveRoute)
        let inactiveHolds = holds.filter { !$0.inActiveRoute }
        let holdMap = Dictionary(uniqueKeysWithValues: holds.map { ($0.id, $0) })

        // Background wall dimming (Crux spotlight effect): gently dim the gym (~44%)
        // so active holds shine through at 100% original crisp brightness.
        if dimBackground && !activeHolds.isEmpty {
            ctx.fill(Path(rect), with: .color(.black.opacity(0.44)))
            for hold in activeHolds {
                var clipped = ctx
                clipped.clip(to: hold.shapePath(in: rect))
                clipped.draw(swiftImg, in: rect)
            }
        }

        // 1. Sequence progression lines (ordered BetaSteps OR explicitly numbered holds)
        let orderedSteps = betaPayload.steps.sorted { $0.stepNumber < $1.stepNumber }
        if orderedSteps.count >= 2 {
            var path = Path()
            var started = false
            for step in orderedSteps {
                guard let h = holdMap[step.holdId] else { continue }
                let pt = toScreen(NormPoint(x: h.x, y: h.y), rect)
                if !started { path.move(to: pt); started = true } else { path.addLine(to: pt) }
            }
            if started {
                var lineCtx = ctx
                lineCtx.addFilter(.shadow(color: .black.opacity(0.65), radius: 3))
                lineCtx.stroke(path, with: .color(.white.opacity(0.92)), style: StrokeStyle(lineWidth: 2.2, dash: [7, 6]))
            }
        } else {
            let numbered = activeHolds.filter { $0.sequenceNumber != nil }.sorted { ($0.sequenceNumber ?? 0) < ($1.sequenceNumber ?? 0) }
            if numbered.count >= 2 {
                var path = Path()
                path.move(to: toScreen(NormPoint(x: numbered[0].x, y: numbered[0].y), rect))
                for h in numbered.dropFirst() {
                    path.addLine(to: toScreen(NormPoint(x: h.x, y: h.y), rect))
                }
                var lineCtx = ctx
                lineCtx.addFilter(.shadow(color: .black.opacity(0.65), radius: 3))
                lineCtx.stroke(path, with: .color(.white.opacity(0.85)), style: StrokeStyle(lineWidth: 2.0, dash: [6, 5]))
            }
        }

        // 2a. Inactive pre-cut AI masks (invisible by default just like Crux; shown subtly only when "Peek AI" is toggled on)
        if showInactiveMasks {
            for hold in inactiveHolds {
                let shape = hold.shapePath(in: rect)
                ctx.fill(shape, with: .color(Color.white.opacity(0.08)))
                ctx.stroke(shape, with: .color(Color.white.opacity(0.45)), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
            }
        }

        // 2b. Active route holds with crisp Crux-style white vector contours (plus role badges when set)
        for hold in activeHolds {
            let p = toScreen(NormPoint(x: hold.x, y: hold.y), rect)
            let stepsForHold = betaPayload.steps(for: hold.id)
            let lifted = dragging && hold.id == touchedHoldID
            let role = hold.effectiveRole
            let shape = hold.shapePath(in: rect)

            // Crisp 2-pass Crux outline: subtle dark outer halo (6pt) + crisp inner solid white stroke (3pt)
            let outlineColor: Color = (hold.role == nil || hold.role == .hand) ? .white : role.strokeColor
            let innerWidth: CGFloat = lifted ? 3.8 : (compact ? 2.4 : 3.0)

            ctx.stroke(
                shape,
                with: .color(Color.black.opacity(0.38)),
                style: StrokeStyle(lineWidth: innerWidth * 2.0, lineCap: .round, lineJoin: .round)
            )
            ctx.stroke(
                shape,
                with: .color(outlineColor),
                style: StrokeStyle(lineWidth: innerWidth, lineCap: .round, lineJoin: .round)
            )

            // Clean double-tape ring on Start and Finish holds
            if role == .start || role == .finish {
                ctx.stroke(
                    shape,
                    with: .color(.white.opacity(0.95)),
                    style: StrokeStyle(lineWidth: compact ? 1.0 : 1.3, dash: [5, 3])
                )
            }

            // Badges: limb steps take priority; otherwise show role / sequence badge
            if stepsForHold.count == 1, let step = stepsForHold.first {
                drawStepPill(ctx, at: p, step: step, compact: compact, lifted: lifted)
            } else if stepsForHold.count > 1 {
                let pillH: CGFloat = compact ? 15 : 20
                let spacing: CGFloat = 2
                let totalH = CGFloat(stepsForHold.count) * pillH + CGFloat(stepsForHold.count - 1) * spacing
                let startY = p.y - totalH / 2 + pillH / 2
                let dot = Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8))
                ctx.fill(dot, with: .color(.white))
                ctx.stroke(dot, with: .color(.ink), lineWidth: 1.5)
                for (idx, step) in stepsForHold.enumerated() {
                    let badgePoint = CGPoint(x: p.x, y: startY + CGFloat(idx) * (pillH + spacing))
                    drawStepPill(ctx, at: badgePoint, step: step, compact: compact, lifted: lifted)
                }
            } else if hold.sequenceNumber != nil || role == .start || role == .finish || role == .foot {
                let badgeText: String = {
                    if let seq = hold.sequenceNumber {
                        switch role {
                        case .start: return "\(seq)·S"
                        case .finish: return "\(seq)·TOP"
                        case .foot: return "\(seq)·F"
                        case .hand: return "\(seq)"
                        }
                    }
                    return role.shortLabel
                }()
                drawRolePill(ctx, at: p, text: badgeText, role: role, compact: compact, lifted: lifted)
            }
        }

        // 3. Live freehand lasso or drag-to-size circle preview while drawing
        if lassoPoints.count >= 2 {
            var lassoPath = Path()
            let first = toScreen(lassoPoints[0], rect)
            lassoPath.move(to: first)
            for pt in lassoPoints.dropFirst() {
                lassoPath.addLine(to: toScreen(pt, rect))
            }
            ctx.fill(lassoPath, with: .color(Color.lime.opacity(0.16)))
            ctx.stroke(lassoPath, with: .color(.white), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round, dash: [6, 4]))
        }
        if let c = circleCenter, circleRadiusScreen >= 4 {
            let cs = toScreen(c, rect)
            let rC = circleRadiusScreen
            let preview = Path(ellipseIn: CGRect(x: cs.x - rC, y: cs.y - rC, width: rC * 2, height: rC * 2))
            ctx.fill(preview, with: .color(Color.lime.opacity(0.14)))
            ctx.stroke(preview, with: .color(.white), style: StrokeStyle(lineWidth: 3, dash: [6, 4]))
        }

        // 4. Legacy RouteMarks (Start / Crux / Top / notes / legacy numbered hand & foot marks)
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

    private func drawRolePill(_ ctx: GraphicsContext, at p: CGPoint, text label: String, role: HoldRole, compact: Bool, lifted: Bool) {
        let fontSize: CGFloat = compact ? 8.5 : (lifted ? 11.5 : 10)
        let text = ctx.resolve(
            Text(label)
                .font(.system(size: fontSize, weight: .heavy, design: .rounded))
                .foregroundColor(role.badgeTextColor)
        )
        let textSize = text.measure(in: CGSize(width: 90, height: 24))
        let padX: CGFloat = compact ? 4.5 : 6.5
        let h: CGFloat = compact ? 14 : (lifted ? 21 : 18)
        let w = max(textSize.width + padX * 2, h)
        let pillRect = CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h)
        let pill = Path(roundedRect: pillRect, cornerRadius: h / 2)
        ctx.fill(pill, with: .color(role.strokeColor))
        ctx.stroke(pill, with: .color(.ink), lineWidth: 1.5)
        ctx.draw(text, at: p)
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

/// Full-screen Crux-style interactive route annotator (NO auto-scan):
/// - **Tap Hold (Magic Wand)**: tap any hold on the photo to snap a crisp white Crux outline around just that hold.
/// - **Draw (Freehand Lasso)**: trace around any tricky volume or same-color-wall hold with your finger to auto-smooth & close.
/// - **Circle**: tap or drag outward from center to place an exact true-circle outline (ideal for tiny footholds).
/// - **Inspect & Beta**: tap any hold to resize, change its role, crop close-up, add limb beta (`LH`/`RH`/`LF`/`RF`), or add notes.
/// - Includes **Pinch-to-Zoom (up to 6×)**, **Dim Wall (Spotlight)**, **Undo**, and **Clear**.
struct RoutePhotoEditorView: View {
    let route: Route

    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss

    enum EditorTab: String, CaseIterable, Identifiable {
        case wand = "Tap Hold"
        case draw = "Draw"
        case circle = "Circle"
        case beta = "Inspect & Beta"
        var id: String { rawValue }
    }

    @State private var image: UIImage?
    @State private var marks: [RouteMark] = []
    @State private var payload = RouteBetaPayload(holds: [], steps: [])
    @State private var history: [([RouteMark], RouteBetaPayload)] = []
    @State private var changed = false

    @State private var editorTab: EditorTab = .wand
    @State private var activeRole: HoldRole? = .hand
    @State private var activeLimb: LimbCode? = nil
    @State private var activeGrip: GripType = .crimp
    @State private var tagTool: RouteMarkKind? = nil
    @State private var dimBackground = true
    @State private var autoNumberHolds = false

    @State private var selectedHold: ScannedHold?
    @State private var selectedMark: RouteMark?
    @State private var notePrompt: NotePrompt?
    @State private var noteDraft = ""
    @State private var confirmClear = false
    @State private var confirmLeave = false
    @State private var loaded = false
    @State private var watching: AppRoute?

    // Crux-style invisible pre-cut AI masks (Core ML / Roboflow / Custom Server) + live Match Holds slider
    @State private var cachedWallCandidates: [WallHoldCandidate] = []
    @State private var matchSeedSignatures: [(hold: ScannedHold, signature: HoldColorSignature)] = []
    @State private var showMatchSlider = false
    @State private var matchTolerance: Double = 20.0
    @State private var enforceRouteReach = true
    @State private var matchingWall = false
    @State private var scanningAIWall = false
    @State private var aiMaskCount = 0
    @State private var aiEngineUsed: AIVisionEngine = .none
    @State private var showInactiveAIMasks = false
    @State private var showAISetupSheet = false

    private var currentDrawTool: HoldDrawTool {
        switch editorTab {
        case .wand: .wand
        case .draw: .lasso
        case .circle: .circle
        case .beta: .wand
        }
    }

    private enum NotePrompt {
        case add(NormPoint)
        case edit(Int)
    }

    private var activeHoldCount: Int { payload.holds.filter(\.inActiveRoute).count }
    private var totalMoveCount: Int {
        max(payload.steps.count, payload.holds.filter { $0.inActiveRoute && $0.sequenceNumber != nil }.count)
        + marks.filter { $0.kind.isMove }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            RoutePhotoCanvas(
                image: image,
                marks: marks,
                betaPayload: payload,
                editable: true,
                dimBackground: dimBackground,
                showInactiveMasks: showInactiveAIMasks,
                allowZoom: true,
                drawTool: currentDrawTool,
                tool: editorTab == .beta ? tagTool : nil,
                activeRole: editorTab == .beta ? nil : activeRole,
                activeLimb: editorTab == .beta ? activeLimb : nil,
                onPlace: { kind, point in placeMark(kind, point) },
                onPlaceRoleHold: { role, point in magicWandAddHold(role: role, at: point) },
                onFinishLasso: { pts in addLassoHold(points: pts) },
                onFinishCircle: { center, rx, ry in addCircleHold(center: center, rx: rx, ry: ry) },
                onPlaceHoldStep: { point in addNewHoldWithStep(at: point) },
                onTapHold: { hold in handleTapExistingHold(hold) },
                onMoveHold: { hold, point in moveHold(hold, to: point) },
                onTapMark: { selectedMark = $0 },
                onMoveMark: { mark, point in
                    update(marks: marks.map { $0.id == mark.id ? RouteMark(id: $0.id, kind: $0.kind, point: point, text: $0.text) : $0 }, payload: payload)
                }
            )
            .frame(maxHeight: .infinity)
            if showMatchSlider {
                matchSensitivityBar
            }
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
            if let loadedImg = await MediaFiles.loadPhoto(route.photoFileName, maxPixel: MediaFiles.photoMaxSide) {
                image = loadedImg.normalizedUpImage()
                // If a real neural network (Core ML / Roboflow / Custom YOLO-Seg) is configured,
                // pre-cut every hold invisibly in the background so tapping the photo feels like Crux!
                if RoboflowHoldScanner.activeEngine.isRealAI {
                    await runAIMaskPreCut(silentIfUnconfigured: true)
                }
            }
        }
        .sheet(isPresented: $showAISetupSheet) {
            VisionAIQuickSetupSheet {
                Task { await runAIMaskPreCut(silentIfUnconfigured: false) }
            }
            .presentationDetents([.medium, .large])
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
                onUpdateRole: { newRole in
                    setRole(newRole, on: hold)
                },
                onScaleHold: { factor in
                    scaleHold(hold, by: factor)
                },
                onConvertToCircle: {
                    convertHoldToCircle(hold)
                },
                onToggleActive: {
                    toggleHoldActive(hold)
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
        .alert("Clear all annotations?", isPresented: $confirmClear) {
            Button("Clear", role: .destructive) {
                update(marks: [], payload: RouteBetaPayload(holds: [], steps: []))
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You can still undo this before saving.")
        }
        .navigationDestination(item: $watching) { $0.view }
        .confirmationDialog("Save your route annotations?", isPresented: $confirmLeave, titleVisibility: .visible) {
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
        HStack(spacing: 10) {
            Button { leave() } label: {
                Image(systemName: "chevron.left")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.12), in: Circle())
            }
            .accessibilityLabel("Back")
            VStack(alignment: .leading, spacing: 2) {
                Eyebrow("Route Annotator", color: .lime)
                Text("\(route.name) · \(route.grade)").font(.headline).foregroundStyle(.white).lineLimit(1)
            }
            Spacer()

            Button {
                if RoboflowHoldScanner.activeEngine.isRealAI && aiMaskCount == 0 {
                    Task { await runAIMaskPreCut(silentIfUnconfigured: false) }
                } else {
                    showAISetupSheet = true
                }
            } label: {
                Group {
                    if scanningAIWall {
                        ProgressView()
                            .tint(Color.ink)
                            .scaleEffect(0.75)
                    } else {
                        Image(systemName: aiMaskCount > 0 ? "wand.and.stars.inverse" : "wand.and.stars")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(aiMaskCount > 0 ? Color.ink : .white)
                    }
                }
                .frame(width: 38, height: 38)
                .background((aiMaskCount > 0 || scanningAIWall) ? Color.lime : Color.white.opacity(0.14), in: Circle())
            }
            .disabled(scanningAIWall || image == nil)
            .accessibilityLabel("AI Scan Wall Holds")

            Button {
                withAnimation(.easeInOut(duration: 0.2)) { dimBackground.toggle() }
            } label: {
                Image(systemName: dimBackground ? "sun.max.fill" : "moon.stars.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(dimBackground ? Color.ink : .white)
                    .frame(width: 38, height: 38)
                    .background(dimBackground ? Color.lime : Color.white.opacity(0.14), in: Circle())
            }
            .accessibilityLabel(dimBackground ? "Turn off wall dimming" : "Dim background wall")

            Button("Save") { save() }
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Color.ink)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(Color.lime, in: Capsule())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            // Crux-style Mode Switcher: Tap Hold | Draw | Circle | Inspect & Beta
            HStack(spacing: 6) {
                ForEach(EditorTab.allCases) { tab in
                    Button {
                        editorTab = tab
                        switch tab {
                        case .wand, .draw, .circle:
                            if activeRole == nil { activeRole = .hand }
                            activeLimb = nil
                            tagTool = nil
                        case .beta:
                            activeRole = nil
                            activeLimb = nil
                            tagTool = nil
                        }
                    } label: {
                        Text(tab.rawValue)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(editorTab == tab ? Color.ink : .white.opacity(0.8))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(editorTab == tab ? Color.lime : Color.white.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)

            // Active Tool Strip
            if editorTab != .beta {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(HoldRole.allCases) { role in
                            Button {
                                activeRole = role
                            } label: {
                                ChipLabel(text: role.rawValue, selected: activeRole == role, dot: role.strokeColor, dark: true)
                            }
                            .buttonStyle(.plain)
                        }
                        Button {
                            autoNumberHolds.toggle()
                        } label: {
                            ChipLabel(text: autoNumberHolds ? "# Seq On" : "# Seq Off", selected: autoNumberHolds, dark: true)
                        }
                        .buttonStyle(.plain)
                        if aiMaskCount > 0 {
                            Button {
                                showInactiveAIMasks.toggle()
                            } label: {
                                ChipLabel(
                                    text: showInactiveAIMasks ? "AI Masks On" : "AI Ready (\(aiMaskCount))",
                                    selected: showInactiveAIMasks,
                                    dot: .lime,
                                    dark: true
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Button {
                            activeLimb = nil
                            tagTool = nil
                        } label: {
                            ChipLabel(text: "Inspect / Resize", selected: activeLimb == nil && tagTool == nil, dark: true)
                        }
                        .buttonStyle(.plain)
                        ForEach(LimbCode.allCases) { limb in
                            Button {
                                activeLimb = (activeLimb == limb ? nil : limb)
                                tagTool = nil
                            } label: {
                                ChipLabel(text: limb.rawValue, selected: activeLimb == limb, dot: limb.badgeColor, dark: true)
                            }
                            .buttonStyle(.plain)
                        }
                        ForEach([RouteMarkKind.start, .crux, .top, .note], id: \.self) { kind in
                            Button {
                                tagTool = (tagTool == kind ? nil : kind)
                                activeLimb = nil
                            } label: {
                                ChipLabel(text: kind.label, selected: tagTool == kind, dot: kind.color, dark: true)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }

            // Count, Seeded Match Holds & Undo/Clear Actions
            HStack(spacing: 14) {
                Text("\(activeHoldCount) \(activeHoldCount == 1 ? "hold" : "holds") · \(totalMoveCount) \(totalMoveCount == 1 ? "move" : "moves")")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.8))
                Spacer()

                if activeHoldCount > 0 {
                    Button {
                        Task { await runSeededMatchHolds() }
                    } label: {
                        Label(
                            matchingWall ? "Matching…" : (showMatchSlider ? "Tune Match" : "Match Holds"),
                            systemImage: "sparkles"
                        )
                    }
                    .disabled(matchingWall || image == nil)
                }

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
                .accessibilityLabel("Undo")

                Button {
                    if !marks.isEmpty || !payload.holds.isEmpty || !payload.steps.isEmpty { confirmClear = true }
                } label: {
                    Image(systemName: "trash")
                }
                .disabled(marks.isEmpty && payload.holds.isEmpty && payload.steps.isEmpty)
                .accessibilityLabel("Clear")
            }
            .font(.caption.weight(.bold))
            .tint(.lime)
            .padding(.horizontal, 14)

            Text(helperHint)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.6))
                .padding(.horizontal, 14)
        }
        .padding(.vertical, 10)
        .background(Color.ink)
    }

    private var matchSensitivityBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Label("Color Match: ΔE \(Int(matchTolerance.rounded()))", systemImage: "slider.horizontal.3")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(Color.lime)
                Spacer()
                Button {
                    enforceRouteReach.toggle()
                    applyLiveMatchFilter(recordUndo: false)
                } label: {
                    Text(enforceRouteReach ? "Route Reach On" : "Whole Wall")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(enforceRouteReach ? Color.ink : .white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(enforceRouteReach ? Color.lime : Color.white.opacity(0.18), in: Capsule())
                }
                .buttonStyle(.plain)

                Button("Done") {
                    withAnimation(.easeInOut(duration: 0.18)) { showMatchSlider = false }
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(.white.opacity(0.85))
            }

            HStack(spacing: 8) {
                Text("12 Strict")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.65))
                Slider(value: $matchTolerance, in: 12...28, step: 1) { _ in }
                    .tint(Color.lime)
                    .onChange(of: matchTolerance) { _, _ in
                        applyLiveMatchFilter(recordUndo: false)
                    }
                Text("28 Loose")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.65))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color.black.opacity(0.92))
        .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1) }
    }

    /// Scans the whole wall photo once for clean hold candidates (filtering out oversized wall faces),
    /// extracts eroded-interior chalk-filtered CIELAB signatures from the user's tapped seed holds,
    /// and enables the live sensitivity slider (`12 strict ↔ 28 loose`).
    private func runSeededMatchHolds() async {
        guard let image else { return }
        if showMatchSlider && !cachedWallCandidates.isEmpty {
            withAnimation(.easeInOut(duration: 0.18)) { showMatchSlider = false }
            return
        }

        let seedHolds = payload.holds.filter { $0.inActiveRoute && !$0.id.hasPrefix("matched-") }
        guard !seedHolds.isEmpty else {
            Toast.show("Tap at least 1 hold of your route first")
            return
        }

        matchingWall = true
        defer { matchingWall = false }

        if cachedWallCandidates.isEmpty {
            cachedWallCandidates = await AutoWallDetector.detectWholeWallCandidates(in: image)
        }
        let seedBatch = await Task.detached(priority: .userInitiated) {
            AutoWallDetector.buildCandidatesWithSignatures(holds: seedHolds, in: image)
        }.value
        matchSeedSignatures = seedBatch.map { ($0.hold, $0.signature) }

        applyLiveMatchFilter(recordUndo: true)
        withAnimation(.easeInOut(duration: 0.2)) { showMatchSlider = true }
    }

    private func applyLiveMatchFilter(recordUndo: Bool) {
        guard !matchSeedSignatures.isEmpty else { return }
        let matched = HoldColorMatcher.matchRouteCandidates(
            seeds: matchSeedSignatures,
            candidates: cachedWallCandidates,
            colorThreshold: matchTolerance,
            enforceSpatialCoherency: enforceRouteReach
        )

        // Preserve all user-placed/drawn seed holds; replace only previously auto-matched holds
        var nextPayload = payload
        let manualHolds = nextPayload.holds.filter { !$0.id.hasPrefix("matched-") }
        var merged = manualHolds
        var addedCount = 0

        for cand in matched {
            let duplicate = merged.contains { existing in
                let d = hypot(existing.x - cand.x, existing.y - cand.y)
                return d <= max(0.032, min(max(existing.w, existing.h), max(cand.w, cand.h)) * 0.65)
            }
            if !duplicate {
                var h = cand
                h.id = "matched-\(cand.id)"
                h.role = activeRole ?? .hand
                h.inActiveRoute = true
                merged.append(h)
                addedCount += 1
            }
        }
        nextPayload.holds = merged

        if recordUndo {
            update(marks: marks, payload: nextPayload)
            Toast.show(addedCount > 0 ? "Matched \(addedCount) holds · drag slider to fine-tune" : "No extra holds matched at ΔE \(Int(matchTolerance)) — slide right to loosen")
        } else {
            payload = nextPayload
            changed = true
        }
    }

    private var helperHint: String {
        switch editorTab {
        case .wand:
            return "Tap any hold to snap an outline (\(activeRole?.rawValue ?? "Hand")) · Tap outline again to remove · Drag to nudge · Pinch to zoom."
        case .draw:
            return "Trace around any hold or volume with your finger to create a smooth \(activeRole?.rawValue ?? "Hand") outline · Pinch to zoom."
        case .circle:
            return "Tap a foothold for a crisp circle, or drag outward from center to size it · Drag any outline to move."
        case .beta:
            if let limb = activeLimb {
                return "Tap any hold to stamp \(limb.rawValue) beta step, or tap an existing hold to stack moves."
            }
            if let tagTool {
                return "Tap wall to drop \(tagTool.label) pin · Drag any pin or hold to reposition."
            }
            return "Tap any hold outline to resize it, snap to circle, change Start/Hand/Foot/Finish role, or inspect close-up."
        }
    }

    // MARK: Hold & Role Mutations

    private func handleTapExistingHold(_ hold: ScannedHold) {
        switch editorTab {
        case .wand, .draw, .circle:
            guard let role = activeRole else {
                selectedHold = hold
                return
            }
            var nextPayload = payload
            guard let idx = nextPayload.holds.firstIndex(where: { $0.id == hold.id }) else { return }
            if !nextPayload.holds[idx].inActiveRoute {
                nextPayload.holds[idx].inActiveRoute = true
                nextPayload.holds[idx].role = role
                nextPayload.holds[idx].isStartCandidate = (role == .start)
                if autoNumberHolds && nextPayload.holds[idx].sequenceNumber == nil {
                    nextPayload.holds[idx].sequenceNumber = nextSequenceNumber(in: nextPayload)
                }
            } else if nextPayload.holds[idx].role == role {
                // Tapping an active hold with the same role removes it from the route cleanly:
                // keep pre-cut AI masks as invisible tappable overlays so you can tap them back ON anytime!
                if nextPayload.holds[idx].id.hasPrefix("ai-") {
                    nextPayload.holds[idx].inActiveRoute = false
                    nextPayload.holds[idx].role = nil
                    nextPayload.holds[idx].sequenceNumber = nil
                } else {
                    nextPayload.holds.remove(at: idx)
                }
                nextPayload.steps.removeAll { $0.holdId == hold.id }
                nextPayload.renumberSteps()
            } else {
                nextPayload.holds[idx].role = role
                nextPayload.holds[idx].isStartCandidate = (role == .start)
                if autoNumberHolds && nextPayload.holds[idx].sequenceNumber == nil {
                    nextPayload.holds[idx].sequenceNumber = nextSequenceNumber(in: nextPayload)
                }
            }
            update(marks: marks, payload: nextPayload)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()

        case .beta:
            if let limb = activeLimb {
                if !hold.inActiveRoute || payload.steps(for: hold.id).isEmpty {
                    var nextPayload = payload
                    if let idx = nextPayload.holds.firstIndex(where: { $0.id == hold.id }) {
                        nextPayload.holds[idx].inActiveRoute = true
                        if limb.isFoot && nextPayload.holds[idx].role == nil {
                            nextPayload.holds[idx].role = .foot
                        }
                    }
                    let existingCrop = nextPayload.steps(for: hold.id).compactMap(\.closeUpFileName).first
                    let cropName = existingCrop ?? image.flatMap { HoldCropper.cropAndStore(from: $0, hold: hold) }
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
                } else {
                    selectedHold = hold
                }
            } else {
                selectedHold = hold
            }
        }
    }

    private func nextSequenceNumber(in p: RouteBetaPayload) -> Int {
        (p.holds.compactMap(\.sequenceNumber).max() ?? 0) + 1
    }

    private func magicWandAddHold(role: HoldRole, at point: NormPoint) {
        if let image {
            // Instant on-device outline first so tap feedback feels zero-latency, then refine with SAM 2 if server configured
            var localHold = AutoWallDetector.segmentSingleHold(in: image, at: point, role: role)
            var nextPayload = payload
            let seqNum = autoNumberHolds ? nextSequenceNumber(in: nextPayload) : nil
            localHold.sequenceNumber = seqNum
            nextPayload.holds.append(localHold)
            update(marks: marks, payload: nextPayload)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()

            let endpoint = UserDefaults.standard.string(forKey: "scanWallEndpoint")
            if AutoWallDetector.resolvedEndpointURL(base: endpoint, path: "/api/magic-wand") != nil {
                let targetId = localHold.id
                Task {
                    let samHold = await AutoWallDetector.segmentSingleHoldAsync(
                        in: image, at: point, role: role, remoteEndpoint: endpoint
                    )
                    if let idx = payload.holds.firstIndex(where: { $0.id == targetId }),
                       let samContour = samHold.contour, samContour.count >= 3 {
                        payload.holds[idx].contour = samContour
                        payload.holds[idx].x = samHold.x
                        payload.holds[idx].y = samHold.y
                        payload.holds[idx].w = samHold.w
                        payload.holds[idx].h = samHold.h
                        payload.holds[idx].holdType = samHold.holdType
                        changed = true
                    }
                }
            }
        } else {
            var hold = ScannedHold(
                id: "hold-\(UUID().uuidString.prefix(8))",
                x: point.x, y: point.y, w: 0.055, h: 0.055,
                colorName: "Route", colorHex: 0xD9FF52,
                holdType: role == .foot ? "Foot Chip" : "Crimp",
                confidence: 1.0, isStartCandidate: role == .start,
                isManual: true, inActiveRoute: true, role: role
            )
            var nextPayload = payload
            if autoNumberHolds { hold.sequenceNumber = nextSequenceNumber(in: nextPayload) }
            nextPayload.holds.append(hold)
            update(marks: marks, payload: nextPayload)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    private func addNewHoldWithStep(at point: NormPoint) {
        guard let limb = activeLimb else { return }
        let role: HoldRole = limb.isFoot ? .foot : .hand
        var hold: ScannedHold
        if let image {
            hold = AutoWallDetector.segmentSingleHold(in: image, at: point, role: role)
            hold.holdType = activeGrip.rawValue
        } else {
            hold = ScannedHold(
                id: "hold-\(UUID().uuidString.prefix(8))",
                x: point.x, y: point.y, w: 0.06, h: 0.06,
                colorName: "Route", colorHex: 0xD9FF52,
                holdType: activeGrip.rawValue, confidence: 1.0,
                isManual: true, inActiveRoute: true, role: role
            )
        }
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

    private func setRole(_ role: HoldRole, on hold: ScannedHold) {
        var nextPayload = payload
        if let idx = nextPayload.holds.firstIndex(where: { $0.id == hold.id }) {
            nextPayload.holds[idx].role = role
            nextPayload.holds[idx].isStartCandidate = (role == .start)
            nextPayload.holds[idx].inActiveRoute = true
        }
        update(marks: marks, payload: nextPayload)
    }

    private func toggleHoldActive(_ hold: ScannedHold) {
        var nextPayload = payload
        if let idx = nextPayload.holds.firstIndex(where: { $0.id == hold.id }) {
            nextPayload.holds[idx].inActiveRoute.toggle()
        }
        update(marks: marks, payload: nextPayload)
    }

    private func addStep(to hold: ScannedHold, limb: LimbCode, grip: GripType, note: String?) {
        var nextPayload = payload
        if let idx = nextPayload.holds.firstIndex(where: { $0.id == hold.id }) {
            nextPayload.holds[idx].inActiveRoute = true
        }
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
            copy.translate(to: point)
            return copy
        }
        update(marks: marks, payload: nextPayload)
    }

    private func addLassoHold(points: [NormPoint]) {
        let role = activeRole ?? .hand
        guard var hold = AutoWallDetector.createFreehandHold(points: points, role: role) else { return }
        var nextPayload = payload
        if autoNumberHolds { hold.sequenceNumber = nextSequenceNumber(in: nextPayload) }
        nextPayload.holds.append(hold)
        update(marks: marks, payload: nextPayload)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func addCircleHold(center: NormPoint, rx: Double, ry: Double) {
        let role = activeRole ?? .hand
        var hold = AutoWallDetector.createCircleHold(center: center, radiusX: rx, radiusY: ry, role: role)
        var nextPayload = payload
        if autoNumberHolds { hold.sequenceNumber = nextSequenceNumber(in: nextPayload) }
        nextPayload.holds.append(hold)
        update(marks: marks, payload: nextPayload)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func scaleHold(_ hold: ScannedHold, by factor: Double) {
        var nextPayload = payload
        if let idx = nextPayload.holds.firstIndex(where: { $0.id == hold.id }) {
            nextPayload.holds[idx].scale(by: factor)
            update(marks: marks, payload: nextPayload)
            selectedHold = nextPayload.holds[idx]
        }
    }

    private func convertHoldToCircle(_ hold: ScannedHold) {
        var nextPayload = payload
        if let idx = nextPayload.holds.firstIndex(where: { $0.id == hold.id }) {
            let imgW = max(Double(image?.size.width ?? 3), 1)
            let imgH = max(Double(image?.size.height ?? 4), 1)
            let avgPx = ((hold.w * imgW) + (hold.h * imgH)) * 0.25
            let rx = max(avgPx / imgW, 0.014)
            let ry = max(avgPx / imgH, 0.014)
            nextPayload.holds[idx].w = rx * 2
            nextPayload.holds[idx].h = ry * 2
            nextPayload.holds[idx].contour = ScannedHold.circleContour(
                center: NormPoint(x: hold.x, y: hold.y),
                radiusX: rx,
                radiusY: ry
            )
            update(marks: marks, payload: nextPayload)
            selectedHold = nextPayload.holds[idx]
        }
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

    /// Crux-style whole-photo AI pre-cut: runs ONLY a real neural network (Core ML / Roboflow / Custom Server),
    /// lays all detected holds invisibly onto the photo (`inActiveRoute = false`), and caches their CIELAB signatures
    /// so tapping any hold pops it cleanly out of the photo and Match Holds runs instantaneously.
    private func runAIMaskPreCut(silentIfUnconfigured: Bool) async {
        guard let image else { return }
        if !RoboflowHoldScanner.activeEngine.isRealAI {
            if !silentIfUnconfigured { showAISetupSheet = true }
            return
        }

        scanningAIWall = true
        defer { scanningAIWall = false }

        let result = await AutoWallDetector.scanWallAIOnly(in: image)
        aiEngineUsed = result.engine

        if let err = result.errorMessage, result.holds.isEmpty {
            Toast.show(err)
            return
        }
        guard !result.holds.isEmpty else {
            if !silentIfUnconfigured {
                Toast.show("AI scan found 0 holds on this photo")
            }
            return
        }

        // Merge pre-cut AI holds invisibly behind any already-active holds; if an older rough wand hold
        // overlaps a crisp new AI hold, upgrade its contour automatically so existing routes snap to AI precision!
        var merged = payload.holds.filter(\.inActiveRoute)
        for aiHold in result.holds {
            if let overlapIdx = merged.firstIndex(where: { active in
                let d = hypot(active.x - aiHold.x, active.y - aiHold.y)
                return d < min(max(active.w, active.h), max(aiHold.w, aiHold.h)) * 0.50
            }) {
                // Keep user's custom drawn/circled holds untouched, but upgrade old wand/auto holds to crisp AI contour
                if !merged[overlapIdx].id.hasPrefix("draw-") && !merged[overlapIdx].id.hasPrefix("circle-") {
                    merged[overlapIdx].contour = aiHold.contour
                    merged[overlapIdx].x = aiHold.x
                    merged[overlapIdx].y = aiHold.y
                    merged[overlapIdx].w = aiHold.w
                    merged[overlapIdx].h = aiHold.h
                }
            } else {
                merged.append(aiHold)
            }
        }

        var nextPayload = payload
        nextPayload.holds = merged
        payload = nextPayload
        aiMaskCount = result.holds.count

        // Precompute eroded-interior CIELAB signatures for instant Match Holds slider
        cachedWallCandidates = await Task.detached(priority: .userInitiated) {
            AutoWallDetector.buildCandidatesWithSignatures(holds: result.holds, in: image)
        }.value

        Toast.show("\(result.engine.rawValue) mapped \(result.holds.count) holds — tap any hold on the photo")
    }

    private func save() {
        route.photoMarks = RouteMarks.toJSON(marks)
        // Persist ONLY active holds so saved routes stay crisp and lightweight (never bloating with unselected AI masks)
        var cleanPayload = payload
        cleanPayload.holds = payload.holds.filter(\.inActiveRoute)
        route.betaSequenceJSON = cleanPayload.encode()
        try? ctx.save()
        Toast.show("Route annotations saved")
        changed = false
        dismiss()
    }

    private func leave() {
        if changed { confirmLeave = true } else { dismiss() }
    }
}

/// Sheet for inspecting a hold's auto-cropped close-up, changing its role (Start/Hand/Foot/Finish),
/// and adding/removing multiple shared steps on that hold.
private struct HoldStepsSheet: View {
    let hold: ScannedHold
    let steps: [BetaStep]
    let wallImage: UIImage?
    let nextStepNumber: Int
    let defaultLimb: LimbCode
    let defaultGrip: GripType
    var latestVideoAttempt: Attempt? = nil
    var onWatchVideo: (Attempt, Int) -> Void = { _, _ in }
    var onUpdateRole: (HoldRole) -> Void
    var onScaleHold: (Double) -> Void = { _ in }
    var onConvertToCircle: () -> Void = {}
    var onToggleActive: () -> Void
    var onAddStep: (LimbCode, GripType, String?) -> Void
    var onDeleteStep: (BetaStep) -> Void
    var onDeleteHold: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var role: HoldRole = .hand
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
                                .overlay(RoundedRectangle(cornerRadius: 16).stroke(role.strokeColor, lineWidth: 2.5))
                            VStack(alignment: .leading, spacing: 4) {
                                Eyebrow("Hold close-up")
                                Text("\(hold.holdType) · \(role.rawValue)").font(.headline).foregroundStyle(Color.ink)
                                Text(steps.isEmpty ? "Tap role below or add limb beta" : "\(steps.count) \(steps.count == 1 ? "step uses" : "steps share") this hold")
                                    .font(.caption).foregroundStyle(Color.muted)
                            }
                            Spacer()
                        }
                        .card()
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Eyebrow("Hold role on route")
                        HStack(spacing: 8) {
                            ForEach(HoldRole.allCases) { item in
                                Button {
                                    role = item
                                    onUpdateRole(item)
                                } label: {
                                    HStack(spacing: 4) {
                                        Circle().fill(item.strokeColor).frame(width: 8, height: 8)
                                        Text(item.rawValue)
                                    }
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(role == item ? Color.ink : Color.muted)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                                    .background(role == item ? Color.lime : Color.paper, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .card()

                    VStack(alignment: .leading, spacing: 10) {
                        Eyebrow("Fine-tune outline")
                        HStack(spacing: 8) {
                            Button {
                                onScaleHold(0.84)
                            } label: {
                                Label("Tighter", systemImage: "minus.magnifyingglass")
                                    .font(.caption.weight(.bold))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(OutlineButtonStyle(compact: true))

                            Button {
                                onScaleHold(1.18)
                            } label: {
                                Label("Larger", systemImage: "plus.magnifyingglass")
                                    .font(.caption.weight(.bold))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(OutlineButtonStyle(compact: true))

                            Button {
                                onConvertToCircle()
                            } label: {
                                Label("Circle", systemImage: "circle")
                                    .font(.caption.weight(.bold))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(OutlineButtonStyle(compact: true))
                        }
                    }
                    .card()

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

                    Button {
                        onToggleActive()
                        dismiss()
                    } label: {
                        Label(hold.inActiveRoute ? "Hide from active route" : "Include in active route",
                              systemImage: hold.inActiveRoute ? "eye.slash" : "eye")
                    }
                    .buttonStyle(OutlineButtonStyle(compact: true))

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
                role = hold.effectiveRole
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

/// Quick inline setup sheet opened from the Route Annotator's AI Wand button when no neural network
/// (`HoldDetector.mlpackage` or Roboflow Cloud AI) is configured yet.
private struct VisionAIQuickSetupSheet: View {
    var onConfiguredAndScan: () -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage(RoboflowHoldScanner.modelIdDefaultsKey) private var roboflowModelId = RoboflowHoldScanner.defaultModelId
    @AppStorage(RoboflowHoldScanner.confidenceDefaultsKey) private var roboflowConfidence = 40
    @AppStorage("scanWallEndpoint") private var scanWallEndpoint = ""
    @State private var apiKeyDraft = ""
    @State private var hasKeyInKeychain = !RoboflowHoldScanner.storedApiKey.isEmpty

    private var canSaveAndScan: Bool {
        let pendingKey = !apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasKeyInKeychain || pendingKey || RoboflowHoldScanner.activeEngine.isRealAI
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Crux-Style Invisible AI Hold Masks")
                            .font(.headline)
                            .foregroundStyle(Color.ink)
                        Text("Paste your Roboflow API key below — it is saved encrypted in your iPhone's iOS Keychain (never stored in project files or code).")
                            .font(.caption)
                            .foregroundStyle(Color.muted)
                    }
                    .padding(.vertical, 4)
                }

                Section("Option 1 — Roboflow Cloud AI (Encrypted in Keychain)") {
                    TextField("Model ID (pre-filled)", text: $roboflowModelId)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Confidence Threshold")
                                .font(.caption)
                            Spacer()
                            Text("\(roboflowConfidence)%")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(Color.muted)
                        }
                        Slider(
                            value: Binding(
                                get: { Double(roboflowConfidence) },
                                set: { roboflowConfidence = Int($0.rounded()) }
                            ),
                            in: 15...75,
                            step: 5
                        )
                    }
                    SecureField(hasKeyInKeychain ? "Saved in Keychain (paste to replace)" : "Paste Roboflow API Key here", text: $apiKeyDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if hasKeyInKeychain {
                        HStack {
                            Label("API key saved in iOS Keychain", systemImage: "lock.shield.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.sbGreen)
                            Spacer()
                            Button("Remove", role: .destructive) {
                                RoboflowHoldScanner.saveApiKey("")
                                hasKeyInKeychain = false
                            }
                            .font(.caption.weight(.bold))
                        }
                    }
                    Link(destination: URL(string: "https://app.roboflow.com/settings/api")!) {
                        Label("Open Roboflow API Key Page", systemImage: "arrow.up.right.square")
                            .font(.subheadline.weight(.semibold))
                    }
                    Text("Model ID is pre-filled with ClimbTag's latest climbing holds model (climbing-hold-detection-7uehq/22) at 40% confidence — matching Roboflow's Try This Model page. You can also paste any other version or Universe URL.")
                        .font(.caption2)
                        .foregroundStyle(Color.muted)
                }

                Section("Option 2 — Offline Core ML (Free Forever)") {
                    HStack {
                        Text("Bundled Core ML Model")
                        Spacer()
                        Text(OnDeviceHoldDetector.isModelBundled ? "Ready ✓" : "Not bundled")
                            .foregroundStyle(OnDeviceHoldDetector.isModelBundled ? Color.sbGreen : Color.muted)
                            .fontWeight(.semibold)
                    }
                    Text("Run vision-backend/train_hold_detector_colab.ipynb on a free Google Colab GPU and drag HoldDetector.mlpackage into Xcode for instant ~150 ms offline scans.")
                        .font(.caption2)
                        .foregroundStyle(Color.muted)
                }

                Section("Option 3 — Custom YOLO-Seg / SAM 2 Server") {
                    TextField("https://your-modal-or-local-url", text: $scanWallEndpoint)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .navigationTitle("AI Hold Scanner Setup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save & Scan") {
                        let trimmed = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            RoboflowHoldScanner.saveApiKey(trimmed)
                            hasKeyInKeychain = true
                            apiKeyDraft = ""
                        }
                        dismiss()
                        onConfiguredAndScan()
                    }
                    .fontWeight(.bold)
                    .disabled(!canSaveAndScan)
                }
            }
        }
    }
}
