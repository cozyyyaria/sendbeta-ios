import Foundation
import Vision
import CoreGraphics

struct ClimberBox: Identifiable, Equatable, Sendable {
    let id: String
    /// Normalized in Vision coordinates (origin bottom-left, 0...1)
    let visionRect: CGRect

    /// Normalized in SwiftUI screen coordinates (origin top-left, 0...1)
    var screenRect: CGRect {
        CGRect(x: visionRect.minX, y: 1 - visionRect.maxY, width: visionRect.width, height: visionRect.height)
    }
}

enum SingleClimberTracker {
    /// Minimum joint confidence accepted from Apple Vision.
    /// Climbing clips often have wall-facing or side-on limbs in the 0.15–0.30 range.
    static let minJointConfidence: Float = 0.15
    /// Minimum number of valid joints to keep a frame (keeps partial-occlusion frames alive).
    static let minJointCount = 4

    /// Detect all people on a frame so the user can tap to lock onto one climber.
    /// Uses both `VNDetectHumanBodyPoseRequest` (far more reliable on wall-facing climbers!)
    /// and `VNDetectHumanRectanglesRequest` as a union.
    static func detectClimbers(in image: CGImage) -> [ClimberBox] {
        let poseReq = VNDetectHumanBodyPoseRequest()
        let rectReq = VNDetectHumanRectanglesRequest()
        rectReq.upperBodyOnly = false
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        try? handler.perform([poseReq, rectReq])

        var boxes: [CGRect] = []
        for obs in poseReq.results ?? [] {
            if let lm = extractLandmarks(from: obs, roi: CGRect(x: 0, y: 0, width: 1, height: 1)),
               let rect = visionBox(from: lm) {
                boxes.append(rect)
            }
        }
        for obs in rectReq.results ?? [] {
            let r = obs.boundingBox
            if !boxes.contains(where: { iou($0, r) > 0.35 }) {
                boxes.append(r)
            }
        }
        return boxes.enumerated().map { idx, rect in
            ClimberBox(id: "climber-\(idx)", visionRect: rect)
        }
    }

    /// Picks the best default climber on frame 1: highest overlap with route holds, or largest bounding box.
    static func defaultClimber(from candidates: [ClimberBox], routeHoldPoints: [NormPoint] = []) -> ClimberBox? {
        guard !candidates.isEmpty else { return nil }
        if !routeHoldPoints.isEmpty {
            let bestOverlap = candidates.max {
                overlapCount($0.screenRect, routeHoldPoints) < overlapCount($1.screenRect, routeHoldPoints)
            }
            if let bestOverlap, overlapCount(bestOverlap.screenRect, routeHoldPoints) > 0 {
                return bestOverlap
            }
        }
        return candidates.max { ($0.visionRect.width * $0.visionRect.height) < ($1.visionRect.width * $1.visionRect.height) }
    }

