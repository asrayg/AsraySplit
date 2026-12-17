import SwiftUI

/// A trip's alarms: mine and the group's. Leaders set group alarms for everyone or chosen people and see who's up.
@MainActor
struct TripAlarmsView: View {
    @Environment(AppModel.self) private var app
    @Environment(TripStore.self) private var store
    let tripID: TripID
    @State private var editing: EditorTarget?
    @State private var pendingDelete: TripAlarm?

    struct EditorTarget: Identifiable {
        var draft: AlarmDraft
        var revision: Int
        var id: UUID { draft.id }
    }

    private var center: AlarmCenter { app.alarms }
    private var me: UserID? { store.currentUserID }

    var body: some View {
        Group {
            if let trip = store.trip(tripID) {
                content(trip)
            } else {
                ContentUnavailableView("Trip unavailable", systemImage: "suitcase")
            }
        }
        .navigationTitle("Alarms")
        .task { await center.refresh(tripID: tripID) }
        .task { await center.watch(tripID: tripID) }
        .refreshable { await center.refresh(tripID: tripID) }
    }

    private func mine(_ trip: Trip) -> [TripAlarm] {
        center.alarms(for: tripID).filter { AlarmRules.targets($0, user: me) }.sorted(by: Self.order)
    }

    /// Group alarms a leader set for other people.
    private func others(_ trip: Trip) -> [TripAlarm] {
        center.alarms(for: tripID).filter { $0.kind == .group && !AlarmRules.targets($0, user: me) }.sorted(by: Self.order)
    }

    private static func order(_ a: TripAlarm, _ b: TripAlarm) -> Bool {
        ((a.alarmDate ?? "9999"), a.alarmTime) < ((b.alarmDate ?? "9999"), b.alarmTime)
    }

