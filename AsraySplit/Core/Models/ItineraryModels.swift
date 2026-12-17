import Foundation

/// One stop in a day's plan. `time` is display text ("9:30 AM"), not a timestamp: itineraries are
/// written in local trip time and often say things like "Morning".
struct ItineraryItem: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var time: String?
    var title: String
    var place: String?
    var notes: String?
    /// Where `place` is, found once when the plan is saved so every member's map shows the same pin.
    var latitude: Double?
    var longitude: Double?

    init(id: UUID = UUID(), time: String? = nil, title: String, place: String? = nil, notes: String? = nil,
         latitude: Double? = nil, longitude: Double? = nil) {
        self.id = id; self.time = time; self.title = title; self.place = place; self.notes = notes
        self.latitude = latitude; self.longitude = longitude
    }

    enum CodingKeys: String, CodingKey { case id, time, title, place, notes, latitude = "lat", longitude = "lng" }

    var hasCoordinate: Bool { latitude != nil && longitude != nil }
}

struct ItineraryDay: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    /// Calendar day as `yyyy-MM-dd` (trip-local), or nil for an undated section.
    var date: String?
    var title: String?
    var items: [ItineraryItem] = []

    var day: Date? { date.flatMap(PostgresDate.parse) }
}

enum ItinerarySourceKind: String, Codable, Sendable {
    case googleDoc = "google_doc", pdf, images, text, manual
}

/// The server copy of a trip's itinerary. Revision 0 means none has been saved yet.
struct TripItinerary: Codable, Hashable, Sendable {
    var tripId: TripID
    var days: [ItineraryDay]
    var sourceKind: ItinerarySourceKind?
    var sourceRef: String?
    var sourceText: String?
    var revision: Int
    var updatedAt: Date?

    static func empty(_ tripID: TripID) -> TripItinerary {
        TripItinerary(tripId: tripID, days: [], sourceKind: nil, sourceRef: nil, sourceText: nil, revision: 0, updatedAt: nil)
    }
}

/// What gets saved. A nil `source` keeps the previously imported source on the server.
struct ItinerarySave: Sendable {
    struct Source: Sendable { var kind: ItinerarySourceKind; var ref: String?; var text: String? }
    var tripID: TripID
    var days: [ItineraryDay]
    var source: Source?
}

enum ItineraryLimits {
    static let maxDays = 90
    static let maxItemsPerDay = 60
    static let maxTitle = 200
    static let maxTime = 20
    static let maxPlace = 300
    static let maxNotes = 2000
    static let maxSourceText = 200_000
    static let maxSourceRef = 2000
    /// Longest text sent to the cloud reader (longer imports use the basic reader).
    static let maxCloudText = 40_000
}
