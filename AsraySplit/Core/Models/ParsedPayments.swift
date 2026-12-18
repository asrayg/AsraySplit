import Foundation

/// Response of the `parse-payments` Edge Function ("Record several payments"). Untrusted until the user
/// reviews it: every row is editable, and recording goes through the normal `record_settlement` path.
struct ParsedPayments: Codable, Equatable, Sendable {
    var items: [ParsedPayment]
    /// Lines the reader couldn't turn into a payment, as written.
    var unparsed: [String]
}

struct ParsedPayment: Codable, Equatable, Sendable {
    enum Confidence: String, Codable, Sendable { case high, low }

    var fromParticipantId: ParticipantID
    var toParticipantId: ParticipantID
    var amountMinor: Int64
    var currency: CurrencyCode
    var method: PaymentMethod
    var note: String?
    var sourceText: String
    var confidence: Confidence

    init(fromParticipantId: ParticipantID, toParticipantId: ParticipantID, amountMinor: Int64, currency: CurrencyCode,
         method: PaymentMethod, note: String? = nil, sourceText: String, confidence: Confidence = .high) {
        self.fromParticipantId = fromParticipantId
        self.toParticipantId = toParticipantId
        self.amountMinor = amountMinor
        self.currency = currency
        self.method = method
        self.note = note
        self.sourceText = sourceText
        self.confidence = confidence
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        fromParticipantId = try container.decode(ParticipantID.self, forKey: .fromParticipantId)
        toParticipantId = try container.decode(ParticipantID.self, forKey: .toParticipantId)
        amountMinor = try container.decode(Int64.self, forKey: .amountMinor)
        currency = try container.decode(CurrencyCode.self, forKey: .currency)
        // A method this app version doesn't know yet is still a payment; it just shows as "Other".
        method = (try? container.decode(PaymentMethod.self, forKey: .method)) ?? .other
        note = try container.decodeIfPresent(String.self, forKey: .note)
        sourceText = try container.decodeIfPresent(String.self, forKey: .sourceText) ?? ""
        confidence = (try? container.decode(Confidence.self, forKey: .confidence)) ?? .low
    }
}

/// The demo backend's reader: plain "X paid Y 40" lines, matched to the trip's people by name. Deterministic,
/// so demo mode and UI tests work without the network.
enum DemoPaymentParser {
    static func parse(_ text: String, trip: Trip, me: ParticipantID?) -> ParsedPayments {
        var items: [ParsedPayment] = []
        var unparsed: [String] = []
        let chunks = text.components(separatedBy: CharacterSet(charactersIn: "\n,;"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for chunk in chunks {
            if let item = parseLine(chunk, trip: trip, me: me) { items.append(item) } else { unparsed.append(chunk) }
        }
        return ParsedPayments(items: items, unparsed: unparsed)
    }

    private static let verbs = ["paid", "venmo'd", "venmoed", "venmod", "sent", "gave", "zelled", "paypaled", "paypal'd"]

    static func parseLine(_ line: String, trip: Trip, me: ParticipantID?) -> ParsedPayment? {
        let words = line.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: { $0 == " " || $0 == "\t" })
            .map(String.init)
        guard let verbIndex = words.firstIndex(where: { verbs.contains($0) }), verbIndex > 0, verbIndex + 1 < words.count else { return nil }
        guard let from = person(words[..<verbIndex].joined(separator: " "), trip: trip, me: me) else { return nil }
        // The receiver is the next word(s) up to "back" or the amount.
        var rest = Array(words[(verbIndex + 1)...])
        guard let amountIndex = rest.firstIndex(where: { amount(in: $0, currency: trip.baseCurrency) != nil }) else { return nil }
        let receiverWords = rest[..<amountIndex].filter { $0 != "back" }
        guard let to = person(receiverWords.joined(separator: " "), trip: trip, me: me), to != from,
              let minor = amount(in: rest[amountIndex], currency: trip.baseCurrency) else { return nil }
        rest = Array(rest[(amountIndex + 1)...])
        let joined = (words[verbIndex] + " " + rest.joined(separator: " "))
        let method: PaymentMethod = if joined.contains("venmo") { .venmo }
            else if joined.contains("paypal") { .paypal }
            else if joined.contains("zelle") || joined.contains("bank") { .bankTransfer }
            else if joined.contains("card") { .card }
            else { .cash }
        return ParsedPayment(fromParticipantId: from, toParticipantId: to, amountMinor: minor, currency: trip.baseCurrency,
                             method: method, sourceText: line)
    }

    private static func person(_ written: String, trip: Trip, me: ParticipantID?) -> ParticipantID? {
        let name = written.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["i", "me", "myself"].contains(name) { return me }
        let matches = trip.participants.filter {
            let full = $0.displayName.lowercased()
            return full == name || full.split(separator: " ").first.map(String.init) == name
        }
        return matches.count == 1 ? matches[0].id : nil
    }

    private static func amount(in word: String, currency: CurrencyCode) -> Int64? {
        let cleaned = word.trimmingCharacters(in: CharacterSet(charactersIn: "$€£¥.")).replacingOccurrences(of: ",", with: ".")
        guard !cleaned.isEmpty, cleaned.allSatisfy({ $0.isNumber || $0 == "." }),
              let decimal = Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX")),
              let money = try? Money(decimal: decimal, currency: currency), money.minorUnits > 0 else { return nil }
        return money.minorUnits
    }
}
