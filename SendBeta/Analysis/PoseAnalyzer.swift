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
    /// 720px gives Vision enough detail to track climbers cleanly even in wide full-wall shots.
    private static let detectSize = CGSize(width: 720, height: 720)
    /// Maximum gap (ms) over which brief 1–4 frame occlusions are interpolated smoothly.
    static let maxBridgeGapMs = 500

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
            if let locked = SingleClimberTracker.detectLockedPose(in: image, timeMs: timeMs, lockedVisionBox: lockedVisionBox) {
                return locked
            }
            if let matched = SingleClimberTracker.detectBestMatchingPose(in: image, timeMs: timeMs, nearVisionBox: lockedVisionBox) {
                return matched
            }
        }
        return SingleClimberTracker.detectBestMatchingPose(in: image, timeMs: timeMs, nearVisionBox: nil)
    }

    /// Samples the whole clip (~10 frames per second, up to 150) to trace how the climber moved.
    /// Uses a 3-tier tracking cascade so background climbers don't hijack the skeleton AND fast dynos,
    /// wall-facing poses, or brief occlusions don't drop frames:
    ///  1. Padded ROI locked onto the climber's predicted pose box.
    ///  2. Full-frame Vision body pose filtered by proximity to the locked climber (immediately re-centers the box).
    ///  3. Brief 1–4 frame dropout bridging across sampled timestamps.
    func analyzeClip(
        durationMs: Int,
        lockedBox: ClimberBox? = nil,
        routeHoldPoints: [NormPoint] = [],
        onProgress: @escaping @MainActor @Sendable (Int) -> Void,
        onPartial: @escaping @MainActor @Sendable (ClipAnalysis) -> Void
    ) async throws -> ClipAnalysis {
        let samples = min(max(durationMs / Self.sampleIntervalMs, 8), Self.maxSamples)
        let step = Double(durationMs) / Double(samples)
        let sampledTimesMs = (0..<samples).map { Int((Double($0) * step).rounded()) }
        let times = sampledTimesMs.map { CMTime(value: CMTimeValue($0), timescale: 1000) }

        var rawFrames: [PoseFrame] = []
        var done = 0
        var lastPartial = 0

        var currentVisionBox: CGRect? = lockedBox?.visionRect
        var velocity = CGVector.zero
        var missedStreak = 0

        for await result in clipGenerator.images(for: times) {
            try Task.checkCancellation()
            switch result {
            case .success(requestedTime: let requested, image: let image, actualTime: _):
                let ms = Int((requested.seconds * 1000).rounded())
                var detected: PoseFrame?

                if let prevBox = currentVisionBox {
                    // Predict next box with recent velocity so fast dynos stay inside the ROI
                    let predicted = SingleClimberTracker.predictNextBox(previous: prevBox, velocity: velocity)
                    let roiPad: CGFloat = missedStreak > 0 ? 0.40 : 0.28

                    // Tier 1: Fast locked padded-ROI body pose
                    let roiFrame = SingleClimberTracker.detectLockedPose(
                        in: image,
                        timeMs: ms,
                        lockedVisionBox: predicted,
                        pad: roiPad
                    )

                    if let roiFrame, roiFrame.landmarks.count >= 6 {
                        detected = roiFrame
                    } else {
                        // Tier 2: Full-frame proximity-locked fallback (recovers wall-facing/extended moves)
                        let searchRadius: CGFloat = missedStreak >= 3 ? 0.55 : 0.35
                        let fullFrame = SingleClimberTracker.detectBestMatchingPose(
                            in: image,
                            timeMs: ms,
                            nearVisionBox: predicted,
                            maxCenterDistance: searchRadius,
                            routeHoldPoints: routeHoldPoints
                        )
                        // Keep whichever found more joints
                        if let fullFrame, fullFrame.landmarks.count >= (roiFrame?.landmarks.count ?? 0) {
                            detected = fullFrame
                        } else {
                            detected = roiFrame
                        }
                    }
                } else {
                    // No lock yet: find best body matching route holds (or most confident climber)
                    detected = SingleClimberTracker.detectBestMatchingPose(
                        in: image,
                        timeMs: ms,
                        nearVisionBox: nil,
                        routeHoldPoints: routeHoldPoints
                    )
                }

                if let frame = detected {
                    rawFrames.append(frame)
                    missedStreak = 0
                    // Update tracked box directly from the detected skeleton so we NEVER get stuck on a stale box
                    if let newBox = SingleClimberTracker.visionBox(from: frame.landmarks) {
                        if let prev = currentVisionBox {
                            velocity = CGVector(
                                dx: (newBox.midX - prev.midX) * 0.65,
                                dy: (newBox.midY - prev.midY) * 0.65
                            )
                        }
                        currentVisionBox = newBox
                    }
                } else {
                    missedStreak += 1
                    // Decay velocity while missed so predicted box doesn't drift off-screen
                    velocity = CGVector(dx: velocity.dx * 0.4, dy: velocity.dy * 0.4)
                }
            case .failure(requestedTime: _, error: _):
                missedStreak += 1
            }

            done += 1
            await onProgress(done * 100 / samples)
            if rawFrames.count - lastPartial >= 5 {
                lastPartial = rawFrames.count
                let partial = Self.bridgeShortGaps(frames: rawFrames, sampledTimesMs: Array(sampledTimesMs.prefix(done)))
                await onPartial(ClipAnalysis(sampledFrames: done, frames: partial))
            }
        }
        try Task.checkCancellation()
        let bridged = Self.bridgeShortGaps(frames: rawFrames, sampledTimesMs: sampledTimesMs)
        return ClipAnalysis(sampledFrames: samples, frames: bridged)
    }

    /// Interpolates isolated 1–4 frame dropouts (≤ `maxBridgeGapMs`) between two genuinely tracked frames
    /// and fills missing individual joints from neighboring frames so the skeleton tracks smoothly without gaps.
    static func bridgeShortGaps(frames: [PoseFrame], sampledTimesMs: [Int], maxGapMs: Int = maxBridgeGapMs) -> [PoseFrame] {
        guard frames.count >= 2 else { return frames }
        let sorted = frames.sorted { $0.timeMs < $1.timeMs }
        var out: [PoseFrame] = []
        out.reserveCapacity(sampledTimesMs.count)

        for i in 0..<(sorted.count - 1) {
            let a = sorted[i]
            let b = sorted[i + 1]
            out.append(a)

            let span = b.timeMs - a.timeMs
            guard span > 1, span <= maxGapMs else { continue }

            // Insert interpolated frames at any missed sampled timestamps strictly between a and b
            for tMs in sampledTimesMs where tMs > a.timeMs && tMs < b.timeMs {
                let frac = Double(tMs - a.timeMs) / Double(span)
                var lm: PoseLandmarks = [:]
                for joint in Set(a.landmarks.keys).union(b.landmarks.keys) {
                    switch (a.landmarks[joint], b.landmarks[joint]) {
                    case let (pa?, pb?):
                        lm[joint] = NormPoint(x: pa.x + (pb.x - pa.x) * frac, y: pa.y + (pb.y - pa.y) * frac)
                    case let (pa?, nil):
                        lm[joint] = pa
                    case let (nil, pb?):
                        lm[joint] = pb
                    default:
                        break
                    }
                }
                if lm.count >= SingleClimberTracker.minJointCount {
                    out.append(PoseFrame(timeMs: tMs, landmarks: lm))
                }
            }
        }
        out.append(sorted.last!)
        return out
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
