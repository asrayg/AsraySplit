import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// A 3D colour lookup table parsed from an Adobe/Resolve `.cube` file.
struct CubeLUT: Sendable, Equatable {
    let title: String?
    let size: Int
    /// RGBA float32 with red varying fastest, then green, then blue — the order `.cube` files list entries in
    /// and the layout `CIColorCubeWithColorSpace` expects.
    let data: Data

    enum ParseError: Error, Equatable {
        case missingSize
        case unsupportedSize(Int)
        case oneDimensional
        /// Only the default 0…1 input domain is supported.
        case unsupportedDomain
        case badLine(Int)
        case wrongEntryCount(expected: Int, found: Int)
    }

    /// Core Image accepts cubes up to 64 per side.
    static let maxSize = 64

    init(title: String?, size: Int, data: Data) {
        self.title = title
        self.size = size
        self.data = data
    }

    init(parsing text: String) throws {
        var title: String?
        var size: Int?
        var rgba: [Float] = []
        for (index, rawLine) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            switch parts[0] {
            case "TITLE":
                title = String(line.dropFirst(5)).trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"")))
            case "LUT_3D_SIZE":
                guard parts.count == 2, let n = Int(parts[1]) else { throw ParseError.badLine(index + 1) }
                guard (2...Self.maxSize).contains(n) else { throw ParseError.unsupportedSize(n) }
                size = n
                rgba.reserveCapacity(n * n * n * 4)
            case "LUT_1D_SIZE":
                throw ParseError.oneDimensional
            case "DOMAIN_MIN", "DOMAIN_MAX", "LUT_3D_INPUT_RANGE":
                let values = parts.dropFirst().compactMap { Float($0) }
                let expected: Float = parts[0] == "DOMAIN_MIN" ? 0 : 1
                switch parts[0] {
                case "LUT_3D_INPUT_RANGE": guard values == [0, 1] else { throw ParseError.unsupportedDomain }
                default: guard values.count == 3, values.allSatisfy({ $0 == expected }) else { throw ParseError.unsupportedDomain }
                }
            default:
                guard parts.count == 3, let r = Float(parts[0]), let g = Float(parts[1]), let b = Float(parts[2]) else {
                    throw ParseError.badLine(index + 1)
                }
                rgba.append(contentsOf: [r, g, b, 1])
            }
        }
        guard let size else { throw ParseError.missingSize }
        let expected = size * size * size
        guard rgba.count == expected * 4 else { throw ParseError.wrongEntryCount(expected: expected, found: rgba.count / 4) }
        self.init(title: title, size: size, data: rgba.withUnsafeBufferPointer { Data(buffer: $0) })
    }

    init(contentsOf url: URL) throws {
        try self.init(parsing: String(contentsOf: url, encoding: .utf8))
    }

    /// Applies the table to an image. Lookups happen on sRGB-encoded values, which is what `.cube` grades expect.
    func apply(to image: CIImage) -> CIImage {
        let filter = CIFilter.colorCubeWithColorSpace()
        filter.inputImage = image
        filter.cubeDimension = Float(size)
        filter.cubeData = data
        if let sRGB = CGColorSpace(name: CGColorSpace.sRGB) { filter.colorSpace = sRGB }
        return filter.outputImage ?? image
    }
}

extension CubeLUT {
    /// This grade at partial strength: every entry moved `strength` of the way from "no change" to the grade.
    /// Mixing happens on sRGB-encoded values, the same as laying the filtered photo over the original at that opacity.
    func blended(strength: Double) -> CubeLUT {
        let t = Float(min(max(strength, 0), 1))
        guard t < 1 else { return self }
        var floats = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let n = size
        let step = 1 / Float(n - 1)
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    let i = ((b * n + g) * n + r) * 4
                    let identity = (Float(r) * step, Float(g) * step, Float(b) * step)
                    floats[i] = identity.0 + t * (floats[i] - identity.0)
                    floats[i + 1] = identity.1 + t * (floats[i + 1] - identity.1)
                    floats[i + 2] = identity.2 + t * (floats[i + 2] - identity.2)
                }
            }
        }
        return CubeLUT(title: title, size: size, data: floats.withUnsafeBufferPointer { Data(buffer: $0) })
    }
}

