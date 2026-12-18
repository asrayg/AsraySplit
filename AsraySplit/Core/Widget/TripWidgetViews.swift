import SwiftUI
import UIKit
import WidgetKit

// Shared by the AsraySplitWidgets extension and the app (so unit tests can render the widget to PNGs).

struct TripWidgetEntry: TimelineEntry {
    var date: Date
    var trip: WidgetTrip?
    var photo: UIImage?
    /// True while the snapshot hasn't been written yet (signed out, or the app hasn't run since installing).
    var isEmpty: Bool { trip == nil }

    static func deepLink(_ trip: WidgetTrip?) -> URL? {
        trip.flatMap { URL(string: "asraysplit://trip/\($0.id.uuidString.lowercased())") }
    }
}

struct TripWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: TripWidgetEntry

    var body: some View {
        content
            .widgetURL(TripWidgetEntry.deepLink(entry.trip))
    }

    @ViewBuilder private var content: some View {
        switch family {
        case .accessoryInline: TripWidgetInline(entry: entry).containerBackground(for: .widget) { Color.clear }
        case .accessoryRectangular: TripWidgetRectangular(entry: entry).containerBackground(for: .widget) { Color.clear }
        case .systemMedium: TripWidgetMedium(entry: entry).photoBackground(entry)
        case .systemLarge: TripWidgetLarge(entry: entry).containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
        default: TripWidgetSmall(entry: entry).photoBackground(entry)
        }
    }
}

// MARK: Pieces

