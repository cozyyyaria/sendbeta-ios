import SwiftUI

/// Input record for computing climber analytics (decoupled from SwiftData so it works for both
/// the local user's live data AND community leaderboard climbers).
struct ClimbLogEntry: Hashable, Sendable {
    let routeId: String
    let routeName: String
    let gymName: String
    let grade: String
    let tags: [String]
    let date: Date
    let sent: Bool
    let isFlash: Bool
}

struct ActivityDay: Identifiable, Hashable, Sendable {
    let date: Date
    let count: Int
    let sends: Int
    let level: Int // 0 = none, 1 = light, 2 = medium, 3 = high, 4 = peak

    var id: TimeInterval { date.timeIntervalSince1970 }
}

struct MonthlyVolume: Identifiable, Hashable, Sendable {
    let monthStart: Date
    let label: String // "Jul", "Aug", ...
    let sends: Int
    let attempts: Int
    let sessions: Int

    var id: TimeInterval { monthStart.timeIntervalSince1970 }
    var totalClimbs: Int { attempts }
}

struct GradeProgressPoint: Identifiable, Hashable, Sendable {
    let monthStart: Date
    let label: String
    let hardestV: Double
    let averageV: Double
    let hardestLabel: String

    var id: TimeInterval { monthStart.timeIntervalSince1970 }
}

struct ClimberMilestone: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let detail: String
    let date: Date
    let icon: String
    let accentHex: UInt32
}

struct HardestSendItem: Identifiable, Hashable, Sendable {
    let id: String
    let routeName: String
    let grade: String
    let approxV: Double
    let gymName: String
    let attemptsToSend: Int
    let isFlash: Bool
    let date: Date
    let tags: [String]
}

struct StyleStat: Identifiable, Hashable, Sendable {
    let name: String
    let count: Int
    let ratio: Double // 0...1 relative to total tagged climbs
    let percent: Int
    let colorHex: UInt32

    var id: String { name }
}

struct ClimberStatsReport: Hashable, Sendable {
    let climbsSent: Int
    let totalAttempts: Int
    let flashesCount: Int
    let flashRate: Double // 0...100
    let hardestSent: String
    let hardestSentV: Double
    let hardestFlash: String
    let hardestFlashV: Double
    let currentWeekStreak: Int
    let longestWeekStreak: Int
    let currentDayStreak: Int
    let longestDayStreak: Int
    let activeDaysLast16Weeks: Int
    let heatmapWeeks: [[ActivityDay]] // columns = weeks (oldest -> newest), rows = 7 days
    let monthlyComparison: [MonthlyVolume]
    let monthOverMonthDeltaPercent: Int?
    let gradeProgression: [GradeProgressPoint]
    let recentMilestones: [ClimberMilestone]
    let hardestWonSends: [HardestSendItem]
    let styleBreakdown: [StyleStat]
    let leaderboardPoints: Int
}

/// Public profile snapshot viewable for any climber (current user or gym leaderboard member).
struct ClimberProfileSnapshot: Identifiable, Hashable, Sendable {
    let id: String
    let displayName: String
    let handle: String
    let homeGymName: String
    let homeCity: String
    let bio: String
    let avatarHex: UInt32
    let memberGyms: [String]
    let joinedAt: Date
    let isCurrentUser: Bool
    let stats: ClimberStatsReport

    var initials: String {
        let parts = displayName.split(separator: " ")
        if parts.count >= 2 {
            return "\(parts[0].prefix(1))\(parts[1].prefix(1))".uppercased()
        }
        return String(displayName.prefix(2)).uppercased()
    }
}

enum ClimberStatsEngine {

    static let stylePalette: [String: UInt32] = [
        "Overhang": 0xFF7F66,
        "Crimps": 0xD9FF52,
        "Slab": 0x79B9FF,
        "Dynamic": 0xEDAF27,
        "Balance": 0xB69AFF,
        "Slopers": 0x1A7F55,
        "Arête": 0x4ECDC4,
    ]

