import CoreImage
import ImageIO
import UIKit
import XCTest
@testable import AsraySplit

/// Marks the left half of any image as the subject.
private struct LeftHalfMasker: SubjectMasking {
    func subjectMask(for image: CGImage) throws -> CIImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let white = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: w / 2, height: h))
        return white.composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: w, height: h)))
    }
}

/// Several separate subjects: vertical stripes at the given fractions of the width (e.g. six people in a row).
private struct StripesMasker: SubjectMasking {
    let stripes: [ClosedRange<CGFloat>]
    func subjectMask(for image: CGImage) throws -> CIImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        var mask = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        for stripe in stripes {
            let white = CIImage(color: .white).cropped(to: CGRect(x: stripe.lowerBound * w, y: 0, width: (stripe.upperBound - stripe.lowerBound) * w, height: h))
            mask = white.composited(over: mask)
        }
        return mask
    }
}

/// A photo with no subject (a landscape, a plate of food).
private struct NoSubjectMasker: SubjectMasking {
    func subjectMask(for image: CGImage) throws -> CIImage? { nil }
}

private struct FailingMasker: SubjectMasking {
    struct Unavailable: Error {}
    func subjectMask(for image: CGImage) throws -> CIImage? { throw Unavailable() }
}

private final class NoopPhotoService: PhotoService, @unchecked Sendable {
    /// Everything "uploaded", so tests can check previews never leave the phone.
    private(set) var uploads: [Data] = []
    func listPhotos(tripID: TripID) async throws -> [TripPhoto] { [] }
    func uploadPhoto(_ photo: TripPhoto, data: Data) async throws -> TripPhoto { uploads.append(data); return photo }
    func downloadPhoto(_ photo: TripPhoto) async throws -> Data { throw AppError.notFound }
}

final class PhotoFilterTests: XCTestCase {
    /// A size-2 cube whose every entry is `rgb` (maps any colour to it).
    private func solidCube(_ rgb: (Float, Float, Float), title: String = "Solid") -> String {
        var lines = ["# test cube", "TITLE \"\(title)\"", "LUT_3D_SIZE 2", "DOMAIN_MIN 0.0 0.0 0.0", "DOMAIN_MAX 1.0 1.0 1.0", ""]
        for _ in 0..<8 { lines.append("\(rgb.0) \(rgb.1) \(rgb.2)") }
        return lines.joined(separator: "\n")
    }

    private func renderer(_ masker: any SubjectMasking) throws -> PhotoFilterRenderer {
        let subject = try CubeLUT(parsing: solidCube((1, 0, 0), title: "Red"))
        let background = try CubeLUT(parsing: solidCube((0, 0, 1), title: "Blue"))
        return PhotoFilterRenderer(filter: SubjectFilter(name: "Test", subject: subject, background: background), masker: masker)
    }

    private func grayJPEG(width: Int, height: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).jpegData(withCompressionQuality: 0.9) { ctx in
            UIColor.gray.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    /// RGBA of the pixel at (x, y) from the top-left.
    private func pixel(_ jpeg: Data, x: Int, y: Int) throws -> (r: Int, g: Int, b: Int) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return (Int(bytes[0]), Int(bytes[1]), Int(bytes[2]))
    }

    // MARK: .cube parsing

    func testParsesCubeInFileOrder() throws {
        // Entry i is (i, 0, 0) / 10 so the order can be checked.
        var text = "TITLE \"Order\"\nLUT_3D_SIZE 2\n"
        for i in 0..<8 { text += "\(Float(i) / 10) 0 0\n" }
        let lut = try CubeLUT(parsing: text)
        XCTAssertEqual(lut.title, "Order")
        XCTAssertEqual(lut.size, 2)
        XCTAssertEqual(lut.data.count, 8 * 4 * MemoryLayout<Float>.size)
        let floats = lut.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        for i in 0..<8 {
            XCTAssertEqual(floats[i * 4], Float(i) / 10, accuracy: 1e-6, "entries stay in file order (red fastest)")
            XCTAssertEqual(floats[i * 4 + 3], 1, "alpha is 1")
        }
    }

    func testRejectsMalformedCubes() {
        XCTAssertThrowsError(try CubeLUT(parsing: "0 0 0\n")) { XCTAssertEqual($0 as? CubeLUT.ParseError, .missingSize) }
        XCTAssertThrowsError(try CubeLUT(parsing: "LUT_3D_SIZE 2\n0 0 0\n")) {
            XCTAssertEqual($0 as? CubeLUT.ParseError, .wrongEntryCount(expected: 8, found: 1))
        }
        XCTAssertThrowsError(try CubeLUT(parsing: "LUT_1D_SIZE 1024\n")) { XCTAssertEqual($0 as? CubeLUT.ParseError, .oneDimensional) }
        XCTAssertThrowsError(try CubeLUT(parsing: "LUT_3D_SIZE 2\nDOMAIN_MAX 2 2 2\n")) { XCTAssertEqual($0 as? CubeLUT.ParseError, .unsupportedDomain) }
        XCTAssertThrowsError(try CubeLUT(parsing: "LUT_3D_SIZE 200\n")) { XCTAssertEqual($0 as? CubeLUT.ParseError, .unsupportedSize(200)) }
        XCTAssertThrowsError(try CubeLUT(parsing: "LUT_3D_SIZE 2\n0 zero 0\n")) { XCTAssertEqual($0 as? CubeLUT.ParseError, .badLine(2)) }
    }

