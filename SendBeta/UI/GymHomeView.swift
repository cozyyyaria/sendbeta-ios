import SwiftUI
import SwiftData
import PhotosUI
import MapKit

/// Per-gym home screen:
/// - Sign up / join this climbing gym with your account & set as Home Gym
/// - Gym Blackboard (announcements, resets, setter notes) + Contact Gym
/// - Custom Climbs (annotate wall photos of routes right at this gym)
/// - Per-Gym Leaderboard (tapping any climber opens their full public ClimberProfileView)
/// - Gym Competitions (register, track comp boulders Zone/Top/Flash, live standings)
struct GymHomeView: View {
    let gym: Gym

    enum SectionPage: String, Identifiable, Hashable {
        case customClimbs = "Custom Climbs"
        case leaderboard = "Leaderboard"
        case competitions = "Competitions"
        var id: String { rawValue }
    }

    @Environment(\.modelContext) private var ctx
    @Query private var profiles: [ClimberProfile]
    @Query(sort: \Route.createdAt, order: .reverse) private var allRoutes: [Route]
    @Query(sort: \GymMembership.joinedAt, order: .reverse) private var memberships: [GymMembership]
    @Query(sort: \GymBlackboardPost.createdAt, order: .reverse) private var allPosts: [GymBlackboardPost]
    @Query(sort: \GymCompetition.startDate, order: .reverse) private var allComps: [GymCompetition]

    @State private var leaderboardSort: LeaderboardSort = .points
    @State private var pushed: AppRoute?
    @State private var openedPage: SectionPage?
    @State private var createdRouteToAnnotate: Route?
    @State private var showNewPost = false
    @State private var showContactSheet = false
    @State private var showNewCustomClimb = false
    @State private var showNewComp = false

    private var activeProfile: ClimberProfile? { profiles.first }
    private var membership: GymMembership? {
        memberships.first { $0.gymName.caseInsensitiveCompare(gym.name) == .orderedSame }
    }
    private var isMember: Bool { membership != nil }
    private var isHomeGym: Bool {
        membership?.isHomeGym == true || activeProfile?.homeGymName.caseInsensitiveCompare(gym.name) == .orderedSame
    }

    private var gymRoutes: [Route] {
        allRoutes.filter { $0.gym?.name.caseInsensitiveCompare(gym.name) == .orderedSame }
    }

