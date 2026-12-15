import AVFoundation
import Vision

/// Body joints drawn on the video (Apple Vision's human body pose landmarks).
enum PoseJoint: String, CaseIterable, Sendable {
    case nose, neck
    case leftShoulder, rightShoulder, leftElbow, rightElbow, leftWrist, rightWrist
    case leftHip, rightHip, leftKnee, rightKnee, leftAnkle, rightAnkle

    var visionName: VNHumanBodyPoseObservation.JointName {
        switch self {
        case .nose: .nose
        case .neck: .neck
        case .leftShoulder: .leftShoulder
        case .rightShoulder: .rightShoulder
        case .leftElbow: .leftElbow
        case .rightElbow: .rightElbow
        case .leftWrist: .leftWrist
        case .rightWrist: .rightWrist
        case .leftHip: .leftHip
        case .rightHip: .rightHip
        case .leftKnee: .leftKnee
        case .rightKnee: .rightKnee
        case .leftAnkle: .leftAnkle
        case .rightAnkle: .rightAnkle
        }
    }
}

typealias PoseLandmarks = [PoseJoint: NormPoint]

/// Body landmarks found in one video frame.
struct PoseFrame: Sendable {
    let timeMs: Int
    let landmarks: PoseLandmarks

    /// Centre of the hips = the climber's centre of mass, used for the movement path.
    var hipCenter: NormPoint? {
        guard let l = landmarks[.leftHip], let r = landmarks[.rightHip] else { return nil }
        return NormPoint(x: (l.x + r.x) / 2, y: (l.y + r.y) / 2)
    }

    /// Highest hand position in this frame (smaller y = higher up).
    var highestHandY: Double? {
        [landmarks[.leftWrist]?.y, landmarks[.rightWrist]?.y].compactMap { $0 }.min()
    }
}

/// Real pose analysis for a climbing video: pulls frames from the video with
/// AVAssetImageGenerator and runs Apple Vision body pose detection (on-device) on each one.
final class PoseAnalyzer: @unchecked Sendable {

    private static let sampleIntervalMs = 100   // ~10 analysed frames per second of video
    private static let maxSamples = 150
    private static let detectSize = CGSize(width: 480, height: 480)

    private let asset: AVURLAsset
    /// Exact single frames (paused / scrubbed).
    private let exactGenerator: AVAssetImageGenerator
    /// Whole-clip pass: a little time tolerance lets the decoder run through the clip in one go.
    private let clipGenerator: AVAssetImageGenerator

    init(url: URL) {
        asset = AVURLAsset(url: url)

        exactGenerator = AVAssetImageGenerator(asset: asset)
        exactGenerator.appliesPreferredTrackTransform = true   // frames come out upright
        exactGenerator.maximumSize = Self.detectSize
        exactGenerator.requestedTimeToleranceBefore = .zero
        exactGenerator.requestedTimeToleranceAfter = .zero

        clipGenerator = AVAssetImageGenerator(asset: asset)
        clipGenerator.appliesPreferredTrackTransform = true
        clipGenerator.maximumSize = Self.detectSize
        let tolerance = CMTime(value: 30, timescale: 1000)
        clipGenerator.requestedTimeToleranceBefore = tolerance
        clipGenerator.requestedTimeToleranceAfter = tolerance
    }

    /// Detects all people in the first frame so the user can tap to lock onto one climber.
    func detectClimbersOnFirstFrame() async -> [ClimberBox] {
        let time = CMTime(value: 0, timescale: 1000)
        guard let image = try? await exactGenerator.image(at: time).image else { return [] }
        return SingleClimberTracker.detectClimbers(in: image)
    }