    /// Builds `ClimbLogEntry` array directly from SwiftData `Route` + `Attempt` models (optionally filtered to one gym).
    @MainActor
    static func entries(from routes: [Route], gymName: String? = nil) -> [ClimbLogEntry] {
        var list: [ClimbLogEntry] = []
        for route in routes {
            let rGym = route.gym?.name ?? "Other gym"
            if let gymName, rGym.caseInsensitiveCompare(gymName) != .orderedSame { continue }
            let sorted = route.attempts.sorted { $0.createdAt < $1.createdAt }
            for (idx, attempt) in sorted.enumerated() {
                let inferredFlash = attempt.isFlash || (idx == 0 && attempt.sent)
                list.append(ClimbLogEntry(
                    routeId: "\(route.persistentModelID.hashValue)",
                    routeName: route.name,
                    gymName: rGym,
                    grade: route.grade,
                    tags: route.tagList,
                    date: attempt.createdAt,
                    sent: attempt.sent,
                    isFlash: inferredFlash
                ))
            }
        }
        return list
    }

    /// Pure analytics computation from a list of climb log entries.
    static func compute(
        entries: [ClimbLogEntry],
        joinedGyms: [String] = [],
        now: Date = .now,
        calendar: Calendar = .current
    ) -> ClimberStatsReport {
        let ordered = entries.sorted { $0.date < $1.date }

        // Group by route to evaluate unique sends, flashes, and attempts-to-send
        let byRoute = Dictionary(grouping: ordered, by: \.routeId)
        var hardestWon: [HardestSendItem] = []
        var uniqueSentCount = 0
        var flashedRouteCount = 0

        for (routeId, routeLogs) in byRoute {
            let sortedLogs = routeLogs.sorted { $0.date < $1.date }
            guard let firstSendIdx = sortedLogs.firstIndex(where: \.sent) else { continue }
            let sendLog = sortedLogs[firstSendIdx]
            uniqueSentCount += 1
            let isFlash = sendLog.isFlash || firstSendIdx == 0
            if isFlash { flashedRouteCount += 1 }
            hardestWon.append(HardestSendItem(
                id: routeId,
                routeName: sendLog.routeName,
                grade: sendLog.grade,
                approxV: Grades.approxV(sendLog.grade),
                gymName: sendLog.gymName,
                attemptsToSend: firstSendIdx + 1,
                isFlash: isFlash,
                date: sendLog.date,
                tags: sendLog.tags
            ))
        }

        let sentLogs = ordered.filter(\.sent)
        let climbsSent = max(uniqueSentCount, sentLogs.count == 0 ? 0 : uniqueSentCount)
        let flashRate = climbsSent > 0 ? (Double(flashedRouteCount) / Double(climbsSent)) * 100.0 : 0.0

        let bestSend = hardestWon.max { lhs, rhs in
            lhs.approxV == rhs.approxV ? lhs.date < rhs.date : lhs.approxV < rhs.approxV
        }
        let bestFlash = hardestWon.filter(\.isFlash).max { lhs, rhs in
            lhs.approxV == rhs.approxV ? lhs.date < rhs.date : lhs.approxV < rhs.approxV
        }

        let hardestSent = bestSend?.grade ?? "—"
        let hardestSentV = bestSend?.approxV ?? 0
        let hardestFlash = bestFlash?.grade ?? "—"
        let hardestFlashV = bestFlash?.approxV ?? 0

        let sortedHardestWon = hardestWon.sorted { lhs, rhs in
            if lhs.approxV != rhs.approxV { return lhs.approxV > rhs.approxV }
            return lhs.date > rhs.date
        }

        // Leaderboard points: base points per sent route by V-grade + flash bonus + activity points
        let sendPoints = hardestWon.reduce(0) { sum, item in
            let gradePts = Int((item.approxV + 1.0) * 40.0)
            let bonus = item.isFlash ? 35 : 0
            return sum + gradePts + bonus
        }
        let attemptPoints = min(ordered.count * 5, 250)
        let leaderboardPoints = sendPoints + attemptPoints

        // Streaks (both weekly & daily)
        let (curWeekStreak, longWeekStreak) = computeWeekStreaks(entries: ordered, now: now, calendar: calendar)
        let (curDayStreak, longDayStreak) = computeDayStreaks(entries: ordered, now: now, calendar: calendar)

        // GitHub-style 16-week contribution heatmap
        let (heatmap, activeDays) = computeHeatmap(entries: ordered, weeksCount: 16, now: now, calendar: calendar)

        // Monthly comparisons (last 6 months)
        let monthly = computeMonthlyComparison(entries: ordered, monthsCount: 6, now: now, calendar: calendar)
        let momDelta: Int? = {
            guard monthly.count >= 2 else { return nil }
            let prev = monthly[monthly.count - 2].totalClimbs
            let curr = monthly[monthly.count - 1].totalClimbs
            guard prev > 0 else { return curr > 0 ? 100 : nil }
            return Int(((Double(curr - prev) / Double(prev)) * 100.0).rounded())
        }()

        // Grade progression across months
        let progression = computeGradeProgression(entries: ordered, monthsCount: 6, now: now, calendar: calendar)

        // Climbing style breakdown (progress bars)
        let styles = computeStyleBreakdown(hardestWon: hardestWon, allEntries: ordered)

        // Recent milestones
        let milestones = computeMilestones(
            hardestWon: sortedHardestWon,
            bestSend: bestSend,
            bestFlash: bestFlash,
            climbsSent: climbsSent,
            weekStreak: curWeekStreak,
            joinedGyms: joinedGyms,
            now: now
        )

        return ClimberStatsReport(
            climbsSent: climbsSent,
            totalAttempts: ordered.count,
            flashesCount: flashedRouteCount,
            flashRate: flashRate,
            hardestSent: hardestSent,
            hardestSentV: hardestSentV,
            hardestFlash: hardestFlash,
            hardestFlashV: hardestFlashV,
            currentWeekStreak: curWeekStreak,
            longestWeekStreak: longWeekStreak,
            currentDayStreak: curDayStreak,
            longestDayStreak: longDayStreak,
            activeDaysLast16Weeks: activeDays,
            heatmapWeeks: heatmap,
            monthlyComparison: monthly,
            monthOverMonthDeltaPercent: momDelta,
            gradeProgression: progression,
            recentMilestones: milestones,
            hardestWonSends: Array(sortedHardestWon.prefix(6)),
            styleBreakdown: styles,
            leaderboardPoints: leaderboardPoints
        )
    }