    private var gymPosts: [GymBlackboardPost] {
        let filtered = allPosts.filter { $0.gymName.caseInsensitiveCompare(gym.name) == .orderedSame }
        return filtered.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            return lhs.createdAt > rhs.createdAt
        }
    }

    private var gymComps: [GymCompetition] {
        allComps.filter { $0.gymName.caseInsensitiveCompare(gym.name) == .orderedSame }
    }

    private var leaderboardEntries: [GymLeaderboardEntry] {
        GymCommunityRoster.leaderboard(
            for: gym,
            userProfile: activeProfile,
            userRoutes: allRoutes,
            userMemberships: memberships,
            sort: leaderboardSort
        )
    }

    private var contact: GymContactInfo { GymContactDirectory.info(for: gym) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                gymHeroCard
                featureCardsGrid
                blackboardSection
                contactPreviewCard
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color.paper)
        .navigationTitle(gym.chipLabel)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { showContactSheet = true } label: {
                    Image(systemName: "phone.bubble")
                }
                .accessibilityLabel("Contact gym")
                Button { pushed = .map(gym: gym) } label: {
                    Image(systemName: "map")
                }
                .accessibilityLabel("View gym on map")
            }
        }
        .navigationDestination(item: $pushed) { $0.view }
        .navigationDestination(item: $openedPage) { page in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch page {
                    case .customClimbs:
                        customClimbsSection
                    case .leaderboard:
                        leaderboardSection
                    case .competitions:
                        competitionsSection
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color.paper)
            .navigationTitle("\(gym.chipLabel) · \(page.rawValue)")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(item: $createdRouteToAnnotate) { route in
                RoutePhotoEditorView(route: route)
            }
        }
        .sheet(isPresented: $showNewPost) {
            NewBlackboardPostSheet(gymName: gym.name, profile: activeProfile)
                .presentationDetents([.medium])
        }
        .sheet(isPresented: $showContactSheet) {
            ContactGymSheet(gym: gym, contact: contact)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showNewCustomClimb) {
            NewCustomClimbSheet(gym: gym, profile: activeProfile) { createdRoute in
                createdRouteToAnnotate = createdRoute
            }
            .presentationDetents([.large])
        }
        .sheet(isPresented: $showNewComp) {
            NewGymCompSheet(gymName: gym.name)
                .presentationDetents([.medium, .large])
        }
    }

    // MARK: - Hero Header & Gym Account Sign-Up

    private var gymHeroCard: some View {
        let openStatus = currentOpenStatus
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Eyebrow(gym.area, color: .lime)
                        if isHomeGym {
                            Text("HOME GYM")
                                .font(.system(size: 9, weight: .heavy))
                                .foregroundStyle(Color.ink)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.lime, in: Capsule())
                        }
                    }
                    Text(gym.name)
                        .font(.system(size: 24, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                    Text(gym.address)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.72))
                }
                Spacer()
                if let openStatus {
                    Text(openStatus.isOpen ? "OPEN" : "CLOSED")
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(openStatus.isOpen ? Color.ink : .white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(openStatus.isOpen ? Color.lime : Color.coral, in: Capsule())
                }
            }

            HStack(spacing: 12) {
                Label("\(leaderboardEntries.count + 42) members", systemImage: "person.2.fill")
                if !gym.dayPass.isEmpty {
                    Label("\(gym.dayPass) pass", systemImage: "ticket.fill")
                }
                if let openStatus {
                    Label(openStatus.detail, systemImage: "clock")
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white.opacity(0.8))

            HStack(spacing: 8) {
                if isMember {
                    Menu {
                        if !isHomeGym {
                            Button { setAsHomeGym() } label: {
                                Label("Set as Home Gym", systemImage: "house.fill")
                            }
                        }
                        Button(role: .destructive) { leaveGym() } label: {
                            Label("Leave Gym", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    } label: {
                        Label("Member ✓", systemImage: "checkmark.seal.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(Color.ink)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.lime, in: Capsule())
                    }
                } else {
                    Button { signUpForGym() } label: {
                        Label("Sign Up at Gym", systemImage: "person.badge.plus")
                    }
                    .buttonStyle(PrimaryButtonStyle(compact: true))
                }

                Button { showContactSheet = true } label: {
                    Label("Contact", systemImage: "envelope.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.white.opacity(0.16), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(18)
        .background(
            ZStack(alignment: .topTrailing) {
                Color.ink
                Circle().fill(Color.lime.opacity(0.16)).frame(width: 190, height: 190).offset(x: 70, y: -70)
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var currentOpenStatus: (isOpen: Bool, detail: String)? {
        guard gym.hoursKnown else { return nil }
        let now = Date()
        let cal = Calendar.current
        let (open, close) = gym.hours(weekday: cal.component(.weekday, from: now))
        let time = Double(cal.component(.hour, from: now)) + Double(cal.component(.minute, from: now)) / 60
        let isOpen = time >= open && time < close
        let detail = isOpen ? "until \(Fmt.hour(close))" : (time < open ? "opens \(Fmt.hour(open))" : "opens tomorrow")
        return (isOpen, detail)
    }

    // MARK: - Feature Button Cards (Custom Climbs, Leaderboard, Competitions, Comp Team)

    private var featureCardsGrid: some View {
        let liveCompCount = gymComps.filter(\.isLive).count
        let topClimberName = leaderboardEntries.first?.profile.displayName.split(separator: " ").first.map(String.init)
        let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

        return VStack(alignment: .leading, spacing: 10) {
            Eyebrow("Explore \(gym.chipLabel)")
            LazyVGrid(columns: columns, spacing: 12) {
                gymFeatureCard(
                    title: "Custom Climbs",
                    subtitle: "Annotate & share routes",
                    badge: "\(gymRoutes.count) \(gymRoutes.count == 1 ? "climb" : "climbs")",
                    icon: "wand.and.stars",
                    accent: .lime
                ) {
                    openedPage = .customClimbs
                }

                gymFeatureCard(
                    title: "Leaderboard",
                    subtitle: topClimberName.map { "#1 \($0) · \(leaderboardEntries.count) ranked" } ?? "Gym rankings & profiles",
                    badge: "\(leaderboardEntries.count) climbers",
                    icon: "trophy.fill",
                    accent: .gold
                ) {
                    openedPage = .leaderboard
                }

                gymFeatureCard(
                    title: "Competitions",
                    subtitle: "Events & live scorecards",
                    badge: liveCompCount > 0 ? "\(liveCompCount) Live" : "\(gymComps.count) \(gymComps.count == 1 ? "comp" : "comps")",
                    icon: "flag.checkered",
                    accent: .coral
                ) {
                    openedPage = .competitions
                }

                gymFeatureCard(
                    title: "Comp Team",
                    subtitle: "Coaches, dues & rosters",
                    badge: "Team Hub",
                    icon: "person.3.sequence.fill",
                    accent: .sbBlue
                ) {
                    pushed = .compTeam(gym)
                }
            }
        }
    }

    private func gymFeatureCard(
        title: String,
        subtitle: String,
        badge: String,
        icon: String,
        accent: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    Image(systemName: icon)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(Color.ink)
                        .frame(width: 40, height: 40)
                        .background(accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.muted)
                        .padding(.top, 4)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.headline.weight(.heavy))
                        .foregroundStyle(Color.ink)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(Color.muted)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)

                Text(badge)
                    .font(.caption2.weight(.heavy))
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(accent.opacity(0.32), in: Capsule())
            }
            .frame(maxWidth: .infinity, minHeight: 138, alignment: .leading)
            .card(padding: 14)
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 1. Gym Blackboard

    private var blackboardSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Gym blackboard")
                    Text("Updates & setter board").font(.headline).foregroundStyle(Color.ink)
                }
                Spacer()
                Button { showNewPost = true } label: {
                    Label("Post", systemImage: "square.and.pencil")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.ink)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.lime, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            // Chalkboard-inspired dark slate card
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: "pin.fill").foregroundStyle(Color.lime)
                    Text("\(gym.chipLabel.uppercased()) BLACKBOARD")
                        .font(.caption.weight(.heavy))
                        .tracking(1.4)
                        .foregroundStyle(Color.lime)
                    Spacer()
                    Text("\(gymPosts.count) \(gymPosts.count == 1 ? "note" : "notes")")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.6))
                }

                if gymPosts.isEmpty {
                    Text("No notices pinned on \(gym.chipLabel)'s blackboard yet. Post a reset alert, partner callout, or beta note!")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.vertical, 8)
                } else {
                    ForEach(gymPosts) { post in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Text(post.category.uppercased())
                                    .font(.system(size: 9, weight: .heavy))
                                    .foregroundStyle(Color.ink)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(categoryColor(post.category), in: Capsule())
                                if post.isPinned {
                                    Label("Pinned", systemImage: "pin.fill")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(Color.lime)
                                }
                                Spacer()
                                Text(Fmt.shortDate(post.createdAt))
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.55))
                            }
                            Text(post.title)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                            Text(post.body)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.8))
                            Text("— \(post.authorName) (@\(post.authorHandle))")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.55))
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
            }
            .padding(16)
            .background(Color(hex: 0x1D2622), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Color.lime.opacity(0.25), lineWidth: 1.5))
        }
    }

    private func categoryColor(_ cat: String) -> Color {
        switch cat {
        case "Reset": .lime
        case "Comp": .gold
        case "Setter Note": .sbBlue
        case "Hours": .coral
        default: .violet
        }
    }

    private var contactPreviewCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Contact gym")
                    Text("Hours, phone & directions").font(.headline).foregroundStyle(Color.ink)
                }
                Spacer()
                Button("All info") { showContactSheet = true }
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.sbGreen)
            }
            Text(gym.types).font(.caption).foregroundStyle(Color.muted)
            HStack(spacing: 8) {
                if !contact.phone.isEmpty,
                   let tel = URL(string: "tel:\(contact.phone.filter { "+0123456789".contains($0) })") {
                    Link(destination: tel) {
                        Label("Call", systemImage: "phone.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.ink)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(Color.paper, in: Capsule())
                    }
                }
                if let url = URL(string: contact.website), !contact.website.isEmpty {
                    Link(destination: url) {
                        Label("Website", systemImage: "safari.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.ink)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(Color.paper, in: Capsule())
                    }
                }
                Button { openDirections() } label: {
                    Label("Directions", systemImage: "map.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color.ink, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .card()
    }

    // MARK: - 2. Custom Climbs (Photo Route Annotations per Gym)

    private var customClimbsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Community wall")
                    Text("Custom climbs at \(gym.chipLabel)").font(.headline).foregroundStyle(Color.ink)
                }
                Spacer()
                Button { showNewCustomClimb = true } label: {
                    Label("Annotate", systemImage: "wand.and.stars")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.ink)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.lime, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if gymRoutes.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.largeTitle)
                        .foregroundStyle(Color.muted)
                    Text("No climbs at \(gym.chipLabel) yet")
                        .font(.headline)
                        .foregroundStyle(Color.ink)
                    Text("Snap a wall photo, use the Magic Wand to outline holds (Start, Hand, Foot, Finish), and share custom problems with gym members.")
                        .font(.caption)
                        .foregroundStyle(Color.muted)
                        .multilineTextAlignment(.center)
                    Button { showNewCustomClimb = true } label: {
                        Label("Create & Annotate Custom Climb", systemImage: "plus")
                    }
                    .buttonStyle(PrimaryButtonStyle(compact: true))
                }
                .frame(maxWidth: .infinity)
                .card()
            } else {
                ForEach(gymRoutes) { route in
                    GymCustomClimbCard(route: route)
                }
            }
        }
    }

    // MARK: - 3. Per-Gym Leaderboard

    private var leaderboardSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Gym rankings")
                    Text("\(gym.chipLabel) Leaderboard").font(.headline).foregroundStyle(Color.ink)
                }
                Spacer()
                Text("Tap climber for profile")
                    .font(.caption2)
                    .foregroundStyle(Color.muted)
            }

            if !isMember {
                HStack(spacing: 10) {
                    Image(systemName: "trophy.fill").foregroundStyle(Color.gold)
                    Text("Sign up at \(gym.chipLabel) with your account to appear on this leaderboard.")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.ink)
                    Spacer()
                    Button("Sign Up") { signUpForGym() }
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.lime, in: Capsule())
                }
                .card(padding: 12)
            }

            Picker("Sort", selection: $leaderboardSort) {
                ForEach(LeaderboardSort.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            VStack(spacing: 10) {
                ForEach(leaderboardEntries) { entry in
                    NavigationLink(value: AppRoute.profile(entry.profile.isCurrentUser ? nil : entry.profile)) {
                        leaderboardRow(entry)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func leaderboardRow(_ entry: GymLeaderboardEntry) -> some View {
        let p = entry.profile
        let stats = p.stats
        let rankColor: Color = switch entry.rank {
        case 1: .gold
        case 2: Color(hex: 0xC0C7CE)
        case 3: Color(hex: 0xD48B57)
        default: .paper
        }

        return HStack(spacing: 12) {
            Text("#\(entry.rank)")
                .font(.caption.weight(.heavy).monospacedDigit())
                .foregroundStyle(Color.ink)
                .frame(width: 30, height: 30)
                .background(rankColor, in: Circle())

            Text(p.initials)
                .font(.subheadline.weight(.heavy))
                .foregroundStyle(Color.ink)
                .frame(width: 40, height: 40)
                .background(Color(hex: p.avatarHex), in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(p.displayName)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Color.ink)
                        .lineLimit(1)
                    if p.isCurrentUser {
                        Text("YOU")
                            .font(.system(size: 9, weight: .heavy))
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.lime, in: Capsule())
                    }
                }
                Text("@\(p.handle) · \(stats.climbsSent) sends · \(Int(stats.flashRate.rounded()))% flash")
                    .font(.caption)
                    .foregroundStyle(Color.muted)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 3) {
                Text(primaryMetric(for: stats))
                    .font(.subheadline.weight(.heavy).monospacedDigit())
                    .foregroundStyle(Color.ink)
                Text("Best \(stats.hardestSent)")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color.sbGreen)
            }

            Image(systemName: "chevron.right")
                .font(.caption2.weight(.bold))
                .foregroundStyle(Color.muted)
        }
        .padding(12)
        .background(p.isCurrentUser ? Color.lime.opacity(0.18) : Color.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(p.isCurrentUser ? Color.limeDark : Color.line, lineWidth: p.isCurrentUser ? 1.5 : 1)
        )
    }

    private func primaryMetric(for stats: ClimberStatsReport) -> String {
        switch leaderboardSort {
        case .points: "\(stats.leaderboardPoints) pts"
        case .sends: "\(stats.climbsSent) sends"
        case .hardest: stats.hardestSent
        case .flashRate: "\(Int(stats.flashRate.rounded()))%"
        }
    }

    // MARK: - 4. Competitions

    private var competitionsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Events & leagues")
                    Text("Gym Competitions").font(.headline).foregroundStyle(Color.ink)
                }
                Spacer()
                Button { showNewComp = true } label: {
                    Label("New Comp", systemImage: "plus")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.ink)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.lime, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if gymComps.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "trophy")
                        .font(.largeTitle)
                        .foregroundStyle(Color.muted)
                    Text("No active competitions at \(gym.chipLabel)")
                        .font(.headline)
                        .foregroundStyle(Color.ink)
                    Text("Create a boulder scramble or flash challenge with your gym crew.")
                        .font(.caption)
                        .foregroundStyle(Color.muted)
                        .multilineTextAlignment(.center)
                    Button("Host a Mini Comp") { showNewComp = true }
                        .buttonStyle(PrimaryButtonStyle(compact: true))
                }
                .frame(maxWidth: .infinity)
                .card()
            } else {
                ForEach(gymComps) { comp in
                    GymCompetitionCard(
                        comp: comp,
                        leaderboard: leaderboardEntries
                    )
                }
            }
        }
    }

    // MARK: - Actions

    private func signUpForGym() {
        guard !isMember else { return }
        let name = activeProfile?.displayName ?? "Ariana"
        let handle = activeProfile?.handle ?? "cozyyyaria"
        let makeHome = memberships.isEmpty
        ctx.insert(GymMembership(
            gymName: gym.name,
            memberHandle: handle,
            memberDisplayName: name,
            isHomeGym: makeHome
        ))
        if makeHome, let p = activeProfile {
            p.homeGymName = gym.name
        }
        try? ctx.save()
        Toast.show("Signed up at \(gym.name) ✓")
    }

    private func setAsHomeGym() {
        for m in memberships {
            m.isHomeGym = m.gymName.caseInsensitiveCompare(gym.name) == .orderedSame
        }
        if let p = activeProfile {
            p.homeGymName = gym.name
            p.homeLat = gym.lat
            p.homeLon = gym.lon
            p.updatedAt = .now
        }
        try? ctx.save()
        Toast.show("\(gym.chipLabel) set as Home Gym")
    }

    private func leaveGym() {
        for m in memberships where m.gymName.caseInsensitiveCompare(gym.name) == .orderedSame {
            ctx.delete(m)
        }
        try? ctx.save()
        Toast.show("Left \(gym.chipLabel)")
    }

    private func openDirections() {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: gym.coordinate))
        item.name = gym.name
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDefault])
    }
}

