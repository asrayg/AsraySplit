import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import UniformTypeIdentifiers

/// Remembers Apple's scene analysis per image, so moving a slider doesn't rerun the Vision models.
final class CachedSceneAnalyzer: SceneAnalyzing, @unchecked Sendable {
    private let base: any SceneAnalyzing
    private let lock = NSLock()
    private var entries: [(image: CGImage, classify: Bool, result: SceneAnalysis)] = []

    init(_ base: any SceneAnalyzing) { self.base = base }

    func analyze(_ image: CGImage, classify: Bool) -> SceneAnalysis {
        lock.lock()
        if let hit = entries.first(where: { $0.image === image && ($0.classify || !classify) }) {
            lock.unlock()
            return hit.result
        }
        lock.unlock()
        let result = base.analyze(image, classify: classify)
        lock.lock()
        entries.append((image, classify, result))
        if entries.count > 24 { entries.removeFirst(entries.count - 24) }
        lock.unlock()
        return result
    }
}

/// Renders a `PhotoEdit`. The same pipeline draws the on-screen preview (small copy) and the saved photo (full
/// resolution), so what you save is what you saw:
/// look (trip look on the whole photo, or a classic look) → adjustments → rotate/flip/straighten/crop → vignette.
struct PhotoEditRenderer: Sendable {
    /// The trip looks; nil when the bundled looks are missing (then only classic looks are offered).
    let looks: PhotoFilterRenderer?

    /// Metal-backed where available; shared and thread-safe.
    static let context = CIContext(options: [.cacheIntermediates: false, .name: "PhotoEditor"])

    enum RenderError: Error { case unreadable, encodingFailed }

    struct Output: Sendable {
        let data: Data
        let width: Int
        let height: Int
        /// The trip look actually applied (resolves `.auto`), if any.
        let tripLookID: String?
    }

    init(looks: PhotoFilterRenderer?) {
        if var looks {
            looks.analyzer = CachedSceneAnalyzer(looks.analyzer)
            self.looks = looks
        } else {
            self.looks = nil
        }
    }

    // MARK: Pipeline

    /// The edited image. `analysis` is a smaller copy for Apple's models (trip looks only); `autoLookID` is the
    /// album's pick for this photo (nil = pick now).
    func image(_ edit: PhotoEdit, source: CGImage, analysis: CGImage? = nil, autoLookID: String? = nil) -> (image: CIImage, tripLookID: String?) {
        var output = CIImage(cgImage: source)
        let extent = output.extent
        var tripLookID: String?

        switch edit.look {
        case .none:
            break
        case .auto, .trip:
            if let looks {
                let requested: String? = if case .trip(let id) = edit.look { id } else { autoLookID }
                let result = looks.composite(source, analysis: analysis, filterID: requested, amount: edit.lookIntensity)
                output = result.image
                tripLookID = result.filterID
            }
        case .classic(let look):
            let styled = ClassicLookRecipe.apply(look, to: output)
            output = Self.mix(output, styled, amount: edit.lookIntensity)
        }

        output = Self.adjust(output, edit: edit, extent: extent)
        output = Self.geometry(output, crop: edit.crop, extent: extent)
        if edit[.vignette] > 0 { output = Self.vignette(output, amount: edit[.vignette]) }
        return (output, tripLookID)
    }

    /// Straight mix between two images (0 = `a`, 1 = `b`).
    static func mix(_ a: CIImage, _ b: CIImage, amount: Double) -> CIImage {
        let t = min(max(amount, 0), 1)
        if t >= 0.999 { return b }
        if t <= 0.001 { return a }
        let dissolve = CIFilter.dissolveTransition()
        dissolve.inputImage = a
        dissolve.targetImage = b
        dissolve.time = Float(t)
        return dissolve.outputImage?.cropped(to: a.extent) ?? b
    }