    // MARK: - Sub-Computations

    private static func computeWeekStreaks(entries: [ClimbLogEntry], now: Date, calendar: Calendar) -> (Int, Int) {
        guard !entries.isEmpty else { return (0, 0) }
        var weekStarts = Set<Date>()
        for e in entries {
            if let start = calendar.dateInterval(of: .weekOfYear, for: e.date)?.start {
                weekStarts.insert(calendar.startOfDay(for: start))
            }
        }
        let sortedWeeks = weekStarts.sorted()
        var longest = 1, run = 1
        for i in 1..<sortedWeeks.count {
            let days = calendar.dateComponents([.day], from: sortedWeeks[i - 1], to: sortedWeeks[i]).day ?? 0
            if days <= 8 {
                run += 1
                longest = max(longest, run)
            } else {
                run = 1
            }
        }

        // Current week streak: check this week or last week as active anchor
        guard let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now)?.start else { return (0, longest) }
        let thisStart = calendar.startOfDay(for: thisWeek)
        let prevStart = calendar.date(byAdding: .day, value: -7, to: thisStart) ?? thisStart

        var cursor: Date?
        if weekStarts.contains(thisStart) { cursor = thisStart }
        else if weekStarts.contains(prevStart) { cursor = prevStart }

        var current = 0
        while let w = cursor, weekStarts.contains(w) {
            current += 1
            cursor = calendar.date(byAdding: .day, value: -7, to: w)
        }
        return (current, max(longest, current))
    }

    private static func computeDayStreaks(entries: [ClimbLogEntry], now: Date, calendar: Calendar) -> (Int, Int) {
        guard !entries.isEmpty else { return (0, 0) }
        let days = Set(entries.map { calendar.startOfDay(for: $0.date) })
        let sorted = days.sorted()
        var longest = 1, run = 1
        for i in 1..<sorted.count {
            let diff = calendar.dateComponents([.day], from: sorted[i - 1], to: sorted[i]).day ?? 0
            if diff == 1 {
                run += 1
                longest = max(longest, run)
            } else {
                run = 1
            }
        }
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        var cursor: Date?
        if days.contains(today) { cursor = today }
        else if days.contains(yesterday) { cursor = yesterday }

        var current = 0
        while let d = cursor, days.contains(d) {
            current += 1
            cursor = calendar.date(byAdding: .day, value: -1, to: d)
        }
        return (current, max(longest, current))
    }

    private static func computeHeatmap(
        entries: [ClimbLogEntry],
        weeksCount: Int,
        now: Date,
        calendar: Calendar
    ) -> ([[ActivityDay]], Int) {
        var countsByDay: [Date: (count: Int, sends: Int)] = [:]
        for e in entries {
            let d = calendar.startOfDay(for: e.date)
            var cur = countsByDay[d] ?? (0, 0)
            cur.count += 1
            if e.sent { cur.sends += 1 }
            countsByDay[d] = cur
        }

        let today = calendar.startOfDay(for: now)
        // Align end of grid to the end of the current week (7 days per column)
        let weekday = calendar.component(.weekday, from: today) // 1 = Sun ... 7 = Sat
        let daysFromMonday = (weekday + 5) % 7
        let currentMonday = calendar.date(byAdding: .day, value: -daysFromMonday, to: today) ?? today
        let firstMonday = calendar.date(byAdding: .day, value: -(weeksCount - 1) * 7, to: currentMonday) ?? currentMonday

        var weeks: [[ActivityDay]] = []
        var activeDays = 0
        for w in 0..<weeksCount {
            var col: [ActivityDay] = []
            for d in 0..<7 {
                let date = calendar.date(byAdding: .day, value: w * 7 + d, to: firstMonday) ?? firstMonday
                let stats = countsByDay[date] ?? (0, 0)
                if stats.count > 0 { activeDays += 1 }
                let level: Int
                switch stats.count {
                case 0: level = 0
                case 1: level = 1
                case 2...3: level = 2
                case 4...5: level = 3
                default: level = 4
                }
                col.append(ActivityDay(date: date, count: stats.count, sends: stats.sends, level: level))
            }
            weeks.append(col)
        }
        return (weeks, activeDays)
    }

    private static func computeMonthlyComparison(
        entries: [ClimbLogEntry],
        monthsCount: Int,
        now: Date,
        calendar: Calendar
    ) -> [MonthlyVolume] {
        let fmt = DateFormatter()
        fmt.dateFormat = "MMM"
        let comps = calendar.dateComponents([.year, .month], from: now)
        guard let thisMonthStart = calendar.date(from: comps) else { return [] }

        var result: [MonthlyVolume] = []
        for offset in stride(from: -(monthsCount - 1), through: 0, by: 1) {
            guard let start = calendar.date(byAdding: .month, value: offset, to: thisMonthStart),
                  let end = calendar.date(byAdding: .month, value: 1, to: start) else { continue }
            let slice = entries.filter { $0.date >= start && $0.date < end }
            let sends = slice.filter(\.sent).count
            let sessions = Set(slice.map { calendar.startOfDay(for: $0.date) }).count
            result.append(MonthlyVolume(
                monthStart: start,
                label: fmt.string(from: start),
                sends: sends,
                attempts: slice.count,
                sessions: sessions
            ))
        }
        return result
    }

    private static func computeGradeProgression(
        entries: [ClimbLogEntry],
        monthsCount: Int,
        now: Date,
        calendar: Calendar
    ) -> [GradeProgressPoint] {
        let fmt = DateFormatter()
        fmt.dateFormat = "MMM"
        let comps = calendar.dateComponents([.year, .month], from: now)
        guard let thisMonthStart = calendar.date(from: comps) else { return [] }

        var result: [GradeProgressPoint] = []
        var runningBestV = 0.0
        var runningBestLabel = "V0"

        for offset in stride(from: -(monthsCount - 1), through: 0, by: 1) {
            guard let start = calendar.date(byAdding: .month, value: offset, to: thisMonthStart),
                  let end = calendar.date(byAdding: .month, value: 1, to: start) else { continue }
            let sends = entries.filter { $0.sent && $0.date >= start && $0.date < end }
            if !sends.isEmpty {
                let best = sends.max { Grades.approxV($0.grade) < Grades.approxV($1.grade) }!
                let bestV = Grades.approxV(best.grade)
                let avgV = sends.map { Grades.approxV($0.grade) }.reduce(0, +) / Double(sends.count)
                if bestV > runningBestV {
                    runningBestV = bestV
                    runningBestLabel = best.grade
                }
                result.append(GradeProgressPoint(
                    monthStart: start,
                    label: fmt.string(from: start),
                    hardestV: bestV,
                    averageV: avgV,
                    hardestLabel: best.grade
                ))
            } else if runningBestV > 0 {
                result.append(GradeProgressPoint(
                    monthStart: start,
                    label: fmt.string(from: start),
                    hardestV: runningBestV,
                    averageV: max(0, runningBestV - 1.0),
                    hardestLabel: runningBestLabel
                ))
            }
        }
        return result
    }

    private static func computeStyleBreakdown(
        hardestWon: [HardestSendItem],
        allEntries: [ClimbLogEntry]
    ) -> [StyleStat] {
        var counts: [String: Int] = [:]
        // Weight sent routes first; fall back to all logged entries if no sends yet
        if !hardestWon.isEmpty {
            for item in hardestWon {
                for tag in item.tags {
                    counts[tag, default: 0] += 1
                }
            }
        } else {
            for e in allEntries {
                for tag in e.tags {
                    counts[tag, default: 0] += 1
                }
            }
        }

        let total = max(counts.values.reduce(0, +), 1)
        let allTags = Array(Set(RouteStyle.styleTags + Array(counts.keys)))
        let stats = allTags.compactMap { tag -> StyleStat? in
            let c = counts[tag] ?? 0
            guard c > 0 else { return nil }
            let ratio = Double(c) / Double(total)
            return StyleStat(
                name: tag,
                count: c,
                ratio: ratio,
                percent: Int((ratio * 100.0).rounded()),
                colorHex: stylePalette[tag] ?? 0x18201D
            )
        }
        return stats.sorted { $0.count == $1.count ? $0.name < $1.name : $0.count > $1.count }
    }

    private static func computeMilestones(
        hardestWon: [HardestSendItem],
        bestSend: HardestSendItem?,
        bestFlash: HardestSendItem?,
        climbsSent: Int,
        weekStreak: Int,
        joinedGyms: [String],
        now: Date
    ) -> [ClimberMilestone] {
        var list: [ClimberMilestone] = []
        if let bestSend {
            list.append(ClimberMilestone(
                id: "best-send-\(bestSend.id)",
                title: "Hardest Send: \(bestSend.grade)",
                detail: "Topped \(bestSend.routeName) at \(bestSend.gymName)",
                date: bestSend.date,
                icon: "trophy.fill",
                accentHex: 0xEDAF27
            ))
        }
        if let bestFlash {
            list.append(ClimberMilestone(
                id: "best-flash-\(bestFlash.id)",
                title: "Hardest Flash: \(bestFlash.grade) ⚡",
                detail: "First-try send on \(bestFlash.routeName)",
                date: bestFlash.date,
                icon: "bolt.fill",
                accentHex: 0xD9FF52
            ))
        }
        if weekStreak >= 2 {
            list.append(ClimberMilestone(
                id: "streak-\(weekStreak)",
                title: "\(weekStreak)-Week Climbing Streak",
                detail: "Consistent weekly sessions logged",
                date: now,
                icon: "flame.fill",
                accentHex: 0xFF7F66
            ))
        }
        let milestoneTier: Int? = climbsSent >= 50 ? 50 : (climbsSent >= 25 ? 25 : (climbsSent >= 10 ? 10 : (climbsSent >= 1 ? 1 : nil)))
        if let tier = milestoneTier {
            list.append(ClimberMilestone(
                id: "sends-\(tier)",
                title: tier == 1 ? "First Send Logged" : "\(tier)+ Climbs Sent",
                detail: "\(climbsSent) total sends across your logbook",
                date: hardestWon.first?.date ?? now,
                icon: "checkmark.seal.fill",
                accentHex: 0x1A7F55
            ))
        }
        if let firstGym = joinedGyms.first {
            list.append(ClimberMilestone(
                id: "gym-\(firstGym)",
                title: "Home Gym Member",
                detail: "Signed up at \(firstGym)",
                date: now,
                icon: "building.2.fill",
                accentHex: 0x79B9FF
            ))
        }
        return Array(list.prefix(5))
    }
}

