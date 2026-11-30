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

/// Stand-in for Apple's scene classifier.
private struct FixedLabels: SceneClassifying {
    var labels: [String: Float] = [:]
    func labels(for image: CGImage) throws -> [String: Float] { labels }
}

private final class NoopPhotoService: PhotoService, @unchecked Sendable {
    func listPhotos(tripID: TripID) async throws -> [TripPhoto] { [] }
    func uploadPhoto(_ photo: TripPhoto, data: Data) async throws -> TripPhoto { photo }
    func downloadPhoto(_ photo: TripPhoto) async throws -> Data { throw AppError.notFound }
}

final class PhotoFilterTests: XCTestCase {
    /// A size-2 cube whose every entry is `rgb` (maps any colour to it).
    private func solidCube(_ rgb: (Float, Float, Float), title: String = "Solid") -> String {
        var lines = ["# test cube", "TITLE \"\(title)\"", "LUT_3D_SIZE 2", "DOMAIN_MIN 0.0 0.0 0.0", "DOMAIN_MAX 1.0 1.0 1.0", ""]
        for _ in 0..<8 { lines.append("\(rgb.0) \(rgb.1) \(rgb.2)") }
        return lines.joined(separator: "\n")
    }

    private static func stats(luma: Double, warmth: Double = 0, green: Double = 0, chroma: Double = 0, bright: Double = 0) -> RegionStats {
        RegionStats(luma: luma, warmth: warmth, green: green, chroma: chroma, bright: bright)
    }

    /// Two test looks. "warm": red subject / blue background, made for grey scenes and beaches.
    /// "cool": green subject / yellow background, made for green scenes and forests.
    static let testManifest = FilterManifest(
        version: 1, labelWeight: 0.3,
        weights: .init(luma: 2, warmth: 4, green: 6, chroma: 3, bright: 3, subjectLuma: 1, subjectWarmth: 2),
        filters: [
            FilterDefinition(id: "warm", name: "Warm", subjectLUT: "", backgroundLUT: "", keywords: ["beach": 1],
                             reference: SceneFeatures(background: stats(luma: 0.5), subject: nil, subjectArea: 0)),
            FilterDefinition(id: "cool", name: "Cool", subjectLUT: "", backgroundLUT: "", keywords: ["forest": 1],
                             reference: SceneFeatures(background: stats(luma: 0.5, green: 0.1), subject: nil, subjectArea: 0)),
        ])

    private func renderer(_ masker: any SubjectMasking, labels: [String: Float] = [:]) throws -> PhotoFilterRenderer {
        let filters = [
            PhotoFilter(definition: Self.testManifest.filters[0],
                        subject: try CubeLUT(parsing: solidCube((1, 0, 0), title: "Red")), background: try CubeLUT(parsing: solidCube((0, 0, 1), title: "Blue"))),
            PhotoFilter(definition: Self.testManifest.filters[1],
                        subject: try CubeLUT(parsing: solidCube((0, 1, 0), title: "Green")), background: try CubeLUT(parsing: solidCube((1, 1, 0), title: "Yellow"))),
        ]
        return PhotoFilterRenderer(catalog: FilterCatalog(manifest: Self.testManifest, filters: filters), masker: masker, classifier: FixedLabels(labels: labels))
    }

