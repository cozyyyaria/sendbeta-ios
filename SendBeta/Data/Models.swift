import Foundation
import SwiftData

// SwiftData versions of the Android Room entities (Gym, Route, Attempt) plus V2 additions
// (TrainingLog, ClimberProfile, shared-hold beta sequence, and quick-tick outcome metadata).
// Files (videos, route photos, hold close-ups) are stored by file name only, because the app's
// container path on iOS changes between installs and updates.

typealias Gym = SendBetaSchemaV3.Gym
typealias Route = SendBetaSchemaV3.Route
typealias Attempt = SendBetaSchemaV3.Attempt

// MARK: - Frozen V1 Schema

enum SendBetaSchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] { [Gym.self, Route.self, Attempt.self] }

    @Model
    final class Gym {
        var sortOrder: Int
        var name: String
        var chipLabel: String
        var area: String
        var address: String
        var lat: Double
        var lon: Double
        var types: String
        var dayPass: String
        var weekdayOpen: Double
        var weekdayClose: Double
        var weekendOpen: Double
        var weekendClose: Double
        var dayOverrides: String

        @Relationship(deleteRule: .nullify, inverse: \SendBetaSchemaV1.Route.gym)
        var routes: [SendBetaSchemaV1.Route] = []

        init(sortOrder: Int, name: String, chipLabel: String, area: String, address: String,
             lat: Double, lon: Double, types: String, dayPass: String,
             weekdayOpen: Double, weekdayClose: Double, weekendOpen: Double, weekendClose: Double,
             dayOverrides: String = "") {
            self.sortOrder = sortOrder
            self.name = name
            self.chipLabel = chipLabel
            self.area = area
            self.address = address
            self.lat = lat
            self.lon = lon
            self.types = types
            self.dayPass = dayPass
            self.weekdayOpen = weekdayOpen
            self.weekdayClose = weekdayClose
            self.weekendOpen = weekendOpen
            self.weekendClose = weekendClose
            self.dayOverrides = dayOverrides
        }
    }

    @Model
    final class Route {
        var name: String
        var gym: SendBetaSchemaV1.Gym?
        var grade: String
        var tags: String
        var rating: Int
        var notes: String
        var createdAt: Date
        var photoFileName: String?
        var photoMarks: String?

        @Relationship(deleteRule: .cascade, inverse: \SendBetaSchemaV1.Attempt.route)
        var attempts: [SendBetaSchemaV1.Attempt] = []

        init(name: String, gym: SendBetaSchemaV1.Gym?, grade: String, tags: String, rating: Int, notes: String,
             createdAt: Date = .now) {
            self.name = name
            self.gym = gym
            self.grade = grade
            self.tags = tags
            self.rating = rating
            self.notes = notes
            self.createdAt = createdAt
        }
    }

    @Model
    final class Attempt {
        var route: SendBetaSchemaV1.Route?
        var sent: Bool
        var note: String
        var durationMs: Int
        var videoFileName: String?
        var source: String
        var createdAt: Date
        var annotations: String?
        var highPoint: Double?
        var fallTimeMs: Int?
        var hipPath: String?
        var moveLinks: String?

        init(sent: Bool, note: String, durationMs: Int, videoFileName: String?, source: String,
             createdAt: Date = .now, annotations: String? = nil) {
            self.sent = sent
            self.note = note
            self.durationMs = durationMs
            self.videoFileName = videoFileName
            self.source = source
            self.createdAt = createdAt
            self.annotations = annotations
        }
    }
}

// MARK: - Current V2 Schema

enum SendBetaSchemaV2: VersionedSchema {
    static let versionIdentifier = Schema.Version(2, 0, 0)
    static var models: [any PersistentModel.Type] {
        [Gym.self, Route.self, Attempt.self, TrainingLog.self, ClimberProfile.self]
    }

