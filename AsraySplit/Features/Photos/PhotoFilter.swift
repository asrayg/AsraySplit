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
    /// A table that changes nothing.
    static let identity: CubeLUT = {
        var floats: [Float] = []
        for b in 0..<2 { for g in 0..<2 { for r in 0..<2 { floats += [Float(r), Float(g), Float(b), 1] } } }
        return CubeLUT(title: "Identity", size: 2, data: floats.withUnsafeBufferPointer { Data(buffer: $0) })
    }()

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
            let highlight: Double = y > 0.85 ? 1 : 0
            let values: [Double] = [y, r - b, g - (r + b) / 2, max(r, g, b) - min(r, g, b), highlight]
            let raw: Float = mask?[p] ?? 0
            let m = Double(min(max(raw, 0), 1))
            area += m
            let regions: [(Int, Double)] = [(0, 1 - m), (1, m)]
            for (region, w) in regions where w > 0 {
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
    /// Grade for faces (found by Apple's face detector), when the set's edit treated faces differently from bodies.
    var faceLUT: String?
    /// Corner darkening from the set's edit.
    var vignette: Vignette?
    /// No filter at all (Food): the photo is left exactly as it is. Never picked by colour, only by its rule.
    var passthrough: Bool?

    var isPassthrough: Bool { passthrough == true }
}

/// Brightness multiplier (linear light) by distance from the centre: 1 + r2·r² + r4·r⁴, where r is 0 at the centre and
/// 1 in the corners, clamped to 0.5…1.5. Fitted from the set's after photo.
struct Vignette: Codable, Sendable, Equatable {
    var r2: Double
    var r4: Double

    func gain(atRadius r: Double, strength: Double = 1) -> Double {
        let r2Term: Double = r2 * r * r
        let r4Term: Double = r4 * r * r * r * r
        let full = min(max(1 + r2Term + r4Term, 0.5), 1.5)
        return 1 + strength * (full - 1)
    }
}

/// `Resources/Filters/photo_filters.json`.
struct FilterManifest: Codable, Sendable, Equatable {
    struct Weights: Codable, Sendable, Equatable {
        var luma, warmth, green, chroma, bright, subjectLuma, subjectWarmth: Double
    }

    /// When photos only show food and nothing else (no people, faces or animals), the look to use.
    struct FoodRule: Codable, Sendable, Equatable {
        var filterID: String
        /// How strongly Apple's labels must say "food" (sum of confidence × keyword weight).
        var minLabelScore: Double
    }

    /// Bumped whenever the looks change; previews made with an older version are made again.
    let version: Int
    /// How much the scene labels count against the colour match.
    let labelWeight: Double
    let weights: Weights
    let filters: [FilterDefinition]
    /// Added to the colour distance of looks whose reference was estimated, so a guessed profile doesn't win close calls.
    var estimatedPenalty: Double?
    var food: FoodRule?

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
        var d2: Double = w.luma * sq(b.luma - rb.luma)
        d2 += w.warmth * sq(b.warmth - rb.warmth)
        d2 += w.green * sq(b.green - rb.green)
        d2 += w.chroma * sq(b.chroma - rb.chroma)
        d2 += w.bright * sq(b.bright - rb.bright)
        if let s = features.subject, let rs = ref.subject {
            d2 += w.subjectLuma * sq(s.luma - rs.luma)
            d2 += w.subjectWarmth * sq(s.warmth - rs.warmth)
        }
        let penalty = filter.referenceEstimated == true ? (manifest.estimatedPenalty ?? 0) : 0
        return manifest.labelWeight * labelMatch(filter, labels) - d2.squareRoot() - penalty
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

    /// Food and nothing else: Apple's labels say food, and no person, face or animal was found.
    func isFoodOnly(labels: [String: Float], livingThings: Int) -> Bool {
        guard livingThings == 0, let rule = manifest.food, let food = manifest.definition(rule.filterID) else { return false }
        return labelMatch(food, labels) >= rule.minLabelScore
    }

