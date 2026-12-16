import XCTest
@testable import AsraySplit

/// Behaviour that differs between the public App Store app and the crew TestFlight build.
@MainActor
final class PublicReleaseTests: XCTestCase {
    func testNotificationLinksOpenTheTripFirstInThePublicApp() async {
        let env = AppEnvironment.preview(seeded: false)
        let app = AppModel(env: env)
        await app.enterDemoMode(seeded: false)
        // Wait for the demo sign-in to reach the ready phase.
        app.start()
        for _ in 0..<50 where app.phase != .ready { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(app.phase, .ready)

        let trip = UUID(), expense = UUID()
        // The public app opens the trip's tabs (Money tab) and pushes the target on the Money stack.
        app.tab = .chat
        app.open(.expense(trip, expense))
        XCTAssertEqual(app.path, [.expense(trip, expense)])
        XCTAssertEqual(app.tab, .money)
        XCTAssertEqual(app.openTripID, BuildFlavor.isCrew ? nil : trip)
        app.open(.balances(trip))
        XCTAssertEqual(app.path, [.balances(trip)])

        // Pushing a trip from the trip list opens its tabs instead of a page on the list's stack.
        if !BuildFlavor.isCrew {
            let other = UUID()
            app.closeTrip()
            XCTAssertNil(app.openTripID)
            app.tripListPath = [.trip(other)]
            XCTAssertEqual(app.openTripID, other)
            XCTAssertEqual(app.path, [])
            XCTAssertEqual(app.tripListPath, [], "the list's stack stays empty while a trip is open")
        }
        app.open(.join(secret: "ABCDEFGH"))
        XCTAssertEqual(app.sheet, BuildFlavor.isCrew ? nil : .join(secret: "ABCDEFGH"))
    }

    func testLocationIsSharedWithOneTripOnly() {
        UserDefaults.standard.removeObject(forKey: "location.sharingTrip")
        UserDefaults.standard.removeObject(forKey: "location.sharing")
        let backend = InMemoryBackend(server: InMemoryServer(), userID: UUID())
        let location = LocationSharing(service: backend, asksPermission: false)
        let lisbon = UUID(), kyoto = UUID()

        location.tripID = lisbon
        location.setSharing(true)
        XCTAssertTrue(location.isSharing)
        XCTAssertEqual(location.sharingTripID, lisbon)

        // Opening another trip's map doesn't start sharing there.
        location.tripID = kyoto
        XCTAssertFalse(location.isSharing)
        XCTAssertEqual(location.sharingTripID, lisbon)
        location.setSharing(false)   // "off" on a trip we're not sharing with changes nothing
        XCTAssertEqual(location.sharingTripID, lisbon)

        // Turning it on for Kyoto moves sharing there.
        location.setSharing(true)
        XCTAssertEqual(location.sharingTripID, kyoto)
        XCTAssertEqual(LocationSharing(service: backend, asksPermission: false).sharingTripID, kyoto, "remembered across launches")

        location.stopSharing()
        XCTAssertNil(location.sharingTripID)
        XCTAssertNil(UserDefaults.standard.string(forKey: "location.sharingTrip"))
    }
}
