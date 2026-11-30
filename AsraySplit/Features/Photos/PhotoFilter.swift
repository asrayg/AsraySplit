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

/// The album filter: one grade for the photo's subject (people, pets, objects in focus) and one for everything else.
struct SubjectFilter: Sendable {
    let name: String
    let subject: CubeLUT
    let background: CubeLUT

    /// Beach Sunset: `beach_sunset_subject.cube` on the subject, `beach_sunset.cube` on the rest.
    static func bundled(_ bundle: Bundle = .main) -> SubjectFilter? {
        guard let subjectURL = bundle.url(forResource: "beach_sunset_subject", withExtension: "cube"),
              let backgroundURL = bundle.url(forResource: "beach_sunset", withExtension: "cube") else {
            Log.app.error("Bundled photo filter is missing")
            return nil
        }
        do {
            return SubjectFilter(name: "Beach Sunset", subject: try CubeLUT(contentsOf: subjectURL), background: try CubeLUT(contentsOf: backgroundURL))
        } catch {
            Log.app.error("Bundled photo filter could not be read")
            return nil
        }
    }

    static func isBundled(_ bundle: Bundle = .main) -> Bool {
        bundle.url(forResource: "beach_sunset_subject", withExtension: "cube") != nil
            && bundle.url(forResource: "beach_sunset", withExtension: "cube") != nil
    }
}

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

/// Renders filtered copies of photos: background grade everywhere, subject grade blended in through the subject mask.
struct PhotoFilterRenderer: Sendable {
    let filter: SubjectFilter
    var masker: any SubjectMasking = VisionSubjectMasker()

    /// Subject detection runs on a copy this size; the mask is scaled up to the full image.
    static let maskAnalysisDimension = 1536
    /// Shared and thread-safe; the default working space (extended linear sRGB) keeps the blend accurate.
    private static let context = CIContext(options: [.cacheIntermediates: false])

    struct Output: Sendable {
        let data: Data
        let width: Int
        let height: Int
        let foundSubject: Bool
    }

    enum RenderError: Error { case unreadable, encodingFailed }

    static func bundled() -> PhotoFilterRenderer? { SubjectFilter.bundled().map { PhotoFilterRenderer(filter: $0) } }

    func render(imageAt url: URL, maxPixelSize: Int? = nil, quality: Double = 0.92) throws -> Output {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw RenderError.unreadable }
        return try render(source: source, maxPixelSize: maxPixelSize, quality: quality)
    }

    func render(data: Data, maxPixelSize: Int? = nil, quality: Double = 0.92) throws -> Output {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw RenderError.unreadable }
        return try render(source: source, maxPixelSize: maxPixelSize, quality: quality)
    }

    /// Output is a JPEG (sRGB, orientation applied, no metadata), at most `maxPixelSize` on the long side.
    private func render(source: CGImageSource, maxPixelSize: Int?, quality: Double) throws -> Output {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else {
            throw RenderError.unreadable
        }
        let longSide = min(max(w, h), maxPixelSize ?? Int.max)
        guard let image = Self.image(from: source, maxPixelSize: longSide) else { throw RenderError.unreadable }
        let analysis = longSide <= Self.maskAnalysisDimension ? image : (Self.image(from: source, maxPixelSize: Self.maskAnalysisDimension) ?? image)
        return try autoreleasepool {
            let (output, foundSubject) = composite(image, analysis: analysis)
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let rendered = Self.context.createCGImage(output, from: CGRect(x: 0, y: 0, width: image.width, height: image.height),
                                                            format: .RGBA8, colorSpace: space) else { throw RenderError.encodingFailed }
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { throw RenderError.encodingFailed }
            CGImageDestinationAddImage(destination, rendered, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw RenderError.encodingFailed }
            return Output(data: data as Data, width: rendered.width, height: rendered.height, foundSubject: foundSubject)
        }
    }

    /// Background grade on the whole photo; where the mask finds a subject, the subject grade instead.
    /// A photo with no subject (landscapes, food, receipts) gets the background grade only.
    func composite(_ image: CGImage, analysis: CGImage? = nil) -> (CIImage, foundSubject: Bool) {
        let input = CIImage(cgImage: image)
        let background = filter.background.apply(to: input)
        let mask: CIImage?
        do {
            mask = try masker.subjectMask(for: analysis ?? image)
        } catch {
            // e.g. the model isn't available on this device — fall back to the background grade.
            Log.app.notice("Subject detection unavailable")
            mask = nil
        }
        guard let mask, mask.extent.width > 0, mask.extent.height > 0 else { return (background.cropped(to: input.extent), false) }
        let scaled = mask
            .transformed(by: CGAffineTransform(translationX: -mask.extent.minX, y: -mask.extent.minY))
            .transformed(by: CGAffineTransform(scaleX: input.extent.width / mask.extent.width, y: input.extent.height / mask.extent.height))
            .clampedToExtent()
        let blend = CIFilter.blendWithMask()
        blend.inputImage = filter.subject.apply(to: input)
        blend.backgroundImage = background
        blend.maskImage = scaled
        return ((blend.outputImage ?? background).cropped(to: input.extent), true)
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
