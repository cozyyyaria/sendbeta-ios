import SwiftUI
import SwiftData
import PhotosUI
import AVFoundation

/// Beta Analyzer: the climber's skeleton drawn on the video, the hip path across the clip,
/// hold markers placed on the paused video, and saving the attempt.
struct AnalyzerView: View {
    let savedAttempt: Attempt?
    let videoURL: URL?
    let source: String?
    /// Route to preselect when saving (e.g. opened from a route's "Log an attempt").
    let route: Route?
    /// Open the video at this moment (from a linked route-photo move).
    var startAtMs: Int? = nil

    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @State private var model = AnalyzerModel()
    @State private var pickerItem: PhotosPickerItem?
    @State private var showSave = false
    @State private var notePoint: NormPoint?
    @State private var noteDraft = ""
    @State private var confirmLeave = false
    @AppStorage("showStance") private var showStance = false
    @State private var fullScreen = false
    @State private var routePhoto: UIImage?
    @State private var showRoutePhotoPreview = false
    @State private var videoEraseBrush: CGPoint?
    @State private var videoEraseSnapshot: [ScannedHold]?
    @State private var videoErasedCount = 0

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    videoCard.id("video")
                    if !model.detectedWallHolds.isEmpty || model.detectedWallImage != nil { detectedHoldsBar }
                    if model.detectedClimbers.count > 1 { climberLockBar }
                    controls
                    importButton
                    toolsCard
                    if model.linkRoute?.photoFileName != nil || !model.routeBetaPayload.steps.isEmpty { routePhotoBetaCard }
                    if !model.routeMoves.isEmpty { movesCard }
                    insightCard
                    TechniqueCard(model: model, showStance: $showStance)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .onChange(of: model.placingType) { _, type in
                // Make sure the video is visible while placing a marker
                if type != nil { withAnimation { proxy.scrollTo("video", anchor: .top) } }
            }
            .onChange(of: model.editingWallHolds) { _, editing in
                if editing { withAnimation { proxy.scrollTo("video", anchor: .top) } }
            }
        }
        .background(Color.paper)
        .overlay {
            if let progress = model.saveProgress {
                ZStack {
                    Color.black.opacity(0.35).ignoresSafeArea()
                    VStack(spacing: 12) {
                        Text("Saving video…").font(.headline).foregroundStyle(Color.ink)
                        ProgressView(value: progress).tint(.ink)
                        Text("\(Int(progress * 100))%").font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
                    }
                    .padding(22)
                    .frame(width: 260)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        // Custom back button (this also turns off swipe-back) so unsaved work is never lost silently
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { leave() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").fontWeight(.semibold)
                        Text("Back")
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { done() }.fontWeight(.bold)
            }
        }
        .confirmationDialog(model.savedAttempt == nil ? "Save this attempt?" : "Save your markers?",
                            isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("Save") { done() }
            Button("Discard changes", role: .destructive) { dismiss() }
            Button("Keep editing", role: .cancel) {}
        } message: {
            Text(model.savedAttempt == nil
                 ? "This video and its markers aren't saved yet."
                 : "You changed the markers on this attempt.")
        }
        .task {
            model.context = ctx
            model.pendingStartMs = startAtMs
            if savedAttempt == nil { model.linkRoute = route }
            model.start(savedAttempt: savedAttempt, videoURL: videoURL, source: source)
            if let fileName = (savedAttempt?.route ?? route)?.photoFileName {
                routePhoto = await MediaFiles.loadPhoto(fileName, maxPixel: 1024)
            }
        }
        .onDisappear { model.pause(analyze: false) }
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            model.importProgress = 0
            Task {
                if let url = await PickedMovie.load(item, progress: { model.importProgress = $0 }) {
                    model.importVideo(url)
                } else {
                    Toast.show("Couldn't import that video")
                }
                model.importProgress = nil
                pickerItem = nil
            }
        }
        .sheet(isPresented: $showSave) {
            SaveAttemptSheet(preselected: route) { route, sent, note in
                Task {
                    await model.saveNew(route: route, sent: sent, note: note, in: ctx)
                    try? await Task.sleep(for: .milliseconds(350)) // let the sheet finish closing
                    dismiss()
                }
            }
        }
        .alert("Add a note", isPresented: Binding(get: { notePoint != nil }, set: { if !$0 { notePoint = nil } })) {
            TextField("e.g. drop knee here", text: $noteDraft)
            Button("Add") {
                let text = noteDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                if let point = notePoint, !text.isEmpty { model.addMarker(.note, at: point, text: text) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// Back: ask first if there's an unsaved video or changed markers.
    private func leave() {
        if model.hasUnsavedWork {
            model.pause(analyze: false)
            confirmLeave = true
        } else {
            dismiss()
        }
    }

    /// Done: save a new attempt (or the markers of a saved one), or just close.
    private func done() {
        if model.savedAttempt == nil {
            showSave = true
        } else if model.markersChanged {
            model.saveMarkers(in: ctx)
            dismiss()
        } else {
            dismiss()
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Eyebrow("Beta analyzer")
            Text(model.title).font(.title2.weight(.heavy)).foregroundStyle(Color.ink)
            Text(model.subtitle).font(.subheadline).foregroundStyle(Color.muted)
        }
    }

    // MARK: Video + overlay

    private var videoCard: some View {
        GeometryReader { geo in
            let full = CGRect(origin: .zero, size: geo.size)
            let rect = model.presentationSize.width > 0
                ? AVMakeRect(aspectRatio: model.presentationSize, insideRect: full)
                : full
            ZStack {
                Color.ink
                if model.hasVideo {
                    PlayerLayerView(player: model.player)
                }
                overlay(rect: rect)
                if !model.hasVideo {
                    placeholder
                } else if !model.isPlaying && model.placingType == nil && !model.editingWallHolds {
                    Button { model.togglePlay() } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 28, weight: .bold))
                            .foregroundStyle(Color.ink)
                            .frame(width: 72, height: 72)
                            .background(Color.lime, in: Circle())
                            .shadow(radius: 8)
                    }
                    .accessibilityLabel("Play")
                }
            }
        }
        .frame(height: 460)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(alignment: .topTrailing) {
            if model.hasVideo && model.placingType == nil {
                Button { fullScreen = true } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Color.black.opacity(0.55), in: Circle())
                }
                .accessibilityLabel("Full screen")
                .padding(12)
            }
        }
        .fullScreenCover(isPresented: $fullScreen) {
            AnalyzerFullScreen(model: model, showStance: $showStance)
        }
        .overlay(alignment: .topLeading) {
            HStack(spacing: 6) {
                Circle().fill(model.analysisDone ? Color.lime : Color.gold).frame(width: 8, height: 8)
                Text(model.badge).font(.caption.weight(.bold)).foregroundStyle(.white)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.black.opacity(0.55), in: Capsule())
            .padding(12)
            .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            // Import, then analysis: a real progress bar instead of a spinner
            if let value = model.importProgress ?? model.analysisProgress {
                VStack(alignment: .leading, spacing: 6) {
                    LabeledProgressBar(title: model.importProgress != nil ? "Importing video" : "Analyzing your climb",
                                       value: value, dark: true)
                    if model.importProgress == nil {
                        Text("You can already play the video and place markers.")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
                .padding(14)
                .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(12)
                .allowsHitTesting(false)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: model.analysisProgress == nil)
    }

    private func overlay(rect: CGRect) -> some View {
        TimelineView(.animation(minimumInterval: nil, paused: !model.isPlaying)) { _ in
            // While playing, read the player's clock every screen refresh so the skeleton moves smoothly
            let ms = model.isPlaying ? model.liveMs() : model.positionMs
            AnalyzerOverlay(
                videoRect: rect,
                demo: !model.hasVideo,
                pose: model.displayPose(at: ms),
                trajectory: model.clip?.hipPath ?? [],
                markers: model.markers,
                timeMs: Int(ms),
                placing: model.placingType,
                showStance: showStance,
                detectedHolds: model.showDetectedHolds ? model.detectedWallHolds.filter(\.inActiveRoute) : [],
                editingHolds: model.editingWallHolds,
                eraseBrushPoint: videoEraseBrush
            )
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    guard model.editingWallHolds else { return }
                    let moved = hypot(value.translation.width, value.translation.height) > 8
                    if moved {
                        if videoEraseSnapshot == nil {
                            videoEraseSnapshot = model.detectedWallHolds
                            videoErasedCount = 0
                        }
                        videoEraseBrush = value.location
                        guard rect.contains(value.location) else { return }
                        let pt = NormPoint(
                            x: min(max((value.location.x - rect.minX) / rect.width, 0), 1),
                            y: min(max((value.location.y - rect.minY) / rect.height, 0), 1)
                        )
                        videoErasedCount += model.eraseWallHolds(near: pt)
                    }
                }
                .onEnded { value in
                    if let snap = videoEraseSnapshot {
                        videoEraseBrush = nil
                        videoEraseSnapshot = nil
                        let total = videoErasedCount
                        videoErasedCount = 0
                        if total > 0 {
                            Toast.undo("Erased \(total) \(total == 1 ? "hold" : "holds")") {
                                model.detectedWallHolds = snap
                            }
                        }
                        return
                    }
                    guard rect.contains(value.location) else { return }
                    let point = NormPoint(
                        x: min(max((value.location.x - rect.minX) / rect.width, 0), 1),
                        y: min(max((value.location.y - rect.minY) / rect.height, 0), 1)
                    )
                    if model.editingWallHolds {
                        model.handleWallHoldTap(at: point)
                        return
                    }
                    guard let type = model.placingType else { return }
                    model.placingType = nil
                    if type == .note {
                        noteDraft = ""
                        notePoint = point
                    } else {
                        model.addMarker(type, at: point, text: nil)
                    }
                }
        )
        .allowsHitTesting(model.placingType != nil || model.editingWallHolds) // let taps/drags through when not placing/editing
    }

    private var placeholder: some View {
        VStack(spacing: 12) {
            Spacer()
            PhotosPicker(selection: $pickerItem, matching: .videos) {
                Label("Import a climbing video", systemImage: "square.and.arrow.down")
                    .font(.headline)
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(Color.lime, in: Capsule())
            }
            Text("The skeleton above is a preview of the analysis.")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.7))
                .padding(.bottom, 18)
        }
    }

    private var detectedHoldsBar: some View {
        let activeCount = model.detectedWallHolds.filter(\.inActiveRoute).count
        let hasTop = model.markers.contains { $0.type == .top }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(Color.sbGreen)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.editingWallHolds
                         ? "Editing holds (\(activeCount) active)"
                         : "Auto-detected \(activeCount) holds on wall")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.ink)
                    Text(model.editingWallHolds
                         ? "Swipe across holds to mass-delete · tap empty wall to add."
                         : "Wrong color or hold? Switch color below or tap Edit.")
                        .font(.caption2)
                        .foregroundStyle(Color.muted)
                }
                Spacer()
                Button(model.editingWallHolds ? "Done" : "Edit") {
                    if !model.editingWallHolds {
                        if model.isPlaying { model.pause(analyze: true) }
                        model.placingType = nil
                        model.showDetectedHolds = true
                    }
                    model.editingWallHolds.toggle()
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(model.editingWallHolds ? Color.ink : .white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(model.editingWallHolds ? Color.lime : Color.ink, in: Capsule())

                Button(model.showDetectedHolds ? "Hide" : "Show") {
                    model.showDetectedHolds.toggle()
                    if !model.showDetectedHolds { model.editingWallHolds = false }
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.paper, in: Capsule())
            }

            // Switch detected color route in 1 tap
            if model.detectedWallClusters.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(model.detectedWallClusters) { cluster in
                            Button {
                                model.selectWallCluster(cluster)
                            } label: {
                                ChipLabel(
                                    text: cluster.name,
                                    selected: model.activeWallClusterId == cluster.id,
                                    dot: Color(hex: cluster.colorHex)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            // Quick actions to use annotations for guided detection, change/remove Top, clear holds, or save to route
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if model.detectedWallImage != nil {
                        Button {
                            Task { await model.detectHoldsFromAnnotations() }
                        } label: {
                            Label(model.detectingGuidedHolds ? "Scanning…" : "Detect from Annotations", systemImage: "wand.and.stars")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color.ink)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.lime, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(model.detectingGuidedHolds)
                    }

                    Button {
                        model.startPlacing(.top)
                    } label: {
                        Label(hasTop ? "Change Top" : "Set Top", systemImage: "flag.checkered")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.gold.opacity(0.35), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    if hasTop {
                        Button {
                            model.removeMarkers(of: .top)
                        } label: {
                            Label("Remove Top", systemImage: "xmark.circle")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color.danger)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.paper, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    if model.linkRoute != nil && !model.detectedWallHolds.isEmpty {
                        Button("Sync to Route Photo") {
                            Task { await model.applyDetectedHoldsToLinkedRoute(in: ctx) }
                            model.editingWallHolds = false
                        }
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.ink, in: Capsule())
                        .buttonStyle(.plain)
                    }

                    if !model.detectedWallHolds.isEmpty {
                        Button("Clear holds") {
                            model.clearDetectedWallHolds()
                        }
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.danger)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.paper, in: Capsule())
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .card(padding: 12)
    }

    private var climberLockBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Eyebrow("Multiple climbers detected · tap to lock")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(model.detectedClimbers.enumerated()), id: \.element.id) { idx, box in
                        let selected = model.lockedClimber?.id == box.id
                        Button {
                            model.lockClimber(box)
                        } label: {
                            ChipLabel(
                                text: "Climber \(idx + 1)",
                                selected: selected,
                                dot: selected ? .limeDark : .muted
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .card(padding: 12)
    }

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: 12) {
            Button { model.togglePlay() } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.headline)
                    .foregroundStyle(Color.ink)
                    .frame(width: 42, height: 42)
                    .background(Color.lime, in: Circle())
            }
            .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
            Text(Fmt.clock(Int(model.positionMs)))
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(Color.ink)
            Slider(
                value: Binding(get: { model.positionMs }, set: { model.scrub(to: $0) }),
                in: 0...Double(max(model.durationMs, 1)),
                onEditingChanged: { model.scrubbingChanged($0) }
            )
            .tint(.ink)
            .disabled(!model.hasVideo)
            Text(Fmt.clock(model.durationMs))
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(Color.muted)
            Button(model.speedLabels[model.speedIndex]) { model.cycleSpeed() }
                .font(.caption.weight(.heavy))
                .foregroundStyle(Color.ink)
                .frame(width: 44, height: 32)
                .background(Color.paper, in: Capsule())
                .overlay(Capsule().stroke(Color.line))
        }
        .card(padding: 12)
    }

    private var importButton: some View {
        PhotosPicker(selection: $pickerItem, matching: .videos) {
            Label(model.hasVideo ? "Import a different video" : "Import video", systemImage: "square.and.arrow.down")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Color.ink)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(Color.white, in: Capsule())
                .overlay(Capsule().stroke(Color.line))
        }
    }

    // MARK: Annotation tools

    private var toolsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow("Annotation tools")
            Text("Mark the movement & grip").font(.headline).foregroundStyle(Color.ink)
            Text("Pick a grip (optional) and a marker, then tap the hold on the paused video. Your markers can also guide hold detection.")
                .font(.subheadline)
                .foregroundStyle(Color.muted)

            // Grip type selector for video annotations
            VStack(alignment: .leading, spacing: 6) {
                Eyebrow("Grip tag for next marker")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Button { model.selectedGrip = nil } label: {
                            ChipLabel(text: "No grip", selected: model.selectedGrip == nil)
                        }
                        .buttonStyle(.plain)
                        ForEach(GripType.allCases) { grip in
                            Button {
                                model.selectedGrip = (model.selectedGrip == grip ? nil : grip)
                            } label: {
                                ChipLabel(text: grip.rawValue, selected: model.selectedGrip == grip)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            markerRow(1, .start, title: "Start hold", fallback: "Opening position")
            markerRow(2, .crux, title: "Crux hold", fallback: "Hardest move")
            markerRow(3, .top, title: "Finish hold", fallback: "Finish position")

            Eyebrow("More markers").padding(.top, 4)
            FlowLayout {
                ForEach(BetaMarkerType.allCases.filter { !$0.single || $0 == .fall }, id: \.self) { type in
                    Button { model.startPlacing(type) } label: {
                        ChipLabel(text: "+ \(type.label)", selected: model.placingType == type, dot: type.color)
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider().padding(.vertical, 4)
            if model.markers.isEmpty {
                Text("No markers yet.").font(.subheadline).foregroundStyle(Color.muted)
            } else {
                ForEach(model.markers) { marker in
                    HStack(spacing: 8) {
                        Circle().fill(marker.type.color).frame(width: 12, height: 12)
                        Text(Fmt.clock(marker.timeMs))
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(Color.muted)
                        Text(marker.type == .note ? "Note: \(marker.text ?? "")" : marker.type.label)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.ink)
                            .lineLimit(1)
                        Spacer()
                        // Tag or change grip on any placed marker
                        Menu {
                            Button("No grip") { model.updateMarkerGrip(marker, to: nil) }
                            ForEach(GripType.allCases) { grip in
                                Button(grip.rawValue) { model.updateMarkerGrip(marker, to: grip) }
                            }
                        } label: {
                            Text(marker.gripType?.rawValue ?? "+ Grip")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(marker.gripType != nil ? Color.ink : Color.muted)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(marker.gripType != nil ? Color.lime : Color.paper, in: Capsule())
                        }
                        Button { model.remove(marker) } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Color.muted)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove marker")
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { model.jump(to: marker.timeMs) }
                }
            }
        }
        .card()
    }

    /// Bridges the route's annotated wall photo & hold close-ups right into the video analyzer.
    private var routePhotoBetaCard: some View {
        let payload = model.routeBetaPayload
        let steps = payload.steps.sorted { $0.stepNumber < $1.stepNumber }
        let routeMarks = RouteMarks.fromJSON(model.linkRoute?.photoMarks)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Route photo & hold close-ups")
                    Text("Picture beta linked to video").font(.headline).foregroundStyle(Color.ink)
                }
                Spacer()
                if routePhoto != nil {
                    Button(showRoutePhotoPreview ? "Hide photo" : "Show photo") {
                        withAnimation { showRoutePhotoPreview.toggle() }
                    }
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.paper, in: Capsule())
                }
            }

            if showRoutePhotoPreview, let routePhoto {
                RoutePhotoCanvas(image: routePhoto, marks: routeMarks, betaPayload: payload, compact: true)
                    .frame(height: 210)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }

            if !steps.isEmpty {
                Text("Pause on a move, then tap a hold card to link it to this moment. Tap a linked hold to jump there.")
                    .font(.caption)
                    .foregroundStyle(Color.muted)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(steps) { step in
                            Button {
                                if let t = step.linkedVideoTimeMs {
                                    model.jump(to: t)
                                } else {
                                    model.linkBetaStep(step, in: ctx)
                                }
                            } label: {
                                VStack(spacing: 4) {
                                    if let crop = MediaFiles.loadHoldCrop(step.closeUpFileName) {
                                        Image(uiImage: crop)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 58, height: 58)
                                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 12)
                                                    .stroke(step.linkedVideoTimeMs != nil ? Color.lime : Color.line, lineWidth: 2)
                                            )
                                    }
                                    Text(step.shortBadge)
                                        .font(.caption2.weight(.heavy))
                                        .foregroundStyle(step.limb.textColor)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(step.limb.badgeColor, in: Capsule())
                                    Text(step.gripType.rawValue)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(Color.ink)
                                    Text(step.linkedVideoTimeMs.map(Fmt.clock) ?? "Tap to link")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(step.linkedVideoTimeMs != nil ? Color.sbGreen : Color.muted)
                                }
                                .padding(8)
                                .background(Color.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button { model.linkBetaStep(step, in: ctx) } label: {
                                    Label("Link to \(Fmt.clock(Int(model.positionMs)))", systemImage: "link")
                                }
                                if let t = step.linkedVideoTimeMs {
                                    Button { model.jump(to: t) } label: {
                                        Label("Jump to \(Fmt.clock(t))", systemImage: "play")
                                    }
                                    Button(role: .destructive) { model.unlinkBetaStep(step, in: ctx) } label: {
                                        Label("Unlink", systemImage: "xmark")
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .card()
    }

    /// The numbered moves from the route photo: tap one to link it to this moment of the video,
    /// tap a linked one to jump there.
    private var movesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow("Route photo moves")
            Text("Link each move to the video").font(.headline).foregroundStyle(Color.ink)
            Text("Pause on a move, then tap its number. Linked moves jump the video there, and \"Watch in video\" on the route photo opens this moment.")
                .font(.subheadline)
                .foregroundStyle(Color.muted)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(model.routeMoves) { move in
                        let linked = model.moveLinks[move.id]
                        Button {
                            if let linked { model.jump(to: linked) } else { model.linkMove(move) }
                        } label: {
                            VStack(spacing: 4) {
                                Text("\(move.number)")
                                    .font(.headline.weight(.heavy))
                                    .foregroundStyle(Color.ink)
                                    .frame(width: 40, height: 40)
                                    .background(linked == nil ? Color.paper : move.kind.color, in: Circle())
                                    .overlay(Circle().stroke(move.kind.color, lineWidth: linked == nil ? 2 : 0))
                                Text(linked.map(Fmt.clock) ?? move.kind.label)
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(linked == nil ? Color.muted : Color.ink)
                            }
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button { model.linkMove(move) } label: {
                                Label("Link to \(Fmt.clock(Int(model.positionMs)))", systemImage: "link")
                            }
                            if let linked {
                                Button { model.jump(to: linked) } label: {
                                    Label("Jump to \(Fmt.clock(linked))", systemImage: "play")
                                }
                                Button(role: .destructive) { model.unlinkMove(move) } label: {
                                    Label("Unlink", systemImage: "xmark")
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            Text("\(model.moveLinks.count) of \(model.routeMoves.count) moves linked · touch and hold a move to relink or unlink")
                .font(.caption)
                .foregroundStyle(Color.muted)
        }
        .card()
    }

    /// Start / Crux / Finish rows: tap to place (or move), touch and hold to remove.
    private func markerRow(_ number: Int, _ type: BetaMarkerType, title: String, fallback: String) -> some View {
        let placed = model.markers.first { $0.type == type }
        let placing = model.placingType == type
        return Button { model.startPlacing(type) } label: {
            HStack(spacing: 12) {
                Text("\(number)")
                    .font(.headline.weight(.heavy))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(type.color, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.bold)).foregroundStyle(Color.ink)
                    Text(placing ? "Tap the spot on the video…"
                         : placed.map { "At \(Fmt.clock($0.timeMs)) ✓ · tap to move, hold to remove" } ?? fallback)
                        .font(.caption)
                        .foregroundStyle(Color.muted)
                }
                Spacer()
                if placed != nil {
                    Button {
                        model.removeMarkers(of: type)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(Color.muted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(type.label.lowercased()) marker")
                }
                Image(systemName: placed != nil ? "checkmark.circle.fill" : "plus.circle")
                    .font(.title3)
                    .foregroundStyle(placed != nil ? Color.sbGreen : Color.muted)
            }
            .padding(10)
            .background(placing ? Color.lime.opacity(0.5) : Color.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            if placed != nil {
                Button(role: .destructive) { model.removeMarkers(of: type) } label: {
                    Label("Remove \(type.label.lowercased()) marker", systemImage: "trash")
                }
            }
        }
    }

    private var insightCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow("Movement insight")
            if let insights = model.insights {
                HStack(spacing: 8) {
                    InsightStat(value: Fmt.seconds(insights.timeOnWallMs), caption: "on the wall")
                    InsightStat(value: "\(Int(insights.highPoint * 100))%", caption: "high point")
                    InsightStat(value: "\(insights.rests.count)", caption: insights.rests.count == 1 ? "rest" : "rests")
                    InsightStat(value: insights.fallTimeMs.map(Fmt.clock) ?? "–", caption: "fell at",
                                tint: insights.fallTimeMs == nil ? .ink : .coral)
                }
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(insights.sentences(markers: model.markers, sent: model.savedAttempt?.sent), id: \.self) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Circle().fill(Color.limeDark).frame(width: 6, height: 6)
                            Text(line).font(.subheadline).foregroundStyle(Color.ink)
                        }
                    }
                }
                Text("High point is where your highest hand got to, as a share of the video's height.")
                    .font(.caption2)
                    .foregroundStyle(Color.muted)
            } else {
                Text(model.summary).font(.subheadline).foregroundStyle(Color.ink)
            }
        }
        .card()
    }
}

