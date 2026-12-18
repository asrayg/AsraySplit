import SwiftUI
import XCTest
@testable import AsraySplit

@MainActor
final class TripWidgetTests: XCTestCase {
    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    private func widgetTrip(start: String?, end: String?, timezone: String = "Europe/Lisbon", plan: [WidgetPlanItem] = []) -> WidgetTrip {
        WidgetTrip(id: UUID(), name: "Lisbon", emoji: "🌊", colorHex: "23C58A", timezone: timezone, startDay: start, endDay: end,
                   photoFile: nil, balance: nil, plan: plan)
    }

    // MARK: Day counting

    func testPhaseBeforeDuringAndAfter() {
        let trip = widgetTrip(start: "2026-07-10", end: "2026-07-16")
        XCTAssertEqual(WidgetPlanner.phase(of: trip, at: date("2026-07-05T12:00:00Z")), .upcoming(daysUntil: 5))
        XCTAssertEqual(WidgetPlanner.phase(of: trip, at: date("2026-07-09T12:00:00Z")), .upcoming(daysUntil: 1))
        XCTAssertEqual(WidgetPlanner.phase(of: trip, at: date("2026-07-10T08:00:00Z")), .during(day: 1, of: 7))
        XCTAssertEqual(WidgetPlanner.phase(of: trip, at: date("2026-07-12T12:00:00Z")), .during(day: 3, of: 7))
        XCTAssertEqual(WidgetPlanner.phase(of: trip, at: date("2026-07-16T21:00:00Z")), .during(day: 7, of: 7))
        XCTAssertEqual(WidgetPlanner.phase(of: trip, at: date("2026-07-17T12:00:00Z")), .ended)
        XCTAssertEqual(WidgetPlanner.phase(of: widgetTrip(start: nil, end: nil), at: .now), .undated)
        XCTAssertEqual(WidgetPlanner.phaseText(.during(day: 3, of: 7)), "Day 3 of 7")
        XCTAssertEqual(WidgetPlanner.phaseText(.upcoming(daysUntil: 5)), "In 5 days")
        XCTAssertEqual(WidgetPlanner.phaseText(.upcoming(daysUntil: 1)), "Tomorrow")
    }

    func testDaysRollOverAtTripLocalMidnightNotDeviceMidnight() {
        // Tokyo is UTC+9: 15:30 UTC on the 9th is already 00:30 on the 10th there.
        let tokyo = widgetTrip(start: "2026-07-10", end: "2026-07-12", timezone: "Asia/Tokyo")
        XCTAssertEqual(WidgetPlanner.phase(of: tokyo, at: date("2026-07-09T14:59:00Z")), .upcoming(daysUntil: 1))
        XCTAssertEqual(WidgetPlanner.phase(of: tokyo, at: date("2026-07-09T15:00:00Z")), .during(day: 1, of: 3))
        // Honolulu is UTC-10: 05:00 UTC on the 13th is still the 12th there.
        let honolulu = widgetTrip(start: "2026-07-10", end: "2026-07-12", timezone: "Pacific/Honolulu")
        XCTAssertEqual(WidgetPlanner.phase(of: honolulu, at: date("2026-07-13T05:00:00Z")), .during(day: 3, of: 3))
        XCTAssertEqual(WidgetPlanner.phase(of: honolulu, at: date("2026-07-13T10:00:00Z")), .ended)
        // Across a DST change (Lisbon, 29 March 2026) days still count by calendar.
        let dst = widgetTrip(start: "2026-03-28", end: "2026-03-30")
        XCTAssertEqual(WidgetPlanner.phase(of: dst, at: date("2026-03-30T00:30:00Z")), .during(day: 3, of: 3))
    }

    // MARK: Next item

