import XCTest
@testable import AsraySplit

final class GoogleDocLinkTests: XCTestCase {
    let id = "1AbCdEfGhIjKlMnOpQrStUvWxYz_0123456789-xy"

    func testEditLinkBecomesTextExport() {
        XCTAssertEqual(GoogleDocLink.exportURL(from: "https://docs.google.com/document/d/\(id)/edit?usp=sharing")?.absoluteString,
                       "https://docs.google.com/document/d/\(id)/export?format=txt")
    }

    func testAccountScopedAndSchemelessLinks() {
        XCTAssertEqual(GoogleDocLink.kind(from: "https://docs.google.com/document/u/1/d/\(id)/edit#heading=h.x"), .document(id: id))
        XCTAssertEqual(GoogleDocLink.kind(from: "  docs.google.com/document/d/\(id)  "), .document(id: id))
        XCTAssertEqual(GoogleDocLink.kind(from: "https://drive.google.com/open?id=\(id)"), .document(id: id))
    }

    func testPublishedDocUsesPubTextOutput() {
        XCTAssertEqual(GoogleDocLink.exportURL(from: "https://docs.google.com/document/d/e/2PACX-\(id)/pub")?.absoluteString,
                       "https://docs.google.com/document/d/e/2PACX-\(id)/pub?output=txt")
    }

    func testRejectsOtherLinks() {
        XCTAssertNil(GoogleDocLink.kind(from: "https://docs.google.com/spreadsheets/d/\(id)/edit"))
        XCTAssertNil(GoogleDocLink.kind(from: "https://evil.example.com/document/d/\(id)/edit"))
        XCTAssertNil(GoogleDocLink.kind(from: "https://docs.google.com/document/d/short/edit"))
        XCTAssertNil(GoogleDocLink.kind(from: "not a link"))
        XCTAssertTrue(GoogleDocLink.isDriveFile("https://drive.google.com/file/d/\(id)/view"))
    }

    func testPrivateDocResponsesExplainSharing() {
        let html = Data("<html>Sign in</html>".utf8)
        XCTAssertThrowsError(try GoogleDocLink.interpret(data: html, statusCode: 200, mimeType: "text/html", finalHost: "accounts.google.com")) {
            XCTAssertEqual($0 as? ItineraryImportError, .privateDoc)
        }
        XCTAssertThrowsError(try GoogleDocLink.interpret(data: Data(), statusCode: 401, mimeType: nil, finalHost: "docs.google.com")) {
            XCTAssertEqual($0 as? ItineraryImportError, .privateDoc)
        }
        XCTAssertThrowsError(try GoogleDocLink.interpret(data: html, statusCode: 200, mimeType: "text/html", finalHost: "docs.google.com")) {
            XCTAssertEqual($0 as? ItineraryImportError, .privateDoc)
        }
        XCTAssertEqual(try GoogleDocLink.interpret(data: Data("\u{FEFF}Day 1".utf8), statusCode: 200, mimeType: "text/plain", finalHost: "docs.google.com"), "Day 1")
        XCTAssertTrue(ItineraryImportError.privateDoc.errorDescription!.contains("Anyone with the link"))
    }
}

final class ItineraryTextParserTests: XCTestCase {
    let start = PostgresDate.parse("2026-11-26")!
    let end = PostgresDate.parse("2026-12-01")!
    var parser: ItineraryTextParser { ItineraryTextParser(tripStart: start, tripEnd: end) }

