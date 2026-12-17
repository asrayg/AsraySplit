import SwiftUI

/// A trip's shared itinerary. Everyone in the trip reads it; owners and admins import or edit it.
@MainActor
struct ItineraryView: View {
    @Environment(AppModel.self) private var app
    @Environment(TripStore.self) private var store
    let tripID: TripID
    @State private var itinerary: TripItinerary?
    @State private var loadError: String?
    @State private var showImport = false
    @State private var showEditor = false

    var body: some View {
        Group {
            if let trip = store.trip(tripID) {
                content(trip)
            } else {
                ContentUnavailableView("Trip unavailable", systemImage: "suitcase")
            }
        }
        .navigationTitle("Itinerary")
        .task { await load() }
        .refreshable { await load() }
    }

    private func canEdit(_ trip: Trip) -> Bool { trip.canManage() && !trip.isArchived }

    @ViewBuilder private func content(_ trip: Trip) -> some View {
        Group {
            if let itinerary, !itinerary.days.isEmpty {
                List {
                    ForEach(itinerary.days) { day in
                        Section { ForEach(day.items) { ItineraryItemRow(item: $0) } } header: { ItineraryDayHeader(day: day) }
                    }
                    sourceSection(itinerary)
                }
                .screenBackground()
            } else if itinerary == nil && loadError == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("No itinerary yet", systemImage: "calendar")
                } description: {
                    Text(loadError ?? (canEdit(trip) ? String(localized: "Import a Google Doc, PDF or screenshots.") : String(localized: "The trip organizer hasn’t added a plan yet.")))
                } actions: {
                    if canEdit(trip), loadError == nil {
                        Button("Import itinerary") { showImport = true }.buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("importItinerary")
                    } else if loadError != nil {
                        Button("Try again") { Task { await load() } }
                    }
                }
            }
        }
        .toolbar {
            NavigationLink(value: Route.alarms(trip.id)) { Image(systemName: "alarm") }
                .accessibilityLabel("Alarms")
                .accessibilityIdentifier("alarmsLink")
            if canEdit(trip), itinerary != nil {
                Menu {
                    Button { showImport = true } label: { Label("Import itinerary", systemImage: "square.and.arrow.down") }
                    if itinerary?.days.isEmpty == false {
                        Button { showEditor = true } label: { Label("Edit", systemImage: "pencil") }
                    }
                } label: { Image(systemName: "plus") }
                .accessibilityLabel("Itinerary options")
                .accessibilityIdentifier("itineraryMenu")
            }
        }
        .sheet(isPresented: $showImport) {
            ItineraryImportView(trip: trip, existing: itinerary ?? .empty(trip.id)) { itinerary = $0 }
        }
        .sheet(isPresented: $showEditor) {
            if let itinerary {
                ItineraryManualEditView(trip: trip, existing: itinerary) { self.itinerary = $0 }
            }
        }
    }

    @ViewBuilder private func sourceSection(_ itinerary: TripItinerary) -> some View {
        if let kind = itinerary.sourceKind {
            Section {
                if kind == .googleDoc, let ref = itinerary.sourceRef, let url = URL(string: ref), url.host == "docs.google.com" {
                    Link(destination: url) { Label("Open the Google Doc", systemImage: "doc.text") }
                }
                if let text = itinerary.sourceText, !text.isEmpty {
                    DisclosureGroup("Original text") {
                        Text(text).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
            } footer: {
                Text(ItinerarySourceLabel.text(kind: kind, ref: itinerary.sourceRef))
            }
        }
    }

    private func load() async {
        do {
            itinerary = try await app.env.backend.itinerary.fetchItinerary(tripID: tripID)
            loadError = nil
        } catch {
            if itinerary == nil { loadError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        }
    }
}

enum ItinerarySourceLabel {
    static func text(kind: ItinerarySourceKind, ref: String?) -> String {
        switch kind {
        case .googleDoc: String(localized: "Imported from a Google Doc.")
        case .pdf: ref.map { String(localized: "Imported from \($0).") } ?? String(localized: "Imported from a PDF.")
        case .images: String(localized: "Imported from screenshots.")
        case .text: String(localized: "Imported from pasted text.")
        case .manual: String(localized: "Added by hand.")
        }
    }
}

struct ItineraryDayHeader: View {
    let day: ItineraryDay

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let date = day.day {
                Text(date.formatted(Date.FormatStyle(date: .complete, time: .omitted, timeZone: TimeZone(identifier: "UTC")!)))
            } else {
                Text("No date")
            }
            if let title = day.title { Text(title).font(.headline).foregroundStyle(.primary).textCase(nil) }
        }
        .accessibilityElement(children: .combine)
    }
}

struct ItineraryItemRow: View {
    let item: ItineraryItem

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(item.time ?? "")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 64, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.body)
                if let place = item.place { Label(place, systemImage: "mappin").font(.caption).foregroundStyle(.secondary) }
                if let notes = item.notes { Text(notes).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
