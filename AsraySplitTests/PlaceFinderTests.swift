@testable import AsraySplit
import CoreLocation
import MapKit
import XCTest

final class PlaceFinderTests: XCTestCase {
    private let lisbon = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 38.7223, longitude: -9.1393),
                                            span: MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05))

    private func place(_ name: String, _ lat: Double, _ lon: Double, _ category: PlaceCategory? = .restaurants) -> PlaceResult {
        PlaceResult(name: name, category: category, latitude: lat, longitude: lon)
    }

    // MARK: Categories

    func testCategoryMappingFromApplePOICategories() {
        XCTAssertEqual(PlaceCategory.from(.restaurant), .restaurants)
        XCTAssertEqual(PlaceCategory.from(.foodMarket), .restaurants)
        XCTAssertEqual(PlaceCategory.from(.cafe), .cafes)
        XCTAssertEqual(PlaceCategory.from(.nightlife), .bars)
        XCTAssertEqual(PlaceCategory.from(.winery), .bars)
        XCTAssertEqual(PlaceCategory.from(.bakery), .bakeries)
        XCTAssertEqual(PlaceCategory.from(.museum), .museums)
        XCTAssertEqual(PlaceCategory.from(.beach), .beaches)
        XCTAssertEqual(PlaceCategory.from(.nationalPark), .parks)
        XCTAssertEqual(PlaceCategory.from(.zoo), .attractions)
        XCTAssertNil(PlaceCategory.from(.gasStation))
        XCTAssertNil(PlaceCategory.from(nil))
    }

    func testEveryCategoryHasAGroupExpenseCategoryAndUniquePOIs() {
        var seen = Set<MKPointOfInterestCategory>()
        for category in PlaceCategory.allCases {
            XCTAssertFalse(category.poiCategories.isEmpty, "\(category)")
            XCTAssertFalse(category.searchTerm.isEmpty)
            for poi in category.poiCategories { XCTAssertTrue(seen.insert(poi).inserted, "\(poi.rawValue) is in two categories") }
        }
        XCTAssertEqual(PlaceCategory.bars.expenseCategory, .drinks)
        XCTAssertEqual(PlaceCategory.museums.expenseCategory, .activities)
        XCTAssertEqual(PlaceCategory.bakeries.group, .food)
    }

    // MARK: Distance

    func testMetricDistances() {
        XCTAssertEqual(PlaceDistance.format(meters: 0, metric: true), "10 m")
        XCTAssertEqual(PlaceDistance.format(meters: 84, metric: true), "80 m")
        XCTAssertEqual(PlaceDistance.format(meters: 449, metric: true), "450 m")
        XCTAssertEqual(PlaceDistance.format(meters: 1_234, metric: true), "1.2 km")
        XCTAssertEqual(PlaceDistance.format(meters: 12_400, metric: true), "12 km")
        XCTAssertEqual(PlaceDistance.format(meters: -5, metric: true), "10 m")
    }

    func testImperialDistances() {
        XCTAssertEqual(PlaceDistance.format(meters: 90, metric: false), "300 ft")
        XCTAssertEqual(PlaceDistance.format(meters: 1_000, metric: false), "0.6 mi")
        XCTAssertEqual(PlaceDistance.format(meters: 30_000, metric: false), "19 mi")
    }

    func testSortsNearestFirstWithStableTies() {
        let origin = CLLocation(latitude: 38.7223, longitude: -9.1393)
        let far = place("Far", 38.80, -9.20)
        let near = place("Near", 38.7225, -9.1395)
        let b = place("B twin", 38.73, -9.14)
        let a = place("A twin", 38.73, -9.14)
        XCTAssertEqual(PlaceSorting.byDistance([far, b, near, a], from: origin).map(\.name), ["Near", "A twin", "B twin", "Far"])
    }

    func testUniqueDropsTheSamePlaceFoundTwice() {
        let one = place("Taberna", 38.71101, -9.13661)
        let again = place("taberna", 38.71102, -9.13662)
        let other = place("Taberna", 38.72, -9.13)
        XCTAssertEqual(PlaceSorting.unique([one, again, other]).count, 2)
    }

    func testAddressFormatting() {
        XCTAssertEqual(PlaceAddress.format(number: "24", street: "Rua Augusta", city: "Lisbon", region: "Lisboa"), "Rua Augusta 24, Lisbon")
        XCTAssertEqual(PlaceAddress.format(number: nil, street: nil, city: nil, region: "Algarve"), "Algarve")
        XCTAssertNil(PlaceAddress.format(number: " ", street: nil, city: "", region: nil))
    }

    // MARK: Query building

    func testQueryNeedsAChipOrTwoTypedCharacters() {
        XCTAssertNil(PlaceQuery.make(text: "", category: nil, region: lisbon))
        XCTAssertNil(PlaceQuery.make(text: " t ", category: nil, region: lisbon))
        XCTAssertEqual(PlaceQuery.make(text: "", category: .cafes, region: lisbon)?.phrase, "coffee")
        XCTAssertEqual(PlaceQuery.make(text: "", category: .cafes, region: lisbon)?.category, .cafes)
        let typed = PlaceQuery.make(text: "  tacos ", category: .restaurants, region: lisbon)
        XCTAssertEqual(typed?.phrase, "tacos")
        XCTAssertNil(typed?.category, "typed text searches everything, not just the chip")
    }

    func testQueryClampsTheSearchArea() {
        let world = MKCoordinateRegion(center: lisbon.center, span: MKCoordinateSpan(latitudeDelta: 80, longitudeDelta: 120))
        XCTAssertEqual(PlaceQuery.make(text: "", category: .bars, region: world)?.spanLatitude, PlaceQuery.maximumSpan)
        let tiny = MKCoordinateRegion(center: lisbon.center, span: MKCoordinateSpan(latitudeDelta: 0.0001, longitudeDelta: 0.0001))
        XCTAssertEqual(PlaceQuery.make(text: "", category: .bars, region: tiny)?.spanLongitude, PlaceQuery.minimumSpan)
    }

    // MARK: Debounced search

    @MainActor
    func testTypingIsDebouncedIntoOneSearch() async {
        let stub = StubPlaceSearch()
        let model = PlaceSearchModel(service: stub, delay: .milliseconds(80))
        model.region = lisbon
        model.text = "ca"
        model.text = "caf"
        model.text = "café"
        await model.settle()
        XCTAssertEqual(stub.searches.map(\.phrase), ["café"])
        XCTAssertEqual(model.results.map(\.name), ["Café Central"])
        XCTAssertEqual(model.phase, .loaded)
    }

    @MainActor
    func testChipSearchesImmediatelyAndClearResets() async {
        let stub = StubPlaceSearch()
        let model = PlaceSearchModel(service: stub, delay: .seconds(5))
        model.region = lisbon
        model.category = .restaurants
        await model.settle()
        XCTAssertEqual(model.results.map(\.name), ["Taberna da Rua"])
        model.clear()
        XCTAssertTrue(model.results.isEmpty)
        XCTAssertEqual(model.phase, .idle)
        XCTAssertFalse(model.isActive)
    }

    @MainActor
    func testNoResultsAndFailureStates() async {
        let model = PlaceSearchModel(service: FailingSearch(), delay: .zero)
        model.region = lisbon
        model.text = "anything"
        await model.settle()
        if case .failed(let message) = model.phase { XCTAssertFalse(message.isEmpty) } else { XCTFail("expected failure, got \(model.phase)") }

        let empty = PlaceSearchModel(service: StubPlaceSearch(), delay: .zero)
        empty.region = lisbon
        empty.text = "zzzz"
        await empty.settle()
        XCTAssertEqual(empty.phase, .empty)
    }

    @MainActor
    func testNoMapRegionMeansNoSearch() async {
        let stub = StubPlaceSearch()
        let model = PlaceSearchModel(service: stub, delay: .zero)
        model.category = .bars
        await model.settle()
        XCTAssertTrue(stub.searches.isEmpty)
        XCTAssertEqual(model.phase, .idle)
    }

    // MARK: Popular nearby

    func testPopularGroupsExcludeThePlaceAndRepeats() {
        let center = place("Castle", 38.7139, -9.1335, .attractions)
        let museum = place("Museum", 38.72, -9.12, .museums)
        let taberna = place("Taberna", 38.711, -9.1366)
        let found: [PlaceCategory.Group: [PlaceResult]] = [
            .thingsToDo: [center, museum],
            .food: [taberna, museum],
            .drink: [],
        ]
        let groups = PlaceGrouping.popular(found, excluding: center.id)
        XCTAssertEqual(groups.map(\.0), [.thingsToDo, .food])
        XCTAssertEqual(groups[0].1.map(\.name), ["Museum"])
        XCTAssertEqual(groups[1].1.map(\.name), ["Taberna"], "a place shows once, in its first group")
        let many = (0..<9).map { place("P\($0)", 38.7 + Double($0) / 100, -9.1) }
        XCTAssertEqual(PlaceGrouping.popular([.food: many], excluding: nil, limit: 5).first?.1.count, 5)
    }

    // MARK: Trip actions

    func testExpensePrefillFromPlace() {
        let bar = place("  Bar Alto ", 38.713, -9.144, .bars)
        XCTAssertEqual(ExpensePrefill.from(bar), ExpensePrefill(title: "Bar Alto", merchant: "Bar Alto", category: .drinks))
        var pin = place("Rua Augusta 24", 38.71, -9.13, nil)
        pin.isDroppedPin = true
        XCTAssertEqual(ExpensePrefill.from(pin), ExpensePrefill(title: "Rua Augusta 24", merchant: "", category: .other))
        XCTAssertEqual(ExpensePrefill.from(place(String(repeating: "x", count: 300), 1, 1)).title.count, 100)
    }

    @MainActor
    func testEditorModelAppliesPrefill() {
        let trip = makeTrip(currency: .eur)
        let model = ExpenseEditorModel(trip: trip, me: trip.participants.first?.id)
        model.apply(ExpensePrefill(title: "Taberna da Rua", merchant: "Taberna da Rua", category: .food))
        XCTAssertEqual(model.title, "Taberna da Rua")
        XCTAssertEqual(model.merchant, "Taberna da Rua")
        XCTAssertEqual(model.category, .food)
    }

    func testItineraryItemFromPlace() {
        var taberna = place("Taberna da Rua", 38.711, -9.1366)
        taberna.address = "Rua Augusta 24, Lisbon"
        let item = ItineraryPlanning.item(for: taberna, time: " 7:30 PM ")
        XCTAssertEqual(item.title, "Taberna da Rua")
        XCTAssertEqual(item.place, "Rua Augusta 24, Lisbon")
        XCTAssertEqual(item.time, "7:30 PM")
        XCTAssertEqual(item.notes, "Restaurants")
        XCTAssertNil(ItineraryPlanning.item(for: taberna, time: "  ").time)
    }

    func testAddingToPlanAppendsOrInsertsInDateOrder() throws {
        let museum = place("Museu", 38.72, -9.11, .museums)
        let existing = [
            ItineraryDay(date: "2026-12-13", title: "Arrive", items: [ItineraryItem(title: "Check in")]),
            ItineraryDay(date: "2026-12-15", title: nil, items: []),
            ItineraryDay(date: nil, title: "Ideas", items: []),
        ]
        let appended = try ItineraryPlanning.adding(museum, on: "2026-12-13", time: nil, to: existing)
        XCTAssertEqual(appended[0].items.map(\.title), ["Check in", "Museu"])
        XCTAssertEqual(appended.count, 3)

        let inserted = try ItineraryPlanning.adding(museum, on: "2026-12-14", time: "10:00", to: existing)
        XCTAssertEqual(inserted.map(\.date), ["2026-12-13", "2026-12-14", "2026-12-15", nil])

        let undated = try ItineraryPlanning.adding(museum, on: nil, time: nil, to: existing)
        XCTAssertEqual(undated.last?.items.map(\.title), ["Museu"])
        XCTAssertEqual(undated.count, 3)

        let fresh = try ItineraryPlanning.adding(museum, on: "2026-12-20", time: nil, to: [])
        XCTAssertEqual(fresh.map(\.date), ["2026-12-20"])
    }

    func testAddingToAFullDayFails() {
        let full = [ItineraryDay(date: "2026-12-13", title: nil, items: (0..<ItineraryLimits.maxItemsPerDay).map { ItineraryItem(title: "\($0)") })]
        XCTAssertThrowsError(try ItineraryPlanning.adding(place("X", 1, 1), on: "2026-12-13", time: nil, to: full)) {
            XCTAssertEqual($0 as? ItineraryPlanning.Failure, .dayFull)
        }
    }

    func testDayOptionsCoverTheTripAndExistingDays() {
        let start = PostgresDate.parse("2026-12-13")!
        let end = PostgresDate.parse("2026-12-15")!
        let existing = [ItineraryDay(date: "2026-12-20", title: nil, items: []), ItineraryDay(date: nil, title: nil, items: [])]
        XCTAssertEqual(ItineraryPlanning.dayOptions(start: start, end: end, existing: existing),
                       ["2026-12-13", "2026-12-14", "2026-12-15", "2026-12-20"])
        XCTAssertEqual(ItineraryPlanning.dayOptions(start: nil, end: nil, existing: []), [])
        XCTAssertEqual(ItineraryPlanning.dayOptions(start: end, end: start, existing: []), [], "backwards dates offer nothing")
    }
}

@MainActor
private final class FailingSearch: PlaceSearching {
    func search(_ query: PlaceQuery) async throws -> [PlaceResult] { throw PlaceSearchError.unavailable }
    func place(at coordinate: CLLocationCoordinate2D) async -> PlaceResult { PlaceResult(name: "x", category: nil, latitude: 0, longitude: 0) }
    func popular(around coordinate: CLLocationCoordinate2D) async -> [PlaceCategory.Group: [PlaceResult]] { [:] }
}
