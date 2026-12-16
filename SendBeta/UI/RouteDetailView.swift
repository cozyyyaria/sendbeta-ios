import SwiftUI
import SwiftData
import PhotosUI

/// One route: notes, tags, rating, status, its wall photo with the beta, and the attempt history.
struct RouteDetailView: View {
    let route: Route

    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss

    @State private var pushed: AppRoute?
    @State private var editingRoute = false
    @State private var showLogOptions = false
    @State private var showQuickLog = false
    @State private var editingAttempt: Attempt?
    @State private var deletingAttempt: Attempt?
    @State private var attachingAttempt: Attempt?
    @State private var attachVideoItem: PhotosPickerItem?
    @State private var showAttachVideoPicker = false
    @State private var attachingVideo = false

    // Route photo
    @State private var photo: UIImage?
    @State private var showPhotoOptions = false
    @State private var showCamera = false
    @State private var showLibrary = false
    @State private var libraryItem: PhotosPickerItem?
    @State private var pendingReplace: PhotoSource?
    @State private var confirmRemovePhoto = false
    @State private var detectingHolds = false
    @State private var dimPhotoPreview = true

    private enum PhotoSource { case camera, library }

    var body: some View {
        Group {
            if route.isDeleted || route.modelContext == nil {
                ContentUnavailableView("Route deleted", systemImage: "trash")
            } else {
                content
            }
        }
        .background(Color.paper)
        .navigationDestination(item: $pushed) { $0.view }
    }

