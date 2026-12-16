import SwiftUI
import SwiftData
import MapKit

enum SendVisibility: String, CaseIterable, Identifiable, Codable, Sendable {
    case `private` = "Private"
    case friends = "Friends"
    case `public` = "Public"
    var id: String { rawValue }
}

struct SendFeedPost: Identifiable, Codable, Sendable {
    var id: String = UUID().uuidString
    var authorName: String
    var authorHandle: String
    var routeName: String
    var grade: String
    var gymName: String
    var city: String
    var visibility: SendVisibility
    var askForBetaAdvice: Bool
    var caption: String
    var kudosCount: Int = 0
    var comments: [TimestampedBetaComment] = []
}

struct TimestampedBetaComment: Identifiable, Codable, Sendable {
    var id: String = UUID().uuidString
    var authorHandle: String
    var timestampSec: Double?
    var text: String
}

/// Searches real nearby climbing gyms for ANY user home city via Apple MapKit (zero extra API keys).
enum NearbyGymSearch {
    static func searchGyms(near city: String) async -> [MKMapItem] {
        let trimmed = city.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = "climbing gym \(trimmed)"
        let search = MKLocalSearch(request: req)
        return (try? await search.start().mapItems) ?? []
    }

    static func searchFoundGyms(near city: String, skipping saved: [CLLocation] = []) async -> [FoundGym] {
        let items = await searchGyms(near: city)
        var seen = Set<String>()
        var result: [FoundGym] = []
        for item in items {
            guard let name = item.name, GymFinder.looksLikeClimbing(name) else { continue }
            let coordinate = item.placemark.coordinate
            let place = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            if saved.contains(where: { $0.distance(from: place) < 150 }) { continue }
            let id = "\(name.lowercased())|\(Int(coordinate.latitude * 2000))|\(Int(coordinate.longitude * 2000))"
            guard seen.insert(id).inserted else { continue }
            let p = item.placemark
            let street = [p.subThoroughfare, p.thoroughfare].compactMap { $0 }.joined(separator: " ")
            let address = [street, p.locality ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")
            result.append(FoundGym(
                id: id,
                name: name,
                coordinate: coordinate,
                address: address.isEmpty ? (p.title ?? "") : address,
                area: p.subLocality ?? p.locality ?? city,
                phone: item.phoneNumber,
                url: item.url
            ))
        }
        return result
    }
}

/// Friends & Public Send Feed + Timestamped Beta Advice.
/// Ready to sync with Firebase project `gen-lang-client-0527818216` (`users`, `publicProfiles`, `posts`,
/// and `posts/{id}/comments`) once `firebase-ios-sdk` (`FirebaseAuth`, `FirebaseFirestore`) is added via Xcode SPM.
struct SocialFeedView: View {
    @Query private var profiles: [ClimberProfile]
    @Query(sort: \Gym.sortOrder) private var gyms: [Gym]
    @Query private var memberships: [GymMembership]
    @State private var visibility: SendVisibility = .public
    @State private var askBeta = true
    @State private var routeName = ""
    @State private var grade = "V4"
    @State private var caption = ""
    @State private var posts: [SendFeedPost] = []
    @State private var replyDraft: [String: String] = [:]
    @State private var replyTimestampDraft: [String: String] = [:]

