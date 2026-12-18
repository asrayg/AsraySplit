import XCTest
@testable import AsraySplit

final class SettleUpShareTextTests: XCTestCase {
    let locale = Locale(identifier: "en_US")

    func testSummaryListsEveryPaymentWithTheLink() {
        var trip = makeTrip(currency: .eur, names: ["Maya", "Sam", "Jordan"])
        trip.name = "Lisbon"
        trip.emoji = "🇵🇹"
        let ids = trip.participants.map(\.id)
        let link = SettleUpShareText.tripLink(tripID: trip.id, host: "asraysplit.asraygopa.com")
        XCTAssertEqual(link?.absoluteString, "https://asraysplit.asraygopa.com/trip/\(trip.id.sortKey)/balances")
        let text = SettleUpShareText.summary(trip: trip, transfers: [
            SuggestedTransfer(from: ids[0], to: ids[1], amountMinor: 4210),
            SuggestedTransfer(from: ids[2], to: ids[1], amountMinor: 1000),
        ], link: link, locale: locale)
        XCTAssertEqual(text, """
        💸 Settle up for Lisbon 🇵🇹
        Maya → Sam €42.10
        Jordan → Sam €10.00

        Open in AsraySplit: \(link!.absoluteString)
        """)
    }

    func testSettledTripSaysSo() {
        var trip = makeTrip(currency: .usd)
        trip.name = "Tahoe"
        trip.emoji = ""
        XCTAssertEqual(SettleUpShareText.summary(trip: trip, transfers: [], link: nil, locale: locale), "Tahoe: everyone is settled up 🎉")
    }

    func testMineOnlyHasMyLines() {
        let trip = makeTrip(currency: .usd, names: ["Ana", "Ben", "Cy"])
        let ids = trip.participants.map(\.id)
        let transfers = [
            SuggestedTransfer(from: ids[1], to: ids[0], amountMinor: 500),
            SuggestedTransfer(from: ids[0], to: ids[2], amountMinor: 1250),
            SuggestedTransfer(from: ids[1], to: ids[2], amountMinor: 999),
        ]
        let text = SettleUpShareText.mine(trip: trip, me: ids[0], transfers: transfers, link: nil, locale: locale)
        XCTAssertEqual(text, "💸 Settling up for Test ✈️\nAna → Cy $12.50\nBen → Ana $5.00")
        XCTAssertNil(SettleUpShareText.mine(trip: trip, me: ids[0], transfers: [transfers[2]], link: nil, locale: locale))
    }

    func testJPYHasNoDecimals() {
        let trip = makeTrip(currency: "JPY", names: ["Ana", "Ben"])
        let ids = trip.participants.map(\.id)
        XCTAssertEqual(SettleUpShareText.line(SuggestedTransfer(from: ids[0], to: ids[1], amountMinor: 1500), trip: trip, locale: locale), "Ana → Ben ¥1,500")
    }

    func testReminderPushOpensBalances() {
        let trip = UUID()
        XCTAssertEqual(DeepLink.fromNotification(["trip_id": trip.uuidString, "kind": "payment_reminder"]), .balances(trip))
    }
}

final class ParsedPaymentsTests: XCTestCase {
    func testDecodesTheFunctionContract() throws {
        let from = UUID(), to = UUID()
        let json = """
        {"items":[{"from_participant_id":"\(from.uuidString.lowercased())","to_participant_id":"\(to.uuidString.lowercased())",
          "amount_minor":4000,"currency":"EUR","method":"bank_transfer","note":null,"source_text":"maya zelled sam 40","confidence":"low"},
          {"from_participant_id":"\(to.uuidString.lowercased())","to_participant_id":"\(from.uuidString.lowercased())",
          "amount_minor":250,"currency":"EUR","method":"crypto","note":"tapas","source_text":"x","confidence":"high"}],
         "unparsed":["thanks all"]}
        """
        let parsed = try JSONCoding.decoder.decode(ParsedPayments.self, from: Data(json.utf8))
        XCTAssertEqual(parsed.items.count, 2)
        XCTAssertEqual(parsed.items[0].fromParticipantId, from)
        XCTAssertEqual(parsed.items[0].amountMinor, 4000)
        XCTAssertEqual(parsed.items[0].method, .bankTransfer)
        XCTAssertEqual(parsed.items[0].confidence, .low)
        XCTAssertEqual(parsed.items[1].method, .other, "unknown methods fall back to Other")
        XCTAssertEqual(parsed.items[1].note, "tapas")
        XCTAssertEqual(parsed.unparsed, ["thanks all"])
    }

