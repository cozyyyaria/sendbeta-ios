import SwiftUI
import SwiftData

/// Role perspective inside the Comp Team Hub so gym admins/coaches, athletes, and parents
/// each see the tailored tools and privacy boundaries meant for them.
enum TeamRolePerspective: String, CaseIterable, Identifiable {
    case coach = "Coach / Admin"
    case athlete = "Athlete"
    case parent = "Parent"
    var id: String { rawValue }
}

/// Complete Comp Team & Coach Command Center for a climbing gym.
struct CompTeamHubView: View {
    let gym: Gym

    enum SectionTab: String, CaseIterable, Identifiable {
        case assignments = "Assignments"
        case mockComps = "Mock Comps"
        case roster = "Roster"
        case coaches = "Coaches"
        case dues = "Dues"
        case calendar = "Calendar"
        case admin = "Waivers & News"
        var id: String { rawValue }
    }

    @Environment(\.modelContext) private var ctx
    @Environment(AuthManager.self) private var auth
    @Query private var profiles: [ClimberProfile]
    @Query(sort: \Route.createdAt, order: .reverse) private var allRoutes: [Route]
    @Query(sort: \TeamAthlete.fullName) private var allAthletes: [TeamAthlete]
    @Query(sort: \TeamCoachMember.joinedAt) private var allCoaches: [TeamCoachMember]
    @Query(sort: \TrainingAssignment.createdAt, order: .reverse) private var allAssignments: [TrainingAssignment]
    @Query(sort: \MockCompEvent.date, order: .reverse) private var allMockComps: [MockCompEvent]
    @Query(sort: \TeamCalendarEvent.startDate) private var allEvents: [TeamCalendarEvent]
    @Query(sort: \TeamRegistrationRequest.submittedAt, order: .reverse) private var allRequests: [TeamRegistrationRequest]
    @Query(sort: \TeamNewsItem.createdAt, order: .reverse) private var allNews: [TeamNewsItem]

    @State private var role: TeamRolePerspective = .coach
    @State private var tab: SectionTab = .assignments
    @State private var selectedAgeGroup: String = "U17"
    @State private var showNewAssignment = false
    @State private var showNewMockComp = false
    @State private var showAddCompKidQuick = false
    @State private var scoringComp: MockCompEvent?
    @State private var standingsCSVURL: URL?
    @State private var verifyCodeInput = ""

    private var activeProfile: ClimberProfile? { profiles.first }
    private var currentHandle: String { auth.currentUser?.handle ?? activeProfile?.handle ?? "cozyyyaria" }
    private var currentCoachName: String {
        let first = (auth.currentUser?.displayName ?? activeProfile?.displayName ?? "Maya")
            .split(separator: " ").first.map(String.init) ?? "Maya"
        return "Coach \(first)"
    }

    private var gymCoaches: [TeamCoachMember] {
        allCoaches.filter { $0.gymName.caseInsensitiveCompare(gym.name) == .orderedSame }
    }

    private var gymRoutes: [Route] {
        allRoutes.filter { $0.gym?.name.caseInsensitiveCompare(gym.name) == .orderedSame }
    }

    private var roster: [TeamAthlete] {
        allAthletes.filter { $0.gymName.caseInsensitiveCompare(gym.name) == .orderedSame }
    }

    private var linkedChild: TeamAthlete? {
        roster.first(where: \.isLinkedChild)
            ?? roster.first(where: { $0.handle.caseInsensitiveCompare(currentHandle) == .orderedSame })
            ?? roster.first
    }

    private var visibleRoster: [TeamAthlete] {
        if role == .parent, let child = linkedChild { return [child] }
        return roster
    }

    private var assignments: [TrainingAssignment] {
        allAssignments.filter { $0.gymName.caseInsensitiveCompare(gym.name) == .orderedSame }
    }

    private var mockComps: [MockCompEvent] {
        allMockComps.filter { $0.gymName.caseInsensitiveCompare(gym.name) == .orderedSame }
    }

    private var events: [TeamCalendarEvent] {
        allEvents.filter { $0.gymName.caseInsensitiveCompare(gym.name) == .orderedSame }
    }

    private var requests: [TeamRegistrationRequest] {
        allRequests.filter { $0.gymName.caseInsensitiveCompare(gym.name) == .orderedSame }
    }

    private var news: [TeamNewsItem] {
        allNews.filter { $0.gymName.caseInsensitiveCompare(gym.name) == .orderedSame }
    }

