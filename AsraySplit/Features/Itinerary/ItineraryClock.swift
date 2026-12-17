import Foundation

/// Reads the display times written in a plan ("9:30 AM", "9am", "14:00", "7.30 p.m.", "10–11 AM", "Noon")
/// as minutes after midnight. Vague times ("Morning", "After lunch") have no clock time and return nil.
enum ItineraryClock {
    private static let pattern = try! NSRegularExpression(
        pattern: #"^\s*(\d{1,2})(?:[:.h](\d{2}))?\s*(a\.?m\.?|p\.?m\.?|am|pm|a|p)?(?:\s*(?:-|–|—|to)\s*\d{1,2}(?:[:.]\d{2})?\s*(a\.?m\.?|p\.?m\.?|am|pm)?)?\s*$"#,
        options: [.caseInsensitive])

    static func minutes(_ text: String) -> Int? {
        let lowered = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lowered {
        case "noon", "midday", "12 noon": return 12 * 60
        case "midnight": return 0
        default: break
        }
        let range = NSRange(lowered.startIndex..., in: lowered)
        guard let match = pattern.firstMatch(in: lowered, range: range) else { return nil }
        func group(_ i: Int) -> String? { Range(match.range(at: i), in: lowered).map { String(lowered[$0]) } }
        guard var hour = group(1).flatMap(Int.init) else { return nil }
        let minute = group(2).flatMap(Int.init) ?? 0
        // "10–11 AM": the start shares the end's AM/PM when it has none of its own.
        let meridiem = (group(3) ?? group(4))?.replacingOccurrences(of: ".", with: "")
        guard minute < 60 else { return nil }
        if let meridiem {
            guard (1...12).contains(hour) else { return nil }
            if meridiem.hasPrefix("p"), hour != 12 { hour += 12 }
            if meridiem.hasPrefix("a"), hour == 12 { hour = 0 }
        } else {
            // A bare number needs a colon to count as a time ("3 beaches" is not 3:00).
            guard group(2) != nil, hour < 24 else { return nil }
        }
        return hour * 60 + minute
    }
}
