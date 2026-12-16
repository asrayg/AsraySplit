import Foundation
import UniformTypeIdentifiers

/// Drives "Import itinerary": source → text → parsed draft → review → save (append or replace).
@MainActor
@Observable
final class ItineraryImportModel {
    enum Step: Equatable { case choose, working(String), review }
    enum SaveMode { case append, replace }

    let tripID: TripID
    let tripStart: Date?
    let tripEnd: Date?
    var step: Step = .choose
    var link = ""
    var pastedText = ""
    var error: String?
    var days: [ItineraryDay] = []
    var warnings: [String] = []
    private(set) var source: ItinerarySave.Source?
    private(set) var usedAI = false

    /// Injected so tests can run without Apple Intelligence.
    var structureWithAI: @Sendable (String, Date?, Date?) async -> [ItineraryDay]? = { text, start, end in
        await OnDeviceItineraryAI.structure(text: text, tripStart: start, tripEnd: end)
    }

    init(trip: Trip) {
        tripID = trip.id
        tripStart = trip.startDate
        tripEnd = trip.endDate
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
            usedAI = result.1
            self.source = source
            step = .review
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            step = .choose
        }
    }

    /// Runs the on-device model when available and the heuristic parser always; keeps the AI result
    /// only if it found at least most of what the heuristic did (it must never drop plans silently).
    func structure(_ text: String) async -> (ItineraryValidator.Result, Bool) {
        let heuristic = ItineraryValidator.validate(ItineraryTextParser(tripStart: tripStart, tripEnd: tripEnd).parse(text), tripStart: tripStart, tripEnd: tripEnd)
        if let generated = await structureWithAI(text, tripStart, tripEnd) {
            let ai = ItineraryValidator.validate(generated, tripStart: tripStart, tripEnd: tripEnd)
            if ai.itemCount > 0, ai.itemCount * 10 >= heuristic.itemCount * 7 { return (ai, true) }
        }
        return (heuristic, false)
    }

    // MARK: Save

    var reviewedItemCount: Int { days.reduce(0) { $0 + $1.items.count } }

    func save(_ mode: SaveMode, existing: TripItinerary, service: any ItineraryService) async throws -> TripItinerary {
        let merged = mode == .append ? ItineraryValidator.append(days, to: existing.days) : days
        let checked = ItineraryValidator.validate(merged, tripStart: nil, tripEnd: nil)
        return try await service.saveItinerary(ItinerarySave(tripID: tripID, days: checked.days, source: source), expectedRevision: existing.revision)
    }
}
