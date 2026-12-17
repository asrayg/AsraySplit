import Foundation

/// Cleans any parsed itinerary (heuristic or AI) before review: trims and caps text, drops empty
/// items, merges repeated dates (e.g. one day split across two screenshots) and moves dates far
/// outside the trip to "undated" so a misread year or month never lands silently on the plan.
enum ItineraryValidator {
    /// Days before the start / after the end that still count as part of the trip (travel days).
    static let slackDays = 3

    struct Result: Equatable {
        var days: [ItineraryDay]
        var warnings: [String]
        var itemCount: Int { days.reduce(0) { $0 + $1.items.count } }
    }

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    static func isNearTrip(_ date: String, start: Date?, end: Date?) -> Bool {
        guard date.count == 10, let day = PostgresDate.parse(date), PostgresDate.day(day) == date else { return false }
        guard let start else { return true }
        let end = end ?? start
        let lower = calendar.date(byAdding: .day, value: -slackDays, to: calendar.startOfDay(for: start))!
        let upper = calendar.date(byAdding: .day, value: slackDays, to: calendar.startOfDay(for: end))!
        return day >= lower && day <= upper
    }

    static func validate(_ input: [ItineraryDay], tripStart: Date?, tripEnd: Date?) -> Result {
        var warnings: [String] = []
        var days: [ItineraryDay] = []
        var indexByDate: [String: Int] = [:]
        var truncatedItems = false

        for var day in input {
            day.title = clean(day.title, ItineraryLimits.maxTitle)
            if let date = day.date?.trimmingCharacters(in: .whitespaces), !date.isEmpty {
                if isNearTrip(date, start: tripStart, end: tripEnd) {
                    day.date = date
                } else {
                    let label = day.title.map { "“\($0)”" } ?? date
                    warnings.append(String(localized: "\(label) has a date outside the trip (\(date)), so it was left undated. Set the right day before saving."))
                    day.date = nil
                }
            } else {
                day.date = nil
            }
            day.items = day.items.compactMap { item in
                guard let title = clean(item.title, ItineraryLimits.maxTitle) else { return nil }
                let place = clean(item.place, ItineraryLimits.maxPlace)
                let coordinate = place != nil && item.hasCoordinate && (-90...90).contains(item.latitude!) && (-180...180).contains(item.longitude!)
                return ItineraryItem(id: item.id, time: clean(item.time, ItineraryLimits.maxTime), title: title,
                                     place: place, notes: clean(item.notes, ItineraryLimits.maxNotes, multiline: true),
                                     latitude: coordinate ? item.latitude : nil, longitude: coordinate ? item.longitude : nil)
            }
            guard !day.items.isEmpty || day.title != nil else { continue }

            if let date = day.date, let existing = indexByDate[date] {
                days[existing].items += day.items
                if days[existing].title == nil { days[existing].title = day.title }
            } else {
                if let date = day.date { indexByDate[date] = days.count }
                days.append(day)
            }
        }

        for index in days.indices where days[index].items.count > ItineraryLimits.maxItemsPerDay {
            days[index].items = Array(days[index].items.prefix(ItineraryLimits.maxItemsPerDay))
            truncatedItems = true
        }
        if truncatedItems { warnings.append(String(localized: "Some days had more than \(ItineraryLimits.maxItemsPerDay) items; only the first ones were kept.")) }
        if days.count > ItineraryLimits.maxDays {
            days = Array(days.prefix(ItineraryLimits.maxDays))
            warnings.append(String(localized: "Only the first \(ItineraryLimits.maxDays) days were kept."))
        }
        return Result(days: sorted(days), warnings: warnings)
    }

    /// Dated days in order; undated sections keep their relative order after them.
    static func sorted(_ days: [ItineraryDay]) -> [ItineraryDay] {
        let dated = days.filter { $0.date != nil }.sorted { $0.date! < $1.date! }
        return dated + days.filter { $0.date == nil }
    }

    /// "Add to current plan": imported items join existing days with the same date.
    static func append(_ imported: [ItineraryDay], to existing: [ItineraryDay]) -> [ItineraryDay] {
        var result = existing
        for day in imported {
            if let date = day.date, let index = result.firstIndex(where: { $0.date == date }) {
                result[index].items += day.items
                if result[index].title == nil { result[index].title = day.title }
            } else {
                result.append(day)
            }
        }
        return sorted(result)
    }

    struct MergeSummary: Equatable {
        var added = 0
        var updated = 0
        var unchanged = 0
    }

    /// "Merge with current plan": re-importing an updated doc updates the stops it already has instead of
    /// duplicating them. An imported item matches an existing one on the same day with the same title
    /// (ignoring case and accents), or the same time and a title that contains the other. Matches keep their
    /// id, title and map pin (unless the place changed) and take the import's time, place and notes when it has them.
    /// Nothing already in the plan is removed. New items go in time order when both have a readable time.
    static func merge(_ imported: [ItineraryDay], into existing: [ItineraryDay]) -> (days: [ItineraryDay], summary: MergeSummary) {
        var result = existing
        var summary = MergeSummary()
        for day in imported {
            guard let index = day.date.flatMap({ date in result.firstIndex { $0.date == date } })
                    ?? (day.date == nil ? result.firstIndex { $0.date == nil && $0.title != nil && key($0.title) == key(day.title) } : nil) else {
                result.append(day)
                summary.added += day.items.count
                continue
            }
            if result[index].title == nil { result[index].title = day.title }
            var claimed = Set<UUID>()
            for item in day.items {
                if let match = result[index].items.firstIndex(where: { !claimed.contains($0.id) && same($0, item) }) {
                    claimed.insert(result[index].items[match].id)
                    var current = result[index].items[match]
                    let before = current
                    // The title stays as it is in the app: it may have been reworded there on purpose.
                    if let time = item.time { current.time = time }
                    if let place = item.place, key(place) != key(current.place) {
                        current.place = place
                        current.latitude = item.latitude
                        current.longitude = item.longitude
                    }
                    if let notes = item.notes { current.notes = notes }
                    result[index].items[match] = current
                    if current == before { summary.unchanged += 1 } else { summary.updated += 1 }
                } else {
                    insert(item, into: &result[index].items)
                    claimed.insert(item.id)
                    summary.added += 1
                }
            }
        }
        return (sorted(result), summary)
    }

    private static func same(_ a: ItineraryItem, _ b: ItineraryItem) -> Bool {
        let ta = key(a.title), tb = key(b.title)
        if ta == tb { return true }
        guard let x = a.time.flatMap(ItineraryClock.minutes), let y = b.time.flatMap(ItineraryClock.minutes), x == y else { return false }
        return !ta.isEmpty && !tb.isEmpty && (ta.contains(tb) || tb.contains(ta))
    }

    private static func insert(_ item: ItineraryItem, into items: inout [ItineraryItem]) {
        if let minutes = item.time.flatMap(ItineraryClock.minutes),
           let at = items.firstIndex(where: { other in other.time.flatMap(ItineraryClock.minutes).map { $0 > minutes } ?? false }) {
            items.insert(item, at: at)
        } else {
            items.append(item)
        }
    }

    private static func key(_ text: String?) -> String {
        (text ?? "").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    private static func clean(_ text: String?, _ limit: Int, multiline: Bool = false) -> String? {
        guard var value = text?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if !multiline { value = value.replacingOccurrences(of: "\n", with: " ") }
        if value.count > limit { value = String(value.prefix(limit)) }
        return value
    }
}
