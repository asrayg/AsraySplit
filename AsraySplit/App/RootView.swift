import SwiftUI

@MainActor
struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        Group {
            switch app.phase {
            case .launching:
                LaunchView()
            case .signedOut:
                if BuildFlavor.isCrew { CrewSignInView() } else { SignInView() }
            case .needsProfile:
                ProfileSetupView()
            case .ready:
                MainView().modifier(LostChangesAlert())
            }
        }
        .animation(.default, value: app.phase)
        .sheet(isPresented: $app.needsNewPassword) { NewPasswordView() }
        .overlay {
            if let rain = app.eggs.rain {
                EmojiRain(emojis: rain.emojis) { app.eggs.clearRain() }.id(rain.id)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .deviceDidShake)) { _ in
            if app.phase == .ready { app.eggs.shook() }
        }
        .overlay(alignment: .top) {
            if let toast = app.toast {
                ToastView(toast: toast) { app.toast = nil }
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: toast.id) {
                        try? await Task.sleep(for: .seconds(toast.undo == nil ? 2.5 : 5))
                        if app.toast?.id == toast.id { app.toast = nil }
                    }
            }
        }
        .alert(app.presentedError?.title ?? "", isPresented: Binding(get: { app.presentedError != nil }, set: { if !$0 { app.presentedError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(app.presentedError?.message ?? "")
        }
    }
}

@MainActor
private struct LaunchView: View {
    var body: some View {
        VStack(spacing: 16) {
            AppMark(size: 120)
            ProgressView().accessibilityLabel(Text("Loading"))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.canvas.ignoresSafeArea())
    }
}

/// The app icon (rounded), used on the launch screen and sign-in.
@MainActor
struct AppMark: View {
    var size: CGFloat = 64

    var body: some View {
        Image("LaunchIcon")
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous))
            .accessibilityHidden(true)
    }
}

@MainActor
struct MainView: View {
    @Environment(AppModel.self) private var app
    @State private var showTour = WelcomeTourView.shouldShow()

    var body: some View {
        @Bindable var app = app
        Group {
            if BuildFlavor.isCrew { CrewMainView() } else { PublicMainView() }
        }
        .task(id: app.profile?.displayName) { app.startNearby() }
        .fullScreenCover(isPresented: $showTour) { WelcomeTourView() }
        .sheet(item: $app.sheet) { sheet in
            switch sheet {
            case .join(let secret): JoinTripView(secret: secret)
            case .createTrip: TripEditorView(existing: nil)
            case .addExpense(let trip): ExpenseEditorView(tripID: trip, editing: nil)
            case .addExpensePrefilled(let trip, let prefill): ExpenseEditorView(tripID: trip, editing: nil, prefill: prefill)
            case .scanReceipt(let trip): ScanReceiptView(initialTripID: trip)
            case .reviewScan(let trip, let job): ScanReceiptView(initialTripID: trip, initialJobID: job)
            case .settleUp(let trip, let transfer): SettleUpView(tripID: trip, suggestion: transfer)
            case .batchPayments(let trip): BatchPaymentsView(tripID: trip)
            }
        }
    }
}

/// App Store build: the person's trips; opening one shows its tabs (Money, Chat, Photos, Plan, Map).
@MainActor
struct PublicMainView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        ZStack {
            if let trip = app.openTripID {
                TripTabsView(tripID: trip)
                    .id(trip)
                    .transition(.move(edge: .trailing))
            } else {
                NavigationStack(path: $app.tripListPath) {
                    TripsHomeView().withRoutes()
                }
                .transition(.move(edge: .leading))
            }
        }
        .animation(.snappy(duration: 0.3), value: app.openTripID)
    }
}

/// One trip's sections as tabs, each with a button back to the trip list.
@MainActor
struct TripTabsView: View {
    @Environment(AppModel.self) private var app
    let tripID: TripID