    private var ageGroups: [String] {
        let fromRoster = Set(roster.map(\.ageGroup))
        let defaults = Set(["U15", "U17"])
        return Array(fromRoster.union(defaults)).sorted()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerCard
                if auth.isPendingCoachVerification {
                    pendingCoachBanner
                }
                roleSwitcher
                sectionTabs

                if roster.isEmpty && role == .coach {
                    emptyTeamPrompt
                } else {
                    switch tab {
                    case .assignments:
                        assignmentsSection
                    case .mockComps:
                        mockCompsAndStandingsSection
                    case .roster:
                        CompTeamRosterSection(
                            gym: gym,
                            role: role,
                            roster: visibleRoster,
                            coachName: currentCoachName,
                            assignments: assignments,
                            mockComps: mockComps,
                            events: events
                        )
                    case .coaches:
                        CompTeamCoachesSection(
                            gym: gym,
                            coaches: gymCoaches,
                            isAdmin: auth.isAdmin,
                            hasCoachAccess: auth.hasCoachAccess,
                            currentCoachName: currentCoachName
                        )
                    case .dues:
                        CompTeamDuesSection(
                            gym: gym,
                            role: role,
                            roster: visibleRoster
                        )
                    case .calendar:
                        CompTeamCalendarSection(
                            gym: gym,
                            role: role,
                            roster: roster,
                            currentAthlete: linkedChild,
                            events: events
                        )
                    case .admin:
                        CompTeamAdminSection(
                            gym: gym,
                            role: role,
                            roster: roster,
                            currentAthlete: linkedChild,
                            coachName: currentCoachName,
                            requests: requests,
                            news: news
                        )
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color.paper)
        .navigationTitle("\(gym.chipLabel) Team")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if auth.hasCoachAccess {
                role = .coach
            } else if auth.currentUser?.role == .parent {
                role = .parent
            } else {
                role = .athlete
            }
            // Auto-sync any sends/flashes logged on the gym's routes directly into active assignments
            AssignmentSyncEngine.syncFromRoutes(
                assignments: assignments,
                routes: gymRoutes,
                athleteHandle: currentHandle,
                in: ctx
            )
            if !ageGroups.contains(selectedAgeGroup), let first = ageGroups.first {
                selectedAgeGroup = first
            }
        }
        .sheet(isPresented: $showNewAssignment) {
            NewTrainingAssignmentSheet(
                gym: gym,
                gymRoutes: gymRoutes,
                roster: roster,
                ageGroups: ageGroups,
                coachName: currentCoachName
            )
            .presentationDetents([.large])
        }
        .sheet(isPresented: $showNewMockComp) {
            NewMockCompSheet(
                gym: gym,
                gymRoutes: gymRoutes,
                roster: roster,
                ageGroups: ageGroups
            )
            .presentationDetents([.large])
        }
        .sheet(item: $scoringComp) { comp in
            MockCompSelfScoreSheet(
                comp: comp,
                roster: roster,
                defaultAthlete: linkedChild,
                isCoach: role == .coach
            )
            .presentationDetents([.large])
        }
        .sheet(isPresented: $showAddCompKidQuick) {
            AddCompKidSheet(gymName: gym.name, coachName: currentCoachName)
                .presentationDetents([.large])
        }
    }

