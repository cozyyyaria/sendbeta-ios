import SwiftUI
import SwiftData

/// Home: live stats from the database and the 3 most recent attempts.
struct HomeView: View {
    @Query(sort: \Attempt.createdAt, order: .reverse) private var attempts: [Attempt]
    @Query private var routes: [Route]
    @Query(sort: \Gym.sortOrder) private var gyms: [Gym]
    @Query private var profiles: [ClimberProfile]
    @Query(sort: \GymMembership.joinedAt, order: .reverse) private var memberships: [GymMembership]
    @Environment(AppNavigation.self) private var nav
    @Environment(AuthManager.self) private var auth
    @State private var selectedHeatmapDay: ActivityDay?

    private var activeProfile: ClimberProfile? { profiles.first }

    private var displayName: String {
        auth.currentUser?.displayName ?? activeProfile?.displayName ?? "Ariana"
    }

    private var initials: String {
        let parts = displayName.split(separator: " ")
        if parts.count >= 2 { return "\(parts[0].prefix(1))\(parts[1].prefix(1))".uppercased() }
        return String(displayName.prefix(2)).uppercased()
    }

    private var homeGym: Gym? {
        if let homeName = memberships.first(where: \.isHomeGym)?.gymName ?? activeProfile?.homeGymName,
           let match = gyms.first(where: { $0.name.caseInsensitiveCompare(homeName) == .orderedSame }) {
            return match
        }
        return gyms.first
    }

    private var joinedGyms: [Gym] {
        let names = Set(memberships.map { $0.gymName.lowercased() })
        return gyms.filter { names.contains($0.name.lowercased()) }
    }

    private var profileStats: ClimberStatsReport {
        ClimberStatsEngine.compute(
            entries: ClimberStatsEngine.entries(from: routes),
            joinedGyms: memberships.map(\.gymName)
        )
    }

    // Rotating placeholder backgrounds for attempts without a video
    private let placeholders: [LinearGradient] = [
        LinearGradient(colors: [Color(hex: 0x2B3A33), Color(hex: 0x18201D)], startPoint: .topLeading, endPoint: .bottomTrailing),
        LinearGradient(colors: [Color(hex: 0x3B2F4F), Color(hex: 0x18201D)], startPoint: .topLeading, endPoint: .bottomTrailing),
        LinearGradient(colors: [Color(hex: 0x4F3A2F), Color(hex: 0x18201D)], startPoint: .topLeading, endPoint: .bottomTrailing)
    ]

    private var sentAttempts: [Attempt] { attempts.filter(\.sent) }

    private var sendsThisWeek: Int {
        guard let start = Calendar.current.dateInterval(of: .weekOfYear, for: .now)?.start else { return 0 }
        return sentAttempts.filter { $0.createdAt >= start }.count
    }

    private var activeProjects: Int { routes.filter { !$0.isSent }.count }

    private var topGrade: String {
        sentAttempts.compactMap { $0.route?.grade }.max { Grades.approxV($0) < Grades.approxV($1) } ?? "—"
    }