    /// A climbing gym (Toronto reference gyms seeded on first launch + user-added gyms anywhere).
    /// Hours use a 24h clock as decimals (7.5 = 7:30 AM, 23.0 = 11 PM).
    @Model
    final class Gym {
        var sortOrder: Int
        var name: String
        var chipLabel: String
        var area: String
        var address: String
        var lat: Double
        var lon: Double
        var types: String
        var dayPass: String
        var weekdayOpen: Double
        var weekdayClose: Double
        var weekendOpen: Double
        var weekendClose: Double
        /// Days with different hours, e.g. "3:7.0-23.0;5:7.0-23.0" (weekday numbers: 1 = Sunday … 7 = Saturday).
        var dayOverrides: String

        /// Routes set at this gym. Removing a gym keeps its routes (they show "Other gym").
        @Relationship(deleteRule: .nullify, inverse: \SendBetaSchemaV2.Route.gym)
        var routes: [SendBetaSchemaV2.Route] = []

        init(sortOrder: Int, name: String, chipLabel: String, area: String, address: String,
             lat: Double, lon: Double, types: String, dayPass: String,
             weekdayOpen: Double, weekdayClose: Double, weekendOpen: Double, weekendClose: Double,
             dayOverrides: String = "") {
            self.sortOrder = sortOrder
            self.name = name
            self.chipLabel = chipLabel
            self.area = area
            self.address = address
            self.lat = lat
            self.lon = lon
            self.types = types
            self.dayPass = dayPass
            self.weekdayOpen = weekdayOpen
            self.weekdayClose = weekdayClose
            self.weekendOpen = weekendOpen
            self.weekendClose = weekendClose
            self.dayOverrides = dayOverrides
        }

        /// Label used on routes, e.g. "Joe Rockhead's · Liberty Village".
        var label: String { "\(name) · \(area)" }

        /// Opening hours (open, close) for a Calendar weekday (1 = Sunday … 7 = Saturday).
        func hours(weekday: Int) -> (open: Double, close: Double) {
            Gym.hours(weekday: weekday, overrides: dayOverrides,
                      weekdayHours: (weekdayOpen, weekdayClose), weekendHours: (weekendOpen, weekendClose))
        }

        /// Pure version of [hours] (unit tested): an override for the day wins, then weekend vs weekday.
        static func hours(weekday: Int, overrides: String,
                          weekdayHours: (Double, Double), weekendHours: (Double, Double)) -> (open: Double, close: Double) {
            for entry in overrides.split(separator: ";") where !entry.isEmpty {
                let parts = entry.split(separator: ":")
                guard parts.count == 2, Int(parts[0].trimmingCharacters(in: .whitespaces)) == weekday else { continue }
                let range = parts[1].split(separator: "-").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                if range.count == 2 { return (range[0], range[1]) }
            }
            let hours = (weekday == 1 || weekday == 7) ? weekendHours : weekdayHours
            return (hours.0, hours.1)
        }
    }

    /// A boulder problem / route the user is projecting.
    @Model
    final class Route {
        var name: String
        /// The gym this route is at (a real link, not its display name, so renaming a gym is safe).
        var gym: SendBetaSchemaV2.Gym?
        var grade: String          // "V0" … "V10", or a gym circuit colour such as "Yellow" (see Grades)
        var tags: String           // comma separated, e.g. "Overhang,Dynamic"
        var rating: Int            // 1–5 stars
        var notes: String
        var createdAt: Date
        /// Reference photo of the wall (a copy in app storage) and the beta marked on it, as JSON.
        var photoFileName: String?
        var photoMarks: String?
        /// Shared-hold beta sequence payload (holds + ordered steps with limb, grip, note, and close-up crops).
        var betaSequenceJSON: String?

        /// Deleting a route deletes its attempts.
        @Relationship(deleteRule: .cascade, inverse: \SendBetaSchemaV2.Attempt.route)
        var attempts: [SendBetaSchemaV2.Attempt] = []

        init(name: String, gym: SendBetaSchemaV2.Gym?, grade: String, tags: String, rating: Int, notes: String,
             createdAt: Date = .now, betaSequenceJSON: String? = nil) {
            self.name = name
            self.gym = gym
            self.grade = grade
            self.tags = tags
            self.rating = rating
            self.notes = notes
            self.createdAt = createdAt
            self.betaSequenceJSON = betaSequenceJSON
        }

