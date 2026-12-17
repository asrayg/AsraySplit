import CoreImage
import ImageIO
import UIKit
import XCTest
@testable import AsraySplit

/// No Vision in tests: no subject, no faces.
private struct NoScene: SceneAnalyzing {
    func analyze(_ image: CGImage, classify: Bool) -> SceneAnalysis { SceneAnalysis() }
}

final class PhotoEditModelTests: XCTestCase {
    func testEditRoundTripsThroughJSON() throws {
        var edit = PhotoEdit()
        edit.look = .classic(.noir)
        edit.setIntensity(0.6)
        edit[.exposure] = 0.4
        edit[.vignette] = 0.7
        edit.crop.setAspect(.square, imageSize: CGSize(width: 4000, height: 3000))
        edit.crop.quarterTurns = 1
        edit.crop.flipped = true
        edit.crop.straighten = -7.5
        XCTAssertEqual(try PhotoEdit.decoded(edit.encoded()), edit)
        for look in [EditLook.none, .auto, .trip("rainforest"), .classic(.goldenHour)] {
            var e = PhotoEdit(); e.look = look
            XCTAssertEqual(try PhotoEdit.decoded(e.encoded()).look, look)
        }
    }

    func testAdjustmentsClampAndZeroIsNoChange() {
        var edit = PhotoEdit()
        XCTAssertTrue(edit.isIdentity)
        edit[.contrast] = 3
        XCTAssertEqual(edit[.contrast], 1)
        edit[.sharpness] = -1
        XCTAssertEqual(edit[.sharpness], 0, "sharpness only goes up")
        edit[.contrast] = 0.001
        XCTAssertTrue(edit.isIdentity, "a value that rounds to no change is dropped")
        edit[.warmth] = -0.5
        XCTAssertEqual(edit.changedAdjustments, [.warmth])
        edit.setIntensity(4)
        XCTAssertEqual(edit.lookIntensity, 1)
    }

    func testUndoRedoAndOneUndoStepPerDrag() {
        var history = EditHistory()
        XCTAssertFalse(history.canUndo)
        // A slider drag: many live updates, one commit.
        for v in stride(from: 0.1, through: 0.5, by: 0.1) {
            var e = history.current; e[.exposure] = v; history.update(e)
        }
        history.commit()
        var e = history.current; e.look = .classic(.mono); history.apply(e)
        XCTAssertEqual(history.past.count, 2)

        history.undo()
        XCTAssertEqual(history.current.look, EditLook.none)
        XCTAssertEqual(history.current[.exposure], 0.5, accuracy: 1e-9)
        history.undo()
        XCTAssertTrue(history.current.isIdentity)
        XCTAssertFalse(history.canUndo)
        history.redo(); history.redo()
        XCTAssertEqual(history.current.look, .classic(.mono))
        XCTAssertFalse(history.canRedo)

        // A new change clears redo.
        history.undo()
        var f = history.current; f[.tint] = 0.2; history.apply(f)
        XCTAssertFalse(history.canRedo)
    }

    func testUncommittedChangeIsUndoneToo() {
        var history = EditHistory()
        var e = history.current; e[.saturation] = 0.3; history.update(e)
        XCTAssertTrue(history.canUndo)
        history.undo()
        XCTAssertTrue(history.current.isIdentity)
    }

    func testResetAllIsUndoable() {
        var start = PhotoEdit(); start.look = .classic(.fade); start[.shadows] = 0.2
        var history = EditHistory(start)
        history.resetAll()
        XCTAssertTrue(history.current.isIdentity)
        history.undo()
        XCTAssertEqual(history.current, start)
    }

