import CoreLocation
import MapKit
import XCTest
@testable import AsraySplit

final class ItineraryPlusTests: XCTestCase {
    // MARK: Clock

    func testClockReadsCommonTimes() {
        XCTAssertEqual(ItineraryClock.minutes("9:30 AM"), 9 * 60 + 30)
        XCTAssertEqual(ItineraryClock.minutes("9am"), 9 * 60)
        XCTAssertEqual(ItineraryClock.minutes("7.30 p.m."), 19 * 60 + 30)
        XCTAssertEqual(ItineraryClock.minutes("14:00"), 14 * 60)
        XCTAssertEqual(ItineraryClock.minutes("12:15 AM"), 15)
        XCTAssertEqual(ItineraryClock.minutes("12 PM"), 12 * 60)
        XCTAssertEqual(ItineraryClock.minutes("10–11 AM"), 10 * 60, "a range starts at its first time")
        XCTAssertEqual(ItineraryClock.minutes("Noon"), 12 * 60)
        XCTAssertNil(ItineraryClock.minutes("Morning"))
        XCTAssertNil(ItineraryClock.minutes("3"), "a bare number isn't a time")
        XCTAssertNil(ItineraryClock.minutes("25:00"))
        XCTAssertNil(ItineraryClock.minutes("13 PM"))
    }

    // MARK: Merge

    private func day(_ date: String?, _ items: [ItineraryItem], title: String? = nil) -> ItineraryDay {
        ItineraryDay(date: date, title: title, items: items)
    }

    func testMergeUpdatesMatchingStopsInsteadOfDuplicating() {
        let brunch = ItineraryItem(time: "9:30 AM", title: "Brunch", place: "Pinky’s", latitude: 18.4, longitude: -66.0)
        let beach = ItineraryItem(time: "11:30 AM", title: "Condado Beach")
        let existing = [day("2026-11-27", [brunch, beach])]
        let imported = [day("2026-11-27", [
            ItineraryItem(time: "10:00 AM", title: "brunch", place: "Pinky’s", notes: "Book a table"),   // same title → updated
            ItineraryItem(time: "11:30 AM", title: "Condado Beach"),                                        // unchanged
            ItineraryItem(time: "2:00 PM", title: "Lunch in Old San Juan"),                                 // new
            ItineraryItem(time: "8:00 AM", title: "Coffee"),                                                // new, goes first
        ]), day("2026-11-28", [ItineraryItem(title: "El Yunque")])]
        let (days, summary) = ItineraryValidator.merge(imported, into: existing)
        XCTAssertEqual(summary, .init(added: 3, updated: 1, unchanged: 1))
        XCTAssertEqual(days.map(\.date), ["2026-11-27", "2026-11-28"])
        XCTAssertEqual(days[0].items.map(\.title), ["Coffee", "Brunch", "Condado Beach", "Lunch in Old San Juan"], "titles edited in the app are kept")
        let merged = days[0].items[1]
        XCTAssertEqual(merged.id, brunch.id, "keeps its id (alarms, reminders)")
        XCTAssertEqual(merged.time, "10:00 AM")
        XCTAssertEqual(merged.notes, "Book a table")
        XCTAssertEqual(merged.latitude, 18.4, "same place keeps its pin")
    }

    func testMergeMatchesSameTimeWithLongerTitleAndDropsPinWhenPlaceChanges() {
        let existing = [day("2026-11-27", [ItineraryItem(time: "7:30 PM", title: "Dinner", place: "Vagón", latitude: 1, longitude: 2)])]
        let imported = [day("2026-11-27", [ItineraryItem(time: "7:30 PM", title: "Dinner at Bebo’s", place: "Bebo’s Café")])]
        let (days, summary) = ItineraryValidator.merge(imported, into: existing)
        XCTAssertEqual(summary.updated, 1)
        XCTAssertEqual(days[0].items.count, 1)
        XCTAssertEqual(days[0].items[0].place, "Bebo’s Café")
        XCTAssertNil(days[0].items[0].latitude, "a new place needs a new pin")
    }