    func testBundledBeachSunsetFilterLoads() throws {
        let filter = try XCTUnwrap(SubjectFilter.bundled(), "both .cube files ship in the app")
        XCTAssertTrue(SubjectFilter.isBundled())
        XCTAssertEqual(filter.subject.title, "Beach Sunset Subject", "subject grade comes from beach_sunset_subject.cube")
        XCTAssertEqual(filter.background.title, "Beach Sunset", "everything else uses beach_sunset.cube")
        XCTAssertEqual(filter.subject.size, 33)
        XCTAssertEqual(filter.background.size, 33)
        XCTAssertNotEqual(filter.subject.data, filter.background.data)
    }

    // MARK: Rendering

    func testSubjectAndBackgroundGetTheirOwnGrade() throws {
        let output = try renderer(LeftHalfMasker()).render(data: grayJPEG(width: 200, height: 100))
        XCTAssertTrue(output.foundSubject)
        XCTAssertEqual(output.width, 200)
        XCTAssertEqual(output.height, 100)
        XCTAssertTrue(output.data.starts(with: [0xFF, 0xD8, 0xFF]), "JPEG")
        let subject = try pixel(output.data, x: 20, y: 50)
        XCTAssertGreaterThan(subject.r, 220); XCTAssertLessThan(subject.b, 40)
        let rest = try pixel(output.data, x: 180, y: 50)
        XCTAssertGreaterThan(rest.b, 220); XCTAssertLessThan(rest.r, 40)
    }

    func testEverySubjectGetsTheSubjectGradeWhetherOneTwoOrSix() throws {
        for count in [1, 2, 6] {
            // `count` subjects, each a stripe in its own slot, with background between them.
            let slot = 1 / CGFloat(count)
            let stripes: [ClosedRange<CGFloat>] = (0..<count).map { (i: Int) -> ClosedRange<CGFloat> in
                let start: CGFloat = CGFloat(i) * slot
                return (start + slot * 0.25)...(start + slot * 0.75)
            }
            let output = try renderer(StripesMasker(stripes: stripes)).render(data: grayJPEG(width: 1200, height: 100))
            XCTAssertTrue(output.foundSubject)
            for i in 0..<count {
                let center = Int((CGFloat(i) + 0.5) * slot * 1200)
                let gap = Int((CGFloat(i) + 0.05) * slot * 1200)
                XCTAssertGreaterThan(try pixel(output.data, x: center, y: 50).r, 220, "subject \(i + 1) of \(count)")
                XCTAssertGreaterThan(try pixel(output.data, x: gap, y: 50).b, 220, "background beside subject \(i + 1) of \(count)")
            }
        }
    }

    func testPhotoWithoutSubjectGetsBackgroundGradeOnly() throws {
        for masker in [NoSubjectMasker(), FailingMasker()] as [any SubjectMasking] {
            let output = try renderer(masker).render(data: grayJPEG(width: 120, height: 80))
            XCTAssertFalse(output.foundSubject)
            for x in [5, 60, 115] {
                let p = try pixel(output.data, x: x, y: 40)
                XCTAssertGreaterThan(p.b, 220); XCTAssertLessThan(p.r, 40)
            }
        }
    }

    func testRenderKeepsFullResolutionUnlessAskedForAPreview() throws {
        let data = grayJPEG(width: 4000, height: 3000)
        let full = try renderer(LeftHalfMasker()).render(data: data)
        XCTAssertEqual(full.width, 4000, "saved copies stay full resolution")
        XCTAssertEqual(full.height, 3000)
        let preview = try renderer(LeftHalfMasker()).render(data: data, maxPixelSize: 1024)
        XCTAssertEqual(max(preview.width, preview.height), 1024)
        let subject = try pixel(full.data, x: 100, y: 1500)
        XCTAssertGreaterThan(subject.r, 220, "mask analysed at low res is scaled to the full image")
        let rest = try pixel(full.data, x: 3900, y: 1500)
        XCTAssertGreaterThan(rest.b, 220)
    }

    func testRejectsGarbage() throws {
        XCTAssertThrowsError(try renderer(NoSubjectMasker()).render(data: Data("not an image".utf8)))
    }

    // MARK: Store: previews + filtered saving

