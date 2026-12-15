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
    /// Detect all people on a frame so the user can tap to lock onto one climber.
    static func detectClimbers(in image: CGImage) -> [ClimberBox] {
        let req = VNDetectHumanRectanglesRequest()
        req.upperBodyOnly = false
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        try? handler.perform([req])
        return (req.results ?? []).enumerated().map { idx, obs in
            ClimberBox(id: "climber-\(idx)", visionRect: obs.boundingBox)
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

    /// Expands a Vision rect by 15% padding clamped to [0, 1] for cleaner pose keypoints.
    static func paddedROI(_ rect: CGRect, pad: CGFloat = 0.15) -> CGRect {
        let dx = rect.width * pad
        let dy = rect.height * pad
        let x = max(0, rect.minX - dx)
        let y = max(0, rect.minY - dy)
        let w = min(1 - x, rect.width + dx * 2)
        let h = min(1 - y, rect.height + dy * 2)
        return CGRect(x: x, y: y, width: max(w, 0.05), height: max(h, 0.05))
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
           iou(bestIoU.visionRect, previousVisionBox) > 0.25 {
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

    /// Crop-and-infer: runs Vision Body Pose STRICTLY inside the locked climber's padded ROI,
    /// converting ROI-relative keypoints back into full-frame normalized screen coordinates.
    static func detectLockedPose(in image: CGImage, timeMs: Int, lockedVisionBox: CGRect) -> PoseFrame? {
        let roi = paddedROI(lockedVisionBox, pad: 0.15)
        let req = VNDetectHumanBodyPoseRequest()
        req.regionOfInterest = roi
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        guard (try? handler.perform([req])) != nil,
              let obs = req.results?.first,
              let points = try? obs.recognizedPoints(.all) else {
            return nil
        }
        var landmarks: PoseLandmarks = [:]
        for joint in PoseJoint.allCases {
            guard let p = points[joint.visionName], p.confidence > 0.3 else { continue }
            // Vision returns recognizedPoints normalized to the ROI; map back into full-image Vision coords,
            // then flip y to SwiftUI screen coordinates.
            let fullX = roi.origin.x + p.location.x * roi.size.width
            let fullY = roi.origin.y + p.location.y * roi.size.height
            landmarks[joint] = NormPoint(x: Double(fullX), y: 1 - Double(fullY))
        }
        return landmarks.count >= 6 ? PoseFrame(timeMs: timeMs, landmarks: landmarks) : nil
    }
}