    /// Builds a Vision-coordinate bounding box (origin bottom-left) tightly enclosing detected skeleton landmarks.
    /// Updating the tracked box directly from the skeleton prevents getting stuck when human-rectangle detection
    /// misses a wall-facing, twisted, or overhanging climber.
    static func visionBox(from landmarks: PoseLandmarks) -> CGRect? {
        guard !landmarks.isEmpty else { return nil }
        let xs = landmarks.values.map { min(max($0.x, 0), 1) }
        let ys = landmarks.values.map { min(max(1.0 - $0.y, 0), 1) } // flip screen-y to Vision bottom-left y
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return nil }
        let w = max(maxX - minX, 0.12)
        let h = max(maxY - minY, 0.18)
        let cx = (minX + maxX) / 2
        let cy = (minY + maxY) / 2
        let x = max(0, min(1 - w, cx - w / 2))
        let y = max(0, min(1 - h, cy - h / 2))
        return CGRect(x: x, y: y, width: min(w, 1 - x), height: min(h, 1 - y))
    }

    /// Shifts a Vision bounding box slightly along recent motion velocity so fast dynos and falls stay centered.
    static func predictNextBox(previous: CGRect, velocity: CGVector) -> CGRect {
        let dx = min(max(velocity.dx, -0.12), 0.12)
        let dy = min(max(velocity.dy, -0.12), 0.12)
        let x = max(0, min(1 - previous.width, previous.origin.x + dx))
        let y = max(0, min(1 - previous.height, previous.origin.y + dy))
        return CGRect(x: x, y: y, width: previous.width, height: previous.height)
    }

    /// Expands a Vision rect by padding strictly clamped inside [0, 1] so outstretched climbing arms & flags stay inside the ROI.
    static func paddedROI(_ rect: CGRect, pad: CGFloat = 0.28) -> CGRect {
        let dx = max(rect.width * pad, 0.08)
        let dy = max(rect.height * pad, 0.08)
        let w = min(1.0, max(rect.width + dx * 2, 0.15))
        let h = min(1.0, max(rect.height + dy * 2, 0.15))
        let x = min(max(0, rect.midX - w / 2), 1.0 - w)
        let y = min(max(0, rect.midY - h / 2), 1.0 - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Intersection over Union between two bounding boxes for frame-to-frame lock continuity.
    static func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let inter = a.intersection(b)
        guard !inter.isNull else { return 0 }
        let interArea = inter.width * inter.height
        let unionArea = a.width * a.height + b.width * b.height - interArea
        return unionArea > 0 ? interArea / unionArea : 0
    }

    /// Picks the next frame's bounding box matching the locked climber via IoU (falls back to route hold proximity).
    static func trackLockedBox(
        previousVisionBox: CGRect,
        candidates: [ClimberBox],
        routeHoldPoints: [NormPoint] = []
    ) -> CGRect {
        if let bestIoU = candidates.max(by: { iou($0.visionRect, previousVisionBox) < iou($1.visionRect, previousVisionBox) }),
           iou(bestIoU.visionRect, previousVisionBox) > 0.20 {
            return bestIoU.visionRect
        }
        // Route-proximity tie-breaker if climber momentarily occluded
        if !routeHoldPoints.isEmpty,
           let bestRoute = candidates.max(by: { overlapCount($0.screenRect, routeHoldPoints) < overlapCount($1.screenRect, routeHoldPoints) }),
           overlapCount(bestRoute.screenRect, routeHoldPoints) > 0 {
            return bestRoute.visionRect
        }
        return previousVisionBox
    }

    private static func overlapCount(_ screenRect: CGRect, _ points: [NormPoint]) -> Int {
        points.filter { screenRect.contains(CGPoint(x: $0.x, y: $0.y)) }.count
    }

    /// Tier 1 (Crop-and-infer): runs Vision Body Pose inside the locked climber's generously padded ROI,
    /// picking the body observation closest to the locked center and converting ROI-relative keypoints back
    /// into full-frame normalized screen coordinates.
    static func detectLockedPose(in image: CGImage, timeMs: Int, lockedVisionBox: CGRect, pad: CGFloat = 0.28) -> PoseFrame? {
        let roi = paddedROI(lockedVisionBox, pad: pad)
        let req = VNDetectHumanBodyPoseRequest()
        req.regionOfInterest = roi
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        guard (try? handler.perform([req])) != nil,
              let results = req.results, !results.isEmpty else {
            return nil
        }

        let targetCenter = CGPoint(x: lockedVisionBox.midX, y: lockedVisionBox.midY)
        return pickBestObservation(results, roi: roi, timeMs: timeMs, nearVisionCenter: targetCenter, maxCenterDistance: 0.45)
    }

    /// Tier 2 (Full-frame proximity-locked fallback): runs full-frame Vision Body Pose and selects ONLY
    /// the climber whose center is near `nearVisionBox` so background climbers cannot hijack the skeleton,
    /// while fast dynos, wall-facing poses, and partial occlusions are recovered immediately.
    static func detectBestMatchingPose(
        in image: CGImage,
        timeMs: Int,
        nearVisionBox: CGRect?,
        maxCenterDistance: CGFloat = 0.35,
        routeHoldPoints: [NormPoint] = []
    ) -> PoseFrame? {
        let fullROI = CGRect(x: 0, y: 0, width: 1, height: 1)
        let req = VNDetectHumanBodyPoseRequest()
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        guard (try? handler.perform([req])) != nil,
              let results = req.results, !results.isEmpty else {
            return nil
        }

        let targetCenter = nearVisionBox.map { CGPoint(x: $0.midX, y: $0.midY) }
        if let matched = pickBestObservation(
            results,
            roi: fullROI,
            timeMs: timeMs,
            nearVisionCenter: targetCenter,
            maxCenterDistance: maxCenterDistance
        ) {
            return matched
        }

        // If no lock existed yet, prefer whoever overlaps the route holds most
        if nearVisionBox == nil, !routeHoldPoints.isEmpty {
            var bestFrame: PoseFrame?
            var bestOverlap = -1
            for obs in results {
                guard let lm = extractLandmarks(from: obs, roi: fullROI),
                      lm.count >= minJointCount,
                      let vBox = visionBox(from: lm) else { continue }
                let sBox = CGRect(x: vBox.minX, y: 1 - vBox.maxY, width: vBox.width, height: vBox.height)
                let count = overlapCount(sBox, routeHoldPoints)
                if count > bestOverlap {
                    bestOverlap = count
                    bestFrame = PoseFrame(timeMs: timeMs, landmarks: lm)
                }
            }
            if let bestFrame { return bestFrame }
        }

        return nil
    }

    // MARK: - Helpers

    private static func pickBestObservation(
        _ observations: [VNHumanBodyPoseObservation],
        roi: CGRect,
        timeMs: Int,
        nearVisionCenter: CGPoint?,
        maxCenterDistance: CGFloat
    ) -> PoseFrame? {
        var bestLandmarks: PoseLandmarks?
        var bestScore: Double = -.infinity

        for obs in observations {
            guard let (lm, confSum) = extractLandmarksWithScore(from: obs, roi: roi),
                  lm.count >= minJointCount else { continue }

            var score = Double(confSum) + Double(lm.count) * 0.25
            if let target = nearVisionCenter, let box = visionBox(from: lm) {
                let dist = hypot(box.midX - target.x, box.midY - target.y)
                if dist > maxCenterDistance { continue }
                // Strongly reward proximity to the locked climber so background people never win
                score -= Double(dist) * 8.0
            }
            if score > bestScore {
                bestScore = score
                bestLandmarks = lm
            }
        }
        return bestLandmarks.map { PoseFrame(timeMs: timeMs, landmarks: $0) }
    }

    private static func extractLandmarks(from obs: VNHumanBodyPoseObservation, roi: CGRect) -> PoseLandmarks? {
        extractLandmarksWithScore(from: obs, roi: roi)?.0
    }

    private static func extractLandmarksWithScore(
        from obs: VNHumanBodyPoseObservation,
        roi: CGRect
    ) -> (PoseLandmarks, Float)? {
        guard let points = try? obs.recognizedPoints(.all) else { return nil }
        var landmarks: PoseLandmarks = [:]
        var score: Float = 0
        for joint in PoseJoint.allCases {
            guard let p = points[joint.visionName], p.confidence >= minJointConfidence else { continue }
            let fullX = roi.origin.x + p.location.x * roi.size.width
            let fullY = roi.origin.y + p.location.y * roi.size.height
            // Clamp safely inside [0, 1]
            let clampedX = min(max(Double(fullX), 0), 1)
            let clampedY = min(max(1.0 - Double(fullY), 0), 1)
            landmarks[joint] = NormPoint(x: clampedX, y: clampedY)
            score += p.confidence
        }
        return landmarks.isEmpty ? nil : (landmarks, score)
    }
}