    private var marks: [RouteMark] { RouteMarks.fromJSON(route.photoMarks) }
    private var betaPayload: RouteBetaPayload { RouteBetaPayload.decode(route.betaSequenceJSON) }
    private var attempts: [Attempt] { route.sortedAttempts }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                banner
                quickTickCard
                notesCard
                photoCard
                actions
                if route.attempts.contains(where: { $0.highPoint != nil }) {
                    HighPointChart(attempts: attempts.reversed())
                }
                if route.attempts.filter({ $0.videoFileName != nil }).count >= 2 {
                    Button {
                        pushed = .compare(route)
                    } label: {
                        Label("Compare two attempts", systemImage: "rectangle.split.2x1")
                    }
                    .buttonStyle(OutlineButtonStyle())
                }
                historyCard
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .navigationTitle(route.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                ShareLink(item: "I'm projecting \(route.name) (\(route.grade)) at \(route.gymLabel) 🧗 — tracked with SendBeta") {
                    Image(systemName: "square.and.arrow.up")
                }
                Button { editingRoute = true } label: { Image(systemName: "pencil") }
                    .accessibilityLabel("Edit route")
            }
        }
        .sheet(isPresented: $editingRoute) {
            RouteFormView(existing: route, onDelete: {
                // Leave this screen first, then delete (so it never shows a deleted route)
                dismiss()
                DataStore.deleteSoon(route, in: ctx)
            })
        }
        .sheet(isPresented: $showQuickLog) {
            AttemptFormView(route: route, existing: nil)
        }
        .sheet(item: $editingAttempt) { attempt in
            AttemptFormView(route: route, existing: attempt)
        }
        .confirmationDialog("Log an attempt", isPresented: $showLogOptions, titleVisibility: .visible) {
            Button("Record or import a video") { pushed = .capture(route) }
            Button("Quick log (no video)") { showQuickLog = true }
        }
        .alert("Delete this attempt?",
               isPresented: Binding(get: { deletingAttempt != nil }, set: { if !$0 { deletingAttempt = nil } }),
               presenting: deletingAttempt) { attempt in
            Button("Delete", role: .destructive) { DataStore.delete(attempt, in: ctx) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its saved video and annotations are deleted too.")
        }
        // Photo: camera, library, remove
        .confirmationDialog(route.photoFileName == nil ? "Add a route photo" : "Route photo",
                            isPresented: $showPhotoOptions, titleVisibility: .visible) {
            if CameraPicker.isAvailable {
                Button("Take photo (auto-detect holds)") { choose(.camera) }
            }
            Button("Choose from library (auto-detect holds)") { choose(.library) }
            Button("Open Wall Scanner") { pushed = .wallScannerForRoute(route) }
            if route.photoFileName != nil {
                Button("Remove photo", role: .destructive) { confirmRemovePhoto = true }
            }
        }
        .alert("Replace the photo?",
               isPresented: Binding(get: { pendingReplace != nil }, set: { if !$0 { pendingReplace = nil } }),
               presenting: pendingReplace) { source in
            Button("Replace") { open(source) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The markers on the current photo will be cleared.")
        }
        .alert("Remove the photo?", isPresented: $confirmRemovePhoto) {
            Button("Remove", role: .destructive) { DataStore.removePhoto(from: route, in: ctx) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its markers are removed too.")
        }
        .photosPicker(isPresented: $showLibrary, selection: $libraryItem, matching: .images)
        .photosPicker(isPresented: $showAttachVideoPicker, selection: $attachVideoItem, matching: .videos)
        .onChange(of: attachVideoItem) { _, item in
            guard let item, let target = attachingAttempt else { return }
            attachingVideo = true
            Task {
                if let url = await PickedMovie.load(item, progress: { _ in }),
                   await DataStore.attachVideo(from: url, to: target, in: ctx) {
                    Toast.show("Video attached to attempt")
                } else {
                    Toast.show("Couldn't attach that video")
                }
                attachingVideo = false
                attachingAttempt = nil
                attachVideoItem = nil
            }
        }
        .onChange(of: libraryItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                    await savePhoto(image)
                } else {
                    Toast.show("Couldn't read that image")
                }
                libraryItem = nil
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker(mode: .photo, onPhoto: { image in Task { await savePhoto(image) } })
                .ignoresSafeArea()
        }
        .task(id: route.photoFileName) {
            photo = await MediaFiles.loadPhoto(route.photoFileName, maxPixel: 1280)?.normalizedUpImage()
        }
    }

    // MARK: Sections

    private var banner: some View {
        VStack(alignment: .leading, spacing: 14) {
            ZStack(alignment: .bottomLeading) {
                LinearGradient(colors: Grades.circuit(route.grade).map { [$0.color.opacity(0.55), $0.color.opacity(0.18)] }
                               ?? [RouteStyle.fill(route.color), RouteStyle.fill(route.color).opacity(0.45)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "figure.climbing")
                    .font(.system(size: 120))
                    .foregroundStyle(Color.ink.opacity(0.08))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(12)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(route.grade)
                            .font(.system(size: 44, weight: .heavy, design: .rounded))
                            .foregroundStyle(Color.ink)
                        if let circuit = Grades.circuit(route.grade) {
                            Text("circuit \(circuit.rangeLabel)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.ink.opacity(0.7))
                        }
                    }
                    Text(route.tagList.isEmpty ? "Add style tags with the edit button." : route.tagList.joined(separator: ", "))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.ink.opacity(0.75))
                }
                .padding(18)
            }
            .frame(height: 170)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))

            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Eyebrow("Route details")
                    Text(route.name).font(.title2.weight(.heavy)).foregroundStyle(Color.ink)
                    Label(route.gymLabel, systemImage: "mappin.and.ellipse")
                        .font(.subheadline)
                        .foregroundStyle(Color.muted)
                }
                Spacer()
                let stats = route.sendStats
                Text(stats.isFlash ? "Flash ⚡" : route.isSent ? "Sent ✓" : "Projecting")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(route.isSent && !stats.isFlash ? Color.white : Color.ink)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(stats.isFlash ? Color.gold : route.isSent ? Color.sbGreen : Color.lime, in: Capsule())
            }
            Label(route.sendStats.headline, systemImage: route.isSent ? "flag.checkered" : "arrow.clockwise")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.ink)
            HStack {
                Text(RouteStyle.stars(route.rating)).foregroundStyle(Color.gold).font(.subheadline.weight(.semibold))
                Spacer()
                GradeBadge(grade: route.grade, color: route.color)
            }
            if !route.tagList.isEmpty {
                FlowLayout {
                    ForEach(route.tagList, id: \.self) { ChipLabel(text: $0) }
                }
            }
        }
        .padding(.top, 8)
    }

    private var quickTickCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow("Quick tick (no video needed)")
            HStack(spacing: 8) {
                Button {
                    DataStore.logQuickTick(on: route, outcome: .attempt, in: ctx)
                } label: {
                    Label("+1 Tick", systemImage: "plus.circle.fill")
                }
                .buttonStyle(OutlineButtonStyle(compact: true))

                Button {
                    DataStore.logQuickTick(on: route, outcome: .send, in: ctx)
                } label: {
                    Label("Send", systemImage: "checkmark.circle.fill")
                }
                .buttonStyle(PrimaryButtonStyle(compact: true))

                Button {
                    DataStore.logQuickTick(on: route, outcome: .flash, in: ctx)
                } label: {
                    Label("Flash", systemImage: "bolt.fill")
                }
                .buttonStyle(DarkButtonStyle(compact: true))
            }
        }
        .card()
    }

    private var notesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Eyebrow("Personal beta")
            Text("Notes & cues").font(.headline).foregroundStyle(Color.ink)
            Text(route.notes.isEmpty ? "No notes yet. Tap edit to add your beta." : "“\(route.notes)”")
                .font(.body)
                .foregroundStyle(route.notes.isEmpty ? Color.muted : Color.ink)
        }
        .card()
    }

    private var photoTitle: String {
        let moves = betaPayload.steps.count + marks.filter { $0.kind.isMove }.count
        if route.photoFileName == nil { return "Wall & beta" }
        switch moves {
        case 0: return "Wall & beta · tap to mark your moves"
        case 1: return "Wall & beta · 1 move"
        default: return "Wall & beta · \(moves) moves"
        }
    }

    private var photoCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(photoTitle).font(.headline).foregroundStyle(Color.ink)
                Spacer()
                if detectingHolds {
                    HStack(spacing: 6) {
                        ProgressView().scaleEffect(0.75)
                        Text("Detecting holds…").font(.caption.weight(.semibold)).foregroundStyle(Color.sbGreen)
                    }
                }
            }
            if route.photoFileName != nil {
                ZStack(alignment: .topTrailing) {
                    RoutePhotoCanvas(
                        image: photo,
                        marks: marks,
                        betaPayload: betaPayload,
                        compact: true,
                        dimBackground: dimPhotoPreview && !betaPayload.holds.filter(\.inActiveRoute).isEmpty
                    )
                    .frame(height: 280)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .contentShape(Rectangle())
                    .onTapGesture { pushed = .photoEditor(route) }

                    if !betaPayload.holds.filter(\.inActiveRoute).isEmpty {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { dimPhotoPreview.toggle() }
                        } label: {
                            Label(dimPhotoPreview ? "Spotlight" : "Full Wall", systemImage: dimPhotoPreview ? "sun.max.fill" : "sun.max")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(dimPhotoPreview ? Color.ink : .white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(dimPhotoPreview ? Color.lime : Color.black.opacity(0.6), in: Capsule())
                        }
                        .padding(10)
                    }
                }
                if !betaPayload.steps.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(betaPayload.steps.sorted { $0.stepNumber < $1.stepNumber }) { step in
                                VStack(spacing: 4) {
                                    if let crop = MediaFiles.loadHoldCrop(step.closeUpFileName) {
                                        Image(uiImage: crop)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 52, height: 52)
                                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    }
                                    Text(step.shortBadge)
                                        .font(.caption2.weight(.heavy))
                                        .foregroundStyle(step.limb.textColor)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(step.limb.badgeColor, in: Capsule())
                                    Text(step.gripType.rawValue)
                                        .font(.caption2)
                                        .foregroundStyle(Color.muted)
                                }
                            }
                        }
                    }
                }
                HStack(spacing: 8) {
                    Button {
                        pushed = .photoEditor(route)
                    } label: {
                        Label(marks.isEmpty && betaPayload.steps.isEmpty ? "Mark beta" : "Edit beta", systemImage: "pencil")
                    }
                    .buttonStyle(PrimaryButtonStyle(compact: true))
                    Button {
                        pushed = .wallScannerForRoute(route)
                    } label: {
                        Label("Re-scan", systemImage: "camera.viewfinder")
                    }
                    .buttonStyle(OutlineButtonStyle(compact: true))
                    Button {
                        showPhotoOptions = true
                    } label: {
                        Image(systemName: "camera")
                    }
                    .buttonStyle(OutlineButtonStyle(compact: true))
                    .frame(width: 48)
                    .accessibilityLabel("Replace photo")
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "photo.on.rectangle.angled").font(.largeTitle).foregroundStyle(Color.muted)
                    Text("Snap or pick the wall — SendBeta automatically detects holds and groups them by color.")
                        .font(.subheadline)
                        .foregroundStyle(Color.muted)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .background(Color.paper, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                Button {
                    showPhotoOptions = true
                } label: {
                    Label(detectingHolds ? "Auto-detecting holds…" : "Add wall photo", systemImage: "camera")
                }
                .buttonStyle(PrimaryButtonStyle(compact: true))
                .disabled(detectingHolds)
            }
        }
        .card()
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button {
                pushed = .map(gym: route.gym)
            } label: {
                Label("View on map", systemImage: "map")
            }
            .buttonStyle(OutlineButtonStyle())
            Button {
                showLogOptions = true
            } label: {
                Label("Log an attempt", systemImage: "plus")
            }
            .buttonStyle(DarkButtonStyle())
        }
    }

    private var historyCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow("Attempt history")
            Text(attempts.count == 1 ? "1 recorded attempt" : "\(attempts.count) recorded attempts")
                .font(.headline)
                .foregroundStyle(Color.ink)
            if attempts.isEmpty {
                Text("No attempts yet. Log one to start tracking this project.")
                    .font(.subheadline)
                    .foregroundStyle(Color.muted)
            }
            ForEach(Array(attempts.enumerated()), id: \.element.persistentModelID) { index, attempt in
                let number = attempts.count - index // newest first
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        pushed = .analyzerSaved(attempt)
                    } label: {
                        AttemptRow(number: number, attempt: attempt,
                                   isFirstSend: route.sendStats.sentOnAttempt == number)
                    }
                    .buttonStyle(.plain)
                    if attempt.videoFileName == nil {
                        Button {
                            attachingAttempt = attempt
                            showAttachVideoPicker = true
                        } label: {
                            Label(attachingVideo && attachingAttempt?.persistentModelID == attempt.persistentModelID ? "Attaching video…" : "Attach Video", systemImage: "video.badge.plus")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color.ink)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.paper, in: Capsule())
                                .overlay(Capsule().stroke(Color.line, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .disabled(attachingVideo)
                    }
                }
                .contextMenu {
                    if attempt.videoFileName == nil {
                        Button {
                            attachingAttempt = attempt
                            showAttachVideoPicker = true
                        } label: { Label("Attach Video", systemImage: "video.badge.plus") }
                    }
                    Button { editingAttempt = attempt } label: { Label("Edit", systemImage: "pencil") }
                    Button(role: .destructive) { deletingAttempt = attempt } label: { Label("Delete", systemImage: "trash") }
                }
                if index < attempts.count - 1 { Divider() }
            }
            if !attempts.isEmpty {
                Text("Touch and hold an attempt to edit or delete it.")
                    .font(.caption)
                    .foregroundStyle(Color.muted)
            }
        }
        .card()
    }

    // MARK: Photo

    /// A new photo clears the markers placed on the old one, so ask first if there are any.
    private func choose(_ source: PhotoSource) {
        if marks.isEmpty && betaPayload.holds.isEmpty && betaPayload.steps.isEmpty { open(source) } else { pendingReplace = source }
    }

    private func open(_ source: PhotoSource) {
        switch source {
        case .camera: showCamera = true
        case .library: showLibrary = true
        }
    }

    private func savePhoto(_ image: UIImage) async {
        detectingHolds = true
        let res = await DataStore.setPhotoWithAutoDetect(image, on: route, in: ctx)
        detectingHolds = false
        if !res.saved {
            Toast.show("Couldn't read that image")
        } else if res.activeCount > 0 {
            Toast.show("Photo added · Auto-detected \(res.activeCount) holds (\(res.totalDetected) total)")
        } else {
            Toast.show("Photo added. Tap it to mark your beta.")
        }
    }
}

