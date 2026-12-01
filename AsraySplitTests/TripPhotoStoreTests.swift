import ImageIO
import UIKit
import XCTest
@testable import AsraySplit

private final class FakePhotoService: PhotoService, @unchecked Sendable {
    var uploaded: [UUID: Data] = [:]
    func listPhotos(tripID: TripID) async throws -> [TripPhoto] { [] }
    func uploadPhoto(_ photo: TripPhoto, data: Data) async throws -> TripPhoto { uploaded[photo.id] = data; return photo }
    func downloadPhoto(_ photo: TripPhoto) async throws -> Data { throw AppError.notFound }
}

@MainActor
final class TripPhotoStoreTests: XCTestCase {
    private func sampleJPEG(width: Int, height: Int) -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }())
        return renderer.jpegData(withCompressionQuality: 0.9) { ctx in
            UIColor.systemTeal.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    private func makeStore(_ service: FakePhotoService) -> (TripPhotoStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "photos-\(UUID())")
        return (TripPhotoStore(service: service, nearby: nil, directory: dir), dir)
    }

    func testPrepareDownscalesTo2048AndOutputsJPEG() throws {
        let prepared = try XCTUnwrap(TripPhotoStore.prepare(sampleJPEG(width: 4000, height: 3000)))
        XCTAssertEqual(max(prepared.width, prepared.height), TripPhoto.maxDimension)
        XCTAssertTrue(prepared.data.starts(with: [0xFF, 0xD8, 0xFF]))
        let full = try XCTUnwrap(prepared.fullData, "full-quality copy is kept")
        let fullSource = try XCTUnwrap(CGImageSourceCreateWithData(full as CFData, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(fullSource, 0, nil) as? [CFString: Any])
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 4000)
        XCTAssertEqual(props[kCGImagePropertyPixelHeight] as? Int, 3000)
        XCTAssertNil(props[kCGImagePropertyGPSDictionary], "no location data")
        XCTAssertLessThanOrEqual(full.count, TripPhoto.maxBytes)
    }

    func testPrepareRejectsGarbage() {
        XCTAssertNil(TripPhotoStore.prepare(Data("not an image".utf8)))
    }

    func testAddQueuesForUploadAndSurvivesRelaunch() async {
        let service = FakePhotoService()
        let (store, dir) = makeStore(service)
        defer { try? FileManager.default.removeItem(at: dir) }
        let trip = UUID()
        let added = await store.add([sampleJPEG(width: 800, height: 600), sampleJPEG(width: 600, height: 800)], tripID: trip)
        XCTAssertEqual(added, 2)
        XCTAssertEqual(store.photos(for: trip).count, 2)
        XCTAssertEqual(store.pendingCount(for: trip), 2)

        let reopened = TripPhotoStore(service: service, nearby: nil, directory: dir)
        XCTAssertEqual(reopened.photos(for: trip).count, 2)
        XCTAssertEqual(reopened.pendingCount(for: trip), 2)
    }

    func testForcedSyncUploadsAndClearsQueue() async {
        let service = FakePhotoService()
        let (store, dir) = makeStore(service)
        defer { try? FileManager.default.removeItem(at: dir) }
        let trip = UUID()
        await store.add([sampleJPEG(width: 400, height: 400)], tripID: trip)
        await store.sync(tripIDs: [trip], allowCellular: true)
        XCTAssertEqual(service.uploaded.count, 1)
        XCTAssertEqual(store.pendingCount(for: trip), 0)
    }

    func testSavingUsesFullQualityCopyAndFallsBackToAlbumCopy() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let store = TripPhotoStore(service: FakePhotoService(), nearby: nil, directory: directory)
        let trip = UUID()
        store.knownTrips = { [trip] }
        let added = await store.addReturningIDs([sampleJPEG(width: 4000, height: 3000)], tripID: trip)
        let id = try XCTUnwrap(added.first)
        let photo = try XCTUnwrap(store.photos[id])
        let mine = await store.fileForSaving(photo)
        XCTAssertTrue(mine.isFull, "the phone that added the photo saves its full-quality copy")
        XCTAssertEqual(mine.url, store.fullFileURL(id))

        // A photo that only exists as the album copy (e.g. received over Bluetooth, server has no full copy).
        try FileManager.default.removeItem(at: store.fullFileURL(id))
        let fallback = await store.fileForSaving(photo)
        XCTAssertFalse(fallback.isFull)
        XCTAssertEqual(fallback.url, store.fileURL(id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fallback.url.path))
    }

    func testRepeatedPhotoIsSkippedAndReusesItsID() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let store = TripPhotoStore(service: FakePhotoService(), nearby: nil, directory: directory)
        let trip = UUID()
        let a = sampleJPEG(width: 800, height: 600), b = sampleJPEG(width: 600, height: 800)
        let first = await store.importOriginals([a], tripID: trip)
        XCTAssertEqual(first.added, 1)
        let again = await store.importOriginals([a, b], tripID: trip)
        XCTAssertEqual(again.added, 1, "only the new photo is added")
        XCTAssertEqual(again.duplicates, 1)
        XCTAssertEqual(again.ids.first, first.ids.first, "a repeat reuses the existing photo (chat sends it again)")
        XCTAssertEqual(store.photos(for: trip).count, 2)

        // Remembered across launches.
        let reopened = TripPhotoStore(service: FakePhotoService(), nearby: nil, directory: directory)
        let repeatAfterRelaunch = await reopened.importOriginals([b], tripID: trip)
        XCTAssertEqual(repeatAfterRelaunch.duplicates, 1)
        // Same photo in a different trip is allowed.
        let otherTrip = await reopened.importOriginals([b], tripID: UUID())
        XCTAssertEqual(otherTrip.added, 1)
    }

    func testAlbumIsNewestUploadFirst() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let store = TripPhotoStore(service: FakePhotoService(), nearby: nil, directory: directory)
        let trip = UUID()
        let older = await store.addReturningIDs([sampleJPEG(width: 500, height: 500)], tripID: trip)
        try await Task.sleep(for: .milliseconds(20))
        let newer = await store.addReturningIDs([sampleJPEG(width: 501, height: 500)], tripID: trip)
        XCTAssertEqual(store.photos(for: trip).map(\.id), newer + older)
    }

    /// A JPEG whose EXIF says it was taken at `taken` ("yyyy:MM:dd HH:mm:ss").
    private func jpeg(width: Int, taken: String) throws -> Data {
        let image = try XCTUnwrap(UIImage(data: sampleJPEG(width: width, height: 300))?.cgImage)
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil))
        let exif: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: taken]
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyExifDictionary: exif] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    func testAlbumSortsByTakenDateOrByWhenAdded() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TripPhotoStore(service: FakePhotoService(), nearby: nil, directory: directory)
        let trip = UUID()
        // Added in the order A, B, C; taken B (Jan 1), A (Jan 5), C (Jan 10).
        let a = await store.addReturningIDs([try jpeg(width: 400, taken: "2026:01:05 10:00:00")], tripID: trip)
        try await Task.sleep(for: .milliseconds(20))
        let b = await store.addReturningIDs([try jpeg(width: 401, taken: "2026:01:01 10:00:00")], tripID: trip)
        try await Task.sleep(for: .milliseconds(20))
        let c = await store.addReturningIDs([try jpeg(width: 402, taken: "2026:01:10 10:00:00")], tripID: trip)
        XCTAssertEqual(store.photos(for: trip, sortedBy: .recentlyAdded).map(\.id), c + b + a)
        XCTAssertEqual(store.photos(for: trip).map(\.id), c + b + a, "recently added is the default")
        XCTAssertEqual(store.photos(for: trip, sortedBy: .newestFirst).map(\.id), c + a + b)
        XCTAssertEqual(store.photos(for: trip, sortedBy: .oldestFirst).map(\.id), b + a + c)
    }
}