    static func adjust(_ input: CIImage, edit: PhotoEdit, extent: CGRect) -> CIImage {
        var image = input
        if edit[.exposure] != 0 {
            let f = CIFilter.exposureAdjust()
            f.inputImage = image
            f.ev = Float(edit[.exposure] * 1.5)
            image = f.outputImage ?? image
        }
        if edit[.warmth] != 0 || edit[.tint] != 0 {
            let f = CIFilter.temperatureAndTint()
            f.inputImage = image
            f.neutral = CIVector(x: 6500, y: 0)
            // A lower target makes the photo warmer.
            f.targetNeutral = CIVector(x: 6500 - edit[.warmth] * 2500, y: edit[.tint] * 60)
            image = f.outputImage ?? image
        }
        if edit[.highlights] != 0 || edit[.shadows] != 0 {
            let f = CIFilter.toneCurve()
            f.inputImage = image
            let s = edit[.shadows] * 0.12, h = edit[.highlights] * 0.12
            f.point0 = CGPoint(x: 0, y: 0)
            f.point1 = CGPoint(x: 0.25, y: 0.25 + s)
            f.point2 = CGPoint(x: 0.5, y: 0.5 + (s + h) / 4)
            f.point3 = CGPoint(x: 0.75, y: 0.75 + h)
            f.point4 = CGPoint(x: 1, y: 1)
            image = f.outputImage ?? image
        }
        if edit[.contrast] != 0 || edit[.saturation] != 0 {
            let f = CIFilter.colorControls()
            f.inputImage = image
            f.contrast = Float(1 + edit[.contrast] * 0.4)
            f.saturation = Float(1 + edit[.saturation])
            f.brightness = 0
            image = f.outputImage ?? image
        }
        if edit[.vibrance] != 0 {
            let f = CIFilter.vibrance()
            f.inputImage = image
            f.amount = Float(edit[.vibrance])
            image = f.outputImage ?? image
        }
        if edit[.sharpness] > 0 {
            let f = CIFilter.sharpenLuminance()
            f.inputImage = image
            f.sharpness = Float(edit[.sharpness])
            // Radius follows the photo's size so the preview and the full-size save look the same.
            f.radius = Float(max(1, 1.6 * max(extent.width, extent.height) / 1500))
            image = f.outputImage ?? image
        }
        return image.cropped(to: extent)
    }

