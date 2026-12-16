import Foundation
import SwiftData

// MARK: - Supporting Codable Value Types

struct CoachNote: Identifiable, Codable, Hashable, Sendable {
    var id: String = UUID().uuidString
    var authorCoach: String
    var text: String
    var createdAt: Date = .now
}

enum DuesPaymentMethod: String, CaseIterable, Codable, Identifiable, Sendable {
    case applePay = "Apple Pay"
    case card = "Credit / Debit Card"
    case googlePay = "Google Pay"
    case bankEFT = "Local Bank / Interac"
    var id: String { rawValue }
}

struct DuesReceipt: Identifiable, Codable, Hashable, Sendable {
    var id: String = UUID().uuidString
    var receiptNumber: String
    var amountCents: Int
    var method: DuesPaymentMethod
    var paidBy: String
    var paidAt: Date = .now
    var note: String
}

enum AssignmentGoal: String, CaseIterable, Codable, Identifiable, Sendable {
    case send = "Send"
    case flash = "Flash"
    var id: String { rawValue }
}

enum AssignmentOutcome: String, Codable, Hashable, Sendable {
    case pending = "pending"
    case sent = "sent"
    case flashed = "flashed"

    func satisfies(_ goal: AssignmentGoal) -> Bool {
        switch goal {
        case .send: return self == .sent || self == .flashed
        case .flash: return self == .flashed
        }
    }
}

struct AssignmentClimbItem: Identifiable, Codable, Hashable, Sendable {
    var id: String = UUID().uuidString
    var routeName: String
    var grade: String
    var goal: AssignmentGoal
    /// Maps athlete handle (lowercased) -> AssignmentOutcome rawValue
    var progressByAthlete: [String: AssignmentOutcome] = [:]

    func outcome(for handle: String) -> AssignmentOutcome {
        progressByAthlete[handle.lowercased()] ?? .pending
    }

    func isComplete(for handle: String) -> Bool {
        outcome(for: handle).satisfies(goal)
    }
}

struct MockCompBoulder: Identifiable, Codable, Hashable, Sendable {
    var id: String = UUID().uuidString
    var code: String // "M1", "M2"...
    var routeName: String
    var grade: String
    var zonePoints: Int = 10
    var topPoints: Int = 25
    var flashBonus: Int = 5
}

struct MockCompBoulderScore: Codable, Hashable, Sendable {
    var zone: Bool = false
    var top: Bool = false
    var attempts: Int = 0

    var isFlash: Bool { top && attempts == 1 }

    func points(for boulder: MockCompBoulder) -> Int {
        if top {
            let bonus = attempts == 1 ? boulder.flashBonus : 0
            // Small attempt deduction for realistic comp tie-breaking
            let penalty = max(0, attempts - 1)
            return max(boulder.zonePoints, boulder.topPoints + bonus - penalty)
        }
        return zone ? boulder.zonePoints : 0
    }
}

struct MockCompAthleteScore: Identifiable, Codable, Hashable, Sendable {
    var id: String { athleteHandle }
    var athleteName: String
    var athleteHandle: String
    var ageGroup: String
    /// Maps MockCompBoulder.id -> MockCompBoulderScore
    var boulderScores: [String: MockCompBoulderScore] = [:]

    func totalPoints(boulders: [MockCompBoulder]) -> Int {
        boulders.reduce(0) { sum, b in
            sum + (boulderScores[b.id]?.points(for: b) ?? 0)
        }
    }

    func topsCount(boulders: [MockCompBoulder]) -> Int {
        boulders.filter { boulderScores[$0.id]?.top == true }.count
    }

    func zonesCount(boulders: [MockCompBoulder]) -> Int {
        boulders.filter {
            let s = boulderScores[$0.id]
            return (s?.zone == true) || (s?.top == true)
        }.count
    }

    func flashesCount(boulders: [MockCompBoulder]) -> Int {
        boulders.filter { boulderScores[$0.id]?.isFlash == true }.count
    }
}

enum RSVPResponse: String, CaseIterable, Codable, Identifiable, Sendable {
    case going = "Going"
    case maybe = "Maybe"
    case cantMakeIt = "Can't Make It"
    var id: String { rawValue }
}

struct EventRSVP: Identifiable, Codable, Hashable, Sendable {
    var id: String { athleteHandle }
    var athleteName: String
    var athleteHandle: String
    var response: RSVPResponse
    var reason: String
    var updatedAt: Date = .now
}

enum AttendanceStatus: String, CaseIterable, Codable, Identifiable, Sendable {
    case unmarked = "Unmarked"
    case present = "Present"
    case late = "Late"
    case absent = "Absent"

    var id: String { rawValue }

