import CoreLocation
import MapKit

/// Finds map pins for a plan's places when it's saved (Apple Maps search, near the trip), so the Map tab can
/// show the plan. Best effort: a place that isn't found, or is found implausibly far from the trip, simply
/// gets no pin. Items that already have one keep it.
enum ItineraryPlaceLocator {
    typealias Lookup = @Sendable (_ query: String, _ near: MKCoordinateRegion?) async -> CLLocationCoordinate2D?

    /// Apple Maps throttles searches (about 50 a minute), so one save looks up at most this many places.
    static let maxLookups = 30
    /// Hits farther than this from the trip area are treated as a different place with the same name.
    static let maxDistanceMeters: CLLocationDistance = 250_000

    /// The text searched for an item: its place, else nothing (titles like "Dinner" aren't places).
    static func query(for item: ItineraryItem) -> String? {
        guard let place = item.place?.trimmingCharacters(in: .whitespacesAndNewlines), place.count >= 3 else { return nil }
        return place
    }

    static func locate(_ days: [ItineraryDay], near area: MKCoordinateRegion?, lookup: Lookup = mapKitLookup) async -> [ItineraryDay] {
        var result = days
        var cache: [String: CLLocationCoordinate2D?] = [:]
        var found: [CLLocationCoordinate2D] = []
        var lookups = 0
        for d in result.indices {
            for i in result[d].items.indices {
                let item = result[d].items[i]
                if item.hasCoordinate {
                    found.append(CLLocationCoordinate2D(latitude: item.latitude!, longitude: item.longitude!))
                    continue
                }
                guard let query = query(for: item) else { continue }
                let key = query.lowercased()
                let coordinate: CLLocationCoordinate2D?
                if let cached = cache[key] {
                    coordinate = cached
                } else {
                    guard lookups < maxLookups, !Task.isCancelled else { continue }
                    lookups += 1
                    let region = area ?? Self.region(around: found)
                    var hit = await lookup(query, region)
                    if let candidate = hit, let region, !isNear(candidate, region) { hit = nil }
                    cache[key] = hit
                    coordinate = hit
                }
                if let coordinate {
                    result[d].items[i].latitude = (coordinate.latitude * 1_000_000).rounded() / 1_000_000
                    result[d].items[i].longitude = (coordinate.longitude * 1_000_000).rounded() / 1_000_000
                    found.append(coordinate)
                }
            }
        }
        return result
    }

    static func isNear(_ coordinate: CLLocationCoordinate2D, _ region: MKCoordinateRegion) -> Bool {
        CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            .distance(from: CLLocation(latitude: region.center.latitude, longitude: region.center.longitude)) <= maxDistanceMeters
    }

    /// Without a known trip area, the places already found anchor the rest (keeps a day trip's "Main St" local).
    static func region(around points: [CLLocationCoordinate2D]) -> MKCoordinateRegion? {
        guard !points.isEmpty else { return nil }
        let lat = points.map(\.latitude).reduce(0, +) / Double(points.count)
        let lng = points.map(\.longitude).reduce(0, +) / Double(points.count)
        return MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: lat, longitude: lng),
                                  span: MKCoordinateSpan(latitudeDelta: 1, longitudeDelta: 1))
    }

    /// The trip's area (from its name or time zone) widened to cover day trips.
    static func tripArea(name: String, timezone: String) async -> MKCoordinateRegion? {
        guard var region = await TripArea.region(name: name, timezone: timezone) else { return nil }
        region.span = MKCoordinateSpan(latitudeDelta: max(region.span.latitudeDelta, 1), longitudeDelta: max(region.span.longitudeDelta, 1))
        return region
    }

    static let mapKitLookup: Lookup = { query, near in
        await MainActor.run { () -> MKLocalSearch in
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = query
            request.resultTypes = [.pointOfInterest, .address]
            if let near { request.region = near }
            return MKLocalSearch(request: request)
        }.startResult()
    }
}

private extension MKLocalSearch {
    func startResult() async -> CLLocationCoordinate2D? {
        guard let response = try? await start(), let item = response.mapItems.first else { return nil }
        return item.placemark.coordinate
    }
}
