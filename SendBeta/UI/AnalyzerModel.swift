import SwiftUI
import SwiftData
import AVFoundation

/// State and logic of the Beta Analyzer: playback (play/pause, scrubbing, 0.5×/1×/2×, looping),
/// pose analysis of the clip, hold markers, and saving the attempt.
@MainActor
@Observable
final class AnalyzerModel {
    let player = AVPlayer()

    // Video
    var hasVideo = false
    private(set) var videoURL: URL?
    var source = "Logged"
    var durationMs = 0
    var positionMs: Double = 0
    var isPlaying = false
    var isScrubbing = false
    var speedIndex = 1 // starts at 1×
    let speeds: [Float] = [0.5, 1, 2]
    let speedLabels = ["0.5×", "1×", "2×"]
    /// Video size as shown (after its rotation), to line the overlay up with the picture.
    var presentationSize: CGSize = .zero

    // What is being analysed
    var savedAttempt: Attempt?  // non-nil = already in the database
    var title = "My Beta"
    var subtitle = "Import a climbing video to analyse it"

    // Markers
    var markers: [BetaMarker] = []
    var markersChanged = false
    /// 0…1 while a video is being copied into the app on save (nil otherwise).
    var saveProgress: Double?
    var placingType: BetaMarkerType?
    /// Optional grip type tagged onto newly placed video annotations (e.g. Crimp, Jug, Heel Hook).
    var selectedGrip: GripType? = nil

    // Pose analysis (Apple Vision)
    var clip: ClipAnalysis?
    /// Plain-language facts about the attempt, once the whole clip has been analysed.
    var insights: ClipInsights?
    /// Moves and efficiency read from the skeleton (flags, straight arms, quiet feet…).
    var technique: TechniqueReport?
    /// Contextual 3-layer climbing coaching report (idle bent-arm time, context-aware CoM, verified fall).
    var coaching: ContextualCoachingReport?
    /// Climbers detected on frame 1 so the user can tap to lock onto a single target climber.
    var detectedClimbers: [ClimberBox] = []
    var lockedClimber: ClimberBox?
    /// Wall holds auto-detected from frame 1 of the climbing video.
    var detectedWallHolds: [ScannedHold] = []
    var detectedWallClusters: [CandidateCluster] = []
    var activeWallClusterId: String?
    var detectedWallImage: UIImage?
    var showDetectedHolds = true
    /// When true, tapping an existing detected hold removes it and tapping empty wall adds a hold.
    var editingWallHolds = false
    /// Hold spots the user explicitly removed so guided re-detection avoids re-flagging them.
    var rejectedHoldPoints: [NormPoint] = []
    var detectingGuidedHolds = false
    /// Incremented whenever the linked route's beta sequence is updated so the view refreshes cleanly.
    var betaStepsRevision = 0

    var routeBetaPayload: RouteBetaPayload {
        _ = betaStepsRevision
        return RouteBetaPayload.decode(linkRoute?.betaSequenceJSON)
    }
    /// Set by the view: lets a saved attempt keep its analysis results without a Save tap.
    @ObservationIgnored var context: ModelContext?
    /// Route whose photo moves can be linked to this video (the saved attempt's, or the preselected one).
    var linkRoute: Route?
    /// Move (route-photo mark id) → video time.
    var moveLinks: [Int: Int] = [:]
    var moveLinksChanged = false
    /// Where to open the video (e.g. "Watch in video" from a route-photo move).
    @ObservationIgnored var pendingStartMs: Int?
    var routeMoves: [RouteMove] { RouteMove.moves(of: linkRoute) }
    /// The Fall marker the analysis placed (removed again if the attempt is saved as a send).
    private var autoFallMarkerID: Int?
    var exactPose: PoseLandmarks?   // precise pose of the exact paused frame
    var analysisDone = false
    var badge = "Pose tracking preview"
    /// 0…1 while the whole clip is being analysed (nil otherwise).
    var analysisProgress: Double?
    /// 0…1 while a video is being imported from Photos inside the analyzer (nil otherwise).
    var importProgress: Double?
    var summary = "Import a video to run pose analysis."