    func testGoogleDocStyleItinerary() {
        let text = """
        Puerto Rico Thanksgiving 🇵🇷
        Nov 26 – Dec 1

        Thu, Nov 26 – Arrival
        3:00 PM Asray lands in San Juan
        4pm Airbnb check-in
        5:00 PM - Explore Condado
          - Beach walk
          - Groceries
        9:00 PM Dinner @ Vagon

        Friday, November 27: Old San Juan
        9:30 AM Brunch
        Location: Pinky's Condado
        11:30am–1pm Condado Beach
        14:00 Lunch in Old San Juan
        """
        let days = parser.parse(text)
        XCTAssertEqual(days.map(\.date), ["2026-11-26", "2026-11-27"])
        XCTAssertEqual(days[0].title, "Arrival")
        XCTAssertEqual(days[0].items.map(\.time), ["3:00 PM", "4:00 PM", "5:00 PM", "9:00 PM"])
        XCTAssertEqual(days[0].items[2].title, "Explore Condado")
        XCTAssertEqual(days[0].items[2].notes, "Beach walk\nGroceries")
        XCTAssertEqual(days[0].items[3].title, "Dinner")
        XCTAssertEqual(days[0].items[3].place, "Vagon")
        XCTAssertEqual(days[1].title, "Old San Juan")
        XCTAssertEqual(days[1].items[0].place, "Pinky's Condado")
        XCTAssertEqual(days[1].items[1].time, "11:30 AM–1:00 PM")
        XCTAssertEqual(days[1].items[1].title, "Condado Beach")
        XCTAssertEqual(days[1].items[2].time, "2:00 PM")
    }

    func testDayNumbersAndBulletsWithoutTimes() {
        let text = """
        Day 1 - Arrive
        • Pick up rental car
        • Check in
        Day 2
        Morning: El Yunque hike
        Afternoon - Luquillo Beach
        Evening: Kiosks
        """
        let days = parser.parse(text)
        XCTAssertEqual(days.map(\.date), ["2026-11-26", "2026-11-27"])
        XCTAssertEqual(days[0].title, "Arrive")
        XCTAssertEqual(days[0].items.map(\.title), ["Pick up rental car", "Check in"])
        XCTAssertNil(days[1].title)
        XCTAssertEqual(days[1].items.map(\.time), ["Morning", "Afternoon", "Evening"])
        XCTAssertEqual(days[1].items.map(\.title), ["El Yunque hike", "Luquillo Beach", "Kiosks"])
    }

    func testScreenshotOCRStyleWithNumericAndDayFirstDates() {
        let text = """
        11/28 Sat
        8:30 Wake up
        10:15 Drive to El Yunque
        Page 2 of 3
        29 November
        12 pm Icacos boat trip
        Sunday brunch with everyone
        """
        let days = parser.parse(text)
        XCTAssertEqual(days.map(\.date), ["2026-11-28", "2026-11-29"])
        XCTAssertEqual(days[0].items.map(\.time), ["8:30", "10:15"])
        XCTAssertEqual(days[1].items.first?.time, "12:00 PM")
        // "Sunday brunch" is not a day header; it is a note on the timed item above it.
        XCTAssertEqual(days[1].items.count, 1)
        XCTAssertEqual(days[1].items[0].notes, "Sunday brunch with everyone")
    }

    func testWeekdayHeadersResolveWithinTrip() {
        let days = parser.parse("Saturday\n9am Hike\nMonday – Beach day\n10am Paddleboard")
        XCTAssertEqual(days.map(\.date), ["2026-11-28", "2026-11-30"])
        XCTAssertEqual(days[1].title, "Beach day")
    }

    func testYearInferredAcrossNewYear() {
        let p = ItineraryTextParser(tripStart: PostgresDate.parse("2026-12-30")!, tripEnd: PostgresDate.parse("2027-01-02")!)
        XCTAssertEqual(p.parse("Dec 31\n10pm Party\nJan 1\nNoon - Brunch").map(\.date), ["2026-12-31", "2027-01-01"])
    }

    func testTimeFormatting() {
        XCTAssertEqual(ItineraryTextParser.leadingTime("9am Breakfast")?.0, "9:00 AM")
        XCTAssertEqual(ItineraryTextParser.leadingTime("7.30 p.m. Dinner")?.0, "7:30 PM")
        XCTAssertEqual(ItineraryTextParser.leadingTime("00:15 Late snack")?.0, "12:15 AM")
        XCTAssertNil(ItineraryTextParser.leadingTime("3 beaches to visit"))
        XCTAssertNil(ItineraryTextParser.leadingTime("25:00 Nope"))
    }

    func testRejectsImpossibleDates() {
        XCTAssertNil(parser.resolve(year: 2026, month: 2, day: 30))
        XCTAssertEqual(parser.resolve(year: nil, month: 11, day: 27), "2026-11-27")
    }
}

