import Foundation

/// Drives "Record several payments": notes (typed or dictated) → AI reader → editable review → record each
/// approved row through the normal settlement path. Each row keeps its own settlement id and idempotency key
/// from the moment it's read, so retrying after a partial failure never records anything twice.
@MainActor
@Observable
final class BatchPaymentsModel {
    enum Step: Equatable { case compose, reading, review }

    struct Row: Identifiable, Equatable {
        enum Status: Equatable { case pending, recording, recorded, failed(String) }

        /// Also the settlement id.
        let id: UUID
        let idempotencyKey: UUID
        /// Fixed when the row is read, so a retry sends exactly the same payload under the same key.
        let settledAt: Date
        var from: ParticipantID?
        var to: ParticipantID?
        var amountMinor: Int64?
        var method: PaymentMethod
        var note: String
        var sourceText: String
        /// The reader wasn't sure (fuzzy name, unclear amount): highlighted until the user edits the row.
        var needsCheck: Bool
        /// Set when the text gave another currency than the trip's: the amount must be re-entered.
        var writtenAmount: String?
        var status: Status = .pending

        init(id: UUID = UUID(), idempotencyKey: UUID = UUID(), settledAt: Date = Date(), from: ParticipantID?, to: ParticipantID?, amountMinor: Int64?,
             method: PaymentMethod = .cash, note: String = "", sourceText: String = "", needsCheck: Bool = false, writtenAmount: String? = nil) {
            self.id = id
            self.idempotencyKey = idempotencyKey
            self.settledAt = settledAt
            self.from = from
            self.to = to
            self.amountMinor = amountMinor
            self.method = method
            self.note = note
            self.sourceText = sourceText
            self.needsCheck = needsCheck
            self.writtenAmount = writtenAmount
        }

        var isRecorded: Bool { status == .recorded }

        /// What's missing before this row can be recorded, or nil.
        var problem: String? {
            if from == nil { return String(localized: "Choose who paid") }
            if to == nil { return String(localized: "Choose who got the money") }
            if from == to { return String(localized: "Pick two different people") }
            if let writtenAmount, amountMinor == nil { return String(localized: "Written as \(writtenAmount). Enter it in the trip’s currency.") }
            if (amountMinor ?? 0) <= 0 { return String(localized: "Enter an amount") }
            return nil
        }
    }

    let tripID: TripID
    let baseCurrency: CurrencyCode
    var text = ""
    private(set) var step: Step = .compose
    var rows: [Row] = []
    private(set) var unparsed: [String] = []
    var error: AppError?
    private(set) var isRecording = false
    private(set) var recordedThisRun = 0

    private let parse: @Sendable (String) async throws -> ParsedPayments
    private let record: (SettlementPayload) async throws -> Void
    private let clock: () -> Date

    init(tripID: TripID, baseCurrency: CurrencyCode,
         parse: @escaping @Sendable (String) async throws -> ParsedPayments,
         record: @escaping (SettlementPayload) async throws -> Void,
         clock: @escaping () -> Date = Date.init) {
        self.tripID = tripID
        self.baseCurrency = baseCurrency
        self.parse = parse
        self.record = record
        self.clock = clock
    }

    var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canRead: Bool { trimmedText.count >= 3 && trimmedText.count <= PaymentTextLimits.maxText && step != .reading }
    /// Rows still to record (a retry skips the ones already recorded).
    var remaining: [Row] { rows.filter { !$0.isRecorded } }
    var canRecord: Bool { !isRecording && !remaining.isEmpty && remaining.allSatisfy { $0.problem == nil } }
    var failedCount: Int { rows.filter { if case .failed = $0.status { true } else { false } }.count }

    // MARK: Reading

    func read() async {
        guard canRead else { return }
        error = nil
        step = .reading
        do {
            let result = try await parse(trimmedText)
            // Keep rows already recorded from an earlier pass so they aren't offered again.
            rows = rows.filter(\.isRecorded) + result.items.map(row(from:))
            unparsed = result.unparsed
            step = .review
        } catch {
            self.error = error.asAppError
            step = .compose
        }
    }

    func row(from item: ParsedPayment) -> Row {
        let sameCurrency = item.currency == baseCurrency
        return Row(settledAt: clock(), from: item.fromParticipantId, to: item.toParticipantId,
                   amountMinor: sameCurrency ? item.amountMinor : nil,
                   method: item.method, note: item.note ?? "", sourceText: item.sourceText,
                   needsCheck: item.confidence == .low || !sameCurrency,
                   writtenAmount: sameCurrency ? nil : Money(minorUnits: item.amountMinor, currency: item.currency).formatted())
    }

    /// Back to the text to fix lines that couldn't be read. Rows already reviewed are replaced on the next read.
    func editText() {
        error = nil
        step = .compose
    }

    func addRow() {
        rows.append(Row(settledAt: clock(), from: nil, to: nil, amountMinor: nil, needsCheck: true))
    }

    func delete(_ id: Row.ID) {
        rows.removeAll { $0.id == id && !$0.isRecorded }
    }

    /// Editing a row means the user looked at it.
    func markChecked(_ id: Row.ID) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].needsCheck = false
        if case .failed = rows[index].status { rows[index].status = .pending }
    }

    // MARK: Recording

    /// Records every remaining row in order. Returns true when all rows are recorded.
    @discardableResult
    func recordAll() async -> Bool {
        guard canRecord else { return false }
        isRecording = true
        recordedThisRun = 0
        error = nil
        defer { isRecording = false }
        for row in remaining {
            guard let index = rows.firstIndex(where: { $0.id == row.id }),
                  let from = row.from, let to = row.to, let amount = row.amountMinor else { continue }
            rows[index].status = .recording
            let note = row.note.trimmingCharacters(in: .whitespacesAndNewlines)
            let payload = SettlementPayload(id: row.id, idempotencyKey: row.idempotencyKey, fromParticipantId: from, toParticipantId: to,
                                            amountMinor: amount, currency: baseCurrency, method: row.method, reference: nil,
                                            note: note.isEmpty ? nil : String(note.prefix(500)), settledAt: row.settledAt)
            do {
                try await record(payload)
                rows[index].status = .recorded
                recordedThisRun += 1
            } catch {
                rows[index].status = .failed(error.asAppError.message)
            }
        }
        let failed = failedCount
        if failed > 0 {
            error = .validation(code: "batch_partial", message: String(localized: "\(failed) of \(rows.count) payments weren’t recorded. Check them and tap Record again; nothing is recorded twice."))
        }
        return failed == 0 && remaining.isEmpty
    }
}
