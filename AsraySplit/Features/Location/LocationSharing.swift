import CoreLocation
import Foundation
import Observation

/// Opt-in live location for one trip at a time, plus one-shot fixes for "drop a pin in chat".
/// - While the app is open: updates every ~50 m.
/// - Crew build only, in the background (if "Always" is allowed): iOS wakes the app on significant moves
///   (~500 m). The public build has no background location mode and never asks for "Always".
/// - Offline: the newest fix is kept on the phone and uploaded when there's a connection (older fixes
///   never overwrite newer ones on the server).
@MainActor
@Observable
final class LocationSharing: NSObject {
    private(set) var friends: [MemberLocation] = []
    private(set) var authorization: CLAuthorizationStatus = .notDetermined
    private(set) var lastFix: CLLocation?
    /// The trip whose map is on screen (friends are listed for this trip).
    var tripID: TripID?
    /// The one trip this phone shares its location with, if any. Opening another trip's map never shares there.
    private(set) var sharingTripID: TripID?
    /// True when sharing with the trip on screen.
    var isSharing: Bool { sharingTripID != nil && sharingTripID == tripID }
    /// Background updates need the `location` background mode, which only the crew build declares.
    private let allowsBackground = BuildFlavor.isCrew
    /// False in unit tests so no system permission prompt appears.
    private let asksPermission: Bool

    private let service: any LocationService
    private let manager = CLLocationManager()
    private var lastUploaded: CLLocation?
    private var oneShot: [CheckedContinuation<CLLocation?, Never>] = []
    private let defaults = UserDefaults.standard

    init(service: any LocationService, asksPermission: Bool = true) {
        self.service = service
        self.asksPermission = asksPermission
        if let raw = UserDefaults.standard.string(forKey: "location.sharingTrip") {
            sharingTripID = UUID(uuidString: raw)
        } else if BuildFlavor.isCrew, UserDefaults.standard.bool(forKey: "location.sharing") {
            sharingTripID = CrewMember.tripID   // crew builds before per-trip sharing stored only a flag
        }
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = 50
        manager.activityType = .otherNavigation
        manager.pausesLocationUpdatesAutomatically = true
        authorization = manager.authorizationStatus
    }

    // MARK: Sharing

    /// Turns sharing with the trip on screen on or off. Turning it on stops sharing with any other trip.
    func setSharing(_ on: Bool) {
        if on {
            guard let tripID else { return }
            if let previous = sharingTripID, previous != tripID { stopSharing() }
            sharingTripID = tripID
            defaults.set(tripID.uuidString, forKey: "location.sharingTrip")
            if asksPermission {
                if authorization == .notDetermined { manager.requestWhenInUseAuthorization() }
                else if allowsBackground && authorization == .authorizedWhenInUse { manager.requestAlwaysAuthorization() }
            }
            startUpdates()
        } else if isSharing {
            stopSharing()
        }
    }

    /// Stops sharing everywhere and removes this phone's position from the server. Called on sign-out too.
    func stopSharing() {
        let trip = sharingTripID
        sharingTripID = nil
        defaults.removeObject(forKey: "location.sharingTrip")
        defaults.removeObject(forKey: "location.sharing")
        if allowsBackground { manager.allowsBackgroundLocationUpdates = false }
        manager.stopUpdatingLocation()
        manager.stopMonitoringSignificantLocationChanges()
        clearPending()
        if let trip { Task { try? await service.stopSharingLocation(tripID: trip) } }
    }

    /// Call when the app becomes active or the network returns.
    func resume() {
        if sharingTripID != nil { startUpdates() }
        Task { await flushPending() }
    }

    private func startUpdates() {
        guard sharingTripID != nil, authorization == .authorizedWhenInUse || authorization == .authorizedAlways else { return }
        if allowsBackground {
            // Crew: keep sharing while the phone is locked or in another app (blue status-bar pill shows it's on).
            manager.allowsBackgroundLocationUpdates = true
            manager.showsBackgroundLocationIndicator = true
        }
        manager.startUpdatingLocation()
        if allowsBackground && authorization == .authorizedAlways { manager.startMonitoringSignificantLocationChanges() }
    }

    // MARK: One-shot (chat pin)

    func currentLocation() async -> CLLocation? {
        if let lastFix, lastFix.timestamp.timeIntervalSinceNow > -60 { return lastFix }
        if authorization == .notDetermined { manager.requestWhenInUseAuthorization() }
        return await withCheckedContinuation { continuation in
            MainActor.assumeIsolated {
                oneShot.append(continuation)
                manager.requestLocation()
            }
        }
    }

    // MARK: Friends

    func refreshFriends() async {
        guard let tripID, let list = try? await service.listMemberLocations(tripID: tripID) else { return }
        friends = list
    }

    func watchFriends() async {
        guard let tripID else { return }
        await refreshFriends()
        for await _ in service.locationChanges(tripID: tripID) { await refreshFriends() }
    }

    // MARK: Upload with offline queue

    private func handle(_ location: CLLocation) {
        lastFix = location
        let continuations = oneShot
        oneShot = []
        continuations.forEach { $0.resume(returning: location) }
        guard sharingTripID != nil else { return }
        // Throttle: at most once a minute unless moved 100 m.
        if let lastUploaded, location.timestamp.timeIntervalSince(lastUploaded.timestamp) < 60, location.distance(from: lastUploaded) < 100 { return }
        savePending(location)
        Task { await flushPending() }
    }

    private func flushPending() async {
        guard let tripID = sharingTripID, let pending = loadPending() else { return }
        do {
            try await service.updateMyLocation(tripID: tripID, latitude: pending.coordinate.latitude, longitude: pending.coordinate.longitude,
                                               accuracy: pending.horizontalAccuracy >= 0 ? pending.horizontalAccuracy : nil,
                                               recordedAt: pending.timestamp)
            lastUploaded = pending
            if loadPending()?.timestamp == pending.timestamp { clearPending() }
        } catch {
            // Offline: keep it; the next resume/fix retries.
        }
    }

    private func savePending(_ location: CLLocation) {
        defaults.set([location.coordinate.latitude, location.coordinate.longitude, location.horizontalAccuracy,
                      location.timestamp.timeIntervalSince1970], forKey: "location.pending")
    }

    private func loadPending() -> CLLocation? {
        guard let v = defaults.array(forKey: "location.pending") as? [Double], v.count == 4 else { return nil }
        return CLLocation(coordinate: CLLocationCoordinate2D(latitude: v[0], longitude: v[1]), altitude: 0,
                          horizontalAccuracy: v[2], verticalAccuracy: -1, timestamp: Date(timeIntervalSince1970: v[3]))
    }

    private func clearPending() { defaults.removeObject(forKey: "location.pending") }
}

extension LocationSharing: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorization = status
            if self.allowsBackground && self.sharingTripID != nil && status == .authorizedWhenInUse { manager.requestAlwaysAuthorization() }
            self.startUpdates()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        Task { @MainActor in self.handle(location) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            let continuations = self.oneShot
            self.oneShot = []
            continuations.forEach { $0.resume(returning: nil) }
        }
    }
}