final class ItineraryValidatorTests: XCTestCase {
    let start = PostgresDate.parse("2026-11-26")!
    let end = PostgresDate.parse("2026-12-01")!

    func testDatesNearTripAreKeptFarOnesUndated() {
        XCTAssertTrue(ItineraryValidator.isNearTrip("2026-11-24", start: start, end: end))
        XCTAssertTrue(ItineraryValidator.isNearTrip("2026-12-04", start: start, end: end))
        XCTAssertFalse(ItineraryValidator.isNearTrip("2026-12-05", start: start, end: end))
        XCTAssertFalse(ItineraryValidator.isNearTrip("2025-11-27", start: start, end: end))
        XCTAssertFalse(ItineraryValidator.isNearTrip("2026-02-30", start: start, end: end))
        XCTAssertFalse(ItineraryValidator.isNearTrip("Nov 27", start: start, end: end))
        XCTAssertTrue(ItineraryValidator.isNearTrip("2030-01-01", start: nil, end: nil))

        let result = ItineraryValidator.validate([
            ItineraryDay(date: "2026-03-27", title: "Old Town", items: [ItineraryItem(title: "Walk")]),
            ItineraryDay(date: "2026-11-27", title: nil, items: [ItineraryItem(title: "Beach")]),
        ], tripStart: start, tripEnd: end)
        XCTAssertEqual(result.days.map(\.date), ["2026-11-27", nil])
        XCTAssertEqual(result.warnings.count, 1)
    }

    func testCleansCapsAndMergesUntrustedOutput() {
        let long = String(repeating: "x", count: 500)
        let result = ItineraryValidator.validate([
            ItineraryDay(date: "2026-11-28", title: "  ", items: [ItineraryItem(time: " 9:00 AM ", title: "  Hike ", place: "", notes: nil), ItineraryItem(title: "   ")]),
            ItineraryDay(date: "2026-11-28", title: "Rainforest", items: [ItineraryItem(title: long)] + Array(repeating: ItineraryItem(title: "x"), count: 70)),
            ItineraryDay(date: nil, title: nil, items: []),
        ], tripStart: start, tripEnd: end)
        XCTAssertEqual(result.days.count, 1)
        let day = result.days[0]
        XCTAssertEqual(day.title, "Rainforest")
        XCTAssertEqual(day.items.first?.title, "Hike")
        XCTAssertEqual(day.items.first?.time, "9:00 AM")
        XCTAssertNil(day.items.first?.place)
        XCTAssertEqual(day.items[1].title.count, ItineraryLimits.maxTitle)
        XCTAssertEqual(day.items.count, ItineraryLimits.maxItemsPerDay)
        XCTAssertFalse(result.warnings.isEmpty)
    }

    func testAppendPutsItemsOnMatchingDates() {
        let existing = [ItineraryDay(date: "2026-11-27", title: "Old San Juan", items: [ItineraryItem(title: "Brunch")])]
        let imported = [
            ItineraryDay(date: "2026-11-28", title: nil, items: [ItineraryItem(title: "Hike")]),
            ItineraryDay(date: "2026-11-27", title: "Ignored", items: [ItineraryItem(title: "Bars")]),
        ]
        let merged = ItineraryValidator.append(imported, to: existing)
        XCTAssertEqual(merged.map(\.date), ["2026-11-27", "2026-11-28"])
        XCTAssertEqual(merged[0].title, "Old San Juan")
        XCTAssertEqual(merged[0].items.map(\.title), ["Brunch", "Bars"])
    }
}

