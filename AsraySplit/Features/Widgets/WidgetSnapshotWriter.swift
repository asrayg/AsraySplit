import Foundation
import ImageIO
import UIKit
import WidgetKit

/// Pure conversion from the app's trip data to what the widget shows. Unit tested.
enum WidgetSnapshotBuilder {
    /// Trips with plans and balances in the snapshot (the widget can show any of them).
    static let maxTrips = 12
    /// Plan days kept from today onward, so "next item" keeps rolling without the app.
    static let planDays = 7
    static let maxPlanItems = 60

    static func balance(for trip: Trip, snapshot: BalanceSnapshot, me: UserID?, locale: Locale = .current) -> WidgetBalance? {
        guard let participant = trip.participant(forUser: me) else { return nil }
        let net = snapshot.net(for: participant.id)
        let currency = trip.baseCurrency
        func money(_ minor: Int64) -> String { Money(minorUnits: minor, currency: currency).formatted(locale: locale) }
        if net < 0 {
            let transfers = snapshot.suggestions.filter { $0.from == participant.id && $0.amountMinor > 0 }
            let text = if transfers.count == 1, let to = transfers.first {
                String(localized: "You owe \(trip.name(of: to.to)) \(money(to.amountMinor))")
            } else {
                String(localized: "You owe \(money(-net))")
            }
            return WidgetBalance(kind: .owe, netMinor: net, currency: currency.rawValue, text: text)
        }
        if net > 0 {
            return WidgetBalance(kind: .owed, netMinor: net, currency: currency.rawValue, text: String(localized: "You’re owed \(money(net))"))
        }
        return WidgetBalance(kind: .settled, netMinor: 0, currency: currency.rawValue, text: String(localized: "All settled"))
    }

    static func plan(_ days: [ItineraryDay], timezone: String, now: Date) -> [WidgetPlanItem] {
        let today = WidgetPlanner.dayString(now, timezone: timezone)
        var out: [WidgetPlanItem] = []
        let dated = days.compactMap { day in day.date.map { ($0, day) } }.sorted { $0.0 < $1.0 }
        for (date, day) in dated {
            guard let offset = WidgetPlanner.daysBetween(today, date), offset >= 0, offset < planDays else { continue }
            for item in day.items {
                let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { continue }
                let time = item.time?.trimmingCharacters(in: .whitespacesAndNewlines)
                out.append(WidgetPlanItem(day: date, time: (time?.isEmpty ?? true) ? nil : time, minutes: time.flatMap(ItineraryClock.minutes),
                                          title: String(title.prefix(80)), place: item.place.map { String($0.prefix(80)) }))
            }
        }
        return Array(out.prefix(maxPlanItems))
    }

    static func trip(_ trip: Trip, balance: WidgetBalance?, days: [ItineraryDay]?, photoFile: String?, now: Date) -> WidgetTrip {
        WidgetTrip(id: trip.id, name: trip.name, emoji: trip.emoji, colorHex: trip.colorHex, timezone: trip.timezone,
                   startDay: trip.startDate.map(PostgresDate.day), endDay: trip.endDate.map(PostgresDate.day),
                   photoFile: photoFile, balance: balance, plan: days.map { plan($0, timezone: trip.timezone, now: now) } ?? [])
    }

    /// Most relevant first: happening now, then soonest upcoming, then most recently ended, then undated.
    static func relevantTrips(_ trips: [Trip], now: Date) -> [Trip] {
        func rank(_ trip: Trip) -> (Int, Int) {
            let probe = WidgetTrip(id: trip.id, name: "", emoji: "", colorHex: "", timezone: trip.timezone,
                                   startDay: trip.startDate.map(PostgresDate.day), endDay: trip.endDate.map(PostgresDate.day), plan: [])
            switch WidgetPlanner.phase(of: probe, at: now) {
            case .during: return (0, 0)
            case .upcoming(let days): return (1, days)
            case .ended:
                let end = probe.endDay ?? probe.startDay ?? ""
                return (2, -(WidgetPlanner.daysBetween("2000-01-01", end) ?? 0))
            case .undated: return (3, 0)
            }
        }
        return trips.filter { !$0.isArchived }
            .sorted { lhs, rhs in
                let (a, b) = (rank(lhs), rank(rhs))
                return a != b ? a < b : lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            .prefix(maxTrips).map { $0 }
    }

    /// Re-encodes a trip photo for the widget: at most 600 px and ~500 KB, no metadata.
    static func widgetPhoto(_ data: Data, maxPixels: Int = 600, maxBytes: Int = 500_000) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: maxPixels]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let ui = UIImage(cgImage: image)
        for quality in [0.85, 0.7, 0.5] {
            if let jpeg = ui.jpegData(compressionQuality: quality), jpeg.count <= maxBytes { return jpeg }
        }
        return nil
    }
}

