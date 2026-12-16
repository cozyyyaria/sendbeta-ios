import UIKit
import SwiftData

/// Writes that touch both the database and files on disk (the Android SendBetaRepository).
@MainActor
enum DataStore {

    /// Deletes a route and its attempts, with an Undo snackbar. Their video and photo files are
    /// only removed from disk once the snackbar has gone, so Undo can bring everything back.
    static func delete(_ route: Route, in ctx: ModelContext) {
        let snapshot = RouteSnapshot(route)
        let gym = route.gym
        for attempt in route.attempts { ctx.delete(attempt) }
        ctx.delete(route)
        try? ctx.save()
        Toast.undo("Deleted \(snapshot.name)", undo: {
            snapshot.restore(gym: gym, in: ctx)
        }, onExpire: {
            snapshot.deleteFiles()
        })
    }

    /// Same as [delete], a moment later: lets a sheet or screen that still shows the route close first.
    static func deleteSoon(_ route: Route, in ctx: ModelContext) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            delete(route, in: ctx)
        }
    }

    /// Deletes one attempt, with an Undo snackbar (the video is removed once it has gone).
    static func delete(_ attempt: Attempt, in ctx: ModelContext) {
        let snapshot = AttemptSnapshot(attempt)
        let route = attempt.route
        ctx.delete(attempt)
        try? ctx.save()
        Toast.undo("Attempt deleted", undo: {
            guard let route, !route.isDeleted else { return }
            snapshot.restore(on: route, in: ctx)
            try? ctx.save()
        }, onExpire: {
            MediaFiles.deleteVideo(snapshot.videoFileName)
        })
    }

    @discardableResult
    static func logAttempt(on route: Route, sent: Bool, note: String, durationMs: Int = 0,
                           videoFileName: String? = nil, source: String = "Logged",
                           annotations: String? = nil, fellAtMove: Int? = nil,
                           isFlash: Bool = false, outcome: String? = nil,
                           in ctx: ModelContext) -> Attempt {
        let attempt = Attempt(sent: sent, note: note, durationMs: durationMs, videoFileName: videoFileName,
                              source: source, annotations: annotations,
                              fellAtMove: fellAtMove, isFlash: isFlash, outcome: outcome)
        ctx.insert(attempt)
        attempt.route = route
        try? ctx.save()
        if sent, let gymName = route.gym?.name {
            let assignments = ((try? ctx.fetch(FetchDescriptor<TrainingAssignment>())) ?? [])
                .filter { $0.gymName.caseInsensitiveCompare(gymName) == .orderedSame }
            let handle = (try? ctx.fetch(FetchDescriptor<ClimberProfile>()))?.first?.handle ?? "cozyyyaria"
            AssignmentSyncEngine.syncFromRoutes(
                assignments: assignments,
                routes: [route],
                athleteHandle: handle,
                in: ctx
            )
        }
        return attempt
    }

    /// One-tap quick tick without requiring a video: +1 Attempt, Send, or Flash.
    @discardableResult
    static func logQuickTick(on route: Route, outcome: QuickTickOutcome, fellAtMove: Int? = nil,
                             note: String = "", in ctx: ModelContext) -> Attempt {
        let sent = outcome != .attempt
        let isFlash = outcome == .flash
        let defaultNote: String = {
            if !note.isEmpty { return note }
            switch outcome {
            case .flash: return "Flashed!"
            case .send: return "Sent!"
            case .attempt: return fellAtMove.map { "Fell at move \($0)" } ?? "Quick tick"
            }
        }()
        let attempt = logAttempt(
            on: route,
            sent: sent,
            note: defaultNote,
            durationMs: 0,
            videoFileName: nil,
            source: "Quick Tick",
            fellAtMove: sent ? nil : fellAtMove,
            isFlash: isFlash,
            outcome: outcome.rawValue,
            in: ctx
        )
        let msg = switch outcome {
        case .flash: "Flashed \(route.name) ⚡"
        case .send: "Logged send on \(route.name) ✓"
        case .attempt: "+1 tick on \(route.name)"
        }
        Toast.show(msg)
        return attempt
    }

    /// Attaches a video picked from Photos to an existing attempt logged without video.
    static func attachVideo(from sourceURL: URL, to attempt: Attempt, in ctx: ModelContext) async -> Bool {
        let fileName = await Task.detached(priority: .userInitiated) {
            MediaFiles.storeVideo(from: sourceURL)
        }.value
        guard let fileName else { return false }
        let old = attempt.videoFileName
        attempt.videoFileName = fileName
        if attempt.source == "Quick Tick" || attempt.source == "Logged" {
            attempt.source = "Imported video"
        }
        try? ctx.save()
        if let old, old != fileName { MediaFiles.deleteVideo(old) }
        return true
    }

    /// Saves [image] as the route's photo, then automatically detects wall holds, groups by color,
    /// suggests an ordered beta sequence, and crops close-up thumbnails into Documents/hold_crops/.
    static func setPhotoWithAutoDetect(_ image: UIImage, on route: Route, in ctx: ModelContext) async -> (saved: Bool, totalDetected: Int, activeCount: Int) {
        let name = await Task.detached(priority: .userInitiated) { MediaFiles.storePhoto(image) }.value
        guard let name else { return (false, 0, 0) }
        let old = route.photoFileName
        let oldPayload = RouteBetaPayload.decode(route.betaSequenceJSON)
        route.photoFileName = name
        route.photoMarks = nil

        let detection = await AutoWallDetector.detect(in: image)
        if !detection.holds.isEmpty {
            let spatial = RouteSpatialAnalyzer.analyze(holds: detection.holds)
            let suggested = RouteSpatialAnalyzer.suggestedSteps(from: spatial)
            let holdMap = Dictionary(uniqueKeysWithValues: detection.holds.map { ($0.id, $0) })
            let enrichedSteps: [BetaStep] = await Task.detached(priority: .userInitiated) {
                var cropCache: [String: String] = [:]
                return suggested.map { step in
                    var copy = step
                    if copy.closeUpFileName == nil, let hold = holdMap[step.holdId] {
                        if let cached = cropCache[hold.id] {
                            copy.closeUpFileName = cached
                        } else if let saved = HoldCropper.cropAndStore(from: image, hold: hold) {
                            cropCache[hold.id] = saved
                            copy.closeUpFileName = saved
                        }
                    }
                    return copy
                }
            }.value
            route.betaSequenceJSON = RouteBetaPayload(holds: detection.holds, steps: enrichedSteps).encode()
        } else {
            route.betaSequenceJSON = nil
        }

        try? ctx.save()
        if let old, old != name { MediaFiles.deletePhoto(old) }
        for step in oldPayload.steps { MediaFiles.deleteHoldCrop(step.closeUpFileName) }
        return (true, detection.holds.count, detection.activeHolds.count)
    }

    /// Updates an existing route's wall photo and beta sequence from WallScannerView.
    static func applyScannedPhoto(_ image: UIImage, holds: [ScannedHold], steps: [BetaStep] = [],
                                  cmPerNormUnit: Double? = nil, on route: Route, in ctx: ModelContext) async -> Bool {
        let name = await Task.detached(priority: .userInitiated) { MediaFiles.storePhoto(image) }.value
        guard let name else { return false }
        let old = route.photoFileName
        let oldPayload = RouteBetaPayload.decode(route.betaSequenceJSON)

        let holdMap = Dictionary(uniqueKeysWithValues: holds.map { ($0.id, $0) })
        let enrichedSteps: [BetaStep] = await Task.detached(priority: .userInitiated) {
            var cropCache: [String: String] = [:]
            return steps.map { step in
                var copy = step
                if copy.closeUpFileName == nil, let hold = holdMap[step.holdId] {
                    if let cached = cropCache[hold.id] {
                        copy.closeUpFileName = cached
                    } else if let saved = HoldCropper.cropAndStore(from: image, hold: hold) {
                        cropCache[hold.id] = saved
                        copy.closeUpFileName = saved
                    }
                }
                return copy
            }
        }.value

        route.photoFileName = name
        route.photoMarks = nil
        route.betaSequenceJSON = RouteBetaPayload(holds: holds, steps: enrichedSteps, cmPerNormUnit: cmPerNormUnit).encode()
        try? ctx.save()
        if let old, old != name { MediaFiles.deletePhoto(old) }
        for step in oldPayload.steps { MediaFiles.deleteHoldCrop(step.closeUpFileName) }
        Toast.show("Updated \(route.name) with \(holds.count) holds")
        return true
    }

    /// Saves [image] as the route's photo. Markers placed on a previous photo are cleared.
    static func setPhoto(_ image: UIImage, on route: Route, in ctx: ModelContext) async -> Bool {
        let name = await Task.detached(priority: .userInitiated) { MediaFiles.storePhoto(image) }.value
        guard let name else { return false }
        let old = route.photoFileName
        route.photoFileName = name
        route.photoMarks = nil
        route.betaSequenceJSON = nil
        try? ctx.save()
        if let old, old != name { MediaFiles.deletePhoto(old) }
        return true
    }

    static func removePhoto(from route: Route, in ctx: ModelContext) {
        let old = route.photoFileName
        let oldPayload = RouteBetaPayload.decode(route.betaSequenceJSON)
        route.photoFileName = nil
        route.photoMarks = nil
        route.betaSequenceJSON = nil
        try? ctx.save()
        MediaFiles.deletePhoto(old)
        for step in oldPayload.steps { MediaFiles.deleteHoldCrop(step.closeUpFileName) }
    }

    /// Creates a new route from the Wall Scanner with its wall photo, detected holds, optional auto-sequenced steps, and T-nut scale.
    @discardableResult
    static func saveScannedRoute(image: UIImage, holds: [ScannedHold], steps: [BetaStep] = [],
                                 cmPerNormUnit: Double? = nil, name: String, grade: String,
                                 gym: Gym?, in ctx: ModelContext) async -> Route? {
        let fileName = await Task.detached(priority: .userInitiated) { MediaFiles.storePhoto(image) }.value
        guard let fileName else { return nil }

        // Auto-crop hold close-ups for any pre-populated steps that don't have one yet
        let holdMap = Dictionary(uniqueKeysWithValues: holds.map { ($0.id, $0) })
        let enrichedSteps: [BetaStep] = await Task.detached(priority: .userInitiated) {
            var cropCache: [String: String] = [:]
            return steps.map { step in
                var copy = step
                if copy.closeUpFileName == nil, let hold = holdMap[step.holdId] {
                    if let cached = cropCache[hold.id] {
                        copy.closeUpFileName = cached
                    } else if let saved = HoldCropper.cropAndStore(from: image, hold: hold) {
                        cropCache[hold.id] = saved
                        copy.closeUpFileName = saved
                    }
                }
                return copy
            }
        }.value

        let payload = RouteBetaPayload(holds: holds, steps: enrichedSteps, cmPerNormUnit: cmPerNormUnit)
        let summaryNote: String = {
            if let cmPerNormUnit {
                let spatial = RouteSpatialAnalyzer.analyze(holds: holds, cmPerNormUnit: cmPerNormUnit)
                if let avg = spatial.averageMoveCm, let maxCm = spatial.maxMoveCm {
                    return "Scanned (\(holds.count) holds · avg \(Int(avg.rounded())) cm, max reach \(Int(maxCm.rounded())) cm)."
                }
            }
            return "Scanned with Wall Scanner (\(holds.count) holds)."
        }()
        let route = Route(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Scanned Route" : name,
            gym: gym,
            grade: grade,
            tags: "",
            rating: 3,
            notes: summaryNote,
            betaSequenceJSON: payload.encode()
        )
        route.photoFileName = fileName
        ctx.insert(route)
        try? ctx.save()
        Toast.show("Saved \(route.name) with \(holds.count) holds")
        return route
    }
}