    private var recent: [Attempt] { Array(attempts.filter { $0.route != nil }.prefix(3)) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                hero
                gymHomeSection
                stats
                profilePreviewSection
                sessionsSection
                GradePyramidCard(pyramid: GradePyramid(routes: routes.map { (grade: $0.grade, sent: $0.isSent, tried: !$0.attempts.isEmpty) }))
                recentSection
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(Color.paper)
        .toolbar(.hidden, for: .navigationBar)
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Eyebrow(Fmt.longDate(.now))
                    if let badge = auth.currentUser?.role.shortBadge {
                        Text(badge)
                            .font(.system(size: 9, weight: .heavy))
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(auth.isAdmin ? Color.lime : Color.sbBlue.opacity(0.6), in: Capsule())
                    }
                }
                Text("Hello, \(displayName.split(separator: " ").first.map(String.init) ?? displayName)")
                    .font(.system(size: 30, weight: .heavy, design: .rounded))
                    .foregroundStyle(Color.ink)
                Text("Ready for your next project?")
                    .font(.subheadline)
                    .foregroundStyle(Color.muted)
            }
            Spacer()
            ProfileNavButton(size: 48)
        }
    }

    private var gymHomeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Your gym home")
                    Text("Gym Hub").font(.title3.weight(.bold)).foregroundStyle(Color.ink)
                }
                Spacer()
                Button("All gyms") { nav.tab = .gyms }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.ink)
            }

            if let homeGym {
                NavigationLink(value: AppRoute.gymHome(homeGym)) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(homeGym.name)
                                        .font(.headline.weight(.heavy))
                                        .foregroundStyle(Color.ink)
                                    Text("HOME")
                                        .font(.system(size: 9, weight: .heavy))
                                        .foregroundStyle(Color.ink)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.lime, in: Capsule())
                                }
                                Text("\(homeGym.area) · Blackboard, Custom Climbs, Leaderboard & Comps")
                                    .font(.caption)
                                    .foregroundStyle(Color.muted)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color.muted)
                        }

                        HStack(spacing: 8) {
                            Label("Blackboard", systemImage: "pin.fill")
                            Label("Leaderboard", systemImage: "trophy.fill")
                            Label("Comps", systemImage: "flag.checkered")
                        }
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.sbGreen)
                    }
                    .card()
                }
                .buttonStyle(.plain)

                NavigationLink(value: AppRoute.compTeam(homeGym)) {
                    HStack(spacing: 10) {
                        Image(systemName: "person.3.sequence.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(Color.ink)
                            .frame(width: 34, height: 34)
                            .background(Color.lime, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Comp Team & Coach Hub")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.ink)
                            Text("Assignments · Mock Comps · Dues · Attendance · Waivers")
                                .font(.caption2)
                                .foregroundStyle(Color.muted)
                                .lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color.muted)
                    }
                    .card(padding: 12)
                }
                .buttonStyle(.plain)
            }

            if joinedGyms.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(joinedGyms) { g in
                            NavigationLink(value: AppRoute.gymHome(g)) {
                                ChipLabel(text: g.chipLabel, selected: g.persistentModelID == homeGym?.persistentModelID, dot: .sbGreen)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var profilePreviewSection: some View {
        let report = profileStats
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Streaks & activity")
                    Text("Profile Highlights").font(.title3.weight(.bold)).foregroundStyle(Color.ink)
                }
                Spacer()
                NavigationLink("Full profile", value: AppRoute.profile(nil))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.sbGreen)
            }
            ActivityHeatmapCard(
                weeks: report.heatmapWeeks,
                activeDays: report.activeDaysLast16Weeks,
                selectedDay: $selectedHeatmapDay
            )
            NavigationLink(value: AppRoute.profile(nil)) {
                HStack {
                    Label("\(report.currentWeekStreak)w streak · \(Int(report.flashRate.rounded()))% flash rate · Best \(report.hardestSent)",
                          systemImage: "flame.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.ink)
                    Spacer()
                    Text("All stats →")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.sbGreen)
                }
                .card(padding: 12)
            }
            .buttonStyle(.plain)
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow("Weekly progress", color: .lime)
            Text("You're climbing stronger.")
                .font(.system(size: 26, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
            Text(heroSubtitle)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.75))
            NavigationLink(value: AppRoute.capture(nil)) {
                Label("Record new beta", systemImage: "video.fill")
            }
            .buttonStyle(PrimaryButtonStyle())
            .padding(.top, 6)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack(alignment: .topTrailing) {
                Color.ink
                Circle().fill(Color.lime.opacity(0.18)).frame(width: 220, height: 220).offset(x: 80, y: -90)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
    }

    private var heroSubtitle: String {
        switch sendsThisWeek {
        case 0: "No sends yet this week. Time to project something new."
        case 1: "One send this week. Keep the momentum going."
        default: "\(sendsThisWeek) sends this week. One move closer to your next grade."
        }
    }

    private var stats: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Your season")
                    Text("Climbing stats").font(.title3.weight(.bold)).foregroundStyle(Color.ink)
                }
                Spacer()
                Label("Live", systemImage: "circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.sbGreen)
                    .labelStyle(.titleAndIcon)
                    .imageScale(.small)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                // Each tile opens the climbs behind its number
                NavigationLink(value: AppRoute.stats(.sends)) {
                    StatTile(value: String(format: "%02d", sentAttempts.count), caption: "Total sends",
                             badge: "+\(sendsThisWeek)", badgeColor: .lime)
                }
                NavigationLink(value: AppRoute.stats(.projects)) {
                    StatTile(value: String(format: "%02d", activeProjects), caption: "Active projects",
                             badge: "in progress", badgeColor: .violet)
                }
                NavigationLink(value: AppRoute.stats(.topGrade)) {
                    StatTile(value: topGrade, caption: "Top grade", badge: "Personal best", badgeColor: .coral)
                }
                NavigationLink(value: AppRoute.stats(.attempts)) {
                    StatTile(value: "\(attempts.count)", caption: "Attempts logged", badge: "all time", badgeColor: .sbBlue)
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var sessionsSection: some View {
        let sessions = ClimbSession.group(attempts.compactMap(\.sessionItem))
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Gym visits")
                    Text("Sessions").font(.title3.weight(.bold)).foregroundStyle(Color.ink)
                }
                Spacer()
                if !sessions.isEmpty {
                    NavigationLink("See all \(sessions.count)", value: AppRoute.sessions)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.ink)
                }
            }
            if let last = sessions.first {
                NavigationLink(value: AppRoute.sessions) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Last session · \(Fmt.shortDate(last.day))").font(.caption.weight(.semibold)).foregroundStyle(Color.muted)
                            Text(last.gymName).font(.headline).foregroundStyle(Color.ink).lineLimit(1)
                            Text(last.summary).font(.subheadline).foregroundStyle(Color.muted)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(Color.muted)
                    }
                    .card()
                }
                .buttonStyle(.plain)
            } else {
                Text("Your gym visits show up here once you log attempts.")
                    .font(.subheadline).foregroundStyle(Color.muted).card()
            }
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Attempt log")
                    Text("Recent beta").font(.title3.weight(.bold)).foregroundStyle(Color.ink)
                }
                Spacer()
                Button("View all routes") { nav.tab = .routes }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.ink)
            }
            if recent.isEmpty {
                Text("No attempts yet. Record or import your first beta!")
                    .font(.subheadline)
                    .foregroundStyle(Color.muted)
                    .card()
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(Array(recent.enumerated()), id: \.element.persistentModelID) { index, attempt in
                            NavigationLink(value: AppRoute.analyzerSaved(attempt)) {
                                RecentAttemptCard(attempt: attempt, placeholder: placeholders[index % placeholders.count])
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
}

private struct StatTile: View {
    let value: String
    let caption: String
    let badge: String
    let badgeColor: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(value)
                    .font(.system(size: 30, weight: .heavy, design: .rounded))
                    .foregroundStyle(Color.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.muted)
            }
            Text(caption).font(.subheadline).foregroundStyle(Color.muted)
            Text(badge)
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.ink)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(badgeColor.opacity(0.6), in: Capsule())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows the climbs behind this number")
    }
}