    private var pendingCoachBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Coach Verification Pending", systemImage: "clock.badge.exclamationmark")
                .font(.subheadline.weight(.heavy))
                .foregroundStyle(Color.coral)
            Text("Your gym's Head Coach will verify your coach profile shortly. Have your gym's coach code (\(AuthManager.coachVerifyCode))? Enter it below to unlock coaching tools immediately:")
                .font(.caption)
                .foregroundStyle(Color.muted)
            HStack(spacing: 8) {
                TextField("Enter code (e.g. COACH-2026)", text: $verifyCodeInput)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .padding(10)
                    .background(Color.paper, in: RoundedRectangle(cornerRadius: 10))
                Button("Verify") {
                    if auth.verifyCurrentCoach(withCode: verifyCodeInput, in: ctx) {
                        role = .coach
                        verifyCodeInput = ""
                        Toast.show("Coach account verified ✓")
                    } else {
                        Toast.show("Invalid coach code — try \(AuthManager.coachVerifyCode)")
                    }
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.ink)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.lime, in: Capsule())
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.coral.opacity(0.6), lineWidth: 1.5))
    }

    // MARK: - Header & Role Switcher

    private var headerCard: some View {
        let pendingWaivers = requests.filter { $0.status == "Pending" }.count
        let pendingCoachCount = gymCoaches.filter { $0.verificationStatus == "Pending" }.count
        let verifiedCoachCount = gymCoaches.filter(\.isVerified).count
        let overdueDues = roster.filter { $0.duesStatus == "Overdue" }.count
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Eyebrow("Comp Team Command", color: .lime)
                    Text("\(gym.name) Team")
                        .font(.title2.weight(.heavy))
                        .foregroundStyle(.white)
                    Text("\(roster.count) athletes · \(verifiedCoachCount) coaches · \(assignments.count) assignments")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                }
                Spacer()
                if role == .coach && (pendingWaivers > 0 || overdueDues > 0 || (auth.isAdmin && pendingCoachCount > 0)) {
                    VStack(alignment: .trailing, spacing: 4) {
                        if auth.isAdmin && pendingCoachCount > 0 {
                            Text("\(pendingCoachCount) Coach Req")
                                .font(.caption2.weight(.heavy))
                                .foregroundStyle(Color.ink)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color(hex: 0x4ECDC4), in: Capsule())
                        }
                        if pendingWaivers > 0 {
                            Text("\(pendingWaivers) Pending")
                                .font(.caption2.weight(.heavy))
                                .foregroundStyle(Color.ink)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.lime, in: Capsule())
                        }
                        if overdueDues > 0 {
                            Text("\(overdueDues) Overdue")
                                .font(.caption2.weight(.heavy))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.coral, in: Capsule())
                        }
                    }
                }
            }
            if role == .parent, let child = linkedChild {
                Label("Following \(child.fullName) (\(child.ageGroup))", systemImage: "figure.and.child.holdinghands")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.lime)
            } else if role == .athlete, let me = linkedChild {
                Label("Signed in as \(me.fullName) (@\(me.handle)) · Sends auto-sync", systemImage: "bolt.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.lime)
            } else {
                HStack(spacing: 8) {
                    Label("\(currentCoachName) · Verified Coach ✓", systemImage: "checkmark.seal.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    Spacer()
                    Button { showAddCompKidQuick = true } label: {
                        Label("+ Add Kid", systemImage: "person.badge.plus")
                            .font(.caption2.weight(.heavy))
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.lime, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .background(Color.ink, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var roleSwitcher: some View {
        Group {
            if auth.hasCoachAccess {
                Picker("View as", selection: $role) {
                    ForEach(TeamRolePerspective.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "person.badge.shield.checkmark.fill")
                        .foregroundStyle(Color.sbGreen)
                    Text(auth.isPendingCoachVerification
                         ? "Coach verification pending · Sensitive team info locked"
                         : "Signed in as \(auth.currentUser?.role.rawValue ?? "Climber") · Admin/Coach tools locked")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.muted)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.line, lineWidth: 1))
            }
        }
    }

    private var sectionTabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SectionTab.allCases) { item in
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) { tab = item }
                    } label: {
                        ChipLabel(text: item.rawValue, selected: tab == item)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var emptyTeamPrompt: some View {
        VStack(spacing: 12) {
            Image(systemName: "figure.climbing")
                .font(.largeTitle)
                .foregroundStyle(Color.sbGreen)
            Text("Set up \(gym.chipLabel)'s Comp Team")
                .font(.headline)
                .foregroundStyle(Color.ink)
            Text("Start a comp team roster for \(gym.name) with wall assignments, mock comps, season standings, dues, attendance, and waivers.")
                .font(.caption)
                .foregroundStyle(Color.muted)
                .multilineTextAlignment(.center)
            Button {
                SeedData.seedCompTeamIfNeeded(gymName: gym.name, in: ctx)
                SeedData.seedCoachesIfNeeded(gymName: gym.name, in: ctx)
                try? ctx.save()
                Toast.show("Initialized \(gym.chipLabel) Comp Team & Coaches")
            } label: {
                Label("Initialize Sample Comp Team", systemImage: "sparkles")
            }
            .buttonStyle(PrimaryButtonStyle(compact: true))
        }
        .frame(maxWidth: .infinity)
        .card()
    }

    // MARK: - 1. Training Assignments on Your Own Walls

    private var assignmentsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Wall assignments")
                    Text("Training Assignments").font(.headline).foregroundStyle(Color.ink)
                }
                Spacer()
                if role == .coach {
                    Button { showNewAssignment = true } label: {
                        Label("Assign", systemImage: "plus")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.lime, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            if assignments.isEmpty {
                Text("No training assignments yet. Pick climbs from \(gym.chipLabel)'s walls, set Send or Flash goals, and assign them to the team.")
                    .font(.subheadline)
                    .foregroundStyle(Color.muted)
                    .card()
            } else {
                ForEach(assignments) { assignment in
                    assignmentCard(assignment)
                }
            }
        }
    }

    private func assignmentCard(_ assignment: TrainingAssignment) -> some View {
        let items = assignment.items
        let targeted = visibleRoster.filter { assignment.applies(to: $0) }
        let fullTargets = roster.filter { assignment.applies(to: $0) }
        let unfinished = AssignmentSyncEngine.unfinishedAthletes(for: assignment, roster: roster)
        let pct = Int((AssignmentSyncEngine.completionRatio(for: assignment, roster: fullTargets) * 100).rounded())

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(assignment.targetScope == "Whole Team" ? "WHOLE TEAM" : assignment.targetValue.uppercased())
                            .font(.system(size: 9, weight: .heavy))
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.lime, in: Capsule())
                        Text("Due \(Fmt.shortDate(assignment.dueDate))")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.muted)
                    }
                    Text(assignment.title).font(.headline).foregroundStyle(Color.ink)
                    Text("Assigned by \(assignment.createdBy) · Sends auto-count the moment logged")
                        .font(.caption2)
                        .foregroundStyle(Color.muted)
                }
                Spacer()
                Text("\(pct)%")
                    .font(.title3.weight(.heavy).monospacedDigit())
                    .foregroundStyle(Color.sbGreen)
            }

            // Progress bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.paper)
                    Capsule()
                        .fill(Color.sbGreen)
                        .frame(width: max(8, geo.size.width * CGFloat(pct) / 100.0))
                }
            }
            .frame(height: 7)

            // Every athlete's progress on every climb in ONE grid
            if !items.isEmpty && !targeted.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 6) {
                        // Header row (climbs + goals)
                        HStack(spacing: 8) {
                            Text("Athlete")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color.muted)
                                .frame(width: 96, alignment: .leading)
                            ForEach(items) { item in
                                VStack(spacing: 2) {
                                    Text(item.routeName)
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(Color.ink)
                                        .lineLimit(1)
                                    Text("\(item.grade) · \(item.goal.rawValue)")
                                        .font(.system(size: 9, weight: .heavy))
                                        .foregroundStyle(item.goal == .flash ? Color.ink : Color.sbGreen)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(item.goal == .flash ? Color.gold.opacity(0.45) : Color.paper, in: Capsule())
                                }
                                .frame(width: 92)
                            }
                        }
                        Divider()

                        // Athlete rows
                        ForEach(targeted) { athlete in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(athlete.fullName.split(separator: " ").first.map(String.init) ?? athlete.fullName)
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(Color.ink)
                                        .lineLimit(1)
                                    Text(athlete.ageGroup)
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(Color.muted)
                                }
                                .frame(width: 96, alignment: .leading)

                                ForEach(items) { item in
                                    let outcome = item.outcome(for: athlete.handle)
                                    let met = item.isComplete(for: athlete.handle)
                                    Button {
                                        guard role != .parent else { return }
                                        cycleAssignmentCell(assignment: assignment, itemId: item.id, athleteHandle: athlete.handle)
                                    } label: {
                                        HStack(spacing: 3) {
                                            Image(systemName: outcome == .flashed ? "bolt.fill" : (outcome == .sent ? "checkmark" : "circle"))
                                                .font(.caption2.weight(.bold))
                                            Text(outcome == .flashed ? "Flash" : (outcome == .sent ? "Sent" : "—"))
                                                .font(.caption2.weight(.bold))
                                        }
                                        .foregroundStyle(met ? (outcome == .flashed ? Color.ink : .white) : (outcome == .sent ? Color.ink : Color.muted))
                                        .frame(width: 92, height: 28)
                                        .background(
                                            met
                                                ? (outcome == .flashed ? Color.gold : Color.sbGreen)
                                                : (outcome == .sent ? Color.lime.opacity(0.5) : Color.paper),
                                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            if role == .coach {
                HStack {
                    if unfinished.isEmpty {
                        Label("Everyone finished!", systemImage: "checkmark.seal.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.sbGreen)
                    } else {
                        Text("\(unfinished.count) \(unfinished.count == 1 ? "athlete hasn't" : "athletes haven't") finished")
                            .font(.caption)
                            .foregroundStyle(Color.muted)
                    }
                    Spacer()
                    if !unfinished.isEmpty {
                        Button {
                            assignment.lastRemindedAt = .now
                            try? ctx.save()
                            Toast.show("Reminded \(unfinished.count) unfinished \(unfinished.count == 1 ? "athlete" : "athletes")")
                        } label: {
                            Label("Remind Unfinished", systemImage: "bell.badge.fill")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color.ink)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.lime, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else if role == .athlete {
                Text("Tap any of your climb cells above (or log a send on the route) — it updates instantly.")
                    .font(.caption2)
                    .foregroundStyle(Color.muted)
            }
        }
        .card()
    }

    private func cycleAssignmentCell(assignment: TrainingAssignment, itemId: String, athleteHandle: String) {
        var items = assignment.items
        guard let idx = items.firstIndex(where: { $0.id == itemId }) else { return }
        let key = athleteHandle.lowercased()
        let cur = items[idx].progressByAthlete[key] ?? .pending
        let next: AssignmentOutcome = switch cur {
        case .pending: .sent
        case .sent: .flashed
        case .flashed: .pending
        }
        items[idx].progressByAthlete[key] = next
        assignment.items = items
        try? ctx.save()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if next != .pending {
            Toast.show("Logged \(next == .flashed ? "Flash ⚡" : "Send ✓") on \(items[idx].routeName)")
        }
    }

    // MARK: - 2. Mock Comps & Season Standings

    private var mockCompsAndStandingsSection: some View {
        let visibleComps = role == .coach ? mockComps : mockComps.filter(\.visibleToFamilies)
        let standings = SeasonStandingsCalculator.seasonStandings(ageGroup: selectedAgeGroup, comps: visibleComps)

        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Practice comps")
                    Text("Mock Comps & Standings").font(.headline).foregroundStyle(Color.ink)
                }
                Spacer()
                if role == .coach {
                    Button { showNewMockComp = true } label: {
                        Label("New Comp", systemImage: "plus")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.lime, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            // Age group picker (U13, U15, U17, U19...)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(ageGroups, id: \.self) { group in
                        Button { selectedAgeGroup = group } label: {
                            ChipLabel(text: group, selected: selectedAgeGroup == group)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Season Standings Card (per age group + CSV spreadsheet export)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Eyebrow("\(selectedAgeGroup) Season Standings")
                        Text("Winter 2026 Season").font(.headline).foregroundStyle(Color.ink)
                    }
                    Spacer()
                    if let url = standingsCSVURL {
                        ShareLink(item: url) {
                            Label("Share CSV", systemImage: "tablecells")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color.ink)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.lime, in: Capsule())
                        }
                    } else {
                        Button {
                            standingsCSVURL = SeasonStandingsCalculator.exportStandingsCSVFile(
                                gymName: gym.name,
                                comps: visibleComps,
                                ageGroups: ageGroups
                            )
                            if standingsCSVURL != nil {
                                Toast.show("Spreadsheet CSV ready to share")
                            }
                        } label: {
                            Label("CSV Export", systemImage: "arrow.down.doc")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color.ink)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.paper, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }

                if standings.isEmpty {
                    Text(role == .coach
                         ? "Finish a mock comp to automatically add season placement points (100 / 80 / 65 / 55...) for \(selectedAgeGroup)."
                         : "Season standings for \(selectedAgeGroup) will appear once coaches publish a finished mock comp.")
                        .font(.subheadline)
                        .foregroundStyle(Color.muted)
                } else {
                    ForEach(standings) { row in
                        HStack(spacing: 10) {
                            Text("#\(row.rank)")
                                .font(.caption.weight(.heavy).monospacedDigit())
                                .foregroundStyle(Color.ink)
                                .frame(width: 28, height: 28)
                                .background(row.rank == 1 ? Color.gold : (row.rank == 2 ? Color.line : Color.paper), in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.athleteName).font(.subheadline.weight(.bold)).foregroundStyle(Color.ink)
                                Text("\(row.compsCount) \(row.compsCount == 1 ? "comp" : "comps") · @\(row.athleteHandle)")
                                    .font(.caption2)
                                    .foregroundStyle(Color.muted)
                            }
                            Spacer()
                            Text("\(row.totalSeasonPoints) pts")
                                .font(.subheadline.weight(.heavy).monospacedDigit())
                                .foregroundStyle(Color.sbGreen)
                        }
                        if row.id != standings.last?.id { Divider() }
                    }
                }
            }
            .card()

            // Individual Mock Comps
            ForEach(visibleComps) { comp in
                mockCompCard(comp)
            }
        }
    }

    private func mockCompCard(_ comp: MockCompEvent) -> some View {
        let ranked = SeasonStandingsCalculator.rankGroup(
            ageGroup: selectedAgeGroup,
            boulders: comp.boulders,
            scores: comp.scores
        )
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(comp.status.uppercased())
                            .font(.system(size: 9, weight: .heavy))
                            .foregroundStyle(comp.status == "Live" ? Color.ink : .white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(comp.status == "Live" ? Color.lime : Color.ink, in: Capsule())
                        Text(Fmt.shortDate(comp.date))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.muted)
                        if !comp.visibleToFamilies {
                            Label("Coaches Only", systemImage: "eye.slash.fill")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color.coral)
                        }
                    }
                    Text(comp.title).font(.headline).foregroundStyle(Color.ink)
                    Text("\(comp.boulders.count) boulders · \(comp.ageGroups.joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(Color.muted)
                }
                Spacer()
            }

            if role == .coach {
                Toggle("Show standings to athletes & parents", isOn: Binding(
                    get: { comp.visibleToFamilies },
                    set: { val in
                        comp.visibleToFamilies = val
                        try? ctx.save()
                    }
                ))
                .font(.caption.weight(.semibold))
                .tint(.ink)
            }

            // Live / Final Group Leaderboard
            if ranked.isEmpty {
                Text("No \(selectedAgeGroup) scores logged yet.")
                    .font(.caption)
                    .foregroundStyle(Color.muted)
            } else {
                VStack(spacing: 6) {
                    ForEach(ranked) { row in
                        HStack {
                            Text("#\(row.rank)")
                                .font(.caption.weight(.heavy).monospacedDigit())
                                .frame(width: 24, alignment: .leading)
                            Text(row.score.athleteName)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color.ink)
                            Spacer()
                            Text("\(row.tops)T \(row.zones)Z · \(row.flashes)⚡")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(Color.muted)
                            Text("\(row.points) pts")
                                .font(.caption.weight(.heavy).monospacedDigit())
                                .foregroundStyle(Color.sbGreen)
                                .frame(width: 54, alignment: .trailing)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }

            HStack(spacing: 8) {
                if comp.status != "Finished" && role != .parent {
                    Button { scoringComp = comp } label: {
                        Label(role == .coach ? "Score Athletes" : "Self-Score Now", systemImage: "checklist")
                    }
                    .buttonStyle(PrimaryButtonStyle(compact: true))
                }
                if role == .coach && comp.status != "Finished" {
                    Button {
                        comp.status = "Finished"
                        try? ctx.save()
                        standingsCSVURL = nil
                        Toast.show("\(comp.title) finished — Season Standings updated!")
                    } label: {
                        Label("Finish Comp", systemImage: "flag.checkered")
                    }
                    .buttonStyle(DarkButtonStyle(compact: true))
                }
            }
        }
        .card()
    }
}