// MARK: - Custom Climb Card

private struct GymCustomClimbCard: View {
    let route: Route

    @Environment(\.modelContext) private var ctx
    @State private var photo: UIImage?

    private var payload: RouteBetaPayload { RouteBetaPayload.decode(route.betaSequenceJSON) }
    private var marks: [RouteMark] { RouteMarks.fromJSON(route.photoMarks) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if route.photoFileName != nil {
                NavigationLink(value: AppRoute.routeDetail(route)) {
                    RoutePhotoCanvas(
                        image: photo,
                        marks: marks,
                        betaPayload: payload,
                        compact: true,
                        dimBackground: !payload.holds.filter(\.inActiveRoute).isEmpty
                    )
                    .frame(height: 190)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(route.name).font(.headline).foregroundStyle(Color.ink)
                        if route.isCustomGymClimb {
                            Text("CUSTOM")
                                .font(.system(size: 9, weight: .heavy))
                                .foregroundStyle(Color.ink)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.lime, in: Capsule())
                        }
                    }
                    let setter = route.setterHandle.isEmpty ? "Gym climb" : "Set by @\(route.setterHandle)"
                    let holdCount = payload.holds.filter(\.inActiveRoute).count
                    Text("\(setter) · \(holdCount) \(holdCount == 1 ? "hold" : "holds") outlined")
                        .font(.caption)
                        .foregroundStyle(Color.muted)
                }
                Spacer()
                GradeBadge(grade: route.grade, color: route.color)
            }

            HStack(spacing: 8) {
                NavigationLink(value: AppRoute.routeDetail(route)) {
                    Text("Open Climb")
                }
                .buttonStyle(OutlineButtonStyle(compact: true))

                if route.photoFileName != nil {
                    NavigationLink(value: AppRoute.photoEditor(route)) {
                        Label("Annotate", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(PrimaryButtonStyle(compact: true))
                } else {
                    Button {
                        DataStore.logQuickTick(on: route, outcome: .send, in: ctx)
                    } label: {
                        Label("Log Send", systemImage: "checkmark")
                    }
                    .buttonStyle(PrimaryButtonStyle(compact: true))
                }
            }
        }
        .card()
        .task(id: route.photoFileName) {
            photo = await MediaFiles.loadPhoto(route.photoFileName, maxPixel: 720)?.normalizedUpImage()
        }
    }
}

