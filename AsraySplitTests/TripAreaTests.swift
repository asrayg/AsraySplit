@testable import AsraySplit
import XCTest

final class TripAreaTests: XCTestCase {
    func testQueriesUseNameWordsThenTimezoneCity() {
        XCTAssertEqual(TripArea.queries(name: "Lisbon Escape", timezone: "Europe/Lisbon"), ["Lisbon Escape", "Lisbon"])
        XCTAssertEqual(TripArea.queries(name: "Bros Weekend", timezone: "America/New_York"), ["Bros Weekend", "New York"])
        XCTAssertEqual(TripArea.queries(name: "", timezone: "UTC"), [])
    }

    func testTimezoneCity() {
        XCTAssertEqual(TripArea.timezoneCity("America/Los_Angeles"), "Los Angeles")
        XCTAssertEqual(TripArea.timezoneCity("America/Argentina/Buenos_Aires"), "Buenos Aires")
        XCTAssertNil(TripArea.timezoneCity("UTC"))
    }

    func testOnlyAcceptsPlacesNamedInTheQuery() {
        XCTAssertTrue(TripArea.matches(query: "Lisbon Escape", placeNames: ["Lisbon", "Lisbon", "Portugal", "Lisbon"]))
        XCTAssertTrue(TripArea.matches(query: "New York", placeNames: ["New York", "NY", "United States", nil]))
        XCTAssertFalse(TripArea.matches(query: "Bros Weekend", placeNames: ["Springfield", "IL", "United States", "Weekend Ave"]))
        XCTAssertFalse(TripArea.matches(query: "Bros Weekend", placeNames: [nil, nil, nil, "Weekend"]), "trip words aren't places")
    }
}