// MARK: - Sheets: New Assignment, New Mock Comp, Live Self-Scoring

private struct NewTrainingAssignmentSheet: View {
    let gym: Gym
    let gymRoutes: [Route]
    let roster: [TeamAthlete]
    let ageGroups: [String]
    let coachName: String

    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var targetScope = "Whole Team"
    @State private var selectedGroup = "U17"
    @State private var selectedAthleteHandle = ""
    @State private var dueDays = 5
    @State private var selectedClimbs: [String: AssignmentGoal] = [:]
    @State private var customClimbName = ""
    @State private var customClimbGrade = "V4"

    private let scopes = ["Whole Team", "Group", "Athlete"]

    private var availableWallClimbs: [(name: String, grade: String)] {
        let fromGym = gymRoutes.map { ($0.name, $0.grade) }
        if !fromGym.isEmpty { return fromGym }
        return [
            ("Comp Wall Slab", "V3"),
            ("Cave Pinch Line", "V4"),
            ("Arête Balance", "V5"),
            ("Roof Dyno", "V6"),
        ]
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Assignment Details") {
                    TextField("Title (e.g. Week 5 Flash Circuit)", text: $title)
                    Picker("Assign To", selection: $targetScope) {
                        ForEach(scopes, id: \.self) { Text($0).tag($0) }
                    }
                    if targetScope == "Group" {
                        Picker("Age Group", selection: $selectedGroup) {
                            ForEach(ageGroups, id: \.self) { Text($0).tag($0) }
                        }
                    } else if targetScope == "Athlete" {
                        Picker("Athlete", selection: $selectedAthleteHandle) {
                            ForEach(roster) { a in
                                Text("\(a.fullName) (\(a.ageGroup))").tag(a.handle)
                            }
                        }
                    }
                    Stepper("Due in \(dueDays) days", value: $dueDays, in: 1...30)
                }

