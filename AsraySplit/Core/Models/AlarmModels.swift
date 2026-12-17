import Foundation

/// A trip alarm. `group` alarms are set by the trip owner/admins for everyone or chosen people; `personal`
/// alarms belong to one member and only ring for them. Times are wall-clock times in `timezone`.
struct TripAlarm: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case group, personal }

    var id: UUID
    var tripId: TripID
    var createdBy: UserID
    var kind: Kind
    var label: String
    var note: String?
    /// `yyyy-MM-dd` for a one-off alarm; nil when it repeats.
    var alarmDate: String?
    /// `HH:mm`, 24-hour.
    var alarmTime: String
    /// ISO weekdays, 1 = Monday … 7 = Sunday. Empty for a one-off alarm.
    var repeatDays: [Int]
    var timezone: String
    var sound: AlarmSound
    var targetAll: Bool
    var targetUserIds: [UserID]
    var enabled: Bool
    var revision: Int
    var createdAt: Date?
    var updatedAt: Date?
    /// Everyone's acknowledgements for leaders and the creator of a group alarm; otherwise only mine.
    var acks: [TripAlarmAck] = []

    var repeats: Bool { !repeatDays.isEmpty }

    func ack(for user: UserID?) -> TripAlarmAck? { acks.first { $0.userId == user } }
}

struct TripAlarmAck: Codable, Hashable, Sendable {
    var userId: UserID
    var muted: Bool
    var acknowledgedAt: Date?
    /// The scheduled time of the ring that was stopped.
    var acknowledgedOccurrence: Date?
}

enum AlarmSound: String, Codable, CaseIterable, Identifiable, Sendable {
    case beacon, siren, chime

    var id: String { rawValue }
    var title: String {
        switch self {
        case .beacon: String(localized: "Beacon")
        case .siren: String(localized: "Siren")
        case .chime: String(localized: "Chime")
        }
    }
    /// Bundled sound file (≤ 30 s, as iOS requires for notification sounds).
    var fileName: String { "alarm-\(rawValue).caf" }
}

/// What the editor sends. `id` doubles as the idempotency key for creates.
struct AlarmDraft: Codable, Equatable, Sendable {
    var id = UUID()
    var tripID: TripID
    var kind: TripAlarm.Kind
    var label = ""
    var note = ""
    var alarmDate: String?
    var alarmTime = "07:00"
    var repeatDays: [Int] = []
    var timezone: String
    var sound: AlarmSound = .beacon
    var targetAll = true
    var targetUserIds: [UserID] = []
    var enabled = true

    init(tripID: TripID, kind: TripAlarm.Kind, timezone: String, date: String?) {
        self.tripID = tripID
        self.kind = kind
        self.timezone = timezone
        self.alarmDate = date
    }

    init(_ alarm: TripAlarm) {
        id = alarm.id
        tripID = alarm.tripId
        kind = alarm.kind
        label = alarm.label
        note = alarm.note ?? ""
        alarmDate = alarm.alarmDate
        alarmTime = alarm.alarmTime
        repeatDays = alarm.repeatDays
        timezone = alarm.timezone
        sound = alarm.sound
        targetAll = alarm.targetAll
        targetUserIds = alarm.targetUserIds
        enabled = alarm.enabled
    }

    /// The problem to show before saving, or nil when it can be saved.
    var problem: String? {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return String(localized: "Give the alarm a name.") }
        if trimmed.count > 120 { return String(localized: "Keep the name under 120 characters.") }
        if note.count > 500 { return String(localized: "Keep the note under 500 characters.") }
        if (alarmDate == nil) == repeatDays.isEmpty { return String(localized: "Pick a date, or the days it repeats on.") }
        if kind == .group, !targetAll, targetUserIds.isEmpty { return String(localized: "Choose who this alarm is for.") }
        return nil
    }

    /// Wire format for `save_trip_alarm`.
    var payload: [String: JSONValue] {
        var out: [String: JSONValue] = [
            "id": .string(id.uuidString.lowercased()),
            "kind": .string(kind.rawValue),
            "label": .string(label.trimmingCharacters(in: .whitespacesAndNewlines)),
            "alarm_time": .string(alarmTime),
            "repeat_days": .array(repeatDays.sorted().map { .integer(Int64($0)) }),
            "timezone": .string(timezone),
            "sound": .string(sound.rawValue),
            "target_all": .bool(kind == .group && targetAll),
            "target_user_ids": .array((kind == .group && !targetAll ? targetUserIds : []).map { .string($0.uuidString.lowercased()) }),
            "enabled": .bool(enabled),
        ]
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        out["note"] = trimmedNote.isEmpty ? .null : .string(trimmedNote)
        out["alarm_date"] = alarmDate.map { .string($0) } ?? .null
        return out
    }
}

/// Who may do what (mirrors `save_trip_alarm`, `delete_trip_alarm`, `set_trip_alarm_ack`).
enum AlarmRules {
    static func canCreateGroupAlarms(in trip: Trip) -> Bool { trip.canManage(.admin) && !trip.isArchived }

    static func canEdit(_ alarm: TripAlarm, in trip: Trip, me: UserID?) -> Bool {
        guard !trip.isArchived else { return false }
        switch alarm.kind {
        case .personal: return alarm.createdBy == me
        case .group: return trip.canManage(.admin)
        }
    }

    static func targets(_ alarm: TripAlarm, user: UserID?) -> Bool {
        guard let user else { return false }
        switch alarm.kind {
        case .personal: return alarm.createdBy == user
        case .group: return alarm.targetAll || alarm.targetUserIds.contains(user)
        }
    }

