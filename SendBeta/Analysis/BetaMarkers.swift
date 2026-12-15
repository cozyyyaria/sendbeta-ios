import SwiftUI

/// A point as a fraction of the video frame or photo (0…1), so it lines up at any screen size.
struct NormPoint: Hashable, Codable, Sendable {
    var x: Double
    var y: Double
}

/// Kinds of marker a climber can place on the video. "single" types can only be placed once.
/// Raw values match the Android app's JSON.
enum BetaMarkerType: String, CaseIterable, Codable, Sendable {
    case start = "START", crux = "CRUX", top = "TOP"
    case foot = "FOOT", rest = "REST", heel = "HEEL", dyno = "DYNO", note = "NOTE"
    /// Where the climber came off. Placed automatically when the analysis spots a sudden drop.
    case fall = "FALL"

    var label: String {
        switch self {
        case .start: "Start"
        case .crux: "Crux"
        case .top: "Finish"
        case .foot: "Foot"
        case .rest: "Rest"
        case .heel: "Heel hook"
        case .dyno: "Dyno"
        case .note: "Note"
        case .fall: "Fall"
        }
    }

    var color: Color {
        switch self {
        case .start: Color(hex: 0x1A7F55)
        case .crux: Color(hex: 0xFF7F66)
        case .top: Color(hex: 0xEDAF27)
        case .foot: Color(hex: 0x3D8BFF)
        case .rest: Color(hex: 0x8A6CFF)
        case .heel: Color(hex: 0xC2185B)
        case .dyno: Color(hex: 0x7CB342)
        case .note: Color(hex: 0x18201D)
        case .fall: Color(hex: 0xD93B2B)
        }
    }

    var single: Bool { self == .start || self == .crux || self == .top || self == .fall }
}

/// One marker on the video: where (fractions of the frame), when (timeMs), an optional grip type, and an optional note.
struct BetaMarker: Identifiable, Hashable {
    let id: Int
    var type: BetaMarkerType
    var point: NormPoint
    var timeMs: Int
    var text: String?
    var gripType: GripType? = nil

    /// Text drawn on the pin (includes grip type when tagged, e.g. "CRUX · CRIMP").
    var pinLabel: String {
        let base: String
        if type == .note, let text, !text.trimmingCharacters(in: .whitespaces).isEmpty {
            base = String(text.prefix(20))
        } else {
            base = type.label.uppercased()
        }
        if let gripType {
            return "\(base) · \(gripType.rawValue.uppercased())"
        }
        return base
    }

    private static let fadeInMs = 400
    private static let holdMs = 2000
    private static let fadeOutMs = 500

    /// How visible the marker is at [nowMs] (0 = hidden, 1 = fully visible).
    /// It fades in just before its moment and fades out ~2 s after, so the video doesn't get cluttered.
    /// The start hold is visible from the beginning of the clip until shortly after it's used.
    func alpha(at nowMs: Int) -> Double {
        let showFrom = type == .start ? 0 : timeMs - Self.fadeInMs
        let fullFrom = type == .start ? 0 : timeMs
        let fullUntil = timeMs + Self.holdMs
        let hideAt = fullUntil + Self.fadeOutMs
        if nowMs < showFrom || nowMs > hideAt { return 0 }
        if nowMs < fullFrom { return Double(nowMs - showFrom) / Double(Self.fadeInMs) }
        if nowMs <= fullUntil { return 1 }
        return 1 - Double(nowMs - fullUntil) / Double(Self.fadeOutMs)
    }

    // MARK: JSON (same format as the Android app: id, type, x, y, t, text)

    private struct Stored: Codable {
        var id: Int?
        var type: String
        var x: Double
        var y: Double
        var t: Int?
        var text: String?
        var grip: String?
    }

    static func toJSON(_ list: [BetaMarker]) -> String? {
        guard !list.isEmpty else { return nil }
        let stored = list.map {
            Stored(id: $0.id, type: $0.type.rawValue, x: $0.point.x, y: $0.point.y, t: $0.timeMs, text: $0.text, grip: $0.gripType?.rawValue)
        }
        guard let data = try? JSONEncoder().encode(stored) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func fromJSON(_ json: String?) -> [BetaMarker] {
        guard let json, !json.isEmpty, let data = json.data(using: .utf8),
              let stored = try? JSONDecoder().decode([Stored].self, from: data) else { return [] }
        return stored.enumerated().compactMap { index, s in
            guard let type = BetaMarkerType(rawValue: s.type) else { return nil }
            let grip = s.grip.flatMap { GripType(rawValue: $0) }
            return BetaMarker(id: s.id ?? index, type: type, point: NormPoint(x: s.x, y: s.y), timeMs: s.t ?? 0, text: s.text, gripType: grip)
        }
    }
}