// MARK: - Per-Gym Community Roster & Leaderboard Generator

enum LeaderboardSort: String, CaseIterable, Identifiable {
    case points = "Points"
    case sends = "Sends"
    case hardest = "Hardest"
    case flashRate = "Flash %"
    var id: String { rawValue }
}

struct GymLeaderboardEntry: Identifiable, Hashable {
    let rank: Int
    let profile: ClimberProfileSnapshot
    var id: String { profile.id }
}

/// Generates realistic, deterministic per-gym community climbers merged with the current user's live stats
/// so every gym immediately has a rich leaderboard and tappable public climber profiles.
enum GymCommunityRoster {

    private struct PersonaSeed {
        let name: String
        let handle: String
        let bio: String
        let avatarHex: UInt32
        let baseV: Int
        let activityLevel: Int
        let favStyles: [String]
    }

    private static let personas: [PersonaSeed] = [
        .init(name: "Maya Lin", handle: "mayasets", bio: "Routesetter & slab technician. Always down to project tricky arêtes.", avatarHex: 0xB69AFF, baseV: 7, activityLevel: 26, favStyles: ["Slab", "Arête", "Balance", "Crimps"]),
        .init(name: "Devon Brooks", handle: "devon_sends", bio: "Board climber & overhang addict. Chasing V8 before spring.", avatarHex: 0x79B9FF, baseV: 6, activityLevel: 22, favStyles: ["Overhang", "Dynamic", "Crimps"]),
        .init(name: "Sora Takahashi", handle: "sora_beta", bio: "Heel hooks and static lock-offs. Film every crux!", avatarHex: 0xFF7F66, baseV: 5, activityLevel: 19, favStyles: ["Slopers", "Balance", "Overhang", "Slab"]),
        .init(name: "Liam Patel", handle: "liamclimbs", bio: "Evening boulder crew regular. Love a good comp dyno.", avatarHex: 0xEDAF27, baseV: 5, activityLevel: 16, favStyles: ["Dynamic", "Overhang", "Slopers"]),
        .init(name: "Chloe Moreau", handle: "chloe_crimp", bio: "Fingerboard + quiet feet drills. Working on V5 consistency.", avatarHex: 0x4ECDC4, baseV: 4, activityLevel: 14, favStyles: ["Crimps", "Slab", "Balance"]),
    ]