/// How strongly the filter is applied. A/B/C in the photo viewer.
enum FilterStrength: Int, CaseIterable, Codable, Sendable, Identifiable {
    case a = 50, b = 75, c = 100

    var id: Int { rawValue }
    var fraction: Double { Double(rawValue) / 100 }
    var letter: String {
        switch self {
        case .a: return "A"
        case .b: return "B"
        case .c: return "C"
        }
    }
}

// MARK: Scene description

/// Colour profile of one region of a photo (values are sRGB-encoded, 0…1).
struct RegionStats: Codable, Sendable, Equatable {
    var luma: Double
    /// Red minus blue: sunsets and tungsten light are positive, snow and shade are near zero.
    var warmth: Double
    /// Green minus the red/blue average: foliage is positive, magenta club light is negative.
    var green: Double
    /// Average colourfulness (max − min channel).
    var chroma: Double
    /// Share of near-white pixels (snow, overcast sky, blown highlights).
    var bright: Double
}

/// What a photo looks like: its background, its subject(s) if it has any, and how much of the frame they fill.
struct SceneFeatures: Codable, Sendable, Equatable {
    var background: RegionStats
    var subject: RegionStats?
    var subjectArea: Double

    /// Measured on a side×side copy (same as the tool that produced the filters' reference profiles).
    static let side = 64

    /// `rgba` is side×side×4 sRGB bytes; `mask` is side×side subject weights 0…1 (nil when the photo has no subject).
    static func measure(rgba: [UInt8], mask: [Float]?) -> SceneFeatures {
        let count = side * side
        var sums = [[Double]](repeating: [Double](repeating: 0, count: 5), count: 2)   // [background, subject]
        var weights = [0.0, 0.0]
        var area = 0.0
        for p in 0..<min(count, rgba.count / 4) {
            let r = Double(rgba[p * 4]) / 255, g = Double(rgba[p * 4 + 1]) / 255, b = Double(rgba[p * 4 + 2]) / 255
            let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let values = [y, r - b, g - (r + b) / 2, max(r, g, b) - min(r, g, b), y > 0.85 ? 1 : 0]
            let m = Double(min(max(mask?[p] ?? 0, 0), 1))
            area += m
            for (region, w) in [(0, 1 - m), (1, m)] where w > 0 {
                weights[region] += w
                for k in 0..<5 { sums[region][k] += values[k] * w }
            }
        }
        func stats(_ region: Int) -> RegionStats? {
            guard weights[region] >= 1 else { return nil }
            let s = sums[region].map { $0 / weights[region] }
            return RegionStats(luma: s[0], warmth: s[1], green: s[2], chroma: s[3], bright: s[4])
        }
        return SceneFeatures(background: stats(0) ?? stats(1) ?? RegionStats(luma: 0, warmth: 0, green: 0, chroma: 0, bright: 0),
                             subject: stats(1), subjectArea: area / Double(count))
    }
}

// MARK: Filter catalog

/// One look, made from a before/after set: a grade for the subject(s) and one for everything else, plus what
/// kind of photo it was made for (used to pick it automatically).
struct FilterDefinition: Codable, Sendable, Identifiable, Equatable {
    let id: String
    let name: String
    let subjectLUT: String
    let backgroundLUT: String
    /// Apple scene-classifier words that point to this look (matched against whole words of the label), with weights.
    let keywords: [String: Double]
    /// Colour profile of the set's "before" photo.
    let reference: SceneFeatures
    /// True when no "before" photo was available and the profile was set by hand.
    var referenceEstimated: Bool?
}

/// `Resources/Filters/photo_filters.json`.
struct FilterManifest: Codable, Sendable, Equatable {
    struct Weights: Codable, Sendable, Equatable {
        var luma, warmth, green, chroma, bright, subjectLuma, subjectWarmth: Double
    }

