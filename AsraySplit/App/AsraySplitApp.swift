import BackgroundTasks
import SwiftUI

@main
struct AsraySplitApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: AppModel

    init() {
        let environment = AppEnvironment.live()
        let model = AppModel(env: environment)
        _model = State(initialValue: model)
        // Overnight photo sync (Wi-Fi + charging). Must be registered before launch finishes.
        BGTaskScheduler.shared.register(forTaskWithIdentifier: TripPhotoStore.backgroundTaskID, using: nil) { task in
            Task { @MainActor in
                let work = Task { @MainActor in
                    let trips = (try? await environment.backend.trips.fetchTrips().map(\.id)) ?? []
                    await environment.photos.sync(tripIDs: Array(Set(trips + (BuildFlavor.isCrew ? [CrewMember.tripID] : []))))
                }
                task.expirationHandler = { work.cancel() }
                await work.value
                environment.photos.scheduleOvernightSync()
                task.setTaskCompleted(success: !work.isCancelled)
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(model.store)
                .environment(model.env.scanner)
                .tint(.brand)
                .onAppear {
                    appDelegate.onToken = { [weak model] token in Task { @MainActor in model?.env.notifications.didRegister(token: token) } }
                    // A leader set or changed an alarm: reschedule it on this phone even if the app is closed.
                    // A changed plan: rebuild its "up next" reminders.
                    appDelegate.onRemoteNotification = { [weak model] userInfo in
                        guard let model, let kind = userInfo["kind"] as? String,
                              let trip = (userInfo["trip_id"] as? String).flatMap(UUID.init(uuidString:)) else { return false }
                        if kind.hasPrefix("alarm_") { await model.alarms.refresh(tripID: trip); return true }
                        if kind == "itinerary_updated" { await model.refreshPlanReminders(tripID: trip); return true }
                        return false
                    }
                    model.start()
                }
                .onOpenURL { model.handle(url: $0) }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    if let url = activity.webpageURL { model.handle(url: url) }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            // Leaving the app: make sure the home-screen widget shows the latest numbers.
            if phase == .background, model.phase == .ready, let widgets = model.store.widgets {
                Task { await widgets.write(model.store) }
            }
            guard phase == .active, model.phase == .ready else { return }
            model.processSharedInbox()
            model.env.location.resume()
            model.eggs.appOpened()
            Task { await model.store.syncNow(); await model.alarms.refreshAll(); await model.refreshAllPlanReminders() }
        }
    }
}