/// Keeps the widget snapshot in the App Group current. Debounced; reloads widgets only when the snapshot changed.
@MainActor
final class WidgetSnapshotWriter {
    let storage: WidgetSnapshotStore
    var reloadWidgets: () -> Void = { WidgetCenter.shared.reloadAllTimelines() }
    /// How long a fetched plan is trusted before it's fetched again.
    var planFreshness: TimeInterval = 15 * 60
    var debounce: Duration = .seconds(1)

    private var plans: [TripID: (days: [ItineraryDay], fetchedAt: Date)] = [:]
    private var pending: Task<Void, Never>?
    private var generation = 0

    init(storage: WidgetSnapshotStore) {
        self.storage = storage
    }

    static func live() -> WidgetSnapshotWriter? {
        WidgetSnapshotStore.shared().map(WidgetSnapshotWriter.init(storage:))
    }

    /// A plan just loaded or saved somewhere in the app.
    func didLoad(_ itinerary: TripItinerary, store: TripStore) {
        plans[itinerary.tripId] = (itinerary.days, Date())
        setNeedsUpdate(store)
    }

    func setNeedsUpdate(_ store: TripStore) {
        pending?.cancel()
        let delay = debounce
        pending = Task { [weak self, weak store] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, let store else { return }
            await self.write(store)
        }
    }

    /// Builds and writes the snapshot now.
    func write(_ store: TripStore, now: Date = .now) async {
        generation += 1
        let current = generation
        guard let me = store.currentUserID else { return }
        let previous = storage.load()
        var out: [WidgetTrip] = []
        var photos: Set<String> = []
        for trip in WidgetSnapshotBuilder.relevantTrips(store.activeTrips, now: now) {
            let balance = WidgetSnapshotBuilder.balance(for: trip, snapshot: await store.balances(for: trip), me: me)
            let days = await plan(for: trip, store: store, now: now)
            let fallbackPlan = previous?.trips.first { $0.id == trip.id }?.plan ?? []
            let photo = await photoFile(for: trip, store: store)
            if let photo { photos.insert(photo) }
            var item = WidgetSnapshotBuilder.trip(trip, balance: balance, days: days, photoFile: photo, now: now)
            if days == nil { item.plan = fallbackPlan.filter { (WidgetPlanner.daysBetween(WidgetPlanner.dayString(now, timezone: trip.timezone), $0.day) ?? -1) >= 0 } }
            out.append(item)
        }
        // Signed out or wiped while this was running: write nothing.
        guard current == generation, store.currentUserID == me else { return }
        do {
            if try storage.save(WidgetSnapshot(trips: out)) { reloadWidgets() }
            storage.removePhotos(except: photos)
        } catch {
            Log.app.error("Widget snapshot write failed")
        }
    }

    func wipe() {
        generation += 1
        pending?.cancel()
        plans = [:]
        storage.wipe()
        reloadWidgets()
    }

    private func plan(for trip: Trip, store: TripStore, now: Date) async -> [ItineraryDay]? {
        // Only trips happening now or within two weeks need a plan on the home screen.
        if let start = trip.startDate, start.timeIntervalSince(now) > 14 * 86_400 { return [] }
        if let end = trip.endDate, now.timeIntervalSince(end) > 2 * 86_400 { return [] }
        if let cached = plans[trip.id], now.timeIntervalSince(cached.fetchedAt) < planFreshness { return cached.days }
        guard let fetched = try? await store.backend.itinerary.fetchItinerary(tripID: trip.id) else { return plans[trip.id]?.days }
        plans[trip.id] = (fetched.days, now)
        return fetched.days
    }

    private func photoFile(for trip: Trip, store: TripStore) async -> String? {
        guard let path = trip.iconPath else { return nil }
        let file = WidgetSnapshotStore.photoFile(forIconPath: path)
        if storage.hasPhoto(file) { return file }
        let trips = store.backend.trips
        guard let image = await TripIconCache.shared.image(path, download: { try await trips.downloadTripIcon(path: $0) }),
              let source = image.jpegData(compressionQuality: 0.95),
              let jpeg = WidgetSnapshotBuilder.widgetPhoto(source) else { return nil }
        do { try storage.savePhoto(jpeg, as: file) } catch { return nil }
        return file
    }
}
