import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Import flow: pick a source, read it on device, review and edit the parsed plan, then save.
@MainActor
struct ItineraryImportView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model: ItineraryImportModel
    @State private var existing: TripItinerary
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPDFPicker = false
    @State private var confirmSave = false
    @State private var saving = false
    private let onSaved: (TripItinerary) -> Void

    init(trip: Trip, existing: TripItinerary, onSaved: @escaping (TripItinerary) -> Void) {
        _model = State(initialValue: ItineraryImportModel(trip: trip))
        _existing = State(initialValue: existing)
        self.onSaved = onSaved
    }

    var body: some View {
        NavigationStack {
            Group {
                switch model.step {
                case .choose: chooser
                case .working(let label): ProgressView(label).frame(maxWidth: .infinity, maxHeight: .infinity)
                case .review: review
                }
            }
            .navigationTitle(model.step == .review ? "Review itinerary" : "Import itinerary")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if model.step == .review {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { existing.days.isEmpty ? save(.replace) : (confirmSave = true) }
                            .disabled(model.reviewedItemCount == 0 || saving)
                            .accessibilityIdentifier("saveItinerary")
                    }
                }
            }
            .confirmationDialog("This trip already has an itinerary", isPresented: $confirmSave, titleVisibility: .visible) {
                Button("Add to current plan") { save(.append) }
                Button("Replace current plan", role: .destructive) { save(.replace) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Adding keeps the current \(existing.days.count) days and puts new items on matching dates. Replacing removes the current plan.")
            }
        }
        .fileImporter(isPresented: $showPDFPicker, allowedContentTypes: [.pdf]) { result in
            if case .success(let url) = result { Task { await model.importPDF(at: url) } }
        }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            Task {
                var datas: [Data] = []
                for item in items { if let data = try? await item.loadTransferable(type: Data.self) { datas.append(data) } }
                photoItems = []
                await model.importImages(datas)
            }
        }
        .interactiveDismissDisabled(model.step == .review)
    }

    // MARK: Choose a source

    private var chooser: some View {
        @Bindable var model = model
        return Form {
            if let error = model.error {
                Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            }
            Section {
                TextField("docs.google.com/document/d/…", text: $model.link, axis: .vertical)
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("itineraryLink")
                Button("Import from Google Docs") { Task { await model.importLink() } }
                    .disabled(model.link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } header: {
                Text("Google Docs link")
            } footer: {
                Text("The doc must be shared as “Anyone with the link can view”.")
            }
            Section("From a file") {
                PhotosPicker(selection: $photoItems, maxSelectionCount: ItineraryTextExtractor.maxImages, selectionBehavior: .ordered, matching: .images) {
                    Label("Screenshots or photos", systemImage: "photo.on.rectangle")
                }
                Button { showPDFPicker = true } label: { Label("PDF", systemImage: "doc.richtext") }
            }
            Section {
                TextField("Paste your plan", text: $model.pastedText, axis: .vertical)
                    .lineLimit(4...10)
                Button("Use pasted text") { Task { await model.importPastedText() } }
                    .disabled(model.pastedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } header: {
                Text("Text")
            }
            Section {
                Button("Start from scratch") { model.startBlank() }
            } footer: {
                Text("Everything is read on this iPhone. You’ll review the plan before it’s shared with the trip.")
            }
        }
    }

    // MARK: Review

    private var review: some View {
        @Bindable var model = model
        return ItineraryDaysEditor(days: $model.days, tripStart: model.tripStart, tripEnd: model.tripEnd) {
            if !model.warnings.isEmpty || model.usedAI {
                Section {
                    ForEach(model.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                    if model.usedAI {
                        Label("Organized with Apple Intelligence on this iPhone. Check it against the original.", systemImage: "sparkles")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        } footer: {
            if let source = model.source {
                Section {
                    if let text = source.text {
                        DisclosureGroup("Original text") { Text(text).font(.caption.monospaced()).textSelection(.enabled) }
                    }
                } footer: {
                    Text(ItinerarySourceLabel.text(kind: source.kind, ref: source.ref))
                }
            }
        }
    }

    private func save(_ mode: ItineraryImportModel.SaveMode) {
        saving = true
        Task {
            defer { saving = false }
            do {
                let saved = try await model.save(mode, existing: existing, service: app.env.backend.itinerary)
                onSaved(saved)
                app.show(Toast(message: String(localized: "Itinerary saved"), style: .success))
                dismiss()
            } catch AppError.conflict(let code, _) where code == "revision_conflict" {
                // Someone else saved meanwhile: refresh, keep the review, and let the user choose again.
                if let latest = try? await app.env.backend.itinerary.fetchItinerary(tripID: model.tripID) {
                    existing = latest
                    onSaved(latest)
                }
                app.report(AppError.conflict(code: "revision_conflict", currentRevision: existing.revision))
            } catch {
                app.report(error)
            }
        }
    }
}

/// Edits the current plan by hand (no import source).
@MainActor
struct ItineraryManualEditView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let trip: Trip
    @State var existing: TripItinerary
    let onSaved: (TripItinerary) -> Void
    @State private var days: [ItineraryDay] = []
    @State private var saving = false

    init(trip: Trip, existing: TripItinerary, onSaved: @escaping (TripItinerary) -> Void) {
        self.trip = trip
        _existing = State(initialValue: existing)
        _days = State(initialValue: existing.days)
        self.onSaved = onSaved
    }

    var body: some View {
        NavigationStack {
            ItineraryDaysEditor(days: $days, tripStart: trip.startDate, tripEnd: trip.endDate) { EmptyView() } footer: { EmptyView() }
                .navigationTitle("Edit itinerary")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { save() }.disabled(saving)
                    }
                }
        }
        .interactiveDismissDisabled()
    }

    private func save() {
        saving = true
        Task {
            defer { saving = false }
            do {
                let checked = ItineraryValidator.validate(days, tripStart: nil, tripEnd: nil)
                let saved = try await app.env.backend.itinerary.saveItinerary(ItinerarySave(tripID: trip.id, days: checked.days, source: nil), expectedRevision: existing.revision)
                onSaved(saved)
                dismiss()
            } catch AppError.conflict(let code, _) where code == "revision_conflict" {
                // Someone else saved the plan meanwhile. Pick up their revision but keep this person's edits on
                // screen, so tapping Save again (after looking) goes through instead of failing forever.
                if let latest = try? await app.env.backend.itinerary.fetchItinerary(tripID: trip.id) {
                    existing = latest
                    onSaved(latest)
                }
                app.report(AppError.conflict(code: "revision_conflict", currentRevision: existing.revision))
            } catch {
                app.report(error)
            }
        }
    }
}
