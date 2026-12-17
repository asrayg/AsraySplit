import Foundation
import UniformTypeIdentifiers

/// Drives "Import itinerary": source → text → parsed draft → review → save (append or replace).
@MainActor
@Observable
final class ItineraryImportModel {
    enum Step: Equatable { case choose, working(String), review }
    enum SaveMode { case merge, replace }
    /// Who organized the text: Apple Intelligence on this iPhone, AsraySplit's cloud reader, or the basic reader.
    enum Reader: Equatable { case basic, onDevice, cloud }

    let tripID: TripID
    let tripStart: Date?
    let tripEnd: Date?
    var tripName = ""
    var timezone = TimeZone.current.identifier
    var step: Step = .choose
    var link = ""
    var pastedText = ""
    var error: String?
    var days: [ItineraryDay] = []
    var warnings: [String] = []
    private(set) var source: ItinerarySave.Source?
    private(set) var reader: Reader = .basic
    var usedAI: Bool { reader != .basic }

    /// Injected so tests can run without Apple Intelligence.
    var structureWithAI: @Sendable (String, Date?, Date?) async -> [ItineraryDay]? = { text, start, end in
        await OnDeviceItineraryAI.structure(text: text, tripStart: start, tripEnd: end)
    }
    /// The cloud reader, used only when this iPhone's model can't help (no Apple Intelligence, or the text is
    /// too long for it). Nil in demo mode and tests.
    var structureInCloud: (@Sendable (String) async -> [ItineraryDay]?)?
    /// Finds map pins for places before saving. Nil skips it (unit tests).
    var locatePlaces: (@Sendable ([ItineraryDay]) async -> [ItineraryDay])?
    private(set) var lastMerge: ItineraryValidator.MergeSummary?

    init(trip: Trip) {
        tripID = trip.id
        tripStart = trip.startDate
        tripEnd = trip.endDate
        tripName = trip.name
        timezone = trip.timezone
    }

    init(tripID: TripID, tripStart: Date?, tripEnd: Date?) {
        self.tripID = tripID
        self.tripStart = tripStart
        self.tripEnd = tripEnd
    }

    // MARK: Sources

    func importLink(session: URLSession = .shared) async {
        await run(String(localized: "Opening the doc…")) {
            let (url, text) = try await GoogleDocLink.fetchText(link: self.link, session: session)
            return (text, ItinerarySave.Source(kind: .googleDoc, ref: url.absoluteString.replacingOccurrences(of: "/export?format=txt", with: "/edit"), text: nil))
        }
    }

    func importPDF(at url: URL) async {
        await run(String(localized: "Reading the PDF…")) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let text = try await ItineraryTextExtractor.text(fromPDF: data)
            return (text, ItinerarySave.Source(kind: .pdf, ref: url.lastPathComponent, text: nil))
        }
    }

    func importImages(_ datas: [Data]) async {
        guard !datas.isEmpty else { return }
        await run(String(localized: "Reading your screenshots…")) {
            let text = try await ItineraryTextExtractor.text(fromImages: datas)
            let ref = datas.count == 1 ? String(localized: "1 image") : String(localized: "\(min(datas.count, ItineraryTextExtractor.maxImages)) images")
            return (text, ItinerarySave.Source(kind: .images, ref: ref, text: nil))
        }
    }

    func importPastedText() async {
        let text = pastedText
        await run(String(localized: "Reading your plan…")) { (text, ItinerarySave.Source(kind: .text, ref: nil, text: nil)) }
    }

    /// Starts an empty draft to type a plan by hand.
    func startBlank() {
        days = [ItineraryDay(date: tripStart.map(PostgresDate.day), title: nil, items: [])]
        source = nil
        warnings = []
        step = .review
    }

    private func run(_ label: String, _ load: @escaping () async throws -> (String, ItinerarySave.Source)) async {
        error = nil
        step = .working(label)
        do {
            let (text, base) = try await load()
            var source = base
            source.text = String(text.prefix(ItineraryLimits.maxSourceText))
            source.ref = source.ref.map { String($0.prefix(ItineraryLimits.maxSourceRef)) }
            let result = await structure(text)
            guard result.0.itemCount > 0 else { throw ItineraryImportError.nothingFound }
            days = result.0.days
            warnings = result.0.warnings
            reader = result.1
            self.source = source
            step = .review
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            step = .choose
        }
    }

    /// Runs the on-device model first, then (only if that gave nothing usable) the cloud reader, and the
    /// heuristic parser always. An AI result is kept only if it found at least most of what the heuristic
    /// did: it must never drop plans silently.
    func structure(_ text: String) async -> (ItineraryValidator.Result, Reader) {
        let heuristic = ItineraryValidator.validate(ItineraryTextParser(tripStart: tripStart, tripEnd: tripEnd).parse(text), tripStart: tripStart, tripEnd: tripEnd)
        func acceptable(_ generated: [ItineraryDay]?) -> ItineraryValidator.Result? {
            guard let generated else { return nil }
            let ai = ItineraryValidator.validate(generated, tripStart: tripStart, tripEnd: tripEnd)
            return ai.itemCount > 0 && ai.itemCount * 10 >= heuristic.itemCount * 7 ? ai : nil
        }
        if let ai = acceptable(await structureWithAI(text, tripStart, tripEnd)) { return (ai, .onDevice) }
        if let cloud = structureInCloud, let ai = acceptable(await cloud(text)) { return (ai, .cloud) }
        return (heuristic, .basic)
    }

    // MARK: Save

    var reviewedItemCount: Int { days.reduce(0) { $0 + $1.items.count } }

    /// What merging would do, for the save dialog ("3 new, 2 updated").
    func mergePreview(into existing: TripItinerary) -> ItineraryValidator.MergeSummary {
        ItineraryValidator.merge(ItineraryValidator.validate(days, tripStart: nil, tripEnd: nil).days, into: existing.days).summary
    }

    func save(_ mode: SaveMode, existing: TripItinerary, service: any ItineraryService) async throws -> TripItinerary {
        let reviewed = ItineraryValidator.validate(days, tripStart: nil, tripEnd: nil).days
        var merged = reviewed
        lastMerge = nil
        if mode == .merge {
            let result = ItineraryValidator.merge(reviewed, into: existing.days)
            merged = result.days
            lastMerge = result.summary
        }
        var checked = ItineraryValidator.validate(merged, tripStart: nil, tripEnd: nil).days
        if let locatePlaces { checked = await locatePlaces(checked) }
        return try await service.saveItinerary(ItinerarySave(tripID: tripID, days: checked, source: source), expectedRevision: existing.revision)
    }
}
