import SwiftUI
import PhotosUI

/// Create or edit a trip. Creation requires a connection (the server assigns membership).
@MainActor
struct TripEditorView: View {
    @Environment(AppModel.self) private var app
    @Environment(TripStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let existing: Trip?

    @State private var draft = TripDraft()
    @State private var hasDates = true
    @State private var budget: Int64?
    @State private var guestName = ""
    @State private var saving = false
    @State private var error: AppError?
    @State private var customEmoji = ""
    @State private var photoItem: PhotosPickerItem?
    @State private var iconChange: IconChange = .unchanged
    @State private var preparingPhoto = false

    private enum IconChange: Equatable { case unchanged, photo(Data), remove }

    /// Only the trip's owner/admins may change its icon; anyone creating a trip owns it.
    private var canEditIcon: Bool { existing.map { $0.canManage(.admin) } ?? true }
    private var pendingPhoto: UIImage? { if case .photo(let data) = iconChange { UIImage(data: data) } else { nil } }
    private var showsExistingPhoto: Bool { iconChange == .unchanged && existing?.iconPath != nil }
    private let colors = ["23C58A", "786EF2", "F5A34A", "EF6A6A", "3BA7F0", "C46FE0"]

    var body: some View {
        NavigationStack {
            Form {
                if let error { Section { ErrorBanner(error: error) }.listRowBackground(Color.clear) }
                Section("Trip") {
                    TextField("Trip name", text: $draft.name).accessibilityIdentifier("tripName")
                }
                Section {
                    HStack(spacing: 14) {
                        iconPreview
                        if canEditIcon {
                            VStack(alignment: .leading, spacing: 8) {
                                TextField("Any emoji", text: $customEmoji)
                                    .accessibilityIdentifier("tripEmojiField")
                                    .onChange(of: customEmoji) { _, value in chooseTypedEmoji(value) }
                                HStack {
                                    PhotosPicker(selection: $photoItem, matching: .images, photoLibrary: .shared()) {
                                        Label(hasPhoto ? "Change photo" : "Use a photo", systemImage: "photo")
                                    }
                                    .accessibilityIdentifier("tripIconPhoto")
                                    if hasPhoto {
                                        Spacer()
                                        Button("Remove", role: .destructive) { iconChange = existing?.iconPath == nil ? .unchanged : .remove }
                                            .accessibilityIdentifier("tripIconRemovePhoto")
                                    }
                                }
                                .buttonStyle(.borderless)
                                if preparingPhoto { ProgressView().controlSize(.small) }
                            }
                        }
                    }
                    if canEditIcon {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(TripIcon.quickPicks, id: \.self) { value in
                                    Button(value) { chooseEmoji(value) }
                                        .font(.title2).padding(8)
                                        .background(draft.emoji == value && !hasPhoto ? Color.brand.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 12))
                                        .accessibilityLabel(Text("Icon \(value)"))
                                        .accessibilityAddTraits(draft.emoji == value ? .isSelected : [])
                                }
                            }
                        }
                    }
                } header: { Text("Icon") } footer: {
                    if !canEditIcon { Text("Only the trip’s organizers can change its icon.") }
                }
                Section("Color") {
                    HStack {
                        ForEach(colors, id: \.self) { hex in
                            Button { draft.colorHex = hex } label: {
                                Circle().fill(Color(hex: hex)).frame(width: 30, height: 30)
                                    .overlay(Circle().stroke(Color.primary, lineWidth: draft.colorHex == hex ? 3 : 0))
                            }
                            .buttonStyle(.plain)
                            .frame(minWidth: 44, minHeight: 44)
                            .accessibilityLabel(Text("Color"))
                            .accessibilityAddTraits(draft.colorHex == hex ? .isSelected : [])
                        }
                    }
                }
                Section("Dates") {
                    Toggle("Set trip dates", isOn: $hasDates)
                    if hasDates {
                        DatePicker("Starts", selection: Binding(get: { draft.startDate ?? .now }, set: { draft.startDate = $0 }), displayedComponents: .date)
                        DatePicker("Ends", selection: Binding(get: { draft.endDate ?? .now }, set: { draft.endDate = $0 }), in: (draft.startDate ?? .distantPast)..., displayedComponents: .date)
                    }
                    Picker("Time zone", selection: $draft.timezone) {
                        ForEach(Self.timezones(including: draft.timezone), id: \.self) { Text($0.replacingOccurrences(of: "_", with: " ")).tag($0) }
                    }
                }
                Section {
                    CurrencyPicker(selection: $draft.baseCurrency, title: "Trip currency")
                        .disabled(existing != nil && !(existing?.canManage(.admin) ?? false))
                    MoneyField(title: "Budget (optional)", minorUnits: $budget, currency: draft.baseCurrency)
                } header: { Text("Money") } footer: {
                    Text("Balances are shown in the trip currency. Expenses in other currencies are converted with the rate saved on each expense.")
                }
                if existing == nil {
                    Section {
                        ForEach(draft.guestNames, id: \.self) { Text($0) }
                            .onDelete { draft.guestNames.remove(atOffsets: $0) }
                        HStack {
                            TextField("Add a traveler’s name", text: $guestName).onSubmit(addGuest)
                            Button("Add", action: addGuest).disabled(guestName.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    } header: { Text("Travelers") } footer: {
                        Text("Add people now even if they never install the app. Anyone you invite later can claim their name.")
                    }
                }
            }
            .screenBackground()
            .navigationTitle(existing == nil ? "New trip" : "Edit trip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(existing == nil ? "Create" : "Save") { Task { await save() } }
                        .disabled(!draft.isValid || saving || preparingPhoto)
                        .accessibilityIdentifier("saveTrip")
                }
            }
            .interactiveDismissDisabled(saving)
            .onAppear(perform: load)
            .onChange(of: photoItem) { _, item in Task { await loadPhoto(item) } }
        }
    }

    private func load() {
        guard let existing, draft.name.isEmpty else { return }
        draft = TripDraft(trip: existing)
        hasDates = existing.startDate != nil
        budget = existing.budgetMinor
    }

    private var hasPhoto: Bool { pendingPhoto != nil || showsExistingPhoto }

    @ViewBuilder private var iconPreview: some View {
        if let pendingPhoto {
            Image(uiImage: pendingPhoto).resizable().scaledToFill()
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                .accessibilityHidden(true)
        } else {
            TripIconView(emoji: draft.emoji, iconPath: showsExistingPhoto ? existing?.iconPath : nil, colorHex: draft.colorHex, size: 64)
        }
    }

    /// Picking an emoji means "use this emoji", so any photo is dropped.
    private func chooseEmoji(_ value: String) {
        draft.emoji = value
        iconChange = existing?.iconPath == nil ? .unchanged : .remove
    }

    private func chooseTypedEmoji(_ value: String) {
        let normalized = TripIcon.normalizedEmojiInput(value)
        guard TripIcon.isSingleEmoji(normalized) else {
            if !value.isEmpty { customEmoji = "" }
            return
        }
        if normalized != value { customEmoji = normalized }
        chooseEmoji(normalized)
    }

    private func loadPhoto(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        preparingPhoto = true
        defer { preparingPhoto = false; photoItem = nil }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else { return }
            guard let jpeg = await Task.detached(priority: .userInitiated, operation: { TripIcon.preparePhoto(data) }).value else {
                error = .validation(code: "invalid_icon", message: String(localized: "That photo couldn’t be used. Try another one."))
                return
            }
            iconChange = .photo(jpeg)
        } catch {
            self.error = error.asAppError
        }
    }

    private func addGuest() {
        let name = guestName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !draft.guestNames.contains(name) else { return }
        draft.guestNames.append(name)
        guestName = ""
    }

    private func save() async {
        addGuest()
        saving = true
        defer { saving = false }
        var final = draft
        final.budgetMinor = budget
        if !hasDates { final.startDate = nil; final.endDate = nil }
        do {
            if let existing {
                if final != TripDraft(trip: existing) {
                    try await store.updateTrip(final, expectedRevision: existing.revision)
                }
                try await saveIcon(existing.id)
            } else {
                let trip = try await store.createTrip(final)
                do { try await saveIcon(trip.id) } catch {
                    // The trip exists; a failed photo upload shouldn't lose it. Fall back to the emoji.
                    app.show(Toast(message: String(localized: "The photo couldn’t be uploaded. You can add it later."), style: .warning))
                }
                app.path = [.trip(trip.id)]
                app.show(Toast(message: String(localized: "\(trip.name) created"), style: .success))
                if app.env.notifications.authorization == .notDetermined { await app.env.notifications.requestPermission() }
            }
            dismiss()
        } catch {
            self.error = error.asAppError
        }
    }

    private func saveIcon(_ tripID: TripID) async throws {
        switch iconChange {
        case .unchanged: return
        case .photo(let jpeg): try await store.setTripIcon(tripID, jpeg: jpeg)
        case .remove: try await store.setTripIcon(tripID, jpeg: nil)
        }
        iconChange = .unchanged
    }

    static func timezones(including current: String) -> [String] {
        Array(Set(TimeZone.knownTimeZoneIdentifiers + [current])).sorted()
    }
}