private extension WidgetTrip {
    var tint: Color {
        let value = UInt32(colorHex.replacingOccurrences(of: "#", with: ""), radix: 16) ?? 0x23C58A
        return Color(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
}

/// The trip photo full-bleed (or the emoji on the trip's colour), with a scrim so white text stays readable.
struct TripWidgetArtwork: View {
    var trip: WidgetTrip?
    var photo: UIImage?
    var scrim = true

    var body: some View {
        ZStack {
            if let photo {
                // Fill whatever space is offered without letting the photo's own size grow the layout.
                Color.clear.overlay { Image(uiImage: photo).resizable().scaledToFill() }.clipped()
            } else {
                let tint = trip?.tint ?? Color(red: 0.04, green: 0.5, blue: 0.34)
                LinearGradient(colors: [tint, tint.opacity(0.55), Color.black.opacity(0.85)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Text(trip?.emoji ?? "✈️")
                    .font(.system(size: 88))
                    .opacity(0.9)
                    .rotationEffect(.degrees(-8))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .offset(x: 14, y: -10)
            }
            if scrim {
                LinearGradient(stops: [.init(color: .black.opacity(0.28), location: 0), .init(color: .black.opacity(0), location: 0.3),
                                       .init(color: .black.opacity(0.2), location: 0.5), .init(color: .black.opacity(0.72), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
        }
    }
}

private extension View {
    func photoBackground(_ entry: TripWidgetEntry) -> some View {
        containerBackground(for: .widget) { TripWidgetArtwork(trip: entry.trip, photo: entry.photo) }
            .environment(\.colorScheme, .dark)
    }
}

private struct PhaseChip: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .lineLimit(1)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(.black.opacity(0.35), in: Capsule())
            .foregroundStyle(.white)
    }
}

private struct BalanceLine: View {
    let balance: WidgetBalance
    var body: some View {
        Label {
            Text(balance.text).lineLimit(1).minimumScaleFactor(0.8)
        } icon: {
            Image(systemName: balance.kind == .owe ? "arrow.up.right.circle.fill" : balance.kind == .owed ? "arrow.down.left.circle.fill" : "checkmark.seal.fill")
        }
        .font(.caption.weight(.semibold))
    }
}

private struct EmptyWidgetText: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Spacer(minLength: 0)
            Text("AsraySplit").font(.headline.weight(.bold))
            Text("Open the app to show your trip here.").font(.caption).foregroundStyle(.white.opacity(0.85))
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

// MARK: Families

struct TripWidgetSmall: View {
    let entry: TripWidgetEntry

    var body: some View {
        if let trip = entry.trip {
            VStack(alignment: .leading, spacing: 2) {
                if let phase = WidgetPlanner.phaseText(WidgetPlanner.phase(of: trip, at: entry.date)) { PhaseChip(text: phase) }
                Spacer(minLength: 0)
                Text(trip.name)
                    .font(.headline.weight(.bold))
                    .lineLimit(2).minimumScaleFactor(0.75)
                if let next = WidgetPlanner.nextItem(in: trip, at: entry.date) {
                    Text([WidgetPlanner.whenText(next, timezone: trip.timezone, now: entry.date), next.title].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(14)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        } else {
            EmptyWidgetText().padding(14)
        }
    }
}

struct TripWidgetMedium: View {
    let entry: TripWidgetEntry

    var body: some View {
        if let trip = entry.trip {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    if let phase = WidgetPlanner.phaseText(WidgetPlanner.phase(of: trip, at: entry.date)) { PhaseChip(text: phase) }
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 0)
                Text(trip.name)
                    .font(.title3.weight(.bold))
                    .lineLimit(1).minimumScaleFactor(0.7)
                if let next = WidgetPlanner.nextItem(in: trip, at: entry.date) {
                    HStack(spacing: 4) {
                        Image(systemName: "calendar")
                        if let when = WidgetPlanner.whenText(next, timezone: trip.timezone, now: entry.date) {
                            Text(when).fontWeight(.bold)
                        }
                        Text(next.title).lineLimit(1)
                    }
                    .font(.caption.weight(.medium))
                }
                if let balance = trip.balance { BalanceLine(balance: balance).foregroundStyle(.white.opacity(0.92)) }
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(16)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
        } else {
            EmptyWidgetText().padding(16)
        }
    }
}

struct TripWidgetLarge: View {
    let entry: TripWidgetEntry

    var body: some View {
        if let trip = entry.trip {
            let upcoming = upcomingItems(trip)
            VStack(spacing: 0) {
                ZStack(alignment: .bottomLeading) {
                    TripWidgetArtwork(trip: trip, photo: entry.photo)
                    VStack(alignment: .leading, spacing: 3) {
                        if let phase = WidgetPlanner.phaseText(WidgetPlanner.phase(of: trip, at: entry.date)) { PhaseChip(text: phase) }
                        Spacer(minLength: 0)
                        Text(trip.name).font(.title2.weight(.bold)).lineLimit(1).minimumScaleFactor(0.7)
                        if let balance = trip.balance { BalanceLine(balance: balance) }
                    }
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
                .frame(maxHeight: .infinity)
                .clipped()
                VStack(alignment: .leading, spacing: 7) {
                    Text(upcoming.isEmpty ? "Nothing planned next" : "Up next")
                        .font(.caption.weight(.bold)).foregroundStyle(.secondary).textCase(.uppercase)
                    ForEach(Array(upcoming.enumerated()), id: \.offset) { _, item in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(WidgetPlanner.whenText(item, timezone: trip.timezone, now: entry.date) ?? "")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(trip.tint)
                                .frame(width: 92, alignment: .leading)
                                .lineLimit(1).minimumScaleFactor(0.7)
                            Text(item.title).font(.subheadline.weight(.medium)).lineLimit(1)
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .dynamicTypeSize(...DynamicTypeSize.large)
            }
        } else {
            ZStack { TripWidgetArtwork(trip: nil, photo: nil); EmptyWidgetText().padding(16) }
        }
    }

    private func upcomingItems(_ trip: WidgetTrip) -> [WidgetPlanItem] {
        let expiries = WidgetPlanner.expiry(of: trip.plan, timezone: trip.timezone)
        return Array(zip(trip.plan, expiries).filter { ($0.1 ?? .distantPast) > entry.date }.map(\.0).prefix(4))
    }
}

struct TripWidgetRectangular: View {
    let entry: TripWidgetEntry

    var body: some View {
        if let trip = entry.trip {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(trip.emoji) \(trip.name)").font(.headline).lineLimit(1).widgetAccentable()
                if let phase = WidgetPlanner.phaseText(WidgetPlanner.phase(of: trip, at: entry.date)) {
                    Text(phase).font(.caption).lineLimit(1)
                }
                if let next = WidgetPlanner.nextItem(in: trip, at: entry.date) {
                    Text([WidgetPlanner.whenText(next, timezone: trip.timezone, now: entry.date), next.title].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text("Open AsraySplit").font(.caption)
        }
    }
}

struct TripWidgetInline: View {
    let entry: TripWidgetEntry

    var body: some View {
        if let trip = entry.trip {
            let phase = WidgetPlanner.phaseText(WidgetPlanner.phase(of: trip, at: entry.date))
            let next = WidgetPlanner.nextItem(in: trip, at: entry.date)
            let detail = next.map { [WidgetPlanner.whenText($0, timezone: trip.timezone, now: entry.date), $0.title].compactMap { $0 }.joined(separator: " ") } ?? phase ?? trip.name
            Text("\(trip.emoji) \(detail)")
        } else {
            Text("AsraySplit")
        }
    }
}