                Section("Pick Climbs From \(gym.chipLabel)'s Walls") {
                    ForEach(availableWallClimbs, id: \.name) { climb in
                        let goal = selectedClimbs[climb.name]
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(climb.name).font(.subheadline.weight(.semibold))
                                Text(climb.grade).font(.caption).foregroundStyle(Color.muted)
                            }
                            Spacer()
                            if let goal {
                                Button(goal.rawValue) {
                                    selectedClimbs[climb.name] = (goal == .send ? .flash : .send)
                                }
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color.ink)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(goal == .flash ? Color.gold : Color.lime, in: Capsule())
                                .buttonStyle(.plain)

                                Button {
                                    selectedClimbs.removeValue(forKey: climb.name)
                                } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color.muted)
                                }
                                .buttonStyle(.plain)
                            } else {
                                Button("Add") {
                                    selectedClimbs[climb.name] = .send
                                }
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color.sbGreen)
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                Section("Or Add Another Wall Climb") {
                    HStack {
                        TextField("Climb name", text: $customClimbName)
                        TextField("V4", text: $customClimbGrade).frame(width: 50)
                        Button("Add") {
                            let clean = customClimbName.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !clean.isEmpty else { return }
                            selectedClimbs[clean] = .send
                            customClimbName = ""
                        }
                        .font(.caption.weight(.bold))
                    }
                }
            }
            .navigationTitle("New Assignment")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Assign") { saveAssignment() }
                        .fontWeight(.bold)
                        .disabled(selectedClimbs.isEmpty)
                }
            }
            .onAppear {
                selectedGroup = ageGroups.first ?? "U17"
                selectedAthleteHandle = roster.first?.handle ?? ""
            }
        }
    }

    private func saveAssignment() {
        let gradeLookup = Dictionary(uniqueKeysWithValues: availableWallClimbs.map { ($0.name, $0.grade) })
        let items = selectedClimbs.keys.sorted().map { name in
            AssignmentClimbItem(
                routeName: name,
                grade: gradeLookup[name] ?? customClimbGrade,
                goal: selectedClimbs[name] ?? .send
            )
        }
        let targetVal = targetScope == "Whole Team" ? "All" : (targetScope == "Group" ? selectedGroup : selectedAthleteHandle)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        ctx.insert(TrainingAssignment(
            gymName: gym.name,
            title: cleanTitle.isEmpty ? "Wall Assignment (\(items.count) climbs)" : cleanTitle,
            targetScope: targetScope,
            targetValue: targetVal,
            dueDate: Date().addingTimeInterval(Double(dueDays) * 86_400),
            items: items,
            createdBy: coachName
        ))
        try? ctx.save()
        Toast.show("Assigned \(items.count) climbs to \(targetScope == "Whole Team" ? "whole team" : targetVal)")
        dismiss()
    }
}