    func testDemoParserReadsSimpleLines() {
        let trip = makeTrip(currency: .usd, names: ["Maya", "Sam", "Jordan Lee"])
        let ids = trip.participants.map(\.id)
        let result = DemoPaymentParser.parse("Maya venmo'd Sam 40, jordan paid me back 25.50 cash\nthanks all; Sam paid Sam 5", trip: trip, me: ids[1])
        XCTAssertEqual(result.items, [
            ParsedPayment(fromParticipantId: ids[0], toParticipantId: ids[1], amountMinor: 4000, currency: .usd, method: .venmo, sourceText: "Maya venmo'd Sam 40"),
            ParsedPayment(fromParticipantId: ids[2], toParticipantId: ids[1], amountMinor: 2550, currency: .usd, method: .cash, sourceText: "jordan paid me back 25.50 cash"),
        ])
        XCTAssertEqual(result.unparsed, ["thanks all", "Sam paid Sam 5"])
    }
}

@MainActor
final class BatchPaymentsModelTests: XCTestCase {
    let trip = makeTrip(currency: .eur, names: ["Maya", "Sam", "Jordan"])
    var ids: [ParticipantID] { trip.participants.map(\.id) }

    private func model(parsed: ParsedPayments, record: @escaping (SettlementPayload) async throws -> Void) -> BatchPaymentsModel {
        let model = BatchPaymentsModel(tripID: trip.id, baseCurrency: .eur, parse: { _ in parsed }, record: record,
                                       clock: { Date(timeIntervalSince1970: 1_800_000_000) })
        model.text = "maya paid sam 40"
        return model
    }

    func testReadShowsRowsForReviewAndFlagsWhatNeedsChecking() async {
        let parsed = ParsedPayments(items: [
            ParsedPayment(fromParticipantId: ids[0], toParticipantId: ids[1], amountMinor: 4000, currency: .eur, method: .venmo, sourceText: "a"),
            ParsedPayment(fromParticipantId: ids[2], toParticipantId: ids[1], amountMinor: 2500, currency: .eur, method: .cash, sourceText: "b", confidence: .low),
            ParsedPayment(fromParticipantId: ids[2], toParticipantId: ids[0], amountMinor: 1000, currency: .usd, method: .cash, sourceText: "c"),
        ], unparsed: ["thanks all"])
        let model = model(parsed: parsed) { _ in }
        await model.read()
        XCTAssertEqual(model.step, .review)
        XCTAssertEqual(model.rows.count, 3)
        XCTAssertEqual(model.unparsed, ["thanks all"])
        XCTAssertFalse(model.rows[0].needsCheck)
        XCTAssertTrue(model.rows[1].needsCheck, "low confidence is highlighted")
        XCTAssertTrue(model.rows[2].needsCheck)
        XCTAssertNil(model.rows[2].amountMinor, "another currency must be re-entered in the trip's")
        XCTAssertNotNil(model.rows[2].problem)
        XCTAssertFalse(model.canRecord)

        model.rows[2].amountMinor = 920
        model.markChecked(model.rows[2].id)
        XCTAssertFalse(model.rows[2].needsCheck)
        XCTAssertTrue(model.canRecord)
    }

    func testEditingAndDeletingRows() async {
        let parsed = ParsedPayments(items: [
            ParsedPayment(fromParticipantId: ids[0], toParticipantId: ids[1], amountMinor: 4000, currency: .eur, method: .venmo, sourceText: "a"),
            ParsedPayment(fromParticipantId: ids[1], toParticipantId: ids[2], amountMinor: 100, currency: .eur, method: .cash, sourceText: "b"),
        ], unparsed: [])
        var recorded: [SettlementPayload] = []
        let model = model(parsed: parsed) { recorded.append($0) }
        await model.read()
        model.rows[0].to = ids[0]
        XCTAssertEqual(model.rows[0].problem, String(localized: "Pick two different people"))
        XCTAssertFalse(model.canRecord)
        model.rows[0].to = ids[2]
        model.rows[0].note = "  dinner "
        model.delete(model.rows[1].id)
        let done = await model.recordAll()
        XCTAssertTrue(done)
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded[0].toParticipantId, ids[2])
        XCTAssertEqual(recorded[0].note, "dinner")
        XCTAssertEqual(recorded[0].currency, .eur)
        XCTAssertEqual(recorded[0].settledAt, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(model.recordedThisRun, 1)
    }

