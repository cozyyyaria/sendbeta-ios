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
    var onTapPoint: (NormPoint) -> Void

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
                    showNumbers: true
                )
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                guard rect.contains(location) else { return }
                let nx = min(max((location.x - rect.minX) / max(rect.width, 1), 0), 1)
                let ny = min(max((location.y - rect.minY) / max(rect.height, 1), 0), 1)
                onTapPoint(NormPoint(x: nx, y: ny))
            }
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
        showNumbers: Bool
    ) {
        ctx.draw(Image(uiImage: image), in: rect)
        func toScreen(_ p: NormPoint) -> CGPoint {
            CGPoint(x: rect.minX + p.x * rect.width, y: rect.minY + p.y * rect.height)
        }

        // 1. Bottom-to-top spatial progression line
        if orderedHolds.count >= 2 {
            var seq = Path()
            seq.move(to: toScreen(NormPoint(x: orderedHolds[0].x, y: orderedHolds[0].y)))
            for h in orderedHolds.dropFirst() {
                seq.addLine(to: toScreen(NormPoint(x: h.x, y: h.y)))
            }
            var lineCtx = ctx
            lineCtx.addFilter(.shadow(color: .black.opacity(0.65), radius: 3))
            lineCtx.stroke(seq, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
        }

        // 2. Inactive holds first (subtle outline), then active route holds reshaped to their exact contour
        let orderLookup = Dictionary(uniqueKeysWithValues: orderedHolds.enumerated().map { ($0.element.id, $0.offset + 1) })
        let inactive = holds.filter { !$0.inActiveRoute }
        let active = holds.filter(\.inActiveRoute)

        for hold in inactive {
            let shape = hold.shapePath(in: rect)
            ctx.fill(shape, with: .color(Color.black.opacity(0.16)))
            ctx.stroke(shape, with: .color(Color.white.opacity(0.55)), lineWidth: 1.2)
        }

        for hold in active {
            let shape = hold.shapePath(in: rect)
            ctx.fill(shape, with: .color(Color(hex: hold.colorHex).opacity(0.32)))
            var strokeCtx = ctx
            strokeCtx.addFilter(.shadow(color: .black.opacity(0.55), radius: 2))
            strokeCtx.stroke(shape, with: .color(Color.lime), style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))

            if showNumbers, let num = orderLookup[hold.id] {
                let c = toScreen(NormPoint(x: hold.x, y: hold.y))
                let text = ctx.resolve(Text("\(num)").font(.system(size: 10, weight: .heavy, design: .rounded)).foregroundColor(.ink))
                let sz = text.measure(in: CGSize(width: 40, height: 20))
                let w = max(sz.width + 8, 17)
                let pill = Path(roundedRect: CGRect(x: c.x - w / 2, y: c.y - 8.5, width: w, height: 17), cornerRadius: 8.5)
                ctx.fill(pill, with: .color(.lime))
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
    let scanning: Bool
    var onTapCanvas: (NormPoint) -> Void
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
                        showNumbers: true
                    )
                }
                .frame(width: size.width, height: size.height)
            }
            .clipped()
            .contentShape(Rectangle())
            .gesture(pinch(base: base, size: size).simultaneously(with: pan(base: base, size: size)))
            .onTapGesture(count: 2) { location in
                doubleTap(at: location, base: base, size: size)
            }
            .onTapGesture { location in
                guard currentRect.contains(location) else {
                    withAnimation(.easeInOut(duration: 0.2)) { showControls.toggle() }
                    return
                }
                let nx = min(max((location.x - currentRect.minX) / max(currentRect.width, 1), 0), 1)
                let ny = min(max((location.y - currentRect.minY) / max(currentRect.height, 1), 0), 1)
                onTapCanvas(NormPoint(x: nx, y: ny))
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

    private func pan(base: CGRect, size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard zoom > 1, !pinching else { return }
                let o = CGSize(
                    width: offsetAtGestureStart.width + value.translation.width,
                    height: offsetAtGestureStart.height + value.translation.height
                )
                offset = clamped(o, zoom: zoom, base: base, size: size)
            }
            .onEnded { _ in if !pinching { offsetAtGestureStart = offset } }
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

            Button { onRescan() } label: {
                Label(scanning ? "Scanning…" : "Re-Scan", systemImage: "sparkles")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(Color.lime, in: Capsule())
            }
            .disabled(scanning)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.top, 54)
        .transition(.opacity)
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if !clusters.isEmpty {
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

            HStack(spacing: 8) {
                ForEach(WallScannerView.CanvasTool.allCases) { item in
                    Button { tool = item } label: {
                        Text(item.rawValue)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(tool == item ? Color.ink : .white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(tool == item ? Color.lime : Color.white.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Button("Save") { onSave() }
                    .font(.subheadline.weight(.heavy))
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .background(Color.lime, in: Capsule())
            }

            Text("Pinch to zoom · double-tap to zoom · tap holds to \(tool == .toggle ? "toggle" : (tool == .addHold ? "add" : "calibrate T-nuts"))")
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