    /// Quarter turns, flip, straighten (zoomed to fill), then the crop; the result starts at (0, 0).
    static func geometry(_ input: CIImage, crop: CropSettings, extent: CGRect) -> CIImage {
        guard !crop.isIdentity else { return input }
        var image = input.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let size = extent.size
        let turns = ((crop.quarterTurns % 4) + 4) % 4
        if turns != 0 {
            // Core Image's y axis points up, so clockwise is a negative angle.
            let rotated = image.transformed(by: CGAffineTransform(rotationAngle: -CGFloat(turns) * .pi / 2))
            image = rotated.transformed(by: CGAffineTransform(translationX: -rotated.extent.minX, y: -rotated.extent.minY))
        }
        let frame = crop.orientedSize(of: size)
        image = image.cropped(to: CGRect(origin: .zero, size: frame))
        if crop.flipped {
            image = image.transformed(by: CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -frame.width, y: 0))
        }
        if abs(crop.straighten) >= 0.01 {
            let scale = CropSettings.straightenScale(degrees: crop.straighten, frame: frame)
            let center = CGPoint(x: frame.width / 2, y: frame.height / 2)
            let transform = CGAffineTransform(translationX: center.x, y: center.y)
                .rotated(by: -CGFloat(crop.straighten) * .pi / 180)
                .scaledBy(x: scale, y: scale)
                .translatedBy(x: -center.x, y: -center.y)
            image = image.clampedToExtent().transformed(by: transform).cropped(to: CGRect(origin: .zero, size: frame))
        }
        // Normalized top-left rect → Core Image's bottom-left pixels, snapped to whole pixels.
        let r = crop.rect
        let pixels = CGRect(x: (r.minX * frame.width).rounded(), y: ((1 - r.maxY) * frame.height).rounded(),
                            width: max(1, (r.width * frame.width).rounded()), height: max(1, (r.height * frame.height).rounded()))
        let cropped = image.cropped(to: pixels)
        return cropped.transformed(by: CGAffineTransform(translationX: -pixels.minX, y: -pixels.minY))
    }

    /// Darkened corners, sized to the (cropped) photo.
    static func vignette(_ input: CIImage, amount: Double) -> CIImage {
        let extent = input.extent
        let f = CIFilter.vignetteEffect()
        f.inputImage = input
        f.center = CGPoint(x: extent.midX, y: extent.midY)
        f.radius = Float(hypot(extent.width, extent.height) * 0.42)
        f.intensity = Float(min(max(amount, 0), 1) * 0.9)
        f.falloff = 0.6
        return f.outputImage?.cropped(to: extent) ?? input
    }

    // MARK: Files

    /// Upright pixels of the photo, at most `maxPixelSize` on the long side (nil = full resolution).
    static func loadImage(_ source: CGImageSource, maxPixelSize: Int?) -> CGImage? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(w, h), maxPixelSize ?? Int.max),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func loadImage(at url: URL, maxPixelSize: Int?) -> CGImage? {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { loadImage($0, maxPixelSize: maxPixelSize) }
    }

    /// Wide-colour photos (Display P3) stay wide; everything else is sRGB.
    static func outputColorSpace(for image: CGImage) -> CGColorSpace {
        if let space = image.colorSpace, space.isWideGamutRGB, let p3 = CGColorSpace(name: CGColorSpace.displayP3) { return p3 }
        return CGColorSpace(name: CGColorSpace.sRGB)!
    }

    /// Draws the edited image into pixels.
    func cgImage(_ edit: PhotoEdit, source: CGImage, analysis: CGImage? = nil, autoLookID: String? = nil) -> (image: CGImage, tripLookID: String?)? {
        let result = image(edit, source: source, analysis: analysis, autoLookID: autoLookID)
        let extent = result.image.extent
        guard extent.width.isFinite, extent.height.isFinite, extent.width >= 1, extent.height >= 1,
              let cg = Self.context.createCGImage(result.image, from: extent, format: .RGBA8, colorSpace: Self.outputColorSpace(for: source))
        else { return nil }
        return (cg, result.tripLookID)
    }

    /// The edited photo as a JPEG, upright, with no metadata (no location), full resolution unless `maxPixelSize`.
    func render(imageAt url: URL, edit: PhotoEdit, maxPixelSize: Int? = nil, quality: Double = 0.95, autoLookID: String? = nil) throws -> Output {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw RenderError.unreadable }
        return try render(source: source, edit: edit, maxPixelSize: maxPixelSize, quality: quality, autoLookID: autoLookID)
    }

    func render(data: Data, edit: PhotoEdit, maxPixelSize: Int? = nil, quality: Double = 0.95, autoLookID: String? = nil) throws -> Output {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw RenderError.unreadable }
        return try render(source: source, edit: edit, maxPixelSize: maxPixelSize, quality: quality, autoLookID: autoLookID)
    }

    private func render(source: CGImageSource, edit: PhotoEdit, maxPixelSize: Int?, quality: Double, autoLookID: String?) throws -> Output {
        guard let image = Self.loadImage(source, maxPixelSize: maxPixelSize) else { throw RenderError.unreadable }
        let usesTripLook: Bool = switch edit.look { case .auto, .trip: true; default: false }
        let side = PhotoFilterRenderer.maskAnalysisDimension
        let analysis = usesTripLook && max(image.width, image.height) > side ? Self.loadImage(source, maxPixelSize: side) : nil
        return try autoreleasepool {
            guard let result = cgImage(edit, source: image, analysis: analysis, autoLookID: autoLookID) else { throw RenderError.encodingFailed }
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { throw RenderError.encodingFailed }
            CGImageDestinationAddImage(destination, result.image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw RenderError.encodingFailed }
            return Output(data: data as Data, width: result.image.width, height: result.image.height, tripLookID: result.tripLookID)
        }
    }
}

