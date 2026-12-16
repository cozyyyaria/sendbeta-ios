import SwiftUI
import SwiftData
import Charts

/// Public climber profile view: works for BOTH the signed-in user (`snapshot == nil`, live from SwiftData)
/// and any other climber tapped from a gym leaderboard (`snapshot != nil`).
struct ClimberProfileView: View {
    var snapshot: ClimberProfileSnapshot? = nil

    @Environment(\.modelContext) private var ctx
    @Environment(AuthManager.self) private var auth
    @Query private var profiles: [ClimberProfile]
    @Query(sort: \Route.createdAt, order: .reverse) private var routes: [Route]
    @Query(sort: \Gym.sortOrder) private var gyms: [Gym]
    @Query(sort: \GymMembership.joinedAt, order: .reverse) private var memberships: [GymMembership]

    @State private var selectedDay: ActivityDay?
    @State private var showEditAccount = false
    @State private var pushed: AppRoute?

    private var activeProfile: ClimberProfile? { profiles.first }

    private var resolvedSnapshot: ClimberProfileSnapshot {
        if let snapshot { return snapshot }
        let entries = ClimberStatsEngine.entries(from: routes)
        let joinedNames = memberships.map(\.gymName)
        let stats = ClimberStatsEngine.compute(entries: entries, joinedGyms: joinedNames)
        return ClimberProfileSnapshot(
            id: "current-user",
            displayName: auth.currentUser?.displayName ?? activeProfile?.displayName ?? "Ariana",
            handle: auth.currentUser?.handle ?? activeProfile?.handle ?? "cozyyyaria",
            homeGymName: auth.currentUser?.homeGymName ?? activeProfile?.homeGymName ?? memberships.first(where: \.isHomeGym)?.gymName ?? gyms.first?.name ?? "The Rock Oasis",
            homeCity: auth.currentUser?.homeCity ?? activeProfile?.homeCity ?? "Toronto, ON",
            bio: (auth.currentUser?.bio.isEmpty == false ? auth.currentUser?.bio : nil)
                ?? (auth.isAdmin ? "Gym Admin & Head Coach · Building better beta on SendBeta." : "Climbing smarter beta and logging sends on SendBeta."),
            avatarHex: auth.currentUser?.avatarHex ?? (auth.isAdmin ? 0xD9FF52 : 0x79B9FF),
            memberGyms: joinedNames,
            joinedAt: auth.currentUser?.createdAt ?? memberships.last?.joinedAt ?? .now,
            isCurrentUser: true,
            stats: stats
        )
    }

