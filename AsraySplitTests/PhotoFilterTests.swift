import CoreImage
import ImageIO
import UIKit
import XCTest
@testable import AsraySplit

/// Stand-in for Apple's Vision models.
private struct FakeScene: SceneAnalyzing {
    var mask: @Sendable (CGImage) -> CIImage? = { _ in nil }
    var faces: [CGRect] = []
    var humans = 0
    var labels: [String: Float] = [:]
    func analyze(_ image: CGImage, classify: Bool) -> SceneAnalysis {
        SceneAnalysis(subjectMask: mask(image), faces: faces, humans: humans, labels: classify ? labels : [:])
    }
}

/// Marks the left half of any image as the subject.
@Sendable private func leftHalf(_ image: CGImage) -> CIImage? {
    let w = CGFloat(image.width), h = CGFloat(image.height)
    let white = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: w / 2, height: h))
    return white.composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: w, height: h)))
}

/// Several separate subjects: vertical stripes at the given fractions of the width (e.g. six people in a row).
private func stripes(_ ranges: [ClosedRange<CGFloat>]) -> @Sendable (CGImage) -> CIImage? {
    { image in
        let w = CGFloat(image.width), h = CGFloat(image.height)
        var mask = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        for stripe in ranges {
            let white = CIImage(color: .white).cropped(to: CGRect(x: stripe.lowerBound * w, y: 0, width: (stripe.upperBound - stripe.lowerBound) * w, height: h))
            mask = white.composited(over: mask)
        }
        return mask
    }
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
            FilterDefinition(id: "plain", name: "Food", subjectLUT: "", backgroundLUT: "", keywords: ["food": 1],
                             reference: SceneFeatures(background: stats(luma: 0.5), subject: nil, subjectArea: 0), passthrough: true),
        ],
        food: .init(filterID: "plain", minLabelScore: 0.5))

    /// Test renderer: `mask` stands in for the subject model, `faces` for the face detector, `labels` for the classifiers.
    /// The warm look optionally has a white face grade and a vignette.
    private func renderer(_ mask: @escaping @Sendable (CGImage) -> CIImage? = { _ in nil }, faces: [CGRect] = [], humans: Int = 0, labels: [String: Float] = [:],
                          whiteFaces: Bool = false, vignette: Vignette? = nil) throws -> PhotoFilterRenderer {
        var warm = Self.testManifest.filters[0]
        warm.vignette = vignette
        let filters = [
            PhotoFilter(definition: warm,
                        subject: try CubeLUT(parsing: solidCube((1, 0, 0), title: "Red")), background: try CubeLUT(parsing: solidCube((0, 0, 1), title: "Blue")),
                        face: whiteFaces ? try CubeLUT(parsing: solidCube((1, 1, 1), title: "White")) : nil),
            PhotoFilter(definition: Self.testManifest.filters[1],
                        subject: try CubeLUT(parsing: solidCube((0, 1, 0), title: "Green")), background: try CubeLUT(parsing: solidCube((1, 1, 0), title: "Yellow"))),
            PhotoFilter(definition: Self.testManifest.filters[2], subject: .identity, background: .identity),
        ]
        return PhotoFilterRenderer(catalog: FilterCatalog(manifest: Self.testManifest, filters: filters),
                                   analyzer: FakeScene(mask: mask, faces: faces, humans: humans, labels: labels))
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
        let ids: [String] = catalog.filters.map { (filter: PhotoFilter) -> String in filter.definition.id }
        XCTAssertEqual(ids, ["beach_sunset", "rainforest", "nightlife", "snow_day", "old_town", "neon_glow", "food"])
        let graded: [PhotoFilter] = catalog.filters.filter { (filter: PhotoFilter) -> Bool in !filter.definition.isPassthrough }
        let titles: [[String?]] = graded.map { (filter: PhotoFilter) -> [String?] in [filter.subject.title, filter.background.title] }
        let expectedTitles: [[String?]] = [["Beach Sunset Subject", "Beach Sunset"], ["Rainforest Subject", "Rainforest"],
                                           ["Nightlife Subject", "Nightlife"], ["Snow Day Subject", "Snow Day"],
                                           ["Old Town Subject", "Old Town"], ["Neon Glow Subject", "Neon Glow"]]
        XCTAssertEqual(titles, expectedTitles)
        let faceTitles: [String?] = graded.map { (filter: PhotoFilter) -> String? in filter.face?.title }
        let expectedFaces: [String?] = [nil, "Rainforest Face", "Nightlife Face", nil, "Old Town Face", "Neon Glow Face"]
        XCTAssertEqual(faceTitles, expectedFaces, "faces get their own grade where the edit treated them differently")
        XCTAssertNotNil(catalog.filter("snow_day")?.definition.vignette, "Snow Day keeps the edit's corner darkening")
        XCTAssertNil(catalog.filter("nightlife")?.definition.vignette)
        XCTAssertEqual(catalog.filter("food")?.definition.isPassthrough, true, "food gets no filter")
        XCTAssertEqual(catalog.manifest.food?.filterID, "food")
        for filter in graded {
            XCTAssertEqual(filter.subject.size, 33)
            XCTAssertEqual(filter.background.size, 33)
            XCTAssertNotEqual(filter.subject.data, filter.background.data, "\(filter.definition.id): subject and rest are graded differently")
        }
    }

    func testEachSetsOwnPhotoPicksItsOwnLook() throws {
        let manifest = try XCTUnwrap(FilterManifest.bundled())
        let selector = FilterSelector(manifest: manifest)
        for filter in manifest.filters where !filter.isPassthrough {
            XCTAssertEqual(selector.choose(features: filter.reference, labels: [:]), filter.id)
        }
    }

    func testFoodAndNothingElseGetsNoFilter() throws {
        let manifest = try XCTUnwrap(FilterManifest.bundled())
        let selector = FilterSelector(manifest: manifest)
        let street = try XCTUnwrap(manifest.definition("old_town")).reference
        let food: [String: Float] = ["food": 0.9, "dish": 0.6]
        XCTAssertEqual(selector.choose(features: street, labels: food), "food", "food photo, no one in it: no filter")
        XCTAssertEqual(selector.choose(features: street, labels: food, livingThings: 1), "old_town", "people eating: a normal look")
        XCTAssertEqual(selector.choose(features: street, labels: ["food": 0.2]), "old_town", "a faint food guess isn't enough")
        XCTAssertNotEqual(selector.choose(features: street, labels: [:]), "food", "never picked by colour")
    }

    func testEstimatedProfileHasToWinClearly() throws {
        let manifest = try XCTUnwrap(FilterManifest.bundled())
        let beach = try XCTUnwrap(manifest.definition("beach_sunset"))
        XCTAssertEqual(beach.referenceEstimated, true)
        let selector = FilterSelector(manifest: manifest)
        XCTAssertEqual(selector.score(beach, features: beach.reference, labels: [:]), -(manifest.estimatedPenalty ?? 0), accuracy: 1e-9)
        XCTAssertGreaterThan(manifest.estimatedPenalty ?? 0, 0)
    }

    func testFoodLookLeavesThePhotoUntouched() throws {
        let data = grayJPEG(width: 120, height: 80)
        let plain = try renderer(labels: ["food": 0.9]).render(data: data)
        XCTAssertEqual(plain.filterID, "plain")
        let p = try pixel(plain.data, x: 60, y: 40)
        XCTAssertEqual(Double(p.r), 128, accuracy: 6); XCTAssertEqual(Double(p.b), 128, accuracy: 6)
        let withPeople = try renderer(humans: 2, labels: ["food": 0.9]).render(data: data)
        XCTAssertEqual(withPeople.filterID, "warm", "people in the photo: graded as usual")
        let asked = try renderer().render(data: data, filterID: "plain")
        XCTAssertEqual(Double(try pixel(asked.data, x: 60, y: 40).b), 128, accuracy: 6)
    }

    func testScenesAppleRecognisesTipCloseCalls() throws {
        let selector = FilterSelector(manifest: try XCTUnwrap(FilterManifest.bundled()))
        // Halfway between the rainforest and snow-day photos' colours.
        let between = SceneFeatures(background: Self.stats(luma: 0.555, warmth: 0.046, green: 0.030, chroma: 0.106, bright: 0.103),
                                    subject: nil, subjectArea: 0)
        XCTAssertEqual(selector.choose(features: between, labels: ["snow": 0.9]), "snow_day")
        XCTAssertEqual(selector.choose(features: between, labels: ["forest": 0.9]), "rainforest")
        // Halfway between the beach and rainforest photos' colours: rainforest on colour alone, a sunset label tips it.
        let beachOrForest = SceneFeatures(background: Self.stats(luma: 0.57, warmth: 0.106, green: 0.013, chroma: 0.187, bright: 0.096),
                                          subject: nil, subjectArea: 0)
        XCTAssertEqual(selector.choose(features: beachOrForest, labels: [:]), "rainforest")
        XCTAssertEqual(selector.choose(features: beachOrForest, labels: ["sunset_sunrise": 0.9]), "beach_sunset", "whole words of multi-word labels count")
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
        let output = try renderer(leftHalf).render(data: grayJPEG(width: 200, height: 100))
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
        let output = try renderer(leftHalf, labels: ["forest": 1]).render(data: grayJPEG(width: 200, height: 100))
        XCTAssertEqual(output.filterID, "cool")
        XCTAssertGreaterThan(try pixel(output.data, x: 20, y: 50).g, 220, "cool subject grade (green)")
        let rest = try pixel(output.data, x: 180, y: 50)
        XCTAssertGreaterThan(rest.r, 220); XCTAssertGreaterThan(rest.g, 220); XCTAssertLessThan(rest.b, 40)
    }

    func testAskingForALookUsesIt() throws {
        let output = try renderer(leftHalf).render(data: grayJPEG(width: 200, height: 100), filterID: "cool")
        XCTAssertEqual(output.filterID, "cool")
        XCTAssertGreaterThan(try pixel(output.data, x: 20, y: 50).g, 220)
    }

    func testStrengthAAndBSitBetweenOriginalAndFullFilter() throws {
        let data = grayJPEG(width: 200, height: 100)
        let half = try renderer(leftHalf).render(data: data, strength: .a)
        let three = try renderer(leftHalf).render(data: data, strength: .b)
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
            let ranges: [ClosedRange<CGFloat>] = (0..<count).map { (i: Int) -> ClosedRange<CGFloat> in
                let start: CGFloat = CGFloat(i) * slot
                return (start + slot * 0.25)...(start + slot * 0.75)
            }
            let output = try renderer(stripes(ranges)).render(data: grayJPEG(width: 1200, height: 100), filterID: "warm")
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
        do {
            let output = try renderer().render(data: grayJPEG(width: 120, height: 80))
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
        let full = try renderer(leftHalf).render(data: data)
        XCTAssertEqual(full.width, 4000, "saved copies stay full resolution")
        XCTAssertEqual(full.height, 3000)
        let preview = try renderer(leftHalf).render(data: data, maxPixelSize: 1024)
        XCTAssertEqual(max(preview.width, preview.height), 1024)
        let subject = try pixel(full.data, x: 100, y: 1500)
        XCTAssertGreaterThan(subject.r, 220, "mask analysed at low res is scaled to the full image")
        let rest = try pixel(full.data, x: 3900, y: 1500)
        XCTAssertGreaterThan(rest.b, 220)
    }

    func testRejectsGarbage() throws {
        XCTAssertThrowsError(try renderer().render(data: Data("not an image".utf8)))
    }

    func testFacesGetTheFaceGrade() throws {
        // A face on the left person: box centred at (15%, 50%), 20% × 40% of the frame (normalized, origin bottom-left).
        let face = CGRect(x: 0.05, y: 0.3, width: 0.2, height: 0.4)
        let output = try renderer(leftHalf, faces: [face], whiteFaces: true).render(data: grayJPEG(width: 200, height: 100))
        XCTAssertEqual(output.faceCount, 1)
        let skin = try pixel(output.data, x: 30, y: 50)
        XCTAssertGreaterThan(skin.r, 235); XCTAssertGreaterThan(skin.g, 235); XCTAssertGreaterThan(skin.b, 235)
        let body = try pixel(output.data, x: 80, y: 50)
        XCTAssertGreaterThan(body.r, 220); XCTAssertLessThan(body.g, 40, "rest of the subject keeps the subject grade")
        // A look without a face grade ignores faces.
        let plain = try renderer(leftHalf, faces: [face]).render(data: grayJPEG(width: 200, height: 100))
        XCTAssertLessThan(try pixel(plain.data, x: 30, y: 50).g, 40)
    }

    func testVignetteDarkensCornersNotTheCentre() throws {
        XCTAssertEqual(Vignette(r2: -0.5, r4: 0).gain(atRadius: 1), 0.5, accuracy: 1e-9)
        XCTAssertEqual(Vignette(r2: -2, r4: 0).gain(atRadius: 1), 0.5, accuracy: 1e-9, "clamped")
        XCTAssertEqual(Vignette(r2: -0.5, r4: 0).gain(atRadius: 1, strength: 0.5), 0.75, accuracy: 1e-9)
        let output = try renderer(vignette: Vignette(r2: -0.5, r4: 0)).render(data: grayJPEG(width: 200, height: 100))
        XCTAssertGreaterThan(try pixel(output.data, x: 100, y: 50).b, 245, "centre untouched")
        // Corner: ~0.54× light → sRGB ≈ 194.
        XCTAssertEqual(Double(try pixel(output.data, x: 2, y: 2).b), 194, accuracy: 20)
        XCTAssertNil(PhotoFilterRenderer.faceMask([], in: CGRect(x: 0, y: 0, width: 10, height: 10)))
    }

    // MARK: Store: previews + filtered saving

    @MainActor
    private func makeStore(enabled: Bool? = nil, labels: [String: Float] = [:], service: NoopPhotoService? = nil) throws -> (TripPhotoStore, UserDefaults, URL) {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "filters-\(UUID())"))
        if let enabled { defaults.set(enabled, forKey: TripPhotoStore.filterPreviewsKey) }
        let directory = FileManager.default.temporaryDirectory.appending(path: "filters-\(UUID())")
        let made = try self.renderer(leftHalf, labels: labels)
        let store = TripPhotoStore(service: service ?? NoopPhotoService(), nearby: nil, directory: directory, defaults: defaults,
                                   filterManifest: Self.testManifest, filterRenderer: { made })
        return (store, defaults, directory)
    }

    @MainActor
    func testAddingAPhotoMakesALowResFilterPreviewAndRemembersTheLook() async throws {
        let service = NoopPhotoService()
        let (store, defaults, directory) = try makeStore(labels: ["forest": 1], service: service)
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
        // Whether or not the test machine is on Wi-Fi (which triggers an upload), the preview never goes up.
        await store.sync(tripIDs: [], allowCellular: true)
        XCTAssertFalse(service.uploads.contains(data), "the filtered preview is never uploaded")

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
    func testPreviewsFromAnOlderSetOfLooksAreRemade() async throws {
        let (store, defaults, directory) = try makeStore(labels: ["forest": 1])
        defer { try? FileManager.default.removeItem(at: directory) }
        let added = await store.addReturningIDs([grayJPEG(width: 800, height: 600)], tripID: UUID())
        let id = try XCTUnwrap(added.first)
        await store.finishPreviews()
        XCTAssertTrue(store.hasPreview(id))

        let m = Self.testManifest
        let newer = FilterManifest(version: m.version + 1, labelWeight: m.labelWeight, weights: m.weights, filters: m.filters,
                                   estimatedPenalty: m.estimatedPenalty, food: m.food)
        let made = try self.renderer(leftHalf)
        let reopened = TripPhotoStore(service: NoopPhotoService(), nearby: nil, directory: directory, defaults: defaults,
                                      filterManifest: newer, filterRenderer: { made })
        XCTAssertFalse(reopened.hasPreview(id), "made with older looks: dropped")
        XCTAssertNil(reopened.filterName(for: id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: reopened.previewFileURL(id).path))
        reopened.ensurePreviews([id])
        await reopened.finishPreviews()
        XCTAssertEqual(reopened.filterName(for: id), "Warm", "re-picked with the current looks")

        let again = TripPhotoStore(service: NoopPhotoService(), nearby: nil, directory: directory, defaults: defaults,
                                   filterManifest: newer, filterRenderer: { nil })
        XCTAssertTrue(again.hasPreview(id), "current previews are kept")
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