    private static let routeTitles = [
        "Neon Arête", "Dual-Tex Mantle", "Pocket Dyno", "Cave Compression",
        "Quiet Slab", "Tension Rail", "Pinch Traverse", "Roof Heel",
        "Volume Step-Up", "Micro Crimp Line", "Balance Corner", "Sloper Wave"
    ]

    /// Builds the per-gym leaderboard combining gym members + the current user (if signed up or has climbs at this gym).
    @MainActor
    static func leaderboard(
        for gym: Gym,
        userProfile: ClimberProfile?,
        userRoutes: [Route],
        userMemberships: [GymMembership],
        sort: LeaderboardSort
    ) -> [GymLeaderboardEntry] {
        var profiles: [ClimberProfileSnapshot] = communityMembers(for: gym)

        let isMember = userMemberships.contains { $0.gymName.caseInsensitiveCompare(gym.name) == .orderedSame }
        let gymUserEntries = ClimberStatsEngine.entries(from: userRoutes, gymName: gym.name)
        let allUserEntries = ClimberStatsEngine.entries(from: userRoutes)

        if isMember || !gymUserEntries.isEmpty {
            let memberGyms = userMemberships.map(\.gymName)
            // Use gym-specific entries if the user has logged climbs here; otherwise show their overall profile stats on the board
            let statsEntries = gymUserEntries.isEmpty ? allUserEntries : gymUserEntries
            let userStats = ClimberStatsEngine.compute(entries: statsEntries, joinedGyms: memberGyms)
            let userSnap = ClimberProfileSnapshot(
                id: "current-user",
                displayName: userProfile?.displayName ?? "Ariana",
                handle: userProfile?.handle ?? "cozyyyaria",
                homeGymName: userProfile?.homeGymName ?? gym.name,
                homeCity: userProfile?.homeCity ?? "Toronto, ON",
                bio: "Projecting smarter beta & tracking every send on SendBeta.",
                avatarHex: 0xD9FF52,
                memberGyms: memberGyms.isEmpty ? [gym.name] : memberGyms,
                joinedAt: userMemberships.first?.joinedAt ?? Date().addingTimeInterval(-30 * 86400),
                isCurrentUser: true,
                stats: userStats
            )
            profiles.append(userSnap)
        }

        let sorted = profiles.sorted { a, b in
            switch sort {
            case .points:
                return a.stats.leaderboardPoints > b.stats.leaderboardPoints
            case .sends:
                return a.stats.climbsSent > b.stats.climbsSent
            case .hardest:
                return a.stats.hardestSentV == b.stats.hardestSentV
                    ? a.stats.climbsSent > b.stats.climbsSent
                    : a.stats.hardestSentV > b.stats.hardestSentV
            case .flashRate:
                return a.stats.flashRate > b.stats.flashRate
            }
        }

        return sorted.enumerated().map { idx, snap in
            GymLeaderboardEntry(rank: idx + 1, profile: snap)
        }
    }

