import SwiftUI
import SwiftData
import MapKit
import CoreLocation

extension Gym {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
    var location: CLLocation { CLLocation(latitude: lat, longitude: lon) }
}

/// The user's location, asked for only when they tap "my location" (or if already allowed).
@Observable
final class LocationProvider: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    var location: CLLocation?
    /// Increments each time the user declines, so the screen can react.
    var deniedCount = 0

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    var isAuthorized: Bool {
        manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways
    }

    /// Asks for permission if needed, then for one location fix.
    func request() {
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways: manager.requestLocation()
        default: deniedCount += 1
        }
    }

    /// Quietly refreshes the location if permission was given earlier.
    func refreshIfAllowed() {
        if isAuthorized { manager.requestLocation() }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways: manager.requestLocation()
        case .denied, .restricted: deniedCount += 1
        default: break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        location = locations.last
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

/// Gyms map: the gyms saved in the app (numbered pins) plus climbing gyms found around you
/// on Apple Maps (outlined pins), distance from you, open/closed from real hours, and directions.
/// The location button centres on you and picks the closest gym.
struct GymsMapView: View {
    /// Open with a gym preselected (a route's "View on map").
    var focusGym: Gym?

    @Environment(\.modelContext) private var ctx
    @Query(sort: \Gym.sortOrder) private var gyms: [Gym]
    @Query private var profiles: [ClimberProfile]
    @Query private var memberships: [GymMembership]
    @State private var position: MapCameraPosition = .automatic
    @State private var camera: MapCamera?
    @State private var visibleRegion: MKCoordinateRegion?
    @State private var selection: Selection?
    @State private var locator = LocationProvider()
    @State private var centerOnNextFix = false
    @State private var didSetUp = false
    @State private var showHomeProfileSheet = false

    private var profile: ClimberProfile? { profiles.first }

    // Apple Maps search
    @State private var found: [FoundGym] = []
    @State private var searching = false
    @State private var lastSearchCenter: CLLocation?
    @State private var removing: Gym?

    enum Selection: Equatable {
        case saved(PersistentIdentifier)
        case found(String)
    }

    // Used for distances when we don't have the user's location
    private static let downtown = CLLocation(latitude: 43.6453, longitude: -79.3806) // Union Station

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                ZStack(alignment: .trailing) {
                    map
                    mapButtons.padding(.trailing, 12)
                }
                searchAreaButton.padding(.top, 10)
            }
            if !gyms.isEmpty || !found.isEmpty { infoPanel }
        }
        .background(Color.paper)
        .navigationTitle("Climbing gyms")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showHomeProfileSheet = true
                } label: {
                    Label(profile?.homeCity ?? "Home city", systemImage: "house.and.flag")
                        .font(.caption.weight(.semibold))
                }
                .accessibilityLabel("Set Home City & Home Gym")
                ProfileNavButton(size: 30)
            }
        }
        .sheet(isPresented: $showHomeProfileSheet) {
            HomeCitySheet(profile: profile) { city in
                Task { await searchByHomeCity(city) }
            }
            .presentationDetents([.medium])
        }
        .onAppear(perform: setUp)
        .onChange(of: gyms.count) { _, _ in setUp() }
        .onChange(of: locator.location) { _, _ in onLocationFix() }
        .onChange(of: locator.deniedCount) { _, _ in
            centerOnNextFix = false
            Toast.show("Location permission is off. Turn it on in Settings › SendBeta to find gyms near you.")
        }
        .alert("Remove \(removing?.name ?? "this gym")?",
               isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) { if let removing { remove(removing) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Routes at this gym are kept and show \"Other gym\".")
        }
    }

    // MARK: Map

    private var map: some View {
        Map(position: $position) {
            ForEach(Array(gyms.enumerated()), id: \.element.persistentModelID) { index, gym in
                Annotation(gym.name, coordinate: gym.coordinate, anchor: .center) {
                    GymPin(number: index + 1, selected: selection == .saved(gym.persistentModelID))
                        .onTapGesture { select(.saved(gym.persistentModelID)) }
                }
                .annotationTitles(.hidden)
            }
            ForEach(found) { gym in
                Annotation(gym.name, coordinate: gym.coordinate, anchor: .center) {
                    FoundPin(selected: selection == .found(gym.id))
                        .onTapGesture { select(.found(gym.id)) }
                }
                .annotationTitles(.hidden)
            }
            UserAnnotation()
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .mapControls { MapCompass() }
        .onMapCameraChange(frequency: .onEnd) { context in
            camera = context.camera
            visibleRegion = context.region
        }
    }

    /// "Search this area" once the map has moved away from the last search.
    @ViewBuilder
    private var searchAreaButton: some View {
        if searching {
            Label("Searching Apple Maps…", systemImage: "magnifyingglass")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(Color.white, in: Capsule())
                .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
                .foregroundStyle(Color.ink)
        } else if let region = visibleRegion, movedAway(region) {
            Button { search(in: region) } label: {
                Label("Search this area for gyms", systemImage: "magnifyingglass")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(Color.lime, in: Capsule())
                    .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
                    .foregroundStyle(Color.ink)
            }
        }
    }

    private func movedAway(_ region: MKCoordinateRegion) -> Bool {
        let center = CLLocation(latitude: region.center.latitude, longitude: region.center.longitude)
        guard let last = lastSearchCenter else { return true }
        // Moved more than about a third of the visible width
        let width = region.span.longitudeDelta * 111_000 * cos(region.center.latitude * .pi / 180)
        return center.distance(from: last) > max(width / 3, 1500)
    }

    private var mapButtons: some View {
        VStack(spacing: 10) {
            mapButton("plus") { zoom(by: 0.5) }
            mapButton("minus") { zoom(by: 2) }
            mapButton("location.fill") {
                centerOnNextFix = true
                if locator.location != nil && locator.isAuthorized { onLocationFix() }
                locator.request()
            }
            .accessibilityLabel("Find the gym closest to me")
        }
    }

    private func mapButton(_ systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.headline)
                .foregroundStyle(Color.ink)
                .frame(width: 44, height: 44)
                .background(Color.white, in: Circle())
                .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
        }
    }

    // MARK: Info panel

    private var infoPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(panelCaption)
                .font(.caption)
                .foregroundStyle(Color.muted)
                .padding(.horizontal, 16)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(gyms, id: \.persistentModelID) { g in
                            let sel = Selection.saved(g.persistentModelID)
                            Button { select(sel) } label: {
                                ChipLabel(text: g.chipLabel, selected: selection == sel)
                            }
                            .buttonStyle(.plain)
                            .id(chipID(sel))
                            .contextMenu {
                                if g.isUserAdded {
                                    Button(role: .destructive) { removing = g } label: {
                                        Label("Remove from my gyms", systemImage: "trash")
                                    }
                                }
                            }
                        }
                        ForEach(found) { g in
                            let sel = Selection.found(g.id)
                            Button { select(sel) } label: {
                                ChipLabel(text: "＋ " + g.name, selected: selection == sel, dark: true)
                            }
                            .buttonStyle(.plain)
                            .id(chipID(sel))
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .onChange(of: selection) { _, sel in
                    guard let sel else { return }
                    withAnimation { proxy.scrollTo(chipID(sel), anchor: .center) }
                }
            }

            Group {
                switch selection {
                case .saved(let id):
                    if let gym = gyms.first(where: { $0.persistentModelID == id }) { savedCard(gym) }
                case .found(let id):
                    if let gym = found.first(where: { $0.id == id }) { foundCard(gym) }
                case nil:
                    if let gym = gyms.first { savedCard(gym) }
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.vertical, 12)
    }

    private var panelCaption: String {
        var text = "\(gyms.count) saved \(gyms.count == 1 ? "gym" : "gyms")"
        if !found.isEmpty { text += " · \(found.count) more found on Apple Maps (＋)" }
        return text
    }

    private func chipID(_ sel: Selection) -> String {
        switch sel {
        case .saved(let id): "s\(id.hashValue)"
        case .found(let id): "f\(id)"
        }
    }

    private func savedCard(_ gym: Gym) -> some View {
        let joined = memberships.contains { $0.gymName.caseInsensitiveCompare(gym.name) == .orderedSame }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Eyebrow(isClosest(gym.location) ? "Closest gym to you" : "Selected gym")
                Spacer()
                if joined {
                    Text("MEMBER ✓")
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(Color.sbGreen)
                }
            }
            Text(gym.name).font(.title3.weight(.heavy)).foregroundStyle(Color.ink)
            Text(gym.address).font(.subheadline).foregroundStyle(Color.muted)
            Text(gym.dayPass.isEmpty ? gym.types : "\(gym.types)  ·  \(gym.dayPass) day pass")
                .font(.caption).foregroundStyle(Color.ink)
            HStack(spacing: 24) {
                distanceView(gym.location)
                if gym.hoursKnown { hoursView(gym) } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Hours").font(.headline).foregroundStyle(Color.ink)
                        Text("check in Maps").font(.caption).foregroundStyle(Color.muted)
                    }
                }
                Spacer()
            }
            HStack(spacing: 8) {
                NavigationLink(value: AppRoute.gymHome(gym)) {
                    Label("Open Gym Home", systemImage: "building.2.fill")
                }
                .buttonStyle(PrimaryButtonStyle(compact: true))

                Button { openDirections(name: gym.name, coordinate: gym.coordinate) } label: {
                    Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                }
                .buttonStyle(DarkButtonStyle(compact: true))
            }
        }
        .card()
    }

    private func foundCard(_ gym: FoundGym) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow(isClosest(gym.location) ? "Closest gym to you · Apple Maps" : "Found on Apple Maps")
            Text(gym.name).font(.title3.weight(.heavy)).foregroundStyle(Color.ink)
            if !gym.address.isEmpty {
                Text(gym.address).font(.subheadline).foregroundStyle(Color.muted)
            }
            HStack(spacing: 24) {
                distanceView(gym.location)
                if let url = gym.url {
                    Link(destination: url) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Website").font(.headline).foregroundStyle(Color.ink)
                            Text("hours & prices").font(.caption).foregroundStyle(Color.muted)
                        }
                    }
                }
                if let phone = gym.phone, let tel = URL(string: "tel:\(phone.filter { "+0123456789".contains($0) })") {
                    Link(destination: tel) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Call").font(.headline).foregroundStyle(Color.ink)
                            Text(phone).font(.caption).foregroundStyle(Color.muted).lineLimit(1)
                        }
                    }
                }
                Spacer()
            }
            HStack(spacing: 10) {
                Button { openDirections(name: gym.name, coordinate: gym.coordinate) } label: {
                    Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                }
                .buttonStyle(OutlineButtonStyle(compact: true))
                Button { save(gym) } label: {
                    Label("Add to my gyms", systemImage: "plus")
                }
                .buttonStyle(DarkButtonStyle(compact: true))
            }
            Text("Saved gyms can be picked when you add a route.")
                .font(.caption2).foregroundStyle(Color.muted)
        }
        .card()
    }

    private func distanceView(_ place: CLLocation) -> some View {
        let from: CLLocation = {
            if let loc = locator.location { return loc }
            if let p = profile, !(p.homeLat == 0 && p.homeLon == 0) {
                return CLLocation(latitude: p.homeLat, longitude: p.homeLon)
            }
            return Self.downtown
        }()
        let fromLabel: String = {
            if locator.location != nil { return "from you" }
            if let city = profile?.homeCity, !city.isEmpty { return "from \(city)" }
            return "from downtown Toronto"
        }()
        let km = from.distance(from: place) / 1000
        return VStack(alignment: .leading, spacing: 2) {
            Text(km < 10 ? String(format: "%.1f km", km) : "\(Int(km.rounded())) km").font(.headline).foregroundStyle(Color.ink)
            Text(fromLabel).font(.caption).foregroundStyle(Color.muted)
        }
    }

    private func hoursView(_ gym: Gym) -> some View {
        let now = Date()
        let cal = Calendar.current
        let (open, close) = gym.hours(weekday: cal.component(.weekday, from: now))
        let time = Double(cal.component(.hour, from: now)) + Double(cal.component(.minute, from: now)) / 60
        let isOpen = time >= open && time < close
        let detail = isOpen ? "until \(Fmt.hour(close))" : (time < open ? "opens \(Fmt.hour(open))" : "opens tomorrow")
        return VStack(alignment: .leading, spacing: 2) {
            Text(isOpen ? "Open" : "Closed")
                .font(.headline)
                .foregroundStyle(isOpen ? Color.sbGreen : Color(hex: 0xD64545))
            Text(detail).font(.caption).foregroundStyle(Color.muted)
        }
    }

    // MARK: Actions

    private func setUp() {
        guard !didSetUp, !gyms.isEmpty else { return }
        didSetUp = true
        if let focusGym, gyms.contains(where: { $0.persistentModelID == focusGym.persistentModelID }) {
            // Opened from a route ("View on map"): zoom to that gym
            selection = .saved(focusGym.persistentModelID)
            position = .region(region(around: focusGym.coordinate, meters: 3000))
        } else if let homeCity = profile?.homeCity,
                  !homeCity.isEmpty,
                  !homeCity.localizedCaseInsensitiveContains("toronto") {
            Task { await searchByHomeCity(homeCity) }
        } else {
            selection = gyms.first.map { .saved($0.persistentModelID) }
            position = .automatic // fits every gym on screen
        }
        locator.refreshIfAllowed() // shows the blue dot quietly if permission was given earlier
    }

    /// Searches Apple Maps for climbing gyms in the user's Home City (for climbers outside Toronto).
    private func searchByHomeCity(_ city: String) async {
        searching = true
        defer { searching = false }
        let results = await NearbyGymSearch.searchFoundGyms(near: city, skipping: gyms.map(\.location))
        var merged = found
        for gym in results where !merged.contains(gym) { merged.append(gym) }
        found = merged
        if let first = results.first {
            selection = .found(first.id)
            if let p = profile {
                p.homeLat = first.coordinate.latitude
                p.homeLon = first.coordinate.longitude
                try? ctx.save()
            }
            withAnimation(.easeInOut(duration: 0.7)) {
                position = .region(region(around: first.coordinate, meters: 20_000))
            }
            Toast.show("Found \(results.count) gyms near \(city)")
        } else {
            Toast.show("No gyms returned for \(city) — try panning and tapping Search this area.")
        }
    }

    private func select(_ sel: Selection) {
        selection = sel
        let coordinate: CLLocationCoordinate2D?
        switch sel {
        case .saved(let id): coordinate = gyms.first { $0.persistentModelID == id }?.coordinate
        case .found(let id): coordinate = found.first { $0.id == id }?.coordinate
        }
        guard let coordinate else { return }
        withAnimation(.easeInOut(duration: 0.6)) {
            position = .region(region(around: coordinate, meters: 2500))
        }
    }

    private func zoom(by factor: Double) {
        guard let camera else { return }
        withAnimation {
            position = .camera(MapCamera(centerCoordinate: camera.centerCoordinate,
                                         distance: min(max(camera.distance * factor, 300), 2_000_000),
                                         heading: camera.heading, pitch: camera.pitch))
        }
    }

    /// The location button: search Apple Maps around you, then show you and the closest gym together.
    private func onLocationFix() {
        guard centerOnNextFix, let location = locator.location else { return }
        centerOnNextFix = false
        focusOnClosest(to: location) // right away with what we have
        Task {
            await runSearch(in: region(around: location.coordinate, meters: 25_000))
            focusOnClosest(to: location) // again, in case a closer gym turned up
        }
    }

    private func focusOnClosest(to location: CLLocation) {
        let candidates: [(Selection, CLLocation)] =
            gyms.map { (Selection.saved($0.persistentModelID), $0.location) }
            + found.map { (Selection.found($0.id), $0.location) }
        guard let closest = candidates.min(by: { location.distance(from: $0.1) < location.distance(from: $1.1) }) else {
            withAnimation { position = .region(region(around: location.coordinate, meters: 3000)) }
            return
        }
        selection = closest.0
        let km = location.distance(from: closest.1) / 1000
        if km > 50 {
            // Nothing nearby: show where you are rather than a far-away gym
            withAnimation { position = .region(region(around: location.coordinate, meters: 8000)) }
            if !searching { Toast.show("No climbing gyms found near you. Try \"Search this area\" after moving the map.") }
            return
        }
        withAnimation(.easeInOut(duration: 0.8)) { position = .rect(rectFitting(location.coordinate, closest.1.coordinate)) }
    }

    /// A map rectangle showing both points with some room around them.
    private func rectFitting(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> MKMapRect {
        let pa = MKMapPoint(a), pb = MKMapPoint(b)
        var rect = MKMapRect(x: min(pa.x, pb.x), y: min(pa.y, pb.y), width: abs(pa.x - pb.x), height: abs(pa.y - pb.y))
        let minSide = 1500 * MKMapPointsPerMeterAtLatitude(a.latitude)
        let side = max(rect.width, rect.height, minSide)
        rect = rect.insetBy(dx: -(side - rect.width) / 2 - side * 0.25, dy: -(side - rect.height) / 2 - side * 0.45)
        return rect
    }

    private func search(in region: MKCoordinateRegion) {
        Task { await runSearch(in: region) }
    }

    private func runSearch(in region: MKCoordinateRegion) async {
        searching = true
        defer { searching = false }
        lastSearchCenter = CLLocation(latitude: region.center.latitude, longitude: region.center.longitude)
        let results = await GymFinder.search(in: region, skipping: gyms.map(\.location))
        // Keep earlier finds elsewhere, add the new ones
        var merged = found
        for gym in results where !merged.contains(gym) { merged.append(gym) }
        found = merged
        if results.isEmpty {
            Toast.show("No more climbing gyms found here on Apple Maps.")
        } else {
            Toast.show("Found \(results.count) climbing \(results.count == 1 ? "gym" : "gyms") here (＋ pins).")
        }
    }

    private func save(_ foundGym: FoundGym) {
        let next = max((gyms.map(\.sortOrder).max() ?? 0) + 1, Gym.userAddedSortStart)
        let gym = Gym(found: foundGym, sortOrder: next)
        ctx.insert(gym)
        try? ctx.save()
        found.removeAll { $0.id == foundGym.id }
        selection = .saved(gym.persistentModelID)
        Toast.show("\(foundGym.name) added to your gyms")
    }

    private func remove(_ gym: Gym) {
        if selection == .saved(gym.persistentModelID) { selection = gyms.first.map { .saved($0.persistentModelID) } }
        ctx.delete(gym)
        try? ctx.save()
    }

    private func isClosest(_ place: CLLocation) -> Bool {
        guard let me = locator.location else { return false }
        let all = gyms.map(\.location) + found.map(\.location)
        guard let best = all.map({ me.distance(from: $0) }).min() else { return false }
        return abs(me.distance(from: place) - best) < 1
    }

    private func region(around center: CLLocationCoordinate2D, meters: CLLocationDistance) -> MKCoordinateRegion {
        MKCoordinateRegion(center: center, latitudinalMeters: meters, longitudinalMeters: meters)
    }

    private func openDirections(name: String, coordinate: CLLocationCoordinate2D) {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        item.name = name
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDefault])
    }
}

