import Foundation
import SwiftData

/// Tracks which climbing gyms the user's account has signed up for / joined.
@Model
final class GymMembership {
    var gymName: String
    var memberHandle: String
    var memberDisplayName: String
    var isHomeGym: Bool
    var role: String // "Member" | "Setter" | "Coach"
    var joinedAt: Date

    init(
        gymName: String,
        memberHandle: String,
        memberDisplayName: String,
        isHomeGym: Bool = false,
        role: String = "Member",
        joinedAt: Date = .now
    ) {
        self.gymName = gymName
        self.memberHandle = memberHandle
        self.memberDisplayName = memberDisplayName
        self.isHomeGym = isHomeGym
        self.role = role
        self.joinedAt = joinedAt
    }
}

/// Per-gym blackboard post (reset schedule, setter notes, gym news, comp updates).
@Model
final class GymBlackboardPost {
    var gymName: String
    var authorName: String
    var authorHandle: String
    var category: String // "Reset" | "Announcement" | "Setter Note" | "Comp" | "Hours"
    var title: String
    var body: String
    var isPinned: Bool
    var createdAt: Date

    init(
        gymName: String,
        authorName: String,
        authorHandle: String,
        category: String = "Announcement",
        title: String,
        body: String,
        isPinned: Bool = false,
        createdAt: Date = .now
    ) {
        self.gymName = gymName
        self.authorName = authorName
        self.authorHandle = authorHandle
        self.category = category
        self.title = title
        self.body = body
        self.isPinned = isPinned
        self.createdAt = createdAt
    }
}

enum CompProblemOutcome: String, CaseIterable, Codable, Identifiable, Sendable {
    case none = "Not tried"
    case zone = "Zone"
    case top = "Top"
    case flash = "Flash"

    var id: String { rawValue }

    var next: CompProblemOutcome {
        switch self {
        case .none: .zone
        case .zone: .top
        case .top: .flash
        case .flash: .none
        }
    }
}

struct CompProblem: Identifiable, Codable, Equatable, Sendable {
    var id: String = UUID().uuidString
    var code: String        // e.g. "B1", "B2"
    var name: String
    var grade: String
    var zonePoints: Int
    var topPoints: Int
    var flashBonus: Int
    var outcome: CompProblemOutcome = .none

    var earnedPoints: Int {
        switch outcome {
        case .none: 0
        case .zone: zonePoints
        case .top: topPoints
        case .flash: topPoints + flashBonus
        }
    }
}

/// Per-gym climbing competition / boulder league with registration & live scorecard.
@Model
final class GymCompetition {
    var gymName: String
    var title: String
    var subtitle: String
    var format: String // "Redpoint Scramble" | "Flash Fest" | "Monthly League"
    var startDate: Date
    var endDate: Date
    var rules: String
    var isJoined: Bool
    var problemsJSON: String
    var createdAt: Date

    init(
        gymName: String,
        title: String,
        subtitle: String,
        format: String,
        startDate: Date,
        endDate: Date,
        rules: String,
        isJoined: Bool = false,
        problems: [CompProblem] = [],
        createdAt: Date = .now
    ) {
        self.gymName = gymName
        self.title = title
        self.subtitle = subtitle
        self.format = format
        self.startDate = startDate
        self.endDate = endDate
        self.rules = rules
        self.isJoined = isJoined
        self.problemsJSON = GymCompetition.encode(problems)
        self.createdAt = createdAt
    }

    var problems: [CompProblem] {
        get { GymCompetition.decode(problemsJSON) }
        set { problemsJSON = GymCompetition.encode(newValue) }
    }

    var userScore: Int {
        problems.reduce(0) { $0 + $1.earnedPoints }
    }

    var statusLabel: String {
        let now = Date()
        if now < startDate { return "Upcoming" }
        if now > endDate { return "Completed" }
        return "Live Now"
    }

    var isLive: Bool {
        let now = Date()
        return now >= startDate && now <= endDate
    }

    static func encode(_ list: [CompProblem]) -> String {
        guard let data = try? JSONEncoder().encode(list),
              let str = String(data: data, encoding: .utf8) else { return "[]" }
        return str
    }

    static func decode(_ json: String) -> [CompProblem] {
        guard let data = json.data(using: .utf8),
              let list = try? JSONDecoder().decode([CompProblem].self, from: data) else { return [] }
        return list
    }
}

/// Reference contact details for built-in gyms so Contact Gym cards always have rich, actionable info.
struct GymContactInfo: Sendable {
    let phone: String
    let email: String
    let website: String
    let instagram: String
}

enum GymContactDirectory {
    static let byName: [String: GymContactInfo] = [
        "The Rock Oasis": .init(phone: "(416) 703-3434", email: "info@rockoasis.com", website: "https://rockoasis.com", instagram: "@therockoasis"),
        "Basecamp Bloor West": .init(phone: "(416) 533-9255", email: "bloor@basecampclimbing.ca", website: "https://basecampclimbing.ca", instagram: "@basecampclimbing"),
        "Basecamp Queen West": .init(phone: "(416) 901-9255", email: "queen@basecampclimbing.ca", website: "https://basecampclimbing.ca", instagram: "@basecampclimbing"),
        "Joe Rockhead's": .init(phone: "(416) 538-7670", email: "hello@joerockheads.com", website: "https://joerockheads.com", instagram: "@joerockheads"),
        "Boulderz Junction": .init(phone: "(416) 516-6666", email: "junction@boulderzclimbing.com", website: "https://boulderzclimbing.com", instagram: "@boulderzclimbing"),
        "Boulderz Etobicoke": .init(phone: "(416) 255-6676", email: "etobicoke@boulderzclimbing.com", website: "https://boulderzclimbing.com", instagram: "@boulderzclimbing"),
        "Rock On Climbing": .init(phone: "(416) 551-7625", email: "info@rockonclimbing.ca", website: "https://rockonclimbing.ca", instagram: "@rockonclimbing"),
        "Ethos Climbing": .init(phone: "(647) 352-8467", email: "hello@ethosclimbing.com", website: "https://ethosclimbing.com", instagram: "@ethosclimbing"),
        "Toronto Climbing Academy": .init(phone: "(416) 406-5900", email: "info@climbingacademy.com", website: "https://climbingacademy.com", instagram: "@torontoclimbingacademy"),
        "Hogtown Boulders": .init(phone: "(416) 444-2685", email: "hello@hogtownboulders.com", website: "https://hogtownboulders.com", instagram: "@hogtownboulders"),
        "True North Climbing": .init(phone: "(416) 398-7625", email: "info@truenorthclimbing.com", website: "https://truenorthclimbing.com", instagram: "@truenorthclimbing"),
        "Boulder Parc": .init(phone: "(416) 284-7272", email: "hello@boulderparc.com", website: "https://boulderparc.com", instagram: "@boulderparc"),
    ]

    static func info(for gym: Gym) -> GymContactInfo {
        let fallback = byName[gym.name]
        return GymContactInfo(
            phone: gym.phone.isEmpty ? (fallback?.phone ?? "") : gym.phone,
            email: gym.email.isEmpty ? (fallback?.email ?? "") : gym.email,
            website: gym.website.isEmpty ? (fallback?.website ?? "") : gym.website,
            instagram: gym.instagram.isEmpty ? (fallback?.instagram ?? "") : gym.instagram
        )
    }
}