/// Draws the analysis on top of the video: the skeleton, the hip path across the clip, and
/// the markers (faded in around their moment). Everything is stored as fractions of the video
/// frame and mapped into [videoRect], where the video is actually shown.
struct AnalyzerOverlay: View {
    let videoRect: CGRect
    let demo: Bool
    let pose: PoseLandmarks?
    let trajectory: [NormPoint]
    let markers: [BetaMarker]
    let timeMs: Int
    let placing: BetaMarkerType?
    /// Draw the base of support: feet-to-hips triangle and a plumb line from the hips.
    var showStance = false
    /// Optional auto-detected wall holds from frame 1.
    var detectedHolds: [ScannedHold] = []
    /// Highlights hold boxes with a remove badge when the user is editing detected holds on the video.
    var editingHolds = false
    /// Active drag-to-erase brush position in screen space while sweeping holds away.
    var eraseBrushPoint: CGPoint? = nil

    private static let bones: [(PoseJoint, PoseJoint)] = [
        (.nose, .neck),
        (.leftShoulder, .rightShoulder),
        (.leftShoulder, .leftElbow), (.leftElbow, .leftWrist),
        (.rightShoulder, .rightElbow), (.rightElbow, .rightWrist),
        (.leftShoulder, .leftHip), (.rightShoulder, .rightHip), (.leftHip, .rightHip),
        (.leftHip, .leftKnee), (.leftKnee, .leftAnkle),
        (.rightHip, .rightKnee), (.rightKnee, .rightAnkle)
    ]

