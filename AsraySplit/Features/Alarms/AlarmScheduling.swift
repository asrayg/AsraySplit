import CryptoKit
import Foundation
import UserNotifications
#if canImport(AlarmKit)
import AlarmKit
import SwiftUI
#endif

/// How loud alarms can be on this phone.
enum AlarmLoudness: Equatable, Sendable {
    /// iOS 26+: real system alarms that ring through silent mode and Focus.
    case systemAlarm(authorized: Bool?)
    /// iOS 17–25: time-sensitive notifications with an alarm sound, repeated until acknowledged. Silent mode mutes them.
    case notification
}

/// Puts rings on the phone. Implementations diff against what they scheduled before, so calling `replace`
/// often (on launch, foreground, pushes, realtime) is cheap and never double-schedules.
@MainActor
protocol AlarmScheduling: AnyObject {
    var loudness: AlarmLoudness { get }
    /// How many upcoming rings this scheduler keeps on the phone at once.
    var ringLimit: Int { get }
    func requestAuthorization() async -> Bool
    func replace(with rings: [AlarmPlanner.Ring]) async
    func cancelAll() async
    /// Stops the "Still asleep?" follow-ups of one ring (after "I'm up").
    func stopFollowUps(alarmID: UUID, occurrence: Date) async
    func snooze(_ ring: AlarmPlanner.Ring, minutes: Int) async
}

enum AlarmSchedulerFactory {
    @MainActor static func make() -> any AlarmScheduling {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) { return SystemAlarmScheduler() }
        #endif
        return NotificationAlarmScheduler()
    }
}

extension AlarmPlanner.Ring {
    /// Stable per ring, so rescheduling the same ring keeps its identifier.
    var stableID: UUID {
        let digest = SHA256.hash(data: Data("\(alarmID.uuidString)|\(Int(fireDate.timeIntervalSince1970))".utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // version 5-style
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

// MARK: Notifications (iOS 17–25, and the fallback when alarms aren't allowed)

@MainActor
final class NotificationAlarmScheduler: AlarmScheduling {
    static let prefix = "trip-alarm."
    static let category = "TRIP_ALARM"
    static let imUpAction = "TRIP_ALARM_UP"
    static let snoozeAction = "TRIP_ALARM_SNOOZE"
    /// Follow-ups a minute apart until "I'm up". iOS keeps 64 pending notifications in total and the app's
    /// daily reminders use up to 40, so alarms get 5 rings × 4 notifications.
    static let followUps = [60.0, 120.0, 180.0]

    private let center = UNUserNotificationCenter.current()
    var loudness: AlarmLoudness { .notification }
    var ringLimit: Int { 5 }

    init() { Self.registerCategory() }

    static func registerCategory() {
        let up = UNNotificationAction(identifier: imUpAction, title: String(localized: "I’m up"), options: [])
        let snooze = UNNotificationAction(identifier: snoozeAction, title: String(localized: "Snooze 5 min"), options: [])
        let alarmCategory = UNNotificationCategory(identifier: category, actions: [up, snooze], intentIdentifiers: [], options: [])
        UNUserNotificationCenter.current().getNotificationCategories { existing in
            var all = existing.filter { $0.identifier != alarmCategory.identifier }
            all.insert(alarmCategory)
            UNUserNotificationCenter.current().setNotificationCategories(all)
        }
    }

    func requestAuthorization() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    static func identifiers(for ring: AlarmPlanner.Ring) -> [String] {
        let base = "\(prefix)\(ring.alarmID.uuidString).\(Int(ring.fireDate.timeIntervalSince1970))"
        return [base + ".0"] + followUps.indices.map { "\(base).\($0 + 1)" }
    }

    static func requests(for ring: AlarmPlanner.Ring) -> [UNNotificationRequest] {
        let ids = identifiers(for: ring)
        return ([0.0] + followUps).enumerated().map { index, delay in
            let content = UNMutableNotificationContent()
            content.title = index == 0 ? "⏰ " + ring.label : String(localized: "⏰ Still asleep? \(ring.label)")
            content.body = ring.note ?? String(localized: "Tap “I’m up” to stop the reminders.")
            content.sound = UNNotificationSound(named: UNNotificationSoundName(ring.sound.fileName))
            content.interruptionLevel = .timeSensitive
            content.relevanceScore = 1
            content.categoryIdentifier = category
            content.threadIdentifier = "alarm-\(ring.alarmID.uuidString)"
            content.userInfo = ["kind": "trip_alarm", "alarm_id": ring.alarmID.uuidString, "trip_id": ring.tripID.uuidString,
                                "occurrence": ring.fireDate.timeIntervalSince1970, "label": ring.label, "sound": ring.sound.rawValue]
            let fire = ring.fireDate.addingTimeInterval(delay)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fire)
            components.timeZone = calendar.timeZone
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            return UNNotificationRequest(identifier: ids[index], content: content, trigger: trigger)
        }
    }

    func replace(with rings: [AlarmPlanner.Ring]) async {
        let wanted = rings.prefix(ringLimit).flatMap(Self.requests(for:))
        let wantedIDs = Set(wanted.map(\.identifier))
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(Self.prefix) }
        let stale = pending.filter { !wantedIDs.contains($0) && !$0.hasSuffix(".snooze") }
        center.removePendingNotificationRequests(withIdentifiers: stale)
        let have = Set(pending)
        for request in wanted where !have.contains(request.identifier) {
            try? await center.add(request)
        }
    }

    func cancelAll() async {
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(Self.prefix) }
        center.removePendingNotificationRequests(withIdentifiers: pending)
        let delivered = await center.deliveredNotifications().map(\.request.identifier).filter { $0.hasPrefix(Self.prefix) }
        center.removeDeliveredNotifications(withIdentifiers: delivered)
    }

    func stopFollowUps(alarmID: UUID, occurrence: Date) async {
        let base = "\(Self.prefix)\(alarmID.uuidString).\(Int(occurrence.timeIntervalSince1970))"
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(base) }
        center.removePendingNotificationRequests(withIdentifiers: pending)
        let delivered = await center.deliveredNotifications().map(\.request.identifier).filter { $0.hasPrefix(base) }
        center.removeDeliveredNotifications(withIdentifiers: delivered)
    }

