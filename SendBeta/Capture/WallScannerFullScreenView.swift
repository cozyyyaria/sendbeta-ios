import SwiftUI
import AVFoundation

/// Aspect-fit wall photo canvas that draws each scanned hold reshaped to its real detected contour polygon,
/// along with the bottom-to-top sequence path and optional T-nut calibration ruler.
/// Aspect-fitting ensures 100% of the wall (start holds to top hold) is visible and hold polygons align 1:1.
struct WallHoldCanvas: View {
    let image: UIImage
    let holds: [ScannedHold]
    let orderedHolds: [ScannedHold]
    let scalePointA: NormPoint?
    let scalePointB: NormPoint?
    let scaleKnownCm: Double
    var spotlight: Bool = true
    var showSequenceOverlay: Bool = false
    var highlightedHoldId: String? = nil
    var eraseMode: Bool = false
    var onTapPoint: (NormPoint) -> Void
    var onEraseBegin: () -> Void = {}
    var onEraseDrag: (NormPoint) -> Void = { _ in }
    var onEraseEnd: () -> Void = {}

    @State private var eraseLocation: CGPoint?
    @State private var didBeginErase = false

    var body: some View {
        GeometryReader { geo in
            let rect = Self.imageRect(for: image, in: geo.size)
            Canvas { ctx, _ in
                Self.draw(
                    ctx: &ctx,
                    image: image,
                    rect: rect,
                    holds: holds,
                    orderedHolds: orderedHolds,
                    scalePointA: scalePointA,
                    scalePointB: scalePointB,
                    scaleKnownCm: scaleKnownCm,
                    showNumbers: showSequenceOverlay,
                    spotlight: spotlight,
                    highlightedHoldId: highlightedHoldId,
                    eraseBrushPoint: eraseLocation
                )
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard eraseMode else { return }
                        if !didBeginErase {
                            didBeginErase = true
                            onEraseBegin()
                        }
                        eraseLocation = value.location
                        guard rect.contains(value.location) else { return }
                        let nx = min(max((value.location.x - rect.minX) / max(rect.width, 1), 0), 1)
                        let ny = min(max((value.location.y - rect.minY) / max(rect.height, 1), 0), 1)
                        onEraseDrag(NormPoint(x: nx, y: ny))
                    }
                    .onEnded { value in
                        if eraseMode {
                            eraseLocation = nil
                            didBeginErase = false
                            onEraseEnd()
                            return
                        }
                        guard rect.contains(value.location) else { return }
                        let nx = min(max((value.location.x - rect.minX) / max(rect.width, 1), 0), 1)
                        let ny = min(max((value.location.y - rect.minY) / max(rect.height, 1), 0), 1)
                        onTapPoint(NormPoint(x: nx, y: ny))
                    }
            )
        }
        .background(Color.ink)
    }

    static func imageRect(for image: UIImage, in size: CGSize) -> CGRect {
        guard image.size.width > 0, image.size.height > 0 else { return CGRect(origin: .zero, size: size) }
        return AVMakeRect(aspectRatio: image.size, insideRect: CGRect(origin: .zero, size: size))
    }

    static func draw(
        ctx: inout GraphicsContext,
        image: UIImage,
        rect: CGRect,
        holds: [ScannedHold],
        orderedHolds: [ScannedHold],
        scalePointA: NormPoint?,
        scalePointB: NormPoint?,
        scaleKnownCm: Double,
        showNumbers: Bool,
        spotlight: Bool = false,
        highlightedHoldId: String? = nil,
        eraseBrushPoint: CGPoint? = nil
    ) {
        let swiftImage = Image(uiImage: image)
        ctx.draw(swiftImage, in: rect)
        func toScreen(_ p: NormPoint) -> CGPoint {
            CGPoint(x: rect.minX + p.x * rect.width, y: rect.minY + p.y * rect.height)
        }

        let orderLookup = Dictionary(uniqueKeysWithValues: orderedHolds.enumerated().map { ($0.element.id, $0.offset + 1) })
        let inactive = holds.filter { !$0.inActiveRoute }
        let active = holds.filter(\.inActiveRoute)

        // Spotlight mode (Crux style): gently dim the gym & non-route holds (~42%)
        // so active holds shine through at 100% original crisp brightness with solid white outlines.
        if spotlight && !active.isEmpty {
            ctx.fill(Path(rect), with: .color(.black.opacity(0.42)))
            for hold in active {
                var clipped = ctx
                clipped.clip(to: hold.shapePath(in: rect))
                clipped.draw(swiftImage, in: rect)
            }
        }

        // 1. Optional bottom-to-top spatial progression line (shown when sequence overlay is toggled on)
        if showNumbers && orderedHolds.count >= 2 {
            var seq = Path()
            seq.move(to: toScreen(NormPoint(x: orderedHolds[0].x, y: orderedHolds[0].y)))
            for h in orderedHolds.dropFirst() {
                seq.addLine(to: toScreen(NormPoint(x: h.x, y: h.y)))
            }
            var lineCtx = ctx
            lineCtx.addFilter(.shadow(color: .black.opacity(0.65), radius: 3))
            lineCtx.stroke(seq, with: .color(.white.opacity(0.85)), style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
        }

        // 2. Inactive holds first (subtle dashed outline only when spotlight is off)
        if !spotlight {
            for hold in inactive {
                let shape = hold.shapePath(in: rect)
                ctx.fill(shape, with: .color(Color.black.opacity(0.12)))
                ctx.stroke(shape, with: .color(Color.white.opacity(0.45)), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
            }
        }

        // 3. Active holds: crisp 2-pass Crux outline (6pt subtle dark outer halo + 3pt solid white inner stroke)
        for hold in active {
            let isHighlighted = hold.id == highlightedHoldId
            let shape = hold.shapePath(in: rect)
            let innerWidth: CGFloat = isHighlighted ? 3.8 : 3.0
            ctx.stroke(
                shape,
                with: .color((isHighlighted ? Color.gold : Color.black).opacity(isHighlighted ? 0.55 : 0.38)),
                style: StrokeStyle(lineWidth: innerWidth * 2.0, lineCap: .round, lineJoin: .round)
            )
            ctx.stroke(
                shape,
                with: .color(isHighlighted ? Color.gold : .white),
                style: StrokeStyle(lineWidth: innerWidth, lineCap: .round, lineJoin: .round)
            )

            if showNumbers, let num = orderLookup[hold.id] {
                let c = toScreen(NormPoint(x: hold.x, y: hold.y))
                let text = ctx.resolve(Text("\(num)").font(.system(size: 10, weight: .heavy, design: .rounded)).foregroundColor(.ink))
                let sz = text.measure(in: CGSize(width: 40, height: 20))
                let w = max(sz.width + 8, 17)
                let pill = Path(roundedRect: CGRect(x: c.x - w / 2, y: c.y - 8.5, width: w, height: 17), cornerRadius: 8.5)
                ctx.fill(pill, with: .color(isHighlighted ? .gold : .white))
                ctx.stroke(pill, with: .color(.ink), lineWidth: 1.2)
                ctx.draw(text, at: c)
            }
        }

        // 3. T-nut calibration ruler
        if let a = scalePointA {
            let pa = toScreen(a)
            let dotA = Path(ellipseIn: CGRect(x: pa.x - 6, y: pa.y - 6, width: 12, height: 12))
            ctx.fill(dotA, with: .color(.gold))
            ctx.stroke(dotA, with: .color(.ink), lineWidth: 1.5)
            if let b = scalePointB {
                let pb = toScreen(b)
                var line = Path()
                line.move(to: pa)
                line.addLine(to: pb)
                ctx.stroke(line, with: .color(.gold), lineWidth: 2.5)
                let dotB = Path(ellipseIn: CGRect(x: pb.x - 6, y: pb.y - 6, width: 12, height: 12))
                ctx.fill(dotB, with: .color(.gold))
                ctx.stroke(dotB, with: .color(.ink), lineWidth: 1.5)

                let mid = CGPoint(x: (pa.x + pb.x) / 2, y: (pa.y + pb.y) / 2 - 16)
                let label = ctx.resolve(Text("\(Int(scaleKnownCm)) cm").font(.system(size: 10, weight: .heavy)).foregroundColor(.ink))
                let sz = label.measure(in: CGSize(width: 80, height: 24))
                let pill = Path(roundedRect: CGRect(x: mid.x - sz.width / 2 - 6, y: mid.y - 9, width: sz.width + 12, height: 18), cornerRadius: 9)
                ctx.fill(pill, with: .color(.gold))
                ctx.draw(label, at: mid)
            }
        }

        // 4. Active mass-eraser brush ring while dragging
        if let brush = eraseBrushPoint {
            let r: CGFloat = 26
            let ring = Path(ellipseIn: CGRect(x: brush.x - r, y: brush.y - r, width: r * 2, height: r * 2))
            ctx.fill(ring, with: .color(Color.coral.opacity(0.28)))
            ctx.stroke(ring, with: .color(Color.coral), style: StrokeStyle(lineWidth: 2.5, dash: [5, 4]))
        }
    }
}

/// Full-screen, pinch-to-zoom (up to 6×) Wall Scanner view with hold-shaped contour polygons,
/// tap-to-toggle, manual hold adding, T-nut scale calibration, color cluster switching, and 1-tap save.
struct WallScannerFullScreenView: View {
    let image: UIImage
    @Binding var holds: [ScannedHold]
    let clusters: [CandidateCluster]
    @Binding var activeClusterId: String?
    @Binding var tool: WallScannerView.CanvasTool
    @Binding var scalePointA: NormPoint?
    @Binding var scalePointB: NormPoint?
    @Binding var scaleKnownCm: Double
    @Binding var spotlight: Bool
    let scanning: Bool
    let canUndo: Bool
    var onTapCanvas: (NormPoint) -> Void
    var onEraseBegin: () -> Void
    var onEraseDrag: (NormPoint) -> Void
    var onEraseEnd: () -> Void
    var onUndo: () -> Void
    var onClearActive: () -> Void
    var onDeleteInactive: () -> Void
    var onSelectCluster: (CandidateCluster) -> Void
    var onRescan: () -> Void
    var onSave: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var zoom: CGFloat = 1
    @State private var zoomAtGestureStart: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var offsetAtGestureStart: CGSize = .zero
    @State private var pinching = false
    @State private var showControls = true
    @State private var eraseBrushLocation: CGPoint?
    @State private var didBeginErase = false

    private static let maxZoom: CGFloat = 6
    private static let doubleTapZoom: CGFloat = 2.5

    private var orderedHolds: [ScannedHold] {
        RouteSpatialAnalyzer.analyze(holds: holds).orderedHolds
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let base = WallHoldCanvas.imageRect(for: image, in: size)
            let currentRect = zoomed(base, in: size)

            ZStack {
                Color.black

                Canvas { ctx, _ in
                    WallHoldCanvas.draw(
                        ctx: &ctx,
                        image: image,
                        rect: currentRect,
                        holds: holds,
                        orderedHolds: orderedHolds,
                        scalePointA: scalePointA,
                        scalePointB: scalePointB,
                        scaleKnownCm: scaleKnownCm,
                        showNumbers: false,
                        spotlight: spotlight,
                        eraseBrushPoint: eraseBrushLocation
                    )
                }
                .frame(width: size.width, height: size.height)
            }
            .clipped()
            .contentShape(Rectangle())
            .gesture(pinch(base: base, size: size).simultaneously(with: panOrErase(base: base, currentRect: currentRect, size: size)))
            .onTapGesture(count: 2) { location in
                guard tool != .erase else { return }
                doubleTap(at: location, base: base, size: size)
            }
            .onTapGesture { location in
                guard currentRect.contains(location) else {
                    withAnimation(.easeInOut(duration: 0.2)) { showControls.toggle() }
                    return
                }
                let nx = min(max((location.x - currentRect.minX) / max(currentRect.width, 1), 0), 1)
                let ny = min(max((location.y - currentRect.minY) / max(currentRect.height, 1), 0), 1)
                if tool == .erase {
                    onEraseBegin()
                    onEraseDrag(NormPoint(x: nx, y: ny))
                    onEraseEnd()
                } else {
                    onTapCanvas(NormPoint(x: nx, y: ny))
                }
            }
            .overlay(alignment: .top) { if showControls { topBar } }
            .overlay(alignment: .bottom) { if showControls { bottomBar } }
        }
        .ignoresSafeArea()
        .background(Color.black)
        .statusBarHidden(!showControls)
        .persistentSystemOverlays(.hidden)
    }

    // MARK: - Zoom & Pan Geometry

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

    private func pinch(base: CGRect, size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                pinching = true
                let z = min(max(zoomAtGestureStart * value.magnification, 1), Self.maxZoom)
                let anchor = CGPoint(x: value.startLocation.x - size.width / 2, y: value.startLocation.y - size.height / 2)
                let ratio = z / zoomAtGestureStart
                let o = CGSize(
                    width: anchor.x - (anchor.x - offsetAtGestureStart.width) * ratio,
                    height: anchor.y - (anchor.y - offsetAtGestureStart.height) * ratio
                )
                zoom = z
                offset = clamped(o, zoom: z, base: base, size: size)
            }
            .onEnded { _ in
                pinching = false
                zoomAtGestureStart = zoom
                offsetAtGestureStart = offset
                if zoom < 1.05 { resetZoom() }
            }
    }

    private func panOrErase(base: CGRect, currentRect: CGRect, size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                guard !pinching else { return }
                if tool == .erase {
                    if !didBeginErase {
                        didBeginErase = true
                        onEraseBegin()
                    }
                    eraseBrushLocation = value.location
                    guard currentRect.contains(value.location) else { return }
                    let nx = min(max((value.location.x - currentRect.minX) / max(currentRect.width, 1), 0), 1)
                    let ny = min(max((value.location.y - currentRect.minY) / max(currentRect.height, 1), 0), 1)
                    onEraseDrag(NormPoint(x: nx, y: ny))
                    return
                }
                guard zoom > 1 else { return }
                let o = CGSize(
                    width: offsetAtGestureStart.width + value.translation.width,
                    height: offsetAtGestureStart.height + value.translation.height
                )
                offset = clamped(o, zoom: zoom, base: base, size: size)
            }
            .onEnded { _ in
                if didBeginErase {
                    eraseBrushLocation = nil
                    didBeginErase = false
                    onEraseEnd()
                } else if !pinching {
                    offsetAtGestureStart = offset
                }
            }
    }

    private func doubleTap(at location: CGPoint, base: CGRect, size: CGSize) {
        withAnimation(.easeInOut(duration: 0.25)) {
            if zoom > 1.05 {
                resetZoom()
            } else {
                let z = Self.doubleTapZoom
                let o = CGSize(
                    width: (size.width / 2 - location.x) * (z - 1),
                    height: (size.height / 2 - location.y) * (z - 1)
                )
                zoom = z
                offset = clamped(o, zoom: z, base: base, size: size)
                zoomAtGestureStart = zoom
                offsetAtGestureStart = offset
            }
        }
    }

    private func resetZoom() {
        zoom = 1
        offset = .zero
        zoomAtGestureStart = 1
        offsetAtGestureStart = .zero
    }

    // MARK: - Controls

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel("Close full screen")

            Text("\(holds.filter(\.inActiveRoute).count) / \(holds.count) holds")
                .font(.caption.weight(.heavy).monospacedDigit())
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(.ultraThinMaterial, in: Capsule())

            Spacer()

            if zoom > 1.05 {
                Button { withAnimation(.easeInOut(duration: 0.25)) { resetZoom() } } label: {
                    Text(String(format: "%.1f×", zoom))
                        .font(.caption.weight(.heavy).monospacedDigit())
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .background(.ultraThinMaterial, in: Capsule())
                }
            }

            Button { spotlight.toggle() } label: {
                Image(systemName: spotlight ? "sun.max.fill" : "sun.max")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(spotlight ? Color.ink : .white)
                    .frame(width: 36, height: 36)
                    .background(spotlight ? AnyShapeStyle(Color.lime) : AnyShapeStyle(.ultraThinMaterial), in: Circle())
            }
            .accessibilityLabel(spotlight ? "Turn off Spotlight" : "Turn on Spotlight")

            Button { onUndo() } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .disabled(!canUndo)
            .accessibilityLabel("Undo")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.top, 54)
        .transition(.opacity)
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if tool == .erase {
                HStack(spacing: 8) {
                    Button { onUndo() } label: {
                        Label("Undo", systemImage: "arrow.uturn.backward")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Color.white.opacity(0.18), in: Capsule())
                    }
                    .disabled(!canUndo)
                    Button { onDeleteInactive() } label: {
                        Text("Delete Other Colors")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Color.white.opacity(0.18), in: Capsule())
                    }
                    Button { onClearActive() } label: {
                        Text("Clear Active")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Color.coral, in: Capsule())
                    }
                    Spacer()
                }
            } else if !clusters.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(clusters) { c in
                            Button { onSelectCluster(c) } label: {
                                ChipLabel(
                                    text: "\(c.name) · \(c.estimatedGrade)",
                                    selected: activeClusterId == c.id,
                                    dot: Color(hex: c.colorHex),
                                    dark: true
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            HStack(spacing: 6) {
                ForEach(WallScannerView.CanvasTool.allCases) { item in
                    Button { tool = item } label: {
                        Text(item.rawValue)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(tool == item ? (item == .erase ? .white : Color.ink) : .white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(tool == item ? (item == .erase ? Color.coral : Color.lime) : Color.white.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Button("Save") { onSave() }
                    .font(.subheadline.weight(.heavy))
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.lime, in: Capsule())
            }

            Text(tool == .erase
                 ? "Swipe across holds to mass-delete · pinch with 2 fingers to zoom"
                 : "Pinch to zoom · double-tap to zoom · tap holds to \(tool == .toggle ? "toggle" : (tool == .addHold ? "add" : "calibrate T-nuts"))")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.65))
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 34)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: .top, endPoint: .bottom))
        .transition(.opacity)
    }
}