    var body: some View {
        let user = resolvedSnapshot
        let stats = user.stats

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                profileHero(user: user, stats: stats)
                coreStatsGrid(stats: stats)
                streaksCard(stats: stats)
                ActivityHeatmapCard(
                    weeks: stats.heatmapWeeks,
                    activeDays: stats.activeDaysLast16Weeks,
                    selectedDay: $selectedDay
                )
                monthlyComparisonCard(stats: stats)
                gradeProgressionCard(stats: stats)
                styleBreakdownCard(stats: stats)
                hardestWonSendsCard(stats: stats)
                milestonesCard(stats: stats)
                if !user.memberGyms.isEmpty {
                    memberGymsCard(user: user)
                }
                if user.isCurrentUser {
                    accountSessionCard
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color.paper)
        .navigationTitle(user.isCurrentUser ? "My Profile" : "@\(user.handle)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if user.isCurrentUser {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { showEditAccount = true } label: {
                        Image(systemName: "person.crop.circle.badge.checkmark")
                    }
                    .accessibilityLabel("Edit account")
                    NavigationLink(value: AppRoute.about) {
                        Image(systemName: "info.circle")
                    }
                    .accessibilityLabel("About SendBeta")
                }
            }
        }
        .sheet(isPresented: $showEditAccount) {
            AccountEditorSheet(profile: activeProfile, gyms: gyms, memberships: memberships)
                .presentationDetents([.medium, .large])
        }
        .navigationDestination(item: $pushed) { $0.view }
    }

    // MARK: - Profile Hero

    private func profileHero(user: ClimberProfileSnapshot, stats: ClimberStatsReport) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Text(user.initials)
                    .font(.system(size: 24, weight: .heavy, design: .rounded))
                    .foregroundStyle(Color.ink)
                    .frame(width: 66, height: 66)
                    .background(Color(hex: user.avatarHex), in: Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 2))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(user.displayName)
                            .font(.title2.weight(.heavy))
                            .foregroundStyle(.white)
                        if user.isCurrentUser {
                            let badgeText: String = {
                                guard let acc = auth.currentUser else { return "YOU" }
                                if acc.role == .coach {
                                    return acc.isCoachVerified ? "COACH ✓" : "COACH · PENDING"
                                }
                                return acc.role.shortBadge
                            }()
                            let badgeColor: Color = {
                                guard let acc = auth.currentUser else { return .sbBlue }
                                if acc.role.isAdmin { return .lime }
                                if acc.role == .coach { return acc.isCoachVerified ? Color(hex: 0x4ECDC4) : .gold }
                                return .sbBlue
                            }()
                            Text(badgeText)
                                .font(.caption2.weight(.heavy))
                                .foregroundStyle(Color.ink)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(badgeColor, in: Capsule())
                        }
                    }
                    Text("@\(user.handle) · \(user.homeCity)")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.72))
                    Label(user.homeGymName, systemImage: "building.2.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.lime)
                }
                Spacer()
            }

            if !user.bio.isEmpty {
                Text(user.bio)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.82))
            }

            HStack(spacing: 10) {
                Label("\(stats.leaderboardPoints) pts", systemImage: "star.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.lime, in: Capsule())

                Label("\(stats.currentWeekStreak)w streak", systemImage: "flame.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.coral, in: Capsule())

                Spacer()

                if user.isCurrentUser {
                    Button("Edit Profile") { showEditAccount = true }
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.16), in: Capsule())
                }
            }
        }
        .padding(18)
        .background(Color.ink, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    // MARK: - Core Stats (Hardest Sent, Hardest Flash, Climbs Sent, Flash Rate)

    private func coreStatsGrid(stats: ClimberStatsReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow("Key stats")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                kpiTile(value: stats.hardestSent, title: "Hardest Sent", badge: "Personal best", color: .coral)
                kpiTile(value: stats.hardestFlash, title: "Hardest Flash", badge: "First go ⚡", color: .gold)
                kpiTile(value: "\(stats.climbsSent)", title: "Climbs Sent", badge: "\(stats.totalAttempts) tries", color: .lime)
                kpiTile(
                    value: "\(Int(stats.flashRate.rounded()))%",
                    title: "Flash Rate",
                    badge: "\(stats.flashesCount) flashed",
                    color: .sbBlue
                )
            }
        }
    }

    private func kpiTile(value: String, title: String, badge: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(value)
                .font(.system(size: 30, weight: .heavy, design: .rounded))
                .foregroundStyle(Color.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.muted)
            Text(badge)
                .font(.caption2.weight(.bold))
                .foregroundStyle(Color.ink)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(color.opacity(0.55), in: Capsule())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 14)
    }

    // MARK: - Streaks Card

    private func streaksCard(stats: ClimberStatsReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Consistency")
                    Text("Climbing Streaks").font(.headline).foregroundStyle(Color.ink)
                }
                Spacer()
                Image(systemName: "flame.fill")
                    .font(.title2)
                    .foregroundStyle(stats.currentWeekStreak > 0 ? Color.coral : Color.muted)
            }
            HStack(spacing: 10) {
                streakPill(value: "\(stats.currentWeekStreak)", unit: "wk", label: "Current Streak", accent: .coral)
                streakPill(value: "\(stats.longestWeekStreak)", unit: "wk", label: "Best Streak", accent: .lime)
                streakPill(value: "\(stats.currentDayStreak)", unit: "d", label: "Day Streak", accent: .sbBlue)
            }
        }
        .card()
    }

    private func streakPill(value: String, unit: String, label: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.title2.weight(.heavy).monospacedDigit())
                    .foregroundStyle(Color.ink)
                Text(unit)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.muted)
            }
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Monthly Comparisons

    private func monthlyComparisonCard(stats: ClimberStatsReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Monthly comparison")
                    Text("How much you've climbed").font(.headline).foregroundStyle(Color.ink)
                }
                Spacer()
                if let delta = stats.monthOverMonthDeltaPercent {
                    let sign = delta >= 0 ? "+" : ""
                    Text("\(sign)\(delta)% vs last mo")
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(delta >= 0 ? Color.ink : .white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(delta >= 0 ? Color.lime : Color.coral, in: Capsule())
                }
            }

            if stats.monthlyComparison.allSatisfy({ $0.attempts == 0 }) {
                Text("Log climbs across months to compare your monthly volume.")
                    .font(.subheadline)
                    .foregroundStyle(Color.muted)
            } else {
                Chart(stats.monthlyComparison) { m in
                    BarMark(
                        x: .value("Month", m.label),
                        y: .value("Attempts", m.attempts)
                    )
                    .foregroundStyle(Color.ink.opacity(0.22))
                    .cornerRadius(6)

                    BarMark(
                        x: .value("Month", m.label),
                        y: .value("Sends", m.sends)
                    )
                    .foregroundStyle(Color.sbGreen)
                    .cornerRadius(6)
                }
                .chartYAxis {
                    AxisMarks(position: .leading)
                }
                .frame(height: 165)

                HStack(spacing: 14) {
                    legendDot(.sbGreen, "Sends")
                    legendDot(Color.ink.opacity(0.25), "Total climbs")
                    Spacer()
                    if let cur = stats.monthlyComparison.last {
                        Text("This month: \(cur.sends) sends · \(cur.sessions) sessions")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.muted)
                    }
                }
            }
        }
        .card()
    }

    // MARK: - Grade Progression

    private func gradeProgressionCard(stats: ClimberStatsReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Grade progression")
                    Text("Hardest & average grade").font(.headline).foregroundStyle(Color.ink)
                }
                Spacer()
                if stats.hardestSent != "—" {
                    GradeBadge(grade: stats.hardestSent, color: Route.colorForGrade(stats.hardestSent))
                }
            }

            if stats.gradeProgression.count < 2 {
                Text("Send climbs over multiple months to plot your grade progression curve.")
                    .font(.subheadline)
                    .foregroundStyle(Color.muted)
            } else {
                Chart {
                    ForEach(stats.gradeProgression) { pt in
                        AreaMark(
                            x: .value("Month", pt.label),
                            y: .value("Hardest", pt.hardestV)
                        )
                        .foregroundStyle(LinearGradient(colors: [Color.lime.opacity(0.45), Color.lime.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.catmullRom)

                        LineMark(
                            x: .value("Month", pt.label),
                            y: .value("Hardest", pt.hardestV)
                        )
                        .foregroundStyle(Color.ink)
                        .lineStyle(StrokeStyle(lineWidth: 2.5))
                        .interpolationMethod(.catmullRom)

                        PointMark(
                            x: .value("Month", pt.label),
                            y: .value("Hardest", pt.hardestV)
                        )
                        .foregroundStyle(Color.sbGreen)
                        .symbolSize(55)

                        LineMark(
                            x: .value("Month", pt.label),
                            y: .value("Average", pt.averageV)
                        )
                        .foregroundStyle(Color.sbBlue)
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: [4, 4]))
                        .interpolationMethod(.catmullRom)
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { val in
                        AxisGridLine()
                        AxisValueLabel { Text("V\(val.as(Int.self) ?? 0)") }
                    }
                }
                .frame(height: 165)

                HStack(spacing: 14) {
                    legendDot(.ink, "Hardest sent")
                    legendDot(.sbBlue, "Avg send grade")
                    Spacer()
                }
            }
        }
        .card()
    }

    // MARK: - Climbing Style Breakdown (Progress Bars)

    private func styleBreakdownCard(stats: ClimberStatsReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow("Climbing style")
            Text("What kind of climbs you send").font(.headline).foregroundStyle(Color.ink)

            if stats.styleBreakdown.isEmpty {
                Text("Add style tags (Overhang, Crimps, Slab, Dynamic…) to your routes to see your style breakdown.")
                    .font(.subheadline)
                    .foregroundStyle(Color.muted)
            } else {
                VStack(spacing: 10) {
                    ForEach(stats.styleBreakdown) { style in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(style.name)
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(Color.ink)
                                Spacer()
                                Text("\(style.count) · \(style.percent)%")
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(Color.muted)
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.paper)
                                    Capsule()
                                        .fill(Color(hex: style.colorHex))
                                        .frame(width: max(10, geo.size.width * style.ratio))
                                }
                            }
                            .frame(height: 10)
                        }
                    }
                }
            }
        }
        .card()
    }

    // MARK: - Hardest Won Sends

    private func hardestWonSendsCard(stats: ClimberStatsReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow("Trophy shelf")
            Text("Hardest won sends").font(.headline).foregroundStyle(Color.ink)

            if stats.hardestWonSends.isEmpty {
                Text("No sends logged yet — tick a send to add it to your trophy shelf.")
                    .font(.subheadline)
                    .foregroundStyle(Color.muted)
            } else {
                ForEach(Array(stats.hardestWonSends.enumerated()), id: \.element.id) { idx, item in
                    HStack(spacing: 12) {
                        GradeBadge(grade: item.grade, color: Route.colorForGrade(item.grade))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.routeName)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.ink)
                                .lineLimit(1)
                            Text("\(item.gymName) · \(Fmt.shortDate(item.date))")
                                .font(.caption)
                                .foregroundStyle(Color.muted)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text(item.isFlash ? "Flash ⚡" : "\(item.attemptsToSend) \(item.attemptsToSend == 1 ? "try" : "tries")")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(item.isFlash ? Color.ink : Color.sbGreen)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(item.isFlash ? Color.gold.opacity(0.6) : Color.paper, in: Capsule())
                    }
                    if idx < stats.hardestWonSends.count - 1 { Divider() }
                }
            }
        }
        .card()
    }

    // MARK: - Recent Milestones

    private func milestonesCard(stats: ClimberStatsReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow("Milestones")
            Text("Recent achievements").font(.headline).foregroundStyle(Color.ink)

            if stats.recentMilestones.isEmpty {
                Text("Log your first send or join a gym to unlock milestones.")
                    .font(.subheadline)
                    .foregroundStyle(Color.muted)
            } else {
                ForEach(Array(stats.recentMilestones.enumerated()), id: \.element.id) { idx, m in
                    HStack(spacing: 12) {
                        Image(systemName: m.icon)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(Color.ink)
                            .frame(width: 36, height: 36)
                            .background(Color(hex: m.accentHex).opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.title)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.ink)
                            Text(m.detail)
                                .font(.caption)
                                .foregroundStyle(Color.muted)
                        }
                        Spacer()
                        Text(Fmt.shortDate(m.date))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.muted)
                    }
                    if idx < stats.recentMilestones.count - 1 { Divider() }
                }
            }
        }
        .card()
    }

    // MARK: - Signed-Up Gyms

    private func memberGymsCard(user: ClimberProfileSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow("Gym memberships")
            Text("Signed-up gyms").font(.headline).foregroundStyle(Color.ink)
            FlowLayout(spacing: 8) {
                ForEach(user.memberGyms, id: \.self) { gymName in
                    Button {
                        if let g = gyms.first(where: { $0.name.caseInsensitiveCompare(gymName) == .orderedSame }) {
                            pushed = .gymHome(g)
                        }
                    } label: {
                        ChipLabel(
                            text: gymName,
                            selected: gymName.caseInsensitiveCompare(user.homeGymName) == .orderedSame,
                            dot: Color.sbGreen
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .card()
    }

    private var accountSessionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow("Account & Role")
            if let acc = auth.currentUser {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(acc.email).font(.subheadline.weight(.bold)).foregroundStyle(Color.ink)
                        Text(acc.role.rawValue).font(.caption).foregroundStyle(Color.muted)
                        if acc.role == .coach && !acc.coachAvailability.isEmpty {
                            Text(acc.coachAvailability).font(.caption2).foregroundStyle(Color.muted)
                        }
                    }
                    Spacer()
                    Text(acc.role == .coach ? (acc.isCoachVerified ? "COACH ✓" : "PENDING") : acc.role.shortBadge)
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(Color.ink)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            acc.role.isAdmin
                                ? Color.lime
                                : (acc.role == .coach ? (acc.isCoachVerified ? Color(hex: 0x4ECDC4) : Color.gold) : Color.sbBlue.opacity(0.6)),
                            in: Capsule()
                        )
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Quick Switch Account")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.muted)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(auth.accounts) { acc in
                            let active = acc.id == auth.currentUser?.id
                            Button {
                                _ = auth.quickSignIn(email: acc.email, ctx: ctx)
                                Toast.show("Switched to \(acc.displayName) (\(acc.role.shortBadge))")
                            } label: {
                                ChipLabel(
                                    text: "\(acc.displayName.split(separator: " ").first.map(String.init) ?? acc.displayName) (\(acc.role.shortBadge))",
                                    selected: active,
                                    dot: acc.role.isAdmin ? .sbGreen : .sbBlue
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Button(role: .destructive) {
                auth.signOut()
                Toast.show("Signed out")
            } label: {
                Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
            }
            .buttonStyle(OutlineButtonStyle(compact: true))
        }
        .card()
    }

    private func legendDot(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label).font(.caption2).foregroundStyle(Color.muted)
        }
    }
}