    func testAspectPresetsAreCentredAndShaped() {
        let landscape = CGSize(width: 4000, height: 3000)
        let square = CropSettings.centeredRect(for: .square, in: landscape)
        XCTAssertEqual(square.width, 0.75, accuracy: 1e-9)
        XCTAssertEqual(square.height, 1, accuracy: 1e-9)
        XCTAssertEqual(square.midX, 0.5, accuracy: 1e-9)
        for preset in AspectPreset.allCases {
            let r = CropSettings.centeredRect(for: preset, in: landscape)
            XCTAssertLessThanOrEqual(r.maxX, 1 + 1e-9); XCTAssertLessThanOrEqual(r.maxY, 1 + 1e-9)
            if let ratio = preset.ratio {
                XCTAssertEqual(r.width * landscape.width / (r.height * landscape.height), ratio, accuracy: 1e-6, preset.rawValue)
                XCTAssertTrue(abs(r.width - 1) < 1e-9 || abs(r.height - 1) < 1e-9, "\(preset) uses the whole width or height")
            } else {
                XCTAssertEqual(r, CGRect(x: 0, y: 0, width: 1, height: 1))
            }
        }
        var crop = CropSettings()
        crop.setAspect(.nineSixteen, imageSize: landscape)
        XCTAssertEqual(crop.outputSize(for: landscape).width, 1688, accuracy: 1)
        XCTAssertEqual(crop.outputSize(for: landscape).height, 3000, accuracy: 1)
    }

    func testRotatingTurnsTheFrameAndTheCrop() {
        let size = CGSize(width: 4000, height: 3000)
        var crop = CropSettings()
        crop.rect = CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4)
        crop.rotate(clockwise: true, imageSize: size)
        XCTAssertEqual(crop.quarterTurns, 1)
        XCTAssertEqual(crop.orientedSize(of: size), CGSize(width: 3000, height: 4000))
        XCTAssertEqual(crop.rect.minX, 0.4, accuracy: 1e-9)
        XCTAssertEqual(crop.rect.minY, 0.1, accuracy: 1e-9)
        XCTAssertEqual(crop.rect.width, 0.4, accuracy: 1e-9)
        XCTAssertEqual(crop.rect.height, 0.3, accuracy: 1e-9)
        crop.rotate(clockwise: false, imageSize: size)
        XCTAssertEqual(crop.quarterTurns, 0)
        XCTAssertEqual(crop.rect.minX, 0.1, accuracy: 1e-9); XCTAssertEqual(crop.rect.minY, 0.2, accuracy: 1e-9)
        // Four turns come back to the start.
        var spin = CropSettings()
        for _ in 0..<4 { spin.rotate(imageSize: size) }
        XCTAssertTrue(spin.isIdentity)
        // A preset keeps its shape when the photo turns.
        var square = CropSettings()
        square.setAspect(.fourFive, imageSize: size)
        square.rotate(imageSize: size)
        let out = square.outputSize(for: size)
        XCTAssertEqual(out.width / out.height, 0.8, accuracy: 0.01)
    }

    func testFlipMirrorsTheCrop() {
        var crop = CropSettings()
        crop.rect = CGRect(x: 0.1, y: 0, width: 0.3, height: 1)
        crop.flip()
        XCTAssertTrue(crop.flipped)
        XCTAssertEqual(crop.rect.minX, 0.6, accuracy: 1e-9)
    }

    func testStraightenZoomCoversTheFrame() {
        XCTAssertEqual(CropSettings.straightenScale(degrees: 0, frame: CGSize(width: 4, height: 3)), 1, accuracy: 1e-9)
        // A square turned 45° must grow by √2 to cover itself.
        XCTAssertEqual(CropSettings.straightenScale(degrees: 45, frame: CGSize(width: 1, height: 1)), 2.0.squareRoot(), accuracy: 1e-9)
        XCTAssertEqual(CropSettings.straightenScale(degrees: -10, frame: CGSize(width: 4, height: 3)),
                       CropSettings.straightenScale(degrees: 10, frame: CGSize(width: 4, height: 3)), accuracy: 1e-12)
    }

    func testDraggingCornersKeepsShapeAndStaysInside() {
        let size = CGSize(width: 4000, height: 3000)
        var crop = CropSettings()
        crop.drag(.topLeft, to: CGPoint(x: 0.25, y: 0.5), imageSize: size)
        XCTAssertEqual(crop.rect, CGRect(x: 0.25, y: 0.5, width: 0.75, height: 0.5))
        crop.drag(.bottomRight, to: CGPoint(x: 0.26, y: 0.51), imageSize: size)
        XCTAssertEqual(crop.rect.width, CropSettings.minimumSide, accuracy: 1e-9, "never smaller than the minimum")
        var square = CropSettings()
        square.setAspect(.square, imageSize: size)
        square.drag(.bottomRight, to: CGPoint(x: 2, y: 2), imageSize: size)
        let px = CGSize(width: square.rect.width * size.width, height: square.rect.height * size.height)
        XCTAssertEqual(px.width, px.height, accuracy: 1, "square stays square")
        XCTAssertLessThanOrEqual(square.rect.maxX, 1 + 1e-9); XCTAssertLessThanOrEqual(square.rect.maxY, 1 + 1e-9)
        square.move(by: CGVector(dx: 5, dy: -5))
        XCTAssertEqual(square.rect.maxX, 1, accuracy: 1e-9); XCTAssertEqual(square.rect.minY, 0, accuracy: 1e-9)
    }

    func testOneEditFitsPhotosOfOtherShapes() {
        var crop = CropSettings()
        crop.setAspect(.square, imageSize: CGSize(width: 4000, height: 3000))
        let portrait = crop.fitted(to: CGSize(width: 3000, height: 4000))
        XCTAssertEqual(portrait.outputSize(for: CGSize(width: 3000, height: 4000)), CGSize(width: 3000, height: 3000))
        var free = CropSettings(); free.rect = CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5)
        XCTAssertEqual(free.fitted(to: CGSize(width: 10, height: 99)).rect, free.rect)
    }

    func testRemembersTheLastEditPerPhoto() {
        let defaults = UserDefaults(suiteName: "PhotoEditMemoryTests")!
        defaults.removePersistentDomain(forName: "PhotoEditMemoryTests")
        let memory = PhotoEditMemory(defaults: defaults)
        let id = UUID()
        XCTAssertNil(memory.edit(for: id))
        var edit = PhotoEdit(); edit.look = .classic(.vivid)
        memory.remember(edit, for: id)
        XCTAssertEqual(memory.edit(for: id), edit)
        memory.remember(.identity, for: id)
        XCTAssertNil(memory.edit(for: id), "an untouched photo isn't remembered")
    }
}

