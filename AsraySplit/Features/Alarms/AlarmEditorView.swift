import AVFoundation
import SwiftUI

/// Create or edit an alarm. Times are in the alarm's time zone (the trip's), shown as such.
@MainActor
struct AlarmEditorView: View {
    @Environment(AppModel.self) private var app
    @Environment(TripStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let trip: Trip
    let revision: Int
    @State private var draft: AlarmDraft
    @State private var repeats: Bool
    @State private var day: Date
    @State private var time: Date
    @State private var isSaving = false
    @State private var error: String?
    @State private var confirmDelete = false
    @State private var player: AVAudioPlayer?

    init(trip: Trip, draft: AlarmDraft, revision: Int) {
        self.trip = trip
        self.revision = revision
        _draft = State(initialValue: draft)
        _repeats = State(initialValue: !draft.repeatDays.isEmpty)
        let calendar = AlarmPlanner.calendar(draft.timezone)
        let parts = (draft.alarmDate ?? TripAlarmsView.defaultDate(for: trip)).split(separator: "-").compactMap { Int($0) }
        let (hour, minute) = AlarmPlanner.time(draft.alarmTime) ?? (7, 0)
        let dayDate = calendar.date(from: DateComponents(timeZone: calendar.timeZone, year: parts.first, month: parts.dropFirst().first, day: parts.last)) ?? .now
        _day = State(initialValue: dayDate)
        _time = State(initialValue: calendar.date(bySettingHour: hour, minute: minute, second: 0, of: dayDate) ?? dayDate)
    }

    private var isNew: Bool { revision == 0 }
    private var zone: TimeZone { TimeZone(identifier: draft.timezone) ?? .current }
    private var calendar: Calendar { AlarmPlanner.calendar(draft.timezone) }

    var body: some View {
        NavigationStack {
            Form {
                if let error {
                    Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                }
                Section {
                    TextField("What’s it for?", text: $draft.label, prompt: Text(draft.kind == .group ? "Airport shuttle" : "Wake up"))
                        .accessibilityIdentifier("alarmLabel")
                    DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                        .environment(\.timeZone, zone)
                        .accessibilityIdentifier("alarmTime")
                } footer: {
                    if zone.identifier != TimeZone.current.identifier {
                        Text("Times are in the trip’s time zone (\(zone.localizedName(for: .generic, locale: .current) ?? zone.identifier)).")
                    }
                }

                Section("When") {
                    Picker("Repeat", selection: $repeats) {
                        Text("Once").tag(false)
                        Text("Repeats").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("alarmRepeatMode")
                    if repeats {
                        WeekdayPicker(selection: $draft.repeatDays)
                    } else {
                        DatePicker("Date", selection: $day, displayedComponents: .date)
                            .environment(\.timeZone, zone)
                    }
                }

                if draft.kind == .group {
                    Section {
                        Toggle("Everyone", isOn: $draft.targetAll)
                            .accessibilityIdentifier("alarmEveryone")
                        if !draft.targetAll {
                            ForEach(trip.activeMembers, id: \.userId) { member in
                                let name = trip.participant(forUser: member.userId)?.displayName ?? String(localized: "Someone")
                                let selected = draft.targetUserIds.contains(member.userId)
                                Button {
                                    if selected { draft.targetUserIds.removeAll { $0 == member.userId } } else { draft.targetUserIds.append(member.userId) }
                                } label: {
                                    HStack {
                                        Avatar(name: name, size: 28)
                                        Text(member.userId != store.currentUserID || name.localizedCaseInsensitiveCompare(String(localized: "You")) == .orderedSame ? name : String(localized: "\(name) (you)"))
                                            .foregroundStyle(Color.primary)
                                        Spacer()
                                        if selected { Image(systemName: "checkmark").foregroundStyle(Color.brand) }
                                    }
                                }
                                .accessibilityAddTraits(selected ? .isSelected : [])
                                .accessibilityIdentifier("alarmTarget-\(name)")
                            }
                        }
                    } header: {
                        Text("Who’s it for")
                    } footer: {
                        Text("They’ll get a notification now, and the alarm rings on their phones. They can mute it for themselves.")
                    }
                }

                Section("Sound") {
                    Picker("Sound", selection: $draft.sound) {
                        ForEach(AlarmSound.allCases) { Text($0.title).tag($0) }
                    }
                    Button { preview() } label: { Label("Play", systemImage: "play.circle") }
                }

                Section {
                    TextField("Note (optional)", text: $draft.note, axis: .vertical)
                        .lineLimit(1...4)
                    if !isNew {
                        Toggle("On", isOn: $draft.enabled)
                    }
                }

                if !isNew {
                    Section {
                        Button("Delete alarm", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .navigationTitle(isNew ? (draft.kind == .group ? "Group alarm" : "New alarm") : "Edit alarm")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(isSaving || draft.label.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("saveAlarm")
                }
            }
            .confirmationDialog("Delete this alarm?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { Task { await delete() } }
            }
            .onDisappear { player?.stop() }
            .interactiveDismissDisabled(isSaving)
        }
    }

    private func sync() {
        let t = calendar.dateComponents([.hour, .minute], from: time)
        draft.alarmTime = String(format: "%02d:%02d", t.hour ?? 7, t.minute ?? 0)
        if repeats {
            draft.alarmDate = nil
        } else {
            draft.repeatDays = []
            let d = calendar.dateComponents([.year, .month, .day], from: day)
            draft.alarmDate = String(format: "%04d-%02d-%02d", d.year ?? 2026, d.month ?? 1, d.day ?? 1)
        }
    }

    private func save() async {
        sync()
        if let problem = draft.problem { error = problem; return }
        isSaving = true
        defer { isSaving = false }
        do {
            let saved = try await app.alarms.save(draft, expectedRevision: revision)
            if saved == nil { app.show(Toast(message: String(localized: "Saved on this iPhone. It’ll sync when you’re online."), style: .info)) }
            dismiss()
        } catch {
            self.error = error.asAppError.message
        }
    }

    private func delete() async {
        guard let alarm = app.alarms.alarms(for: trip.id).first(where: { $0.id == draft.id }) else { dismiss(); return }
        do {
            try await app.alarms.delete(alarm)
            dismiss()
        } catch {
            self.error = error.asAppError.message
        }
    }

    private func preview() {
        guard let url = Bundle.main.url(forResource: "alarm-\(draft.sound.rawValue)", withExtension: "caf") else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.duckOthers])
        player = try? AVAudioPlayer(contentsOf: url)
        player?.currentTime = 0
        player?.play()
        // A short taste, not the whole 30 seconds.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [player] in player?.stop() }
    }
}

/// Seven toggleable day buttons, Monday first (ISO weekdays).
struct WeekdayPicker: View {
    @Binding var selection: [Int]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(1...7, id: \.self) { day in
                let on = selection.contains(day)
                Button {
                    if on { selection.removeAll { $0 == day } } else { selection.append(day); selection.sort() }
                } label: {
                    Text(AlarmPlanner.weekdaySymbol(day).prefix(2))
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(on ? Color.brand : Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(on ? Color.black : Color.primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(Calendar.current.weekdaySymbols[day % 7]))
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("weekday-\(day)")
            }
        }
    }
}