private struct RecentAttemptCard: View {
    let attempt: Attempt
    let placeholder: LinearGradient

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topLeading) {
                placeholder
                VideoThumbnail(fileName: attempt.videoFileName)
                LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .center, endPoint: .bottom)
                HStack {
                    GradeBadge(grade: attempt.route?.grade ?? "", color: attempt.route?.color ?? "violet")
                    Spacer()
                    resultBadge
                }
                .padding(10)
                VStack {
                    Spacer()
                    HStack {
                        Image(systemName: "play.fill").font(.caption)
                        Text(attempt.durationMs > 0 ? Fmt.seconds(attempt.durationMs) : "log")
                            .font(.caption.weight(.bold))
                        Spacer()
                    }
                    .foregroundStyle(.white)
                    .padding(10)
                }
            }
            .frame(width: 220, height: 140)
            .clipped()

            VStack(alignment: .leading, spacing: 2) {
                Text(attempt.route?.name ?? "").font(.headline).foregroundStyle(Color.ink).lineLimit(1)
                Text(attempt.route?.gymLabel ?? "").font(.caption).foregroundStyle(Color.muted).lineLimit(1)
            }
            .padding(12)
        }
        .frame(width: 220)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.line))
    }

    private var resultBadge: some View {
        Label(attempt.sent ? "Sent" : "Fall", systemImage: attempt.sent ? "checkmark" : "xmark")
            .font(.caption.weight(.bold))
            .foregroundStyle(attempt.sent ? Color.ink : .white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(attempt.sent ? Color.lime : Color.coral, in: Capsule())
    }
}
