import SwiftUI
import UIKit

enum LimbCode: String, CaseIterable, Codable, Identifiable, Sendable {
    case lh = "LH", rh = "RH", lf = "LF", rf = "RF"

    var id: String { rawValue }
    var isFoot: Bool { self == .lf || self == .rf }

    var label: String {
        switch self {
        case .lh: "Left Hand"
        case .rh: "Right Hand"
        case .lf: "Left Foot"
        case .rf: "Right Foot"
        }
    }

    var badgeColor: Color {
        switch self {
        case .lh: Color.lime
        case .rh: Color.limeDark
        case .lf: Color.sbBlue
        case .rf: Color(hex: 0x4E9AF1)
        }
    }

    var textColor: Color { self == .rf ? .white : .ink }
}

enum GripType: String, CaseIterable, Codable, Identifiable, Sendable {
    case jug = "Jug"
    case crimp = "Crimp"
    case pinch = "Pinch"
    case sloper = "Sloper"
    case pocket = "Pocket"
    case volume = "Volume"
    case heelHook = "Heel Hook"
    case toeHook = "Toe Hook"
    case smear = "Smear"
    case footChip = "Foot Chip"

    var id: String { rawValue }
}

enum HoldRole: String, CaseIterable, Codable, Identifiable, Sendable {
    case start = "Start"
    case hand = "Hand"
    case foot = "Foot"
    case finish = "Finish"

    var id: String { rawValue }

    var strokeColor: Color {
        switch self {
        case .start: Color.sbGreen
        case .hand: Color.lime
        case .foot: Color.sbBlue
        case .finish: Color.coral
        }
    }

    var badgeTextColor: Color {
        switch self {
        case .start, .finish: .white
        case .hand, .foot: .ink
        }
    }

    var shortLabel: String {
        switch self {
        case .start: "START"
        case .hand: "HAND"
        case .foot: "FOOT"
        case .finish: "TOP"
        }
    }

    var iconName: String {
        switch self {
        case .start: "play.fill"
        case .hand: "hand.raised.fill"
        case .foot: "shoeprints.fill"
        case .finish: "flag.checkered"
        }
    }

    var next: HoldRole {
        switch self {
        case .start: .hand
        case .hand: .foot
        case .foot: .finish
        case .finish: .start
        }
    }
}

/// One detected or manually dropped hold on a wall photo (normalized 0...1).
struct ScannedHold: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var x: Double
    var y: Double
    var w: Double
    var h: Double
    var colorName: String
    var colorHex: UInt32
    var holdType: String
    var confidence: Double
    var isStartCandidate: Bool = false
    var isManual: Bool = false
    var inActiveRoute: Bool = true
    /// Optional normalized polygon outline hugging the real hold shape (0...1 in image coordinates).
    var contour: [NormPoint]? = nil
    /// Explicit climbing role assigned on the interactive canvas (Start, Hand, Foot, Finish).
    var role: HoldRole? = nil
    /// Optional explicit sequence number (1, 2, 3...) shown directly on the hold outline.
    var sequenceNumber: Int? = nil

    /// Effective role for styling: explicit role, or `.start` if marked as a start candidate.
    var effectiveRole: HoldRole {
        if let role { return role }
        return isStartCandidate ? .start : .hand
    }

    /// Builds a smooth closed Path reshaped to match the hold's detected contour (or an organic oval fallback).
    func shapePath(in rect: CGRect) -> Path {
        if let pts = contour, pts.count >= 3 {
            let screenPts = pts.map { CGPoint(x: rect.minX + $0.x * rect.width, y: rect.minY + $0.y * rect.height) }
            return Self.smoothClosedPath(points: screenPts)
        }
        let cx = rect.minX + x * rect.width
        let cy = rect.minY + y * rect.height
        let hw = max(w * rect.width, 22)
        let hh = max(h * rect.height, 22)
        return Path(ellipseIn: CGRect(x: cx - hw / 2, y: cy - hh / 2, width: hw, height: hh))
    }

    /// Accurate hit-testing: tests `shapePath(in:).contains(screenPoint)` first for irregular holds & volumes,
    /// then falls back to a small touch target around the center for tiny foot chips.
    func contains(screenPoint: CGPoint, in rect: CGRect, fallbackRadius: CGFloat = 18) -> Bool {
        if shapePath(in: rect).contains(screenPoint) {
            return true
        }
        let cx = rect.minX + x * rect.width
        let cy = rect.minY + y * rect.height
        return hypot(cx - screenPoint.x, cy - screenPoint.y) <= fallbackRadius
    }

    /// Moves the hold center AND shifts its polygon contour by the same delta so the outline never detaches.
    mutating func translate(to newCenter: NormPoint) {
        let dx = newCenter.x - x
        let dy = newCenter.y - y
        x = min(max(newCenter.x, 0), 1)
        y = min(max(newCenter.y, 0), 1)
        if let pts = contour {
            contour = pts.map { p in
                NormPoint(x: min(max(p.x + dx, 0), 1), y: min(max(p.y + dy, 0), 1))
            }
        }
    }

    /// Scales the hold's outline and bounding box proportionally around its center `(x, y)`.
    mutating func scale(by factor: Double) {
        let f = min(max(factor, 0.35), 3.0)
        w = min(max(w * f, 0.012), 0.45)
        h = min(max(h * f, 0.012), 0.45)
        if let pts = contour, pts.count >= 3 {
            contour = pts.map { p in
                NormPoint(
                    x: min(max(x + (p.x - x) * f, 0), 1),
                    y: min(max(y + (p.y - y) * f, 0), 1)
                )
            }
        }
    }

    /// Builds a true pixel-circular normalized polygon contour (never stretched on portrait photos).
    static func circleContour(
        center: NormPoint,
        radiusX: Double,
        radiusY: Double,
        segments: Int = 24
    ) -> [NormPoint] {
        (0..<segments).map { i in
            let theta = Double(i) * (2.0 * .pi / Double(segments))
            return NormPoint(
                x: min(max(center.x + cos(theta) * radiusX, 0), 1),
                y: min(max(center.y + sin(theta) * radiusY, 0), 1)
            )
        }
    }

    /// Smooth closed quadratic-curve spline passing cleanly around a hold's boundary points.
    static func smoothClosedPath(points: [CGPoint]) -> Path {
        var path = Path()
        guard points.count >= 3 else { return path }
        let n = points.count
        let startMid = CGPoint(
            x: (points[n - 1].x + points[0].x) / 2,
            y: (points[n - 1].y + points[0].y) / 2
        )
        path.move(to: startMid)
        for i in 0..<n {
            let cur = points[i]
            let next = points[(i + 1) % n]
            let mid = CGPoint(x: (cur.x + next.x) / 2, y: (cur.y + next.y) / 2)
            path.addQuadCurve(to: mid, control: cur)
        }
        path.closeSubpath()
        return path
    }
}