    func testNextItemSkipsPastStopsAndUntimedFollowsNextTimedStop() {
        let plan = [
            WidgetPlanItem(day: "2026-07-10", time: "Morning", minutes: nil, title: "Coffee"),
            WidgetPlanItem(day: "2026-07-10", time: "11:00", minutes: 660, title: "Museum"),
            WidgetPlanItem(day: "2026-07-10", time: nil, minutes: nil, title: "Wander"),
            WidgetPlanItem(day: "2026-07-11", time: "8:45 AM", minutes: 525, title: "Train"),
        ]
        let trip = widgetTrip(start: "2026-07-10", end: "2026-07-12", plan: plan)   // Lisbon: UTC+1 in July
        XCTAssertEqual(WidgetPlanner.nextItem(in: trip, at: date("2026-07-10T07:00:00Z"))?.title, "Coffee")
        XCTAssertEqual(WidgetPlanner.nextItem(in: trip, at: date("2026-07-10T09:59:00Z"))?.title, "Coffee")
        XCTAssertEqual(WidgetPlanner.nextItem(in: trip, at: date("2026-07-10T10:00:00Z"))?.title, "Wander", "the museum started at 11:00 local")
        XCTAssertEqual(WidgetPlanner.nextItem(in: trip, at: date("2026-07-10T22:30:00Z"))?.title, "Wander")
        XCTAssertEqual(WidgetPlanner.nextItem(in: trip, at: date("2026-07-10T23:00:00Z"))?.title, "Train", "untimed stops last until local midnight")
        XCTAssertNil(WidgetPlanner.nextItem(in: trip, at: date("2026-07-11T07:45:00Z")))
    }

    func testWhenTextNamesTheDayOnlyWhenNotToday() {
        let item = WidgetPlanItem(day: "2026-07-11", time: "8:45 AM", minutes: 525, title: "Train")
        let now = date("2026-07-10T12:00:00Z")
        XCTAssertEqual(WidgetPlanner.whenText(WidgetPlanItem(day: "2026-07-10", time: "9:30", minutes: 570, title: "x"), timezone: "Europe/Lisbon", now: now), "9:30")
        XCTAssertEqual(WidgetPlanner.whenText(item, timezone: "Europe/Lisbon", now: now), "Tomorrow 8:45 AM")
        let later = WidgetPlanItem(day: "2026-07-13", time: nil, minutes: nil, title: "x")
        XCTAssertEqual(WidgetPlanner.whenText(later, timezone: "Europe/Lisbon", now: now, locale: Locale(identifier: "en_US")), "Mon")
    }

    func testSnapshotPlanKeepsTodayOnwardWithParsedTimes() {
        let days = [
            ItineraryDay(date: "2026-07-09", items: [ItineraryItem(time: "10:00", title: "Yesterday")]),
            ItineraryDay(date: "2026-07-11", items: [ItineraryItem(time: "8:45 AM", title: "Train"), ItineraryItem(title: "  ")]),
            ItineraryDay(date: "2026-07-10", items: [ItineraryItem(time: "Morning", title: "Coffee")]),
            ItineraryDay(date: "2026-07-30", items: [ItineraryItem(title: "Too far")]),
            ItineraryDay(date: nil, items: [ItineraryItem(title: "Undated")]),
        ]
        let plan = WidgetSnapshotBuilder.plan(days, timezone: "Europe/Lisbon", now: date("2026-07-10T12:00:00Z"))
        XCTAssertEqual(plan.map(\.title), ["Coffee", "Train"])
        XCTAssertEqual(plan.map(\.minutes), [nil, 525])
    }

    // MARK: Trip selection and timeline

    func testDefaultTripPrefersCurrentThenSoonestThenRecent() {
        let now = date("2026-07-12T12:00:00Z")
        let ended = widgetTrip(start: "2026-06-01", end: "2026-06-05")
        let soon = widgetTrip(start: "2026-07-20", end: "2026-07-25")
        let later = widgetTrip(start: "2026-08-20", end: "2026-08-25")
        let now1 = widgetTrip(start: "2026-07-10", end: "2026-07-14")
        XCTAssertEqual(WidgetPlanner.defaultTrip([ended, later, soon, now1], at: now)?.id, now1.id)
        XCTAssertEqual(WidgetPlanner.defaultTrip([ended, later, soon], at: now)?.id, soon.id)
        XCTAssertEqual(WidgetPlanner.defaultTrip([ended], at: now)?.id, ended.id)
        XCTAssertNil(WidgetPlanner.defaultTrip([], at: now))
        XCTAssertEqual(WidgetPlanner.select([ended, now1], preferred: ended.id, at: now)?.id, ended.id)
        XCTAssertEqual(WidgetPlanner.select([ended, now1], preferred: UUID(), at: now)?.id, now1.id, "a deleted pick falls back to the default")
    }

