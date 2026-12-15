import SwiftUI
import SwiftData
import AVFoundation

/// Full-screen tripod mode:
/// - **Single Clip**: prop the phone up, record one climb, and open it in the analyzer.
/// - **Auto-Log Session**: continuously film every attempt on a route—automatically stopping when
///   you **fall** or **send**, saving each clip + outcome directly into the SwiftData database,
///   and re-arming for your next attempt.
struct TripodView: View {
    /// Preselected route when opened from a route's "Log an attempt".
    var route: Route? = nil
    /// Called with the recorded clip in Single Clip mode (nil when cancelled or finished in Auto-Log Session mode).
    let onFinish: (URL?) -> Void

    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Route.createdAt, order: .reverse) private var routes: [Route]

    @State private var recorder = TripodRecorder()
    @State private var phase: TripodRecorder.Phase = .setup
    @State private var bodySeen = false
    @State private var permissionDenied = false
    @State private var liveBanner: String?

    // Continuous Session Auto-Log state
    @State private var continuousSession = true
    @State private var selectedRouteID: PersistentIdentifier?
    @State private var showRoutePicker = false
    @State private var showNewRoute = false
    @State private var placingFinishHold = false
    @State private var finishHoldTarget: NormPoint?

    @State private var loggedCount = 0
    @State private var sentCount = 0
    @State private var savingClips = 0
    @State private var lastLoggedAttempt: Attempt?
    @State private var lastLoggedSummary: String?

    private var activeRoute: Route? {
        if let id = selectedRouteID, let match = routes.first(where: { $0.persistentModelID == id }) {
            return match
        }
        return route ?? routes.first
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()
                CameraPreview(session: recorder.session)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        guard continuousSession && placingFinishHold else { return }
                        let pt = NormPoint(
                            x: min(max(location.x / max(geo.size.width, 1), 0), 1),
                            y: min(max(location.y / max(geo.size.height, 1), 0), 1)
                        )
                        finishHoldTarget = pt
                        recorder.setFinishHoldTarget(pt)
                        placingFinishHold = false
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    }

                // Optional Finish Hold ring on the live camera preview
                if continuousSession, let target = finishHoldTarget {
                    finishTargetOverlay(at: target, in: geo.size)
                        .allowsHitTesting(false)
                }

                if isRecording {
                    RoundedRectangle(cornerRadius: 0)
                        .stroke(Color(hex: 0xE5484D), lineWidth: 6)
                        .ignoresSafeArea()
                }

                VStack(spacing: 10) {
                    topBar
                    modePickerBar
                    if continuousSession { sessionConfigBar }
                    if let liveBanner {
                        Text(liveBanner)
                            .font(.subheadline.weight(.heavy))
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.lime, in: Capsule())
                            .transition(.scale.combined(with: .opacity))
                    }
                    Spacer()
                    if continuousSession, let summary = lastLoggedSummary, let attempt = lastLoggedAttempt {
                        lastLoggedBanner(summary: summary, attempt: attempt)
                    }
                    statusPill
                    controls
                }
                .padding(20)
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .task { await start() }
        .onChange(of: continuousSession) { _, enabled in
            recorder.setContinuousSession(enabled)
            if !enabled { placingFinishHold = false }
        }
        .sheet(isPresented: $showRoutePicker) {
            routePickerSheet
                .presentationDetents([.medium])
        }
        .sheet(isPresented: $showNewRoute) {
            RouteFormView(existing: nil, onSaved: { created in
                selectedRouteID = created.persistentModelID
            })
        }
        .onDisappear {
            recorder.stopSession()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private var isRecording: Bool {
        if case .recording = phase { return true }
        return false
    }

    private var isAuto: Bool {
        switch phase {
        case .arming, .watching, .recording, .cooldown: true
        default: false
        }
    }

    // MARK: Pieces

    private var topBar: some View {
        HStack {
            Button { finishAndClose(nil) } label: {
                HStack(spacing: 6) {
                    Image(systemName: loggedCount > 0 ? "checkmark" : "xmark")
                        .font(.headline)
                    if loggedCount > 0 {
                        Text("Done").font(.subheadline.weight(.bold))
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, loggedCount > 0 ? 14 : 0)
                .frame(minWidth: 44, minHeight: 44)
                .background(Color.black.opacity(0.5), in: Capsule())
            }
            .accessibilityLabel(loggedCount > 0 ? "Finish session" : "Close")

            Spacer()

            if continuousSession && (loggedCount > 0 || savingClips > 0) {
                HStack(spacing: 6) {
                    if savingClips > 0 {
                        ProgressView().tint(.lime).scaleEffect(0.75)
                    }
                    Text("\(loggedCount) \(loggedCount == 1 ? "go" : "goes") · \(sentCount) sent")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.black.opacity(0.55), in: Capsule())
            }

            Label(bodySeen ? "Climber in view" : "No climber", systemImage: bodySeen ? "figure.climbing" : "figure.stand")
                .font(.caption.weight(.bold))
                .foregroundStyle(bodySeen ? Color.ink : .white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(bodySeen ? Color.lime : Color.black.opacity(0.45), in: Capsule())
        }
    }

    private var modePickerBar: some View {
        HStack(spacing: 6) {
            modeChip("Auto-Log Session", selected: continuousSession) {
                guard !isRecording else { return }
                continuousSession = true
            }
            modeChip("Single Clip", selected: !continuousSession) {
                guard !isRecording else { return }
                continuousSession = false
            }
        }
        .padding(4)
        .background(Color.black.opacity(0.5), in: Capsule())
        .opacity(isRecording ? 0.6 : 1)
    }

    private func modeChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundStyle(selected ? Color.ink : .white.opacity(0.85))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(selected ? Color.lime : Color.clear, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var sessionConfigBar: some View {
        HStack(spacing: 8) {
            Button { showRoutePicker = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "figure.climbing")
                    Text(activeRoute.map { "\($0.name) · \($0.grade)" } ?? "Pick route")
                        .lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2)
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.black.opacity(0.55), in: Capsule())
            }
            .disabled(isRecording)

            Button {
                if finishHoldTarget != nil && !placingFinishHold {
                    finishHoldTarget = nil
                    recorder.setFinishHoldTarget(nil)
                } else {
                    placingFinishHold.toggle()
                }
            } label: {
                Label(
                    placingFinishHold ? "Tap Finish Hold…" : (finishHoldTarget != nil ? "Clear Finish" : "Mark Finish Hold"),
                    systemImage: finishHoldTarget != nil ? "flag.checkered.circle.fill" : "flag.checkered"
                )
                .font(.caption.weight(.bold))
                .foregroundStyle(placingFinishHold || finishHoldTarget != nil ? Color.ink : .white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(placingFinishHold ? Color.gold : (finishHoldTarget != nil ? Color.lime : Color.black.opacity(0.55)), in: Capsule())
            }
        }
    }

    private func finishTargetOverlay(at pt: NormPoint, in size: CGSize) -> some View {
        let pos = CGPoint(x: pt.x * size.width, y: pt.y * size.height)
        return ZStack {
            Circle()
                .stroke(Color.gold, style: StrokeStyle(lineWidth: 3, dash: [6, 4]))
                .background(Circle().fill(Color.gold.opacity(0.18)))
                .frame(width: 72, height: 72)
            Text("FINISH")
                .font(.system(size: 10, weight: .heavy))
                .foregroundStyle(Color.ink)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.gold, in: Capsule())
                .offset(y: -46)
        }
        .position(pos)
    }

    private func lastLoggedBanner(summary: String, attempt: Attempt) -> some View {
        HStack(spacing: 10) {
            Image(systemName: attempt.sent ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                .foregroundStyle(attempt.sent ? Color.lime : Color.coral)
            Text(summary)
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(2)
            Spacer()
            Button(attempt.sent ? "Mark Fell" : "Mark Sent") {
                flipLastOutcome(attempt)
            }
            .font(.caption2.weight(.heavy))
            .foregroundStyle(Color.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.white, in: Capsule())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var statusPill: some View {
        Group {
            switch phase {
            case .setup:
                Text("Starting camera…")
            case .unavailable(let reason):
                Text(reason)
            case .idle:
                if permissionDenied {
                    Text("Camera access is off. Turn it on in Settings › SendBeta.")
                } else if continuousSession {
                    Text("Auto-Log Session: tap Auto and climb all your attempts. Each go stops & saves automatically when you fall or send.")
                } else {
                    Text("Prop the phone up facing the wall, then tap Auto. Recording starts when you step on and stops when you leave the frame.")
                }
            case .arming(let left):
                Text("Watching in \(left)… get to the wall")
            case .watching:
                Text(continuousSession ? "Ready for next attempt… step onto the wall" : "Waiting for a climber…")
            case .recording(let since):
                TimelineView(.periodic(from: since, by: 1)) { context in
                    let clock = Fmt.clock(Int(context.date.timeIntervalSince(since) * 1000))
                    Text(continuousSession ? "● Auto-Logging \(clock) · stops on fall or send" : "● Recording \(clock)")
                }
            case .finishing:
                Text(continuousSession ? "Saving attempt to your log…" : "Climber left the frame. Saving…")
            case .cooldown(let left):
                Text("Attempt saved! Next go armed in \(left)s…")
            }
        }
        .font(.subheadline.weight(.semibold))
        .multilineTextAlignment(.center)
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.bottom, 12)
    }

    private var controls: some View {
        HStack {
            Button {
                if isAuto && !isRecording {
                    recorder.disarm()
                } else if !isRecording {
                    if continuousSession && activeRoute == nil {
                        showRoutePicker = true
                        return
                    }
                    recorder.setContinuousSession(continuousSession)
                    recorder.arm()
                }
            } label: {
                VStack(spacing: 6) {
                    Image(systemName: isAuto ? "eye.fill" : "eye")
                        .font(.title2)
                        .frame(width: 60, height: 60)
                        .background(isAuto ? Color.lime : Color.white.opacity(0.15), in: Circle())
                        .foregroundStyle(isAuto ? Color.ink : .white)
                    Text(isAuto ? "Auto on" : "Auto")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                }
            }
            .disabled(!ready || isRecording)

            Spacer()

            Button {
                if continuousSession && !isRecording && activeRoute == nil {
                    showRoutePicker = true
                    return
                }
                recorder.setContinuousSession(continuousSession)
                recorder.toggleManual()
            } label: {
                ZStack {
                    Circle().stroke(Color.white, lineWidth: 4).frame(width: 82, height: 82)
                    if isRecording {
                        RoundedRectangle(cornerRadius: 6).fill(Color(hex: 0xE5484D)).frame(width: 32, height: 32)
                    } else {
                        Circle().fill(Color(hex: 0xE5484D)).frame(width: 64, height: 64)
                    }
                }
            }
            .accessibilityLabel(isRecording ? "Stop recording" : "Record now")
            .disabled(!ready || phase == .finishing)

            Spacer()

            Color.clear.frame(width: 60, height: 60)
        }
        .padding(.horizontal, 12)
    }

    private var routePickerSheet: some View {
        NavigationStack {
            List {
                if routes.isEmpty {
                    Text("No routes yet. Add one to auto-log your tripod attempts.")
                        .foregroundStyle(Color.muted)
                } else {
                    ForEach(routes) { r in
                        Button {
                            selectedRouteID = r.persistentModelID
                            showRoutePicker = false
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(r.name).font(.headline).foregroundStyle(Color.ink)
                                    Text(r.gymLabel).font(.caption).foregroundStyle(Color.muted)
                                }
                                Spacer()
                                GradeBadge(grade: r.grade, color: r.color)
                                if activeRoute?.persistentModelID == r.persistentModelID {
                                    Image(systemName: "checkmark").foregroundStyle(Color.sbGreen)
                                }
                            }
                        }
                    }
                }
                Button {
                    showRoutePicker = false
                    showNewRoute = true
                } label: {
                    Label("New route", systemImage: "plus.circle.fill")
                }
            }
            .navigationTitle("Log attempts to route")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { showRoutePicker = false } }
            }
        }
    }

    private var ready: Bool {
        switch phase {
        case .setup, .unavailable: false
        default: !permissionDenied
        }
    }

    // MARK: Lifecycle & Auto-Save

    private func start() async {
        selectedRouteID = (route ?? routes.first)?.persistentModelID
        recorder.setContinuousSession(continuousSession)
        recorder.onPhase = { phase = $0 }
        recorder.onBodySeen = { bodySeen = $0 }
        recorder.onLiveBanner = { liveBanner = $0 }
        recorder.onFinished = { url in
            if let url { finishAndClose(url) } else { Toast.show("Nothing was recorded. Try again.") }
        }
        recorder.onClipCompleted = { clip in
            saveCompletedClip(clip)
        }

        let granted = await AVCaptureDevice.requestAccess(for: .video)
        guard granted else {
            permissionDenied = true
            phase = .idle
            return
        }
        _ = await AVCaptureDevice.requestAccess(for: .audio) // video still works without sound
        UIApplication.shared.isIdleTimerDisabled = true // the phone must not lock on the tripod
        recorder.configure()
    }

    /// Persists an auto-stopped tripod attempt (video + outcome + fall/send marker + hip track) into SwiftData.
    private func saveCompletedClip(_ clip: TripodCompletedClip) {
        let targetRoute: Route
        if let activeRoute {
            targetRoute = activeRoute
        } else {
            let fallback = Route(name: "Tripod Session", gym: nil, grade: "V3", tags: "", rating: 3, notes: "Auto-created from Tripod Session")
            ctx.insert(fallback)
            try? ctx.save()
            selectedRouteID = fallback.persistentModelID
            targetRoute = fallback
        }

        savingClips += 1
        let tempURL = clip.url
        Task {
            let storedFileName = await Task.detached(priority: .userInitiated) {
                let name = MediaFiles.storeVideo(from: tempURL)
                try? FileManager.default.removeItem(at: tempURL)
                return name
            }.value

            savingClips = max(0, savingClips - 1)
            let isSent = clip.outcome == .sent
            let isFirstAttempt = targetRoute.attempts.isEmpty
            let isFlash = isSent && isFirstAttempt

            var autoMarkers: [BetaMarker] = []
            if isSent, let topMs = clip.topTimeMs, let topPt = clip.topPoint {
                autoMarkers.append(BetaMarker(id: 1, type: .top, point: topPt, timeMs: topMs, text: nil))
            } else if !isSent, let fallMs = clip.fallTimeMs, let fallPt = clip.fallPoint {
                autoMarkers.append(BetaMarker(id: 1, type: .fall, point: fallPt, timeMs: fallMs, text: nil))
            }

            let note: String = {
                switch clip.stopReason {
                case .sendDetected: return isFlash ? "Auto-logged flash ⚡" : "Auto-logged send ✓"
                case .fallDetected: return "Auto-logged fall"
                case .climberLeftFrame: return "Auto-logged attempt"
                case .maxDuration: return "Auto-logged (3m max)"
                case .manualStop: return "Stopped manually"
                }
            }()

            let attempt = DataStore.logAttempt(
                on: targetRoute,
                sent: isSent,
                note: note,
                durationMs: clip.durationMs,
                videoFileName: storedFileName,
                source: "Tripod session",
                annotations: BetaMarker.toJSON(autoMarkers),
                isFlash: isFlash,
                outcome: isFlash ? "flash" : (isSent ? "send" : "attempt"),
                in: ctx
            )
            attempt.highPoint = clip.highPoint
            attempt.fallTimeMs = isSent ? nil : clip.fallTimeMs
            attempt.hipPath = clip.hipTrackJSON
            try? ctx.save()

            loggedCount += 1
            if isSent { sentCount += 1 }
            lastLoggedAttempt = attempt
            let outcomeLabel = isFlash ? "Flash ⚡" : (isSent ? "Sent ✓" : "Fell")
            lastLoggedSummary = "Saved #\(loggedCount) to \(targetRoute.name) · \(outcomeLabel)"
        }
    }

    private func flipLastOutcome(_ attempt: Attempt) {
        let wasSent = attempt.sent
        attempt.sent.toggle()
        attempt.isFlash = attempt.sent && (attempt.route?.attempts.count == 1)
        attempt.outcome = attempt.isFlash ? "flash" : (attempt.sent ? "send" : "attempt")
        if attempt.sent {
            attempt.fallTimeMs = nil
            sentCount += 1
        } else if wasSent {
            sentCount = max(0, sentCount - 1)
        }
        try? ctx.save()
        let routeName = attempt.route?.name ?? "route"
        let outcomeLabel = attempt.isFlash ? "Flash ⚡" : (attempt.sent ? "Sent ✓" : "Fell")
        lastLoggedSummary = "Updated #\(loggedCount) on \(routeName) · \(outcomeLabel)"
    }

    private func finishAndClose(_ url: URL?) {
        if continuousSession && loggedCount > 0 {
            let routeName = activeRoute?.name ?? "your log"
            Toast.show("Session saved · \(loggedCount) \(loggedCount == 1 ? "attempt" : "attempts") on \(routeName)")
            onFinish(nil)
        } else {
            onFinish(url)
        }
        dismiss()
    }
}

/// Live camera picture for the tripod screen.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}
