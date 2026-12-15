import Foundation
import SwiftData

/// Hangboard finger strength session or structured climbing workout.
@Model
final class TrainingLog {
    var category: String // "hangboard" | "workout"
    var title: String
    var protocolName: String // e.g. "7s hang / 3s rest × 6 reps"
    var edgeDepthMm: Int?
    var gripType: String? // "Half-Crimp", "Open-Hand 3F", etc.
    var addedWeightLbs: Double? // +added / -assisted
    var setsCompleted: Int
    var totalHangSeconds: Int?
    var rpe: Int // 1...10
    var pumpRating: Int? // 1...10
    var notes: String
    var createdAt: Date

    init(
        category: String,
        title: String,
        protocolName: String,
        edgeDepthMm: Int? = nil,
        gripType: String? = nil,
        addedWeightLbs: Double? = nil,
        setsCompleted: Int,
        totalHangSeconds: Int? = nil,
        rpe: Int,
        pumpRating: Int? = nil,
        notes: String = "",
        createdAt: Date = .now
    ) {
        self.category = category
        self.title = title
        self.protocolName = protocolName
        self.edgeDepthMm = edgeDepthMm
        self.gripType = gripType
        self.addedWeightLbs = addedWeightLbs
        self.setsCompleted = setsCompleted
        self.totalHangSeconds = totalHangSeconds
        self.rpe = rpe
        self.pumpRating = pumpRating
        self.notes = notes
        self.createdAt = createdAt
    }
}

/// Climber profile storing home city, home gym, and friend handles.
@Model
final class ClimberProfile {
    var displayName: String
    var handle: String
    var homeCity: String
    var homeGymName: String
    var homeLat: Double
    var homeLon: Double
    var friendHandlesCSV: String
    var updatedAt: Date

    init(
        displayName: String = "Climber",
        handle: String = "climber",
        homeCity: String = "Toronto, ON",
        homeGymName: String = "Basecamp Climbing",
        homeLat: Double = 43.6478,
        homeLon: Double = -79.4036,
        friendHandlesCSV: String = "",
        updatedAt: Date = .now
    ) {
        self.displayName = displayName
        self.handle = handle
        self.homeCity = homeCity
        self.homeGymName = homeGymName
        self.homeLat = homeLat
        self.homeLon = homeLon
        self.friendHandlesCSV = friendHandlesCSV
        self.updatedAt = updatedAt
    }

    var friendHandles: [String] {
        friendHandlesCSV
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