enum QuickTickOutcome: String, Sendable {
    case attempt
    case send
    case flash
}

/// Everything needed to bring back a deleted attempt.
/// (Keep in step with Attempt's stored properties.)
struct AttemptSnapshot {
    let sent: Bool
    let note: String
    let durationMs: Int
    let videoFileName: String?
    let source: String
    let createdAt: Date
    let annotations: String?
    let highPoint: Double?
    let fallTimeMs: Int?
    let hipPath: String?
    let moveLinks: String?
    let fellAtMove: Int?
    let isFlash: Bool
    let outcome: String?

    @MainActor
    init(_ a: Attempt) {
        sent = a.sent; note = a.note; durationMs = a.durationMs; videoFileName = a.videoFileName
        source = a.source; createdAt = a.createdAt; annotations = a.annotations
        highPoint = a.highPoint; fallTimeMs = a.fallTimeMs; hipPath = a.hipPath; moveLinks = a.moveLinks
        fellAtMove = a.fellAtMove; isFlash = a.isFlash; outcome = a.outcome
    }

    @MainActor
    @discardableResult
    func restore(on route: Route, in ctx: ModelContext) -> Attempt {
        let a = Attempt(sent: sent, note: note, durationMs: durationMs, videoFileName: videoFileName,
                        source: source, createdAt: createdAt, annotations: annotations,
                        fellAtMove: fellAtMove, isFlash: isFlash, outcome: outcome)
        ctx.insert(a)
        a.route = route
        a.highPoint = highPoint
        a.fallTimeMs = fallTimeMs
        a.hipPath = hipPath
        a.moveLinks = moveLinks
        return a
    }
}

