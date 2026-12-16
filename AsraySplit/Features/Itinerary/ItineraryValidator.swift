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
                return ItineraryItem(id: item.id, time: clean(item.time, ItineraryLimits.maxTime), title: title,
                                     place: clean(item.place, ItineraryLimits.maxPlace), notes: clean(item.notes, ItineraryLimits.maxNotes, multiline: true))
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

    private static func clean(_ text: String?, _ limit: Int, multiline: Bool = false) -> String? {
        guard var value = text?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if !multiline { value = value.replacingOccurrences(of: "\n", with: " ") }
        if value.count > limit { value = String(value.prefix(limit)) }
        return value
    }
}