// MARK: - Reusable GitHub-Style Activity Contribution Heatmap Card

struct ActivityHeatmapCard: View {
    let weeks: [[ActivityDay]]
    let activeDays: Int
    @Binding var selectedDay: ActivityDay?

    private let dayLabels = ["M", "", "W", "", "F", "", "S"]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Activity log")
                    Text("\(activeDays) active \(activeDays == 1 ? "day" : "days") · last \(weeks.count) weeks")
                        .font(.headline)
                        .foregroundStyle(Color.ink)
                }
                Spacer()
                if let day = selectedDay {
                    Text("\(Fmt.shortDate(day.date)): \(day.count) \(day.count == 1 ? "climb" : "climbs")")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.ink)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.lime, in: Capsule())
                }
            }

            HStack(alignment: .top, spacing: 6) {
                VStack(spacing: 4) {
                    Text(" ").font(.system(size: 9))
                    ForEach(0..<7, id: \.self) { row in
                        Text(dayLabels[row])
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Color.muted)
                            .frame(width: 12, height: 14)
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 4) {
                        ForEach(Array(weeks.enumerated()), id: \.offset) { wIdx, col in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(monthHeader(weekIndex: wIdx, col: col))
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(Color.muted)
                                    .frame(height: 11)
                                ForEach(col) { day in
                                    let isSelected = selectedDay?.id == day.id
                                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                        .fill(cellColor(level: day.level))
                                        .frame(width: 14, height: 14)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                                .stroke(isSelected ? Color.ink : Color.line.opacity(day.level == 0 ? 0.6 : 0), lineWidth: isSelected ? 1.5 : 0.6)
                                        )
                                        .onTapGesture {
                                            selectedDay = (selectedDay?.id == day.id) ? nil : day
                                        }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            HStack(spacing: 5) {
                Text("Tap a box for details")
                    .font(.caption2)
                    .foregroundStyle(Color.muted)
                Spacer()
                Text("Less").font(.caption2).foregroundStyle(Color.muted)
                ForEach(0...4, id: \.self) { lvl in
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(cellColor(level: lvl))
                        .frame(width: 10, height: 10)
                }
                Text("More").font(.caption2).foregroundStyle(Color.muted)
            }
        }
        .card()
    }

    private func cellColor(level: Int) -> Color {
        switch level {
        case 0: Color.paper
        case 1: Color.lime.opacity(0.65)
        case 2: Color(hex: 0x7ED957)
        case 3: Color.sbGreen
        default: Color.ink
        }
    }

    private func monthHeader(weekIndex: Int, col: [ActivityDay]) -> String {
        guard let first = col.first else { return "" }
        let cal = Calendar.current
        if weekIndex == 0 {
            return monthShort(first.date)
        }
        if let prevFirst = weeks[weekIndex - 1].first,
           cal.component(.month, from: first.date) != cal.component(.month, from: prevFirst.date) {
            return monthShort(first.date)
        }
        return ""
    }

    private func monthShort(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "MMM"
        return f.string(from: date)
    }
}