// MARK: - Competition Card

private struct GymCompetitionCard: View {
    let comp: GymCompetition
    let leaderboard: [GymLeaderboardEntry]

    @Environment(\.modelContext) private var ctx
    @State private var expanded = true

    var body: some View {
        let problems = comp.problems

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(comp.statusLabel.uppercased())
                            .font(.system(size: 9, weight: .heavy))
                            .foregroundStyle(comp.isLive ? Color.ink : .white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(comp.isLive ? Color.lime : Color.ink, in: Capsule())
                        Text(comp.format)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color.muted)
                    }
                    Text(comp.title).font(.title3.weight(.heavy)).foregroundStyle(Color.ink)
                    Text(comp.subtitle).font(.caption).foregroundStyle(Color.muted)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(Fmt.shortDate(comp.startDate)) – \(Fmt.shortDate(comp.endDate))")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.muted)
                    if comp.isJoined {
                        Text("\(comp.userScore) pts")
                            .font(.headline.weight(.heavy).monospacedDigit())
                            .foregroundStyle(Color.sbGreen)
                    }
                }
            }

            Text(comp.rules)
                .font(.caption)
                .foregroundStyle(Color.ink.opacity(0.8))

            HStack(spacing: 10) {
                Button {
                    comp.isJoined.toggle()
                    try? ctx.save()
                    Toast.show(comp.isJoined ? "Registered for \(comp.title) ✓" : "Withdrew from \(comp.title)")
                } label: {
                    Label(comp.isJoined ? "Registered ✓" : "Join Competition",
                          systemImage: comp.isJoined ? "checkmark.circle.fill" : "flag.checkered")
                }
                .buttonStyle(comp.isJoined ? AnyButtonStyle(OutlineButtonStyle(compact: true)) : AnyButtonStyle(PrimaryButtonStyle(compact: true)))

                if comp.isJoined && !problems.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
                    } label: {
                        Text(expanded ? "Hide Card" : "Scorecard")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(Color.paper, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            if comp.isJoined && expanded && !problems.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Eyebrow("Comp Scorecard · Tap to cycle Zone / Top / Flash")
                        Spacer()
                    }
                    ForEach(problems) { problem in
                        Button {
                            cycleOutcome(for: problem)
                        } label: {
                            HStack(spacing: 10) {
                                Text(problem.code)
                                    .font(.caption.weight(.heavy).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .frame(width: 30, height: 30)
                                    .background(Color.ink, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(problem.name)
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(Color.ink)
                                    Text("\(problem.grade) · Top \(problem.topPoints)pts (+\(problem.flashBonus)⚡)")
                                        .font(.caption2)
                                        .foregroundStyle(Color.muted)
                                }
                                Spacer()
                                Text(outcomeLabel(problem.outcome))
                                    .font(.caption.weight(.heavy))
                                    .foregroundStyle(outcomeTextColor(problem.outcome))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(outcomeFill(problem.outcome), in: Capsule())
                            }
                            .padding(8)
                            .background(Color.paper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Mini Comp Standings
            if !leaderboard.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Eyebrow("Top Comp Standings")
                    ForEach(Array(leaderboard.prefix(3))) { entry in
                        let pts = entry.profile.isCurrentUser ? comp.userScore : max(120, entry.profile.stats.leaderboardPoints / 3)
                        NavigationLink(value: AppRoute.profile(entry.profile.isCurrentUser ? nil : entry.profile)) {
                            HStack {
                                Text("#\(entry.rank)")
                                    .font(.caption.weight(.heavy))
                                    .foregroundStyle(Color.muted)
                                    .frame(width: 24, alignment: .leading)
                                Text(entry.profile.displayName)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(Color.ink)
                                Spacer()
                                Text("\(pts) pts")
                                    .font(.caption.weight(.heavy).monospacedDigit())
                                    .foregroundStyle(Color.sbGreen)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .card()
    }

    private func cycleOutcome(for problem: CompProblem) {
        var list = comp.problems
        if let idx = list.firstIndex(where: { $0.id == problem.id }) {
            list[idx].outcome = list[idx].outcome.next
            comp.problems = list
            try? ctx.save()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    private func outcomeLabel(_ o: CompProblemOutcome) -> String {
        switch o {
        case .none: "Tap"
        case .zone: "Zone"
        case .top: "Top ✓"
        case .flash: "Flash ⚡"
        }
    }

    private func outcomeFill(_ o: CompProblemOutcome) -> Color {
        switch o {
        case .none: .white
        case .zone: .sbBlue.opacity(0.45)
        case .top: .lime
        case .flash: .gold
        }
    }

    private func outcomeTextColor(_ o: CompProblemOutcome) -> Color {
        o == .none ? .muted : .ink
    }
}

/// Type-erased button style helper so we can toggle Primary/Outline cleanly.
private struct AnyButtonStyle: ButtonStyle {
    private let builder: (Configuration) -> AnyView
    init<S: ButtonStyle>(_ style: S) {
        builder = { AnyView(style.makeBody(configuration: $0)) }
    }
    func makeBody(configuration: Configuration) -> some View { builder(configuration) }
}

// MARK: - Sheets (Blackboard Post, Contact Gym, Custom Climb, New Comp)

private struct NewBlackboardPostSheet: View {
    let gymName: String
    let profile: ClimberProfile?

    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss

    @State private var category = "Announcement"
    @State private var title = ""
    @State private var messageBody = ""
    @State private var isPinned = false

    private let categories = ["Announcement", "Reset", "Setter Note", "Comp", "Hours"]

    var body: some View {
        NavigationStack {
            Form {
                Section("Notice Type") {
                    Picker("Category", selection: $category) {
                        ForEach(categories, id: \.self) { Text($0).tag($0) }
                    }
                    Toggle("Pin to top of blackboard", isOn: $isPinned)
                }
                Section("Message") {
                    TextField("Headline (e.g. Cave wall reset Friday)", text: $title)
                    TextField("Details for gym climbers…", text: $messageBody, axis: .vertical)
                        .lineLimit(3...6)
                }
            }
            .navigationTitle("Post to Blackboard")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Post") {
                        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        let b = messageBody.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !t.isEmpty else { return }
                        ctx.insert(GymBlackboardPost(
                            gymName: gymName,
                            authorName: profile?.displayName ?? "Ariana",
                            authorHandle: profile?.handle ?? "cozyyyaria",
                            category: category,
                            title: t,
                            body: b.isEmpty ? t : b,
                            isPinned: isPinned
                        ))
                        try? ctx.save()
                        Toast.show("Posted to \(gymName) blackboard")
                        dismiss()
                    }
                    .fontWeight(.bold)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

private struct ContactGymSheet: View {
    let gym: Gym
    let contact: GymContactInfo

    @Environment(\.dismiss) private var dismiss
    @State private var inquiryText = ""

    private let weekdays = [(2, "Mon"), (3, "Tue"), (4, "Wed"), (5, "Thu"), (6, "Fri"), (7, "Sat"), (1, "Sun")]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        Eyebrow("Location & Info")
                        Text(gym.name).font(.title3.weight(.heavy)).foregroundStyle(Color.ink)
                        Text(gym.address).font(.subheadline).foregroundStyle(Color.muted)
                        if !gym.dayPass.isEmpty {
                            Text("\(gym.types) · \(gym.dayPass) day pass")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.ink)
                        }
                    }
                    .card()

                    VStack(alignment: .leading, spacing: 10) {
                        Eyebrow("Direct Contact")
                        if !contact.phone.isEmpty,
                           let tel = URL(string: "tel:\(contact.phone.filter { "+0123456789".contains($0) })") {
                            Link(destination: tel) {
                                contactRow(icon: "phone.fill", label: "Phone", value: contact.phone)
                            }
                            Divider()
                        }
                        if !contact.email.isEmpty, let mail = URL(string: "mailto:\(contact.email)") {
                            Link(destination: mail) {
                                contactRow(icon: "envelope.fill", label: "Email", value: contact.email)
                            }
                            Divider()
                        }
                        if !contact.website.isEmpty, let url = URL(string: contact.website) {
                            Link(destination: url) {
                                contactRow(icon: "safari.fill", label: "Website", value: contact.website.replacingOccurrences(of: "https://", with: ""))
                            }
                            Divider()
                        }
                        if !contact.instagram.isEmpty {
                            contactRow(icon: "camera.fill", label: "Instagram", value: contact.instagram)
                        }
                    }
                    .card()

                    if gym.hoursKnown {
                        VStack(alignment: .leading, spacing: 8) {
                            Eyebrow("Opening Hours")
                            ForEach(weekdays, id: \.0) { dayNum, name in
                                let (open, close) = gym.hours(weekday: dayNum)
                                HStack {
                                    Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
                                    Spacer()
                                    Text("\(Fmt.hour(open)) – \(Fmt.hour(close))")
                                        .font(.subheadline)
                                        .foregroundStyle(Color.muted)
                                }
                            }
                        }
                        .card()
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Eyebrow("Message \(gym.chipLabel)")
                        TextField("Ask about resets, lost & found, memberships, or events…", text: $inquiryText, axis: .vertical)
                            .lineLimit(3...5)
                            .padding(10)
                            .background(Color.paper, in: RoundedRectangle(cornerRadius: 12))
                        Button("Send Message") {
                            guard !inquiryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                            inquiryText = ""
                            Toast.show("Message sent to \(gym.chipLabel)")
                            dismiss()
                        }
                        .buttonStyle(PrimaryButtonStyle(compact: true))
                        .disabled(inquiryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .card()
                }
                .padding(16)
            }
            .background(Color.paper)
            .navigationTitle("Contact Gym")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func contactRow(icon: String, label: String, value: String) -> some View {
        HStack {
            Image(systemName: icon)
                .foregroundStyle(Color.sbGreen)
                .frame(width: 24)
            Text(label).font(.subheadline).foregroundStyle(Color.muted)
            Spacer()
            Text(value).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
        }
    }
}

private struct NewCustomClimbSheet: View {
    let gym: Gym
    let profile: ClimberProfile?
    var onCreated: (Route) -> Void

    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var grade = "V4"
    @State private var selectedTags: Set<String> = ["Overhang"]
    @State private var notes = ""
    @State private var pickedItem: PhotosPickerItem?
    @State private var pickedImage: UIImage?
    @State private var showCamera = false
    @State private var autoDetect = true
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Wall Photo") {
                    if let pickedImage {
                        Image(uiImage: pickedImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 220)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    HStack(spacing: 12) {
                        PhotosPicker(selection: $pickedItem, matching: .images) {
                            Label(pickedImage == nil ? "Pick Wall Photo" : "Change Photo", systemImage: "photo")
                        }
                        if CameraPicker.isAvailable {
                            Spacer()
                            Button { showCamera = true } label: {
                                Label("Camera", systemImage: "camera")
                            }
                        }
                    }
                    Toggle("Auto-outline holds before opening editor", isOn: $autoDetect)
                }

                Section("Custom Climb Details") {
                    TextField("Climb name (e.g. Spray Wall Pinch Line)", text: $name)
                    Picker("Grade", selection: $grade) {
                        ForEach(Grades.vGrades, id: \.self) { Text($0).tag($0) }
                    }
                    TextField("Setter beta / rules (e.g. feet follow hands)", text: $notes, axis: .vertical)
                        .lineLimit(2...4)
                }

                Section("Style Tags") {
                    FlowLayout(spacing: 8) {
                        ForEach(RouteStyle.styleTags, id: \.self) { tag in
                            Button {
                                if selectedTags.contains(tag) { selectedTags.remove(tag) } else { selectedTags.insert(tag) }
                            } label: {
                                ChipLabel(text: tag, selected: selectedTags.contains(tag))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("New Custom Climb")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Creating…" : "Annotate") {
                        Task { await createClimb() }
                    }
                    .fontWeight(.bold)
                    .disabled(saving || pickedImage == nil)
                }
            }
            .onChange(of: pickedItem) { _, item in
                Task {
                    if let data = try? await item?.loadTransferable(type: Data.self),
                       let ui = UIImage(data: data) {
                        pickedImage = ui.normalizedUpImage()
                    }
                }
            }
            .fullScreenCover(isPresented: $showCamera) {
                CameraPicker(mode: .photo, onPhoto: { img in
                    pickedImage = img.normalizedUpImage()
                })
                .ignoresSafeArea()
            }
        }
    }

    private func createClimb() async {
        guard let pickedImage else { return }
        saving = true
        defer { saving = false }

        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let route = Route(
            name: cleanName.isEmpty ? "Custom \(grade) Climb" : cleanName,
            gym: gym,
            grade: grade,
            tags: selectedTags.sorted().joined(separator: ","),
            rating: 4,
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
            isCustomGymClimb: true,
            setterHandle: profile?.handle ?? "cozyyyaria",
            setterName: profile?.displayName ?? "Ariana"
        )
        ctx.insert(route)
        try? ctx.save()

        if autoDetect {
            _ = await DataStore.setPhotoWithAutoDetect(pickedImage, on: route, in: ctx)
        } else {
            _ = await DataStore.setPhoto(pickedImage, on: route, in: ctx)
        }

        dismiss()
        onCreated(route)
    }
}

private struct NewGymCompSheet: View {
    let gymName: String
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var format = "Redpoint Scramble"
    @State private var durationDays = 14
    @State private var rules = "Log Zones, Tops, and Flashes on all featured boulders. Flash adds +25 bonus points."

    private let formats = ["Redpoint Scramble", "Flash Fest", "Monthly League"]

    var body: some View {
        NavigationStack {
            Form {
                Section("Competition Info") {
                    TextField("Title (e.g. Friday Night Throwdown)", text: $title)
                    Picker("Format", selection: $format) {
                        ForEach(formats, id: \.self) { Text($0).tag($0) }
                    }
                    Stepper("Duration: \(durationDays) days", value: $durationDays, in: 1...60)
                }
                Section("Rules") {
                    TextField("Rules", text: $rules, axis: .vertical)
                        .lineLimit(2...5)
                }
            }
            .navigationTitle("New Competition")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !clean.isEmpty else { return }
                        let now = Date()
                        let starterProblems = [
                            CompProblem(code: "C1", name: "Boulder #1", grade: "V2", zonePoints: 40, topPoints: 100, flashBonus: 25),
                            CompProblem(code: "C2", name: "Boulder #2", grade: "V4", zonePoints: 80, topPoints: 200, flashBonus: 25),
                            CompProblem(code: "C3", name: "Boulder #3", grade: "V5", zonePoints: 100, topPoints: 260, flashBonus: 25),
                            CompProblem(code: "C4", name: "Boulder #4", grade: "V6", zonePoints: 130, topPoints: 340, flashBonus: 25),
                        ]
                        ctx.insert(GymCompetition(
                            gymName: gymName,
                            title: clean,
                            subtitle: "\(format) · \(gymName)",
                            format: format,
                            startDate: now,
                            endDate: now.addingTimeInterval(Double(durationDays) * 86_400),
                            rules: rules,
                            isJoined: true,
                            problems: starterProblems
                        ))
                        try? ctx.save()
                        Toast.show("Created \(clean)")
                        dismiss()
                    }
                    .fontWeight(.bold)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
