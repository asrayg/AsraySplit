import MapKit
import SwiftUI

/// Where everyone on the trip is (for those sharing), plus finding food and things to do: search or pick a chip,
/// tap a result, or press and hold anywhere for what's there and what's popular nearby. The crew trip also shows
/// its planned places.
@MainActor
struct TripMapView: View {
    let tripID: TripID
    @Environment(AppModel.self) private var app
    @State private var camera: MapCameraPosition

    @State private var selected: TripPlace?
    @State private var dayFilter = "All"
    @Environment(\.openURL) private var openURL
    @State private var search: PlaceSearchModel
    @State private var selectedResultID: String?
    @State private var placeSheet: PlaceSheetTarget?
    @State private var droppedPin: CLLocationCoordinate2D?
    @State private var showList = false
    @State private var pendingExpense: ExpensePrefill?

    private var location: LocationSharing { app.env.location }
    private static let days = ["All", "Thu", "Fri", "Sat", "Sun", "Mon", "Tue"]

    /// The built-in crew trip has its own hand-placed spots and area shortcuts.
    private var isCrewTrip: Bool { BuildFlavor.isCrew && tripID == CrewMember.tripID }
    /// Pins from the trip's plan (places found when the plan was saved).
    @State private var planPlaces: [TripPlace] = []
    private var hasPlaces: Bool { isCrewTrip || !planPlaces.isEmpty }
    private var dayLabels: [String] {
        if isCrewTrip { return Self.days }
        var seen = Set<String>()
        return ["All"] + planPlaces.compactMap(\.day).filter { seen.insert($0).inserted }
    }