    func testMergeNeverRemovesAndMatchesEachExistingStopOnce() {
        let existing = [day("2026-11-27", [ItineraryItem(title: "Beach"), ItineraryItem(title: "Museum")])]
        let imported = [day("2026-11-27", [ItineraryItem(title: "Beach"), ItineraryItem(title: "Beach")])]
        let (days, summary) = ItineraryValidator.merge(imported, into: existing)
        XCTAssertEqual(days[0].items.map(\.title), ["Beach", "Museum", "Beach"])
        XCTAssertEqual(summary, .init(added: 1, updated: 0, unchanged: 1))
    }

    func testValidatorKeepsOnlyValidPins() {
        let result = ItineraryValidator.validate([day("2026-11-27", [
            ItineraryItem(title: "A", place: "Somewhere", latitude: 10, longitude: 20),
            ItineraryItem(title: "B", place: "Bad", latitude: 100, longitude: 20),
            ItineraryItem(title: "C", latitude: 10, longitude: 20),
        ])], tripStart: nil, tripEnd: nil)
        XCTAssertEqual(result.days[0].items.map(\.latitude), [10, nil, nil], "no pin without a place, or out of range")
    }

    func testCoordinatesUseShortJSONKeys() throws {
        let data = try JSONEncoder().encode(ItineraryItem(title: "A", place: "P", latitude: 1.5, longitude: 2.5))
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(json.contains("\"lat\":1.5") && json.contains("\"lng\":2.5"), json)
        let decoded = try JSONDecoder().decode(ItineraryItem.self, from: Data(#"{"id":"\#(UUID().uuidString)","title":"Old"}"#.utf8))
        XCTAssertNil(decoded.latitude, "plans saved before pins still decode")
    }

    // MARK: Pins

    func testLocatorFindsPlacesOnceAndSkipsFarAwayHits() async {
        let lisbon = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 38.72, longitude: -9.14), span: MKCoordinateSpan(latitudeDelta: 1, longitudeDelta: 1))
        let calls = Counter()
        let lookup: ItineraryPlaceLocator.Lookup = { query, _ in
            await calls.add(query)
            if query == "Vagón" { return CLLocationCoordinate2D(latitude: 40.4, longitude: -3.7) } // Madrid: wrong city
            return CLLocationCoordinate2D(latitude: 38.69, longitude: -9.21)
        }
        let days = [day("2026-12-18", [
            ItineraryItem(title: "Tower", place: "Torre de Belém"),
            ItineraryItem(title: "Again", place: "torre de belém"),
            ItineraryItem(title: "Dinner", place: "Vagón"),
            ItineraryItem(title: "Walk"),
            ItineraryItem(title: "Kept", place: "Known", latitude: 1, longitude: 1),
        ])]
        let located = await ItineraryPlaceLocator.locate(days, near: lisbon, lookup: lookup)
        let items = located[0].items
        XCTAssertEqual(items[0].latitude, 38.69)
        XCTAssertEqual(items[1].latitude, 38.69, "same place reuses the lookup")
        XCTAssertNil(items[2].latitude, "a hit in another country is ignored")
        XCTAssertNil(items[3].latitude, "no place, no lookup")
        XCTAssertEqual(items[4].latitude, 1, "existing pins are kept")
        let count = await calls.count
        XCTAssertEqual(count, 2)
    }

    func testPlanPinsOnTheMap() {
        let places = TripPlace.fromPlan([
            day("2026-12-18", [ItineraryItem(time: "9:30 AM", title: "Breakfast", place: "Pastéis de Belém", latitude: 38.69, longitude: -9.20),
                               ItineraryItem(title: "No pin", place: "Nowhere")]),
            day("2026-12-19", [ItineraryItem(title: "Check in", place: "Alfama Apartment", latitude: 38.71, longitude: -9.13)]),
        ])
        XCTAssertEqual(places.map(\.name), ["Pastéis de Belém", "Alfama Apartment"])
        XCTAssertEqual(places[0].kind, .food)
        XCTAssertEqual(places[1].kind, .stay)
        XCTAssertEqual(places[0].detail, "9:30 AM · Breakfast")
        XCTAssertNotEqual(places[0].day, places[1].day)
        XCTAssertTrue(places[0].day?.hasPrefix("Fri") == true, places[0].day ?? "")
    }

    // MARK: Reminders