    var body: some View {
        Canvas { ctx, size in
            if demo {
                drawDemo(ctx, size: size)
                return
            }
            let r = videoRect.width > 0 ? videoRect : CGRect(origin: .zero, size: size)
            func pt(_ p: NormPoint) -> CGPoint { CGPoint(x: r.minX + p.x * r.width, y: r.minY + p.y * r.height) }

            // 0. Auto-detected wall holds reshaped to their actual hold contours (beneath skeleton)
            for hold in detectedHolds {
                let shape = hold.shapePath(in: r)
                ctx.fill(shape, with: .color(Color(hex: hold.colorHex).opacity(editingHolds ? 0.30 : 0.18)))
                ctx.stroke(shape, with: .color(editingHolds ? Color.coral : Color.lime.opacity(0.85)), lineWidth: editingHolds ? 2.2 : 1.6)
                if editingHolds {
                    let bx = r.minX + (hold.x + hold.w / 2) * r.width
                    let by = r.minY + (hold.y - hold.h / 2) * r.height
                    let badge = Path(ellipseIn: CGRect(x: bx - 8, y: by - 8, width: 16, height: 16))
                    ctx.fill(badge, with: .color(.coral))
                    let xMark = ctx.resolve(Text("×").font(.system(size: 11, weight: .heavy)).foregroundColor(.white))
                    ctx.draw(xMark, at: CGPoint(x: bx, y: by))
                }
            }

            // 1. Hip movement path across the clip
            if trajectory.count >= 2 {
                var path = Path()
                path.move(to: pt(trajectory[0]))
                for p in trajectory.dropFirst() { path.addLine(to: pt(p)) }
                ctx.stroke(path, with: .color(.gold), style: StrokeStyle(lineWidth: 3, lineJoin: .round, dash: [6, 5]))
            }

            // 2. Base of support (the "triangle"), under the skeleton — context-aware so dynos/flags/hooks don't trigger offside alarms
            if showStance, let pose, let stance = TechniqueReport.contextualStance(of: pose),
               let la = pose[.leftAnkle], let ra = pose[.rightAnkle], let lh = pose[.leftHip], let rh = pose[.rightHip] {
                let hip = pt(NormPoint(x: (lh.x + rh.x) / 2, y: (lh.y + rh.y) / 2))
                let color: Color = switch stance {
                case .triangle: .lime
                case .narrow: .gold
                case .offside: .coral
                }
                var tri = Path()
                tri.move(to: pt(la)); tri.addLine(to: hip); tri.addLine(to: pt(ra)); tri.closeSubpath()
                ctx.fill(tri, with: .color(color.opacity(0.28)))
                ctx.stroke(tri, with: .color(color), style: StrokeStyle(lineWidth: 3, lineJoin: .round))
                var plumb = Path()
                plumb.move(to: hip)
                plumb.addLine(to: CGPoint(x: hip.x, y: max(pt(la).y, pt(ra).y) + 12))
                ctx.stroke(plumb, with: .color(.white.opacity(0.8)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                let word = switch stance {
                case .triangle: "TRIANGLE"
                case .narrow: "FEET WIDER"
                case .offside: "HIPS OVER FEET"
                }
                Self.drawPin(ctx, at: CGPoint(x: hip.x, y: max(pt(la).y, pt(ra).y) + 34), label: word, color: color)
            }

            // 3. Skeleton for the current frame
            if let pose {
                var bones = Path()
                for (a, b) in Self.bones {
                    if let p1 = pose[a], let p2 = pose[b] {
                        bones.move(to: pt(p1))
                        bones.addLine(to: pt(p2))
                    }
                }
                ctx.stroke(bones, with: .color(.white.opacity(0.86)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                for joint in PoseJoint.allCases {
                    if let p = pose[joint] { Self.drawJoint(ctx, pt(p)) }
                }
            }

            // 4. Markers: only around the moment they belong to (fade in / fade out)
            for marker in markers {
                let alpha = marker.alpha(at: timeMs)
                if alpha > 0.01 {
                    Self.drawPin(ctx, at: pt(marker.point), label: marker.pinLabel, color: marker.type.color, alpha: alpha)
                }
            }

            // 5. Placement / hold-editing hint
            if let placing {
                ctx.fill(Path(r), with: .color(.black.opacity(0.35)))
                let what = placing == .note ? "where the note goes" : "the \(placing.label.lowercased()) spot"
                let text = ctx.resolve(Text("Tap \(what)").font(.system(size: 14, weight: .bold)).foregroundColor(.white))
                ctx.draw(text, at: CGPoint(x: r.midX, y: r.minY + 40))
            } else if editingHolds {
                let banner = CGRect(x: r.midX - 145, y: r.minY + 18, width: 290, height: 28)
                ctx.fill(Path(roundedRect: banner, cornerRadius: 14), with: .color(.black.opacity(0.65)))
                let text = ctx.resolve(Text("Swipe to mass-delete · tap wall to add").font(.system(size: 12, weight: .bold)).foregroundColor(.white))
                ctx.draw(text, at: CGPoint(x: banner.midX, y: banner.midY))
            }

            if let brush = eraseBrushPoint {
                let radius: CGFloat = 24
                let ring = Path(ellipseIn: CGRect(x: brush.x - radius, y: brush.y - radius, width: radius * 2, height: radius * 2))
                ctx.fill(ring, with: .color(Color.coral.opacity(0.28)))
                ctx.stroke(ring, with: .color(Color.coral), style: StrokeStyle(lineWidth: 2.5, dash: [5, 4]))
            }
        }
    }

    private static func drawJoint(_ ctx: GraphicsContext, _ p: CGPoint) {
        let dot = Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8))
        ctx.fill(dot, with: .color(.lime))
        ctx.stroke(dot, with: .color(.ink), lineWidth: 1.5)
    }

    /// Pin with a dot at the exact tapped point and a label above it.
    static func drawPin(_ ctx: GraphicsContext, at p: CGPoint, label: String, color: Color, alpha: Double = 1) {
        var c = ctx
        c.opacity = alpha
        let dot = Path(ellipseIn: CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14))
        c.fill(dot, with: .color(color))
        c.stroke(dot, with: .color(.white), lineWidth: 1.5)
        let text = c.resolve(Text(label).font(.system(size: 10, weight: .heavy)).foregroundColor(.white))
        let size = text.measure(in: CGSize(width: 300, height: 40))
        let tag = CGRect(x: p.x - size.width / 2 - 6, y: p.y - 30, width: size.width + 12, height: 17)
        c.fill(Path(roundedRect: tag, cornerRadius: 8), with: .color(color))
        c.draw(text, at: CGPoint(x: tag.midX, y: tag.midY))
    }

    /// Static design preview (no video loaded).
    private func drawDemo(_ ctx: GraphicsContext, size: CGSize) {
        let w = size.width, h = size.height
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * w, y: y * h) }

