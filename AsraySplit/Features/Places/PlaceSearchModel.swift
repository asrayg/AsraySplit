import CoreLocation
import MapKit
import Observation

/// The Map tab's place search: the typed text and chip, debounced, searched around the visible map.
@MainActor
@Observable
final class PlaceSearchModel {
    enum Phase: Equatable { case idle, loading, loaded, empty, failed(String) }

    var text = "" { didSet { if text != oldValue { schedule() } } }
    var category: PlaceCategory? { didSet { if category != oldValue { schedule(immediately: true) } } }
    /// The visible map region (updated when the camera stops moving).
    var region: MKCoordinateRegion?
    /// Where distances are measured from: the person's location if known, else the map's centre.
    var origin: CLLocation?

    private(set) var results: [PlaceResult] = []
    private(set) var phase: Phase = .idle
    private(set) var searchedRegion: MKCoordinateRegion?

    let service: any PlaceSearching
    private let delay: Duration
    private var task: Task<Void, Never>?

    init(service: any PlaceSearching, delay: Duration = .milliseconds(400)) {
        self.service = service
        self.delay = delay
    }

    var isActive: Bool { category != nil || text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 }

    /// The map has moved well away from where the results were searched.
    var regionMovedSinceSearch: Bool {
        guard let region, let searchedRegion, phase == .loaded || phase == .empty else { return false }
        let moved = CLLocation(latitude: region.center.latitude, longitude: region.center.longitude)
            .distance(from: CLLocation(latitude: searchedRegion.center.latitude, longitude: searchedRegion.center.longitude))
        let size = searchedRegion.span.latitudeDelta * 111_000
        return moved > max(300, size * 0.4) || region.span.latitudeDelta > searchedRegion.span.latitudeDelta * 2.5
    }

    func distance(to place: PlaceResult) -> CLLocationDistance? {
        guard let from = origin ?? region.map({ CLLocation(latitude: $0.center.latitude, longitude: $0.center.longitude) }) else { return nil }
        return place.location.distance(from: from)
    }

    /// Searches after a short pause in typing (chips search straight away). Earlier pending searches are dropped.
    func schedule(immediately: Bool = false) {
        task?.cancel()
        guard let region, let query = PlaceQuery.make(text: text, category: category, region: region) else {
            results = []
            phase = .idle
            searchedRegion = nil
            return
        }
        phase = .loading
        let wait = immediately ? Duration.zero : delay
        task = Task { [weak self] in
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard !Task.isCancelled else { return }
            await self?.run(query, region: region)
        }
    }

    func clear() {
        task?.cancel()
        text = ""
        category = nil
        results = []
        phase = .idle
        searchedRegion = nil
    }

    /// Waits for the pending search (tests).
    func settle() async { await task?.value }

    private func run(_ query: PlaceQuery, region: MKCoordinateRegion) async {
        do {
            let found = try await service.search(query)
            guard !Task.isCancelled else { return }
            let from = origin ?? CLLocation(latitude: region.center.latitude, longitude: region.center.longitude)
            results = PlaceSorting.byDistance(PlaceSorting.unique(found), from: from)
            phase = results.isEmpty ? .empty : .loaded
            searchedRegion = region
        } catch {
            guard !Task.isCancelled else { return }
            results = []
            phase = .failed((error as? LocalizedError)?.errorDescription ?? String(localized: "Couldn’t search right now."))
        }
    }
}
