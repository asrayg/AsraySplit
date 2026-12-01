import SwiftUI

/// Crew build settings: your display name and sync status. Nothing else to configure.
@MainActor
struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(TripStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Display name", text: $name).onSubmit(saveProfile)
                } header: { Text("You") }

                Section {
                    NavigationLink { SyncIssuesView() } label: {
                        LabeledContent("Sync") {
                            if !store.isOnline { Text("Offline") }
                            else if !store.problemOperations.isEmpty { Text("\(store.problemOperations.count) issue(s)").foregroundStyle(Color.warning) }
                            else if !store.operations.isEmpty { Text("\(store.operations.count) pending") }
                            else { Text("Up to date") }
                        }
                    }
                    LabeledContent("Photos waiting for Wi-Fi", value: "\(app.env.photos.pendingUpload.count)")
                    LabeledContent("Messages waiting to send", value: "\(app.env.chat.unsent.count)")
                }

                Section {
                    Toggle("Filter previews", isOn: Binding(get: { app.env.photos.filterPreviewsEnabled },
                                                            set: { app.env.photos.setFilterPreviews($0) }))
                        .disabled(!app.env.photos.filtersAvailable)
                } header: { Text("Photos") } footer: {
                    Text("Keeps a small filtered preview of each photo on this phone. Apple's on-device models pick the look (Beach Sunset, Rainforest, Nightlife or Snow Day) for each photo. Turn off to save space and battery.")
                }

                Section {
                    Text("AsraySplit \(Bundle.main.appVersion ?? "")").font(.footnote).foregroundStyle(.secondary)
                    if app.eggs.foundCount > 0 { Text("🥚 \(app.eggs.foundCount)/\(Egg.allCases.count)").font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .screenBackground()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { saveProfile(); dismiss() } } }
            .onAppear { name = app.profile?.displayName ?? "" }
        }
    }

    private func saveProfile() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != app.profile?.displayName else { return }
        Task { await app.completeProfile(name: trimmed, emoji: app.profile?.avatarEmoji, currency: .usd) }
    }
}