@MainActor
final class ItineraryImportModelTests: XCTestCase {
    func testDemoBackendImportAppendReplaceAndPermissions() async throws {
        let server = InMemoryServer()
        let owner = InMemoryBackend(server: server, userID: UUID(), displayName: "Owner")
        var draft = TripDraft()
        draft.name = "PR"
        draft.startDate = PostgresDate.parse("2026-11-26")
        draft.endDate = PostgresDate.parse("2026-12-01")
        let trip = try await owner.createTrip(draft)

        let model = ItineraryImportModel(trip: trip)
        model.structureWithAI = { _, _, _ in nil }
        model.pastedText = "Fri Nov 27\n9:30 AM Brunch\nSat Nov 28\n10am Hike"
        await model.importPastedText()
        XCTAssertEqual(model.step, .review)
        XCTAssertEqual(model.reviewedItemCount, 2)
        XCTAssertEqual(model.source?.kind, .text)

        let empty = try await owner.fetchItinerary(tripID: trip.id)
        XCTAssertEqual(empty.revision, 0)
        let first = try await model.save(.replace, existing: empty, service: owner)
        XCTAssertEqual(first.revision, 1)
        XCTAssertEqual(first.sourceText, model.pastedText)

        // Append merges onto matching dates; a stale revision is rejected.
        model.days = [ItineraryDay(date: "2026-11-27", title: nil, items: [ItineraryItem(title: "Bars")])]
        let appended = try await model.save(.merge, existing: first, service: owner)
        XCTAssertEqual(appended.days.first?.items.map(\.title), ["Brunch", "Bars"])
        do {
            _ = try await model.save(.replace, existing: first, service: owner)
            XCTFail("stale revision should conflict")
        } catch AppError.conflict(let code, let revision) {
            XCTAssertEqual(code, "revision_conflict")
            XCTAssertEqual(revision, 2)
        }
        let replaced = try await model.save(.replace, existing: appended, service: owner)
        XCTAssertEqual(replaced.days.count, 1)

        // Members read but can't write; strangers can't read.
        let invite = try await owner.createInvite(tripID: trip.id, role: .member, expiresInHours: 24, maxUses: 1, participantID: nil)
        let member = InMemoryBackend(server: server, userID: UUID(), displayName: "Member")
        _ = try await member.acceptInvite(secret: invite.token, claimParticipantID: nil)
        let seen = try await member.fetchItinerary(tripID: trip.id)
        XCTAssertEqual(seen.revision, 3)
        do {
            _ = try await member.saveItinerary(ItinerarySave(tripID: trip.id, days: [], source: nil), expectedRevision: 3)
            XCTFail("member should not save")
        } catch AppError.notAuthorized(let code) { XCTAssertEqual(code, "admin_required") }
        let stranger = InMemoryBackend(server: server, userID: UUID())
        do {
            _ = try await stranger.fetchItinerary(tripID: trip.id)
            XCTFail("stranger should not read")
        } catch AppError.notAuthorized(let code) { XCTAssertEqual(code, "not_trip_member") }
    }

    func testAIResultIsUsedOnlyWhenItKeepsMostItems() async {
        let model = ItineraryImportModel(tripID: UUID(), tripStart: PostgresDate.parse("2026-11-26"), tripEnd: PostgresDate.parse("2026-12-01"))
        let text = "Nov 27\n9am A\n10am B\n11am C"
        model.structureWithAI = { _, _, _ in [ItineraryDay(date: "2026-11-27", title: nil, items: [ItineraryItem(title: "A")])] }
        let dropped = await model.structure(text)
        XCTAssertEqual(dropped.1, .basic)
        XCTAssertEqual(dropped.0.itemCount, 3)

        model.structureWithAI = { _, _, _ in
            [ItineraryDay(date: "2026-11-27", title: "Old San Juan", items: ["A", "B", "C"].map { ItineraryItem(title: $0) }),
             ItineraryDay(date: "2031-01-01", title: "Hallucinated", items: [ItineraryItem(title: "Moon")])]
        }
        let ai = await model.structure(text)
        XCTAssertEqual(ai.1, .onDevice)
        XCTAssertEqual(ai.0.days.map(\.date), ["2026-11-27", nil])
        XCTAssertEqual(ai.0.warnings.count, 1)
    }

    func testNothingFoundShowsError() async {
        let model = ItineraryImportModel(tripID: UUID(), tripStart: nil, tripEnd: nil)
        model.structureWithAI = { _, _, _ in nil }
        model.pastedText = "Just a title with no plans"
        await model.importPastedText()
        XCTAssertEqual(model.step, .choose)
        XCTAssertEqual(model.error, ItineraryImportError.nothingFound.errorDescription)
    }
}
