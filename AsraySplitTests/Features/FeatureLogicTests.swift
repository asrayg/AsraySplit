import XCTest
@testable import AsraySplit

final class DeepLinkTests: XCTestCase {
    let host = "asraysplit.app"

    func testParsesInviteLinks() {
        XCTAssertEqual(DeepLink.parse(URL(string: "https://asraysplit.app/join/abcDEF123_-xyz789abcDEF123_-xyz")!, inviteHost: host), .join(secret: "abcDEF123_-xyz789abcDEF123_-xyz"))
        XCTAssertEqual(DeepLink.parse(URL(string: "asraysplit://join/ABCD-EFGH")!, inviteHost: host), .join(secret: "ABCD-EFGH"))
        XCTAssertEqual(DeepLink.parse(URL(string: "https://asraysplit.app/join?code=ABCDEFGH")!, inviteHost: host), .join(secret: "ABCDEFGH"))
        XCTAssertNil(DeepLink.parse(URL(string: "https://evil.example/join/ABCDEFGH")!, inviteHost: host))
        XCTAssertNil(DeepLink.parse(URL(string: "asraysplit://join/ab")!, inviteHost: host))
        XCTAssertNil(DeepLink.parse(URL(string: "asraysplit://join/%3Cscript%3E")!, inviteHost: host))
    }

    func testParsesRecordLinks() {
        let trip = UUID(), expense = UUID()
        XCTAssertEqual(DeepLink.parse(DeepLink.url(for: .trip(trip))!, inviteHost: host), .trip(trip))
        XCTAssertEqual(DeepLink.parse(DeepLink.url(for: .expense(trip, expense))!, inviteHost: host), .expense(trip, expense))
        XCTAssertEqual(DeepLink.parse(DeepLink.url(for: .balances(trip))!, inviteHost: host), .balances(trip))
        XCTAssertNil(DeepLink.parse(URL(string: "asraysplit://trip/not-a-uuid")!, inviteHost: host))
        if case .authCallback = DeepLink.parse(URL(string: "asraysplit://auth-callback?code=1")!, inviteHost: host) {} else { XCTFail() }
    }

    func testNotificationRouting() {
        let trip = UUID(), entity = UUID()
        XCTAssertEqual(DeepLink.fromNotification(["trip_id": trip.uuidString, "kind": "expense_created", "entity_id": entity.uuidString]), .expense(trip, entity))
        XCTAssertEqual(DeepLink.fromNotification(["trip_id": trip.uuidString, "kind": "settlement_recorded"]), .balances(trip))
        XCTAssertEqual(DeepLink.fromNotification(["trip_id": trip.uuidString, "kind": "member_joined"]), .trip(trip))
        XCTAssertNil(DeepLink.fromNotification(["kind": "expense_created"]))
    }
}

func makeTrip(currency: CurrencyCode = .usd, names: [String] = ["Ana", "Ben", "Cy"]) -> Trip {
    let id = UUID()
    let people = names.enumerated().map { Participant(id: fixedIDs(names.count)[$0.offset], tripId: id, displayName: $0.element) }
    return Trip(id: id, ownerId: nil, name: "Test", emoji: "✈️", colorHex: "23C58A", startDate: nil, endDate: nil, timezone: "UTC",
                baseCurrency: currency, budgetMinor: nil, revision: 1, archivedAt: nil, createdAt: .now, updatedAt: .now, myRole: .owner,
                participants: people, members: [])
}

final class ExporterTests: XCTestCase {
    func testCSVReconcilesAndEscapes() throws {
        let trip = makeTrip()
        let ids = trip.participants.map(\.id)
        let payload = ExpensePayload(title: "Dinner, \"fancy\"", notes: "=SUM(A1)", category: .food, paymentMethod: .card, spentAt: .now, splitMethod: .equal,
                                     amountMinor: 1000, currency: .usd, payments: [.init(participantId: ids[0], amountMinor: 1000)],
                                     allocations: try SplitRule.equal(ids).allocate(total: 1000).map { .init(participantId: $0.key, amountMinor: $0.value) })
        let expense = try payload.optimisticExpense(tripID: trip.id, baseCurrency: .usd, revision: 1, createdBy: nil)
        let csv = TripExporter.csv(trip: trip, expenses: [expense], settlements: [])
        XCTAssertTrue(csv.contains("\"Dinner, \"\"fancy\"\"\""))
        XCTAssertTrue(csv.contains("'=SUM(A1)"))
        XCTAssertTrue(csv.contains(",10.00,USD,"))
        XCTAssertTrue(csv.contains(",3.34,3.33,3.33"))
        XCTAssertEqual(TripExporter.escape("-5.00"), "-5.00")
    }
}

