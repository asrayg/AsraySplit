import CoreLocation
import MapKit

/// The kinds of places the Map tab can look for. Each maps to Apple's point-of-interest categories,
/// a search phrase for MapKit's natural-language search, and the kind of trip expense it usually is.
enum PlaceCategory: String, CaseIterable, Identifiable, Sendable {
    case restaurants, cafes, bars, bakeries, attractions, museums, beaches, parks

    enum Group: String, CaseIterable, Sendable { case thingsToDo, food, drink }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .restaurants: String(localized: "Restaurants")
        case .cafes: String(localized: "Cafés")
        case .bars: String(localized: "Bars")
        case .bakeries: String(localized: "Bakeries")
        case .attractions: String(localized: "Attractions")
        case .museums: String(localized: "Museums")
        case .beaches: String(localized: "Beaches")
        case .parks: String(localized: "Parks")
        }
    }

    var symbol: String {
        switch self {
        case .restaurants: "fork.knife"
        case .cafes: "cup.and.saucer.fill"
        case .bars: "wineglass.fill"
        case .bakeries: "birthday.cake.fill"
        case .attractions: "star.fill"
        case .museums: "building.columns.fill"
        case .beaches: "beach.umbrella.fill"
        case .parks: "tree.fill"
        }
    }

    /// What MapKit's natural-language search is asked for when no text is typed.
    var searchTerm: String {
        switch self {
        case .restaurants: "restaurants"
        case .cafes: "coffee"
        case .bars: "bars"
        case .bakeries: "bakery"
        case .attractions: "tourist attractions"
        case .museums: "museums"
        case .beaches: "beach"
        case .parks: "parks"
        }
    }

    var group: Group {
        switch self {
        case .restaurants, .cafes, .bakeries: .food
        case .bars: .drink
        case .attractions, .museums, .beaches, .parks: .thingsToDo
        }
    }

    var expenseCategory: ExpenseCategory {
        switch self {
        case .restaurants, .cafes, .bakeries: .food
        case .bars: .drinks
        case .attractions, .museums, .beaches, .parks: .activities
        }
    }

    var poiCategories: [MKPointOfInterestCategory] {
        switch self {
        case .restaurants: return [.restaurant, .foodMarket]
        case .cafes: return [.cafe]
        case .bars: return [.nightlife, .brewery, .winery]
        case .bakeries: return [.bakery]
        case .attractions:
            var list: [MKPointOfInterestCategory] = [.amusementPark, .aquarium, .zoo, .theater, .stadium, .marina]
            #if compiler(>=6.0)
            if #available(iOS 18.0, *) { list += [.landmark, .castle, .fortress, .nationalMonument] }
            #endif
            return list
        case .museums:
            var list: [MKPointOfInterestCategory] = [.museum]
            #if compiler(>=6.0)
            if #available(iOS 18.0, *) { list.append(.planetarium) }
            #endif
            return list
        case .beaches: return [.beach]
        case .parks: return [.park, .nationalPark]
        }
    }

    /// The category for one of Apple's point-of-interest categories, or nil if it isn't one we list.
    static func from(_ poi: MKPointOfInterestCategory?) -> PlaceCategory? {
        guard let poi else { return nil }
        return allCases.first { $0.poiCategories.contains(poi) }
    }
}

extension PlaceCategory.Group {
    var title: String {
        switch self {
        case .thingsToDo: String(localized: "Things to do")
        case .food: String(localized: "Food")
        case .drink: String(localized: "Drinks")
        }
    }

    var searchTerm: String {
        switch self {
        case .thingsToDo: "things to do"
        case .food: "restaurants"
        case .drink: "bars"
        }
    }

    var symbol: String {
        switch self {
        case .thingsToDo: "star.fill"
        case .food: "fork.knife"
        case .drink: "wineglass.fill"
        }
    }
}

/// One place found by search or by pressing on the map.
struct PlaceResult: Identifiable, Equatable, Hashable {
    let id: String
    var name: String
    var category: PlaceCategory?
    var latitude: Double
    var longitude: Double
    var address: String?
    var phone: String?
    var url: URL?
    /// The MapKit item, when the place came from MapKit (opens Maps, place card, Look Around).
    var mapItem: MKMapItem?
    /// True for a spot pressed on the map where no named place was found.
    var isDroppedPin = false

    init(name: String, category: PlaceCategory?, latitude: Double, longitude: Double, address: String? = nil,
         phone: String? = nil, url: URL? = nil, mapItem: MKMapItem? = nil, isDroppedPin: Bool = false) {
        id = Self.makeID(name: name, latitude: latitude, longitude: longitude)
        self.name = name
        self.category = category
        self.latitude = latitude
        self.longitude = longitude
        self.address = address
        self.phone = phone
        self.url = url
        self.mapItem = mapItem
        self.isDroppedPin = isDroppedPin
    }

    init(mapItem: MKMapItem, category fallback: PlaceCategory? = nil) {
        let mark = mapItem.placemark
        self.init(name: mapItem.name ?? String(localized: "Place"),
                  category: PlaceCategory.from(mapItem.pointOfInterestCategory) ?? fallback,
                  latitude: mark.coordinate.latitude, longitude: mark.coordinate.longitude,
                  address: PlaceAddress.format(number: mark.subThoroughfare, street: mark.thoroughfare,
                                               city: mark.locality, region: mark.administrativeArea),
                  phone: mapItem.phoneNumber, url: mapItem.url, mapItem: mapItem)
    }

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    var location: CLLocation { CLLocation(latitude: latitude, longitude: longitude) }