    func testTimelineRedrawsAtStopsAndTripLocalMidnights() {
        let plan = [WidgetPlanItem(day: "2026-07-10", time: "11:00", minutes: 660, title: "Museum"),
                    WidgetPlanItem(day: "2026-07-11", time: "8:45", minutes: 525, title: "Train"),
                    WidgetPlanItem(day: "2026-07-20", time: "9:00", minutes: 540, title: "Beyond horizon")]
        let trip = widgetTrip(start: "2026-07-10", end: "2026-07-12", plan: plan)
        let now = date("2026-07-10T08:00:00Z")
        let dates = WidgetPlanner.entryDates(for: trip, from: now)
        XCTAssertEqual(dates, [now, date("2026-07-10T10:00:00Z"), date("2026-07-10T23:00:00Z"), date("2026-07-11T07:45:00Z"),
                               date("2026-07-11T23:00:00Z")])
        XCTAssertEqual(WidgetPlanner.entryDates(for: nil, from: now), [now])
        XCTAssertEqual(WidgetPlanner.entryDates(for: trip, from: now, limit: 2).count, 2)
    }

    // MARK: Balance text

    private func trip(currency: CurrencyCode = .eur, me: UserID) -> (Trip, [Participant]) {
        let id = UUID()
        let people = ["You", "Sam", "Maya"].enumerated().map { index, name in
            Participant(id: UUID(), tripId: id, displayName: name, userId: index == 0 ? me : nil)
        }
        let trip = Trip(id: id, ownerId: me, name: "Lisbon", emoji: "🌊", iconPath: nil, colorHex: "23C58A", startDate: nil, endDate: nil,
                        timezone: "Europe/Lisbon", baseCurrency: currency, budgetMinor: nil, revision: 1, archivedAt: nil,
                        createdAt: .now, updatedAt: .now, myRole: .owner, participants: people, members: [])
        return (trip, people)
    }

    func testBalanceText() {
        let me = UUID()
        let (trip, people) = trip(me: me)
        let locale = Locale(identifier: "en_US")
        func snapshot(_ net: Int64, _ suggestions: [SuggestedTransfer]) -> BalanceSnapshot {
            var balance = ParticipantBalance(participantID: people[0].id)
            if net < 0 { balance.owedMinor = -net } else { balance.paidMinor = net }
            return BalanceSnapshot(balances: [balance], suggestions: suggestions, isProjected: false)
        }
        let one = WidgetSnapshotBuilder.balance(for: trip, snapshot: snapshot(-4_210, [SuggestedTransfer(from: people[0].id, to: people[1].id, amountMinor: 4_210)]), me: me, locale: locale)
        XCTAssertEqual(one?.kind, .owe)
        XCTAssertEqual(one?.netMinor, -4_210)
        XCTAssertEqual(one?.text, "You owe Sam €42.10")
        let two = WidgetSnapshotBuilder.balance(for: trip, snapshot: snapshot(-5_000, [SuggestedTransfer(from: people[0].id, to: people[1].id, amountMinor: 2_000),
                                                                                         SuggestedTransfer(from: people[0].id, to: people[2].id, amountMinor: 3_000)]), me: me, locale: locale)
        XCTAssertEqual(two?.text, "You owe €50.00")
        XCTAssertEqual(WidgetSnapshotBuilder.balance(for: trip, snapshot: snapshot(1_800, []), me: me, locale: locale)?.text, "You’re owed €18.00")
        XCTAssertEqual(WidgetSnapshotBuilder.balance(for: trip, snapshot: .empty, me: me, locale: locale)?.kind, .settled)
        XCTAssertNil(WidgetSnapshotBuilder.balance(for: trip, snapshot: .empty, me: UUID(), locale: locale), "not a participant: no balance")
        let (yen, yenPeople) = self.trip(currency: .jpy, me: me)
        var balance = ParticipantBalance(participantID: yenPeople[0].id); balance.paidMinor = 1_500
        XCTAssertEqual(WidgetSnapshotBuilder.balance(for: yen, snapshot: BalanceSnapshot(balances: [balance], suggestions: [], isProjected: false), me: me, locale: locale)?.text,
                       "You’re owed ¥1,500")
    }