    /// Detects the climber's pose in the exact frame at [timeMs]. Returns nil if nobody is found.
    func analyzeFrame(timeMs: Int, lockedVisionBox: CGRect? = nil) async -> PoseFrame? {
        let time = CMTime(value: CMTimeValue(timeMs), timescale: 1000)
        guard let image = try? await exactGenerator.image(at: time).image else { return nil }
        if let lockedVisionBox {
            let candidates = SingleClimberTracker.detectClimbers(in: image)
            let tracked = SingleClimberTracker.trackLockedBox(previousVisionBox: lockedVisionBox, candidates: candidates)
            if let locked = SingleClimberTracker.detectLockedPose(in: image, timeMs: timeMs, lockedVisionBox: tracked) {
                return locked
            }
        }
        return Self.detect(image, timeMs: timeMs)
    }

    /// Samples the whole clip (~10 frames per second, up to 150) to trace how the climber moved.
    /// Locks onto a single climber via IoU + padded regionOfInterest so background climbers never hijack the skeleton.
    /// [onPartial] delivers results as they come in so the skeleton shows up right away.
    func analyzeClip(
        durationMs: Int,
        lockedBox: ClimberBox? = nil,
        routeHoldPoints: [NormPoint] = [],
        onProgress: @escaping @MainActor @Sendable (Int) -> Void,
        onPartial: @escaping @MainActor @Sendable (ClipAnalysis) -> Void
    ) async throws -> ClipAnalysis {
        let samples = min(max(durationMs / Self.sampleIntervalMs, 8), Self.maxSamples)
        let step = Double(durationMs) / Double(samples)
        let times = (0..<samples).map { CMTime(value: CMTimeValue(Double($0) * step), timescale: 1000) }

        var frames: [PoseFrame] = []
        var done = 0
        var lastPartial = 0
        var currentVisionBox: CGRect? = lockedBox?.visionRect

        for await result in clipGenerator.images(for: times) {
            try Task.checkCancellation()
            switch result {
            case .success(requestedTime: let requested, image: let image, actualTime: _):
                let ms = Int((requested.seconds * 1000).rounded())
                let candidates = SingleClimberTracker.detectClimbers(in: image)
                if currentVisionBox == nil, !candidates.isEmpty {
                    currentVisionBox = SingleClimberTracker.defaultClimber(from: candidates, routeHoldPoints: routeHoldPoints)?.visionRect
                }
                if let prevBox = currentVisionBox {
                    let tracked = SingleClimberTracker.trackLockedBox(
                        previousVisionBox: prevBox,
                        candidates: candidates,
                        routeHoldPoints: routeHoldPoints
                    )
                    currentVisionBox = tracked
                    if let frame = SingleClimberTracker.detectLockedPose(in: image, timeMs: ms, lockedVisionBox: tracked) {
                        frames.append(frame)
                    }
                } else if let frame = Self.detect(image, timeMs: ms) {
                    frames.append(frame)
                }
            case .failure(requestedTime: _, error: _):
                break // a frame that can't be decoded just counts as "no climber"
            }
            done += 1
            await onProgress(done * 100 / samples)
            if frames.count - lastPartial >= 5 {
                lastPartial = frames.count
                await onPartial(ClipAnalysis(sampledFrames: done, frames: frames))
            }
        }
        try Task.checkCancellation()
        return ClipAnalysis(sampledFrames: samples, frames: frames)
    }

    /// Runs Vision on one upright frame. Vision's y axis points up, so it's flipped to match the screen.
    private static func detect(_ image: CGImage, timeMs: Int) -> PoseFrame? {
        let request = VNDetectHumanBodyPoseRequest()
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        // Gyms are busy: when several people are found, keep the most complete, confident body
        var best: PoseLandmarks = [:]
        var bestScore: Float = 0
        for observation in request.results ?? [] {
            guard let points = try? observation.recognizedPoints(.all) else { continue }
            var landmarks: PoseLandmarks = [:]
            var score: Float = 0
            for joint in PoseJoint.allCases {
                guard let p = points[joint.visionName], p.confidence > 0.3 else { continue }
                landmarks[joint] = NormPoint(x: Double(p.location.x), y: 1 - Double(p.location.y))
                score += p.confidence
            }
            if score > bestScore {
                bestScore = score
                best = landmarks
            }
        }
        return best.count >= 6 ? PoseFrame(timeMs: timeMs, landmarks: best) : nil
    }
}

