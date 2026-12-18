import AppIntents
import SwiftUI
import UIKit
import WidgetKit

@main
struct AsraySplitWidgets: WidgetBundle {
    var body: some Widget {
        TripWidget()
    }
}

struct TripWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "TripWidget", intent: SelectTripIntent.self, provider: TripTimelineProvider()) { entry in
            TripWidgetView(entry: entry)
        }
        .configurationDisplayName("Trip")
        .description("Your trip photo, what's next on the plan and where you stand.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryInline])
        .contentMarginsDisabled()
    }
}

// MARK: Configuration

struct TripEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Trip"
    static var defaultQuery = TripEntityQuery()

    var id: String
    var name: String
    var emoji: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(emoji) \(name)") }
}

struct TripEntityQuery: EntityQuery {
    private func all() -> [TripEntity] {
        (WidgetSnapshotStore.shared()?.load()?.trips ?? []).map { TripEntity(id: $0.id.uuidString, name: $0.name, emoji: $0.emoji) }
    }

    func entities(for identifiers: [String]) async throws -> [TripEntity] {
        all().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [TripEntity] { all() }
}

struct SelectTripIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Choose trip"
    static var description = IntentDescription("Pick the trip to show. Leave it empty to follow the trip that's happening now or coming up next.")

    @Parameter(title: "Trip")
    var trip: TripEntity?
}

// MARK: Timeline

struct TripTimelineProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> TripWidgetEntry {
        TripWidgetEntry(date: .now, trip: Self.sample, photo: nil)
    }

    func snapshot(for configuration: SelectTripIntent, in context: Context) async -> TripWidgetEntry {
        let entry = entries(for: configuration, now: .now, limit: 1).first ?? placeholder(in: context)
        // The widget gallery shows a sample until the app has written a snapshot.
        return context.isPreview && entry.trip == nil ? placeholder(in: context) : entry
    }

    func timeline(for configuration: SelectTripIntent, in context: Context) async -> Timeline<TripWidgetEntry> {
        let now = Date.now
        let entries = entries(for: configuration, now: now, limit: 40)
        // After the last scheduled change, check back in six hours (the app also reloads whenever data changes).
        let refresh = max(entries.last?.date ?? now, now).addingTimeInterval(6 * 3600)
        return Timeline(entries: entries, policy: .after(refresh))
    }

    private func entries(for configuration: SelectTripIntent, now: Date, limit: Int) -> [TripWidgetEntry] {
        let storage = WidgetSnapshotStore.shared()
        let trips = storage?.load()?.trips ?? []
        let preferred = configuration.trip.flatMap { UUID(uuidString: $0.id) }
        let first = WidgetPlanner.select(trips, preferred: preferred, at: now)
        var photos: [String: UIImage] = [:]
        func photo(_ trip: WidgetTrip?) -> UIImage? {
            guard let file = trip?.photoFile, let storage else { return nil }
            if let cached = photos[file] { return cached }
            let image = UIImage(contentsOfFile: storage.photoURL(file).path)
            photos[file] = image
            return image
        }
        return WidgetPlanner.entryDates(for: first, from: now, limit: limit).map { date in
            // With no trip picked, the default can change over time (a trip ends, the next one starts).
            let trip = preferred == nil ? WidgetPlanner.select(trips, preferred: nil, at: date) : first
            return TripWidgetEntry(date: date, trip: trip, photo: photo(trip))
        }
    }

    static let sample = WidgetTrip(
        id: UUID(), name: "Lisbon Escape", emoji: "🌊", colorHex: "23C58A", timezone: TimeZone.current.identifier,
        startDay: WidgetPlanner.dayString(Date.now.addingTimeInterval(-2 * 86_400), timezone: TimeZone.current.identifier),
        endDay: WidgetPlanner.dayString(Date.now.addingTimeInterval(4 * 86_400), timezone: TimeZone.current.identifier),
        photoFile: nil, balance: WidgetBalance(kind: .owed, netMinor: 1_800, currency: "EUR", text: "You’re owed €18.00"),
        plan: [WidgetPlanItem(day: WidgetPlanner.dayString(Date.now.addingTimeInterval(86_400), timezone: TimeZone.current.identifier),
                              time: "9:30 AM", minutes: 570, title: "Pastéis de Belém", place: nil)])
}