    @ObservationIgnored private var analyzer: PoseAnalyzer?
    @ObservationIgnored private var analysisTask: Task<Void, Never>?
    @ObservationIgnored private var frameTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var seekInFlight = false
    @ObservationIgnored private var pendingSeek: Double?
    @ObservationIgnored private var resumeAfterScrub = false
    @ObservationIgnored private var started = false

    var speed: Float { speeds[speedIndex] }

    /// A new video that isn't saved yet, or markers changed on a saved attempt.
    var hasUnsavedWork: Bool {
        (savedAttempt == nil && hasVideo) || markersChanged || moveLinksChanged
    }

    init() {
        // Position for the slider and time label (the overlay reads the player's clock every frame)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, !self.isScrubbing, time.seconds.isFinite else { return }
                self.positionMs = max(0, time.seconds * 1000)
            }
        }
    }

    /// Precise playback position, read straight from the player (used every frame while playing).
    func liveMs() -> Double {
        let t = player.currentTime().seconds
        return t.isFinite ? max(0, t * 1000) : positionMs
    }

    /// Skeleton for a moment: the exact paused frame when we have it, otherwise blended clip frames.
    func displayPose(at ms: Double) -> PoseLandmarks? {
        if !isPlaying && !isScrubbing, let exactPose { return exactPose }
        return clip?.pose(at: Int(ms))
    }

    // MARK: Opening

    func start(savedAttempt attempt: Attempt?, videoURL: URL?, source: String?) {
        guard !started else { return }
        started = true
        if let attempt {
            // Saved attempt: show its route and result from the database
            savedAttempt = attempt
            title = attempt.route?.name ?? "Attempt"
            subtitle = "\(attempt.sent ? "Sent" : "Fell") · \(Fmt.shortDate(attempt.createdAt)) · \(Fmt.seconds(attempt.durationMs))"
            markers = BetaMarker.fromJSON(attempt.annotations)
            linkRoute = attempt.route
            moveLinks = MoveLinks.fromJSON(attempt.moveLinks)
            if let url = MediaFiles.videoURL(attempt.videoFileName) {
                load(url, source: nil)
            } else {
                summary = "This attempt was logged without a video. Import one to analyse it."
            }
        } else if let videoURL {
            load(videoURL, source: source ?? "Imported video")
        }
    }

    /// A video imported from inside the analyzer = a new attempt to save.
    func importVideo(_ url: URL) {
        savedAttempt = nil
        load(url, source: "Imported video")
    }

    /// [source] == nil keeps the title/subtitle (used for saved attempts).
    private func load(_ url: URL, source: String?) {
        pause(analyze: false)
        hasVideo = true
        videoURL = url
        if let source { self.source = source }
        analysisTask?.cancel()
        frameTask?.cancel()
        clip = nil
        insights = nil
        technique = nil
        coaching = nil
        detectedClimbers = []
        lockedClimber = nil
        detectedWallHolds = []
        detectedWallClusters = []
        activeWallClusterId = nil
        detectedWallImage = nil
        editingWallHolds = false
        rejectedHoldPoints = []
        autoFallMarkerID = nil
        exactPose = nil
        analysisDone = false
        analysisProgress = nil
        positionMs = 0
        durationMs = 0
        presentationSize = .zero
        if source != nil {
            // A different video: old markers don't belong to it
            if !markers.isEmpty {
                markers.removeAll()
                markersChanged = true
            }
            if !moveLinks.isEmpty {
                moveLinks.removeAll()
                moveLinksChanged = true
            }
            title = "My Beta"
            subtitle = "\(self.source) · Today, \(Fmt.timeOfDay(.now))"
        }

        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        player.actionAtItemEnd = .pause
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        // Loop the clip, like the Android player
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.loopToStart() }
        }

        loadTask?.cancel()
        loadTask = Task {
            do {
                let asset = item.asset
                let duration = try await asset.load(.duration)
                guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let natural = try await track.load(.naturalSize)
                let transform = try await track.load(.preferredTransform)
                guard !Task.isCancelled else { return }
                let shown = CGRect(origin: .zero, size: natural).applying(transform)
                presentationSize = CGSize(width: abs(shown.width), height: abs(shown.height))
                let seconds = duration.seconds
                durationMs = seconds.isFinite ? max(1, Int(seconds * 1000)) : 1
                if let start = pendingStartMs {
                    pendingStartMs = nil
                    positionMs = Double(min(start, durationMs))
                    seekExact(positionMs)
                } else {
                    seekExact(0)
                }
                runAnalysis(url: url, durationMs: durationMs)
            } catch {
                guard !Task.isCancelled else { return }
                Toast.show("Couldn't play this video. Try a different clip.")
                hasVideo = false
                videoURL = nil
                player.replaceCurrentItem(with: nil)
                badge = "Pose tracking preview"
                summary = "Import a video to run pose analysis."
            }
        }
    }

    private func loopToStart() {
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        if isPlaying { player.playImmediately(atRate: speed) }
    }

    // MARK: Playback

    func togglePlay() {
        guard hasVideo else {
            Toast.show("Import a climbing video to play it")
            return
        }
        if isPlaying { pause(analyze: true) } else { play() }
    }

    func play() {
        frameTask?.cancel()
        exactPose = nil
        placingType = nil
        player.playImmediately(atRate: speed)
        isPlaying = true
    }

    func pause(analyze: Bool) {
        player.pause()
        isPlaying = false
        let t = player.currentTime().seconds
        if t.isFinite { positionMs = max(0, t * 1000) }
        if analyze { analyzeCurrentFrame(at: Int(positionMs)) }
    }

    func cycleSpeed() {
        speedIndex = (speedIndex + 1) % speeds.count
        if isPlaying { player.rate = speed } // the speed button shows the new value
    }

    // MARK: Scrubbing

    func scrubbingChanged(_ editing: Bool) {
        guard hasVideo else { return }
        if editing {
            isScrubbing = true
            // Hold playback while dragging so the player doesn't pull the thumb back
            resumeAfterScrub = isPlaying
            if isPlaying {
                player.pause()
                isPlaying = false
            }
            frameTask?.cancel()
            exactPose = nil
        } else {
            isScrubbing = false
            // Land exactly where the thumb was released, even if a drag seek was still queued
            pendingSeek = nil
            seekInFlight = false
            let target = positionMs
            seekExact(target)
            if resumeAfterScrub { play() } else { analyzeCurrentFrame(at: Int(target)) }
            resumeAfterScrub = false
        }
    }

    /// Called while the slider moves: the skeleton follows the thumb right away.
    func scrub(to ms: Double) {
        positionMs = ms
        guard hasVideo else { return }
        frameTask?.cancel()
        exactPose = nil
        requestSeek(ms)
    }

    /// Coalesces fast drags into one seek at a time so the video keeps up.
    private func requestSeek(_ ms: Double) {
        if seekInFlight {
            pendingSeek = ms
            return
        }
        seekInFlight = true
        player.seek(to: Self.time(ms), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.seekInFlight = false
                if let next = self.pendingSeek {
                    self.pendingSeek = nil
                    self.requestSeek(next)
                }
            }
        }
    }

    private func seekExact(_ ms: Double) {
        player.seek(to: Self.time(ms), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private static func time(_ ms: Double) -> CMTime {
        CMTime(value: CMTimeValue(max(0, ms)), timescale: 1000)
    }

    // MARK: Pose analysis

    /// Route hold points (normalized 0…1) used to pick the default climber on frame 1.
    private var routeHoldPoints: [NormPoint] {
        if let route = linkRoute {
            let payload = RouteBetaPayload.decode(route.betaSequenceJSON)
            if !payload.holds.isEmpty {
                return payload.holds.map { NormPoint(x: $0.x, y: $0.y) }
            }
            let marks = RouteMarks.fromJSON(route.photoMarks).map(\.point)
            if !marks.isEmpty { return marks }
        }
        return detectedWallHolds.filter(\.inActiveRoute).map { NormPoint(x: $0.x, y: $0.y) }
    }

    /// Re-runs pose tracking locked onto a specific climber tapped by the user.
    func lockClimber(_ box: ClimberBox) {
        guard let url = videoURL, durationMs > 0 else { return }
        lockedClimber = box
        analysisTask?.cancel()
        frameTask?.cancel()
        clip = nil
        insights = nil
        technique = nil
        coaching = nil
        exactPose = nil
        analysisDone = false
        runAnalysis(url: url, durationMs: durationMs, prelocked: box)
        Toast.show("Locked onto climber")
    }

    /// Runs Vision pose detection over the clip, locked onto a single climber via IoU + padded ROI.
    private func runAnalysis(url: URL, durationMs: Int, prelocked: ClimberBox? = nil) {
        let analyzer = PoseAnalyzer(url: url)
        self.analyzer = analyzer
        badge = "Analyzing pose…"
        analysisProgress = 0
        summary = "Detecting the climber's body in each frame…"
        let holds = routeHoldPoints
        analysisTask = Task {
            do {
                // Auto-detect wall holds from frame 1 of the video so holds are visible right on the video
                // and help pick the right climber in crowded gyms.
                if detectedWallHolds.isEmpty, let wallScan = await AutoWallDetector.detectFromVideoFirstFrame(url: url) {
                    detectedWallImage = wallScan.image
                    detectedWallHolds = wallScan.result.holds
                    detectedWallClusters = wallScan.result.clusters
                    activeWallClusterId = wallScan.result.primaryClusterId
                }
                let effectiveHolds = holds.isEmpty ? detectedWallHolds.filter(\.inActiveRoute).map { NormPoint(x: $0.x, y: $0.y) } : holds

                let targetBox: ClimberBox?
                if let prelocked {
                    targetBox = prelocked
                } else {
                    let candidates = await analyzer.detectClimbersOnFirstFrame()
                    detectedClimbers = candidates
                    let picked = SingleClimberTracker.defaultClimber(from: candidates, routeHoldPoints: effectiveHolds)
                    lockedClimber = picked
                    targetBox = picked
                }

                let result = try await analyzer.analyzeClip(
                    durationMs: durationMs,
                    lockedBox: targetBox,
                    routeHoldPoints: effectiveHolds,
                    onProgress: { [weak self] pct in self?.analysisProgress = Double(pct) / 100 },
                    onPartial: { [weak self] partial in self?.clip = partial } // skeleton shows up right away
                )
                analysisProgress = nil
                clip = result
                insights = result.insights
                let aspect = presentationSize.height > 0 ? presentationSize.width / presentationSize.height : 9.0 / 16
                technique = TechniqueReport(frames: result.smoothed, aspect: aspect)
                coaching = ContextualCoachingReport.analyze(frames: result.smoothed, aspect: aspect)
                analysisDone = true
                applyAnalysisResults()
                badge = result.frames.isEmpty ? "No climber detected"
                    : (targetBox != nil ? "Locked · \(result.frames.count)/\(result.sampledFrames) frames"
                                        : "Pose tracked · \(result.frames.count)/\(result.sampledFrames) frames")
                summary = result.summary(durationMs: durationMs)
                if !isPlaying && !isScrubbing { analyzeCurrentFrame(at: Int(positionMs)) }
            } catch is CancellationError {
                // a new video was loaded or climber selection changed
            } catch {
                analysisProgress = nil
                badge = "Pose analysis unavailable"
                summary = "Couldn't analyse this video (\(error.localizedDescription)). Playback and hold marking still work."
            }
        }
    }

    /// Precise skeleton for the exact paused frame (uses the tracked skeleton box at `ms`, not stale frame 1).
    func analyzeCurrentFrame(at ms: Int) {
        guard analysisDone, let analyzer else { return } // clip pass still running
        let box = clip?.pose(at: ms).flatMap { SingleClimberTracker.visionBox(from: $0) } ?? lockedClimber?.visionRect
        frameTask?.cancel()
        frameTask = Task {
            let frame = await analyzer.analyzeFrame(timeMs: ms, lockedVisionBox: box)
            // Only if still paused there: playing, scrubbing or jumping cancels this task
            guard !Task.isCancelled, !isPlaying, !isScrubbing, let frame else { return }
            exactPose = frame.landmarks
        }
    }

    // MARK: Editing Auto-Detected Wall Holds

    /// Switches which auto-detected color cluster is active on the video.
    func selectWallCluster(_ cluster: CandidateCluster) {
        activeWallClusterId = cluster.id
        for idx in detectedWallHolds.indices {
            detectedWallHolds[idx].inActiveRoute = cluster.holdIds.contains(detectedWallHolds[idx].id)
        }
        showDetectedHolds = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// Sweeps away every active hold within `radius` of `point` (for drag-to-erase mass delete in Video Analyzer).
    @discardableResult
    func eraseWallHolds(near point: NormPoint, radius: Double = 0.06) -> Int {
        var count = 0
        detectedWallHolds.removeAll { hold in
            guard hold.inActiveRoute else { return false }
            let hit = hypot(hold.x - point.x, hold.y - point.y) <= max(radius, max(hold.w, hold.h) * 0.65)
            if hit {
                rejectedHoldPoints.append(NormPoint(x: hold.x, y: hold.y))
                count += 1
            }
            return hit
        }
        if count > 0 {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        return count
    }

    /// Taps on the video while `editingWallHolds == true`:
    /// - If near an active hold, removes it (with Undo).
    /// - Otherwise, adds a manual hold at `point`.
    func handleWallHoldTap(at point: NormPoint) {
        let hitRadius = 0.055
        if let idx = detectedWallHolds.lastIndex(where: { hold in
            hold.inActiveRoute && hypot(hold.x - point.x, hold.y - point.y) <= max(hitRadius, max(hold.w, hold.h) * 0.65)
        }) {
            let removed = detectedWallHolds[idx]
            detectedWallHolds.remove(at: idx)
            rejectedHoldPoints.append(NormPoint(x: removed.x, y: removed.y))
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            Toast.undo("Hold removed") { [weak self] in
                self?.detectedWallHolds.append(removed)
                if !(self?.rejectedHoldPoints.isEmpty ?? true) { self?.rejectedHoldPoints.removeLast() }
            }
        } else {
            let gripLabel = selectedGrip?.rawValue ?? "Crimp"
            let added = ScannedHold(
                id: "manual-\(UUID().uuidString.prefix(6))",
                x: point.x,
                y: point.y,
                w: 0.06,
                h: 0.06,
                colorName: "Custom",
                colorHex: 0xD9FF52,
                holdType: gripLabel,
                confidence: 1.0,
                isManual: true,
                inActiveRoute: true
            )
            detectedWallHolds.append(added)
            showDetectedHolds = true
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            Toast.show("Hold added (\(gripLabel))")
        }
    }

    /// Uses the user's video annotations (Start/Crux/Finish/Foot/Heel/Dyno) and manual holds as color/shape
    /// seeds to guide hold detection on frame 1—reshaping tapped holds and finding all matching holds on the wall.
    func detectHoldsFromAnnotations() async {
        guard let wallImage = detectedWallImage else { return }
        let markerSeeds = markers
            .filter { $0.type != .fall && $0.type != .rest }
            .map(\.point)
        let manualSeeds = detectedWallHolds
            .filter { $0.isManual && $0.inActiveRoute }
            .map { NormPoint(x: $0.x, y: $0.y) }
        let seeds = markerSeeds + manualSeeds
        guard !seeds.isEmpty else {
            Toast.show("Place a Start, Crux, Finish, or manual hold first to guide detection")
            return
        }
        detectingGuidedHolds = true
        let result = await AutoWallDetector.detectGuided(
            in: wallImage,
            seedPoints: seeds,
            rejectedPoints: rejectedHoldPoints
        )
        detectingGuidedHolds = false

        // Transfer grip types from placed markers onto the nearest detected holds
        var enriched = result.holds
        for m in markers where m.gripType != nil {
            if let idx = enriched.indices.min(by: {
                hypot(enriched[$0].x - m.point.x, enriched[$0].y - m.point.y) <
                hypot(enriched[$1].x - m.point.x, enriched[$1].y - m.point.y)
            }), hypot(enriched[idx].x - m.point.x, enriched[idx].y - m.point.y) <= 0.08 {
                enriched[idx].holdType = m.gripType!.rawValue
            }
        }
        detectedWallHolds = enriched
        detectedWallClusters = result.clusters
        activeWallClusterId = result.primaryClusterId
        showDetectedHolds = true
        Toast.show("Guided scan found \(enriched.count) matching holds from your annotations")
    }

    /// Removes all auto-detected holds on the video (with Undo).
    func clearDetectedWallHolds() {
        let previous = detectedWallHolds
        let prevClusters = detectedWallClusters
        let prevClusterId = activeWallClusterId
        guard !previous.isEmpty else { return }
        detectedWallHolds.removeAll()
        detectedWallClusters.removeAll()
        activeWallClusterId = nil
        editingWallHolds = false
        Toast.undo("Cleared detected holds") { [weak self] in
            self?.detectedWallHolds = previous
            self?.detectedWallClusters = prevClusters
            self?.activeWallClusterId = prevClusterId
        }
    }

    /// Saves the edited detected holds + frame 1 + Start/Crux/Finish/Grip annotations back to the linked route.
    func applyDetectedHoldsToLinkedRoute(in ctx: ModelContext) async {
        guard let route = linkRoute, let wallImage = detectedWallImage else { return }
        let active = detectedWallHolds.filter(\.inActiveRoute)
        let spatial = RouteSpatialAnalyzer.analyze(holds: active)
        var steps = RouteSpatialAnalyzer.suggestedSteps(from: spatial)
        // Carry marker grip types & timestamps into matching route steps
        for m in markers {
            if let holdIdx = active.indices.min(by: {
                hypot(active[$0].x - m.point.x, active[$0].y - m.point.y) <
                hypot(active[$1].x - m.point.x, active[$1].y - m.point.y)
            }), hypot(active[holdIdx].x - m.point.x, active[holdIdx].y - m.point.y) <= 0.08 {
                let targetId = active[holdIdx].id
                if let sIdx = steps.firstIndex(where: { $0.holdId == targetId }) {
                    if let g = m.gripType { steps[sIdx].gripType = g }
                    steps[sIdx].linkedVideoTimeMs = m.timeMs
                }
            }
        }
        _ = await DataStore.applyScannedPhoto(wallImage, holds: detectedWallHolds, steps: steps, on: route, in: ctx)

        // Also sync Start / Crux / Finish markers onto route.photoMarks
        var routeMarks: [RouteMark] = []
        var nextId = 1
        for m in markers {
            let mapped: RouteMarkKind? = switch m.type {
            case .start: .start
            case .crux: .crux
            case .top: .top
            case .note: .note
            default: nil
            }
            if let mapped {
                routeMarks.append(RouteMark(id: nextId, kind: mapped, point: m.point, text: m.text ?? m.gripType?.rawValue))
                nextId += 1
            }
        }
        if !routeMarks.isEmpty {
            route.photoMarks = RouteMarks.toJSON(routeMarks)
            try? ctx.save()
        }
        betaStepsRevision += 1
    }

    /// Links a shared-hold route photo `BetaStep` to the current timestamp of this video.
    func linkBetaStep(_ step: BetaStep, in ctx: ModelContext) {
        guard hasVideo, let route = linkRoute else { return }
        if isPlaying { pause(analyze: true) }
        var payload = RouteBetaPayload.decode(route.betaSequenceJSON)
        guard let idx = payload.steps.firstIndex(where: { $0.id == step.id }) else { return }
        payload.steps[idx].linkedVideoTimeMs = Int(positionMs)
        route.betaSequenceJSON = payload.encode()
        try? ctx.save()
        betaStepsRevision += 1
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Toast.show("Linked \(step.shortBadge) to \(Fmt.clock(Int(positionMs)))")
    }

    func unlinkBetaStep(_ step: BetaStep, in ctx: ModelContext) {
        guard let route = linkRoute else { return }
        var payload = RouteBetaPayload.decode(route.betaSequenceJSON)
        guard let idx = payload.steps.firstIndex(where: { $0.id == step.id }) else { return }
        payload.steps[idx].linkedVideoTimeMs = nil
        route.betaSequenceJSON = payload.encode()
        try? ctx.save()
        betaStepsRevision += 1
    }

    // MARK: Markers

    func startPlacing(_ type: BetaMarkerType) {
        guard hasVideo else {
            Toast.show("Import a video first, then mark it")
            return
        }
        editingWallHolds = false
        if placingType == type { // tap again = cancel
            placingType = nil
            return
        }
        if isPlaying { pause(analyze: true) } // markers are placed on a paused frame
        placingType = type
    }

    func addMarker(_ type: BetaMarkerType, at point: NormPoint, text: String?, gripType: GripType? = nil) {
        if type.single { markers.removeAll { $0.type == type } } // Start/Crux/Finish: one each (moves it)
        let id = (markers.map(\.id).max() ?? 0) + 1
        let time = Int(positionMs)
        let chosenGrip = gripType ?? selectedGrip
        markers.append(BetaMarker(id: id, type: type, point: point, timeMs: time, text: text, gripType: chosenGrip))
        markers.sort { $0.timeMs < $1.timeMs }
        markersChanged = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred() // the pin and the list show where
    }

    func updateMarkerGrip(_ marker: BetaMarker, to grip: GripType?) {
        guard let idx = markers.firstIndex(where: { $0.id == marker.id }) else { return }
        markers[idx].gripType = grip
        markersChanged = true
    }

    func removeMarkers(of type: BetaMarkerType) {
        removeMarkers(where: { $0.type == type }, message: "\(type.label) marker removed")
    }

    func remove(_ marker: BetaMarker) {
        removeMarkers(where: { $0.id == marker.id }, message: "\(marker.type.label) marker removed")
    }

    /// Removes markers with an Undo snackbar that puts them back exactly as they were.
    private func removeMarkers(where match: (BetaMarker) -> Bool, message: String) {
        let before = markers
        let wasChanged = markersChanged
        markers.removeAll(where: match)
        guard markers.count != before.count else { return }
        markersChanged = true
        Toast.undo(message) { [weak self] in
            self?.markers = before
            self?.markersChanged = wasChanged
        }
    }

    // MARK: Route-photo moves

    /// Links a move to the current moment of the video.
    func linkMove(_ move: RouteMove) {
        guard hasVideo else {
            Toast.show("Import a video first, then link moves")
            return
        }
        if isPlaying { pause(analyze: true) }
        moveLinks[move.id] = Int(positionMs)
        moveLinksChanged = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    func unlinkMove(_ move: RouteMove) {
        guard let old = moveLinks.removeValue(forKey: move.id) else { return }
        moveLinksChanged = true
        Toast.undo("Move \(move.number) unlinked") { [weak self] in
            self?.moveLinks[move.id] = old
        }
    }

    /// Pauses and jumps the video to a marker's moment.
    func jump(to ms: Int) {
        guard hasVideo else { return }
        if isPlaying { pause(analyze: false) }
        frameTask?.cancel()
        exactPose = nil
        positionMs = Double(ms)
        seekExact(Double(ms))
        analyzeCurrentFrame(at: ms)
    }

    // MARK: Saving

    /// Saves a new attempt (and a copy of the video) to the database.
    func saveNew(route: Route, sent: Bool, note: String, in ctx: ModelContext) async {
        pause(analyze: false)
        var fileName: String?
        if let url = videoURL {
            saveProgress = 0
            fileName = await Task.detached(priority: .userInitiated) {
                MediaFiles.storeVideo(from: url) { value in
                    Task { @MainActor [weak self] in self?.saveProgress = value }
                }
            }.value
            saveProgress = nil
            if fileName == nil {
                Toast.show("Couldn't save the video (is the phone full?). Saved the attempt without it.")
            }
        }
        // A send isn't a fall: drop the automatic Fall marker (stepping off the top looks like one)
        if sent, let id = autoFallMarkerID { markers.removeAll { $0.id == id } }
        let attempt = DataStore.logAttempt(
            on: route, sent: sent, note: note, durationMs: durationMs, videoFileName: fileName,
            source: videoURL != nil ? source : "Logged", annotations: BetaMarker.toJSON(markers), in: ctx
        )
        if route === linkRoute, !moveLinks.isEmpty {
            attempt.moveLinks = MoveLinks.toJSON(moveLinks)
            try? ctx.save()
        }
        moveLinksChanged = false
        if let insights {
            attempt.highPoint = insights.highPoint
            attempt.fallTimeMs = sent ? nil : markers.first(where: { $0.type == .fall })?.timeMs
            attempt.hipPath = clip?.hipTrack.toJSON()
            try? ctx.save()
        }
        // If this route has no wall photo yet, auto-attach frame 1 + auto-detected holds from the video
        if route.photoFileName == nil, let wallImage = detectedWallImage, !detectedWallHolds.isEmpty {
            let active = detectedWallHolds.filter(\.inActiveRoute)
            let spatial = RouteSpatialAnalyzer.analyze(holds: active)
            let steps = RouteSpatialAnalyzer.suggestedSteps(from: spatial)
            _ = await DataStore.applyScannedPhoto(wallImage, holds: detectedWallHolds, steps: steps, on: route, in: ctx)
        }
        savedAttempt = attempt
        markersChanged = false
        Toast.show("Attempt saved to \(route.name)")
    }

    /// After the whole clip is analysed: place a Fall marker where the climber came off, and
    /// keep the high point / fall time on a saved attempt (only the first time it's analysed,
    /// so a Fall marker the climber removed doesn't come back).
    private func applyAnalysisResults() {
        guard let insights else { return }
        if let attempt = savedAttempt {
            if attempt.hipPath == nil, let clip {
                attempt.hipPath = clip.hipTrack.toJSON()
                try? context?.save()
            }
            guard attempt.highPoint == nil else { return }
            attempt.highPoint = insights.highPoint
            attempt.fallTimeMs = attempt.sent ? nil : insights.fallTimeMs
            if !attempt.sent, addAutoFallMarker(insights) {
                attempt.annotations = BetaMarker.toJSON(markers)
            }
            try? context?.save()
        } else {
            _ = addAutoFallMarker(insights)
        }
    }

    /// Adds a Fall marker at the verified fall (gated on all 3 conditions: 4-limb detachment,
    /// sustained downward hip acceleration, and mat-zone termination).
    private func addAutoFallMarker(_ insights: ClipInsights) -> Bool {
        guard let time = coaching?.fallCheck.fallTimeMs ?? insights.verifiedFallTimeMs,
              let point = insights.fallPoint,
              !markers.contains(where: { $0.type == .fall }) else { return false }
        if let top = markers.first(where: { $0.type == .top }), top.timeMs <= time { return false }
        let id = (markers.map(\.id).max() ?? 0) + 1
        markers.append(BetaMarker(id: id, type: .fall, point: point, timeMs: time, text: nil))
        markers.sort { $0.timeMs < $1.timeMs }
        autoFallMarkerID = id
        Toast.undo("Fall spotted at \(Fmt.clock(time)). Marker added.") { [weak self] in
            self?.markers.removeAll { $0.id == id }
            if let attempt = self?.savedAttempt {
                attempt.annotations = BetaMarker.toJSON(self?.markers ?? [])
                attempt.fallTimeMs = nil
                try? self?.context?.save()
            }
        }
        return true
    }

    /// Update the markers of an attempt that's already saved.
    func saveMarkers(in ctx: ModelContext) {
        guard let savedAttempt else { return }
        savedAttempt.annotations = BetaMarker.toJSON(markers)
        savedAttempt.moveLinks = MoveLinks.toJSON(moveLinks)
        moveLinksChanged = false
        if !savedAttempt.sent { savedAttempt.fallTimeMs = markers.first(where: { $0.type == .fall })?.timeMs }
        try? ctx.save()
        markersChanged = false
        Toast.show("Annotations saved")
    }
}