final class ReceiptTextParserTests: XCTestCase {
    func testParsesSimpleReceipt() {
        let result = ReceiptTextParser.parse("CAFE MARGO\nTable 12\nLatte 5.50\n2 x Toast 8.00\nSubtotal 13.50\nTax 1.21\nTOTAL 14.71\nVISA 14.71", currency: .usd, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(result.merchant, "Cafe Margo")
        XCTAssertEqual(result.items.map(\.amountMinor), [550, 800])
        XCTAssertEqual(result.items.last?.quantity, 2)
        XCTAssertEqual(result.subtotalMinor, 1350)
        XCTAssertEqual(result.taxMinor, 121)
        XCTAssertEqual(result.totalMinor, 1471)
        XCTAssertTrue(ReceiptReconciler.isReconciled(result.totals))
        XCTAssertEqual(result.source, .onDevice)
    }

    func testParsesEuropeanAndZeroDecimalReceipts() {
        let eu = ReceiptTextParser.parse("Taberna\nBacalhau 18,50\nVinho 12,00\nIVA 3,50\nTotal 34,00", currency: .eur, locale: Locale(identifier: "pt_PT"))
        XCTAssertEqual(eu.items.map(\.amountMinor), [1850, 1200])
        XCTAssertEqual(eu.taxMinor, 350)
        XCTAssertEqual(eu.totalMinor, 3400)
        let jp = ReceiptTextParser.parse("ラーメン屋\nRamen ¥1,200\nGyoza ¥450\nTotal ¥1,650", currency: .jpy, locale: Locale(identifier: "ja_JP"))
        XCTAssertEqual(jp.items.map(\.amountMinor), [1200, 450])
        XCTAssertEqual(jp.totalMinor, 1650)
    }

    func testDiscountsAndServiceFees() {
        let result = ReceiptTextParser.parse("Shop\nShirt 40.00\nDiscount -5.00\nService charge 3.50\nTip 4.00\nTotal 42.50", currency: .usd, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(result.discountMinor, 500)
        XCTAssertEqual(result.serviceFeeMinor, 350)
        XCTAssertEqual(result.tipMinor, 400)
        XCTAssertTrue(ReceiptReconciler.isReconciled(result.totals))
    }
}

final class ScanValidationTests: XCTestCase {
    func testRejectsOutOfBoundsAIOutput() {
        XCTAssertThrowsError(try ScanResultValidator.decode(Data(#"{"items":[{"name":"x","amount_minor":-1}],"tax_minor":-5,"confidence":0.9}"#.utf8)))
        XCTAssertThrowsError(try ScanResultValidator.decode(Data(#"{"items": "nope"}"#.utf8)))
        XCTAssertThrowsError(try ScanResultValidator.decode(Data("not json".utf8)))
        let items = (0..<301).map { _ in #"{"name":"a","amount_minor":1}"# }.joined(separator: ",")
        XCTAssertThrowsError(try ScanResultValidator.decode(Data(#"{"items":[\#(items)],"confidence":1}"#.utf8)))
    }

    func testCleansValidOutput() throws {
        let result = try ScanResultValidator.decode(Data(#"{"merchant":"  Cafe  ","currency":"usd","items":[{"name":"","amount_minor":550,"confidence":3}],"subtotal_minor":550,"total_minor":550,"confidence":0.9,"purchased_at":"2099-01-01T00:00:00Z"}"#.utf8))
        XCTAssertEqual(result.merchant, "Cafe")
        XCTAssertEqual(result.currency, .usd)
        XCTAssertEqual(result.items.first?.confidence, 1)
        XCTAssertFalse(result.items.first?.name.isEmpty ?? true)
        XCTAssertNil(result.purchasedAt, "future dates are discarded")
    }
}

final class OutboxCoalescerTests: XCTestCase {
    private func op(_ kind: OutboxKind, entity: UUID, payload: String? = nil, revision: Int? = nil) -> OutboxOperation {
        OutboxOperation(tripID: UUID(), entityID: entity, kind: kind, payload: payload.map { Data($0.utf8) }, expectedRevision: revision, createdAt: .now, nextAttemptAt: .now)
    }

    func testMergeRules() {
        let entity = UUID()
        let create = op(.createExpense, entity: entity, payload: "v1")
        guard case .replace(_, let merged) = OutboxCoalescer.merge(existing: create, new: op(.updateExpense, entity: entity, payload: "v2", revision: 1)) else { return XCTFail() }
        XCTAssertEqual(merged.kind, .createExpense)
        XCTAssertEqual(merged.payload, Data("v2".utf8))

        XCTAssertEqual(OutboxCoalescer.merge(existing: create, new: op(.deleteExpense, entity: entity, revision: 1)), .cancel(existingID: create.id))

        let update = op(.updateExpense, entity: entity, payload: "a", revision: 4)
        guard case .replace(_, let updated) = OutboxCoalescer.merge(existing: update, new: op(.updateExpense, entity: entity, payload: "b", revision: 5)) else { return XCTFail() }
        XCTAssertEqual(updated.expectedRevision, 4, "keeps the revision the user started from")
        guard case .replace(_, let deleted) = OutboxCoalescer.merge(existing: update, new: op(.deleteExpense, entity: entity, revision: 5)) else { return XCTFail() }
        XCTAssertEqual(deleted.kind, .deleteExpense)
        XCTAssertEqual(deleted.expectedRevision, 4)
        XCTAssertEqual(deleted.payload, Data("a".utf8), "the edit rides along so undoing the delete keeps it")
        guard case .replace(_, let undone) = OutboxCoalescer.merge(existing: deleted, new: op(.restoreExpense, entity: entity, revision: 6)) else { return XCTFail() }
        XCTAssertEqual(undone.kind, .updateExpense, "edit → delete → undo sends the edit, not nothing")
        XCTAssertEqual(undone.payload, Data("a".utf8))
        XCTAssertEqual(undone.expectedRevision, 4)

        let new = op(.createExpense, entity: UUID())
        XCTAssertEqual(OutboxCoalescer.merge(existing: nil, new: new), .append(new))
    }

    /// The server may have committed a sent operation whose reply was lost, so later changes queue behind it.
    func testSentOperationsAreNeverRewritten() {
        let entity = UUID()
        var create = op(.createExpense, entity: entity, payload: "v1")
        create.attempts = 1
        let update = op(.updateExpense, entity: entity, payload: "v2", revision: 1)
        XCTAssertEqual(OutboxCoalescer.merge(existing: create, new: update), .append(update))
        let delete = op(.deleteExpense, entity: entity, revision: 1)
        XCTAssertEqual(OutboxCoalescer.merge(existing: create, new: delete), .append(delete))
        var settle = op(.recordSettlement, entity: entity, payload: "s")
        settle.attempts = 2
        let undo = op(.deleteSettlement, entity: entity, revision: 1)
        XCTAssertEqual(OutboxCoalescer.merge(existing: settle, new: undo), .append(undo))
    }

    /// Double-tapping Save queues one create; a changed second save becomes an edit if the first was already sent.
    func testRepeatedCreateIsOneCreate() {
        let entity = UUID()
        let create = op(.createExpense, entity: entity, payload: "v1")
        XCTAssertEqual(OutboxCoalescer.merge(existing: create, new: op(.createExpense, entity: entity, payload: "v1")), .replace(existingID: create.id, with: create))
        guard case .replace(_, let merged) = OutboxCoalescer.merge(existing: create, new: op(.createExpense, entity: entity, payload: "v2")) else { return XCTFail() }
        XCTAssertEqual(merged.payload, Data("v2".utf8))
        var sent = create
        sent.attempts = 1
        guard case .append(let update) = OutboxCoalescer.merge(existing: sent, new: op(.createExpense, entity: entity, payload: "v2")) else { return XCTFail() }
        XCTAssertEqual(update.kind, .updateExpense)
        XCTAssertEqual(update.expectedRevision, 1)
    }

    func testBackoffGrowsAndCaps() {
        XCTAssertLessThan(OutboxCoalescer.backoff(attempt: 1, jitter: 1), OutboxCoalescer.backoff(attempt: 3, jitter: 1))
        XCTAssertEqual(OutboxCoalescer.backoff(attempt: 30, jitter: 1), 300)
    }
}

@MainActor
final class ExpenseEditorModelTests: XCTestCase {
    func testEqualSplitPayload() throws {
        let trip = makeTrip()
        let model = ExpenseEditorModel(trip: trip, me: trip.participants[0].id)
        model.title = "Groceries"
        model.amountMinor = 1000
        XCTAssertTrue(model.canSave)
        let payload = try model.makePayload()
        XCTAssertEqual(payload.allocations.map(\.amountMinor).reduce(0, +), 1000)
        XCTAssertEqual(payload.payments.first?.participantId, trip.participants[0].id)
        XCTAssertNoThrow(try payload.validate(baseCurrency: .usd, participants: Set(trip.participants.map(\.id))))
    }

    func testValidationMessages() {
        let trip = makeTrip()
        let model = ExpenseEditorModel(trip: trip, me: trip.participants[0].id)
        XCTAssertNotNil(model.validationMessage)
        model.title = "Hotel"
        model.amountMinor = 30_000
        model.setSplitMethod(.exact)
        XCTAssertTrue(model.canSave, "switching seeds exact values from the equal split")
        model.exactValues[trip.participants[0].id] = 0
        XCTAssertFalse(model.canSave)
        XCTAssertNotNil(model.remainingExactMinor)
        model.setSplitMethod(.percentage)
        model.percentValues = [trip.participants[0].id: 50, trip.participants[1].id: 30, trip.participants[2].id: 20]
        XCTAssertTrue(model.canSave)
        model.setCurrency(.eur)
        XCTAssertFalse(model.canSave, "foreign currency needs a rate")
        model.exchangeRate = Decimal(string: "1.1")
        XCTAssertTrue(model.canSave)
        XCTAssertEqual(model.baseAmount?.minorUnits, 33_000)
    }

    func testEditingPreservesIdentity() throws {
        let trip = makeTrip()
        let ids = trip.participants.map(\.id)
        let original = try ExpensePayload(title: "Taxi", category: .transport, paymentMethod: .card, spentAt: .now, splitMethod: .shares, amountMinor: 900, currency: .usd,
                                          payments: [.init(participantId: ids[1], amountMinor: 900)],
                                          allocations: [.init(participantId: ids[0], amountMinor: 600, inputValue: 2), .init(participantId: ids[1], amountMinor: 300, inputValue: 1)])
            .optimisticExpense(tripID: trip.id, baseCurrency: .usd, revision: 3, createdBy: nil)
        let model = ExpenseEditorModel(trip: trip, editing: original, me: ids[0])
        XCTAssertEqual(model.splitMethod, .shares)
        XCTAssertEqual(model.shareValues[ids[0]], 2)
        model.amountMinor = 1200
        let payload = try model.makePayload()
        XCTAssertEqual(payload.id, original.id)
        XCTAssertEqual(payload.idempotencyKey, original.idempotencyKey)
        XCTAssertEqual(payload.allocations.first { $0.participantId == ids[0] }?.amountMinor, 800)
    }
}

@MainActor
final class ScanReviewModelTests: XCTestCase {
    func testItemizedPayloadReconciles() throws {
        let trip = makeTrip()
        let ids = trip.participants.map(\.id)
        let result = ReceiptScanResult(merchant: "Cafe", currency: .usd, items: [.init(name: "Latte", amountMinor: 550), .init(name: "Toast", amountMinor: 800)],
                                       subtotalMinor: 1350, taxMinor: 121, tipMinor: 200, totalMinor: 1671, confidence: 0.9, source: .ai)
        let model = ScanReviewModel(trip: trip, result: result, receiptID: UUID(), me: ids[0])
        XCTAssertEqual(model.unassignedLines.count, 2)
        XCTAssertNotNil(model.blockingIssue)
        model.toggle(ids[0], on: model.lines[0].id)
        model.assignAll(model.lines[1].id)
        XCTAssertNil(model.blockingIssue)
        let payload = try model.makePayload()
        XCTAssertEqual(payload.amountMinor, 1671)
        XCTAssertEqual(payload.splitMethod, .itemized)
        XCTAssertEqual(payload.allocations.map(\.amountMinor).reduce(0, +), 1671)
        XCTAssertEqual(payload.receiptIds.count, 1)
        XCTAssertNoThrow(try payload.validate(baseCurrency: .usd, participants: Set(ids)))
    }

    func testMissedTaxCanBeAddedFromShortfallAndLaterEdit() throws {
        let trip = makeTrip()
        let ids = trip.participants.map(\.id)
        // Scanner read the items but missed the tax line; printed total is $11.15.
        let result = ReceiptScanResult(merchant: "Bodega", currency: .usd, items: [.init(name: "Water", amountMinor: 400), .init(name: "Chips", amountMinor: 600)],
                                       totalMinor: 1115, confidence: 0.8, source: .onDevice)
        let model = ScanReviewModel(trip: trip, result: result, receiptID: UUID(), me: ids[0])
        XCTAssertEqual(model.shortfallMinor, 115)
        model.addShortfallAsTax()
        XCTAssertEqual(model.taxMinor, 115)
        XCTAssertNil(model.shortfallMinor)
        model.assignEveryoneToAll()
        XCTAssertNil(model.blockingIssue)
        let payload = try model.makePayload()
        XCTAssertEqual(payload.amountMinor, 1115)

        // Later: reopen the saved expense and add a tip; identity is preserved and totals re-split.
        let saved = try payload.optimisticExpense(tripID: trip.id, baseCurrency: .usd, revision: 1, createdBy: nil, now: .now)
        let edit = ScanReviewModel(trip: trip, editing: saved)
        XCTAssertEqual(edit.lines.count, 2)
        XCTAssertEqual(edit.taxMinor, 115)
        edit.tipMinor = 200
        let updated = try edit.makePayload()
        XCTAssertEqual(updated.id, payload.id)
        XCTAssertEqual(updated.idempotencyKey, payload.idempotencyKey)
        XCTAssertEqual(updated.amountMinor, 1315)
        XCTAssertEqual(updated.allocations.map(\.amountMinor).reduce(0, +), 1315)
    }

    func testPuertoRicoSalesTaxRoundsHalfUp() {
        let trip = makeTrip()
        let result = ReceiptScanResult(items: [.init(name: "A", amountMinor: 1000), .init(name: "B", amountMinor: 333)], confidence: 1, source: .manual)
        let model = ScanReviewModel(trip: trip, result: result, receiptID: nil, me: trip.participants[0].id)
        XCTAssertEqual(model.taxAmount(percent: ScanReviewModel.puertoRicoSalesTax), 153) // 13.33 × 11.5% = 1.53295
        model.applyTax(percent: ScanReviewModel.puertoRicoSalesTax)
        XCTAssertEqual(model.taxMinor, 153)
    }

    /// Edelweiss Bar & Grill, Luquillo (Clover receipt): add-on lines, $0.00 modifiers, a wrapped item name,
    /// four tax lines (one without the word "tax") plus a "Total Taxes" line.
    func testCloverReceiptTaxCountedOnceAndAddOnsMerged() throws {
        let lines = [
            "EDELWEISS BAR & GRILL", "MARGINAL LA MONSERRATE CARR 2 LOCAL", "38", "LUQUILLO, PR 00773", "787 365 0888",
            "ORDER: S-4 - SOMBRILLA", "Dine In", "Cashier: XIOMARA C.", "28-Nov-2026 5:19:03P",
            "3 Piña Colada $24.00", "Bacardí Blanco $9.00",
            "1 Mofongo Relleno de Pollo $21.95", "Criolla $0.00",
            "1 Arroz con Vegetales $17.95", "Papas Fritas $0.00",
            "1 Coke $3.00",
            "1 Mofongo Relleno de $23.95", "Churrasco", "Criolla $0.00",
            "1 Filete de Mero $22.95", "Arroz y Habichuelas $0.00", "Empanado $0.00",
            "Subtotal $122.80",
            "City tax 1% $0.33", "City Tax 1% $0.90", "Reduced 6% $5.39", "State Tax 10.5% $3.47",
            "Total Taxes $10.09", "Total $132.89",
        ]
        let result = ReceiptTextParser.parse(lines: lines, currency: .usd, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(result.taxMinor, 1009, "tax counted once")
        XCTAssertEqual(result.subtotalMinor, 12280)
        XCTAssertEqual(result.totalMinor, 13289)
        XCTAssertEqual(result.items.count, 6)
        XCTAssertEqual(result.items.reduce(0) { $0 + $1.amountMinor }, 12280)
        XCTAssertEqual(result.items.first?.amountMinor, 3300, "Bacardí add-on merged into the piña coladas")
        XCTAssertEqual(result.items.first?.quantity, 3)
        XCTAssertTrue(result.items.contains { $0.name.contains("Churrasco") }, "wrapped name joined")

        // Tax follows what each person had, not headcount.
        let trip = makeTrip()
        let ids = trip.participants.map(\.id)
        let model = ScanReviewModel(trip: trip, result: result, receiptID: nil, me: ids[0])
        XCTAssertNil(model.shortfallMinor)
        for index in model.lines.indices { model.lines[index].assignees = [ids[0]: 1] }
        model.lines[model.lines.count - 1].assignees = [ids[1]: 1]          // Filete de Mero $22.95 → person 2
        let shares = model.perPerson
        XCTAssertEqual(shares.values.reduce(0, +), 13289)
        // Person 2 had 22.95 of 122.80 → ~18.7% of the $10.09 tax ≈ $1.89, not half.
        XCTAssertEqual(shares[ids[1]], 2295 + 189)
    }

    func testSubtotalVariantsAreNotMistakenForTotal() {
        for label in ["Sub-Total", "SUB TOTAL", "Sub Ttl", "SUBTOTAL"] {
            let lines = ["Cafe", "Latte $5.50", "Toast $8.00", "\(label) $13.50", "Tax $1.21", "Total $14.71"]
            let result = ReceiptTextParser.parse(lines: lines, currency: .usd, locale: Locale(identifier: "en_US"))
            XCTAssertEqual(result.subtotalMinor, 1350, label)
            XCTAssertEqual(result.totalMinor, 1471, label)
            XCTAssertEqual(result.taxMinor, 121, label)
        }
    }

    func testUnlabeledSubtotalAmongTotalsIsRecovered() {
        let lines = ["Cafe", "Latte $5.50", "Toast $8.00", "Total Items $13.50", "Tax $1.21", "Total $14.71"]
        let result = ReceiptTextParser.parse(lines: lines, currency: .usd, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(result.subtotalMinor, 1350)
        XCTAssertEqual(result.totalMinor, 1471)
    }

    /// AI/nearby results that add a total-tax line to the tax lines are corrected from the printed totals.
    func testReconcileTaxFixesDoubleCountedTax() {
        let doubled = ReceiptScanResult(items: [.init(name: "A", amountMinor: 10000)], subtotalMinor: 10000, taxMinor: 2018,
                                        totalMinor: 11009, confidence: 0.8, source: .ai)
        XCTAssertEqual(ReceiptTextParser.reconcileTax(doubled).taxMinor, 1009)
    }

    func testDiscrepancyRequiresConfirmation() {
        let trip = makeTrip()
        let result = ReceiptScanResult(items: [.init(name: "A", amountMinor: 500)], totalMinor: 999, confidence: 0.5, source: .onDevice)
        let model = ScanReviewModel(trip: trip, result: result, receiptID: nil, me: trip.participants[0].id)
        model.assignAll(model.lines[0].id)
        XCTAssertNotNil(model.blockingIssue)
        model.acceptDiscrepancy = true
        XCTAssertNil(model.blockingIssue)
    }
}

final class InsightsTests: XCTestCase {
    func testInsightsAreDerivedFromFacts() {
        let trip = makeTrip()
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        let summary = TripSummary(tripId: trip.id, baseCurrency: .usd, budgetMinor: 10_000, totalSpentMinor: 12_000, expenseCount: 3,
                                  byCategory: [.init(category: .food, totalMinor: 9_000, count: 2), .init(category: .transport, totalMinor: 3_000, count: 1)],
                                  byDay: [.init(day: day, totalMinor: 4_000), .init(day: day.addingTimeInterval(86_400), totalMinor: 8_000)],
                                  byParticipant: [.init(participantId: trip.participants[0].id, consumedMinor: 4_000, paidMinor: 12_000)])
        let insights = TripInsights.make(summary: summary, trip: trip)
        XCTAssertTrue(insights.contains { $0.id == "top-category" && $0.text.contains("75%") })
        XCTAssertTrue(insights.contains { $0.id == "budget" && $0.text.contains("Over budget") })
        XCTAssertTrue(insights.contains { $0.id == "payer" && $0.text.contains("Ana") })
    }
}