    @ViewBuilder private func content(_ trip: Trip) -> some View {
        let forMe = mine(trip)
        let forOthers = others(trip)
        let leader = AlarmRules.canCreateGroupAlarms(in: trip)
        Group {
            if forMe.isEmpty && forOthers.isEmpty {
                ContentUnavailableView {
                    Label("No alarms", systemImage: "alarm")
                } description: {
                    Text(leader ? "Set a wake-up for yourself, or for the group." : "Set a wake-up for yourself. Trip leaders can also set alarms for you.")
                } actions: {
                    if !trip.isArchived {
                        Button("Add an alarm") { startNew(.personal, trip) }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("addPersonalAlarm")
                        if leader {
                            Button("Alarm for the group") { startNew(.group, trip) }
                                .accessibilityIdentifier("addGroupAlarm")
                        }
                    }
                }
            } else {
                List {
                    if let problem = center.problems[tripID] {
                        Label(problem, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
                    }
                    loudnessNotice
                    if !forMe.isEmpty {
                        Section("For you") {
                            ForEach(forMe) { alarm in row(alarm, trip: trip, forMe: true) }
                        }
                    }
                    if !forOthers.isEmpty {
                        Section("For others") {
                            ForEach(forOthers) { alarm in row(alarm, trip: trip, forMe: false) }
                        }
                    }
                }
                .screenBackground()
            }
        }
        .toolbar {
            if !trip.isArchived {
                if leader {
                    Menu {
                        Button { startNew(.personal, trip) } label: { Label("Alarm for me", systemImage: "person") }
                        Button { startNew(.group, trip) } label: { Label("Alarm for the group", systemImage: "person.3") }
                    } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add alarm")
                    .accessibilityIdentifier("addAlarmMenu")
                } else {
                    Button { startNew(.personal, trip) } label: { Image(systemName: "plus") }
                        .accessibilityLabel("Add alarm")
                        .accessibilityIdentifier("addAlarmButton")
                }
            }
        }
        .sheet(item: $editing) { target in
            AlarmEditorView(trip: trip, draft: target.draft, revision: target.revision)
        }
        .confirmationDialog("Delete this alarm?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { alarm in
            Button("Delete", role: .destructive) {
                Task {
                    do { try await center.delete(alarm) } catch { app.report(error) }
                }
            }
        } message: { alarm in
            Text(alarm.kind == .group ? "It stops ringing for everyone it was set for." : "It stops ringing on your phone.")
        }
    }

    @ViewBuilder private var loudnessNotice: some View {
        switch center.loudness {
        case .notification:
            Section {
                Label("Alarms ring as loud notifications on this iOS version. Silent mode and Focus can quiet them, so keep your ringer on.",
                      systemImage: "speaker.wave.2")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        case .systemAlarm(let authorized) where authorized != true:
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Allow alarms so they ring even in silent mode.", systemImage: "alarm.waves.left.and.right")
                        .font(.subheadline)
                    Button(authorized == false ? "Open Settings" : "Allow alarms") {
                        if authorized == false, let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        } else {
                            Task { _ = await center.scheduler.requestAuthorization(); await center.reschedule() }
                        }
                    }
                    .accessibilityIdentifier("allowAlarms")
                }
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder private func row(_ alarm: TripAlarm, trip: Trip, forMe: Bool) -> some View {
        let canEdit = AlarmRules.canEdit(alarm, in: trip, me: me)
        let muted = alarm.ack(for: me)?.muted == true
        let ringing = forMe ? center.unacknowledgedRing(alarm, user: me) : nil
        Button {
            if canEdit { editing = EditorTarget(draft: AlarmDraft(alarm), revision: alarm.revision) }
        } label: {
            AlarmRow(alarm: alarm, trip: trip, me: me, muted: muted, showAcks: !forMe || (alarm.kind == .group && canEdit))
        }
        .buttonStyle(.plain)
        .accessibilityHint(canEdit ? Text("Edit") : Text(""))
        .overlay(alignment: .bottomTrailing) {
            if let ringing {
                Button("I’m up") { Task { await center.acknowledge(alarmID: alarm.id, tripID: alarm.tripId, occurrence: ringing) } }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .accessibilityIdentifier("imUp")
            }
        }
        .swipeActions(edge: .trailing) {
            if canEdit {
                Button(role: .destructive) { pendingDelete = alarm } label: { Label("Delete", systemImage: "trash") }
            }
            if forMe, alarm.kind == .group, !trip.isArchived {
                Button { Task { await mute(alarm, !muted) } } label: {
                    Label(muted ? "Unmute" : "Mute for me", systemImage: muted ? "bell" : "bell.slash")
                }
                .tint(.gray)
            }
        }
        .contextMenu {
            if forMe, alarm.kind == .group {
                Button { Task { await mute(alarm, !muted) } } label: {
                    Label(muted ? "Unmute on my phone" : "Mute on my phone", systemImage: muted ? "bell" : "bell.slash")
                }
            }
            if canEdit {
                Button(role: .destructive) { pendingDelete = alarm } label: { Label("Delete", systemImage: "trash") }
            }
        }
    }

    private func mute(_ alarm: TripAlarm, _ muted: Bool) async {
        do { try await center.setMuted(alarm, muted: muted) } catch { app.report(error) }
    }

    private func startNew(_ kind: TripAlarm.Kind, _ trip: Trip) {
        var draft = AlarmDraft(tripID: trip.id, kind: kind, timezone: trip.timezone, date: Self.defaultDate(for: trip))
        draft.targetAll = true
        editing = EditorTarget(draft: draft, revision: 0)
        Task { _ = await center.scheduler.requestAuthorization() }
    }

    /// Tomorrow in the trip's time zone (or the trip's first day if it hasn't started).
    static func defaultDate(for trip: Trip, now: Date = .now) -> String {
        let calendar = AlarmPlanner.calendar(trip.timezone)
        var day = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        if let start = trip.startDate {
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(identifier: "UTC")!
            let parts = utc.dateComponents([.year, .month, .day], from: start)
            if let first = calendar.date(from: DateComponents(timeZone: calendar.timeZone, year: parts.year, month: parts.month, day: parts.day)),
               first > day { day = first }
        }
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", parts.year ?? 2026, parts.month ?? 1, parts.day ?? 1)
    }
}

/// One alarm: big time, name, when, who it's for, and (for leaders) who's up.
struct AlarmRow: View {
    let alarm: TripAlarm
    let trip: Trip
    let me: UserID?
    let muted: Bool
    let showAcks: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(AlarmPlanner.timeText(alarm))
                    .font(.system(.title, design: .rounded).weight(.semibold).monospacedDigit())
                    .foregroundStyle(alarm.enabled && !muted ? Color.primary : Color.secondary)
                Spacer()
                if muted { Image(systemName: "bell.slash").foregroundStyle(.secondary).accessibilityLabel("Muted") }
                if !alarm.enabled { Text("Off").font(.caption).foregroundStyle(.secondary) }
            }
            Text(alarm.label).font(.headline)
            Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            if let note = alarm.note { Text(note).font(.footnote).foregroundStyle(.secondary) }
            if showAcks, alarm.kind == .group { acks }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        var parts = [AlarmPlanner.scheduleText(alarm)]
        if alarm.timezone != TimeZone.current.identifier {
            parts.append(TimeZone(identifier: alarm.timezone)?.localizedName(for: .shortGeneric, locale: .current) ?? alarm.timezone)
        }
        switch alarm.kind {
        case .personal:
            parts.append(String(localized: "Just you"))
        case .group:
            let setter = trip.participant(forUser: alarm.createdBy)?.displayName
            if alarm.targetAll { parts.append(String(localized: "Everyone")) }
            else { parts.append(String(localized: "For \(names)")) }
            if alarm.createdBy != me, let setter { parts.append(String(localized: "Set by \(setter)")) }
        }
        return parts.joined(separator: " · ")
    }

    private var names: String {
        AlarmRules.targetMembers(alarm, in: trip).map { trip.participant(forUser: $0.userId)?.displayName ?? String(localized: "Someone") }
            .formatted(.list(type: .and))
    }

    @ViewBuilder private var acks: some View {
        let members = AlarmRules.targetMembers(alarm, in: trip)
        if !members.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { ForEach(members, id: \.userId) { chip($0) } }
                VStack(alignment: .leading, spacing: 4) { ForEach(members, id: \.userId) { chip($0) } }
            }
            .padding(.top, 2)
        }
    }

    private func chip(_ member: TripMember) -> some View {
        let ack = alarm.ack(for: member.userId)
        let name = trip.participant(forUser: member.userId)?.displayName ?? String(localized: "Someone")
        let state: (String, String, Color) = ack?.muted == true ? ("bell.slash", String(localized: "muted"), .secondary)
            : ack?.acknowledgedAt != nil ? ("checkmark.circle.fill", String(localized: "up"), .green)
            : ("moon.zzz", String(localized: "not yet"), .secondary)
        return Label {
            Text(name).font(.caption)
        } icon: {
            Image(systemName: state.0).foregroundStyle(state.2)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(.quaternary.opacity(0.5), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(name): \(state.1)"))
    }
}
