import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Structures itinerary text with Apple's on-device model (iOS 26 + Apple Intelligence), like
/// `OnDeviceReceiptAI`. Output is untrusted: it always goes through `ItineraryValidator` and review.
enum OnDeviceItineraryAI {
    /// The on-device model has a small context window; longer documents use the heuristic parser.
    static let maxCharacters = 6000

    static var isAvailable: Bool { OnDeviceReceiptAI.isAvailable }

    static func structure(text: String, tripStart: Date?, tripEnd: Date?) async -> [ItineraryDay]? {
        guard text.count <= maxCharacters else { return nil }
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), isAvailable { return await FoundationItineraryParser.parse(text: text, tripStart: tripStart, tripEnd: tripEnd) }
        #endif
        return nil
    }
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
@Generable
struct GeneratedItineraryItem {
    @Guide(description: "Start time as written, like 9:30 AM, or empty if none")
    var time: String
    @Guide(description: "What happens, short")
    var title: String
    @Guide(description: "Place or address if given, else empty")
    var place: String
    @Guide(description: "Extra details from the following lines, else empty")
    var notes: String
}

@available(iOS 26.0, *)
@Generable
struct GeneratedItineraryDay {
    @Guide(description: "The day's date as YYYY-MM-DD, or empty if the text gives none")
    var date: String
    @Guide(description: "The day's heading or theme, else empty")
    var title: String
    var items: [GeneratedItineraryItem]
}

@available(iOS 26.0, *)
@Generable
struct GeneratedItinerary {
    var days: [GeneratedItineraryDay]
}

@available(iOS 26.0, *)
enum FoundationItineraryParser {
    static func parse(text: String, tripStart: Date?, tripEnd: Date?) async -> [ItineraryDay]? {
        let range = [tripStart, tripEnd].compactMap { $0.map(PostgresDate.day) }.joined(separator: " to ")
        let session = LanguageModelSession(instructions: """
            You turn a travel itinerary into days and items, exactly as written. \
            \(range.isEmpty ? "" : "The trip runs \(range); use those years for dates without one. ")\
            Never invent days, times, places or activities that are not in the text.
            """)
        do {
            let response = try await session.respond(to: "Itinerary text:\n\(text)", generating: GeneratedItinerary.self)
            func value(_ text: String) -> String? { text.trimmingCharacters(in: .whitespaces).isEmpty ? nil : text }
            return response.content.days.map { day in
                ItineraryDay(date: value(day.date), title: value(day.title), items: day.items.map {
                    ItineraryItem(time: value($0.time), title: $0.title, place: value($0.place), notes: value($0.notes))
                })
            }
        } catch {
            Log.scan.notice("On-device itinerary model failed: \(String(describing: type(of: error)), privacy: .public)")
            return nil
        }
    }
}
#endif