    func testRemindersForTheNextTwoDaysInTripTime() throws {
        let trip = UUID()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Lisbon")!
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 7)))
        let days = [
            day("2026-12-18", [ItineraryItem(time: "9:30 AM", title: "Breakfast", place: "Pastéis"), ItineraryItem(time: "Morning", title: "Walk"),
                               ItineraryItem(time: "7:15 AM", title: "Too soon")], title: "Belém"),
            day("2026-12-19", [ItineraryItem(time: "8:00 PM", title: "Fado")]),
            day("2026-12-25", [ItineraryItem(time: "9:00 AM", title: "Too far")]),
        ]
        let reminders = PlanReminders.make(tripID: trip, tripName: "Lisbon", timezone: "Europe/Lisbon", days: days, now: now)
        let fires = reminders.map { calendar.dateComponents([.day, .hour, .minute], from: $0.fireDate) }
        // Dec 18: the 7:15 stop already passed its reminder and moved the morning summary to 6:15 (also past).
        XCTAssertEqual(reminders.map(\.title), ["Up next · 9:30 AM", "Today in Lisbon", "Up next · 8:00 PM"])
        XCTAssertEqual(fires[0], DateComponents(day: 18, hour: 9, minute: 0))
        XCTAssertEqual(fires[1], DateComponents(day: 19, hour: 8, minute: 0))
        XCTAssertEqual(fires[2], DateComponents(day: 19, hour: 19, minute: 30))
        XCTAssertEqual(reminders[0].body, "Breakfast · Pastéis")
        XCTAssertEqual(reminders[1].body, "8:00 PM Fado")
        XCTAssertEqual(Set(reminders.map(\.id)).count, reminders.count)
    }

    // MARK: Suggestions

    func testGapsSuggestMissingMealsAndEvening() {
        let busy = day("2026-12-18", [ItineraryItem(time: "9:00 AM", title: "Breakfast"), ItineraryItem(time: "1:00 PM", title: "Lunch"),
                                      ItineraryItem(time: "8:00 PM", title: "Dinner"), ItineraryItem(time: "10:00 PM", title: "Bar crawl")])
        XCTAssertEqual(PlanSuggestions.gaps(in: busy).map(\.label), [])
        let light = day("2026-12-18", [ItineraryItem(time: "10:00 AM", title: "Museum")])
        XCTAssertEqual(PlanSuggestions.gaps(in: light).map(\.label), ["Breakfast", "Lunch", "Dinner", "Drinks"])
        let empty = day("2026-12-18", [])
        XCTAssertTrue(PlanSuggestions.gaps(in: empty).map(\.label).contains("Something to do"))
    }

    func testModelLabelsAreCleaned() {
        XCTAssertEqual(PlanSuggestions.cleanLabel("  Sunset viewpoint!! "), "Sunset viewpoint")
        XCTAssertNil(PlanSuggestions.cleanLabel("🙂"))
        XCTAssertEqual(PlanSuggestions.cleanLabel(String(repeating: "a", count: 50))?.count, 24)
    }

    // MARK: Readers

    @MainActor
    func testCloudReaderIsUsedOnlyWhenTheIPhoneCantHelp() async {
        let model = ItineraryImportModel(tripID: UUID(), tripStart: PostgresDate.parse("2026-11-26"), tripEnd: PostgresDate.parse("2026-12-01"))
        let text = "Nov 27\n9am A\n10am B"
        let good = [ItineraryDay(date: "2026-11-27", title: "From cloud", items: ["A", "B"].map { ItineraryItem(title: $0) })]
        let cloudCalls = Counter()
        model.structureWithAI = { _, _, _ in nil }
        model.structureInCloud = { _ in await cloudCalls.add("x"); return good }
        let result = await model.structure(text)
        XCTAssertEqual(result.1, .cloud)
        XCTAssertEqual(result.0.days.first?.title, "From cloud")

        model.structureWithAI = { _, _, _ in good }
        _ = await model.structure(text)
        let count = await cloudCalls.count
        XCTAssertEqual(count, 1, "the on-device result wins without calling the cloud")

        model.structureWithAI = { _, _, _ in nil }
        model.structureInCloud = { _ in nil }
        let fallback = await model.structure(text)
        XCTAssertEqual(fallback.1, .basic)
        XCTAssertEqual(fallback.0.itemCount, 2)
    }
}

private actor Counter {
    private(set) var queries: [String] = []
    var count: Int { queries.count }
    func add(_ query: String) { queries.append(query) }
}