    init(tripID: TripID, placeSearch: (any PlaceSearching)? = nil) {
        self.tripID = tripID
        _search = State(initialValue: PlaceSearchModel(service: placeSearch ?? PlaceSearchFactory.make()))
        let crew = BuildFlavor.isCrew && tripID == CrewMember.tripID
        _camera = State(initialValue: crew
            ? .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 18.4590, longitude: -66.0965),
                                         span: MKCoordinateSpan(latitudeDelta: 0.11, longitudeDelta: 0.075)))
            : .userLocation(fallback: .automatic))
    }

    private var places: [TripPlace] {
        if isCrewTrip {
            guard dayFilter != "All" else { return TripPlace.puertoRico }
            return TripPlace.puertoRico.filter { $0.kind == .stay || $0.kind == .car || ($0.day?.contains(dayFilter) ?? false) }
        }
        guard dayFilter != "All" else { return planPlaces }
        return planPlaces.filter { $0.kind == .stay || $0.day == dayFilter }
    }

    var body: some View {
        MapReader { proxy in
            map
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.5)
                        .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .local))
                        .onEnded { value in
                            guard case .second(true, let drag?) = value, let coordinate = proxy.convert(drag.location, from: .local) else { return }
                            pressed(coordinate)
                        }
                )
        }
        .safeAreaInset(edge: .top) {
            VStack(spacing: 0) {
                PlaceSearchBar(model: search)
                if hasPlaces { dayChips }
            }
        }
        .safeAreaInset(edge: .bottom) { bottomPanel }
        .navigationTitle("Map")
        .toolbar {
            if isCrewTrip { ToolbarItem(placement: .topBarTrailing) { areaMenu } }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: selectedResultID) { _, id in
            guard let id, let place = search.results.first(where: { $0.id == id }) else { return }
            open(place)
            selectedResultID = nil
        }
        .sheet(item: $placeSheet, onDismiss: {
            droppedPin = nil
            if let prefill = pendingExpense {
                pendingExpense = nil
                app.sheet = .addExpensePrefilled(tripID, prefill)
            }
        }) { target in
            PlaceDetailSheet(target: target, tripID: tripID, service: search.service, origin: search.origin) { pendingExpense = $0 }
        }
        .sheet(isPresented: $showList) {
            PlaceListSheet(model: search) { place in
                Task { try? await Task.sleep(for: .milliseconds(450)); open(place) }
            }
        }
        .task { location.tripID = tripID; location.resume() }
        .task { await centerOnTripArea() }
        .task { await location.watchFriends() }
        .task {
            // Realtime can drop; also re-pull everyone's last position every 20 s while the map is open.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                await location.refreshFriends()
            }
        }
    }

    private var map: some View {
        Map(position: $camera, selection: $selectedResultID) {
            ForEach(places) { place in
                Annotation(place.name, coordinate: place.coordinate) {
                    Image(systemName: place.symbol)
                        .font(.system(size: place.kind == .stay || place.kind == .car ? 16 : 12, weight: .bold))
                        .padding(place.kind == .stay || place.kind == .car ? 8 : 6)
                        .background(Self.color(place.kind), in: Circle())
                        .overlay(Circle().stroke(.white, lineWidth: selected == place ? 3 : 1.5))
                        .foregroundStyle(.white)
                        .accessibilityIdentifier("planPin")
                        .onTapGesture {
                            selected = place
                            search.clear()
                            if place.kind == .stay, app.eggs.tap("airbnb", needed: 5) {
                                app.eggs.trigger(.airbnb, "🏠 1364 Calle Estrella. Home sweet Airbnb.", rain: ["🏠", "🌴", "🛏️"])
                            }
                        }
                }
            }
            ForEach(location.friends) { friend in
                Annotation(friend.displayName, coordinate: CLLocationCoordinate2D(latitude: friend.latitude, longitude: friend.longitude)) {
                    VStack(spacing: 2) {
                        Avatar(name: friend.displayName, size: 34)
                            .overlay(Circle().stroke(.white, lineWidth: 2))
                            // Faded = more than 30 minutes old (their phone hasn't reported since).
                            .opacity(friend.recordedAt.timeIntervalSinceNow < -1800 ? 0.5 : 1)
                        Text(friend.recordedAt, format: .relative(presentation: .named))
                            .font(.caption2).padding(.horizontal, 4).background(.ultraThinMaterial, in: Capsule())
                    }
                }
            }
            ForEach(search.results) { place in
                Marker(place.name, systemImage: place.category?.symbol ?? "mappin", coordinate: place.coordinate)
                    .tint(PlaceIcon.color(place.category))
                    .tag(place.id)
            }
            if let droppedPin {
                Marker("Dropped pin", systemImage: "mappin", coordinate: droppedPin).tint(.red)
            }
            UserAnnotation()
        }
        .mapControls { MapUserLocationButton(); MapCompass() }
        .onMapCameraChange(frequency: .onEnd) { context in
            let first = search.region == nil
            search.region = context.region
            search.origin = location.lastFix
            if first, search.isActive { search.schedule(immediately: true) }
        }
        .accessibilityIdentifier("tripMap")
    }

    private func pressed(_ coordinate: CLLocationCoordinate2D) {
        guard placeSheet == nil else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        droppedPin = coordinate
        placeSheet = .pressed(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }

    private func open(_ place: PlaceResult) {
        withAnimation { camera = .region(MKCoordinateRegion(center: place.coordinate, latitudinalMeters: 900, longitudinalMeters: 900)) }
        placeSheet = .place(place)
    }

    private var dayChips: some View {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(dayLabels, id: \.self) { day in
                        Button(day) { dayFilter = day; selected = nil }
                            .font(.caption.bold())
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(dayFilter == day ? Color.brand : Color.surface, in: Capsule())
                            .foregroundStyle(dayFilter == day ? Color.onBrand : Color.primary)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
            }
    }

    private var bottomPanel: some View {
            VStack(spacing: 10) {
                if let selected {
                    HStack {
                        Image(systemName: selected.symbol).foregroundStyle(Self.color(selected.kind))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(selected.name).font(.subheadline.bold())
                            let subtitle = [selected.day, selected.detail].compactMap { $0 }.joined(separator: " · ")
                            if !subtitle.isEmpty { Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                        }
                        Spacer()
                        Button { if let url = selected.mapsURL { openURL(url) } } label: { Label("Go", systemImage: "arrow.triangle.turn.up.right.circle.fill") }
                            .buttonStyle(.borderedProminent)
                        Button { self.selected = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    }
                    Divider()
                }
                if search.isActive {
                    PlaceResultsStrip(model: search, onSelect: open, onList: { showList = true },
                                      onSearchArea: { search.schedule(immediately: true) })
                    Divider()
                } else {
                    crewRow
                }
                Toggle("Share my location", isOn: Binding(get: { location.isSharing }, set: { location.setSharing($0) }))
                    .font(.subheadline.weight(.semibold))
            }
            .padding(14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(12)
    }

    /// Before anyone shares a location, open on the trip's city (from its name or time zone) instead of a continent.
    private func centerOnTripArea() async {
        guard !isCrewTrip, let trip = app.env.store.trip(tripID) else { return }
        await loadPlan()
        if !planPlaces.isEmpty {
            // Frame the plan's pins rather than guessing the city from the trip's name.
            if location.friends.isEmpty { withAnimation { camera = .automatic } }
            return
        }
        guard let region = await TripArea.region(name: trip.name, timezone: trip.timezone) else { return }
        guard location.friends.isEmpty else { return }
        withAnimation { camera = .region(region) }
    }

    private func loadPlan() async {
        guard let plan = try? await app.env.backend.itinerary.fetchItinerary(tripID: tripID) else { return }
        planPlaces = TripPlace.fromPlan(plan.days)
        if !dayLabels.contains(dayFilter) { dayFilter = "All" }
    }

    private var areaMenu: some View {
                Menu {
                    Button("San Juan") { withAnimation { camera = .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 18.4590, longitude: -66.0900), span: MKCoordinateSpan(latitudeDelta: 0.06, longitudeDelta: 0.06))) } }
                    Button("Old San Juan") { withAnimation { camera = .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 18.4665, longitude: -66.1160), span: MKCoordinateSpan(latitudeDelta: 0.015, longitudeDelta: 0.015))) } }
                    Button("El Yunque & Luquillo") { withAnimation { camera = .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 18.345, longitude: -65.75), span: MKCoordinateSpan(latitudeDelta: 0.12, longitudeDelta: 0.12))) } }
                    Button("Fajardo & Icacos") { withAnimation { camera = .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 18.365, longitude: -65.61), span: MKCoordinateSpan(latitudeDelta: 0.1, longitudeDelta: 0.1))) } }
                    Button("Whole island trip") { withAnimation { camera = .automatic } }
                } label: { Image(systemName: "scope") }
                .accessibilityLabel(Text("Jump to area"))
    }

    /// Everyone currently sharing; tap a person to fly to them.
    @ViewBuilder private var crewRow: some View {
        if location.friends.isEmpty {
            Text("Nobody else is sharing yet. Ask friends on this trip to turn on “Share my location”.")
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(location.friends) { friend in
                        Button {
                            withAnimation { camera = .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: friend.latitude, longitude: friend.longitude), latitudinalMeters: 800, longitudinalMeters: 800)) }
                        } label: {
                            HStack(spacing: 6) {
                                Avatar(name: friend.displayName, size: 26)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(friend.displayName).font(.caption.bold()).foregroundStyle(Color.primary)
                                    Text(friend.recordedAt, format: .relative(presentation: .named)).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color.surface, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    static func color(_ kind: TripPlace.Kind) -> Color {
        switch kind {
        case .stay: .orange
        case .car: .blue
        case .airport: .gray
        case .beach: .cyan
        case .sight: .brown
        case .nature: .green
        case .food: .red
        case .bar: .purple
        case .boat: .teal
        }
    }
}