    func testPartialFailureRetriesOnlyWhatFailedWithTheSameKeys() async {
        let parsed = ParsedPayments(items: (1...3).map {
            ParsedPayment(fromParticipantId: ids[0], toParticipantId: ids[1], amountMinor: Int64($0 * 100), currency: .eur, method: .cash, sourceText: "\($0)")
        }, unparsed: [])
        var attempts: [SettlementPayload] = []
        var failSecond = true
        let model = model(parsed: parsed) { payload in
            attempts.append(payload)
            if payload.amountMinor == 200 && failSecond { throw AppError.offline }
        }
        await model.read()
        let first = await model.recordAll()
        XCTAssertFalse(first)
        XCTAssertEqual(model.failedCount, 1)
        XCTAssertNotNil(model.error)
        XCTAssertEqual(model.remaining.count, 1)
        XCTAssertEqual(model.rows.filter(\.isRecorded).count, 2)
        XCTAssertTrue(model.canRecord, "a failed row can be retried as is")

        failSecond = false
        let second = await model.recordAll()
        XCTAssertTrue(second)
        XCTAssertNil(model.error)
        XCTAssertEqual(attempts.count, 4, "only the failed payment is sent again")
        let retried = attempts.filter { $0.amountMinor == 200 }
        XCTAssertEqual(retried.count, 2)
        XCTAssertEqual(retried[0].id, retried[1].id)
        XCTAssertEqual(retried[0].idempotencyKey, retried[1].idempotencyKey, "retries reuse the idempotency key")
        XCTAssertEqual(Set(attempts.map(\.idempotencyKey)).count, 3)
    }

    func testRetrySendsTheIdenticalPayloadEvenLater() async {
        let parsed = ParsedPayments(items: [
            ParsedPayment(fromParticipantId: ids[0], toParticipantId: ids[1], amountMinor: 4000, currency: .eur, method: .venmo, sourceText: "a"),
        ], unparsed: [])
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var attempts: [SettlementPayload] = []
        var fail = true
        let model = BatchPaymentsModel(tripID: trip.id, baseCurrency: .eur, parse: { _ in parsed }, record: { payload in
            attempts.append(payload)
            if fail { throw AppError.server(message: nil) }
        }, clock: { now })
        model.text = "maya paid sam 40"
        await model.read()
        _ = await model.recordAll()
        now = now.addingTimeInterval(600)
        fail = false
        let done = await model.recordAll()
        XCTAssertTrue(done)
        XCTAssertEqual(attempts.count, 2)
        XCTAssertEqual(attempts[0], attempts[1], "same key, same payload: the server treats the retry as a replay")
        XCTAssertEqual(attempts[1].settledAt, Date(timeIntervalSince1970: 1_800_000_000))
    }

    func testReadErrorsStayOnTheText() async {
        let model = BatchPaymentsModel(tripID: trip.id, baseCurrency: .eur, parse: { _ in throw AppError.rateLimited(message: nil) }, record: { _ in })
        model.text = "maya paid sam 40"
        await model.read()
        XCTAssertEqual(model.step, .compose)
        XCTAssertEqual(model.error, .rateLimited(message: nil))
        model.text = "hi"
        XCTAssertFalse(model.canRead)
        model.text = String(repeating: "x", count: PaymentTextLimits.maxText + 1)
        XCTAssertFalse(model.canRead)
    }

    func testDemoBackendParsesWithoutTheNetwork() async throws {
        let server = InMemoryServer()
        let user = UUID()
        let backend = InMemoryBackend(server: server, userID: user, displayName: "Maya")
        var draft = TripDraft()
        draft.name = "Lisbon"
        draft.baseCurrency = .eur
        draft.guestNames = ["Sam"]
        let trip = try await backend.createTrip(draft)
        let sam = try XCTUnwrap(trip.participants.first { $0.displayName == "Sam" }).id
        let result = try await backend.parsePayments(tripID: trip.id, text: "I paid Sam 12.50 cash")
        XCTAssertEqual(result.items.count, 1)
        XCTAssertEqual(result.items.first?.toParticipantId, sam)
        XCTAssertEqual(result.items.first?.amountMinor, 1250)
    }
}
