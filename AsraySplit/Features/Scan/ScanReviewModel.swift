import Foundation
import Observation

/// Editable receipt review: items, per-person assignment with weights, extras, reconciliation.
/// Converts the reviewed receipt into an itemized expense payload. AI output only pre-fills this.
@MainActor
@Observable
final class ScanReviewModel {
    struct Line: Identifiable, Equatable {
        var id = UUID()
        var name: String
        var quantity: Decimal = 1
        var amountMinor: Int64?
        var assignees: [ParticipantID: Decimal] = [:]
        var confidence: Double = 1
        var isLowConfidence: Bool { confidence < ReceiptScanResult.lowConfidenceThreshold }
    }

    let trip: Trip
    var merchant: String
    var spentAt: Date
    var currency: CurrencyCode
    var exchangeRate: Decimal?
    var category: ExpenseCategory = .food
    var payerID: ParticipantID?
    var lines: [Line]
    var subtotalMinor: Int64?
    var taxMinor: Int64?
    var serviceFeeMinor: Int64?
    var tipMinor: Int64?
    var discountMinor: Int64?
    var declaredTotalMinor: Int64?
    var receiptID: UUID?
    let source: ReceiptScanResult.Source
    let fieldConfidence: [String: Double]
    let overallConfidence: Double
    /// User acknowledged that the printed total differs and wants to save anyway.
    var acceptDiscrepancy = false
    /// Uber/Lyft ride metadata, when the receipt is a ride.
    let ride: RideDetails?
    /// Set when re-opening a saved receipt expense to fix it (e.g. add a missed tax).
    private(set) var editing: Expense?

    /// Puerto Rico sales tax (IVU): 10.5% state + 1% municipal.
    static let puertoRicoSalesTax: Decimal = 11.5

    /// Re-opens a saved itemized expense in the receipt editor.
    init(trip: Trip, editing expense: Expense) {
        self.trip = trip
        editing = expense
        merchant = expense.merchant ?? expense.title
        spentAt = expense.spentAt
        currency = expense.originalCurrency
        exchangeRate = expense.isForeignCurrency ? expense.exchangeRate : nil
        category = expense.category
        payerID = expense.payments.max { $0.amountMinor < $1.amountMinor }?.participantId
        lines = expense.items.map { item in
            Line(id: item.id, name: item.name, quantity: item.quantity, amountMinor: item.amountMinor,
                 assignees: Dictionary(item.assignees.map { ($0.participantId, $0.weight) }, uniquingKeysWith: +))
        }
        subtotalMinor = nil
        taxMinor = expense.taxMinor == 0 ? nil : expense.taxMinor
        serviceFeeMinor = expense.serviceFeeMinor == 0 ? nil : expense.serviceFeeMinor
        tipMinor = expense.tipMinor == 0 ? nil : expense.tipMinor
        discountMinor = expense.discountMinor == 0 ? nil : expense.discountMinor
        declaredTotalMinor = nil
        receiptID = expense.receiptIds.first
        source = .manual
        fieldConfidence = [:]
        overallConfidence = 1
        ride = nil
    }

    // MARK: Quick fixes

    /// How much the items + extras fall short of the printed total (usually a missed tax or tip line).
    var shortfallMinor: Int64? {
        guard let declared = declaredTotalMinor, declared > computedTotal, !lines.isEmpty else { return nil }
        return declared - computedTotal
    }

    func addShortfallAsTax() { if let gap = shortfallMinor { taxMinor = (taxMinor ?? 0) + gap } }
    func addShortfallAsTip() { if let gap = shortfallMinor { tipMinor = (tipMinor ?? 0) + gap } }