    let version: Int
    /// How much the scene labels count against the colour match.
    let labelWeight: Double
    let weights: Weights
    let filters: [FilterDefinition]

    static let resourceName = "photo_filters"

    static func bundled(_ bundle: Bundle = .main) -> FilterManifest? {
        guard let url = bundle.url(forResource: resourceName, withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        do {
            let manifest = try JSONDecoder().decode(FilterManifest.self, from: data)
            return manifest.filters.isEmpty ? nil : manifest
        } catch {
            Log.app.error("Photo filter manifest could not be read")
            return nil
        }
    }

    func definition(_ id: String) -> FilterDefinition? { filters.first { $0.id == id } }
}

/// Picks the look that suits a photo best: how close its background and subject colours are to each set's
/// "before" photo, plus what Apple's scene classifier sees (forest, snow, nightclub, dog, …).
struct FilterSelector: Sendable {
    let manifest: FilterManifest

    func score(_ filter: FilterDefinition, features: SceneFeatures, labels: [String: Float]) -> Double {
        let w = manifest.weights, ref = filter.reference
        let b = features.background, rb = ref.background
        var d2 = w.luma * sq(b.luma - rb.luma) + w.warmth * sq(b.warmth - rb.warmth) + w.green * sq(b.green - rb.green)
            + w.chroma * sq(b.chroma - rb.chroma) + w.bright * sq(b.bright - rb.bright)
        if let s = features.subject, let rs = ref.subject {
            d2 += w.subjectLuma * sq(s.luma - rs.luma) + w.subjectWarmth * sq(s.warmth - rs.warmth)
        }
        return manifest.labelWeight * labelMatch(filter, labels) - d2.squareRoot()
    }

    /// Sum of confidence × keyword weight over the labels that name this look, capped so labels can't drown out colour.
    func labelMatch(_ filter: FilterDefinition, _ labels: [String: Float]) -> Double {
        var total = 0.0
        for (identifier, confidence) in labels {
            let words = identifier.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
            let best = words.compactMap { filter.keywords[$0] }.max() ?? 0
            total += Double(confidence) * best
        }
        return min(total, 1.5)
    }

    /// The best look's ID (ties go to the earlier filter in the manifest).
    func choose(features: SceneFeatures, labels: [String: Float]) -> String {
        var best: (id: String, score: Double)?
        for filter in manifest.filters {
            let s = score(filter, features: features, labels: labels)
            if best == nil || s > best!.score { best = (filter.id, s) }
        }
        return best?.id ?? manifest.filters[0].id
    }

    private func sq(_ x: Double) -> Double { x * x }
}

/// A look with its two tables loaded.
struct PhotoFilter: Sendable {
    let definition: FilterDefinition
    let subject: CubeLUT
    let background: CubeLUT
}

/// Every bundled look, ready to render.
struct FilterCatalog: Sendable {
    let manifest: FilterManifest
    let filters: [PhotoFilter]

    init(manifest: FilterManifest, filters: [PhotoFilter]) {
        self.manifest = manifest
        self.filters = filters
    }

    /// Loads the manifest and every `.cube` it names. Nil if anything is missing or unreadable.
    static func bundled(_ bundle: Bundle = .main) -> FilterCatalog? {
        guard let manifest = FilterManifest.bundled(bundle) else {
            Log.app.error("Bundled photo filters are missing")
            return nil
        }
        do {
            let filters = try manifest.filters.map { def -> PhotoFilter in
                guard let s = bundle.url(forResource: def.subjectLUT, withExtension: "cube"),
                      let b = bundle.url(forResource: def.backgroundLUT, withExtension: "cube") else { throw CocoaError(.fileNoSuchFile) }
                return PhotoFilter(definition: def, subject: try CubeLUT(contentsOf: s), background: try CubeLUT(contentsOf: b))
            }
            return FilterCatalog(manifest: manifest, filters: filters)
        } catch {
            Log.app.error("Bundled photo filter could not be read")
            return nil
        }
    }

