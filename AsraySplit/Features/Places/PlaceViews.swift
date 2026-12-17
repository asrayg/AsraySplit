import MapKit
import SwiftUI

/// Search field plus category chips shown at the top of the Map tab.
@MainActor
struct PlaceSearchBar: View {
    @Bindable var model: PlaceSearchModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search food & places", text: $model.text)
                    .focused($focused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .onSubmit { model.schedule(immediately: true) }
                    .accessibilityIdentifier("placeSearchField")
                if model.phase == .loading { ProgressView().controlSize(.small) }
                if model.isActive {
                    Button { model.clear(); focused = false } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel("Clear search")
                        .accessibilityIdentifier("clearPlaceSearch")
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(PlaceCategory.allCases) { category in
                        let selected = model.category == category
                        Button { model.category = selected ? nil : category; focused = false } label: {
                            Label(category.title, systemImage: category.symbol)
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 12)
                                .frame(minHeight: 36)
                                .background(selected ? Color.brand : Color.surface.opacity(0.92), in: Capsule())
                                .foregroundStyle(selected ? Color.onBrand : Color.primary)
                        }
                        .buttonStyle(.plain)
                        .frame(minHeight: 44)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("placeChip-\(category.rawValue)")
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }
}

/// Horizontal cards for the results, nearest first, plus "List".
@MainActor
struct PlaceResultsStrip: View {
    let model: PlaceSearchModel
    var onSelect: (PlaceResult) -> Void
    var onList: () -> Void
    var onSearchArea: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(summary).font(.subheadline.weight(.semibold))
                Spacer()
                if model.regionMovedSinceSearch {
                    Button("Search this area", action: onSearchArea).font(.subheadline).accessibilityIdentifier("searchThisArea")
                } else if !model.results.isEmpty {
                    Button("List", action: onList).font(.subheadline).accessibilityIdentifier("placeList")
                }
            }
            switch model.phase {
            case .failed(let message):
                Label(message, systemImage: "wifi.exclamationmark").font(.caption).foregroundStyle(.secondary)
            case .empty:
                Text("Nothing found here. Try another search, or move the map.").font(.caption).foregroundStyle(.secondary)
            default:
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.results.prefix(15)) { place in
                            Button { onSelect(place) } label: { PlaceCard(place: place, distance: model.distance(to: place)) }
                                .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var summary: String {
        switch model.phase {
        case .loading: String(localized: "Searching…")
        case .loaded:
            model.results.count == 1 ? String(localized: "1 result")
                : model.category.map { "\(model.results.count) \($0.title.lowercased())" } ?? String(localized: "\(model.results.count) places")
        default: model.category?.title ?? String(localized: "Search")
        }
    }
}

@MainActor
struct PlaceCard: View {
    let place: PlaceResult
    let distance: CLLocationDistance?