        var trail = Path()
        trail.move(to: p(0.42, 0.78))
        trail.addCurve(to: p(0.48, 0.42), control1: p(0.46, 0.65), control2: p(0.38, 0.52))
        trail.addCurve(to: p(0.50, 0.22), control1: p(0.52, 0.35), control2: p(0.44, 0.28))
        ctx.stroke(trail, with: .color(.gold), style: StrokeStyle(lineWidth: 3, lineJoin: .round, dash: [6, 5]))

        let pts: [String: CGPoint] = [
            "head": p(0.48, 0.32), "neck": p(0.48, 0.37),
            "ls": p(0.40, 0.38), "rs": p(0.56, 0.38), "le": p(0.32, 0.28), "re": p(0.62, 0.30),
            "lw": p(0.28, 0.20), "rw": p(0.68, 0.20), "lh": p(0.43, 0.52), "rh": p(0.53, 0.52),
            "lk": p(0.38, 0.66), "rk": p(0.58, 0.64), "la": p(0.36, 0.80), "ra": p(0.60, 0.78)
        ]
        let links = [("head", "neck"), ("neck", "ls"), ("neck", "rs"), ("ls", "le"), ("le", "lw"), ("rs", "re"),
                     ("re", "rw"), ("ls", "lh"), ("rs", "rh"), ("lh", "rh"), ("lh", "lk"), ("lk", "la"),
                     ("rh", "rk"), ("rk", "ra")]
        var bones = Path()
        for (a, b) in links {
            if let p1 = pts[a], let p2 = pts[b] {
                bones.move(to: p1)
                bones.addLine(to: p2)
            }
        }
        ctx.stroke(bones, with: .color(.white.opacity(0.86)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        for point in pts.values { Self.drawJoint(ctx, point) }

        Self.drawPin(ctx, at: p(0.36, 0.82), label: "START", color: BetaMarkerType.start.color)
        Self.drawPin(ctx, at: p(0.28, 0.20), label: "CRUX", color: BetaMarkerType.crux.color)
        Self.drawPin(ctx, at: p(0.50, 0.15), label: "FINISH", color: BetaMarkerType.top.color)
    }
}

private struct InsightStat: View {
    let value: String
    let caption: String
    var tint: Color = .ink

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(.title3, design: .rounded).weight(.heavy))
                .foregroundStyle(tint)
                .minimumScaleFactor(0.7)
                .lineLimit(1)
            Text(caption).font(.caption2).foregroundStyle(Color.muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
