import Foundation

// Shared by the app (which writes the snapshot) and the AsraySplitWidgets extension (which only reads it).
// The widget never signs in or calls the network: everything it shows comes from this snapshot in the App Group.

/// Everything the home-screen widget may show, written by the app whenever trips, balances or plans change.
struct WidgetSnapshot: Codable, Equatable, Sendable {
    static let currentVersion = 1
    var version = WidgetSnapshot.currentVersion
    var trips: [WidgetTrip]
}

struct WidgetTrip: Codable, Equatable, Sendable, Identifiable {
    var id: UUID
    var name: String
    var emoji: String
    var colorHex: String
    /// IANA time zone the trip's days and plan times are written in.
    var timezone: String
    /// Trip-local calendar days, `yyyy-MM-dd`.
    var startDay: String?
    var endDay: String?
    /// File name of the downscaled trip photo in the widget folder; nil shows the emoji.
    var photoFile: String?
    /// The signed-in person's balance, already formatted by the app ("You owe Sam €42.10").
    var balance: WidgetBalance?
    /// Plan stops from the day the snapshot was written onward, in plan order.
    var plan: [WidgetPlanItem]
}

struct WidgetBalance: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case owe, owed, settled }
    var kind: Kind
    /// Signed net in minor units (negative: the person owes). Kept for completeness; the widget shows `text`.
    var netMinor: Int64
    var currency: String
    var text: String
}

struct WidgetPlanItem: Codable, Equatable, Sendable {
    /// Trip-local day, `yyyy-MM-dd`.
    var day: String
    /// Display time as written in the plan ("9:30 AM", "Morning").
    var time: String?
    /// Minutes after trip-local midnight when `time` is a clock time.
    var minutes: Int?
    var title: String
    var place: String?
}

/// Reads and writes the snapshot and its photos in the App Group container.
struct WidgetSnapshotStore: Sendable {
    let root: URL

    static var appGroupIdentifier: String? {
        (Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String).flatMap { $0.isEmpty || $0.hasPrefix("$(") ? nil : $0 }
    }

