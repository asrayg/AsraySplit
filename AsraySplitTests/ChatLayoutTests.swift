import XCTest
@testable import AsraySplit

final class ChatLayoutTests: XCTestCase {
    private let trip = TripID()
    private let maya = UserID()
    private let sam = UserID()
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func message(_ sender: UserID, _ seconds: TimeInterval, _ body: String = "hi", announce: Bool = false) -> ChatMessage {
        ChatMessage(id: UUID(), tripId: trip, senderId: sender, senderName: "x", body: body,
                    sentAt: start.addingTimeInterval(seconds), isAnnouncement: announce)
    }

    func testSameSenderWithinThreeMinutesGroups() {
        XCTAssertTrue(ChatLayout.groups(message(maya, 60), with: message(maya, 0)))
        XCTAssertFalse(ChatLayout.groups(message(maya, 60 * 4), with: message(maya, 0)), "too far apart")
        XCTAssertFalse(ChatLayout.groups(message(sam, 10), with: message(maya, 0)), "different sender")
        XCTAssertFalse(ChatLayout.groups(message(maya, 10, announce: true), with: message(maya, 0)), "announcements stand alone")
        XCTAssertFalse(ChatLayout.groups(nil, with: message(maya, 0)))
    }

    func testTimeHeaderAfterFifteenMinutesAndAtTheStart() {
        XCTAssertTrue(ChatLayout.showsTimeHeader(message(maya, 0), after: nil))
        XCTAssertFalse(ChatLayout.showsTimeHeader(message(maya, 60 * 14), after: message(sam, 0)))
        XCTAssertTrue(ChatLayout.showsTimeHeader(message(maya, 60 * 15), after: message(sam, 0)))
    }

    func testHeaderWording() {
        let calendar = Calendar.current
        let now = Date()
        XCTAssertTrue(ChatLayout.header(for: now, now: now).hasPrefix("Today"))
        XCTAssertTrue(ChatLayout.header(for: calendar.date(byAdding: .day, value: -1, to: now)!, now: now).hasPrefix("Yesterday"))
        XCTAssertTrue(ChatLayout.header(for: calendar.date(byAdding: .day, value: -30, to: now)!, now: now).contains("at"))
    }

    func testJumboEmoji() {
        XCTAssertTrue(ChatLayout.isJumboEmoji("😂"))
        XCTAssertTrue(ChatLayout.isJumboEmoji("🔥🔥🔥"))
        XCTAssertTrue(ChatLayout.isJumboEmoji("🇵🇹"))
        XCTAssertTrue(ChatLayout.isJumboEmoji("👍🏽"))
        XCTAssertFalse(ChatLayout.isJumboEmoji("🔥🔥🔥🔥"), "four or more are normal text")
        XCTAssertFalse(ChatLayout.isJumboEmoji("ok 👍"))
        XCTAssertFalse(ChatLayout.isJumboEmoji("1"), "digits are emoji-capable but not emoji")
        XCTAssertFalse(ChatLayout.isJumboEmoji(""))
    }
}