// MARK: - Account & Gym Sign-Up Editor Sheet

struct AccountEditorSheet: View {
    let profile: ClimberProfile?
    let gyms: [Gym]
    let memberships: [GymMembership]

    @Environment(\.modelContext) private var ctx
    @Environment(AuthManager.self) private var auth
    @Environment(\.dismiss) private var dismiss

    @State private var displayName = "Ariana"
    @State private var handle = "cozyyyaria"
    @State private var bio = ""
    @State private var avatarHex: UInt32 = 0xD9FF52
    @State private var favoriteStyle = "Overhang"
    @State private var homeCity = "Toronto, ON"
    @State private var homeGymName = "The Rock Oasis"

    private let avatarPalette: [(String, UInt32)] = [
        ("Lime", 0xD9FF52),
        ("Sky", 0x79B9FF),
        ("Coral", 0xFF7F66),
        ("Violet", 0xB69AFF),
        ("Gold", 0xEDAF27),
        ("Mint", 0x4ECDC4),
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("Profile Basics") {
                    TextField("Display Name", text: $displayName)
                    HStack {
                        Text("@").foregroundStyle(Color.muted)
                        TextField("handle", text: $handle)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    TextField("Short Bio", text: $bio, axis: .vertical)
                        .lineLimit(2...4)
                    Picker("Favorite Style", selection: $favoriteStyle) {
                        ForEach(RouteStyle.styleTags, id: \.self) { Text($0).tag($0) }
                    }
                    TextField("Home City", text: $homeCity)
                }

                Section("Avatar Color") {
                    HStack(spacing: 12) {
                        ForEach(avatarPalette, id: \.1) { _, hex in
                            Button {
                                avatarHex = hex
                            } label: {
                                Circle()
                                    .fill(Color(hex: hex))
                                    .frame(width: 34, height: 34)
                                    .overlay(
                                        Circle().stroke(Color.ink, lineWidth: avatarHex == hex ? 3 : 0)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Home Gym") {
                    Picker("Primary Gym", selection: $homeGymName) {
                        ForEach(gyms) { gym in
                            Text(gym.name).tag(gym.name)
                        }
                    }
                }

                Section("Signed-Up Gyms") {
                    ForEach(gyms) { gym in
                        let joined = memberships.contains { $0.gymName.caseInsensitiveCompare(gym.name) == .orderedSame }
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(gym.name).font(.subheadline.weight(.semibold))
                                Text(gym.area).font(.caption).foregroundStyle(Color.muted)
                            }
                            Spacer()
                            Button(joined ? "Joined ✓" : "Sign Up") {
                                toggleMembership(gym: gym, currentlyJoined: joined)
                            }
                            .font(.caption.weight(.bold))
                            .foregroundStyle(joined ? Color.sbGreen : Color.ink)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(joined ? Color.paper : Color.lime, in: Capsule())
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle("Edit Profile & Basics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { saveAccount() }.fontWeight(.bold)
                }
            }
            .onAppear {
                if let acc = auth.currentUser {
                    displayName = acc.displayName
                    handle = acc.handle
                    bio = acc.bio
                    avatarHex = acc.avatarHex
                    favoriteStyle = acc.favoriteStyle
                    homeCity = acc.homeCity
                    homeGymName = acc.homeGymName
                } else if let profile {
                    displayName = profile.displayName
                    handle = profile.handle
                    homeCity = profile.homeCity
                    homeGymName = profile.homeGymName
                } else if let firstGym = gyms.first {
                    homeGymName = firstGym.name
                }
            }
        }
    }

    private func toggleMembership(gym: Gym, currentlyJoined: Bool) {
        if currentlyJoined {
            for m in memberships where m.gymName.caseInsensitiveCompare(gym.name) == .orderedSame {
                ctx.delete(m)
            }
            Toast.show("Left \(gym.name)")
        } else {
            let cleanName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanHandle = handle.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "@", with: "")
            ctx.insert(GymMembership(
                gymName: gym.name,
                memberHandle: cleanHandle.isEmpty ? "climber" : cleanHandle,
                memberDisplayName: cleanName.isEmpty ? "Climber" : cleanName,
                isHomeGym: gym.name == homeGymName
            ))
            Toast.show("Signed up at \(gym.name) ✓")
        }
        try? ctx.save()
    }

    private func saveAccount() {
        let cleanName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanHandle = handle.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "@", with: "")
        let cleanCity = homeCity.trimmingCharacters(in: .whitespacesAndNewlines)

        let finalName = cleanName.isEmpty ? "Climber" : cleanName
        let finalHandle = cleanHandle.isEmpty ? "climber" : cleanHandle

        if let profile {
            profile.displayName = finalName
            profile.handle = finalHandle
            profile.homeCity = cleanCity.isEmpty ? "Toronto, ON" : cleanCity
            profile.homeGymName = homeGymName
            profile.updatedAt = .now
        } else {
            ctx.insert(ClimberProfile(
                displayName: finalName,
                handle: finalHandle,
                homeCity: cleanCity.isEmpty ? "Toronto, ON" : cleanCity,
                homeGymName: homeGymName
            ))
        }

        // Ensure membership exists for selected home gym
        var foundHome = false
        for m in memberships {
            m.memberDisplayName = finalName
            m.memberHandle = finalHandle
            let isHome = m.gymName.caseInsensitiveCompare(homeGymName) == .orderedSame
            m.isHomeGym = isHome
            if isHome { foundHome = true }
        }
        if !foundHome && !homeGymName.isEmpty {
            ctx.insert(GymMembership(
                gymName: homeGymName,
                memberHandle: finalHandle,
                memberDisplayName: finalName,
                isHomeGym: true
            ))
        }

        try? ctx.save()
        auth.updateCurrentAccount(
            displayName: finalName,
            handle: finalHandle,
            homeCity: cleanCity.isEmpty ? "Toronto, ON" : cleanCity,
            homeGymName: homeGymName,
            bio: bio.trimmingCharacters(in: .whitespacesAndNewlines),
            avatarHex: avatarHex,
            favoriteStyle: favoriteStyle,
            ctx: ctx
        )
        Toast.show("Profile updated")
        dismiss()
    }
}