    /// Nil when the App Group isn't available (e.g. unsigned builds).
    static func shared() -> WidgetSnapshotStore? {
        guard let id = appGroupIdentifier, let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) else { return nil }
        return WidgetSnapshotStore(root: url.appending(path: "Widget", directoryHint: .isDirectory))
    }

    init(root: URL) {
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private var snapshotURL: URL { root.appending(path: "snapshot.json") }
    func photoURL(_ file: String) -> URL { root.appending(path: file) }

    func load() -> WidgetSnapshot? {
        guard let data = try? Data(contentsOf: snapshotURL),
              let snapshot = try? JSONDecoder().decode(WidgetSnapshot.self, from: data),
              snapshot.version == WidgetSnapshot.currentVersion else { return nil }
        return snapshot
    }

    /// Writes the snapshot; returns false when nothing changed (so callers can skip reloading widgets).
    @discardableResult
    func save(_ snapshot: WidgetSnapshot) throws -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(snapshot)
        if let existing = try? Data(contentsOf: snapshotURL), existing == data { return false }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try data.write(to: snapshotURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return true
    }

    func hasPhoto(_ file: String) -> Bool { FileManager.default.fileExists(atPath: photoURL(file).path) }

    func savePhoto(_ data: Data, as file: String) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try data.write(to: photoURL(file), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Deletes photos no trip points at any more.
    func removePhotos(except keep: Set<String>) {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for file in files where file.hasSuffix(".jpg") && !keep.contains(file) {
            try? FileManager.default.removeItem(at: photoURL(file))
        }
    }

    /// Sign-out / account deletion: nothing of the person's trips stays on the home screen.
    func wipe() {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// Photo file name for a trip icon storage path (paths are immutable, so a new photo gets a new file).
    static func photoFile(forIconPath path: String) -> String {
        path.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ".jpg", with: "") + ".jpg"
    }
}

/// Pure date logic for the widget: where a trip is in time, what's next, and when the widget must redraw.
enum WidgetPlanner {
    enum Phase: Equatable, Sendable {
        /// Before the trip: whole days until it starts (1 = tomorrow).
        case upcoming(daysUntil: Int)
        /// During the trip: day `day` of `of` (1-based).
        case during(day: Int, of: Int)
        case ended
        case undated
    }

    static func calendar(_ timezone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timezone) ?? .current
        return calendar
    }

    /// `yyyy-MM-dd` of `date` in the trip's time zone.
    static func dayString(_ date: Date, timezone: String) -> String {
        let parts = calendar(timezone).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
    }

    private static func ymd(_ day: String) -> (Int, Int, Int)? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return (parts[0], parts[1], parts[2])
    }

    /// Whole calendar days from `a` to `b` (both `yyyy-MM-dd`), independent of any time zone.
    static func daysBetween(_ a: String, _ b: String) -> Int? {
        guard let x = ymd(a), let y = ymd(b) else { return nil }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        guard let from = utc.date(from: DateComponents(year: x.0, month: x.1, day: x.2)),
              let to = utc.date(from: DateComponents(year: y.0, month: y.1, day: y.2)) else { return nil }
        return utc.dateComponents([.day], from: from, to: to).day
    }

    /// The instant a trip-local day starts, plus `minutes`.
    static func instant(day: String, minutes: Int = 0, timezone: String) -> Date? {
        guard let (y, m, d) = ymd(day) else { return nil }
        let calendar = calendar(timezone)
        guard let midnight = calendar.date(from: DateComponents(year: y, month: m, day: d)) else { return nil }
        return calendar.date(byAdding: .minute, value: minutes, to: midnight)
    }

    static func phase(of trip: WidgetTrip, at now: Date) -> Phase {
        guard let start = trip.startDay else { return .undated }
        let today = dayString(now, timezone: trip.timezone)
        let end = trip.endDay ?? start
        guard let untilStart = daysBetween(today, start), let length = daysBetween(start, end) else { return .undated }
        if untilStart > 0 { return .upcoming(daysUntil: untilStart) }
        let index = -untilStart + 1
        if index > length + 1 { return .ended }
        return .during(day: index, of: max(length + 1, 1))
    }

    /// When an item stops being "next": a timed stop at its start time; an untimed stop when the next timed
    /// stop after it that day starts (or at the end of its day).
    static func expiry(of items: [WidgetPlanItem], timezone: String) -> [Date?] {
        var result: [Date?] = Array(repeating: nil, count: items.count)
        for (index, item) in items.enumerated() {
            if let minutes = item.minutes {
                result[index] = instant(day: item.day, minutes: minutes, timezone: timezone)
                continue
            }
            let laterTimed = items[(index + 1)...].first { $0.day == item.day && $0.minutes != nil }
            if let laterTimed, let minutes = laterTimed.minutes {
                result[index] = instant(day: item.day, minutes: minutes, timezone: timezone)
            } else {
                result[index] = instant(day: item.day, minutes: 24 * 60, timezone: timezone)
            }
        }
        return result
    }

    static func nextItem(in trip: WidgetTrip, at now: Date) -> WidgetPlanItem? {
        let expiries = expiry(of: trip.plan, timezone: trip.timezone)
        for (item, expiry) in zip(trip.plan, expiries) {
            guard let expiry else { continue }
            if expiry > now { return item }
        }
        return nil
    }

    /// The trip to show when the person hasn't picked one: happening now, else the soonest upcoming,
    /// else the one that ended most recently, else the first.
    static func defaultTrip(_ trips: [WidgetTrip], at now: Date) -> WidgetTrip? {
        var during: [(WidgetTrip, Int)] = [], upcoming: [(WidgetTrip, Int)] = [], ended: [(WidgetTrip, String)] = []
        for trip in trips {
            switch phase(of: trip, at: now) {
            case .during(let day, _): during.append((trip, day))
            case .upcoming(let days): upcoming.append((trip, days))
            case .ended: ended.append((trip, trip.endDay ?? trip.startDay ?? ""))
            case .undated: break
            }
        }
        if let trip = during.min(by: { $0.1 < $1.1 })?.0 { return trip }
        if let trip = upcoming.min(by: { $0.1 < $1.1 })?.0 { return trip }
        if let trip = ended.max(by: { $0.1 < $1.1 })?.0 { return trip }
        return trips.first
    }

    static func select(_ trips: [WidgetTrip], preferred: UUID?, at now: Date) -> WidgetTrip? {
        if let preferred, let trip = trips.first(where: { $0.id == preferred }) { return trip }
        return defaultTrip(trips, at: now)
    }

    /// Moments the widget must redraw without the app: each plan stop expiring and each trip-local midnight
    /// (so "Day N" and "In N days" roll over), within `horizon`. Always starts with `now`.
    static func entryDates(for trip: WidgetTrip?, from now: Date, horizon: TimeInterval = 48 * 3600, limit: Int = 40) -> [Date] {
        var dates: Set<Date> = [now]
        if let trip {
            let end = now.addingTimeInterval(horizon)
            for expiry in expiry(of: trip.plan, timezone: trip.timezone).compactMap({ $0 }) where expiry > now && expiry <= end {
                dates.insert(expiry)
            }
            let calendar = calendar(trip.timezone)
            var midnight = calendar.startOfDay(for: now)
            while let next = calendar.date(byAdding: .day, value: 1, to: midnight), next <= end {
                dates.insert(next)
                midnight = next
            }
        }
        return Array(dates.sorted().prefix(limit))
    }

    // MARK: Text

    static func phaseText(_ phase: Phase) -> String? {
        switch phase {
        case .upcoming(1): String(localized: "Tomorrow")
        case .upcoming(let days): String(localized: "In \(days) days")
        case .during(let day, let total): String(localized: "Day \(day) of \(total)")
        case .ended: String(localized: "Trip ended")
        case .undated: nil
        }
    }

    /// "9:30 AM", "Tomorrow 8:45", "Fri 11:00" (the day is named only when it isn't today).
    static func whenText(_ item: WidgetPlanItem, timezone: String, now: Date, locale: Locale = .current) -> String? {
        let today = dayString(now, timezone: timezone)
        let dayLabel: String?
        switch daysBetween(today, item.day) {
        case 0?: dayLabel = nil
        case 1?: dayLabel = String(localized: "Tomorrow")
        default:
            if let date = instant(day: item.day, minutes: 12 * 60, timezone: timezone) {
                var style = Date.FormatStyle(locale: locale).weekday(.abbreviated)
                style.timeZone = TimeZone(identifier: timezone) ?? .current
                dayLabel = date.formatted(style)
            } else { dayLabel = nil }
        }
        let parts = [dayLabel, item.time].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}
