import XCTest
import UIKit
@testable import AsraySplit

@MainActor
final class TripIconTests: XCTestCase {
    func testSingleEmojiValidation() {
        for valid in ["✈️", "🏝️", "😀", "🇯🇵", "👍🏽", "👨‍👩‍👧‍👦", "🏳️‍🌈", "❤️", "✈", "1️⃣"] {
            XCTAssertTrue(TripIcon.isSingleEmoji(valid), "\(valid) should be accepted")
        }
        for invalid in ["", "a", "1", "#", "*", "ab", "😀😀", "✈️ ", "Paris", "©"] {
            XCTAssertFalse(TripIcon.isSingleEmoji(invalid), "\(invalid) should be rejected")
        }
    }

    func testEmojiInputKeepsLastCharacter() {
        XCTAssertEqual(TripIcon.normalizedEmojiInput("✈️🎉"), "🎉")
        XCTAssertEqual(TripIcon.normalizedEmojiInput(" 👨‍👩‍👧‍👦 "), "👨‍👩‍👧‍👦")
        XCTAssertEqual(TripIcon.normalizedEmojiInput("  "), "")
    }

    func testTripDecodesWithAndWithoutIconPath() async throws {
        let server = InMemoryServer()
        let device = try await Device(server: server, name: "Ana")
        var draft = TripDraft(); draft.name = "Lisbon"
        let trip = try await device.store.createTrip(draft)

        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONCoding.encoder.encode(trip)) as? [String: Any])
        json.removeValue(forKey: "icon_path")
        let legacy = try JSONCoding.decoder.decode(Trip.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(legacy.iconPath, "payloads from before the migration still decode")

        let path = "\(trip.id.sortKey)/\(UUID().sortKey).jpg"
        json["icon_path"] = path
        let withIcon = try JSONCoding.decoder.decode(Trip.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(withIcon.iconPath, path)
    }

    func testOnlyOrganizersSetIconAndMembersCanRead() async throws {
        let server = InMemoryServer()
        let owner = try await Device(server: server, name: "Ana")
        let member = try await Device(server: server, name: "Ben")
        var draft = TripDraft(); draft.name = "Kyoto"
        let created = try await owner.store.createTrip(draft)
        let invite = try await owner.backend.createInvite(tripID: created.id, role: .member, expiresInHours: 24, maxUses: 5, participantID: nil)
        _ = try await member.store.acceptInvite(secret: invite.code, claim: nil)
        let before = try await owner.backend.fetchTrip(created.id).revision

        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        do {
            _ = try await member.backend.setTripIcon(tripID: created.id, jpeg: jpeg)
            XCTFail("members can't change the icon")
        } catch AppError.notAuthorized(let code) {
            XCTAssertEqual(code, "admin_required")
        }

        let updated = try await owner.store.setTripIcon(created.id, jpeg: jpeg)
        let path = try XCTUnwrap(updated.iconPath)
        XCTAssertTrue(path.hasPrefix(created.id.sortKey + "/"))
        XCTAssertEqual(updated.revision, before + 1)
        XCTAssertEqual(owner.store.trip(created.id)?.iconPath, path, "the store caches the new icon")
        let downloaded = try await member.backend.downloadTripIcon(path: path)
        XCTAssertEqual(downloaded, jpeg)

        let replaced = try await owner.store.setTripIcon(created.id, jpeg: Data([0xFF, 0xD8, 0x00, 0xFF, 0xD9]))
        XCTAssertNotEqual(replaced.iconPath, path)
        let stored = await server.tripIcons
        XCTAssertNil(stored[path], "the replaced photo is deleted")

        let cleared = try await owner.store.setTripIcon(created.id, jpeg: nil)
        XCTAssertNil(cleared.iconPath)
        XCTAssertEqual(cleared.revision, before + 3)
    }

    func testPreparePhotoCropsSquareAndDownscales() throws {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let wide = UIGraphicsImageRenderer(size: CGSize(width: 1600, height: 900), format: format).image { context in
            UIColor.systemTeal.setFill(); context.fill(CGRect(x: 0, y: 0, width: 1600, height: 900))
        }
        let prepared = try XCTUnwrap(TripIcon.preparePhoto(try XCTUnwrap(wide.jpegData(compressionQuality: 0.9))))
        let image = try XCTUnwrap(UIImage(data: prepared))
        XCTAssertEqual(image.size.width * image.scale, CGFloat(TripIcon.photoSize))
        XCTAssertEqual(image.size.height * image.scale, CGFloat(TripIcon.photoSize))
        XCTAssertLessThanOrEqual(prepared.count, TripIcon.maxPhotoBytes)
        XCTAssertNil(TripIcon.preparePhoto(Data("not an image".utf8)))
    }
}
