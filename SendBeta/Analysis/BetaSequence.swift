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

/// Auto-crops a zoomed square close-up of a hold directly from the full-res wall UIImage.
enum HoldCropper {
    static func cropCloseUp(from wallImage: UIImage, hold: ScannedHold, paddingFactor: CGFloat = 2.0) -> UIImage? {
        guard let cg = wallImage.cgImage else { return nil }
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
        return UIImage(cgImage: cropped, scale: wallImage.scale, orientation: wallImage.imageOrientation)
    }

    /// Crops and persists a hold close-up to Documents/hold_crops/, returning its file name.
    static func cropAndStore(from wallImage: UIImage, hold: ScannedHold, paddingFactor: CGFloat = 2.0) -> String? {
        guard let cropped = cropCloseUp(from: wallImage, hold: hold, paddingFactor: paddingFactor) else { return nil }
        return MediaFiles.storeHoldCrop(cropped)
    }
}