/// Zoomed close-up verification sheet for a single scanned hold: confirm the crop, pick its grip type,
/// toggle Start candidate, or exclude it from the route.
struct ScannedHoldCloseUpInspector: View {
    let hold: ScannedHold
    let crop: UIImage?
    var onUpdateType: (String) -> Void
    var onToggleStart: () -> Void
    var onRemove: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedType: String = "Crimp"
    @State private var isStart: Bool = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if let crop {
                    Image(uiImage: crop)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 190, height: 190)
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Color.lime, lineWidth: 3))
                        .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Eyebrow("Hold grip type")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(GripType.allCases) { grip in
                                Button {
                                    selectedType = grip.rawValue
                                    onUpdateType(grip.rawValue)
                                } label: {
                                    ChipLabel(text: grip.rawValue, selected: selectedType.caseInsensitiveCompare(grip.rawValue) == .orderedSame)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Toggle("Mark as Start hold", isOn: $isStart)
                        .font(.subheadline.weight(.semibold))
                        .tint(.ink)
                        .onChange(of: isStart) { _, _ in onToggleStart() }
                }
                .card()

                Button(role: .destructive) {
                    onRemove()
                    dismiss()
                } label: {
                    Label("Not part of route — remove hold", systemImage: "xmark.circle")
                }
                .buttonStyle(OutlineButtonStyle(compact: true))

                Spacer()
            }
            .padding(16)
            .background(Color.paper.ignoresSafeArea())
            .navigationTitle("Hold Close-Up")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.fontWeight(.bold)
                }
            }
            .onAppear {
                selectedType = hold.holdType
                isStart = hold.isStartCandidate
            }
        }
    }
}
