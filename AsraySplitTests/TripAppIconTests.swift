import XCTest
@testable import AsraySplit

@MainActor
final class TripAppIconTests: XCTestCase {
    private func trip(icon: String?, start: String? = nil, end: String? = nil, created: TimeInterval = 0) async throws -> Trip {
        let server = InMemoryServer()
        let owner = InMemoryBackend(server: server, userID: UUID(), displayName: "Owner")
        var draft = TripDraft()
        draft.name = "T"
        draft.startDate = start.flatMap(PostgresDate.parse)
        draft.endDate = end.flatMap(PostgresDate.parse)
        var trip = try await owner.createTrip(draft)
        trip.appIcon = icon
        trip.createdAt = Date(timeIntervalSince1970: created)
        return trip
    }

    func testSwitchesOnlyWhenTheLeaderPickedADifferentIcon() async throws {
        let ocean = try await trip(icon: "Sunset")
        XCTAssertEqual(TripAppIconFollower.change(for: ocean, current: nil), .some("AppIcon-Sunset"))
        XCTAssertNil(TripAppIconFollower.change(for: ocean, current: "AppIcon-Sunset"), "already showing it")
        let none = try await trip(icon: nil)
        XCTAssertNil(TripAppIconFollower.change(for: none, current: "AppIcon-Sunset"), "no trip icon: leave yours alone")
        let unknown = try await trip(icon: "Galaxy")
        XCTAssertNil(TripAppIconFollower.change(for: unknown, current: nil), "icons this build doesn't have are ignored")
        let standard = try await trip(icon: "Default")
        XCTAssertEqual(TripAppIconFollower.change(for: standard, current: "AppIcon-Sunset"), .some(nil), "Default restores the main icon")
    }

    func testTargetIsTheOpenedTripElseTodaysTrip() async throws {
        let now = PostgresDate.parse("2026-12-10")!
        let today = try await trip(icon: "Sunset", start: "2026-12-08", end: "2026-12-12", created: 1)
        let past = try await trip(icon: "Brunch", start: "2026-11-01", end: "2026-11-05", created: 2)
        XCTAssertEqual(TripAppIconFollower.target(opened: past, trips: [today, past], now: now)?.id, past.id)
        XCTAssertEqual(TripAppIconFollower.target(opened: nil, trips: [today, past], now: now)?.id, today.id)
        XCTAssertNil(TripAppIconFollower.target(opened: nil, trips: [past], now: now))
    }

    func testOnlyLeadersSetTheTripIcon() async throws {
        let server = InMemoryServer()
        let owner = InMemoryBackend(server: server, userID: UUID(), displayName: "Owner")
        var draft = TripDraft()
        draft.name = "T"
        let trip = try await owner.createTrip(draft)
        let invite = try await owner.createInvite(tripID: trip.id, role: .member, expiresInHours: 24, maxUses: 1, participantID: nil)
        let member = InMemoryBackend(server: server, userID: UUID(), displayName: "Maya")
        _ = try await member.acceptInvite(secret: invite.token, claimParticipantID: nil)

        let updated = try await owner.setTripAppIcon(tripID: trip.id, icon: "Sunset")
        XCTAssertEqual(updated.appIcon, "Sunset")
        let seen = try await member.fetchTrip(trip.id)
        XCTAssertEqual(seen.appIcon, "Sunset", "members see it")
        do { _ = try await member.setTripAppIcon(tripID: trip.id, icon: "Brunch"); XCTFail("members can't") } catch {}
        do { _ = try await owner.setTripAppIcon(tripID: trip.id, icon: "../x"); XCTFail("bad names rejected") } catch {}
    }

    func testTripDecodesExpiryFields() throws {
        let json = """
        {"id":"\(UUID().uuidString)","name":"T","emoji":"✈️","color_hex":"#0B7F57","timezone":"UTC","base_currency":"EUR","revision":1,
         "created_at":"2026-12-01T00:00:00Z","updated_at":"2026-12-01T00:00:00Z","participants":[],"members":[],
         "app_icon":"Sunset","photos_expire_at":"2026-12-24T04:23:00Z","photos_purged_at":null}
        """
        let trip = try JSONCoding.decoder.decode(Trip.self, from: Data(json.utf8))
        XCTAssertEqual(trip.appIcon, "Sunset")
        XCTAssertNotNil(trip.photosExpireAt)
        XCTAssertNil(trip.photosPurgedAt)
    }
}