    var body: some View {
        @Bindable var app = app
        TabView(selection: $app.tab) {
            NavigationStack(path: $app.path) {
                TripDetailView(tripID: tripID).backToTrips().withRoutes()
            }
            .tabItem { Label("Money", systemImage: "dollarsign.circle.fill") }
            .tag(AppTab.money)

            NavigationStack { ChatView(tripID: tripID).backToTrips().withRoutes() }
                .tabItem { Label("Chat", systemImage: "bubble.left.and.bubble.right.fill") }
                .badge(app.env.chat.unreadCount(for: tripID))
                .tag(AppTab.chat)

            NavigationStack { TripPhotosView(tripID: tripID).backToTrips().withRoutes() }
                .tabItem { Label("Photos", systemImage: "photo.on.rectangle.angled") }
                .tag(AppTab.photos)

            NavigationStack { ItineraryView(tripID: tripID).backToTrips().withRoutes() }
                .tabItem { Label("Plan", systemImage: "calendar") }
                .tag(AppTab.plan)

            NavigationStack { TripMapView(tripID: tripID).backToTrips().withRoutes() }
                .tabItem { Label("Map", systemImage: "map.fill") }
                .tag(AppTab.map)
        }
        // Follow the leader's home-screen icon for this trip (and when they change it).
        .task(id: app.store.trip(tripID)?.appIcon) {
            await TripAppIconFollower.apply(opened: app.store.trip(tripID), trips: app.store.allTrips)
        }
    }
}

private struct BackToTrips: ViewModifier {
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { app.closeTrip() } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.backward").fontWeight(.semibold)
                        Text("Trips")
                    }
                }
                .accessibilityLabel("Trips")
                .accessibilityIdentifier("backToTrips")
            }
        }
    }
}

extension View {
    /// The leading "‹ Trips" button on each root screen of a trip's tabs.
    func backToTrips() -> some View { modifier(BackToTrips()) }
}

/// Crew build: one built-in trip, so its sections are tabs.
@MainActor
struct CrewMainView: View {
    @Environment(AppModel.self) private var app

    private let trip = CrewMember.tripID

    var body: some View {
        @Bindable var app = app
        TabView(selection: $app.tab) {
            NavigationStack(path: $app.path) {
                CrewHomeView().withRoutes()
            }
            .tabItem { Label("Money", systemImage: "dollarsign.circle.fill") }
            .tag(AppTab.money)

            NavigationStack { ChatView(tripID: trip).withRoutes() }
                .tabItem { Label("Chat", systemImage: "bubble.left.and.bubble.right.fill") }
                .badge(app.env.chat.unreadCount(for: trip))
                .tag(AppTab.chat)

            NavigationStack { TripPhotosView(tripID: trip).withRoutes() }
                .tabItem { Label("Photos", systemImage: "photo.on.rectangle.angled") }
                .tag(AppTab.photos)

            NavigationStack { TripGuideView(guide: .puertoRico).withRoutes() }
                .tabItem { Label("Plan", systemImage: "calendar") }
                .tag(AppTab.plan)

            NavigationStack { TripMapView(tripID: trip).withRoutes() }
                .tabItem { Label("Map", systemImage: "map.fill") }
                .tag(AppTab.map)
        }
    }
}

extension View {
    /// Shared navigation destinations for every tab's stack.
    @MainActor func withRoutes() -> some View {
        navigationDestination(for: Route.self) { route in
            switch route {
            case .trip(let id): TripDetailView(tripID: id)
            case .expense(let trip, let expense): ExpenseDetailView(tripID: trip, expenseID: expense)
            case .balances(let id): BalancesView(tripID: id)
            case .tripSettings(let id): TripSettingsView(tripID: id)
            case .activity(let id): ActivityView(tripID: id)
            case .receipts(let id): ReceiptsView(tripID: id)
            case .chat(let id): ChatView(tripID: id)
            case .photos(let id): TripPhotosView(tripID: id)
            case .map(let id): TripMapView(tripID: id)
            case .itinerary(let id): ItineraryView(tripID: id)
            case .alarms(let id): TripAlarmsView(tripID: id)
            }
        }
    }
}

extension View {
    /// An error alert for screens shown in a sheet: the root screen's alert can't appear on top of a sheet,
    /// so errors raised inside one must be shown from inside it.
    func errorAlert(_ error: Binding<AppError?>) -> some View {
        alert(error.wrappedValue?.title ?? "", isPresented: Binding(get: { error.wrappedValue != nil }, set: { if !$0 { error.wrappedValue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error.wrappedValue?.message ?? "")
        }
    }
}
