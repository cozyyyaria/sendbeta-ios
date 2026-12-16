import SwiftUI
import SwiftData

enum AppTab: Hashable {
    case home, routes, capture, training, social, gyms
}

/// Shared navigation state (which tab is showing), so screens can switch tabs.
@Observable
final class AppNavigation {
    var tab: AppTab = .home
}

/// Every screen that can be pushed onto a tab's navigation stack.
enum AppRoute: Hashable {
    case routeDetail(Route)
    case capture(Route?)
    case analyzerNew(URL, source: String, route: Route?)
    case analyzerSaved(Attempt)
    case analyzerAt(Attempt, ms: Int)
    case photoEditor(Route)
    case map(gym: Gym?)
    case compare(Route)
    case sessions
    case stats(StatKind)
    case wallScanner
    case wallScannerForRoute(Route)
    case gymHome(Gym)
    case compTeam(Gym)
    case profile(ClimberProfileSnapshot?)
    case about

    @MainActor @ViewBuilder
    var view: some View {
        switch self {
        case .routeDetail(let route):
            RouteDetailView(route: route)
        case .capture(let route):
            CaptureView(route: route)
        case .analyzerNew(let url, let source, let route):
            AnalyzerView(savedAttempt: nil, videoURL: url, source: source, route: route)
        case .analyzerSaved(let attempt):
            AnalyzerView(savedAttempt: attempt, videoURL: nil, source: nil, route: attempt.route)
        case .analyzerAt(let attempt, let ms):
            AnalyzerView(savedAttempt: attempt, videoURL: nil, source: nil, route: attempt.route, startAtMs: ms)
        case .photoEditor(let route):
            RoutePhotoEditorView(route: route)
        case .map(let gym):
            GymsMapView(focusGym: gym)
        case .compare(let route):
            CompareView(route: route)
        case .sessions:
            SessionsView()
        case .stats(let kind):
            StatListView(kind: kind)
        case .wallScanner:
            WallScannerView()
        case .wallScannerForRoute(let route):
            WallScannerView(targetRoute: route)
        case .gymHome(let gym):
            GymHomeView(gym: gym)
        case .compTeam(let gym):
            CompTeamHubView(gym: gym)
        case .profile(let snapshot):
            ClimberProfileView(snapshot: snapshot)
        case .about:
            AboutView()
        }
    }
}

extension View {
    func appDestinations() -> some View {
        navigationDestination(for: AppRoute.self) { $0.view }
    }
}

struct RootView: View {
    @Environment(\.modelContext) private var ctx
    @State private var nav = AppNavigation()
    @State private var auth = AuthManager()
    @State private var showSplash = true

    var body: some View {
        Group {
            if auth.isSignedIn {
                TabView(selection: $nav.tab) {
                    NavigationStack { HomeView().appDestinations() }
                        .tabItem { Label("Home", systemImage: "house.fill") }
                        .tag(AppTab.home)

                    NavigationStack { RoutesView().appDestinations() }
                        .tabItem { Label("Routes", systemImage: "figure.climbing") }
                        .tag(AppTab.routes)

                    NavigationStack { CaptureView(route: nil).appDestinations() }
                        .tabItem { Label("Capture", systemImage: "video.fill") }
                        .tag(AppTab.capture)

                    NavigationStack { TrainingView().appDestinations() }
                        .tabItem { Label("Training", systemImage: "timer") }
                        .tag(AppTab.training)

                    NavigationStack { SocialFeedView().appDestinations() }
                        .tabItem { Label("Community", systemImage: "person.2.fill") }
                        .tag(AppTab.social)

                    NavigationStack { GymsMapView(focusGym: nil).appDestinations() }
                        .tabItem { Label("Gyms", systemImage: "map.fill") }
                        .tag(AppTab.gyms)
                }
                .tint(.ink)
            } else {
                AuthView()
            }
        }
        .environment(nav)
        .environment(auth)
        .overlay { ToastOverlay() }
        .overlay {
            if showSplash {
                SplashView().transition(.opacity)
            }
        }
        .task {
            SeedData.seedIfNeeded(ctx)
            if let user = auth.currentUser {
                auth.syncToSwiftData(user, in: ctx)
            }
            try? await Task.sleep(for: .seconds(1.5)) // 1.5 second splash, like the Android app
            withAnimation(.easeOut(duration: 0.4)) { showSplash = false }
        }
    }
}

struct SplashView: View {
    var body: some View {
        ZStack {
            Color.ink.ignoresSafeArea()
            RadialGradient(colors: [Color.lime.opacity(0.28), .clear], center: .center, startRadius: 10, endRadius: 320)
                .ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: "triangle.fill")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(Color.ink)
                    .frame(width: 84, height: 84)
                    .background(Color.lime, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                Text("SendBeta")
                    .font(.system(size: 30, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                Text("Climb smarter beta.")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color.lime)
                Text("Analyze every move. Send with intention.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
                ProgressView().tint(.lime).padding(.top, 12)
            }
            VStack {
                Spacer()
                Text("VERSION 1.0.0")
                    .font(.caption2.weight(.bold))
                    .tracking(2)
                    .foregroundStyle(.white.opacity(0.45))
                    .padding(.bottom, 24)
            }
        }
    }
}