    /// The best look's ID (ties go to the earlier filter in the manifest). `livingThings` = people + faces + animals found.
    func choose(features: SceneFeatures, labels: [String: Float], livingThings: Int = 0) -> String {
        if isFoodOnly(labels: labels, livingThings: livingThings), let rule = manifest.food { return rule.filterID }
        var best: (id: String, score: Double)?
        for filter in manifest.filters where !filter.isPassthrough {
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
    var face: CubeLUT? = nil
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
                if def.isPassthrough { return PhotoFilter(definition: def, subject: .identity, background: .identity) }
                guard let s = bundle.url(forResource: def.subjectLUT, withExtension: "cube"),
                      let b = bundle.url(forResource: def.backgroundLUT, withExtension: "cube") else { throw CocoaError(.fileNoSuchFile) }
                var face: CubeLUT?
                if let name = def.faceLUT {
                    guard let f = bundle.url(forResource: name, withExtension: "cube") else { throw CocoaError(.fileNoSuchFile) }
                    face = try CubeLUT(contentsOf: f)
                }
                return PhotoFilter(definition: def, subject: try CubeLUT(contentsOf: s), background: try CubeLUT(contentsOf: b), face: face)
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

/// What Apple's on-device models see in a photo.
struct SceneAnalysis {
    /// One soft mask (white = subject) covering every subject, however many there are; nil when the photo has none.
    var subjectMask: CIImage?
    /// Faces, in normalized image coordinates (0…1, origin bottom-left — Vision's and Core Image's convention).
    var faces: [CGRect] = []
    /// People found by the human detector (bodies, even with no face visible).
    var humans: Int = 0
    /// Animals found by the animal recognizer.
    var animals: Int = 0
    /// Scene and animal label → confidence (0…1).
    var labels: [String: Float] = [:]

    /// People, faces and animals: anything that makes a photo more than "just food".
    var livingThings: Int { max(humans, faces.count) + animals }
}

/// Runs the on-device models on a photo.
protocol SceneAnalyzing: Sendable {
    /// `classify` false skips the scene labels (the look is already chosen).
    func analyze(_ image: CGImage, classify: Bool) -> SceneAnalysis
}

/// Every Apple Vision model that helps the filter, in one pass over the same image, all on the phone:
/// - subject instances (`VNGenerateForegroundInstanceMaskRequest`, the "Lift subject" model): people, pets, objects;
/// - person segmentation, accurate (`VNGeneratePersonSegmentationRequest`): cleaner hair/skin edges and people the
///   subject model leaves out, merged into the subject mask when the photo has people;
/// - faces (`VNDetectFaceRectanglesRequest`): faces get their own grade so skin of every tone is handled the way the
///   edits handled it;
/// - people (`VNDetectHumanRectanglesRequest`): bodies even when no face is visible;
/// - scene classification (`VNClassifyImageRequest`, ~1,300 labels) and animals (`VNRecognizeAnimalsRequest`):
///   help pick the look, and tell food-only photos (no filter) from everything else.
/// Each model fails independently (e.g. older devices or the simulator); whatever works is used.
struct VisionSceneAnalyzer: SceneAnalyzing {
    func analyze(_ image: CGImage, classify: Bool) -> SceneAnalysis {
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        var analysis = SceneAnalysis()
        let size = CGSize(width: image.width, height: image.height)

        let faces = VNDetectFaceRectanglesRequest()
        if (try? handler.perform([faces])) != nil {
            analysis.faces = (faces.results ?? []).map(\.boundingBox)
        }

        let humans = VNDetectHumanRectanglesRequest()
        humans.upperBodyOnly = false
        if (try? handler.perform([humans])) != nil {
            analysis.humans = humans.results?.count ?? 0
        }

        var subjects: CIImage?
        let instances = VNGenerateForegroundInstanceMaskRequest()
        if (try? handler.perform([instances])) != nil, let observation = instances.results?.first, !observation.allInstances.isEmpty,
           let buffer = try? observation.generateScaledMaskForImage(forInstances: observation.allInstances, from: handler) {
            subjects = Self.fit(CIImage(cvPixelBuffer: buffer), to: size)
        }

        // People present (subjects or faces): add the accurate person mask.
        if subjects != nil || !analysis.faces.isEmpty || analysis.humans > 0 {
            let people = VNGeneratePersonSegmentationRequest()
            people.qualityLevel = .accurate
            people.outputPixelFormat = kCVPixelFormatType_OneComponent8
            if (try? handler.perform([people])) != nil, let buffer = people.results?.first?.pixelBuffer {
                let personMask = Self.fit(CIImage(cvPixelBuffer: buffer), to: size)
                if let current = subjects {
                    let union = CIFilter.maximumCompositing()
                    union.inputImage = personMask
                    union.backgroundImage = current
                    subjects = union.outputImage?.cropped(to: CGRect(origin: .zero, size: size)) ?? current
                } else {
                    subjects = personMask
                }
            }
        }
        analysis.subjectMask = subjects

        guard classify else { return analysis }
        let scene = VNClassifyImageRequest()
        if (try? handler.perform([scene])) != nil {
            for observation in scene.results ?? [] where observation.confidence >= 0.1 {
                analysis.labels[observation.identifier] = observation.confidence
            }
        }
        let animals = VNRecognizeAnimalsRequest()
        if (try? handler.perform([animals])) != nil {
            analysis.animals = animals.results?.count ?? 0
            for animal in animals.results ?? [] {
                for label in animal.labels {
                    let key = label.identifier.lowercased()
                    analysis.labels[key] = max(analysis.labels[key] ?? 0, label.confidence)
                }
            }
        }
        return analysis
    }

    /// Stretches a mask to cover the image (Vision returns masks at their own resolution).
    static func fit(_ mask: CIImage, to size: CGSize) -> CIImage {
        mask.transformed(by: CGAffineTransform(translationX: -mask.extent.minX, y: -mask.extent.minY))
            .transformed(by: CGAffineTransform(scaleX: size.width / mask.extent.width, y: size.height / mask.extent.height))
    }
}

// MARK: Rendering

/// Renders filtered copies of photos: picks the look (unless told which), grades the background, blends in the
/// subject grade through the subject mask and the face grade on faces, then applies the look's vignette.
struct PhotoFilterRenderer: Sendable {
    let catalog: FilterCatalog
    var analyzer: any SceneAnalyzing = VisionSceneAnalyzer()

    /// The models run on a copy this size; masks and faces are scaled up to the full image.
    static let maskAnalysisDimension = 1536
    /// Face grade area around a detected face box: an ellipse 0.42 × width and 0.55 × height from the box centre,
    /// full strength inside 75% of that, fading to nothing at its edge (the same shape the face grades were fitted on).
    static let faceRadii = CGSize(width: 0.42, height: 0.55)
    static let faceFeatherStart = 0.75
    /// Shared and thread-safe; the default working space (extended linear sRGB) keeps the blends accurate.
    private static let context = CIContext(options: [.cacheIntermediates: false])

    struct Output: Sendable {
        let data: Data
        let width: Int
        let height: Int
        let foundSubject: Bool
        let faceCount: Int
        /// The look that was applied.
        let filterID: String
    }

    enum RenderError: Error { case unreadable, encodingFailed }

    static func bundled() -> PhotoFilterRenderer? { FilterCatalog.bundled().map { PhotoFilterRenderer(catalog: $0) } }

    /// `filterID` nil = choose automatically.
    func render(imageAt url: URL, maxPixelSize: Int? = nil, quality: Double = 0.95,
                filterID: String? = nil, strength: FilterStrength = .c) throws -> Output {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw RenderError.unreadable }
        return try render(source: source, maxPixelSize: maxPixelSize, quality: quality, filterID: filterID, strength: strength)
    }

    func render(data: Data, maxPixelSize: Int? = nil, quality: Double = 0.95,
                filterID: String? = nil, strength: FilterStrength = .c) throws -> Output {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw RenderError.unreadable }
        return try render(source: source, maxPixelSize: maxPixelSize, quality: quality, filterID: filterID, strength: strength)
    }

    /// Output is a JPEG (sRGB, orientation applied, no metadata), at most `maxPixelSize` on the long side
    /// (nil = the photo's full resolution).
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
                          foundSubject: result.foundSubject, faceCount: result.faceCount, filterID: result.filterID)
        }
    }

    struct Composite {
        let image: CIImage
        let foundSubject: Bool
        let faceCount: Int
        let filterID: String
    }

    /// Background grade on the whole photo; subject grade through the subject mask; face grade on faces; vignette.
    /// A photo with no subject (landscapes, food, receipts) gets the background grade (and vignette) only.
    func composite(_ image: CGImage, analysis: CGImage? = nil, filterID: String? = nil, strength: FilterStrength = .c) -> Composite {
        composite(image, analysis: analysis, filterID: filterID, amount: strength.fraction)
    }

    /// The same at any strength from 0 (no change) to 1 (the full look) — the photo editor's intensity slider.
    func composite(_ image: CGImage, analysis: CGImage? = nil, filterID: String? = nil, amount: Double) -> Composite {
        let analysisImage = analysis ?? image
        let input = CIImage(cgImage: image)
        let extent = input.extent
        let requested = filterID.flatMap { catalog.filter($0) }
        if let requested, requested.definition.isPassthrough {
            return Composite(image: input, foundSubject: false, faceCount: 0, filterID: requested.definition.id)
        }
        let scene = analyzer.analyze(analysisImage, classify: requested == nil)
        let mask = scene.subjectMask.flatMap { $0.extent.width > 0 && $0.extent.height > 0 ? $0 : nil }
        let filter = requested ?? chooseFilter(for: analysisImage, scene: scene, mask: mask)
        if filter.definition.isPassthrough {
            // Food only: left exactly as it is.
            return Composite(image: input, foundSubject: mask != nil, faceCount: scene.faces.count, filterID: filter.definition.id)
        }
        let t = min(max(amount, 0), 1)

        var output = filter.background.blended(strength: t).apply(to: input)
        if let mask {
            let blend = CIFilter.blendWithMask()
            blend.inputImage = filter.subject.blended(strength: t).apply(to: input)
            blend.backgroundImage = output
            blend.maskImage = VisionSceneAnalyzer.fit(mask, to: extent.size).clampedToExtent()
            output = blend.outputImage ?? output
        }
        if let face = filter.face, let faces = Self.faceMask(scene.faces, in: extent) {
            let blend = CIFilter.blendWithMask()
            blend.inputImage = face.blended(strength: t).apply(to: input)
            blend.backgroundImage = output
            blend.maskImage = faces
            output = blend.outputImage ?? output
        }
        if let vignette = filter.definition.vignette, let gain = Self.vignetteGain(vignette, strength: t, size: extent.size) {
            let multiply = CIFilter.multiplyCompositing()
            multiply.inputImage = gain
            multiply.backgroundImage = output
            output = multiply.outputImage ?? output
        }
        return Composite(image: output.cropped(to: extent), foundSubject: mask != nil, faceCount: scene.faces.count, filterID: filter.definition.id)
    }

    /// Soft ellipses over each face (normalized boxes → image pixels).
    static func faceMask(_ faces: [CGRect], in extent: CGRect) -> CIImage? {
        guard !faces.isEmpty else { return nil }
        var mask = CIImage(color: .black).cropped(to: extent)
        for box in faces {
            let rect = CGRect(x: box.minX * extent.width, y: box.minY * extent.height, width: box.width * extent.width, height: box.height * extent.height)
            guard rect.width > 1, rect.height > 1 else { continue }
            let gradient = CIFilter.radialGradient()
            gradient.center = .zero
            gradient.radius0 = Float(faceFeatherStart)
            gradient.radius1 = 1
            gradient.color0 = CIColor(red: 1, green: 1, blue: 1)
            gradient.color1 = CIColor(red: 0, green: 0, blue: 0)
            guard let unit = gradient.outputImage else { continue }
            let ellipse = unit
                .transformed(by: CGAffineTransform(scaleX: rect.width * faceRadii.width, y: rect.height * faceRadii.height))
                .transformed(by: CGAffineTransform(translationX: rect.midX, y: rect.midY))
            let union = CIFilter.maximumCompositing()
            union.inputImage = ellipse
            union.backgroundImage = mask
            mask = union.outputImage?.cropped(to: extent) ?? mask
        }
        return mask
    }

    /// The vignette as an image of multipliers (64×64, scaled smoothly to the photo).
    static func vignetteGain(_ vignette: Vignette, strength: Double, size: CGSize) -> CIImage? {
        let side = 64
        var values = [Float](repeating: 1, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let nx = (Double(x) + 0.5 - Double(side) / 2) / (Double(side) / 2)
                let ny = (Double(y) + 0.5 - Double(side) / 2) / (Double(side) / 2)
                let radius: Double = (nx * nx + ny * ny).squareRoot() / 2.0.squareRoot()
                let g = Float(vignette.gain(atRadius: radius, strength: strength))
                let i = (y * side + x) * 4
                values[i] = g; values[i + 1] = g; values[i + 2] = g
            }
        }
        let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
        // No colour space: the values are used as-is in the (linear) working space, i.e. a linear-light multiplier.
        let small = CIImage(bitmapData: data, bytesPerRow: side * 4 * MemoryLayout<Float>.size,
                            size: CGSize(width: side, height: side), format: .RGBAf, colorSpace: nil)
        return small.clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: size.width / CGFloat(side), y: size.height / CGFloat(side)))
            .cropped(to: CGRect(origin: .zero, size: size))
    }

    /// Apple's labels + the subject/background colours decide the look.
    func chooseFilter(for analysis: CGImage, scene: SceneAnalysis, mask: CIImage?) -> PhotoFilter {
        let features = measure(analysis, mask: mask)
        let id = FilterSelector(manifest: catalog.manifest).choose(features: features, labels: scene.labels, livingThings: scene.livingThings)
        return catalog.filter(id) ?? catalog.filters[0]
    }

    /// Scene colours on a 64×64 copy of the photo and of the subject mask.
    func measure(_ image: CGImage, mask: CIImage?) -> SceneFeatures {
        let side = SceneFeatures.side
        let rgba = Self.pixels(of: image, side: side, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        var weights: [Float]?
        if let mask, let linear = CGColorSpace(name: CGColorSpace.linearSRGB),
           let cg = Self.context.createCGImage(VisionSceneAnalyzer.fit(mask, to: CGSize(width: side, height: side)),
                                               from: CGRect(x: 0, y: 0, width: side, height: side), format: .RGBA8, colorSpace: linear) {
            let bytes = Self.pixels(of: cg, side: side, colorSpace: linear)
            weights = (0..<(side * side)).map { Float(bytes[$0 * 4]) / 255 }
        }
        return SceneFeatures.measure(rgba: rgba, mask: weights)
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
