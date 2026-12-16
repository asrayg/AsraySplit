import Foundation

/// Deterministic itinerary parser (no AI): date headers start days, lines starting with a time start
/// items, and bullets/indented lines under a timed item become its notes. Output is a draft the user
/// reviews; `ItineraryValidator` runs on it like on AI output.
struct ItineraryTextParser {
    var tripStart: Date?
    var tripEnd: Date?
    /// Used for the year when the trip has no dates.
    var referenceDate: Date = .now

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let monthPattern = "(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\\.?"
    private static let weekdayPattern = "(?:mon|tue|wed|thu|fri|sat|sun)[a-z]*\\.?"
    private static let weekdays = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }
    private static let isoDate = regex(#"\b(\d{4})-(\d{1,2})-(\d{1,2})\b"#)
    private static let monthFirst = regex("(?:\\b\(weekdayPattern),?\\s+)?\\b\(monthPattern)\\s+(\\d{1,2})(?:st|nd|rd|th)?\\b(?:,?\\s+(\\d{4}))?")
    private static let dayFirst = regex("(?:\\b\(weekdayPattern),?\\s+)?\\b(\\d{1,2})(?:st|nd|rd|th)?\\s+(?:of\\s+)?\(monthPattern)(?:,?\\s+(\\d{4}))?")
    private static let numericDate = regex(#"(?:\b(?:mon|tue|wed|thu|fri|sat|sun)[a-z]*\.?,?\s+)?\b(\d{1,2})/(\d{1,2})(?:/(\d{2,4}))?\b"#)
    private static let dayNumber = regex(#"^day\s+(\d{1,2})\b"#)
    private static let weekdayOnly = regex("^(\(weekdayPattern))\\b")
    private static let bullet = regex(#"^(?:[-*•·▪◦‣–—>]|\d{1,2}[.)]|\[[ xX]?\])\s+"#)
    private static let time = regex(#"^(\d{1,2})(?:[:.](\d{2}))?\s*(a\.?m\.?|p\.?m\.?|am|pm|a|p)?(?:\s*(?:-|–|—|to)\s*(\d{1,2})(?:[:.](\d{2}))?\s*(a\.?m\.?|p\.?m\.?|am|pm)?)?(?=$|[\s:,\-–—|)])"#)
    private static let partOfDay = regex(#"^(morning|afternoon|evening|night|tonight|noon|midday|midnight|late night|lunch|dinner|breakfast)\s*[:\-–—]\s*"#)
    private static let placeLabel = regex(#"^(?:📍\s*|(?:location|address|where|place|meet at)\s*[:\-–]\s*)(.+)$"#)
    private static let noise = regex(#"^(?:page\s+\d+(?:\s+of\s+\d+)?|\d+\s*(?:/|of)\s*\d+|[\W_]+)$"#)

    // MARK: Parse

    func parse(_ text: String) -> [ItineraryDay] {
        var days: [ItineraryDay] = []
        var lastTimed = false

        func currentDay() -> Int {
            if days.isEmpty { days.append(ItineraryDay(date: nil, title: nil)) }
            return days.count - 1
        }

        for rawLine in text.replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n") {
            let indented = rawLine.hasPrefix("  ") || rawLine.hasPrefix("\t")
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            line = line.replacingOccurrences(of: "\u{FEFF}", with: "")
            guard !line.isEmpty, !Self.matches(Self.noise, line) else { continue }

            if let header = header(line) {
                days.append(ItineraryDay(date: header.date, title: header.title))
                lastTimed = false
                continue
            }

            let body = Self.strip(Self.bullet, from: line)
            guard !body.isEmpty else { continue }

            if let (time, rest) = Self.leadingTime(body), !rest.isEmpty {
                let index = currentDay()
                let (title, place) = Self.splitPlace(rest)
                days[index].items.append(ItineraryItem(time: time, title: title, place: place))
                lastTimed = true
                continue
            }

            // A plain line before any day header is a document title or intro: skip it.
            guard !days.isEmpty else { continue }
            let index = days.count - 1

            if var item = days[index].items.last, lastTimed || indented {
                if let place = Self.capture(Self.placeLabel, body), item.place == nil {
                    item.place = place
                } else {
                    item.notes = [item.notes, body].compactMap { $0 }.joined(separator: "\n")
                }
                days[index].items[days[index].items.count - 1] = item
            } else if let place = Self.capture(Self.placeLabel, body), var item = days[index].items.last, item.place == nil {
                item.place = place
                days[index].items[days[index].items.count - 1] = item
            } else {
                let (title, place) = Self.splitPlace(body)
                days[index].items.append(ItineraryItem(time: nil, title: title, place: place))
            }
        }
        return days.filter { !$0.items.isEmpty || $0.date != nil || $0.title != nil }
    }

    // MARK: Headers

    struct Header: Equatable { var date: String?; var title: String? }

    /// A short line that starts with a date (or "Day 3", or a bare weekday) and has no leading time.
    func header(_ line: String) -> Header? {
        guard line.count <= 90 else { return nil }
        var text = Self.strip(Self.bullet, from: line).trimmingCharacters(in: CharacterSet(charactersIn: "#*_ "))
        if let (time, _) = Self.leadingTime(text), time.first?.isNumber == true { return nil }
        var dayIndex: Int?
        if let m = Self.dayNumber.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let r = Range(m.range(at: 1), in: text) {
            dayIndex = Int(text[r])
            text = String(text[Range(m.range, in: text)!.upperBound...])
            text = text.trimmingCharacters(in: CharacterSet(charactersIn: " -–—:|,.()"))
        }
        if let found = Self.dateMatch(in: text, parser: self), found.offset <= 3 {
            let remainder = text.replacingCharacters(in: found.range, with: " ")
            // "Nov 26 – Dec 1" is the trip's date range (a subtitle), not a day.
            if Self.dateMatch(in: remainder, parser: self) != nil { return nil }
            let title = Self.cleanTitle(remainder)
            return Header(date: found.date, title: title)
        }
        if let dayIndex, (1...ItineraryLimits.maxDays).contains(dayIndex) {
            let date = tripStart.flatMap { Self.calendar.date(byAdding: .day, value: dayIndex - 1, to: $0) }.map(PostgresDate.day)
            return Header(date: date, title: Self.cleanTitle(text) ?? (date == nil ? String(localized: "Day \(dayIndex)") : nil))
        }
        // "Friday – Old San Juan": only when the trip dates pin down which Friday.
        if let m = Self.weekdayOnly.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let r = Range(m.range, in: text),
           text.count <= 60, Self.leadingTime(String(text[r.upperBound...]).trimmingCharacters(in: .whitespaces)) == nil {
            let word = String(text[r]).lowercased()
            let rest = String(text[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            let isWholeWord = Self.weekdays.contains { word.hasPrefix($0) } && (word.count <= 4 || word.hasSuffix("day") || word.hasSuffix("day."))
            // "Friday" or "Friday – Old San Juan", but not "Sunday brunch".
            if isWholeWord, rest.isEmpty || rest.first.map({ ",-–—:|".contains($0) }) == true, let date = dateForWeekday(word) {
                return Header(date: date, title: Self.cleanTitle(rest))
            }
        }
        return nil
    }

    private func dateForWeekday(_ word: String) -> String? {
        guard let start = tripStart, let index = Self.weekdays.firstIndex(where: { word.hasPrefix($0) }) else { return nil }
        let end = tripEnd ?? start
        var day = start
        while day <= end {
            if Self.calendar.component(.weekday, from: day) == index + 1 { return PostgresDate.day(day) }
            day = Self.calendar.date(byAdding: .day, value: 1, to: day)!
        }
        return nil
    }

    private struct DateMatch { var date: String; var range: Range<String.Index>; var offset: Int }

    private static func dateMatch(in text: String, parser: ItineraryTextParser) -> DateMatch? {
        let ns = NSRange(text.startIndex..., in: text)
        var best: DateMatch?
        func consider(_ m: NSTextCheckingResult, year: Int?, month: Int?, day: Int?) {
            guard let month, let day, let range = Range(m.range, in: text), let date = parser.resolve(year: year, month: month, day: day) else { return }
            let offset = text.distance(from: text.startIndex, to: range.lowerBound)
            if best == nil || offset < best!.offset { best = DateMatch(date: date, range: range, offset: offset) }
        }
        func int(_ m: NSTextCheckingResult, _ i: Int) -> Int? { Range(m.range(at: i), in: text).flatMap { Int(text[$0]) } }
        func month(_ m: NSTextCheckingResult, _ i: Int) -> Int? {
            Range(m.range(at: i), in: text).flatMap { r in months.firstIndex { text[r].lowercased().hasPrefix($0) }.map { $0 + 1 } }
        }
        if let m = isoDate.firstMatch(in: text, range: ns) { consider(m, year: int(m, 1), month: int(m, 2), day: int(m, 3)) }
        if let m = monthFirst.firstMatch(in: text, range: ns) { consider(m, year: int(m, 3), month: month(m, 1), day: int(m, 2)) }
        if let m = dayFirst.firstMatch(in: text, range: ns) { consider(m, year: int(m, 3), month: month(m, 2), day: int(m, 1)) }
        if let m = numericDate.firstMatch(in: text, range: ns) {
            let year = int(m, 3).map { $0 < 100 ? 2000 + $0 : $0 }
            consider(m, year: year, month: int(m, 1), day: int(m, 2))
        }
        return best
    }

    /// Builds `yyyy-MM-dd`, choosing the year closest to the trip when none is written.
    func resolve(year: Int?, month: Int, day: Int) -> String? {
        func make(_ y: Int) -> Date? {
            let date = Self.calendar.date(from: DateComponents(year: y, month: month, day: day))
            // Reject rollovers like Feb 30 → Mar 2.
            guard let date, Self.calendar.component(.month, from: date) == month, Self.calendar.component(.day, from: date) == day else { return nil }
            return date
        }
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        if let year { return make(year).map(PostgresDate.day) }
        let anchor = tripStart ?? referenceDate
        let anchorYear = Self.calendar.component(.year, from: anchor)
        let candidates = [anchorYear - 1, anchorYear, anchorYear + 1].compactMap(make)
        return candidates.min { abs($0.timeIntervalSince(anchor)) < abs($1.timeIntervalSince(anchor)) }.map(PostgresDate.day)
    }

    // MARK: Lines

    /// "9am Breakfast" → ("9:00 AM", "Breakfast"); "14:30 – Museum" → ("2:30 PM", "Museum"); "Morning: Hike" → ("Morning", "Hike").
    static func leadingTime(_ line: String) -> (String, String)? {
        let ns = NSRange(line.startIndex..., in: line)
        if let m = partOfDay.firstMatch(in: line, range: ns), let r = Range(m.range(at: 1), in: line), let whole = Range(m.range, in: line) {
            let rest = String(line[whole.upperBound...]).trimmingCharacters(in: .whitespaces)
            return (line[r].capitalized, rest)
        }
        guard let m = time.firstMatch(in: line, range: ns), let whole = Range(m.range, in: line) else { return nil }
        func group(_ i: Int) -> String? { Range(m.range(at: i), in: line).map { String(line[$0]) } }
        guard let hour = group(1).flatMap(Int.init) else { return nil }
        let minute = group(2).flatMap(Int.init)
        var meridiem = group(3)?.lowercased().replacingOccurrences(of: ".", with: "")
        let endMeridiem = group(6)?.lowercased().replacingOccurrences(of: ".", with: "")
        // A bare number ("3 beaches") is not a time; a single "a"/"p" only counts right after digits.
        if minute == nil && meridiem == nil && endMeridiem == nil { return nil }
        if meridiem == nil, group(4) != nil { meridiem = endMeridiem }
        guard let start = format(hour: hour, minute: minute ?? 0, meridiem: meridiem) else { return nil }
        var display = start
        if let endHour = group(4).flatMap(Int.init), let end = format(hour: endHour, minute: group(5).flatMap(Int.init) ?? 0, meridiem: endMeridiem ?? meridiem) {
            let joined = "\(start)–\(end)"
            if joined.count <= ItineraryLimits.maxTime { display = joined }
        }
        let rest = String(line[whole.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " :-–—|,)"))
        return (display, rest)
    }

    static func format(hour: Int, minute: Int, meridiem: String?) -> String? {
        guard (0...59).contains(minute) else { return nil }
        let mm = String(format: "%02d", minute)
        switch meridiem?.first {
        case "a":
            guard (1...12).contains(hour) else { return nil }
            return "\(hour):\(mm) AM"
        case "p":
            guard (1...12).contains(hour) else { return nil }
            return "\(hour):\(mm) PM"
        default:
            guard (0...23).contains(hour) else { return nil }
            if hour == 0 { return "12:\(mm) AM" }
            if hour >= 13 { return "\(hour - 12):\(mm) PM" }
            if hour == 12 { return "12:\(mm) PM" }
            return "\(hour):\(mm)"
        }
    }

    /// "Dinner @ Bebo's Café" → ("Dinner", "Bebo's Café").
    static func splitPlace(_ text: String) -> (String, String?) {
        for separator in [" @ ", " 📍 "] {
            if let r = text.range(of: separator) {
                let title = text[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
                let place = text[r.upperBound...].trimmingCharacters(in: .whitespaces)
                if !title.isEmpty, !place.isEmpty { return (title, place) }
            }
        }
        return (text, nil)
    }

    private static func cleanTitle(_ text: String) -> String? {
        let cleaned = text.trimmingCharacters(in: CharacterSet(charactersIn: " -–—:|,.()#*_\t"))
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func strip(_ regex: NSRegularExpression, from text: String) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "").trimmingCharacters(in: .whitespaces)
    }

    private static func capture(_ regex: NSRegularExpression, _ text: String) -> String? {
        guard let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let r = Range(m.range(at: 1), in: text) else { return nil }
        let value = text[r].trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }
}