    var next: AttendanceStatus {
        switch self {
        case .unmarked: .present
        case .present: .late
        case .late: .absent
        case .absent: .unmarked
        }
    }
}

// MARK: - SwiftData V4 Models

@Model
final class TeamAthlete {
    var gymName: String
    var fullName: String
    var handle: String
    var ageGroup: String // "U13" | "U15" | "U17" | "U19"
    var parentName: String
    var parentEmail: String
    var parentPhone: String
    var isLinkedChild: Bool
    var emergencyContactName: String
    var emergencyContactPhone: String
    var medicalNotes: String
    var waiverSigned: Bool
    var waiverSignedBy: String
    var waiverSignedAt: Date?
    var coachNotesJSON: String
    var duesAmountCents: Int
    var siblingDiscountPercent: Int
    var paymentPlanEnabled: Bool
    var installmentsPaid: Int
    var installmentsTotal: Int
    var duesStatus: String // "Paid" | "Pending" | "Overdue" | "Plan"
    var duesDueDate: Date
    var autoRemindersEnabled: Bool
    var lastDuesReminderAt: Date?
    var receiptsJSON: String
    var joinedAt: Date

    init(
        gymName: String,
        fullName: String,
        handle: String,
        ageGroup: String,
        parentName: String,
        parentEmail: String,
        parentPhone: String,
        isLinkedChild: Bool = false,
        emergencyContactName: String,
        emergencyContactPhone: String,
        medicalNotes: String = "None reported",
        waiverSigned: Bool = true,
        waiverSignedBy: String = "",
        waiverSignedAt: Date? = .now,
        coachNotes: [CoachNote] = [],
        duesAmountCents: Int = 24000,
        siblingDiscountPercent: Int = 0,
        paymentPlanEnabled: Bool = false,
        installmentsPaid: Int = 0,
        installmentsTotal: Int = 3,
        duesStatus: String = "Pending",
        duesDueDate: Date = Date().addingTimeInterval(7 * 86_400),
        autoRemindersEnabled: Bool = true,
        receipts: [DuesReceipt] = [],
        joinedAt: Date = .now
    ) {
        self.gymName = gymName
        self.fullName = fullName
        self.handle = handle
        self.ageGroup = ageGroup
        self.parentName = parentName
        self.parentEmail = parentEmail
        self.parentPhone = parentPhone
        self.isLinkedChild = isLinkedChild
        self.emergencyContactName = emergencyContactName
        self.emergencyContactPhone = emergencyContactPhone
        self.medicalNotes = medicalNotes
        self.waiverSigned = waiverSigned
        self.waiverSignedBy = waiverSignedBy.isEmpty ? parentName : waiverSignedBy
        self.waiverSignedAt = waiverSignedAt
        self.coachNotesJSON = TeamAthlete.encode(coachNotes)
        self.duesAmountCents = duesAmountCents
        self.siblingDiscountPercent = siblingDiscountPercent
        self.paymentPlanEnabled = paymentPlanEnabled
        self.installmentsPaid = installmentsPaid
        self.installmentsTotal = installmentsTotal
        self.duesStatus = duesStatus
        self.duesDueDate = duesDueDate
        self.autoRemindersEnabled = autoRemindersEnabled
        self.receiptsJSON = TeamAthlete.encode(receipts)
        self.joinedAt = joinedAt
    }

    var initials: String {
        let parts = fullName.split(separator: " ")
        if parts.count >= 2 { return "\(parts[0].prefix(1))\(parts[1].prefix(1))".uppercased() }
        return String(fullName.prefix(2)).uppercased()
    }

    var coachNotes: [CoachNote] {
        get { TeamAthlete.decode(coachNotesJSON) }
        set { coachNotesJSON = TeamAthlete.encode(newValue) }
    }

    var receipts: [DuesReceipt] {
        get { TeamAthlete.decode(receiptsJSON) }
        set { receiptsJSON = TeamAthlete.encode(newValue) }
    }

    var netDuesCents: Int {
        DuesCalculator.netAmountCents(baseCents: duesAmountCents, siblingDiscountPercent: siblingDiscountPercent)
    }

    var remainingDuesCents: Int {
        if duesStatus == "Paid" { return 0 }
        let paidTotal = receipts.reduce(0) { $0 + $1.amountCents }
        return max(0, netDuesCents - paidTotal)
    }

    static func encode<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let str = String(data: data, encoding: .utf8) else { return "[]" }
        return str
    }

    static func decode<T: Decodable>(_ json: String) -> [T] {
        guard let data = json.data(using: .utf8),
              let list = try? JSONDecoder().decode([T].self, from: data) else { return [] }
        return list
    }
}

@Model
final class TrainingAssignment {
    var gymName: String
    var title: String
    var targetScope: String // "Whole Team" | "Group" | "Athlete"
    var targetValue: String // "All" | "U15" | athlete handle
    var dueDate: Date
    var itemsJSON: String
    var createdBy: String
    var lastRemindedAt: Date?
    var createdAt: Date