    // MARK: Store

    func testStoreRoundTripChangeDetectionAndWipe() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "widget-\(UUID().uuidString)")
        let storage = WidgetSnapshotStore(root: root)
        XCTAssertNil(storage.load())
        let snapshot = WidgetSnapshot(trips: [widgetTrip(start: "2026-07-10", end: "2026-07-12")])
        XCTAssertTrue(try storage.save(snapshot))
        XCTAssertFalse(try storage.save(snapshot), "unchanged snapshot doesn't reload widgets")
        XCTAssertEqual(storage.load(), snapshot)
        try storage.savePhoto(Data([1, 2, 3]), as: "a.jpg")
        try storage.savePhoto(Data([1, 2, 3]), as: "b.jpg")
        storage.removePhotos(except: ["a.jpg"])
        XCTAssertTrue(storage.hasPhoto("a.jpg")); XCTAssertFalse(storage.hasPhoto("b.jpg"))
        storage.wipe()
        XCTAssertNil(storage.load()); XCTAssertFalse(storage.hasPhoto("a.jpg"))
        XCTAssertEqual(WidgetSnapshotStore.photoFile(forIconPath: "abc/def.jpg"), "abc_def.jpg")
    }

    // MARK: End to end with the demo trip

    func testWriterBuildsDemoSnapshotAndPhotoChangeReachesOtherMembers() async throws {
        let server = InMemoryServer()
        let owner = try await Device(server: server, name: "You")
        await DemoData.seed(server, user: owner.userID)
        await owner.store.syncNow()
        let root = FileManager.default.temporaryDirectory.appending(path: "widget-\(UUID().uuidString)")
        let writer = WidgetSnapshotWriter(storage: WidgetSnapshotStore(root: root))
        var reloads = 0
        writer.reloadWidgets = { reloads += 1 }
        await writer.write(owner.store)

        let snapshot = try XCTUnwrap(writer.storage.load())
        let lisbon = try XCTUnwrap(snapshot.trips.first)
        XCTAssertEqual(lisbon.name, "Lisbon Escape")
        XCTAssertEqual(WidgetPlanner.phase(of: lisbon, at: .now), .during(day: 4, of: 8))
        XCTAssertEqual(lisbon.balance?.kind, .owe)
        XCTAssertFalse(lisbon.plan.isEmpty)
        let photo = try XCTUnwrap(lisbon.photoFile)
        let data = try Data(contentsOf: writer.storage.photoURL(photo))
        XCTAssertLessThanOrEqual(data.count, 500_000)
        XCTAssertNotNil(UIImage(data: data))
        XCTAssertEqual(reloads, 1)
        await writer.write(owner.store)
        XCTAssertEqual(reloads, 1, "nothing changed: no widget reload")

        // A second member's phone: the owner changes the trip photo; after sync the member's snapshot has the new photo.
        let member = try await Device(server: server, name: "Maya2")
        let invite = try await server.createInvite(lisbon.id, role: .member, hours: 1, maxUses: 1, participantID: nil, by: owner.userID)
        _ = try await server.acceptInvite(invite.code, claim: nil, by: member.userID)
        await member.store.syncNow()
        let memberWriter = WidgetSnapshotWriter(storage: WidgetSnapshotStore(root: root.appending(path: "member")))
        memberWriter.reloadWidgets = {}
        await memberWriter.write(member.store)
        let before = try XCTUnwrap(memberWriter.storage.load()?.trips.first?.photoFile)
        XCTAssertEqual(before, photo)

        let newPhoto = try XCTUnwrap(DemoData.tripPhoto(side: 256))
        try await owner.store.setTripIcon(lisbon.id, jpeg: newPhoto)
        await member.store.syncNow()
        await memberWriter.write(member.store)
        let after = try XCTUnwrap(memberWriter.storage.load()?.trips.first?.photoFile)
        XCTAssertNotEqual(after, before)
        XCTAssertTrue(memberWriter.storage.hasPhoto(after))
        XCTAssertFalse(memberWriter.storage.hasPhoto(before), "the old photo is cleaned up")

        // Signing out wipes it.
        memberWriter.wipe()
        XCTAssertNil(memberWriter.storage.load())
    }

    func testWipeLocalDataWipesWidgetSnapshot() async throws {
        let server = InMemoryServer()
        let device = try await Device(server: server, name: "Ana")
        let root = FileManager.default.temporaryDirectory.appending(path: "widget-\(UUID().uuidString)")
        let writer = WidgetSnapshotWriter(storage: WidgetSnapshotStore(root: root))
        writer.reloadWidgets = {}
        device.store.widgets = writer
        var draft = TripDraft(); draft.name = "Porto"
        _ = try await device.store.createTrip(draft)
        await writer.write(device.store)
        XCTAssertEqual(writer.storage.load()?.trips.map(\.name), ["Porto"])
        await device.store.wipeLocalData()
        XCTAssertNil(writer.storage.load())
    }

    // MARK: Rendering (PNG previews of the widget, from the demo trip)

    func testRenderWidgetPreviews() async throws {
        let server = InMemoryServer()
        let owner = try await Device(server: server, name: "You")
        await DemoData.seed(server, user: owner.userID)
        await owner.store.syncNow()
        let writer = WidgetSnapshotWriter(storage: WidgetSnapshotStore(root: FileManager.default.temporaryDirectory.appending(path: "widget-\(UUID().uuidString)")))
        writer.reloadWidgets = {}
        await writer.write(owner.store)
        let trip = try XCTUnwrap(writer.storage.load()?.trips.first)
        let photo = trip.photoFile.flatMap { UIImage(contentsOfFile: writer.storage.photoURL($0).path) }
        XCTAssertNotNil(photo)
        let entry = TripWidgetEntry(date: .now, trip: trip, photo: photo)
        let emojiEntry = TripWidgetEntry(date: .now, trip: { var t = trip; t.photoFile = nil; return t }(), photo: nil)

        let output = ProcessInfo.processInfo.environment["WIDGET_RENDER_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory.appending(path: "WidgetRenders")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        func render<V: View>(_ name: String, _ size: CGSize, scheme: ColorScheme = .dark, @ViewBuilder _ view: () -> V) throws {
            let framed = view()
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .padding(20)
                .background(LinearGradient(colors: [Color(red: 0.2, green: 0.3, blue: 0.55), Color(red: 0.55, green: 0.35, blue: 0.6)], startPoint: .top, endPoint: .bottom))
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: framed)
            renderer.scale = 3
            let png = try XCTUnwrap(renderer.uiImage?.pngData())
            try png.write(to: output.appending(path: "\(name).png"))
        }
        let small = CGSize(width: 158, height: 158), medium = CGSize(width: 338, height: 158), large = CGSize(width: 338, height: 354)
        try render("widget-small", small) { ZStack { TripWidgetArtwork(trip: trip, photo: photo); TripWidgetSmall(entry: entry) } }
        try render("widget-medium", medium) { ZStack { TripWidgetArtwork(trip: trip, photo: photo); TripWidgetMedium(entry: entry) } }
        try render("widget-large", large) { ZStack { Color(uiColor: .systemBackground); TripWidgetLarge(entry: entry) } }
        try render("widget-large-light", large, scheme: .light) { ZStack { Color(uiColor: .systemBackground); TripWidgetLarge(entry: entry) } }
        try render("widget-small-emoji", small) { ZStack { TripWidgetArtwork(trip: emojiEntry.trip, photo: nil); TripWidgetSmall(entry: emojiEntry) } }
        try render("widget-medium-emoji", medium) { ZStack { TripWidgetArtwork(trip: emojiEntry.trip, photo: nil); TripWidgetMedium(entry: emojiEntry) } }
        try render("widget-rectangular", CGSize(width: 172, height: 76)) { TripWidgetRectangular(entry: entry).foregroundStyle(.white).padding(6) }
        print("Widget renders written to \(output.path)")
    }
}