/// Everything needed to bring back a deleted route with its attempts.
struct RouteSnapshot {
    let name: String
    let grade: String
    let tags: String
    let rating: Int
    let notes: String
    let createdAt: Date
    let photoFileName: String?
    let photoMarks: String?
    let betaSequenceJSON: String?
    let isCustomGymClimb: Bool
    let setterHandle: String
    let setterName: String
    let attempts: [AttemptSnapshot]

    @MainActor
    init(_ r: Route) {
        name = r.name; grade = r.grade; tags = r.tags; rating = r.rating; notes = r.notes
        createdAt = r.createdAt; photoFileName = r.photoFileName; photoMarks = r.photoMarks
        betaSequenceJSON = r.betaSequenceJSON
        isCustomGymClimb = r.isCustomGymClimb; setterHandle = r.setterHandle; setterName = r.setterName
        attempts = r.attempts.map(AttemptSnapshot.init)
    }

    @MainActor
    func restore(gym: Gym?, in ctx: ModelContext) {
        let r = Route(name: name, gym: nil, grade: grade, tags: tags, rating: rating, notes: notes,
                      createdAt: createdAt, betaSequenceJSON: betaSequenceJSON,
                      isCustomGymClimb: isCustomGymClimb, setterHandle: setterHandle, setterName: setterName)
        ctx.insert(r)
        if let gym, !gym.isDeleted { r.gym = gym }
        r.photoFileName = photoFileName
        r.photoMarks = photoMarks
        for a in attempts { a.restore(on: r, in: ctx) }
        try? ctx.save()
    }

    func deleteFiles() {
        for a in attempts { MediaFiles.deleteVideo(a.videoFileName) }
        MediaFiles.deletePhoto(photoFileName)
        for step in RouteBetaPayload.decode(betaSequenceJSON).steps {
            MediaFiles.deleteHoldCrop(step.closeUpFileName)
        }
    }
}
