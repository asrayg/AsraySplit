import XCTest
@testable import AsraySplit

/// Minimal reproductions of what the two-phone simulation found, kept as fixed scripts.
@MainActor
final class TwoPhoneRegressionTests: XCTestCase {
    private func run(_ steps: [SimStep], phones: Int = 2, skews: [TimeInterval] = [0, 0, 0], placeholders: Int = 1) async -> (SimRunner, [String]) {
        var config = SimConfig()
        config.phones = phones
        config.skews = skews
        config.placeholders = placeholders
        config.steps = steps
        let runner = SimRunner(config: config, seed: 7)
        return (runner, await runner.run())
    }

    /// The create reached the server but its reply was lost; the person then fixed a typo. The retry used to
    /// carry the edited body under the original idempotency key and was rejected, losing the edit.
    func testEditAfterLostCreateReplyIsKept() async {
        let (runner, findings) = await run([.fault(phone: 0, .lostResponse), .addExpense(phone: 0, seed: 11), .sync(phone: 0),
                                            .editExpense(phone: 0, pick: 0, seed: 12)])
        XCTAssertEqual(findings, [])
        let titles = await runner.server.expenses.values.filter { $0.deletedAt == nil }.map(\.title)
        XCTAssertEqual(titles.count, 1)
        XCTAssertTrue(titles.first?.hasSuffix("′") == true, "the edit made after the lost reply reached the server")
    }

    /// Same, but the person deletes it instead: it used to be cancelled locally while staying on the server.
    func testDeleteAfterLostCreateReplyDeletesOnServer() async {
        let (runner, findings) = await run([.fault(phone: 0, .lostResponse), .addExpense(phone: 0, seed: 11), .sync(phone: 0),
                                            .deleteExpense(phone: 0, pick: 0)])
        XCTAssertEqual(findings, [])
        let live = await runner.server.expenses.values.filter { $0.deletedAt == nil }
        XCTAssertEqual(live.count, 0)
    }

    /// Offline: edit an expense, delete it by mistake, undo. The edit used to vanish and the expense showed as synced.
    func testEditDeleteUndoOfflineKeepsTheEdit() async {
        let (runner, findings) = await run([.addExpense(phone: 0, seed: 21), .sync(phone: 0), .offline(phone: 0),
                                            .editExpense(phone: 0, pick: 0, seed: 22), .deleteThenRestore(phone: 0, pick: 0), .online(phone: 0)])
        XCTAssertEqual(findings, [])
        let expenses = await runner.server.expenses.values.map { $0 }
        XCTAssertEqual(expenses.count, 1)
        XCTAssertNil(expenses.first?.deletedAt)
        XCTAssertTrue(expenses.first?.title.hasSuffix("′") == true, "the edit survived delete + undo")
    }

    /// Ben's clock is two hours slow. Ana read the chat, then Ben wrote: it must show as unread for Ana.
    func testUnreadSurvivesSenderClockSkew() async {
        let (_, findings) = await run([.chatRead(phone: 0), .chatSend(phone: 1, kind: 0), .sync(phone: 0)], skews: [0, -7200, 0])
        XCTAssertEqual(findings, [])
    }

    /// Ana's clock is two hours fast. The server pulls her send times back to its own; every phone must then
    /// show the conversation in the same order (her phone used to keep its own future times).
    func testChatOrderMatchesWithFastClock() async {
        let (_, findings) = await run([.chatSend(phone: 0, kind: 1), .chatSend(phone: 1, kind: 0), .chatSend(phone: 0, kind: 0)], skews: [7200, 0, 0])
        XCTAssertEqual(findings, [])
    }

    /// Reading on one phone must not mark the other person's messages read.
    func testReadingOnOnePhoneLeavesTheOtherUnread() async {
        let (_, findings) = await run([.chatSend(phone: 0, kind: 0), .chatSend(phone: 1, kind: 1), .chatRead(phone: 1)])
        XCTAssertEqual(findings, [])
    }

    /// Ben writes in airplane mode and is removed before reconnecting: the messages end up "Not sent", not retried forever.
    func testRemovedMembersQueuedChatFailsCleanly() async {
        let (_, findings) = await run([.offline(phone: 1), .chatSend(phone: 1, kind: 0), .photoAdd(phone: 1, count: 1, shared: false),
                                       .chatReact(phone: 1, pick: 0, emoji: 0), .removeMember(phone: 1)])
        XCTAssertEqual(findings, [])
    }