final class PhotoEditRendererTests: XCTestCase {
    private let renderer = PhotoEditRenderer(looks: nil)

    /// Left half red, right half blue, top 10% white.
    private func testImage(width: Int = 40, height: Int = 20) -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            UIColor(red: 0.8, green: 0.1, blue: 0.1, alpha: 1).setFill(); ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
            UIColor(red: 0.1, green: 0.1, blue: 0.8, alpha: 1).setFill(); ctx.fill(CGRect(x: width / 2, y: 0, width: width / 2, height: height))
            UIColor.white.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: width, height: max(1, height / 10)))
        }
        return image.cgImage!
    }

    private func gray(_ level: CGFloat, width: Int = 20, height: Int = 20) -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            UIColor(white: level, alpha: 1).setFill(); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }.cgImage!
    }

    /// RGB (0…255) at (x, y) from the top-left, in sRGB.
    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return (Int(bytes[0]), Int(bytes[1]), Int(bytes[2]))
    }

    private func render(_ edit: PhotoEdit, _ source: CGImage) throws -> CGImage {
        try XCTUnwrap(renderer.cgImage(edit, source: source)?.image)
    }

    func testNoEditChangesNothing() throws {
        let source = testImage()
        let out = try render(.identity, source)
        XCTAssertEqual(out.width, 40); XCTAssertEqual(out.height, 20)
        for (x, y) in [(5, 10), (35, 10), (20, 0)] {
            let a = pixel(source, x, y), b = pixel(out, x, y)
            XCTAssertEqual(a.r, b.r, accuracy: 2); XCTAssertEqual(a.g, b.g, accuracy: 2); XCTAssertEqual(a.b, b.b, accuracy: 2)
        }
    }

    func testRenderingIsDeterministic() throws {
        var edit = PhotoEdit()
        edit.look = .classic(.instant)
        edit[.exposure] = 0.3; edit[.warmth] = 0.4; edit[.vignette] = 0.5; edit[.sharpness] = 0.5
        edit.crop.straighten = 5
        let source = testImage(width: 80, height: 60)
        let a = try render(edit, source), b = try render(edit, source)
        for (x, y) in [(10, 10), (40, 30), (70, 50)] {
            XCTAssertTrue(pixel(a, x, y) == pixel(b, x, y), "same edit, same pixels at \(x),\(y)")
        }
    }

    func testRotateClockwiseMovesTheTopToTheRight() throws {
        var edit = PhotoEdit()
        edit.crop.rotate(clockwise: true, imageSize: CGSize(width: 40, height: 20))
        let out = try render(edit, testImage())
        XCTAssertEqual(out.width, 20); XCTAssertEqual(out.height, 40)
        // The white top band is now the right edge; red (left) is now the top.
        XCTAssertGreaterThan(pixel(out, 19, 20).g, 230)
        XCTAssertGreaterThan(pixel(out, 5, 5).r, 180); XCTAssertLessThan(pixel(out, 5, 5).b, 80)
        XCTAssertGreaterThan(pixel(out, 5, 35).b, 180)
    }

    func testFlipMirrorsLeftAndRight() throws {
        var edit = PhotoEdit()
        edit.crop.flip()
        let out = try render(edit, testImage())
        XCTAssertGreaterThan(pixel(out, 5, 10).b, 180, "blue is now on the left")
        XCTAssertGreaterThan(pixel(out, 35, 10).r, 180)
    }

    func testCropKeepsTheChosenPart() throws {
        var edit = PhotoEdit()
        edit.crop.rect = CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5) // bottom-right quarter: blue only
        let out = try render(edit, testImage())
        XCTAssertEqual(out.width, 20); XCTAssertEqual(out.height, 10)
        for (x, y) in [(1, 1), (18, 8)] { XCTAssertGreaterThan(pixel(out, x, y).b, 180) }
    }

    func testStraightenFillsTheCorners() throws {
        var edit = PhotoEdit()
        edit.crop.straighten = 20
        let out = try render(edit, gray(0.5, width: 60, height: 40))
        XCTAssertEqual(out.width, 60); XCTAssertEqual(out.height, 40)
        let center = pixel(out, 30, 20).g
        XCTAssertGreaterThan(center, 100)
        for (x, y) in [(0, 0), (59, 0), (0, 39), (59, 39)] {
            XCTAssertEqual(pixel(out, x, y).g, center, accuracy: 6, "no empty corner at \(x),\(y)")
        }
    }

    func testAdjustmentsMoveColourTheRightWay() throws {
        let source = gray(0.5)
        let base = pixel(try render(.identity, source), 10, 10)
        var brighter = PhotoEdit(); brighter[.exposure] = 0.5
        XCTAssertGreaterThan(pixel(try render(brighter, source), 10, 10).g, base.g + 20)
        var warmer = PhotoEdit(); warmer[.warmth] = 0.8
        let w = pixel(try render(warmer, source), 10, 10)
        XCTAssertGreaterThan(w.r - w.b, 15, "warmth adds red over blue")
        var cooler = PhotoEdit(); cooler[.warmth] = -0.8
        let c = pixel(try render(cooler, source), 10, 10)
        XCTAssertGreaterThan(c.b - c.r, 15)
        var shadows = PhotoEdit(); shadows[.shadows] = 1
        let dark = gray(0.2)
        XCTAssertGreaterThan(pixel(try render(shadows, dark), 10, 10).g, pixel(try render(.identity, dark), 10, 10).g + 8)
        var vignette = PhotoEdit(); vignette[.vignette] = 1
        let v = try render(vignette, gray(0.5, width: 100, height: 100))
        XCTAssertLessThan(pixel(v, 1, 1).g, pixel(v, 50, 50).g - 15, "corners darker than the centre")
    }

    func testMonoAndIntensity() throws {
        let source = testImage()
        var mono = PhotoEdit(); mono.look = .classic(.mono)
        let m = pixel(try render(mono, source), 5, 10)
        XCTAssertEqual(m.r, m.g, accuracy: 3); XCTAssertEqual(m.g, m.b, accuracy: 3)
        mono.setIntensity(0)
        let none = pixel(try render(mono, source), 5, 10), original = pixel(source, 5, 10)
        XCTAssertEqual(none.r, original.r, accuracy: 2)
        mono.setIntensity(0.5)
        let half = pixel(try render(mono, source), 5, 10)
        XCTAssertTrue(half.r < original.r - 10 && half.r > m.r + 10, "half intensity sits between")
    }

    func testEveryClassicLookRenders() throws {
        let source = testImage()
        for look in ClassicLook.allCases {
            var edit = PhotoEdit(); edit.look = .classic(look)
            let out = try render(edit, source)
            XCTAssertEqual(out.width, 40, look.rawValue)
        }
    }

    func testTripLookAtAnyIntensity() throws {
        // A test look that maps everything to pure green.
        var lines = ["LUT_3D_SIZE 2"]
        for _ in 0..<8 { lines.append("0 1 0") }
        let green = try CubeLUT(parsing: lines.joined(separator: "\n"))
        let def = FilterDefinition(id: "green", name: "Green", subjectLUT: "", backgroundLUT: "", keywords: [:],
                                   reference: SceneFeatures(background: RegionStats(luma: 0.5, warmth: 0, green: 0, chroma: 0, bright: 0), subject: nil, subjectArea: 0))
        let manifest = FilterManifest(version: 1, labelWeight: 0, weights: .init(luma: 1, warmth: 1, green: 1, chroma: 1, bright: 1, subjectLuma: 1, subjectWarmth: 1),
                                      filters: [def], food: nil)
        let looks = PhotoFilterRenderer(catalog: FilterCatalog(manifest: manifest, filters: [PhotoFilter(definition: def, subject: green, background: green)]),
                                        analyzer: NoScene())
        let renderer = PhotoEditRenderer(looks: looks)
        var edit = PhotoEdit(); edit.look = .trip("green")
        let full = try XCTUnwrap(renderer.cgImage(edit, source: gray(0.5))?.image)
        XCTAssertGreaterThan(pixel(full, 10, 10).g, 240); XCTAssertLessThan(pixel(full, 10, 10).r, 15)
        edit.setIntensity(0.5)
        let half = try XCTUnwrap(renderer.cgImage(edit, source: gray(0.5)))
        XCTAssertEqual(half.tripLookID, "green")
        // Grey 128 halfway to (0, 255, 0) ≈ (64, 191, 64).
        XCTAssertEqual(Double(pixel(half.image, 10, 10).r), 64, accuracy: 14)
        XCTAssertEqual(Double(pixel(half.image, 10, 10).g), 191, accuracy: 14)
        var auto = PhotoEdit(); auto.look = .auto
        XCTAssertEqual(renderer.cgImage(auto, source: gray(0.5), autoLookID: "green")?.tripLookID, "green")
    }

    func testExportIsFullResolutionUprightAndWithoutLocation() throws {
        // A 4000×3000 JPEG tagged as rotated (EXIF orientation 6) with a GPS block.
        let source = gray(0.5, width: 4000, height: 3000)
        let data = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, source, [kCGImagePropertyOrientation: 6,
                                                  kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 38.7, kCGImagePropertyGPSLatitudeRef: "N"]] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        var edit = PhotoEdit(); edit.look = .classic(.vivid)
        let out = try renderer.render(data: data as Data, edit: edit)
        XCTAssertEqual(out.width, 3000, "upright: the EXIF rotation is applied")
        XCTAssertEqual(out.height, 4000, "full resolution")
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(try XCTUnwrap(CGImageSourceCreateWithData(out.data as CFData, nil)), 0, nil) as? [CFString: Any])
        XCTAssertNil(props[kCGImagePropertyGPSDictionary], "no location in the saved copy")
        XCTAssertEqual(props[kCGImagePropertyOrientation] as? Int ?? 1, 1)

        var square = PhotoEdit(); square.crop.setAspect(.square, imageSize: CGSize(width: 3000, height: 4000))
        let cropped = try renderer.render(data: data as Data, edit: square)
        XCTAssertEqual(cropped.width, 3000); XCTAssertEqual(cropped.height, 3000)
        let preview = try renderer.render(data: data as Data, edit: edit, maxPixelSize: 1600)
        XCTAssertEqual(max(preview.width, preview.height), 1600)
    }

    func testWideColourPhotosStayWide() {
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: p3,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let wide = ctx.makeImage()!
        XCTAssertEqual(PhotoEditRenderer.outputColorSpace(for: wide).name, CGColorSpace.displayP3)
        XCTAssertEqual(PhotoEditRenderer.outputColorSpace(for: gray(0.5)).name, CGColorSpace.sRGB)
    }
}