/// Round numbered pin: lime and bigger when selected, dark otherwise.
private struct GymPin: View {
    let number: Int
    let selected: Bool

    var body: some View {
        Text("\(number)")
            .font(.system(size: selected ? 15 : 13, weight: .heavy))
            .foregroundStyle(selected ? Color.ink : .white)
            .frame(width: selected ? 40 : 32, height: selected ? 40 : 32)
            .background(selected ? Color.lime : Color.ink, in: Circle())
            .overlay(Circle().stroke(Color.white, lineWidth: 3))
            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
            .animation(.spring(duration: 0.25), value: selected)
    }
}

/// Pin for a gym found on Apple Maps: outlined with a plus, so it reads as "not saved yet".
private struct FoundPin: View {
    let selected: Bool

    var body: some View {
        Image(systemName: "plus")
            .font(.system(size: selected ? 15 : 12, weight: .heavy))
            .foregroundStyle(Color.ink)
            .frame(width: selected ? 40 : 30, height: selected ? 40 : 30)
            .background(selected ? Color.lime : Color.white, in: Circle())
            .overlay(Circle().stroke(Color.ink, lineWidth: 2.5))
            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
            .animation(.spring(duration: 0.25), value: selected)
    }
}

/// Sheet to edit the climber's Home City & Home Gym (stored in SwiftData ClimberProfile).
private struct HomeCitySheet: View {
    let profile: ClimberProfile?
    var onCitySaved: (String) -> Void

    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @State private var displayName = "Climber"
    @State private var handle = "climber"
    @State private var homeCity = "Toronto, ON"
    @State private var homeGymName = "Basecamp Climbing"