    /// Ben deletes his message after being removed (he doesn't know yet), then rejoins. The server refused the delete;
    /// his phone used to keep showing it deleted forever while everyone else still saw it.
    func testRefusedChatChangeTakesTheServerCopy() async {
        let (_, findings) = await run([.chatSend(phone: 1, kind: 0), .offline(phone: 1), .removeMember(phone: 1),
                                       .chatDelete(phone: 1, pick: 0), .online(phone: 1), .sync(phone: 1), .rejoin(phone: 1, claim: false)])
        XCTAssertEqual(findings, [])
    }

    /// Cleo's message reached the server but the reply was lost; she deletes it while it still shows the clock.
    /// It used to vanish only from her phone and stay in everyone else's chat.
    func testDeletingAMessageWhoseReplyWasLostDeletesItEverywhere() async {
        let (_, findings) = await run([.fault(phone: 1, .lostResponse), .chatSend(phone: 1, kind: 4), .chatDelete(phone: 1, pick: 0)])
        XCTAssertEqual(findings, [])
    }

    /// Ben adds dinner in airplane mode; meanwhile the organizer removes him. When he reconnects the trip goes away —
    /// and he's now told what couldn't be saved, with the details ready to copy.
    func testRemovedMemberIsToldAboutLostOfflineChanges() async {
        let (runner, findings) = await run([.offline(phone: 1), .addExpense(phone: 1, seed: 41), .addExpense(phone: 1, seed: 42),
                                            .removeMember(phone: 1), .online(phone: 1), .sync(phone: 1)])
        XCTAssertEqual(findings, [])
        let lost = runner.lostReports[1] ?? []
        XCTAssertEqual(lost.count, 1)
        XCTAssertEqual(lost.first?.tripName, "Sim trip")
        XCTAssertEqual(lost.first?.items.count, 2)
        XCTAssertTrue(lost.first?.details.contains("E1") == true, "the copied details name the expense")
        XCTAssertTrue(LostChangesAlert.message(for: lost.first).hasPrefix("2 changes"))
        XCTAssertEqual(runner.lostReports[0] ?? [], [], "the organizer lost nothing")
    }

    /// The record survives the app's snake_case JSON coding (a `tripID` property silently failed to decode).
    func testLostChangesRoundTrip() throws {
        let lost = [LostTripChanges(tripId: UUID(), tripName: "Lisbon", items: [.init(kind: "New expense", title: "Dinner", amountMinor: 4250,
                                                                                         currency: .eur, date: Date(timeIntervalSince1970: 0))],
                                    recordedAt: Date(timeIntervalSince1970: 100))]
        let decoded = try JSONCoding.decoder.decode([LostTripChanges].self, from: JSONCoding.encoder.encode(lost))
        XCTAssertEqual(decoded, lost)
        XCTAssertTrue(lost[0].details.contains("Dinner"))
    }

    /// Leaving a trip yourself (or deleting it) isn't a surprise, so no notice.
    func testLeavingYourselfShowsNoLostNotice() async {
        let (runner, findings) = await run([.addExpense(phone: 1, seed: 51), .leave(phone: 1)])
        XCTAssertEqual(findings, [])
        XCTAssertEqual(runner.lostReports[1] ?? [], [])
    }

    /// A long message (and one made of emoji, which count several times on the server) is sent whole, in pieces.
    func testLongMessagesAreSentWhole() async {
        let (_, findings) = await run([.chatSend(phone: 0, kind: 2), .chatSend(phone: 1, kind: 6)])
        XCTAssertEqual(findings, [])
    }

    func testMessagePartsFitTheServerLimit() {
        let emoji = String(repeating: "👍🏽", count: 1500) // 1,500 characters, 3,000 scalars
        let parts = ChatStore.parts(of: emoji)
        XCTAssertEqual(parts.joined(), emoji)
        XCTAssertTrue(parts.allSatisfy { $0.unicodeScalars.count <= ChatMessage.maxLength })
        XCTAssertEqual(ChatStore.parts(of: "  hi  "), ["hi"])
        XCTAssertEqual(ChatStore.parts(of: " \n "), [])
        let words = String(repeating: "ferry ", count: 500)
        XCTAssertTrue(ChatStore.parts(of: words).allSatisfy { !$0.hasPrefix(" ") && !$0.hasSuffix("ferr") }, "breaks between words")
    }

    /// Double-tapping Save, joining twice and two people saving the plan at once leave one of each.
    func testHumanSlips() async {
        let (runner, findings) = await run([.doubleTapSave(phone: 0, seed: 31), .reuseInvite(phone: 1), .planEdit(phone: 0, seed: 1),
                                            .planEdit(phone: 0, seed: 2), .wrongPayerThenFix(phone: 1, seed: 33), .revokedInvite(phone: 1)])
        XCTAssertEqual(findings, [])
        let count = await runner.server.expenses.count
        XCTAssertEqual(count, 2)
    }
}