        /// e.g. "Joe Rockhead's · Liberty Village".
        var gymLabel: String { gym?.label ?? "Other gym" }

        /// Colour bucket, always derived from the grade so it can't drift out of sync.
        var color: String { Route.colorForGrade(grade) }

        var tagList: [String] {
            tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }

        var gradeNumber: Int { Route.gradeNumber(grade) }

        /// Sent at least once = no longer a project.
        var isSent: Bool { attempts.contains { $0.sent } }

        /// Newest first.
        var sortedAttempts: [SendBetaSchemaV2.Attempt] { attempts.sorted { $0.createdAt > $1.createdAt } }

        /// Approximate V number (circuit colours map to their middle V grade, see Grades).
        static func gradeNumber(_ grade: String) -> Int { Grades.bucket(grade) }

        /// Colour bucket for a grade so the list is easy to scan.
        static func colorForGrade(_ grade: String) -> String {
            switch gradeNumber(grade) {
            case 0...3: return "violet"
            case 4: return "lime"
            case 5: return "coral"
            default: return "blue"
            }
        }
    }

    /// One recorded/imported/logged attempt on a route.
    @Model
    final class Attempt {
        var route: SendBetaSchemaV2.Route?
        var sent: Bool
        var note: String
        var durationMs: Int
        /// Copy of the video inside the app's Documents/videos folder (nil for video-free quick ticks).
        var videoFileName: String?
        var source: String         // "Imported video" | "Recorded attempt" | "Logged" | "Quick Tick"
        var createdAt: Date
        /// Markers placed on the video (type, position, time, note), stored as JSON text.
        var annotations: String?
        /// From the pose analysis: highest hand position as a share of the frame height (0…1),
        /// and when the climber came off (nil = no fall found). nil highPoint = not analysed yet.
        var highPoint: Double?
        var fallTimeMs: Int?
        /// Hip path over time as compact JSON (see HipTrack), used to compare attempts.
        var hipPath: String?
        /// Route-photo move → moment in this video (see MoveLinks).
        var moveLinks: String?
        /// Optional step number where the climber fell (for quick ticks / project tracking).
        var fellAtMove: Int?
        /// Whether this attempt was logged as a Flash.
        var isFlash: Bool = false
        /// Normalized outcome label: "flash" | "send" | "attempt" (nil for V1 attempts).
        var outcome: String?

        init(sent: Bool, note: String, durationMs: Int, videoFileName: String?, source: String,
             createdAt: Date = .now, annotations: String? = nil,
             fellAtMove: Int? = nil, isFlash: Bool = false, outcome: String? = nil) {
            self.sent = sent
            self.note = note
            self.durationMs = durationMs
            self.videoFileName = videoFileName
            self.source = source
            self.createdAt = createdAt
            self.annotations = annotations
            self.fellAtMove = fellAtMove
            self.isFlash = isFlash
            self.outcome = outcome ?? (isFlash ? "flash" : (sent ? "send" : "attempt"))
        }
    }
}

// MARK: - Current V3 Schema (Per-Gym Home, Memberships, Blackboard, Competitions & Custom Climbs)

enum SendBetaSchemaV3: VersionedSchema {
    static let versionIdentifier = Schema.Version(3, 0, 0)
    static var models: [any PersistentModel.Type] {
        [
            Gym.self,
            Route.self,
            Attempt.self,
            TrainingLog.self,
            ClimberProfile.self,
            GymMembership.self,
            GymBlackboardPost.self,
            GymCompetition.self,
        ]
    }

    @Model
    final class Gym {
        var sortOrder: Int
        var name: String
        var chipLabel: String
        var area: String
        var address: String
        var lat: Double
        var lon: Double
        var types: String
        var dayPass: String
        var weekdayOpen: Double
        var weekdayClose: Double
        var weekendOpen: Double
        var weekendClose: Double
        var dayOverrides: String
        var phone: String = ""
        var website: String = ""
        var email: String = ""
        var instagram: String = ""

