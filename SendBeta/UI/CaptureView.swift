import SwiftUI
import PhotosUI

/// Capture: switch between **Video** (record / import / Tripod with auto-hold & pose analysis)
/// and **Photo** (snap or pick a wall picture with automatic hold detection & color clustering).
struct CaptureView: View {
    /// Set when opened from a route's "Log an attempt".
    var route: Route?

    enum CaptureMode: String, CaseIterable, Identifiable {
        case video = "Video"
        case photo = "Photo"
        var id: String { rawValue }
    }

    @State private var mode: CaptureMode = .video
    @State private var videoPickerItem: PhotosPickerItem?
    @State private var photoPickerItem: PhotosPickerItem?
    @State private var showVideoCamera = false
    @State private var showPhotoCamera = false
    @State private var recordedURL: URL?
    @State private var capturedPhoto: UIImage?
    @State private var showPhotoScannerSheet = false
    @State private var importing = false
    @State private var importProgress = 0.0
    @State private var pushed: AppRoute?
    @State private var showTripod = false
    @State private var tripodURL: URL?

    var body: some View {
        ZStack {
            Color.ink.ignoresSafeArea()
            VStack(spacing: 16) {
                header
                modeSwitcher
                viewfinder
                controls
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarBackground(Color.ink, for: .navigationBar)
        .toolbar {
            if route == nil {
                ToolbarItem(placement: .topBarTrailing) {
                    ProfileNavButton(size: 30)
                }
            }
        }
        .navigationDestination(item: $pushed) { $0.view }
        .onChange(of: videoPickerItem) { _, item in
            guard let item else { return }
            importing = true
            importProgress = 0
            Task {
                if let url = await PickedMovie.load(item, progress: { importProgress = $0 }) {
                    pushed = .analyzerNew(url, source: "Imported video", route: route)
                } else {
                    Toast.show("Couldn't import that video")
                }
                importing = false
                videoPickerItem = nil
            }
        }
        .onChange(of: photoPickerItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let ui = UIImage(data: data) {
                    capturedPhoto = ui
                    showPhotoScannerSheet = true
                } else {
                    Toast.show("Couldn't read that photo")
                }
                photoPickerItem = nil
            }
        }
        .fullScreenCover(isPresented: $showVideoCamera, onDismiss: {
            // Push only once the camera is gone, so the navigation isn't dropped
            if let url = recordedURL {
                recordedURL = nil
                pushed = .analyzerNew(url, source: "Recorded attempt", route: route)
            }
        }) {
            CameraPicker(mode: .video, onVideo: { url in recordedURL = url })
                .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $showPhotoCamera, onDismiss: {
            if capturedPhoto != nil {
                showPhotoScannerSheet = true
            }
        }) {
            CameraPicker(mode: .photo, onPhoto: { image in capturedPhoto = image })
                .ignoresSafeArea()
        }
        .sheet(isPresented: $showPhotoScannerSheet, onDismiss: { capturedPhoto = nil }) {
            NavigationStack {
                WallScannerView(targetRoute: route, initialImage: capturedPhoto)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { showPhotoScannerSheet = false }
                        }
                    }
            }
        }
        .fullScreenCover(isPresented: $showTripod, onDismiss: {
            if let url = tripodURL {
                tripodURL = nil
                pushed = .analyzerNew(url, source: "Tripod recording", route: route)
            }
        }) {
            TripodView(route: route) { url in tripodURL = url }
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Eyebrow(mode == .video ? "New attempt" : "Auto-detect wall", color: .lime)
                Text(route.map { "Capture · \($0.name)" } ?? "Capture beta")
                    .font(.system(size: 28, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                Text(mode == .video
                     ? "Auto-detects climber pose & wall holds from your video"
                     : "Snap or pick a wall photo to auto-detect holds & routes")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
            }
            Spacer()
            Button {
                pushed = route.map { .wallScannerForRoute($0) } ?? .wallScanner
            } label: {
                Label("Scanner", systemImage: "camera.viewfinder")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.lime, in: Capsule())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
    }

    private var modeSwitcher: some View {
        HStack(spacing: 6) {
            ForEach(CaptureMode.allCases) { item in
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { mode = item }
                } label: {
                    Label(item.rawValue, systemImage: item == .video ? "video.fill" : "camera.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(mode == item ? Color.ink : .white.opacity(0.8))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(mode == item ? Color.lime : Color.white.opacity(0.1), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var viewfinder: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(Color.white.opacity(0.06))
            CornerBrackets()
                .stroke(Color.lime, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .padding(18)
            VStack(spacing: 14) {
                if importing {
                    Image(systemName: "film")
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(Color.lime)
                    LabeledProgressBar(title: "Importing video", value: importProgress, dark: true)
                        .frame(maxWidth: 260)
                    Text("Then the analyzer opens and tracks holds & movement.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                } else if mode == .video {
                    PhotosPicker(selection: $videoPickerItem, matching: .videos) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 30, weight: .bold))
                            .foregroundStyle(Color.ink)
                            .frame(width: 84, height: 84)
                            .background(Color.lime, in: Circle())
                    }
                    Text("Import a climbing video")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("or tap the red button to record (holds & pose auto-detect)")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.6))
                        .multilineTextAlignment(.center)
                } else {
                    PhotosPicker(selection: $photoPickerItem, matching: .images) {
                        Image(systemName: "camera.viewfinder")
                            .font(.system(size: 30, weight: .bold))
                            .foregroundStyle(Color.ink)
                            .frame(width: 84, height: 84)
                            .background(Color.lime, in: Circle())
                    }
                    Text("Pick a wall photo")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("or tap the shutter to snap & auto-detect holds")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.6))
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 24)
            VStack {
                Spacer()
                Label(mode == .video ? "Keep the climber & wall inside the frame" : "Stand square-on to the wall for clean hold detection",
                      systemImage: mode == .video ? "figure.climbing" : "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.35), in: Capsule())
                    .padding(.bottom, 30)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var controls: some View {
        HStack {
            if mode == .video {
                PhotosPicker(selection: $videoPickerItem, matching: .videos) {
                    controlLabel("Gallery", systemImage: "photo.on.rectangle")
                }
            } else {
                PhotosPicker(selection: $photoPickerItem, matching: .images) {
                    controlLabel("Photos", systemImage: "photo.on.rectangle")
                }
            }

            Spacer()

            Button {
                if CameraPicker.isAvailable {
                    if mode == .video { showVideoCamera = true } else { showPhotoCamera = true }
                } else {
                    Toast.show(mode == .video
                               ? "No camera here (simulator?). Import a video instead."
                               : "No camera here (simulator?). Pick a photo instead.")
                }
            } label: {
                ZStack {
                    Circle().stroke(Color.white, lineWidth: 4).frame(width: 82, height: 82)
                    if mode == .video {
                        Circle().fill(Color(hex: 0xE5484D)).frame(width: 64, height: 64)
                    } else {
                        Circle().fill(Color.white).frame(width: 64, height: 64)
                    }
                }
            }
            .accessibilityLabel(mode == .video ? "Record video" : "Take wall photo")

            Spacer()

            if mode == .video {
                Button {
                    if CameraPicker.isAvailable {
                        showTripod = true
                    } else {
                        Toast.show("No camera here (simulator?). Import a video instead.")
                    }
                } label: {
                    controlLabel("Tripod", systemImage: "camera.metering.center.weighted")
                }
                .accessibilityHint("Records attempts automatically and saves falls and sends")
            } else {
                Button {
                    pushed = route.map { .wallScannerForRoute($0) } ?? .wallScanner
                } label: {
                    controlLabel("Scanner", systemImage: "viewfinder")
                }
            }
        }
        .padding(.horizontal, 12)
    }

    private func controlLabel(_ title: String, systemImage: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.title3)
                .frame(width: 52, height: 52)
                .background(Color.white.opacity(0.12), in: Circle())
            Text(title).font(.caption.weight(.semibold))
        }
        .foregroundStyle(.white)
    }
}

/// The four corner marks of a camera viewfinder.
struct CornerBrackets: Shape {
    var length: CGFloat = 34

    func path(in rect: CGRect) -> Path {
        var p = Path()
        // top-left
        p.move(to: CGPoint(x: rect.minX, y: rect.minY + length))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + length, y: rect.minY))
        // top-right
        p.move(to: CGPoint(x: rect.maxX - length, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + length))
        // bottom-right
        p.move(to: CGPoint(x: rect.maxX, y: rect.maxY - length))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - length, y: rect.maxY))
        // bottom-left
        p.move(to: CGPoint(x: rect.minX + length, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - length))
        return p
    }
}