    init(
        gymName: String,
        title: String,
        targetScope: String = "Whole Team",
        targetValue: String = "All",
        dueDate: Date = Date().addingTimeInterval(5 * 86_400),
        items: [AssignmentClimbItem] = [],
        createdBy: String = "Coach Maya",
        createdAt: Date = .now
    ) {
        self.gymName = gymName
        self.title = title
        self.targetScope = targetScope
        self.targetValue = targetValue
        self.dueDate = dueDate
        self.itemsJSON = TeamAthlete.encode(items)
        self.createdBy = createdBy
        self.createdAt = createdAt
    }

    var items: [AssignmentClimbItem] {
        get { TeamAthlete.decode(itemsJSON) }
        set { itemsJSON = TeamAthlete.encode(newValue) }
    }

    func applies(to athlete: TeamAthlete) -> Bool {
        switch targetScope {
        case "Whole Team":
            return true
        case "Group":
            return athlete.ageGroup.caseInsensitiveCompare(targetValue) == .orderedSame
        case "Athlete":
            return athlete.handle.caseInsensitiveCompare(targetValue) == .orderedSame
                || athlete.fullName.caseInsensitiveCompare(targetValue) == .orderedSame
        default:
            return true
        }
    }
}

@Model
final class MockCompEvent {
    var gymName: String
    var title: String
    var seasonName: String
    var date: Date
    var status: String // "Live" | "Upcoming" | "Finished"
    var visibleToFamilies: Bool
    var ageGroupsCSV: String
    var bouldersJSON: String
    var scoresJSON: String
    var createdAt: Date

    init(
        gymName: String,
        title: String,
        seasonName: String = "Winter 2026 Season",
        date: Date = .now,
        status: String = "Live",
        visibleToFamilies: Bool = true,
        ageGroups: [String] = ["U15", "U17"],
        boulders: [MockCompBoulder] = [],
        scores: [MockCompAthleteScore] = [],
        createdAt: Date = .now
    ) {
        self.gymName = gymName
        self.title = title
        self.seasonName = seasonName
        self.date = date
        self.status = status
        self.visibleToFamilies = visibleToFamilies
        self.ageGroupsCSV = ageGroups.joined(separator: ",")
        self.bouldersJSON = TeamAthlete.encode(boulders)
        self.scoresJSON = TeamAthlete.encode(scores)
        self.createdAt = createdAt
    }

    var ageGroups: [String] {
        ageGroupsCSV.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    var boulders: [MockCompBoulder] {
        get { TeamAthlete.decode(bouldersJSON) }
        set { bouldersJSON = TeamAthlete.encode(newValue) }
    }

    var scores: [MockCompAthleteScore] {
        get { TeamAthlete.decode(scoresJSON) }
        set { scoresJSON = TeamAthlete.encode(newValue) }
    }
}

@Model
final class TeamCalendarEvent {
    var gymName: String
    var title: String
    var kind: String // "Practice" | "Mock Comp" | "Team Night" | "Away Comp"
    var startDate: Date
    var endDate: Date
    var location: String
    var notes: String
    var rsvpsJSON: String
    var attendanceJSON: String

    init(
        gymName: String,
        title: String,
        kind: String = "Practice",
        startDate: Date,
        endDate: Date,
        location: String,
        notes: String = "",
        rsvps: [EventRSVP] = [],
        attendance: [String: AttendanceStatus] = [:]
    ) {
        self.gymName = gymName
        self.title = title
        self.kind = kind
        self.startDate = startDate
        self.endDate = endDate
        self.location = location
        self.notes = notes
        self.rsvpsJSON = TeamAthlete.encode(rsvps)
        self.attendanceJSON = TeamCalendarEvent.encodeMap(attendance)
    }

    var rsvps: [EventRSVP] {
        get { TeamAthlete.decode(rsvpsJSON) }
        set { rsvpsJSON = TeamAthlete.encode(newValue) }
    }

    var attendance: [String: AttendanceStatus] {
        get { TeamCalendarEvent.decodeMap(attendanceJSON) }
        set { attendanceJSON = TeamCalendarEvent.encodeMap(newValue) }
    }

    private static func encodeMap(_ map: [String: AttendanceStatus]) -> String {
        let raw = map.mapValues(\.rawValue)
        guard let data = try? JSONEncoder().encode(raw),
              let str = String(data: data, encoding: .utf8) else { return "{}" }
        return str
    }

