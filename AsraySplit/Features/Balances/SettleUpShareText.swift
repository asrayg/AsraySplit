import Foundation

/// Plain-text "who pays whom" for the share sheet (group chat, Messages, WhatsApp). Pure, so it's unit tested.
enum SettleUpShareText {
    /// Opens the trip's balances in the app (universal link), or the website if the app isn't installed.
    static func tripLink(tripID: TripID, host: String) -> URL? {
        URL(string: "https://\(host)/trip/\(tripID.sortKey)/balances")
    }

    /// Every suggested payment: "Maya → Sam €42.10".
    static func summary(trip: Trip, transfers: [SuggestedTransfer], link: URL?, locale: Locale = .current) -> String {
        guard !transfers.isEmpty else {
            return lines([String(localized: "\(title(trip)): everyone is settled up 🎉"), link.map(linkLine)])
        }
        let header = String(localized: "💸 Settle up for \(title(trip))")
        return lines([header] + transfers.map { line($0, trip: trip, locale: locale) } + [link.map { "\n" + linkLine($0) }])
    }

    /// Only the caller's own payments, both directions: what they owe first, then what they're owed.
    static func mine(trip: Trip, me: ParticipantID, transfers: [SuggestedTransfer], link: URL?, locale: Locale = .current) -> String? {
        let owe = transfers.filter { $0.from == me }.sorted { $0.amountMinor > $1.amountMinor }
        let owed = transfers.filter { $0.to == me }.sorted { $0.amountMinor > $1.amountMinor }
        guard !owe.isEmpty || !owed.isEmpty else { return nil }
        let header = String(localized: "💸 Settling up for \(title(trip))")
        return lines([header] + (owe + owed).map { line($0, trip: trip, locale: locale) } + [link.map { "\n" + linkLine($0) }])
    }

    static func line(_ transfer: SuggestedTransfer, trip: Trip, locale: Locale = .current) -> String {
        let amount = Money(minorUnits: transfer.amountMinor, currency: trip.baseCurrency).formatted(locale: locale)
        return "\(trip.name(of: transfer.from)) → \(trip.name(of: transfer.to)) \(amount)"
    }

    /// "Lisbon 🇵🇹", or just "Lisbon" when the trip has no emoji.
    private static func title(_ trip: Trip) -> String {
        trip.emoji.isEmpty ? trip.name : "\(trip.name) \(trip.emoji)"
    }

    private static func linkLine(_ url: URL) -> String { String(localized: "Open in AsraySplit: \(url.absoluteString)") }

    private static func lines(_ parts: [String?]) -> String {
        parts.compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