    /// Same name at (almost) the same spot is the same place, even when two searches return it.
    static func makeID(name: String, latitude: Double, longitude: Double) -> String {
        "\(name.lowercased())|\(String(format: "%.4f", latitude))|\(String(format: "%.4f", longitude))"
    }

    static func == (lhs: PlaceResult, rhs: PlaceResult) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// An Apple Maps item for opening directions, built from the coordinate if search didn't provide one.
    var mapsItem: MKMapItem {
        if let mapItem { return mapItem }
        let item = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        item.name = name
        return item
    }
}

enum PlaceAddress {
    /// "Rua Augusta 24, Lisbon" style: street and number, then the city (or region if there's no city).
    static func format(number: String?, street: String?, city: String?, region: String?) -> String? {
        let streetLine = [street, number].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        let place = [city, region].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        let parts = [streetLine.isEmpty ? nil : streetLine, place].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

enum PlaceDistance {
    /// Short walking-scale distance: "80 m", "450 m", "1.2 km", "12 km" or "300 ft", "0.6 mi", "14 mi".
    static func format(meters: Double, metric: Bool = Locale.current.measurementSystem == .metric) -> String {
        let meters = max(0, meters)
        if metric {
            if meters < 950 { return "\(max(10, Int((meters / 10).rounded()) * 10)) m" }
            let km = meters / 1000
            return km < 10 ? String(format: "%.1f km", km) : "\(Int(km.rounded())) km"
        }
        let miles = meters / 1609.344
        if miles < 0.1 { return "\(max(50, Int((meters * 3.28084 / 50).rounded()) * 50)) ft" }
        return miles < 10 ? String(format: "%.1f mi", miles) : "\(Int(miles.rounded())) mi"
    }
}

enum PlaceSorting {
    /// Nearest first; ties (or places at the same spot) by name so the order never jumps around.
    static func byDistance(_ places: [PlaceResult], from origin: CLLocation) -> [PlaceResult] {
        let measured: [(place: PlaceResult, meters: CLLocationDistance)] = places.map { ($0, $0.location.distance(from: origin)) }
        let sorted = measured.sorted { (a, b) -> Bool in
            if a.meters != b.meters { return a.meters < b.meters }
            return a.place.name.localizedCaseInsensitiveCompare(b.place.name) == .orderedAscending
        }
        return sorted.map { $0.place }
    }

    /// Drops repeats (same name at the same spot), keeping the first.
    static func unique(_ places: [PlaceResult]) -> [PlaceResult] {
        var seen = Set<String>()
        return places.filter { seen.insert($0.id).inserted }
    }
}

enum PlaceGrouping {
    /// "Popular nearby": up to `limit` places per group, in the order search ranked them, without the place
    /// itself and without repeats across groups.
    static func popular(_ found: [PlaceCategory.Group: [PlaceResult]], excluding id: String?, limit: Int = 5) -> [(PlaceCategory.Group, [PlaceResult])] {
        var seen = Set<String>(id.map { [$0] } ?? [])
        return PlaceCategory.Group.allCases.compactMap { group in
            let places = (found[group] ?? []).filter { seen.insert($0.id).inserted }.prefix(limit)
            return places.isEmpty ? nil : (group, Array(places))
        }
    }
}

/// What "Split a bill here" fills in on a new expense.
struct ExpensePrefill: Equatable, Hashable, Sendable {
    var title: String
    var merchant: String
    var category: ExpenseCategory

    static func from(_ place: PlaceResult) -> ExpensePrefill {
        let name = String(place.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
        return ExpensePrefill(title: name, merchant: place.isDroppedPin ? "" : name, category: place.category?.expenseCategory ?? .other)
    }
}

/// Adding a place to the trip's shared plan.
enum ItineraryPlanning {
    enum Failure: Error, Equatable { case dayFull, tooManyDays }

    static func item(for place: PlaceResult, time: String?) -> ItineraryItem {
        let trimmedTime = time?.trimmingCharacters(in: .whitespacesAndNewlines)
        return ItineraryItem(time: trimmedTime.flatMap { $0.isEmpty ? nil : String($0.prefix(ItineraryLimits.maxTime)) },
                             title: String(place.name.prefix(ItineraryLimits.maxTitle)),
                             place: String((place.address ?? place.name).prefix(ItineraryLimits.maxPlace)),
                             notes: place.category.map { $0.title })
    }

    /// The plan's days with the place added on `date` (`yyyy-MM-dd`, or nil for the undated section).
    /// A new day is inserted in date order; undated days stay last.
    static func adding(_ place: PlaceResult, on date: String?, time: String?, to days: [ItineraryDay]) throws -> [ItineraryDay] {
        var days = days
        let item = item(for: place, time: time)
        if let index = days.firstIndex(where: { $0.date == date }) {
            guard days[index].items.count < ItineraryLimits.maxItemsPerDay else { throw Failure.dayFull }
            days[index].items.append(item)
            return days
        }
        guard days.count < ItineraryLimits.maxDays else { throw Failure.tooManyDays }
        let day = ItineraryDay(date: date, title: nil, items: [item])
        let position = days.firstIndex { existing in
            guard let date else { return false }
            guard let other = existing.date else { return true }
            return other > date
        } ?? days.count
        days.insert(day, at: position)
        return days
    }

    /// Days to offer: every day of the trip (up to the limit), plus any dated day already in the plan.
    static func dayOptions(start: Date?, end: Date?, existing: [ItineraryDay]) -> [String] {
        var days = Set(existing.compactMap(\.date))
        if let start, let end, start <= end {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            var day = start
            while day <= end && days.count < ItineraryLimits.maxDays {
                days.insert(PostgresDate.day(day))
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
        }
        return days.sorted()
    }
}