    private static func decodeMap(_ json: String) -> [String: AttendanceStatus] {
        guard let data = json.data(using: .utf8),
              let raw = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        var out: [String: AttendanceStatus] = [:]
        for (k, v) in raw {
            if let s = AttendanceStatus(rawValue: v) { out[k] = s }
        }
        return out
    }
}

@Model
final class TeamRegistrationRequest {
    var gymName: String
    var athleteName: String
    var ageGroup: String
    var parentName: String
    var parentEmail: String
    var parentPhone: String
    var emergencyContact: String
    var medicalNotes: String
    var waiverSigned: Bool
    var waiverSignerName: String
    var waiverSignedAt: Date
    var status: String // "Pending" | "Approved" | "Declined"
    var submittedAt: Date

    init(
        gymName: String,
        athleteName: String,
        ageGroup: String,
        parentName: String,
        parentEmail: String,
        parentPhone: String,
        emergencyContact: String,
        medicalNotes: String = "None",
        waiverSigned: Bool = true,
        waiverSignerName: String,
        waiverSignedAt: Date = .now,
        status: String = "Pending",
        submittedAt: Date = .now
    ) {
        self.gymName = gymName
        self.athleteName = athleteName
        self.ageGroup = ageGroup
        self.parentName = parentName
        self.parentEmail = parentEmail
        self.parentPhone = parentPhone
        self.emergencyContact = emergencyContact
        self.medicalNotes = medicalNotes
        self.waiverSigned = waiverSigned
        self.waiverSignerName = waiverSignerName
        self.waiverSignedAt = waiverSignedAt
        self.status = status
        self.submittedAt = submittedAt
    }
}

@Model
final class TeamNewsItem {
    var gymName: String
    var title: String
    var body: String
    var authorName: String
    var attachmentTitle: String
    var attachmentKind: String // "" | "Comp Rules PDF" | "Trip Form" | "Beta Video"
    var readByHandlesCSV: String
    var lastRemindedAt: Date?
    var createdAt: Date

    init(
        gymName: String,
        title: String,
        body: String,
        authorName: String,
        attachmentTitle: String = "",
        attachmentKind: String = "",
        readByHandles: [String] = [],
        createdAt: Date = .now
    ) {
        self.gymName = gymName
        self.title = title
        self.body = body
        self.authorName = authorName
        self.attachmentTitle = attachmentTitle
        self.attachmentKind = attachmentKind
        self.readByHandlesCSV = readByHandles.joined(separator: ",")
        self.createdAt = createdAt
    }

    var readByHandles: Set<String> {
        get {
            Set(readByHandlesCSV.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty })
        }
        set {
            readByHandlesCSV = Array(newValue).sorted().joined(separator: ",")
        }
    }
}

/// A coach on a gym's comp team staff (supports multiple part-time, assistant, and head coaches
/// with explicit verification status so gyms can approve who gets access to athletes & medical info).
@Model
final class TeamCoachMember {
    var gymName: String
    var fullName: String
    var handle: String
    var email: String
    var coachRole: String // "Head Coach" | "Assistant Coach" | "Part-Time Coach" | "Guest / Sub Coach"
    var specialty: String
    var availability: String // e.g. "Tue/Thu 5–8 PM · Sat"
    var credentials: String  // e.g. "CEC Level 2 · First Aid"
    var assignedGroupsCSV: String // e.g. "U15,U17"
    var verificationStatus: String // "Verified" | "Pending" | "Declined"
    var verifiedBy: String
    var verifiedAt: Date?
    var joinedAt: Date

    init(
        gymName: String,
        fullName: String,
        handle: String,
        email: String,
        coachRole: String = "Assistant Coach",
        specialty: String = "Bouldering & Technique",
        availability: String = "Part-Time · Evenings",
        credentials: String = "First Aid & SafeSport",
        assignedGroups: [String] = ["U15", "U17"],
        verificationStatus: String = "Pending",
        verifiedBy: String = "",
        verifiedAt: Date? = nil,
        joinedAt: Date = .now
    ) {
        self.gymName = gymName
        self.fullName = fullName
        self.handle = handle
        self.email = email
        self.coachRole = coachRole
        self.specialty = specialty
        self.availability = availability
        self.credentials = credentials
        self.assignedGroupsCSV = assignedGroups.joined(separator: ",")
        self.verificationStatus = verificationStatus
        self.verifiedBy = verifiedBy
        self.verifiedAt = verifiedAt
        self.joinedAt = joinedAt
    }

    var isVerified: Bool { verificationStatus == "Verified" }
    var isPending: Bool { verificationStatus == "Pending" }

    var initials: String {
        let parts = fullName.split(separator: " ")
        if parts.count >= 2 { return "\(parts[0].prefix(1))\(parts[1].prefix(1))".uppercased() }
        return String(fullName.prefix(2)).uppercased()
    }

    var assignedGroups: [String] {
        assignedGroupsCSV.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