private struct NewMockCompSheet: View {
    let gym: Gym
    let gymRoutes: [Route]
    let roster: [TeamAthlete]
    let ageGroups: [String]

    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var visibleToFamilies = true
    @State private var boulderCount = 4

    var body: some View {
        NavigationStack {
            Form {
                Section("Mock Comp") {
                    TextField("Title (e.g. Mock Comp #3 — Finals Prep)", text: $title)
                    Stepper("Boulders: \(boulderCount)", value: $boulderCount, in: 2...8)
                    Toggle("Show live standings to athletes & parents", isOn: $visibleToFamilies)
                }
                Section("Groups Included") {
                    Text(ageGroups.joined(separator: " · "))
                        .font(.subheadline)
                        .foregroundStyle(Color.muted)
                }
            }
            .navigationTitle("New Mock Comp")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Start Comp") {
                        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        let boulders: [MockCompBoulder] = (0..<boulderCount).map { i in
                            let r = i < gymRoutes.count ? gymRoutes[i] : nil
                            return MockCompBoulder(
                                code: "M\(i + 1)",
                                routeName: r?.name ?? "Comp Boulder #\(i + 1)",
                                grade: r?.grade ?? "V\(min(8, i + 3))"
                            )
                        }
                        let emptyScores = roster.map { a in
                            MockCompAthleteScore(athleteName: a.fullName, athleteHandle: a.handle, ageGroup: a.ageGroup)
                        }
                        ctx.insert(MockCompEvent(
                            gymName: gym.name,
                            title: clean.isEmpty ? "Practice Mock Comp" : clean,
                            status: "Live",
                            visibleToFamilies: visibleToFamilies,
                            ageGroups: ageGroups,
                            boulders: boulders,
                            scores: emptyScores
                        ))
                        try? ctx.save()
                        Toast.show("Live mock comp started!")
                        dismiss()
                    }
                    .fontWeight(.bold)
                }
            }
        }
    }
}