    /// Deterministic community climbers for any gym (seeded by gym name hash so stats stay stable across views).
    static func communityMembers(for gym: Gym, now: Date = .now) -> [ClimberProfileSnapshot] {
        let seedHash = abs(gym.name.unicodeScalars.reduce(17) { ($0 &* 31) &+ Int($1.value) })
        let daySec: TimeInterval = 86_400

        return personas.enumerated().map { idx, p in
            let offset = (seedHash + idx * 7) % 11
            var logs: [ClimbLogEntry] = []
            let count = max(8, p.activityLevel - (offset % 5))

            for k in 0..<count {
                let daysAgo = Double((k * 4 + (idx * 3 + k) % 5) % 110)
                let date = now.addingTimeInterval(-daysAgo * daySec)
                let gradeNum = max(1, min(9, p.baseV - ((k + offset) % 4)))
                let routeName = routeTitles[(k + offset + idx) % routeTitles.count]
                let routeId = "\(gym.name)-\(p.handle)-r\(k)"
                let t1 = p.favStyles[k % p.favStyles.count]
                let t2 = p.favStyles[(k + 1) % p.favStyles.count]
                let tags = t1 == t2 ? [t1] : [t1, t2]
                let isFlash = (k + idx) % 3 == 0
                let sent = isFlash || (k + offset) % 4 != 0

                if !isFlash {
                    logs.append(ClimbLogEntry(
                        routeId: routeId, routeName: routeName, gymName: gym.name,
                        grade: "V\(gradeNum)", tags: tags,
                        date: date.addingTimeInterval(-1800), sent: false, isFlash: false
                    ))
                }
                logs.append(ClimbLogEntry(
                    routeId: routeId, routeName: routeName, gymName: gym.name,
                    grade: "V\(gradeNum)", tags: tags,
                    date: date, sent: sent, isFlash: isFlash
                ))
            }

            let stats = ClimberStatsEngine.compute(entries: logs, joinedGyms: [gym.name], now: now)
            return ClimberProfileSnapshot(
                id: "\(gym.name)-\(p.handle)",
                displayName: p.name,
                handle: p.handle,
                homeGymName: gym.name,
                homeCity: gym.area,
                bio: p.bio,
                avatarHex: p.avatarHex,
                memberGyms: [gym.name],
                joinedAt: now.addingTimeInterval(-Double(60 + idx * 25) * daySec),
                isCurrentUser: false,
                stats: stats
            )
        }
    }
}