    func filter(_ id: String) -> PhotoFilter? { filters.first { $0.definition.id == id } }
}

// MARK: Apple's on-device models

/// Finds the photo's subject(s).
protocol SubjectMasking: Sendable {
    /// One soft mask (white = subject) covering every subject in the photo, however many there are,
    /// or nil when the photo has none.
    func subjectMask(for image: CGImage) throws -> CIImage?
}

/// Apple's on-device subject model (the one behind "Lift subject" in Photos). Runs entirely on the phone.
struct VisionSubjectMasker: SubjectMasking {
    func subjectMask(for image: CGImage) throws -> CIImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        // `allInstances` is every subject found (0, 1, 2, 6, …); they're merged into one mask.
        guard let observation = request.results?.first, !observation.allInstances.isEmpty else { return nil }
        let buffer = try observation.generateScaledMaskForImage(forInstances: observation.allInstances, from: handler)
        return CIImage(cvPixelBuffer: buffer)
    }
}

/// Describes the scene in words.
protocol SceneClassifying: Sendable {
    /// Label identifier → confidence (0…1).
    func labels(for image: CGImage) throws -> [String: Float]
}

/// Apple's on-device image classifier (beach, forest, snow, nightclub, dog, … ~1,300 labels).
struct VisionSceneClassifier: SceneClassifying {
    func labels(for image: CGImage) throws -> [String: Float] {
        let request = VNClassifyImageRequest()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        var labels: [String: Float] = [:]
        for observation in request.results ?? [] where observation.confidence >= 0.1 {
            labels[observation.identifier] = observation.confidence
        }
        return labels
    }
}

// MARK: Rendering

/// Renders filtered copies of photos: picks the look (unless told which), grades the background, and blends the
/// subject grade in through the subject mask.
struct PhotoFilterRenderer: Sendable {
    let catalog: FilterCatalog
    var masker: any SubjectMasking = VisionSubjectMasker()
    var classifier: any SceneClassifying = VisionSceneClassifier()

    /// Subject detection and scene analysis run on a copy this size; the mask is scaled up to the full image.
    static let maskAnalysisDimension = 1536
    /// Shared and thread-safe; the default working space (extended linear sRGB) keeps the blend accurate.
    private static let context = CIContext(options: [.cacheIntermediates: false])

    struct Output: Sendable {
        let data: Data
        let width: Int
        let height: Int
        let foundSubject: Bool
        /// The look that was applied.
        let filterID: String
    }

    enum RenderError: Error { case unreadable, encodingFailed }

    static func bundled() -> PhotoFilterRenderer? { FilterCatalog.bundled().map { PhotoFilterRenderer(catalog: $0) } }