    private var activeProfile: ClimberProfile? { profiles.first }
    private var authorHandle: String { activeProfile?.handle ?? "cozyyyaria" }
    private var authorName: String { activeProfile?.displayName ?? "You" }
    private var homeGymName: String { activeProfile?.homeGymName ?? "Home Gym" }
    private var homeCity: String { activeProfile?.homeCity ?? "Toronto, ON" }
    private var homeGym: Gym? {
        if let name = memberships.first(where: \.isHomeGym)?.gymName ?? activeProfile?.homeGymName,
           let g = gyms.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            return g
        }
        return gyms.first
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                // Quick shortcuts to Home Gym Hub & Public Climber Profile
                HStack(spacing: 10) {
                    if let homeGym {
                        NavigationLink(value: AppRoute.gymHome(homeGym)) {
                            VStack(alignment: .leading, spacing: 4) {
                                Label("Gym Home", systemImage: "building.2.fill")
                                    .font(.caption.weight(.heavy))
                                    .foregroundStyle(Color.sbGreen)
                                Text(homeGym.chipLabel)
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(Color.ink)
                                    .lineLimit(1)
                                Text("Board · Comps · Ranks")
                                    .font(.caption2)
                                    .foregroundStyle(Color.muted)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .card(padding: 12)
                        }
                        .buttonStyle(.plain)
                    }
                    NavigationLink(value: AppRoute.profile(nil)) {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("My Profile", systemImage: "person.crop.circle.fill")
                                .font(.caption.weight(.heavy))
                                .foregroundStyle(Color.ink)
                            Text("@\(authorHandle)")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.ink)
                                .lineLimit(1)
                            Text("Heatmap · Streaks · Stats")
                                .font(.caption2)
                                .foregroundStyle(Color.muted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .card(padding: 12)
                    }
                    .buttonStyle(.plain)
                }

                // Share Composer
                VStack(alignment: .leading, spacing: 10) {
                    Text("Share Send or Ask for Beta").font(.headline).foregroundStyle(Color.ink)
                    Picker("Visibility", selection: $visibility) {
                        ForEach(SendVisibility.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    HStack {
                        TextField("Route name", text: $routeName)
                        TextField("Grade", text: $grade).frame(width: 64)
                    }
                    .padding(10)
                    .background(Color.paper, in: RoundedRectangle(cornerRadius: 10))

                    Toggle("Ask community for beta advice", isOn: $askBeta)
                        .font(.subheadline)
                        .tint(.ink)

                    TextField("What worked or what move feels stuck?", text: $caption)
                        .padding(10)
                        .background(Color.paper, in: RoundedRectangle(cornerRadius: 10))

                    Button("Post to \(visibility.rawValue)") {
                        guard !routeName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                        posts.insert(SendFeedPost(
                            authorName: authorName,
                            authorHandle: authorHandle,
                            routeName: routeName.trimmingCharacters(in: .whitespaces),
                            grade: grade,
                            gymName: homeGymName,
                            city: homeCity,
                            visibility: visibility,
                            askForBetaAdvice: askBeta,
                            caption: caption.trimmingCharacters(in: .whitespaces)
                        ), at: 0)
                        routeName = ""
                        caption = ""
                        Toast.show("Shared to \(visibility.rawValue)")
                    }
                    .buttonStyle(PrimaryButtonStyle(compact: true))
                }
                .padding(16)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.line, lineWidth: 1))

                if posts.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "person.2.wave.2")
                            .font(.largeTitle)
                            .foregroundStyle(Color.muted)
                        Text("Share a send or ask for beta")
                            .font(.headline)
                            .foregroundStyle(Color.ink)
                        Text("Posts can be Private, Friends-only, or Public with timestamped beta replies.")
                            .font(.caption)
                            .foregroundStyle(Color.muted)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(24)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.line, lineWidth: 1))
                }

                // Feed Cards
                ForEach($posts) { $post in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("@\(post.authorHandle) · \(post.gymName) · \(post.visibility.rawValue)")
                                .font(.caption).foregroundStyle(Color.muted)
                            Spacer()
                            Text(post.grade)
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(Color.ink)
                        }
                        Text(post.routeName).font(.headline).foregroundStyle(Color.ink)
                        if !post.caption.isEmpty {
                            Text(post.caption).font(.subheadline).foregroundStyle(Color.ink)
                        }
                        HStack {
                            if post.askForBetaAdvice {
                                Text("Open for beta suggestions")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.sbGreen)
                            }
                            Spacer()
                            Button {
                                post.kudosCount += 1
                            } label: {
                                Label("\(post.kudosCount)", systemImage: "hands.clap.fill")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(Color.ink)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.paper, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        ForEach(post.comments) { cm in
                            HStack(alignment: .top, spacing: 6) {
                                Text("@\(cm.authorHandle)").font(.caption.weight(.bold))
                                if let t = cm.timestampSec {
                                    Text("@\(String(format: "%.1fs", t))")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(Color.sbGreen)
                                }
                                Text(cm.text).font(.caption)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.paper, in: RoundedRectangle(cornerRadius: 10))
                        }

                        HStack(spacing: 6) {
                            TextField("0.0s", text: Binding(
                                get: { replyTimestampDraft[post.id] ?? "" },
                                set: { replyTimestampDraft[post.id] = $0 }
                            ))
                            .keyboardType(.decimalPad)
                            .font(.caption.monospacedDigit())
                            .frame(width: 48)
                            .padding(8)
                            .background(Color.paper, in: RoundedRectangle(cornerRadius: 10))

                            TextField("Drop beta tip (e.g. heel hook hold #4)...", text: Binding(
                                get: { replyDraft[post.id] ?? "" },
                                set: { replyDraft[post.id] = $0 }
                            ))
                            .font(.caption)
                            .padding(8)
                            .background(Color.paper, in: RoundedRectangle(cornerRadius: 10))

                            Button("Reply") {
                                let txt = (replyDraft[post.id] ?? "").trimmingCharacters(in: .whitespaces)
                                guard !txt.isEmpty else { return }
                                let ts = Double((replyTimestampDraft[post.id] ?? "").trimmingCharacters(in: .whitespaces))
                                post.comments.append(TimestampedBetaComment(
                                    authorHandle: authorHandle,
                                    timestampSec: ts,
                                    text: txt
                                ))
                                replyDraft[post.id] = ""
                                replyTimestampDraft[post.id] = ""
                            }
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.ink)
                        }
                    }
                    .padding(16)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.line, lineWidth: 1))
                }
            }
            .padding(16)
        }
        .background(Color.paper.ignoresSafeArea())
        .navigationTitle("Community")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ProfileNavButton(size: 30)
            }
        }
    }
}
