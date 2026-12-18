import Foundation
import UserNotifications

/// Local notifications from a trip's plan: "Today in Lisbon" each morning and "Up next" 30 minutes before each
/// timed stop, in the trip's time zone. Only the next two days are scheduled (iOS keeps 64 pending requests,
/// shared with alarms and daily reminders), and they're rebuilt whenever the plan loads or changes.
struct PlanReminder: Equatable, Sendable {
    var id: String
    var fireDate: Date
    var title: String
    var body: String
}

enum PlanReminders {
    static let prefix = "plan-"
    static let leadMinutes = 30
    static let morningHour = 8
    static let horizon: TimeInterval = 48 * 3600
    static let perTripLimit = 12
    /// Remembered per phone; on by default.
    static let enabledKey = "plan.reminders"

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    static func make(tripID: TripID, tripName: String, timezone: String, days: [ItineraryDay], now: Date = .now) -> [PlanReminder] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timezone) ?? .current
        let end = now.addingTimeInterval(horizon)
        var out: [PlanReminder] = []
        func at(_ date: String, minutes: Int) -> Date? {
            let parts = date.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3 else { return nil }
            return calendar.date(from: DateComponents(timeZone: calendar.timeZone, year: parts[0], month: parts[1], day: parts[2],
                                                      hour: minutes / 60, minute: minutes % 60))
        }
        for day in days {
            guard let date = day.date, !day.items.isEmpty else { continue }
            let timed = day.items.compactMap { item in item.time.flatMap(ItineraryClock.minutes).map { (item, $0) } }
            // Morning summary at 8, or an hour before an earlier first stop.
            let first = timed.map(\.1).min()
            let morning = min(morningHour * 60, max(0, (first ?? morningHour * 60) - 60))
            if let fire = at(date, minutes: morning), fire > now, fire <= end {
                let lead = timed.min { $0.1 < $1.1 } ?? (day.items[0], -1)
                let firstLine = [lead.0.time, lead.0.title, lead.0.place.map { "· \($0)" }].compactMap { $0 }.joined(separator: " ")
                let count = day.items.count
                out.append(PlanReminder(
                    id: "\(prefix)\(tripID.sortKey)-day-\(date)",
                    fireDate: fire,
                    title: day.title.map { String(localized: "Today in \(tripName): \($0)") } ?? String(localized: "Today in \(tripName)"),
                    body: count == 1 ? String(localized: "\(firstLine)") : String(localized: "First up: \(firstLine) · \(count) plans today")))
            }
            for (item, minutes) in timed {
                guard let start = at(date, minutes: minutes) else { continue }
                let fire = start.addingTimeInterval(TimeInterval(-leadMinutes * 60))
                guard fire > now, fire <= end else { continue }
                out.append(PlanReminder(
                    id: "\(prefix)\(tripID.sortKey)-item-\(item.id.uuidString.lowercased())",
                    fireDate: fire,
                    title: String(localized: "Up next · \(item.time ?? "")"),
                    body: [item.title, item.place].compactMap { $0 }.joined(separator: " · ")))
            }
        }
        return Array(out.sorted { $0.fireDate < $1.fireDate }.prefix(perTripLimit))
    }
}

extension NotificationCoordinator {
    /// Replaces one trip's plan reminders. Pass an empty list (or turn the setting off) to just clear them.
    func schedulePlanReminders(_ reminders: [PlanReminder], tripID: TripID) async {
        let tripPrefix = "\(PlanReminders.prefix)\(tripID.sortKey)-"
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(tripPrefix) }
        center.removePendingNotificationRequests(withIdentifiers: pending)
        guard PlanReminders.isEnabled else { return }
        for reminder in reminders {
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.body = reminder.body
            content.sound = .default
            content.threadIdentifier = tripID.uuidString
            content.userInfo = ["trip_id": tripID.uuidString, "kind": "plan_reminder"]
            let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: reminder.fireDate)
            try? await center.add(UNNotificationRequest(identifier: reminder.id, content: content,
                                                         trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)))
        }
    }
}

extension AppModel {
    /// Rebuilds the plan reminders for one trip from its latest plan (fetched when not given).
    func refreshPlanReminders(tripID: TripID, itinerary: TripItinerary? = nil) async {
        guard let trip = env.store.trip(tripID), !trip.isArchived else {
            await env.notifications.schedulePlanReminders([], tripID: tripID)
            return
        }
        let plan: TripItinerary? = if let itinerary { itinerary } else { try? await env.backend.itinerary.fetchItinerary(tripID: tripID) }
        guard let plan else { return }
        env.store.widgets?.didLoad(plan, store: env.store)
        let reminders = PlanReminders.make(tripID: trip.id, tripName: trip.name, timezone: trip.timezone, days: plan.days)
        await env.notifications.schedulePlanReminders(reminders, tripID: tripID)
    }

    /// Trips happening now or starting within two days.
    func refreshAllPlanReminders(now: Date = .now) async {
        for trip in env.store.activeTrips where !trip.isArchived {
            guard let start = trip.startDate else { continue }
            let end = trip.endDate ?? start
            guard start.timeIntervalSince(now) < PlanReminders.horizon, end.addingTimeInterval(86_400) > now else { continue }
            await refreshPlanReminders(tripID: trip.id)
        }
    }
}