/// How each classic look is made: plain Core Image colour filters with our own settings.
enum ClassicLookRecipe {
    static func apply(_ look: ClassicLook, to input: CIImage) -> CIImage {
        let extent = input.extent
        var image = input
        switch look {
        case .vivid:
            image = controls(image, saturation: 1.18, contrast: 1.1)
            image = vibrance(image, 0.45)
        case .warm:
            image = temperature(image, target: 5200, tint: 6)
            image = controls(image, saturation: 1.06, contrast: 1.02)
        case .cool:
            image = temperature(image, target: 7900, tint: -4)
            image = controls(image, saturation: 0.96, contrast: 1.04)
        case .mono:
            image = controls(image, saturation: 0, contrast: 1.06)
        case .noir:
            image = controls(image, saturation: 0, contrast: 1.35, brightness: -0.03)
            image = curve(image, [(0, 0), (0.25, 0.17), (0.5, 0.48), (0.75, 0.82), (1, 1)])
        case .fade:
            image = curve(image, [(0, 0.1), (0.25, 0.3), (0.5, 0.52), (0.75, 0.74), (1, 0.93)])
            image = controls(image, saturation: 0.78, contrast: 1)
        case .chrome:
            image = controls(image, saturation: 1.22, contrast: 1.16)
            image = matrix(image, r: (1.02, 0, 0), g: (0, 1.0, 0.02), b: (0, 0.03, 1.06), bias: (0, 0, 0.01))
        case .instant:
            image = curve(image, [(0, 0.06), (0.25, 0.27), (0.5, 0.53), (0.75, 0.77), (1, 0.96)])
            image = temperature(image, target: 5800, tint: 10)
            image = controls(image, saturation: 0.86, contrast: 1.04)
        case .dramatic:
            image = controls(image, saturation: 0.92, contrast: 1.32, brightness: -0.02)
            image = curve(image, [(0, 0), (0.25, 0.2), (0.5, 0.5), (0.75, 0.8), (1, 1)])
        case .goldenHour:
            image = temperature(image, target: 4600, tint: 12)
            image = matrix(image, r: (1.06, 0.02, 0), g: (0.02, 1.0, 0), b: (0, 0, 0.9), bias: (0.015, 0.008, 0))
            image = controls(image, saturation: 1.08, contrast: 1.03, brightness: 0.01)
        }
        return image.cropped(to: extent)
    }

    private static func controls(_ image: CIImage, saturation: Float, contrast: Float, brightness: Float = 0) -> CIImage {
        let f = CIFilter.colorControls()
        f.inputImage = image
        f.saturation = saturation
        f.contrast = contrast
        f.brightness = brightness
        return f.outputImage ?? image
    }

    private static func vibrance(_ image: CIImage, _ amount: Float) -> CIImage {
        let f = CIFilter.vibrance()
        f.inputImage = image
        f.amount = amount
        return f.outputImage ?? image
    }

    private static func temperature(_ image: CIImage, target: CGFloat, tint: CGFloat) -> CIImage {
        let f = CIFilter.temperatureAndTint()
        f.inputImage = image
        f.neutral = CIVector(x: 6500, y: 0)
        f.targetNeutral = CIVector(x: target, y: tint)
        return f.outputImage ?? image
    }

    private static func curve(_ image: CIImage, _ points: [(CGFloat, CGFloat)]) -> CIImage {
        let f = CIFilter.toneCurve()
        f.inputImage = image
        f.point0 = CGPoint(x: points[0].0, y: points[0].1)
        f.point1 = CGPoint(x: points[1].0, y: points[1].1)
        f.point2 = CGPoint(x: points[2].0, y: points[2].1)
        f.point3 = CGPoint(x: points[3].0, y: points[3].1)
        f.point4 = CGPoint(x: points[4].0, y: points[4].1)
        return f.outputImage ?? image
    }

    private static func matrix(_ image: CIImage, r: (CGFloat, CGFloat, CGFloat), g: (CGFloat, CGFloat, CGFloat),
                               b: (CGFloat, CGFloat, CGFloat), bias: (CGFloat, CGFloat, CGFloat)) -> CIImage {
        let f = CIFilter.colorMatrix()
        f.inputImage = image
        f.rVector = CIVector(x: r.0, y: r.1, z: r.2, w: 0)
        f.gVector = CIVector(x: g.0, y: g.1, z: g.2, w: 0)
        f.bVector = CIVector(x: b.0, y: b.1, z: b.2, w: 0)
        f.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        f.biasVector = CIVector(x: bias.0, y: bias.1, z: bias.2, w: 0)
        return f.outputImage ?? image
    }
}