    @MainActor
    private func makeStore(enabled: Bool? = nil, service: NoopPhotoService? = nil) throws -> (TripPhotoStore, UserDefaults, URL) {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "filters-\(UUID())"))
        if let enabled { defaults.set(enabled, forKey: TripPhotoStore.filterPreviewsKey) }
        let directory = FileManager.default.temporaryDirectory.appending(path: "filters-\(UUID())")
        let made = try self.renderer(LeftHalfMasker())
        let store = TripPhotoStore(service: service ?? NoopPhotoService(), nearby: nil, directory: directory, defaults: defaults,
                                   filtersAvailable: true, filterRenderer: { made })
        return (store, defaults, directory)
    }

    @MainActor
    func testAddingAPhotoMakesALowResFilterPreview() async throws {
        let service = NoopPhotoService()
        let (store, _, directory) = try makeStore(service: service)
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertTrue(store.filterPreviewsEnabled, "on by default")
        let ids = await store.addReturningIDs([grayJPEG(width: 3000, height: 2000)], tripID: UUID())
        let id = try XCTUnwrap(ids.first)
        await store.finishPreviews()
        XCTAssertTrue(store.hasPreview(id))
        let data = try Data(contentsOf: store.previewFileURL(id))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, TripPhotoStore.previewDimension, "low-res")
        XCTAssertGreaterThan(try pixel(data, x: 900, y: 300).b, 220, "filter applied")
        // Whether or not the test machine is on Wi-Fi (which triggers an upload), the preview never goes up.
        await store.sync(tripIDs: [], allowCellular: true)
        XCTAssertFalse(service.uploads.contains(data), "the filtered preview is never uploaded")
        XCTAssertNotEqual(store.previewFileURL(id), store.fileURL(id), "the preview never replaces the album copy")
    }

    @MainActor
    func testPreviewsOffMakesNoneAndTurningOffDeletesThem() async throws {
        let (off, _, offDir) = try makeStore(enabled: false)
        defer { try? FileManager.default.removeItem(at: offDir) }
        let offIDs = await off.addReturningIDs([grayJPEG(width: 600, height: 400)], tripID: UUID())
        await off.finishPreviews()
        XCTAssertFalse(off.hasPreview(try XCTUnwrap(offIDs.first)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: off.previewFileURL(try XCTUnwrap(offIDs.first)).path))

        let (store, defaults, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let added1 = await store.addReturningIDs([grayJPEG(width: 600, height: 400)], tripID: UUID())
        let id = try XCTUnwrap(added1.first)
        await store.finishPreviews()
        XCTAssertTrue(store.hasPreview(id))
        store.setFilterPreviews(false)
        XCTAssertFalse(store.hasPreview(id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.previewFileURL(id).path))
        XCTAssertEqual(defaults.object(forKey: TripPhotoStore.filterPreviewsKey) as? Bool, false, "remembered")

        store.setFilterPreviews(true)
        await store.finishPreviews()
        XCTAssertTrue(store.hasPreview(id), "turning back on regenerates them")
    }

    @MainActor
    func testFilteredSaveIsFullResolutionAndLeavesOriginalUntouched() async throws {
        let (store, _, directory) = try makeStore(enabled: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let added2 = await store.addReturningIDs([grayJPEG(width: 4000, height: 3000)], tripID: UUID())
        let id = try XCTUnwrap(added2.first)
        let photo = try XCTUnwrap(store.photos[id])
        let originalBefore = try Data(contentsOf: store.fullFileURL(id))

        let saved = await store.filteredFileForSaving(photo)
        let file = try XCTUnwrap(saved)
        defer { try? FileManager.default.removeItem(at: file.url) }
        XCTAssertTrue(file.isFull, "made from the full-quality original")
        let data = try Data(contentsOf: file.url)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 4000)
        XCTAssertEqual(props[kCGImagePropertyPixelHeight] as? Int, 3000)
        XCTAssertNil(props[kCGImagePropertyGPSDictionary], "no location data")
        XCTAssertGreaterThan(try pixel(data, x: 100, y: 1500).r, 220, "subject grade")
        XCTAssertGreaterThan(try pixel(data, x: 3900, y: 1500).b, 220, "background grade")
        XCTAssertEqual(try Data(contentsOf: store.fullFileURL(id)), originalBefore, "the stored original is never modified")
    }

    @MainActor
    func testFilteredSaveUnavailableWithoutFilter() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "filters-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TripPhotoStore(service: NoopPhotoService(), nearby: nil, directory: directory,
                                   defaults: try XCTUnwrap(UserDefaults(suiteName: "filters-\(UUID())")),
                                   filtersAvailable: false, filterRenderer: { nil })
        let added3 = await store.addReturningIDs([grayJPEG(width: 400, height: 300)], tripID: UUID())
        let id = try XCTUnwrap(added3.first)
        await store.finishPreviews()
        XCTAssertFalse(store.hasPreview(id))
        let result = await store.filteredFileForSaving(try XCTUnwrap(store.photos[id]))
        XCTAssertNil(result)
    }
}