    var body: some View {
        HStack(spacing: 10) {
            PlaceIcon(category: place.category, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(place.name).font(.subheadline.bold()).foregroundStyle(Color.primary).lineLimit(2)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(10)
        .frame(width: 230, alignment: .leading)
        .frame(minHeight: 60)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("placeCard")
        .accessibilityHint("Shows details")
    }

    private var detail: String {
        [place.category?.title, distance.map { PlaceDistance.format(meters: $0) }].compactMap { $0 }.joined(separator: " · ")
    }
}

@MainActor
struct PlaceIcon: View {
    let category: PlaceCategory?
    var size: CGFloat = 34

    var body: some View {
        Image(systemName: category?.symbol ?? "mappin")
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(PlaceIcon.color(category), in: Circle())
            .accessibilityHidden(true)
    }

    static func color(_ category: PlaceCategory?) -> Color {
        switch category {
        case .restaurants: .orange
        case .cafes: .brown
        case .bars: .purple
        case .bakeries: .pink
        case .attractions: .yellow
        case .museums: .indigo
        case .beaches: .cyan
        case .parks: .green
        case nil: .red
        }
    }
}

/// All results as a list (pull-up sheet).
@MainActor
struct PlaceListSheet: View {
    let model: PlaceSearchModel
    var onSelect: (PlaceResult) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(model.results) { place in
                Button { dismiss(); onSelect(place) } label: {
                    HStack(spacing: 12) {
                        PlaceIcon(category: place.category, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(place.name).foregroundStyle(Color.primary)
                            if let address = place.address { Text(address).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        if let distance = model.distance(to: place) {
                            Text(PlaceDistance.format(meters: distance)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).amountStyle()
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
            .navigationTitle(model.category?.title ?? String(localized: "Places"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// What the place sheet shows: a known place, or a spot pressed on the map (looked up when the sheet opens).
enum PlaceSheetTarget: Identifiable, Equatable {
    case place(PlaceResult)
    case pressed(latitude: Double, longitude: Double)

    var id: String {
        switch self {
        case .place(let place): place.id
        case .pressed(let lat, let lon): "pressed|\(lat)|\(lon)"
        }
    }

    var coordinate: CLLocationCoordinate2D {
        switch self {
        case .place(let place): place.coordinate
        case .pressed(let lat, let lon): CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
    }
}

/// Everything about one place: details, Look Around, Apple's place card (iOS 18), popular things nearby, and
/// trip actions (directions, share in chat, add to plan, split a bill).
@MainActor
struct PlaceDetailSheet: View {
    let target: PlaceSheetTarget
    let tripID: TripID
    let service: any PlaceSearching
    let origin: CLLocation?
    /// Called with the expense to prefill; the map opens the editor once this sheet is gone.
    var onSplit: (ExpensePrefill) -> Void

    @Environment(AppModel.self) private var app
    @Environment(TripStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var place: PlaceResult?
    @State private var popular: [(PlaceCategory.Group, [PlaceResult])] = []
    @State private var loadingPopular = true
    @State private var scene: MKLookAroundScene?
    @State private var showPlan = false
    @State private var sharing = false

    var body: some View {
        NavigationStack {
            Group {
                if let place { content(place) } else { ProgressView("Looking up this spot…").frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .accessibilityIdentifier("placeSheet")
        .task { await load() }
        .sheet(isPresented: $showPlan) {
            if let place, let trip = store.trip(tripID) { AddToPlanSheet(place: place, trip: trip) }
        }
    }

    private func content(_ place: PlaceResult) -> some View {
        List {
            Section {
                HStack(alignment: .top, spacing: 12) {
                    PlaceIcon(category: place.category, size: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(place.name).font(.title3.bold()).accessibilityIdentifier("placeName")
                        Text(subtitle(place)).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

                actions(place)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            }

            if let scene {
                Section {
                    LookAroundPreview(initialScene: scene)
                        .frame(height: 180)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityLabel("Look Around preview")
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }

            Section {
                if let address = place.address { LabeledContent("Address") { Text(address).multilineTextAlignment(.trailing).textSelection(.enabled) } }
                if let phone = place.phone, let url = URL(string: "tel:" + phone.filter { $0.isNumber || $0 == "+" }) {
                    Link(destination: url) { Label(phone, systemImage: "phone.fill") }
                }
                if let url = place.url {
                    Link(destination: url) { Label(url.host ?? url.absoluteString, systemImage: "safari.fill") }
                }
                applePlaceCard(place)
            }

            Section {
                if loadingPopular {
                    HStack { ProgressView(); Text("Finding popular places…").foregroundStyle(.secondary) }
                } else if popular.isEmpty {
                    Text("Nothing popular found within about a kilometre.").foregroundStyle(.secondary)
                } else {
                    ForEach(popular, id: \.0) { group, places in
                        DisclosureGroup {
                            ForEach(places) { other in
                                Button { self.place = other; Task { await loadExtras(for: other) } } label: {
                                    HStack(spacing: 10) {
                                        PlaceIcon(category: other.category, size: 28)
                                        Text(other.name).foregroundStyle(Color.primary)
                                        Spacer()
                                        Text(PlaceDistance.format(meters: other.location.distance(from: place.location)))
                                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary).amountStyle()
                                    }
                                }
                                .accessibilityElement(children: .combine)
                            }
                        } label: {
                            Label("\(group.title) (\(places.count))", systemImage: group.symbol)
                        }
                    }
                }
            } header: {
                Text("Popular nearby")
            }
        }
        .accessibilityIdentifier("placeSheet")
    }

    private func subtitle(_ place: PlaceResult) -> String {
        let distance = (origin.map { place.location.distance(from: $0) }).map { PlaceDistance.format(meters: $0) }
        let kind = place.isDroppedPin ? String(localized: "Dropped pin") : place.category?.title
        return [kind, distance].compactMap { $0 }.joined(separator: " · ")
    }

    private func actions(_ place: PlaceResult) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                actionButton("Directions", icon: "arrow.triangle.turn.up.right.diamond.fill", id: "placeDirections", primary: true) {
                    place.mapsItem.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDefault])
                }
                actionButton("Share in chat", icon: "bubble.left.and.text.bubble.right.fill", id: "placeShare") {
                    Task { await share(place) }
                }
                .disabled(sharing)
                if canPlan {
                    actionButton("Add to plan", icon: "calendar.badge.plus", id: "placeAddToPlan") { showPlan = true }
                }
                if canSplit {
                    actionButton("Split a bill here", icon: "dollarsign.circle.fill", id: "placeSplit") {
                        onSplit(ExpensePrefill.from(place))
                        dismiss()
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func actionButton(_ title: LocalizedStringKey, icon: String, id: String, primary: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(primary ? Color.brand : Color.surface, in: Capsule())
                .foregroundStyle(primary ? Color.onBrand : Color.primary)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private var trip: Trip? { store.trip(tripID) }
    private var canPlan: Bool { trip.map { $0.canManage() && !$0.isArchived } ?? false }
    private var canSplit: Bool { trip.map { !$0.isArchived } ?? false }

    @ViewBuilder private func applePlaceCard(_ place: PlaceResult) -> some View {
        #if compiler(>=6.0)
        if #available(iOS 18.0, *), let item = place.mapItem, !place.isDroppedPin {
            ApplePlaceCardButton(item: item)
        }
        #endif
        if place.mapItem != nil, !place.isDroppedPin {
            Button { place.mapsItem.openInMaps() } label: { Label("Open in Apple Maps", systemImage: "map.fill") }
        }
    }

    private func load() async {
        switch target {
        case .place(let known): place = known
        case .pressed: place = await service.place(at: target.coordinate)
        }
        if let place { await loadExtras(for: place) }
    }

    private func loadExtras(for place: PlaceResult) async {
        scene = nil
        loadingPopular = true
        let request = place.mapItem.map { MKLookAroundSceneRequest(mapItem: $0) } ?? MKLookAroundSceneRequest(coordinate: place.coordinate)
        scene = try? await request.scene
        let found = await service.popular(around: place.coordinate)
        guard self.place == place else { return }
        popular = PlaceGrouping.popular(found, excluding: place.id)
        loadingPopular = false
    }

    private func share(_ place: PlaceResult) async {
        sharing = true
        defer { sharing = false }
        let body = ChatMessage.locationBody(latitude: place.latitude, longitude: place.longitude, label: place.name)
        if await app.env.chat.send(body, tripID: tripID) != nil {
            app.show(Toast(message: String(localized: "Shared \(place.name) in the trip chat."), style: .success))
        } else {
            app.show(Toast(message: String(localized: "Couldn’t share in chat. Try again."), style: .warning))
        }
    }
}

#if compiler(>=6.0)
/// Apple's own place card: hours, ratings, photos and more (iOS 18+).
@available(iOS 18.0, *)
@MainActor
private struct ApplePlaceCardButton: View {
    let item: MKMapItem
    @State private var showing: MKMapItem?

    var body: some View {
        Button { showing = item } label: { Label("Hours, photos & reviews", systemImage: "info.circle.fill") }
            .mapItemDetailSheet(item: $showing)
            .accessibilityIdentifier("placeAppleCard")
    }
}
#endif

/// Picks a day (and an optional time) and adds the place to the trip's shared plan.
@MainActor
struct AddToPlanSheet: View {
    let place: PlaceResult
    let trip: Trip
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var itinerary: TripItinerary?
    @State private var day: String?
    @State private var time = ""
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                if let error { Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) } }
                Section { Text(place.name).font(.headline) }
                Section("Day") {
                    if itinerary == nil {
                        ProgressView()
                    } else {
                        Picker("Day", selection: $day) {
                            ForEach(options, id: \.self) { option in
                                Text(Self.label(option)).tag(Optional(option))
                            }
                            Text("No date").tag(String?.none)
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                }
                Section("Time (optional)") {
                    TextField("e.g. 7:30 PM or Morning", text: $time).accessibilityIdentifier("planTime")
                }
            }
            .navigationTitle("Add to plan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { Task { await save() } }.disabled(itinerary == nil || saving).accessibilityIdentifier("planAdd")
                }
            }
            .task { await load() }
        }
        .presentationDetents([.medium, .large])
    }

    private var options: [String] { ItineraryPlanning.dayOptions(start: trip.startDate, end: trip.endDate, existing: itinerary?.days ?? []) }

    static func label(_ day: String) -> String {
        guard let date = PostgresDate.parse(day) else { return day }
        return date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: TimeZone(identifier: "UTC")!).weekday(.abbreviated))
    }

    private func load() async {
        do {
            itinerary = try await app.env.backend.itinerary.fetchItinerary(tripID: trip.id)
            if day == nil {
                let today = PostgresDate.day(.now)
                day = options.contains(today) ? today : options.first
            }
        } catch {
            self.error = error.asAppError.message
        }
    }

    private func save() async {
        guard let current = itinerary else { return }
        saving = true
        defer { saving = false }
        do {
            let saved = try await add(to: current)
            itinerary = saved
            app.show(Toast(message: String(localized: "Added \(place.name) to the plan."), style: .success))
            dismiss()
        } catch let failure as ItineraryPlanning.Failure {
            error = failure == .dayFull ? String(localized: "That day is full. Pick another day.") : String(localized: "The plan has too many days.")
        } catch let appError as AppError where appError.isRevisionConflict {
            // Someone else saved meanwhile: add to their latest version once.
            do {
                let latest = try await app.env.backend.itinerary.fetchItinerary(tripID: trip.id)
                itinerary = try await add(to: latest)
                app.show(Toast(message: String(localized: "Added \(place.name) to the plan."), style: .success))
                dismiss()
            } catch {
                self.error = error.asAppError.message
            }
        } catch {
            self.error = error.asAppError.message
        }
    }

    private func add(to current: TripItinerary) async throws -> TripItinerary {
        let days = try ItineraryPlanning.adding(place, on: day, time: time, to: current.days)
        return try await app.env.backend.itinerary.saveItinerary(ItinerarySave(tripID: trip.id, days: days, source: nil), expectedRevision: current.revision)
    }
}
