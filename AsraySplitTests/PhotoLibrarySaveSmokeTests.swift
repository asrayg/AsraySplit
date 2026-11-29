import Photos
import XCTest
@testable import AsraySplit

/// Exercises the real Photos-library save on the simulator (run after
/// `xcrun simctl privacy <sim> grant photos-add com.asray.AsraySplit.debug`). Skipped when not granted.
@MainActor
final class PhotoLibrarySaveSmokeTests: XCTestCase {
    func testFullQualityFileSavesToPhotoLibrary() async throws {
        let addStatus = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        guard addStatus == .authorized else { throw XCTSkip("Add-photos access not granted on this simulator (status \(addStatus.rawValue))") }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 4000, height: 3000), format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }())
            .jpegData(withCompressionQuality: 0.9) { ctx in UIColor.systemPink.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 4000, height: 3000)) }
        let prepared = try XCTUnwrap(TripPhotoStore.prepare(image))
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)-full.jpg")
        try XCTUnwrap(prepared.fullData).write(to: url)

        var localID: String?
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, fileURL: url, options: nil)
            localID = request.placeholderForCreatedAsset?.localIdentifier
        }
        let id = try XCTUnwrap(localID, "the save created an asset")
        // Reading it back needs full library access; only check resolution when that's granted too.
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { return }
        let asset = try XCTUnwrap(PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject)
        XCTAssertEqual(asset.pixelWidth, 4000, "saved at full resolution")
        XCTAssertEqual(asset.pixelHeight, 3000)
        try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.deleteAssets([asset] as NSArray) }
    }
}