/// Ordered move in a route's beta sequence. Multiple steps may reference the same `holdId`.
struct BetaStep: Identifiable, Codable, Hashable, Sendable {
    var id: String = UUID().uuidString
    var stepNumber: Int
    var holdId: String
    var limb: LimbCode
    var gripType: GripType
    var note: String?
    /// File name inside Documents/hold_crops/ (auto-cropped or snapped close-up photo)
    var closeUpFileName: String?
    var linkedVideoTimeMs: Int?
    /// Optional spatial movement direction from the previous step (e.g. "Up-Right", "Traverse Left").
    var moveDirection: String?
    /// Optional real-world reach distance in cm (when calibrated via T-nut / wall reference scaling).
    var reachCm: Double?

    var shortBadge: String { "\(stepNumber):\(limb.rawValue)" }
}

struct RouteBetaPayload: Codable, Equatable, Sendable {
    var holds: [ScannedHold]
    var steps: [BetaStep]
    /// Real-world scale factor (cm per normalized wall-photo unit), calibrated from known T-nut spacing.
    var cmPerNormUnit: Double?

    func steps(for holdId: String) -> [BetaStep] {
        steps.filter { $0.holdId == holdId }.sorted { $0.stepNumber < $1.stepNumber }
    }

    /// Re-numbers steps 1…N in order.
    mutating func renumberSteps() {
        let sorted = steps.sorted { $0.stepNumber < $1.stepNumber }
        steps = sorted.enumerated().map { idx, step in
            var copy = step
            copy.stepNumber = idx + 1
            return copy
        }
    }

    static func decode(_ json: String?) -> RouteBetaPayload {
        guard let json, let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(RouteBetaPayload.self, from: data) else {
            return RouteBetaPayload(holds: [], steps: [])
        }
        return decoded
    }

    func encode() -> String? {
        guard !holds.isEmpty || !steps.isEmpty else { return nil }
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

extension UIImage {
    /// Renders the image into an upright `.up` bitmap whenever EXIF orientation isn't `.up`.
    /// Prevents 90° coordinate mismatches between SwiftUI display and raw `CGImage` pixel buffers.
    func normalizedUpImage() -> UIImage {
        if imageOrientation == .up, cgImage != nil { return self }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { _ in
            draw(in: CGRect(origin: .zero, size: size))
        }
    }
}

/// Auto-crops a zoomed square close-up of a hold directly from the full-res wall UIImage.
enum HoldCropper {
    static func cropCloseUp(from wallImage: UIImage, hold: ScannedHold, paddingFactor: CGFloat = 2.0) -> UIImage? {
        let upright = wallImage.normalizedUpImage()
        guard let cg = upright.cgImage else { return nil }
        let nw = CGFloat(cg.width)
        let nh = CGFloat(cg.height)
        let cropSize = max(
            max(CGFloat(hold.w) * nw, CGFloat(hold.h) * nh) * paddingFactor,
            min(nw, nh) * 0.14
        )
        let cx = CGFloat(hold.x) * nw
        let cy = CGFloat(hold.y) * nh
        let rect = CGRect(
            x: max(0, min(nw - cropSize, cx - cropSize / 2)),
            y: max(0, min(nh - cropSize, cy - cropSize / 2)),
            width: min(cropSize, nw),
            height: min(cropSize, nh)
        ).integral
        guard rect.width > 0, rect.height > 0, let cropped = cg.cropping(to: rect) else { return nil }
        return UIImage(cgImage: cropped, scale: upright.scale, orientation: .up)
    }

    /// Crops and persists a hold close-up to Documents/hold_crops/, returning its file name.
    static func cropAndStore(from wallImage: UIImage, hold: ScannedHold, paddingFactor: CGFloat = 2.0) -> String? {
        guard let cropped = cropCloseUp(from: wallImage, hold: hold, paddingFactor: paddingFactor) else { return nil }
        return MediaFiles.storeHoldCrop(cropped)
    }
}