    /// Tax as a percent of the items, rounded half-up to the cent.
    func taxAmount(percent: Decimal) -> Int64 {
        var raw = Decimal(itemsSum) * percent / 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &raw, 0, .plain)
        return NSDecimalNumber(decimal: rounded).int64Value
    }

    func applyTax(percent: Decimal) { taxMinor = taxAmount(percent: percent) }

    /// Everyone on the trip shares every item equally.
    func assignEveryoneToAll() {
        let everyone = Dictionary(uniqueKeysWithValues: trip.activeParticipants.map { ($0.id, Decimal(1)) })
        for index in lines.indices { lines[index].assignees = everyone }
    }

    init(trip: Trip, result: ReceiptScanResult, receiptID: UUID?, me: ParticipantID?) {
        self.trip = trip
        merchant = result.merchant ?? ""
        spentAt = result.purchasedAt ?? .now
        currency = result.currency ?? trip.baseCurrency
        lines = result.items.map { Line(id: $0.id, name: $0.name, quantity: $0.quantity, amountMinor: $0.amountMinor, confidence: $0.confidence) }
        subtotalMinor = result.subtotalMinor
        taxMinor = result.taxMinor == 0 ? nil : result.taxMinor
        serviceFeeMinor = result.serviceFeeMinor == 0 ? nil : result.serviceFeeMinor
        tipMinor = result.tipMinor == 0 ? nil : result.tipMinor
        discountMinor = result.discountMinor == 0 ? nil : result.discountMinor
        declaredTotalMinor = result.totalMinor
        self.receiptID = receiptID
        source = result.source
        fieldConfidence = result.fieldConfidence
        overallConfidence = result.confidence
        payerID = me ?? trip.activeParticipants.first?.id
        ride = result.ride
        if result.ride != nil {
            // A ride is shared by everyone in the car: default to an equal split the user can trim.
            category = .transport
            let everyone = Dictionary(uniqueKeysWithValues: trip.activeParticipants.map { ($0.id, Decimal(1)) })
            for index in lines.indices { lines[index].assignees = everyone }
        }
    }

    /// Rides: pick who was in the car; the fare, fees and tip are split equally among them.
    func setRiders(_ riders: Set<ParticipantID>) {
        let weights = Dictionary(uniqueKeysWithValues: riders.map { ($0, Decimal(1)) })
        for index in lines.indices { lines[index].assignees = weights }
    }

    var riders: Set<ParticipantID> { Set(lines.first?.assignees.keys.map { $0 } ?? []) }

    var itemsSum: Int64 { lines.reduce(0) { $0 + ($1.amountMinor ?? 0) } }
    var extras: Int64 {
        let tax: Int64 = taxMinor ?? 0, fee: Int64 = serviceFeeMinor ?? 0, tip: Int64 = tipMinor ?? 0, discount: Int64 = discountMinor ?? 0
        return tax + fee + tip - discount
    }
    var computedTotal: Int64 { itemsSum + extras }

    var totals: ReceiptTotals {
        ReceiptTotals(itemsMinor: lines.map { $0.amountMinor ?? 0 }, subtotalMinor: subtotalMinor, taxMinor: taxMinor ?? 0,
                      serviceFeeMinor: serviceFeeMinor ?? 0, tipMinor: tipMinor ?? 0, discountMinor: discountMinor ?? 0, declaredTotalMinor: declaredTotalMinor)
    }

    var discrepancies: [ReceiptDiscrepancy] { ReceiptReconciler.discrepancies(totals) }
    var unassignedLines: [Line] { lines.filter { ($0.amountMinor ?? 0) != 0 && !$0.assignees.values.contains { $0 > 0 } } }
    var needsRate: Bool { currency != trip.baseCurrency }

    func toggle(_ participant: ParticipantID, on lineID: UUID) {
        guard let index = lines.firstIndex(where: { $0.id == lineID }) else { return }
        if lines[index].assignees[participant] != nil { lines[index].assignees[participant] = nil }
        else { lines[index].assignees[participant] = 1 }
    }

    func assignAll(_ lineID: UUID) {
        guard let index = lines.firstIndex(where: { $0.id == lineID }) else { return }
        lines[index].assignees = Dictionary(uniqueKeysWithValues: trip.activeParticipants.map { ($0.id, Decimal(1)) })
    }

    func assignUnassigned(to participant: ParticipantID) {
        for index in lines.indices where lines[index].assignees.isEmpty { lines[index].assignees[participant] = 1 }
    }

    var split: ItemizedSplit {
        ItemizedSplit(items: lines.map { .init(id: $0.id, amountMinor: $0.amountMinor ?? 0, assignees: $0.assignees) },
                      taxMinor: taxMinor ?? 0, serviceFeeMinor: serviceFeeMinor ?? 0, tipMinor: tipMinor ?? 0, discountMinor: discountMinor ?? 0)
    }

    var perPerson: [ParticipantID: Int64] { (try? split.allocate()) ?? [:] }

    var blockingIssue: String? {
        if lines.isEmpty { return String(localized: "Add at least one item.") }
        if lines.contains(where: { $0.amountMinor == nil }) { return String(localized: "Every item needs a price.") }
        if !unassignedLines.isEmpty { return String(localized: "Assign \(unassignedLines.count) item(s) to someone.") }
        if computedTotal == 0 { return String(localized: "The total can’t be zero.") }
        if [taxMinor, serviceFeeMinor, tipMinor, discountMinor].contains(where: { ($0 ?? 0) < 0 }) { return ReceiptDiscrepancy.negativeComponent.message }
        if payerID == nil { return String(localized: "Choose who paid.") }
        if needsRate && (exchangeRate ?? 0) <= 0 { return String(localized: "Add an exchange rate to \(trip.baseCurrency.rawValue).") }
        if !discrepancies.isEmpty && !acceptDiscrepancy { return String(localized: "Fix the totals or confirm the difference.") }
        do { _ = try split.allocate() } catch let error as SplitError { return error.userMessage } catch { return error.localizedDescription }
        return nil
    }

    func makePayload() throws -> ExpensePayload {
        if let issue = blockingIssue { throw AppError.validation(code: "receipt_review", message: issue) }
        guard let payerID else { throw AppError.validation(code: "payer_required", message: nil) }
        let shares = try split.allocate()
        let total = computedTotal
        let items = lines.map { line in
            ExpenseItem(id: line.id, name: line.name.isEmpty ? String(localized: "Item") : line.name, quantity: line.quantity, amountMinor: line.amountMinor ?? 0,
                        assignees: line.assignees.filter { $0.value > 0 }.sorted { $0.key.sortKey < $1.key.sortKey }.map { ItemAssignee(participantId: $0.key, weight: $0.value) })
        }
        let title: String
        if let ride {
            title = ride.dropoff.map { String(localized: "\(ride.provider.displayName) to \($0)") } ?? String(localized: "\(ride.provider.displayName) ride")
        } else {
            title = merchant.trimmingCharacters(in: .whitespaces).isEmpty ? String(localized: "Receipt") : merchant
        }
        var notes: String? = ride.map(\.summary)
        if !discrepancies.isEmpty, let declared = declaredTotalMinor {
            notes = [notes, String(localized: "Printed total \(Money(minorUnits: declared, currency: currency).formatted()) differs from items; saved as reviewed.")].compactMap { $0 }.joined(separator: "\n")
        }
        if let editing {
            // Keep the expense's identity, title, tags and notes; only the receipt contents change.
            return ExpensePayload(id: editing.id, idempotencyKey: editing.idempotencyKey, title: editing.title,
                                  merchant: merchant.isEmpty ? nil : merchant, notes: editing.notes, category: category, paymentMethod: editing.paymentMethod,
                                  spentAt: spentAt, splitMethod: .itemized, amountMinor: total, currency: currency,
                                  exchangeRate: needsRate ? exchangeRate : nil, rateProvider: needsRate ? (editing.rateProvider ?? "manual") : nil,
                                  rateDate: needsRate ? (editing.rateDate ?? spentAt) : nil,
                                  payments: [.init(participantId: payerID, amountMinor: total)],
                                  allocations: shares.sorted { $0.key.sortKey < $1.key.sortKey }.map { .init(participantId: $0.key, amountMinor: $0.value) },
                                  items: items, taxMinor: taxMinor, serviceFeeMinor: serviceFeeMinor, tipMinor: tipMinor, discountMinor: discountMinor,
                                  tags: editing.tags, receiptIds: editing.receiptIds)
        }
        return ExpensePayload(title: String(title.prefix(120)), merchant: merchant.isEmpty ? nil : merchant, notes: notes, category: category, paymentMethod: .card,
                              spentAt: spentAt, splitMethod: .itemized, amountMinor: total, currency: currency,
                              exchangeRate: needsRate ? exchangeRate : nil, rateProvider: needsRate ? "manual" : nil, rateDate: needsRate ? spentAt : nil,
                              payments: [.init(participantId: payerID, amountMinor: total)],
                              allocations: shares.sorted { $0.key.sortKey < $1.key.sortKey }.map { .init(participantId: $0.key, amountMinor: $0.value) },
                              items: items, taxMinor: taxMinor, serviceFeeMinor: serviceFeeMinor, tipMinor: tipMinor, discountMinor: discountMinor,
                              tags: ride.map { ["ride", $0.provider.rawValue] } ?? (source == .ai ? ["receipt", "scanned"] : ["receipt"]), receiptIds: receiptID.map { [$0] } ?? [])
    }
}
