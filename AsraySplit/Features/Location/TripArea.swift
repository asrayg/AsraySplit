import CoreLocation
import MapKit

/// Where a trip probably is, for opening its map somewhere sensible before anyone shares a location.
/// Tries the trip's name ("Lisbon Escape" → Lisbon), then its time zone's city ("Europe/Lisbon" → Lisbon).
/// A geocoder hit is only used when the place it found is named in the query, so "Bros Weekend" doesn't
/// fly the map to a random street called Weekend.
enum TripArea {
    /// Queries to try, most specific first: the whole name, then each word that could be a place, then the time zone city.
    static func queries(name: String, timezone: String) -> [String] {
        var out: [String] = []
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { out.append(trimmed) }
        out += words(trimmed).filter { $0.count >= 4 && !stopWords.contains($0.lowercased()) }
        if let city = timezoneCity(timezone) { out.append(city) }
        var seen = Set<String>()
        return out.filter { seen.insert($0.lowercased()).inserted }
    }

    /// "America/New_York" → "New York"; nil for "UTC", "GMT" and the like.
    static func timezoneCity(_ identifier: String) -> String? {
        let parts = identifier.split(separator: "/")
        guard parts.count >= 2, let last = parts.last else { return nil }
        return last.replacingOccurrences(of: "_", with: " ")
    }

    /// Whether a found place is actually named in the query (its city, region, country or name).
    static func matches(query: String, placeNames: [String?]) -> Bool {
        let wanted = Set(words(query).map { $0.lowercased() }.filter { $0.count >= 3 && !stopWords.contains($0) })
        for name in placeNames.compactMap({ $0 }) {
            let have = Set(words(name).map { $0.lowercased() })
            if !have.isEmpty, have.isSubset(of: wanted) || !wanted.intersection(have).isEmpty && have.count == 1 { return true }
        }
        return false
    }

    /// The map region for a trip, or nil when nothing convincing was found (or offline).
    static func region(name: String, timezone: String) async -> MKCoordinateRegion? {
        let geocoder = CLGeocoder()
        for query in queries(name: name, timezone: timezone).prefix(4) {
            guard let marks = try? await geocoder.geocodeAddressString(query) else { continue }
            for mark in marks {
                guard let location = mark.location,
                      matches(query: query, placeNames: [mark.locality, mark.administrativeArea, mark.country, mark.name])
                else { continue }
                let span = mark.locality != nil ? 0.25 : mark.administrativeArea != nil ? 2.5 : 12
                return MKCoordinateRegion(center: location.coordinate, span: MKCoordinateSpan(latitudeDelta: span, longitudeDelta: span))
            }
        }
        return nil
    }

    private static func words(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
    }

    private static let stopWords: Set<String> = [
        "trip", "trips", "escape", "getaway", "weekend", "vacation", "holiday", "holidays", "spring", "summer", "winter",
        "fall", "autumn", "break", "birthday", "bachelor", "bachelorette", "party", "family", "friends", "girls", "boys",
        "bros", "road", "reunion", "wedding", "honeymoon", "christmas", "thanksgiving", "easter", "with", "and", "the",
    ]
}
