import SwiftUI
import AVFoundation

/// The analyzer video on the whole screen, with the skeleton, hip path and markers on top.
/// Includes a thumb-friendly haptic tick-ruler jog wheel along the bottom edge and a floating
/// Annotate toggle so climbers can place markers without leaving full screen.
struct AnalyzerFullScreen: View {
    let model: AnalyzerModel
    @Binding var showStance: Bool
    @Environment(\.dismiss) private var dismiss

    @State private var zoom: CGFloat = 1
    @State private var zoomAtGestureStart: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var offsetAtGestureStart: CGSize = .zero
    @State private var showControls = true
    @State private var showSkeleton = true
    @State private var pinching = false

    // Full-screen inline annotation
    @State private var annotateMode = false
    @State private var activeMarkerType: BetaMarkerType = .crux
    @State private var activeGrip: GripType? = nil
    @State private var notePoint: NormPoint?
    @State private var noteDraft = ""

    private static let maxZoom: CGFloat = 6
    private static let doubleTapZoom: CGFloat = 2.5

    private var jogMarkers: [JogMarker] {
        var out: [JogMarker] = []
        if let takeaways = model.coaching?.topTakeaways {
            for t in takeaways {
                let color: Color = switch t.severity {
                case .tip: .gold
                case .strong: .sbGreen
                case .fall: .coral
                }
                out.append(JogMarker(id: "coach-\(t.id)", timeMs: t.timeMs, color: color))
            }
        }
        for m in model.markers {
            out.append(JogMarker(id: "mark-\(m.id)", timeMs: m.timeMs, color: m.type.color))
        }
        return out
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let base = videoRect(in: size)
            let currentRect = zoomed(base, in: size)
            ZStack {
                Color.black

                // The video itself is laid out bigger (not scaled), so it stays sharp when zoomed in
                PlayerLayerView(player: model.player)
                    .frame(width: size.width * zoom, height: size.height * zoom)
                    .position(x: size.width / 2 + offset.width, y: size.height / 2 + offset.height)
                    .allowsHitTesting(false)

                // The overlay is drawn in screen space at the zoomed video rect, so lines stay thin
                TimelineView(.animation(minimumInterval: nil, paused: !model.isPlaying)) { _ in
                    let ms = model.isPlaying ? model.liveMs() : model.positionMs
                    AnalyzerOverlay(
                        videoRect: currentRect,
                        demo: false,
                        pose: showSkeleton ? model.displayPose(at: ms) : nil,
                        trajectory: showSkeleton ? (model.clip?.hipPath ?? []) : [],
                        markers: model.markers,
                        timeMs: Int(ms),
                        placing: annotateMode ? activeMarkerType : nil,
                        showStance: showStance && showSkeleton,
                        detectedHolds: model.showDetectedHolds ? model.detectedWallHolds.filter(\.inActiveRoute) : []
                    )
                }
                .allowsHitTesting(false)
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .contentShape(Rectangle())
            .gesture(pinch(base: base, size: size).simultaneously(with: pan(base: base, size: size)))
            .onTapGesture(count: 2) { location in
                guard !annotateMode else { return }
                doubleTap(at: location, base: base, size: size)
            }
            .onTapGesture { location in
                if annotateMode {
                    placeFullScreenMarker(at: location, videoRect: currentRect)
                } else {
                    withAnimation(.easeInOut(duration: 0.2)) { showControls.toggle() }
                }
            }
            .overlay(alignment: .top) { if showControls || annotateMode { topBar } }
            .overlay(alignment: .bottom) { if showControls || annotateMode { bottomBar } }
        }
        .ignoresSafeArea()
        .background(Color.black)
        .statusBarHidden(!showControls)
        .persistentSystemOverlays(.hidden)
        .alert("Add a note", isPresented: Binding(get: { notePoint != nil }, set: { if !$0 { notePoint = nil } })) {
            TextField("e.g. heel hook here", text: $noteDraft)
            Button("Add") {
                let text = noteDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                if let point = notePoint, !text.isEmpty {
                    model.addMarker(.note, at: point, text: text, gripType: activeGrip)
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func placeFullScreenMarker(at location: CGPoint, videoRect: CGRect) {
        guard videoRect.contains(location) else { return }
        if model.isPlaying { model.pause(analyze: true) }
        let point = NormPoint(
            x: min(max((location.x - videoRect.minX) / videoRect.width, 0), 1),
            y: min(max((location.y - videoRect.minY) / videoRect.height, 0), 1)
        )
        if activeMarkerType == .note {
            noteDraft = ""
            notePoint = point
        } else {
            model.addMarker(activeMarkerType, at: point, text: nil, gripType: activeGrip)
        }
    }

    // MARK: Geometry

    private func videoRect(in size: CGSize) -> CGRect {
        let full = CGRect(origin: .zero, size: size)
        return model.presentationSize.width > 0 ? AVMakeRect(aspectRatio: model.presentationSize, insideRect: full) : full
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

    // MARK: Gestures

    private func pinch(base: CGRect, size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                pinching = true
                let z = min(max(zoomAtGestureStart * value.magnification, 1), Self.maxZoom)
                let anchor = CGPoint(x: value.startLocation.x - size.width / 2, y: value.startLocation.y - size.height / 2)
                let ratio = z / zoomAtGestureStart
                let o = CGSize(width: anchor.x - (anchor.x - offsetAtGestureStart.width) * ratio,
                               height: anchor.y - (anchor.y - offsetAtGestureStart.height) * ratio)
                zoom = z
                offset = clamped(o, zoom: z, base: base, size: size)
            }
            .onEnded { _ in
                pinching = false
                zoomAtGestureStart = zoom
                offsetAtGestureStart = offset
                if zoom < 1.05 { reset() }
            }
    }

    private func pan(base: CGRect, size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard zoom > 1, !pinching else { return }
                let o = CGSize(width: offsetAtGestureStart.width + value.translation.width,
                               height: offsetAtGestureStart.height + value.translation.height)
                offset = clamped(o, zoom: zoom, base: base, size: size)
            }
            .onEnded { _ in if !pinching { offsetAtGestureStart = offset } }
    }

    private func doubleTap(at location: CGPoint, base: CGRect, size: CGSize) {
        withAnimation(.easeInOut(duration: 0.25)) {
            if zoom > 1.05 {
                reset()
            } else {
                let z = Self.doubleTapZoom
                let o = CGSize(width: (size.width / 2 - location.x) * (z - 1), height: (size.height / 2 - location.y) * (z - 1))
                zoom = z
                offset = clamped(o, zoom: z, base: base, size: size)
                zoomAtGestureStart = zoom
                offsetAtGestureStart = offset
            }
        }
    }

    private func reset() {
        zoom = 1
        offset = .zero
        zoomAtGestureStart = 1
        offsetAtGestureStart = .zero
    }

    // MARK: Controls

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel("Close full screen")
            Spacer()
            if zoom > 1.05 {
                Button { withAnimation(.easeInOut(duration: 0.25)) { reset() } } label: {
                    Text(String(format: "%.1f×", zoom))
                        .font(.caption.weight(.heavy).monospacedDigit())
                        .padding(.horizontal, 12)
                        .frame(height: 40)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .accessibilityLabel("Reset zoom")
            }
            // Floating Annotate toggle to place markers without leaving full screen
            Button {
                annotateMode.toggle()
                if annotateMode && model.isPlaying { model.pause(analyze: true) }
            } label: {
                Label(annotateMode ? "Done" : "Annotate", systemImage: "mappin.and.ellipse")
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(annotateMode ? Color.ink : .white)
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .background(annotateMode ? AnyShapeStyle(Color.lime) : AnyShapeStyle(.ultraThinMaterial), in: Capsule())
            }
            .accessibilityLabel("Annotate in full screen")

            toggle("figure.walk", on: $showSkeleton, label: "Skeleton")
            toggle("triangle", on: $showStance, label: "Triangle")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.top, 56)
        .transition(.opacity)
    }

    private func toggle(_ icon: String, on: Binding<Bool>, label: String) -> some View {
        Button { on.wrappedValue.toggle() } label: {
            Image(systemName: icon)
                .font(.headline)
                .foregroundStyle(on.wrappedValue ? Color.ink : .white)
                .frame(width: 40, height: 40)
                .background(on.wrappedValue ? AnyShapeStyle(Color.lime) : AnyShapeStyle(.ultraThinMaterial), in: Circle())
        }
        .accessibilityLabel(label)
        .accessibilityValue(on.wrappedValue ? "On" : "Off")
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if annotateMode {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(BetaMarkerType.allCases, id: \.self) { type in
                            Button { activeMarkerType = type } label: {
                                ChipLabel(text: type.label, selected: activeMarkerType == type, dot: type.color, dark: true)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text("Grip:")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white.opacity(0.7))
                        Button { activeGrip = nil } label: {
                            Text("None")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(activeGrip == nil ? Color.ink : .white)
                                .padding(.horizontal, 9).padding(.vertical, 5)
                                .background(activeGrip == nil ? Color.lime : Color.white.opacity(0.15), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        ForEach(GripType.allCases) { grip in
                            Button { activeGrip = (activeGrip == grip ? nil : grip) } label: {
                                Text(grip.rawValue)
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(activeGrip == grip ? Color.ink : .white)
                                    .padding(.horizontal, 9).padding(.vertical, 5)
                                    .background(activeGrip == grip ? Color.lime : Color.white.opacity(0.15), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            ThumbJogWheelView(
                positionMs: Binding(get: { model.positionMs }, set: { model.scrub(to: $0) }),
                durationMs: model.durationMs,
                markers: jogMarkers,
                onScrubStateChanged: { model.scrubbingChanged($0) },
                onSeek: { model.scrub(to: $0) }
            )

            HStack(spacing: 14) {
                Text(Fmt.clock(Int(model.positionMs)))
                    .font(.caption.weight(.semibold).monospacedDigit())
                Spacer()
                Button { model.togglePlay() } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(Color.ink)
                        .frame(width: 54, height: 54)
                        .background(Color.lime, in: Circle())
                }
                .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
                Button(model.speedLabels[model.speedIndex]) { model.cycleSpeed() }
                    .font(.caption.weight(.heavy))
                    .frame(width: 48, height: 34)
                    .background(.ultraThinMaterial, in: Capsule())
                Spacer()
                Text(Fmt.clock(model.durationMs))
                    .font(.caption.weight(.semibold).monospacedDigit())
            }
            Text(annotateMode
                 ? "Tap the video to drop a \(activeMarkerType.label.lowercased()) marker · drag jog wheel to frame-scrub"
                 : "Drag jog wheel for haptic frame scrub · pinch to zoom · double-tap to zoom")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.65))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, 34)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .top, endPoint: .bottom))
        .transition(.opacity)
    }
}