    /// `filterID` nil = choose automatically.
    func render(imageAt url: URL, maxPixelSize: Int? = nil, quality: Double = 0.92,
                filterID: String? = nil, strength: FilterStrength = .c) throws -> Output {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw RenderError.unreadable }
        return try render(source: source, maxPixelSize: maxPixelSize, quality: quality, filterID: filterID, strength: strength)
    }

    func render(data: Data, maxPixelSize: Int? = nil, quality: Double = 0.92,
                filterID: String? = nil, strength: FilterStrength = .c) throws -> Output {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw RenderError.unreadable }
        return try render(source: source, maxPixelSize: maxPixelSize, quality: quality, filterID: filterID, strength: strength)
    }

    /// Output is a JPEG (sRGB, orientation applied, no metadata), at most `maxPixelSize` on the long side.
    private func render(source: CGImageSource, maxPixelSize: Int?, quality: Double, filterID: String?, strength: FilterStrength) throws -> Output {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else {
            throw RenderError.unreadable
        }
        let longSide = min(max(w, h), maxPixelSize ?? Int.max)
        guard let image = Self.image(from: source, maxPixelSize: longSide) else { throw RenderError.unreadable }
        let analysis = longSide <= Self.maskAnalysisDimension ? image : (Self.image(from: source, maxPixelSize: Self.maskAnalysisDimension) ?? image)
        return try autoreleasepool {
            let result = composite(image, analysis: analysis, filterID: filterID, strength: strength)
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let rendered = Self.context.createCGImage(result.image, from: CGRect(x: 0, y: 0, width: image.width, height: image.height),
                                                            format: .RGBA8, colorSpace: space) else { throw RenderError.encodingFailed }
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { throw RenderError.encodingFailed }
            CGImageDestinationAddImage(destination, rendered, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw RenderError.encodingFailed }
            return Output(data: data as Data, width: rendered.width, height: rendered.height,
                          foundSubject: result.foundSubject, filterID: result.filterID)
        }
    }

    struct Composite {
        let image: CIImage
        let foundSubject: Bool
        let filterID: String
    }

    /// Background grade on the whole photo; where the mask finds subjects, the subject grade instead.
    /// A photo with no subject (landscapes, food, receipts) gets the background grade only.
    func composite(_ image: CGImage, analysis: CGImage? = nil, filterID: String? = nil, strength: FilterStrength = .c) -> Composite {
        let analysisImage = analysis ?? image
        let input = CIImage(cgImage: image)
        let mask: CIImage?
        do {
            mask = try masker.subjectMask(for: analysisImage)
        } catch {
            // e.g. the model isn't available on this device — treat the photo as having no subject.
            Log.app.notice("Subject detection unavailable")
            mask = nil
        }
        let usableMask = mask.flatMap { $0.extent.width > 0 && $0.extent.height > 0 ? $0 : nil }
        let filter = (filterID.flatMap { catalog.filter($0) }) ?? chooseFilter(for: analysisImage, mask: usableMask)
        let background = filter.background.blended(strength: strength.fraction).apply(to: input)
        guard let usableMask else { return Composite(image: background.cropped(to: input.extent), foundSubject: false, filterID: filter.definition.id) }
        let blend = CIFilter.blendWithMask()
        blend.inputImage = filter.subject.blended(strength: strength.fraction).apply(to: input)
        blend.backgroundImage = background
        blend.maskImage = Self.scale(usableMask, to: input.extent.size).clampedToExtent()
        return Composite(image: (blend.outputImage ?? background).cropped(to: input.extent), foundSubject: true, filterID: filter.definition.id)
    }

    /// Apple's classifier + the subject/background colours decide the look.
    func chooseFilter(for analysis: CGImage, mask: CIImage?) -> PhotoFilter {
        let features = measure(analysis, mask: mask)
        let labels: [String: Float]
        do { labels = try classifier.labels(for: analysis) } catch {
            Log.app.notice("Scene classification unavailable")
            labels = [:]
        }
        let id = FilterSelector(manifest: catalog.manifest).choose(features: features, labels: labels)
        return catalog.filter(id) ?? catalog.filters[0]
    }

    /// Scene colours on a 64×64 copy of the photo and of the subject mask.
    func measure(_ image: CGImage, mask: CIImage?) -> SceneFeatures {
        let side = SceneFeatures.side
        let rgba = Self.pixels(of: image, side: side, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        var weights: [Float]?
        if let mask, let linear = CGColorSpace(name: CGColorSpace.linearSRGB),
           let cg = Self.context.createCGImage(Self.scale(mask, to: CGSize(width: side, height: side)),
                                               from: CGRect(x: 0, y: 0, width: side, height: side), format: .RGBA8, colorSpace: linear) {
            let bytes = Self.pixels(of: cg, side: side, colorSpace: linear)
            weights = (0..<(side * side)).map { Float(bytes[$0 * 4]) / 255 }
        }
        return SceneFeatures.measure(rgba: rgba, mask: weights)
    }

    private static func scale(_ mask: CIImage, to size: CGSize) -> CIImage {
        mask.transformed(by: CGAffineTransform(translationX: -mask.extent.minX, y: -mask.extent.minY))
            .transformed(by: CGAffineTransform(scaleX: size.width / mask.extent.width, y: size.height / mask.extent.height))
    }

    /// side×side RGBA8 bytes, top row first.
    private static func pixels(of image: CGImage, side: Int, colorSpace: CGColorSpace?) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        guard let space = colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) else { return bytes }
        bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return bytes
    }

    private static func image(from source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