private struct AttemptRow: View {
    let number: Int
    let attempt: Attempt
    var isFirstSend = false

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Color.ink
                Image(systemName: attempt.videoFileName == nil ? "square.and.pencil" : "play.fill")
                    .foregroundStyle(Color.lime)
                VideoThumbnail(fileName: attempt.videoFileName)
            }
            .frame(width: 56, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(String(format: "Attempt %02d", number)).font(.headline).foregroundStyle(Color.ink)
                Text(meta).font(.caption).foregroundStyle(Color.muted)
            }
            Spacer()
            Text(attempt.sent ? ((attempt.isFlash || (isFirstSend && number == 1)) ? "Flash ⚡" : isFirstSend ? "Sent!" : "Sent")
                 : attempt.fellAtMove.map { "Fell · M\($0)" } ?? String((attempt.note.isEmpty ? "Fell" : attempt.note).prefix(18)))
                .font(.subheadline.weight(.bold))
                .foregroundStyle(attempt.sent ? Color.sbGreen : Color.coral)
                .lineLimit(1)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.muted)
        }
        .contentShape(Rectangle())
    }

    private var meta: String {
        var parts = [Fmt.shortDate(attempt.createdAt)]
        if attempt.durationMs > 0 { parts.append(Fmt.seconds(attempt.durationMs)) }
        parts.append(attempt.videoFileName != nil ? "video" : "logged")
        return parts.joined(separator: " · ")
    }
}