    /// Whether this alarm should ring on `user`'s phone.
    static func rings(_ alarm: TripAlarm, for user: UserID?) -> Bool {
        alarm.enabled && targets(alarm, user: user) && alarm.ack(for: user)?.muted != true
    }

    /// The people a group alarm is for, among the trip's active members.
    static func targetMembers(_ alarm: TripAlarm, in trip: Trip) -> [TripMember] {
        switch alarm.kind {
        case .personal: return trip.activeMembers.filter { $0.userId == alarm.createdBy }
        case .group: return trip.activeMembers.filter { alarm.targetAll || alarm.targetUserIds.contains($0.userId) }
        }
    }
}

/// Turns alarms into concrete ring times. Pure, so it's unit-tested across time zones and DST.
enum AlarmPlanner {
    struct Ring: Hashable, Sendable {
        var alarmID: UUID
        var tripID: TripID
        var fireDate: Date
        var label: String
        var note: String?
        var sound: AlarmSound
    }

    static func calendar(_ timezone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timezone) ?? .current
        return calendar
    }

    static func time(_ text: String) -> (hour: Int, minute: Int)? {
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) else { return nil }
        return (parts[0], parts[1])
    }

    /// The wall-clock time on a calendar day in the alarm's zone. A time skipped by a DST jump rings at the
    /// first valid minute after it; a repeated hour rings the first time round.
    static func date(day: DateComponents, hour: Int, minute: Int, calendar: Calendar) -> Date? {
        guard let start = calendar.date(from: DateComponents(timeZone: calendar.timeZone, year: day.year, month: day.month, day: day.day))
        else { return nil }
        return calendar.nextDate(after: start.addingTimeInterval(-1), matching: DateComponents(hour: hour, minute: minute),
                                 matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)
    }

    /// ISO weekday (1 = Monday) of a Gregorian `weekday` (1 = Sunday).
    static func isoWeekday(_ weekday: Int) -> Int { (weekday + 5) % 7 + 1 }

    /// Upcoming rings of one alarm after `now`, within `horizon` (one-offs: at most one).
    static func rings(of alarm: TripAlarm, after now: Date, horizon: TimeInterval = 8 * 86_400) -> [Ring] {
        guard let (hour, minute) = time(alarm.alarmTime) else { return [] }
        let calendar = calendar(alarm.timezone)
        func ring(_ date: Date) -> Ring {
            Ring(alarmID: alarm.id, tripID: alarm.tripId, fireDate: date, label: alarm.label, note: alarm.note, sound: alarm.sound)
        }
        if let day = alarm.alarmDate {
            let parts = day.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3,
                  let fire = date(day: DateComponents(year: parts[0], month: parts[1], day: parts[2]), hour: hour, minute: minute, calendar: calendar),
                  fire > now, fire <= now.addingTimeInterval(max(horizon, 400 * 86_400))
            else { return [] }
            return [ring(fire)]
        }
        var out: [Ring] = []
        let days = Int(horizon / 86_400) + 1
        let today = calendar.startOfDay(for: now)
        for offset in 0...days {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            let weekday = isoWeekday(calendar.component(.weekday, from: day))
            guard alarm.repeatDays.contains(weekday) else { continue }
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            if let fire = date(day: parts, hour: hour, minute: minute, calendar: calendar), fire > now, fire <= now.addingTimeInterval(horizon) {
                out.append(ring(fire))
            }
        }
        return out
    }

    /// Every ring for `user` across alarms, soonest first, skipping muted alarms and rings already acknowledged.
    static func plan(_ alarms: [TripAlarm], for user: UserID?, after now: Date, horizon: TimeInterval = 8 * 86_400, limit: Int) -> [Ring] {
        alarms.filter { AlarmRules.rings($0, for: user) }
            .flatMap { alarm -> [Ring] in
                let acked = alarm.ack(for: user)?.acknowledgedOccurrence
                // A one-off alarm is longer-range (it may be set days ahead); repeats look a week ahead.
                return rings(of: alarm, after: now, horizon: alarm.repeats ? horizon : 400 * 86_400).filter { $0.fireDate != acked }
            }
            .sorted { $0.fireDate < $1.fireDate }
            .prefix(limit)
            .map { $0 }
    }

    /// "5:30 AM" in the alarm's zone.
    static func timeText(_ alarm: TripAlarm, locale: Locale = .current) -> String {
        guard let (hour, minute) = time(alarm.alarmTime) else { return alarm.alarmTime }
        var calendar = calendar(alarm.timezone)
        calendar.locale = locale
        let date = calendar.date(from: DateComponents(year: 2026, month: 1, day: 5, hour: hour, minute: minute)) ?? .now
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter.string(from: date)
    }

    /// "Sun, Dec 20", "Every day", "Weekdays", "Mon, Wed, Fri".
    static func scheduleText(_ alarm: TripAlarm, locale: Locale = .current) -> String {
        if let day = alarm.alarmDate, let date = PostgresDate.parse(day) {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.setLocalizedDateFormatFromTemplate("EEEMMMd")
            return formatter.string(from: date)
        }
        let days = Set(alarm.repeatDays)
        if days.count == 7 { return String(localized: "Every day") }
        if days == [1, 2, 3, 4, 5] { return String(localized: "Weekdays") }
        if days == [6, 7] { return String(localized: "Weekends") }
        return alarm.repeatDays.sorted().map { weekdaySymbol($0, locale: locale) }.joined(separator: ", ")
    }

    /// Short name for an ISO weekday.
    static func weekdaySymbol(_ iso: Int, locale: Locale = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        let symbols = calendar.shortWeekdaySymbols // Sunday first
        return symbols[iso % 7]
    }
}