/// Results of analysing a whole clip.
struct ClipAnalysis: Sendable {
    let sampledFrames: Int
    let frames: [PoseFrame]
    /// Frames with jitter removed (see [smooth]).
    let smoothed: [PoseFrame]
    let hipPath: [NormPoint]

    /// Further apart than this = the climber was lost in between: don't blend across it.
    private static let maxBlendGapMs = 700

    init(sampledFrames: Int, frames: [PoseFrame]) {
        self.sampledFrames = sampledFrames
        self.frames = frames
        let smoothed = Self.smooth(frames)
        self.smoothed = smoothed
        self.hipPath = smoothed.compactMap(\.hipCenter)
    }

    /// Each landmark is averaged with the same landmark in the previous and next frame
    /// (weights 1-2-1), so the skeleton doesn't shake.
    private static func smooth(_ frames: [PoseFrame]) -> [PoseFrame] {
        frames.indices.map { i in
            let f = frames[i]
            let prev = i > 0 ? frames[i - 1] : nil
            let next = i + 1 < frames.count ? frames[i + 1] : nil
            var out: PoseLandmarks = [:]
            for (joint, p) in f.landmarks {
                var sx = p.x * 2, sy = p.y * 2, w = 2.0
                if let q = prev?.landmarks[joint] { sx += q.x; sy += q.y; w += 1 }
                if let q = next?.landmarks[joint] { sx += q.x; sy += q.y; w += 1 }
                out[joint] = NormPoint(x: sx / w, y: sy / w)
            }
            return PoseFrame(timeMs: f.timeMs, landmarks: out)
        }
    }

    /// Skeleton at any moment of the video: blends the two analysed frames around [timeMs]
    /// so the skeleton glides with the climber instead of jumping between samples.
    func pose(at timeMs: Int) -> PoseLandmarks? {
        guard !smoothed.isEmpty else { return nil }
        // Binary search for the first analysed frame at or after timeMs
        var lo = 0, hi = smoothed.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if smoothed[mid].timeMs < timeMs { lo = mid + 1 } else { hi = mid }
        }
        if lo == 0 { return smoothed[0].landmarks }
        if lo == smoothed.count { return smoothed[smoothed.count - 1].landmarks }
        let a = smoothed[lo - 1], b = smoothed[lo]
        let span = max(b.timeMs - a.timeMs, 1)
        if span > Self.maxBlendGapMs {
            return (timeMs - a.timeMs < b.timeMs - timeMs ? a : b).landmarks
        }
        let t = min(max(Double(timeMs - a.timeMs) / Double(span), 0), 1)
        // Union of both frames: a joint missing from one side is held instead of popping in/out
        var out: PoseLandmarks = [:]
        for joint in Set(a.landmarks.keys).union(b.landmarks.keys) {
            switch (a.landmarks[joint], b.landmarks[joint]) {
            case let (pa?, pb?): out[joint] = NormPoint(x: pa.x + (pb.x - pa.x) * t, y: pa.y + (pb.y - pa.y) * t)
            case let (pa?, nil): out[joint] = pa
            case let (nil, pb?): out[joint] = pb
            default: break
            }
        }
        return out
    }

    /// Hip path with times, kept on the attempt for comparing (smoothed, like the drawn path).
    var hipTrack: HipTrack { HipTrack(frames: smoothed) }

    /// Time on wall, height, rests and falls (from the smoothed frames, so jitter isn't a "fall").
    var insights: ClipInsights? { ClipInsights(frames: smoothed, sampledFrames: sampledFrames) }

    func summary(durationMs: Int) -> String {
        guard insights != nil else { return "No climber detected. Try a clip where the whole body is visible." }
        return "Tracked over \(durationMs / 1000)s of video."
    }
}
