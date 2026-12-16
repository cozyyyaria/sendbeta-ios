import Foundation
import MapKit

/// A climbing gym found on Apple Maps (not saved in the app yet).
struct FoundGym: Identifiable, Equatable {
    let id: String
    let name: String
    let coordinate: CLLocationCoordinate2D
    let address: String
    let area: String
    let phone: String?
    let url: URL?

    var location: CLLocation { CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude) }

    static func == (a: FoundGym, b: FoundGym) -> Bool { a.id == b.id }
}

/// Finds climbing gyms around a place with Apple Maps search, so the map isn't limited to the
/// gyms that ship with the app. Only results whose name sounds like a climbing gym are kept.
enum GymFinder {
    static let queries = ["climbing gym", "bouldering", "rock climbing"]
    static let nameKeywords = ["climb", "boulder", "bloc", "rock", "crag", "vertical", "wall", "ascent", "summit", "crux", "send"]

    /// Searches [region] and returns gyms sorted by distance from its centre, leaving out any
    /// within [skipWithinMeters] of a gym already in the app.
    static func search(in region: MKCoordinateRegion, skipping saved: [CLLocation],
                       skipWithinMeters: CLLocationDistance = 150) async -> [FoundGym] {
        var items: [MKMapItem] = []
        await withTaskGroup(of: [MKMapItem].self) { group in
            for query in queries {
                group.addTask {
                    let request = MKLocalSearch.Request()
                    request.naturalLanguageQuery = query
                    request.region = region
                    request.resultTypes = .pointOfInterest
                    return (try? await MKLocalSearch(request: request).start().mapItems) ?? []
                }
            }
            for await found in group { items += found }
        }
        let center = CLLocation(latitude: region.center.latitude, longitude: region.center.longitude)
        var seen = Set<String>()
        var result: [FoundGym] = []
        for item in items {
            guard let name = item.name, looksLikeClimbing(name) else { continue }
            let coordinate = item.placemark.coordinate
            let place = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            if saved.contains(where: { $0.distance(from: place) < skipWithinMeters }) { continue }
            let id = "\(name.lowercased())|\(Int(coordinate.latitude * 2000))|\(Int(coordinate.longitude * 2000))"
            guard seen.insert(id).inserted else { continue }
            // The same gym can come back from two queries at slightly different spots
            if result.contains(where: { $0.name == name && $0.location.distance(from: place) < skipWithinMeters }) { continue }
            let p = item.placemark
            let street = [p.subThoroughfare, p.thoroughfare].compactMap { $0 }.joined(separator: " ")
            let address = [street, p.locality ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")
            result.append(FoundGym(id: id, name: name, coordinate: coordinate,
                                   address: address.isEmpty ? (p.title ?? "") : address,
                                   area: p.subLocality ?? p.locality ?? "",
                                   phone: item.phoneNumber, url: item.url))
        }
        return result.sorted { $0.location.distance(from: center) < $1.location.distance(from: center) }
    }

    static func looksLikeClimbing(_ name: String) -> Bool {
        let lower = name.lowercased()
        return nameKeywords.contains { lower.contains($0) }
    }
}

extension Gym {
    /// Gyms added from a map search have no opening hours or day-pass price in the app.
    var hoursKnown: Bool {
        !(weekdayOpen == 0 && weekdayClose == 0 && weekendOpen == 0 && weekendClose == 0 && dayOverrides.isEmpty)
    }

    /// Gyms the user added from a map search (the built-in ones have sortOrder 0–11).
    var isUserAdded: Bool { sortOrder >= Gym.userAddedSortStart }
    static let userAddedSortStart = 1000

    /// A saved gym made from a search result.
    convenience init(found: FoundGym, sortOrder: Int) {
        let short = found.name.count <= 16 ? found.name : String(found.name.prefix(15)) + "…"
        self.init(sortOrder: sortOrder, name: found.name, chipLabel: short,
                  area: found.area.isEmpty ? "Nearby" : found.area, address: found.address,
                  lat: found.coordinate.latitude, lon: found.coordinate.longitude,
                  types: "Climbing gym", dayPass: "",
                  weekdayOpen: 0, weekdayClose: 0, weekendOpen: 0, weekendClose: 0,
                  phone: found.phone ?? "", website: found.url?.absoluteString ?? "")
    }
}