    var body: some View {
        NavigationStack {
            Form {
                Section("Home Location") {
                    TextField("Home City (e.g. Vancouver, BC)", text: $homeCity)
                    TextField("Home Gym", text: $homeGymName)
                }
                Section("Climber Identity") {
                    TextField("Display Name", text: $displayName)
                    TextField("Handle", text: $handle)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section {
                    Text("Setting a Home City outside Toronto automatically finds climbing gyms near you using Apple Maps.")
                        .font(.caption)
                        .foregroundStyle(Color.muted)
                }
            }
            .navigationTitle("Home City & Gym")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.fontWeight(.bold)
                }
            }
            .onAppear {
                if let profile {
                    displayName = profile.displayName
                    handle = profile.handle
                    homeCity = profile.homeCity
                    homeGymName = profile.homeGymName
                }
            }
        }
    }

    private func save() {
        let cleanCity = homeCity.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanGym = homeGymName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanHandle = handle.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "@", with: "")

        if let profile {
            profile.homeCity = cleanCity
            profile.homeGymName = cleanGym
            profile.displayName = cleanName.isEmpty ? "Climber" : cleanName
            profile.handle = cleanHandle.isEmpty ? "climber" : cleanHandle
            profile.updatedAt = .now
        } else {
            let newProfile = ClimberProfile(
                displayName: cleanName.isEmpty ? "Climber" : cleanName,
                handle: cleanHandle.isEmpty ? "climber" : cleanHandle,
                homeCity: cleanCity.isEmpty ? "Toronto, ON" : cleanCity,
                homeGymName: cleanGym.isEmpty ? "Basecamp Climbing" : cleanGym
            )
            ctx.insert(newProfile)
        }
        try? ctx.save()
        dismiss()
        if !cleanCity.isEmpty { onCitySaved(cleanCity) }
    }
}