    func snooze(_ ring: AlarmPlanner.Ring, minutes: Int) async {
        await stopFollowUps(alarmID: ring.alarmID, occurrence: ring.fireDate)
        guard let request = Self.requests(for: ring).first else { return }
        let content = (request.content.mutableCopy() as? UNMutableNotificationContent) ?? UNMutableNotificationContent()
        content.title = String(localized: "⏰ Snoozed: \(ring.label)")
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(minutes * 60), repeats: false)
        let id = "\(Self.prefix)\(ring.alarmID.uuidString).\(Int(ring.fireDate.timeIntervalSince1970)).snooze"
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
}

// MARK: System alarms (iOS 26+, AlarmKit)

#if canImport(AlarmKit)
@available(iOS 26.0, *)
struct TripAlarmMetadata: AlarmMetadata {
    var alarmID: UUID
    var tripID: UUID
}

/// Real alarms: they ring through silent mode and Focus, full screen, with the system's Stop button.
/// Falls back to notifications if the person doesn't allow alarms.
@available(iOS 26.0, *)
@MainActor
final class SystemAlarmScheduler: AlarmScheduling {
    private let manager = AlarmManager.shared
    private let fallback = NotificationAlarmScheduler()
    private static let scheduledKey = "alarms.system.scheduled"

    var loudness: AlarmLoudness {
        switch manager.authorizationState {
        case .authorized: .systemAlarm(authorized: true)
        case .denied: .systemAlarm(authorized: false)
        default: .systemAlarm(authorized: nil)
        }
    }

    var ringLimit: Int { isAuthorized ? 30 : fallback.ringLimit }
    private var isAuthorized: Bool { manager.authorizationState == .authorized }

    func requestAuthorization() async -> Bool {
        _ = await fallback.requestAuthorization()
        if manager.authorizationState == .notDetermined {
            _ = try? await manager.requestAuthorization()
        }
        return isAuthorized
    }

    private var scheduled: Set<UUID> {
        get { Set((UserDefaults.standard.stringArray(forKey: Self.scheduledKey) ?? []).compactMap(UUID.init(uuidString:))) }
        set { UserDefaults.standard.set(newValue.map(\.uuidString), forKey: Self.scheduledKey) }
    }

    func replace(with rings: [AlarmPlanner.Ring]) async {
        guard isAuthorized else {
            await cancelSystemAlarms()
            await fallback.replace(with: rings)
            return
        }
        await fallback.cancelAll()
        let wanted = Dictionary(rings.prefix(ringLimit).map { ($0.stableID, $0) }, uniquingKeysWith: { first, _ in first })
        var current = scheduled
        for id in current where wanted[id] == nil {
            try? manager.cancel(id: id)
            current.remove(id)
        }
        for (id, ring) in wanted where !current.contains(id) {
            let stop = AlarmButton(text: LocalizedStringResource("I’m up"), textColor: .white, systemImageName: "sun.max.fill")
            let alert = AlarmPresentation.Alert(title: LocalizedStringResource(stringLiteral: ring.label), stopButton: stop)
            let attributes = AlarmAttributes<TripAlarmMetadata>(presentation: AlarmPresentation(alert: alert),
                                                                metadata: TripAlarmMetadata(alarmID: ring.alarmID, tripID: ring.tripID),
                                                                tintColor: .orange)
            let configuration = AlarmManager.AlarmConfiguration<TripAlarmMetadata>(
                countdownDuration: nil, schedule: .fixed(ring.fireDate), attributes: attributes, stopIntent: nil, secondaryIntent: nil)
            if (try? await manager.schedule(id: id, configuration: configuration)) != nil { current.insert(id) }
        }
        scheduled = current
    }

    private func cancelSystemAlarms() async {
        for id in scheduled { try? manager.cancel(id: id) }
        scheduled = []
    }

    func cancelAll() async {
        await cancelSystemAlarms()
        await fallback.cancelAll()
    }

    func stopFollowUps(alarmID: UUID, occurrence: Date) async {
        await fallback.stopFollowUps(alarmID: alarmID, occurrence: occurrence)
    }

    func snooze(_ ring: AlarmPlanner.Ring, minutes: Int) async {
        await fallback.snooze(ring, minutes: minutes)
    }
}
#endif