private struct MockCompSelfScoreSheet: View {
    let comp: MockCompEvent
    let roster: [TeamAthlete]
    let defaultAthlete: TeamAthlete?
    let isCoach: Bool

    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss

    @State private var selectedHandle: String = ""

    private var activeAthlete: TeamAthlete? {
        roster.first { $0.handle.caseInsensitiveCompare(selectedHandle) == .orderedSame } ?? defaultAthlete ?? roster.first
    }

    var body: some View {
        let boulders = comp.boulders
        let scores = comp.scores
        let handle = activeAthlete?.handle ?? ""
        let athleteScore = scores.first { $0.athleteHandle.caseInsensitiveCompare(handle) == .orderedSame }

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if isCoach {
                        Picker("Athlete", selection: $selectedHandle) {
                            ForEach(roster) { a in
                                Text("\(a.fullName) (\(a.ageGroup))").tag(a.handle)
                            }
                        }
                        .pickerStyle(.menu)
                        .card(padding: 12)
                    } else if let a = activeAthlete {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Eyebrow("Self-Scoring Scorecard")
                                Text("\(a.fullName) · \(a.ageGroup)").font(.headline).foregroundStyle(Color.ink)
                            }
                            Spacer()
                            Text("\(athleteScore?.totalPoints(boulders: boulders) ?? 0) pts")
                                .font(.title3.weight(.heavy).monospacedDigit())
                                .foregroundStyle(Color.sbGreen)
                        }
                        .card()
                    }

                    ForEach(boulders) { b in
                        let cur = athleteScore?.boulderScores[b.id] ?? MockCompBoulderScore()
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(b.code)
                                    .font(.caption.weight(.heavy))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.ink, in: Capsule())
                                Text("\(b.routeName) · \(b.grade)")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(Color.ink)
                                Spacer()
                                Text("\(cur.points(for: b)) pts")
                                    .font(.subheadline.weight(.heavy).monospacedDigit())
                                    .foregroundStyle(Color.sbGreen)
                            }

                            HStack(spacing: 8) {
                                Toggle("Zone", isOn: Binding(
                                    get: { cur.zone || cur.top },
                                    set: { val in updateScore(boulderId: b.id) { s in s.zone = val; if val && s.attempts == 0 { s.attempts = 1 } } }
                                ))
                                .toggleStyle(.button)
                                .tint(.sbBlue)

                                Toggle("Top", isOn: Binding(
                                    get: { cur.top },
                                    set: { val in updateScore(boulderId: b.id) { s in s.top = val; if val { s.zone = true; if s.attempts == 0 { s.attempts = 1 } } } }
                                ))
                                .toggleStyle(.button)
                                .tint(.sbGreen)

                                Spacer()

                                Stepper("Tries: \(cur.attempts)", value: Binding(
                                    get: { cur.attempts },
                                    set: { val in updateScore(boulderId: b.id) { s in s.attempts = max(0, val) } }
                                ), in: 0...20)
                                .labelsHidden()
                                Text("\(cur.attempts) \(cur.attempts == 1 ? "try" : "tries")")
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(cur.isFlash ? Color.gold : Color.muted)
                            }
                        }
                        .card()
                    }
                }
                .padding(16)
            }
            .background(Color.paper)
            .navigationTitle(comp.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.fontWeight(.bold)
                }
            }
            .onAppear {
                selectedHandle = defaultAthlete?.handle ?? roster.first?.handle ?? ""
            }
        }
    }

    private func updateScore(boulderId: String, mutate: (inout MockCompBoulderScore) -> Void) {
        guard let athlete = activeAthlete else { return }
        var all = comp.scores
        let idx: Int
        if let existing = all.firstIndex(where: { $0.athleteHandle.caseInsensitiveCompare(athlete.handle) == .orderedSame }) {
            idx = existing
        } else {
            all.append(MockCompAthleteScore(athleteName: athlete.fullName, athleteHandle: athlete.handle, ageGroup: athlete.ageGroup))
            idx = all.count - 1
        }
        var cur = all[idx].boulderScores[boulderId] ?? MockCompBoulderScore()
        mutate(&cur)
        all[idx].boulderScores[boulderId] = cur
        comp.scores = all
        try? ctx.save()
    }
}
