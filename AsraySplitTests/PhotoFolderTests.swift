import XCTest
@testable import AsraySplit

/// The demo server's folder rules match the database (024_photo_folders_test.sql).
final class PhotoFolderTests: XCTestCase {
    private func jpeg() -> Data { Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]) }

    func testLeadersManageFoldersMembersFileTheirOwnPhotos() async throws {
        let server = InMemoryServer()
        let ownerID = UUID(), memberID = UUID()
        let owner = InMemoryBackend(server: server, userID: ownerID, displayName: "Owner")
        var draft = TripDraft()
        draft.name = "Lisbon"
        let trip = try await owner.createTrip(draft)
        let invite = try await owner.createInvite(tripID: trip.id, role: .member, expiresInHours: 24, maxUses: 1, participantID: nil)
        let member = InMemoryBackend(server: server, userID: memberID, displayName: "Maya")
        _ = try await member.acceptInvite(secret: invite.token, claimParticipantID: nil)

        func photo(_ backend: InMemoryBackend, _ uploader: UserID) async throws -> TripPhoto {
            try await backend.uploadPhoto(TripPhoto(id: UUID(), tripId: trip.id, uploaderId: uploader, uploaderName: "x", width: 1, height: 1, byteSize: 7), data: jpeg())
        }
        let mine = try await photo(owner, ownerID)
        let hers = try await photo(member, memberID)

        let beach = try await owner.savePhotoFolder(tripID: trip.id, id: UUID(), name: "  Beach ")
        XCTAssertEqual(beach.name, "Beach")
        await XCTAssertThrowsErrorAsync(try await owner.savePhotoFolder(tripID: trip.id, id: UUID(), name: "beach")) {
            XCTAssertEqual($0 as? AppError, .conflict(code: "folder_exists", currentRevision: nil))
        }
        await XCTAssertThrowsErrorAsync(try await member.savePhotoFolder(tripID: trip.id, id: UUID(), name: "Mine")) {
            XCTAssertEqual($0 as? AppError, .notAuthorized(code: "admin_required"))
        }

        let moved = try await owner.movePhotos(tripID: trip.id, photoIDs: [mine.id, hers.id], to: beach.id)
        XCTAssertEqual(Set(moved.map(\.folderId)), [beach.id], "leaders file anyone's photos")
        _ = try await member.movePhotos(tripID: trip.id, photoIDs: [hers.id], to: nil)
        await XCTAssertThrowsErrorAsync(try await member.movePhotos(tripID: trip.id, photoIDs: [mine.id], to: nil)) {
            XCTAssertEqual($0 as? AppError, .notAuthorized(code: "admin_required"))
        }
        let seen = try await member.listPhotoFolders(tripID: trip.id)
        XCTAssertEqual(seen.map(\.name), ["Beach"], "members see folders")

        try await owner.deletePhotoFolder(id: beach.id)
        let photos = try await owner.listPhotos(tripID: trip.id)
        XCTAssertEqual(photos.count, 2, "deleting a folder keeps its photos")
        XCTAssertTrue(photos.allSatisfy { $0.folderId == nil })
        try await owner.deletePhotoFolder(id: beach.id) // already gone: fine
    }

    func testOldPhotoJSONWithoutFolderStillDecodes() throws {
        let json = #"{"id":"\#(UUID().uuidString)","tripId":"\#(UUID().uuidString)","uploaderName":"A","width":1,"height":1,"byteSize":1}"#
        XCTAssertNil(try JSONDecoder().decode(TripPhoto.self, from: Data(json.utf8)).folderId)
    }
}

private func XCTAssertThrowsErrorAsync<T>(_ expression: @autoclosure () async throws -> T, _ check: (Error) -> Void) async {
    do { _ = try await expression(); XCTFail("expected an error") } catch { check(error) }
}