        @Relationship(deleteRule: .nullify, inverse: \SendBetaSchemaV3.Route.gym)
        var routes: [SendBetaSchemaV3.Route] = []

        init(sortOrder: Int, name: String, chipLabel: String, area: String, address: String,
             lat: Double, lon: Double, types: String, dayPass: String,
             weekdayOpen: Double, weekdayClose: Double, weekendOpen: Double, weekendClose: Double,
             dayOverrides: String = "", phone: String = "", website: String = "", email: String = "", instagram: String = "") {
            self.sortOrder = sortOrder
            self.name = name
            self.chipLabel = chipLabel
            self.area = area
            self.address = address
            self.lat = lat
            self.lon = lon
            self.types = types
            self.dayPass = dayPass
            self.weekdayOpen = weekdayOpen
            self.weekdayClose = weekdayClose
            self.weekendOpen = weekendOpen
            self.weekendClose = weekendClose
            self.dayOverrides = dayOverrides
            self.phone = phone
            self.website = website
            self.email = email
            self.instagram = instagram
        }

        var label: String { "\(name) · \(area)" }

        func hours(weekday: Int) -> (open: Double, close: Double) {
            Gym.hours(weekday: weekday, overrides: dayOverrides,
                      weekdayHours: (weekdayOpen, weekdayClose), weekendHours: (weekendOpen, weekendClose))
        }

        static func hours(weekday: Int, overrides: String,
                          weekdayHours: (Double, Double), weekendHours: (Double, Double)) -> (open: Double, close: Double) {
            for entry in overrides.split(separator: ";") where !entry.isEmpty {
                let parts = entry.split(separator: ":")
                guard parts.count == 2, Int(parts[0].trimmingCharacters(in: .whitespaces)) == weekday else { continue }
                let range = parts[1].split(separator: "-").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                if range.count == 2 { return (range[0], range[1]) }
            }
            let hours = (weekday == 1 || weekday == 7) ? weekendHours : weekdayHours
            return (hours.0, hours.1)
        }
    }

    @Model
    final class Route {
        var name: String
        var gym: SendBetaSchemaV3.Gym?
        var grade: String
        var tags: String
        var rating: Int
        var notes: String
        var createdAt: Date
        var photoFileName: String?
        var photoMarks: String?
        var betaSequenceJSON: String?
        var isCustomGymClimb: Bool = false
        var setterHandle: String = ""
        var setterName: String = ""

        @Relationship(deleteRule: .cascade, inverse: \SendBetaSchemaV3.Attempt.route)
        var attempts: [SendBetaSchemaV3.Attempt] = []

        init(name: String, gym: SendBetaSchemaV3.Gym?, grade: String, tags: String, rating: Int, notes: String,
             createdAt: Date = .now, betaSequenceJSON: String? = nil,
             isCustomGymClimb: Bool = false, setterHandle: String = "", setterName: String = "") {
            self.name = name
            self.gym = gym
            self.grade = grade
            self.tags = tags
            self.rating = rating
            self.notes = notes
            self.createdAt = createdAt
            self.betaSequenceJSON = betaSequenceJSON
            self.isCustomGymClimb = isCustomGymClimb
            self.setterHandle = setterHandle
            self.setterName = setterName
        }

        var gymLabel: String { gym?.label ?? "Other gym" }
        var color: String { Route.colorForGrade(grade) }
        var tagList: [String] {
            tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        var gradeNumber: Int { Route.gradeNumber(grade) }
        var isSent: Bool { attempts.contains { $0.sent } }
        var sortedAttempts: [SendBetaSchemaV3.Attempt] { attempts.sorted { $0.createdAt > $1.createdAt } }
        static func gradeNumber(_ grade: String) -> Int { Grades.bucket(grade) }
        static func colorForGrade(_ grade: String) -> String {
            switch gradeNumber(grade) {
            case 0...3: return "violet"
            case 4: return "lime"
            case 5: return "coral"
            default: return "blue"
            }
        }
    }

