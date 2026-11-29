import Foundation
import UIKit
import Vision

/// On-device OCR fallback (no network, no AI). Produces a low-confidence draft in exact minor units
/// that the user must review, exactly like an AI result.
enum ReceiptTextParser {
    /// Trailing amount on a line. Currencies with minor units require the fraction ("12" alone is
    /// usually a table number or quantity, not a price).
    private static func amountPattern(for currency: CurrencyCode) -> NSRegularExpression {
        let fraction = currency.fractionDigits == 0 ? "" : "[.,]\\d{\(currency.fractionDigits)}"
        return try! NSRegularExpression(pattern: "(-?\\(?[$€£¥₹]?\\s?\\d{1,3}(?:[.,\\s]?\\d{3})*\(fraction)\\)?)\\s*[A-Z]{0,3}\\s*$")
    }
    private static let quantityPattern = try! NSRegularExpression(pattern: #"^(\d{1,3})\s*[xX@]\s+"#)

    static func recognizeText(in image: UIImage) async throws -> [String] {
        guard let cgImage = image.cgImage else { throw ReceiptImageError.unreadable }
        return try await withCheckedThrowingContinuation { continuation in
            let request = VNRecognizeTextRequest { request, error in
                if let error { continuation.resume(throwing: error); return }
                let observations = (request.results as? [VNRecognizedTextObservation]) ?? []
                // Group observations into visual lines (same baseline), left to right.
                let sorted = observations.sorted { lhs, rhs in
                    abs(lhs.boundingBox.midY - rhs.boundingBox.midY) < 0.008 ? lhs.boundingBox.minX < rhs.boundingBox.minX : lhs.boundingBox.midY > rhs.boundingBox.midY
                }
                var lines: [(y: CGFloat, text: String)] = []
                for observation in sorted {
                    guard let text = observation.topCandidates(1).first?.string else { continue }
                    if let last = lines.last, abs(last.y - observation.boundingBox.midY) < 0.008 {
                        lines[lines.count - 1].text += " " + text
                    } else {
                        lines.append((observation.boundingBox.midY, text))
                    }
                }
                continuation.resume(returning: lines.map(\.text))
            }
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            DispatchQueue.global(qos: .userInitiated).async {
                do { try VNImageRequestHandler(cgImage: cgImage, orientation: .up).perform([request]) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    struct AmountLine: Equatable {
        var label: String
        /// Magnitude in minor units; see `negative`.
        var minor: Int64
        var negative: Bool
    }

    /// Splits "Booking Fee $2.75" into label + exact amount. Nil when the line has no trailing amount.
    static func amountLine(_ line: String, currency: CurrencyCode, locale: Locale = .current) -> AmountLine? {
        amountLine(line, pattern: amountPattern(for: currency), parser: MoneyParser(locale: locale), currency: currency)
    }

    private static func amountLine(_ line: String, pattern: NSRegularExpression, parser: MoneyParser, currency: CurrencyCode) -> AmountLine? {
        let range = NSRange(line.startIndex..., in: line)
        guard let match = pattern.firstMatch(in: line, range: range), let amountRange = Range(match.range(at: 1), in: line) else { return nil }
        var amountText = String(line[amountRange])
        let negative = amountText.contains("-") || amountText.contains("(") || amountText.contains("−")
        amountText = amountText.replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
            .replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "−", with: "")
        guard let money = try? parser.parse(amountText, currency: currency) else { return nil }
        var label = String(line[..<amountRange.lowerBound])
        // "−$2.00" puts the minus before the symbol, outside the match.
        let trimmedLabel = label.trimmingCharacters(in: .whitespaces)
        let leadingMinus = trimmedLabel.hasSuffix("-") || trimmedLabel.hasSuffix("−")
        label = label.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters).union(CharacterSet(charactersIn: "−")))
        return AmountLine(label: label, minor: money.minorUnits, negative: negative || leadingMinus)
    }

    static func scan(image: UIImage, currency: CurrencyCode, locale: Locale = .current) async throws -> ReceiptScanResult {
        parse(lines: try await recognizeText(in: image), currency: currency, locale: locale)
    }

    static func parse(_ text: String, currency: CurrencyCode, locale: Locale = .current) -> ReceiptScanResult {
        parse(lines: text.components(separatedBy: .newlines), currency: currency, locale: locale)
    }

    /// "3 Piña Colada" — quantity printed before the name (Clover, Toast, Square…).
    private static let leadingQuantityPattern = try! NSRegularExpression(pattern: #"^(\d{1,2})\s+(?=\p{L})"#)
    /// "Subtotal", "Sub-Total", "Sub Total", "SUB TTL", "Net amount".
    private static let subtotalPattern = try! NSRegularExpression(pattern: #"sub[\s\-_.]*(total|ttl|tot)\b|net amount"#)
    private static let paymentPattern = try! NSRegularExpression(pattern: #"\b(change|cash|visa|mastercard|amex|card|debit|credit|tarjeta|efectivo)\b"#)
    private static let percentPattern = try! NSRegularExpression(pattern: #"\d+(?:[.,]\d+)?\s*%"#)

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func parse(lines rawLines: [String], currency: CurrencyCode, locale: Locale = .current) -> ReceiptScanResult {
        let parser = MoneyParser(locale: locale)
        let lines = rawLines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var items: [ReceiptScanResult.Item] = []
        var subtotal: Int64?, taxLines: Int64 = 0, taxTotal: Int64?, tip: Int64 = 0, fee: Int64 = 0, discount: Int64 = 0
        var merchant: String?
        var totals: [Int64] = []
        let pattern = amountPattern(for: currency)

        // If most priced lines start with a quantity, lines without one are add-ons of the item above
        // ("Bacardí Blanco $9.00" under "3 Piña Colada $24.00").
        let pricedLabels = lines.compactMap { amountLine($0, pattern: pattern, parser: parser, currency: currency)?.label }
        let quantityLed = pricedLabels.filter { matches(leadingQuantityPattern, $0) }.count >= 2
        var seenSubtotal = false
        var lastWasItem = false

        for line in lines {
            guard let parsed = amountLine(line, pattern: pattern, parser: parser, currency: currency) else {
                let hasLetters = line.rangeOfCharacter(from: .letters) != nil
                if merchant == nil, hasLetters, line.count >= 3 { merchant = line.capitalized }
                // Item name wrapped onto a second line ("Mofongo Relleno de" / "Churrasco").
                else if lastWasItem, !seenSubtotal, hasLetters, line.rangeOfCharacter(from: .decimalDigits) == nil, line.count <= 30, !items.isEmpty {
                    items[items.count - 1].name += " " + line.capitalized
                }
                lastWasItem = false
                continue
            }
            let amount = parsed.minor, negative = parsed.negative
            var label = parsed.label
            let lower = label.lowercased()
            let isTaxWord = ["tax", "vat", "gst", "iva", "ivu", "mwst", "impuesto"].contains { lower.contains($0) }
            lastWasItem = false

            if matches(subtotalPattern, lower) { subtotal = amount; seenSubtotal = true }
            // "Total Taxes $10.09" sums the tax lines above it: count it once, never on top of them.
            else if isTaxWord && lower.contains("total") { taxTotal = amount }
            // "City tax 1%", "Reduced 6%", "State Tax 10.5%": tax breakdown lines.
            else if isTaxWord || (seenSubtotal && matches(percentPattern, lower) && !lower.contains("tip") && !lower.contains("discount")) { taxLines += amount }
            else if lower.contains("tip") || lower.contains("gratuity") || lower.contains("pourboire") || lower.contains("propina") { tip += amount }
            else if lower.contains("service") || lower.contains("fee") || lower.contains("cover") { fee += amount }
            else if lower.contains("discount") || lower.contains("coupon") || lower.contains("promo") || lower.contains("descuento") || negative { discount += amount }
            else if lower.contains("total") || lower.contains("amount due") || lower.contains("balance due") || lower == "due" { totals.append(amount) }
            // Whole words only: "Bacardí" must not read as a card payment.
            else if matches(paymentPattern, lower) { continue }
            else if seenSubtotal { continue }   // after the subtotal, unknown lines are not purchases
            else if !label.isEmpty, amount > 0 {
                let labelRange = NSRange(label.startIndex..., in: label)
                if quantityLed && !matches(leadingQuantityPattern, label) && !items.isEmpty {
                    // Priced add-on: belongs to the item above.
                    items[items.count - 1].amountMinor += amount
                    items[items.count - 1].name += " + " + label.capitalized
                    continue
                }
                var quantity = Decimal(1)
                if let q = quantityPattern.firstMatch(in: label, range: labelRange) ?? leadingQuantityPattern.firstMatch(in: label, range: labelRange),
                   let qRange = Range(q.range(at: 1), in: label), let value = Int(label[qRange]) {
                    quantity = Decimal(value)
                    label = String(label[label.index(label.startIndex, offsetBy: q.range.length)...])
                }
                items.append(.init(name: label.capitalized, quantity: quantity, amountMinor: amount, confidence: 0.5))
                lastWasItem = true
            }
            // $0.00 add-ons ("Criolla $0.00") are dropped by `amount > 0`.
        }

        let tax = taxTotal ?? taxLines
        let itemsSum = items.reduce(0) { $0 + $1.amountMinor }
        // Several "total" lines (e.g. an unlabeled subtotal, then the grand total): the grand total is the largest.
        var total = totals.max()
        if subtotal == nil, totals.count > 1, totals.contains(itemsSum), let grand = total, grand > itemsSum { subtotal = itemsSum }
        // Read in the wrong order or swapped by OCR: the subtotal can't exceed the total.
        if let sub = subtotal, let grand = total, sub > grand, discount == 0 { subtotal = grand; total = sub }
        let reconciles = (subtotal ?? itemsSum) == itemsSum && total.map { $0 == (subtotal ?? itemsSum) + tax + fee + tip - discount } ?? false
        let result = ReceiptScanResult(merchant: merchant, purchasedAt: nil, currency: currency, items: items, subtotalMinor: subtotal,
                                       taxMinor: tax, serviceFeeMinor: fee, tipMinor: tip, discountMinor: discount, totalMinor: total,
                                       confidence: items.isEmpty ? 0.2 : (reconciles ? 0.65 : 0.4), fieldConfidence: ["merchant": 0.4],
                                       source: .onDevice, model: "vision")
        return reconcileTax(result)
    }

    /// Safety net for every reader (regex, on-device AI, nearby phone): when the printed subtotal matches the
    /// items and a printed total exists, tax is exactly total − subtotal − fees − tip + discount. This stops
    /// tax being counted twice (e.g. tax lines plus a "Total Taxes" line) or missed.
    static func reconcileTax(_ result: ReceiptScanResult) -> ReceiptScanResult {
        guard let total = result.totalMinor, let subtotal = result.subtotalMinor else { return result }
        let itemsSum = result.items.reduce(Int64(0)) { $0 + $1.amountMinor }
        guard itemsSum == subtotal else { return result }
        let implied = total - subtotal - result.serviceFeeMinor - result.tipMinor + result.discountMinor
        guard implied >= 0, implied != result.taxMinor, implied <= subtotal / 2 else { return result }
        var fixed = result
        fixed.taxMinor = implied
        return fixed
    }
}
