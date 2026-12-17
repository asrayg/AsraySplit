import CoreLocation
import MapKit

/// A search for places, built from what the person typed and/or the chip they picked.
struct PlaceQuery: Equatable {
    /// What MapKit's natural-language search is asked for.
    var phrase: String
    var category: PlaceCategory?
    var latitude: Double
    var longitude: Double
    var spanLatitude: Double
    var spanLongitude: Double

    static let minimumSpan = 0.005
    static let maximumSpan = 0.5

    /// Nil when there's nothing to search for (no chip and fewer than two typed characters).
    static func make(text: String, category: PlaceCategory?, region: MKCoordinateRegion) -> PlaceQuery? {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let phrase: String
        if typed.count >= 2 { phrase = String(typed.prefix(100)) } else if let category { phrase = category.searchTerm } else { return nil }
        let clamp: (Double) -> Double = { min(max($0, minimumSpan), maximumSpan) }
        return PlaceQuery(phrase: phrase, category: typed.count >= 2 ? nil : category,
                          latitude: region.center.latitude, longitude: region.center.longitude,
                          spanLatitude: clamp(region.span.latitudeDelta), spanLongitude: clamp(region.span.longitudeDelta))
    }

    var region: MKCoordinateRegion {
        MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                           span: MKCoordinateSpan(latitudeDelta: spanLatitude, longitudeDelta: spanLongitude))
    }
}

/// Where place data comes from. The app uses Apple Maps; UI tests use a fixed list.
@MainActor
protocol PlaceSearching: AnyObject {
    func search(_ query: PlaceQuery) async throws -> [PlaceResult]
    /// The named place at a pressed spot, or the spot's address as a dropped pin.
    func place(at coordinate: CLLocationCoordinate2D) async -> PlaceResult
    /// Places around a spot, per group, in the order the search ranked them.
    func popular(around coordinate: CLLocationCoordinate2D) async -> [PlaceCategory.Group: [PlaceResult]]
}

enum PlaceSearchFactory {
    @MainActor static func make(arguments: [String] = ProcessInfo.processInfo.arguments) -> any PlaceSearching {
        arguments.contains("-stubPlaces") ? StubPlaceSearch() : MapKitPlaceSearch()
    }
}

enum PlaceSearchError: LocalizedError {
    case unavailable

    var errorDescription: String? { String(localized: "Couldn’t search right now. Check your connection and try again.") }
}

/// Apple Maps search: free, no keys, works wherever Apple Maps has data.
@MainActor
final class MapKitPlaceSearch: PlaceSearching {
    func search(_ query: PlaceQuery) async throws -> [PlaceResult] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query.phrase
        request.region = query.region
        request.resultTypes = .pointOfInterest
        if let category = query.category { request.pointOfInterestFilter = MKPointOfInterestFilter(including: category.poiCategories) }
        do {
            let response = try await MKLocalSearch(request: request).start()
            return PlaceSorting.unique(response.mapItems.map { PlaceResult(mapItem: $0, category: query.category) })
        } catch let error as MKError where error.code == .placemarkNotFound {
            return []
        } catch {
            throw PlaceSearchError.unavailable
        }
    }

    func place(at coordinate: CLLocationCoordinate2D) async -> PlaceResult {
        let pressed = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let request = MKLocalPointsOfInterestRequest(center: coordinate, radius: 60)
        if let items = try? await MKLocalSearch(request: request).start().mapItems,
           let nearest = items.min(by: { ($0.placemark.location?.distance(from: pressed) ?? .infinity) < ($1.placemark.location?.distance(from: pressed) ?? .infinity) }) {
            return PlaceResult(mapItem: nearest)
        }
        let mark = try? await CLGeocoder().reverseGeocodeLocation(pressed).first
        let address = mark.flatMap { PlaceAddress.format(number: $0.subThoroughfare, street: $0.thoroughfare, city: $0.locality, region: $0.administrativeArea) }
        return PlaceResult(name: mark?.name ?? address ?? String(localized: "Dropped pin"), category: nil,
                           latitude: coordinate.latitude, longitude: coordinate.longitude, address: address, isDroppedPin: true)
    }

    func popular(around coordinate: CLLocationCoordinate2D) async -> [PlaceCategory.Group: [PlaceResult]] {
        let region = MKCoordinateRegion(center: coordinate, latitudinalMeters: 2000, longitudinalMeters: 2000)
        var found: [PlaceCategory.Group: [PlaceResult]] = [:]
        for group in PlaceCategory.Group.allCases {
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = group.searchTerm
            request.region = region
            request.resultTypes = .pointOfInterest
            request.pointOfInterestFilter = MKPointOfInterestFilter(including: PlaceCategory.allCases.filter { $0.group == group }.flatMap(\.poiCategories))
            if let items = try? await MKLocalSearch(request: request).start().mapItems {
                let center = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
                found[group] = items.map { PlaceResult(mapItem: $0) }.filter { $0.location.distance(from: center) <= 1200 }
            }
        }
        return found
    }
}

/// Fixed Lisbon places so UI tests never depend on the network or Apple Maps data.
@MainActor
final class StubPlaceSearch: PlaceSearching {
    private(set) var searches: [PlaceQuery] = []

    static let places: [PlaceResult] = [
        PlaceResult(name: "Taberna da Rua", category: .restaurants, latitude: 38.7110, longitude: -9.1366, address: "Rua Augusta 24, Lisbon", phone: "+351 21 000 0000"),
        PlaceResult(name: "Café Central", category: .cafes, latitude: 38.7105, longitude: -9.1400, address: "Rua do Ouro 5, Lisbon"),
        PlaceResult(name: "Bar Alto", category: .bars, latitude: 38.7130, longitude: -9.1440, address: "Rua da Rosa 50, Lisbon"),
        PlaceResult(name: "Pastelaria Belém", category: .bakeries, latitude: 38.6976, longitude: -9.2030, address: "Rua de Belém 84, Lisbon"),
        PlaceResult(name: "Castelo de São Jorge", category: .attractions, latitude: 38.7139, longitude: -9.1335, address: "Lisbon"),
        PlaceResult(name: "Museu do Azulejo", category: .museums, latitude: 38.7247, longitude: -9.1136, address: "Lisbon"),
    ]

    func search(_ query: PlaceQuery) async throws -> [PlaceResult] {
        searches.append(query)
        if let category = query.category { return Self.places.filter { $0.category == category } }
        let phrase = query.phrase.lowercased()
        return Self.places.filter { $0.name.lowercased().contains(phrase) || ($0.category?.searchTerm.contains(phrase) ?? false) }
    }

    func place(at coordinate: CLLocationCoordinate2D) async -> PlaceResult {
        PlaceResult(name: "Praça do Comércio", category: .attractions, latitude: coordinate.latitude, longitude: coordinate.longitude, address: "Praça do Comércio, Lisbon")
    }

    func popular(around coordinate: CLLocationCoordinate2D) async -> [PlaceCategory.Group: [PlaceResult]] {
        Dictionary(grouping: Self.places) { $0.category?.group ?? .thingsToDo }
    }
}