    @Model
    final class Attempt {
        var route: SendBetaSchemaV3.Route?
        var sent: Bool
        var note: String
        var durationMs: Int
        var videoFileName: String?
        var source: String
        var createdAt: Date
        var annotations: String?
        var highPoint: Double?
        var fallTimeMs: Int?
        var hipPath: String?
        var moveLinks: String?
        var fellAtMove: Int?
        var isFlash: Bool = false
        var outcome: String?

        init(sent: Bool, note: String, durationMs: Int, videoFileName: String?, source: String,
             createdAt: Date = .now, annotations: String? = nil,
             fellAtMove: Int? = nil, isFlash: Bool = false, outcome: String? = nil) {
            self.sent = sent
            self.note = note
            self.durationMs = durationMs
            self.videoFileName = videoFileName
            self.source = source
            self.createdAt = createdAt
            self.annotations = annotations
            self.fellAtMove = fellAtMove
            self.isFlash = isFlash
            self.outcome = outcome ?? (isFlash ? "flash" : (sent ? "send" : "attempt"))
        }
    }
}

// MARK: - Frozen V4 Schema

enum SendBetaSchemaV4: VersionedSchema {
    static let versionIdentifier = Schema.Version(4, 0, 0)
    static var models: [any PersistentModel.Type] {
        [
            SendBetaSchemaV3.Gym.self,
            SendBetaSchemaV3.Route.self,
            SendBetaSchemaV3.Attempt.self,
            TrainingLog.self,
            ClimberProfile.self,
            GymMembership.self,
            GymBlackboardPost.self,
            GymCompetition.self,
            TeamAthlete.self,
            TrainingAssignment.self,
            MockCompEvent.self,
            TeamCalendarEvent.self,
            TeamRegistrationRequest.self,
            TeamNewsItem.self,
        ]
    }
}

// MARK: - Current V5 Schema (Multi-Coach Staff & Coach Verification)

enum SendBetaSchemaV5: VersionedSchema {
    static let versionIdentifier = Schema.Version(5, 0, 0)
    static var models: [any PersistentModel.Type] {
        [
            SendBetaSchemaV3.Gym.self,
            SendBetaSchemaV3.Route.self,
            SendBetaSchemaV3.Attempt.self,
            TrainingLog.self,
            ClimberProfile.self,
            GymMembership.self,
            GymBlackboardPost.self,
            GymCompetition.self,
            TeamAthlete.self,
            TrainingAssignment.self,
            MockCompEvent.self,
            TeamCalendarEvent.self,
            TeamRegistrationRequest.self,
            TeamNewsItem.self,
            TeamCoachMember.self,
        ]
    }
}

// MARK: - Migration Plan

enum SendBetaMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [SendBetaSchemaV1.self, SendBetaSchemaV2.self, SendBetaSchemaV3.self, SendBetaSchemaV4.self, SendBetaSchemaV5.self]
    }
    static var stages: [MigrationStage] {
        [
            .lightweight(fromVersion: SendBetaSchemaV1.self, toVersion: SendBetaSchemaV2.self),
            .lightweight(fromVersion: SendBetaSchemaV2.self, toVersion: SendBetaSchemaV3.self),
            .lightweight(fromVersion: SendBetaSchemaV3.self, toVersion: SendBetaSchemaV4.self),
            .lightweight(fromVersion: SendBetaSchemaV4.self, toVersion: SendBetaSchemaV5.self),
        ]
    }
}

enum SendBetaStore {
    static var schema: Schema { Schema(versionedSchema: SendBetaSchemaV5.self) }

    /// The app's container. Throws (it never deletes) if the store can't be opened or migrated.
    static func makeContainer(inMemory: Bool = false) throws -> ModelContainer {
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory)
        return try ModelContainer(for: schema, migrationPlan: SendBetaMigrationPlan.self, configurations: config)
    }
}