    private func grayJPEG(width: Int, height: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).jpegData(withCompressionQuality: 0.9) { ctx in
            UIColor(white: 0.5, alpha: 1).setFill(); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    /// RGB of the pixel at (x, y) from the top-left.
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

    func testStrengthMixesBetweenNoChangeAndTheFullGrade() throws {
        let red = try CubeLUT(parsing: solidCube((1, 0, 0)))
        XCTAssertEqual(red.blended(strength: 1), red, "C = 100% is the grade itself")
        let half = red.blended(strength: 0.5).data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        // Entry 0 is the black corner (0,0,0): halfway to red is (0.5, 0, 0). Entry 7 is white (1,1,1): halfway is (1, 0.5, 0.5).
        XCTAssertEqual(Array(half[0..<3]), [0.5, 0, 0])
        XCTAssertEqual(Array(half[28..<31]), [1, 0.5, 0.5])
        let none = red.blended(strength: 0).data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        XCTAssertEqual(Array(none[28..<31]), [1, 1, 1], "0% changes nothing")
        XCTAssertEqual(FilterStrength.allCases.map(\.rawValue), [50, 75, 100])
        XCTAssertEqual(FilterStrength.allCases.map(\.letter), ["A", "B", "C"])
    }

    // MARK: Bundled looks

    func testAllBundledLooksLoad() throws {
        let catalog = try XCTUnwrap(FilterCatalog.bundled(), "manifest and every .cube ship in the app")
        XCTAssertEqual(catalog.filters.map(\.definition.id), ["beach_sunset", "rainforest", "nightlife", "snow_day"])
        let titles = catalog.filters.map { [$0.subject.title, $0.background.title] }
        XCTAssertEqual(titles, [["Beach Sunset Subject", "Beach Sunset"], ["Rainforest Subject", "Rainforest"],
                                ["Nightlife Subject", "Nightlife"], ["Snow Day Subject", "Snow Day"]])
        for filter in catalog.filters {
            XCTAssertEqual(filter.subject.size, 33)
            XCTAssertEqual(filter.background.size, 33)
            XCTAssertNotEqual(filter.subject.data, filter.background.data, "\(filter.definition.id): subject and rest are graded differently")
        }
    }

    func testEachSetsOwnPhotoPicksItsOwnLook() throws {
        let manifest = try XCTUnwrap(FilterManifest.bundled())
        let selector = FilterSelector(manifest: manifest)
        for filter in manifest.filters {
            XCTAssertEqual(selector.choose(features: filter.reference, labels: [:]), filter.id)
        }
    }

    func testScenesAppleRecognisesTipCloseCalls() throws {
        let selector = FilterSelector(manifest: try XCTUnwrap(FilterManifest.bundled()))
        // Halfway between the rainforest and snow-day photos' colours.
        let between = SceneFeatures(background: Self.stats(luma: 0.555, warmth: 0.046, green: 0.030, chroma: 0.106, bright: 0.103),
                                    subject: nil, subjectArea: 0)
        XCTAssertEqual(selector.choose(features: between, labels: ["snow": 0.9]), "snow_day")
        XCTAssertEqual(selector.choose(features: between, labels: ["forest": 0.9]), "rainforest")
        XCTAssertEqual(selector.choose(features: between, labels: ["sunset_sunrise": 0.9]), "beach_sunset", "whole words of multi-word labels count")
        XCTAssertEqual(selector.choose(features: between, labels: ["dog": 0.9]), "snow_day")
        // A label can't drag a bright green daytime photo into the night look.
        XCTAssertEqual(selector.choose(features: between, labels: ["nightclub": 0.9]), "rainforest")
        XCTAssertEqual(selector.labelMatch(try XCTUnwrap(selector.manifest.definition("nightlife")), ["crossbar": 1]), 0, "no partial-word matches")
    }

    // MARK: Scene measurement

    func testMeasuresBackgroundAndSubjectSeparately() {
        let side = SceneFeatures.side
        var rgba = [UInt8](repeating: 255, count: side * side * 4)
        var mask = [Float](repeating: 0, count: side * side)
        for p in 0..<(side * side) {
            if p % side < side / 2 {      // left half: red subject
                rgba[p * 4 + 1] = 0; rgba[p * 4 + 2] = 0; mask[p] = 1
            } else {                      // right half: green background
                rgba[p * 4] = 0; rgba[p * 4 + 2] = 0
            }
        }
        let f = SceneFeatures.measure(rgba: rgba, mask: mask)
        XCTAssertEqual(f.subjectArea, 0.5, accuracy: 1e-9)
        XCTAssertEqual(f.background.green, 1, accuracy: 1e-9)
        XCTAssertEqual(f.background.luma, 0.7152, accuracy: 1e-9)
        let subject = try? XCTUnwrap(f.subject)
        XCTAssertEqual(subject?.warmth ?? 0, 1, accuracy: 1e-9)
        XCTAssertEqual(subject?.green ?? 0, -0.5, accuracy: 1e-9)

        let noSubject = SceneFeatures.measure(rgba: rgba, mask: nil)
        XCTAssertNil(noSubject.subject)
        XCTAssertEqual(noSubject.subjectArea, 0)
        XCTAssertEqual(noSubject.background.chroma, 1, accuracy: 1e-9)
    }

    // MARK: Rendering

    func testSubjectAndBackgroundGetTheirOwnGrade() throws {
        let output = try renderer(LeftHalfMasker()).render(data: grayJPEG(width: 200, height: 100))
        XCTAssertTrue(output.foundSubject)
        XCTAssertEqual(output.filterID, "warm", "a grey photo is closest to the warm look")
        XCTAssertEqual(output.width, 200)
        XCTAssertEqual(output.height, 100)
        XCTAssertTrue(output.data.starts(with: [0xFF, 0xD8, 0xFF]), "JPEG")
        let subject = try pixel(output.data, x: 20, y: 50)
        XCTAssertGreaterThan(subject.r, 220); XCTAssertLessThan(subject.b, 40)
        let rest = try pixel(output.data, x: 180, y: 50)
        XCTAssertGreaterThan(rest.b, 220); XCTAssertLessThan(rest.r, 40)
    }

    func testAppleLabelsCanPickADifferentLook() throws {
        let output = try renderer(LeftHalfMasker(), labels: ["forest": 1]).render(data: grayJPEG(width: 200, height: 100))
        XCTAssertEqual(output.filterID, "cool")
        XCTAssertGreaterThan(try pixel(output.data, x: 20, y: 50).g, 220, "cool subject grade (green)")
        let rest = try pixel(output.data, x: 180, y: 50)
        XCTAssertGreaterThan(rest.r, 220); XCTAssertGreaterThan(rest.g, 220); XCTAssertLessThan(rest.b, 40)
    }

    func testAskingForALookUsesIt() throws {
        let output = try renderer(LeftHalfMasker()).render(data: grayJPEG(width: 200, height: 100), filterID: "cool")
        XCTAssertEqual(output.filterID, "cool")
        XCTAssertGreaterThan(try pixel(output.data, x: 20, y: 50).g, 220)
    }

    func testStrengthAAndBSitBetweenOriginalAndFullFilter() throws {
        let data = grayJPEG(width: 200, height: 100)
        let half = try renderer(LeftHalfMasker()).render(data: data, strength: .a)
        let three = try renderer(LeftHalfMasker()).render(data: data, strength: .b)
        // Grey (128) towards red (255, 0, 0): 50% ≈ (191, 64, 64), 75% ≈ (223, 32, 32).
        let a = try pixel(half.data, x: 20, y: 50), b = try pixel(three.data, x: 20, y: 50)
        XCTAssertEqual(Double(a.r), 191, accuracy: 14); XCTAssertEqual(Double(a.g), 64, accuracy: 14)
        XCTAssertEqual(Double(b.r), 223, accuracy: 14); XCTAssertEqual(Double(b.g), 32, accuracy: 14)
        let rest = try pixel(half.data, x: 180, y: 50)
        XCTAssertEqual(Double(rest.b), 191, accuracy: 14); XCTAssertEqual(Double(rest.r), 64, accuracy: 14)
    }

    func testEverySubjectGetsTheSubjectGradeWhetherOneTwoOrSix() throws {
        for count in [1, 2, 6] {
            // `count` subjects, each a stripe in its own slot, with background between them.
            let slot = 1 / CGFloat(count)
            let stripes = (0..<count).map { i in (CGFloat(i) * slot + slot * 0.25)...(CGFloat(i) * slot + slot * 0.75) }
            let output = try renderer(StripesMasker(stripes: stripes)).render(data: grayJPEG(width: 1200, height: 100), filterID: "warm")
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
            XCTAssertEqual(output.filterID, "warm")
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
    private func makeStore(enabled: Bool? = nil, labels: [String: Float] = [:]) throws -> (TripPhotoStore, UserDefaults, URL) {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "filters-\(UUID())"))
        if let enabled { defaults.set(enabled, forKey: TripPhotoStore.filterPreviewsKey) }
        let directory = FileManager.default.temporaryDirectory.appending(path: "filters-\(UUID())")
        let made = try self.renderer(LeftHalfMasker(), labels: labels)
        let store = TripPhotoStore(service: NoopPhotoService(), nearby: nil, directory: directory, defaults: defaults,
                                   filterManifest: Self.testManifest, filterRenderer: { made })
        return (store, defaults, directory)
    }

    @MainActor
    func testAddingAPhotoMakesALowResFilterPreviewAndRemembersTheLook() async throws {
        let (store, defaults, directory) = try makeStore(labels: ["forest": 1])
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertTrue(store.filterPreviewsEnabled, "on by default")
        let ids = await store.addReturningIDs([grayJPEG(width: 3000, height: 2000)], tripID: UUID())
        let id = try XCTUnwrap(ids.first)
        await store.finishPreviews()
        XCTAssertTrue(store.hasPreview(id))
        XCTAssertEqual(store.filterName(for: id), "Cool", "Apple's labels picked the look")
        let data = try Data(contentsOf: store.previewFileURL(id))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, TripPhotoStore.previewDimension, "low-res")
        let rest = try pixel(data, x: 900, y: 300)
        XCTAssertGreaterThan(rest.r, 220); XCTAssertLessThan(rest.b, 40)
        XCTAssertNotEqual(store.previewFileURL(id), store.fileURL(id), "the preview never replaces the album copy")

        let reopened = TripPhotoStore(service: NoopPhotoService(), nearby: nil, directory: directory, defaults: defaults,
                                      filterManifest: Self.testManifest, filterRenderer: { nil })
        XCTAssertTrue(reopened.hasPreview(id), "survives relaunch")
        XCTAssertEqual(reopened.filterName(for: id), "Cool")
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
    func testStrengthChoiceIsRemembered() throws {
        let (store, defaults, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertEqual(store.filterStrength, .c, "100% by default")
        store.setFilterStrength(.a)
        XCTAssertEqual(store.filterStrength, .a)
        let reopened = TripPhotoStore(service: NoopPhotoService(), nearby: nil, directory: directory, defaults: defaults,
                                      filterManifest: Self.testManifest, filterRenderer: { nil })
        XCTAssertEqual(reopened.filterStrength, .a)
    }

    @MainActor
    func testFilteredSaveIsFullResolutionAtTheChosenStrengthAndLeavesOriginalUntouched() async throws {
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

        store.setFilterStrength(.a)
        let halfSaved = await store.filteredFileForSaving(photo)
        let half = try XCTUnwrap(halfSaved)
        defer { try? FileManager.default.removeItem(at: half.url) }
        XCTAssertEqual(Double(try pixel(Data(contentsOf: half.url), x: 100, y: 1500).r), 191, accuracy: 14, "A = 50%")
    }

    @MainActor
    func testFilteredSaveUnavailableWithoutFilters() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "filters-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TripPhotoStore(service: NoopPhotoService(), nearby: nil, directory: directory,
                                   defaults: try XCTUnwrap(UserDefaults(suiteName: "filters-\(UUID())")),
                                   filterManifest: nil, filterRenderer: { nil })
        XCTAssertFalse(store.filtersAvailable)
        let added3 = await store.addReturningIDs([grayJPEG(width: 400, height: 300)], tripID: UUID())
        let id = try XCTUnwrap(added3.first)
        await store.finishPreviews()
        XCTAssertFalse(store.hasPreview(id))
        let result = await store.filteredFileForSaving(try XCTUnwrap(store.photos[id]))
        XCTAssertNil(result)
    }
}
