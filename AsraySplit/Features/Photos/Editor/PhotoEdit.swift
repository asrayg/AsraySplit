import CoreGraphics
import Foundation

// MARK: Looks

/// Classic one-tap looks, built from Core Image's basic colour filters (see `ClassicLookRecipe`).
enum ClassicLook: String, CaseIterable, Codable, Sendable, Identifiable {
    case vivid, warm, cool, mono, noir, fade, chrome, instant, dramatic, goldenHour

    var id: String { rawValue }

    var title: String {
        switch self {
        case .vivid: String(localized: "Vivid")
        case .warm: String(localized: "Warm")
        case .cool: String(localized: "Cool")
        case .mono: String(localized: "Mono")
        case .noir: String(localized: "Noir")
        case .fade: String(localized: "Fade")
        case .chrome: String(localized: "Chrome")
        case .instant: String(localized: "Instant")
        case .dramatic: String(localized: "Dramatic")
        case .goldenHour: String(localized: "Golden Hour")
        }
    }
}

/// The look applied before adjustments: nothing, the album's automatic pick, a named trip look, or a classic look.
enum EditLook: Hashable, Codable, Sendable {
    case none
    /// The trip look the album picked for this photo (the same one its filter preview shows).
    case auto
    /// A trip look from the bundled catalog, by id (e.g. "rainforest").
    case trip(String)
    case classic(ClassicLook)

    /// Stable id for accessibility identifiers and storage.
    var key: String {
        switch self {
        case .none: "none"
        case .auto: "auto"
        case .trip(let id): "trip-\(id)"
        case .classic(let look): "classic-\(look.rawValue)"
        }
    }
}

// MARK: Adjustments

enum Adjustment: String, CaseIterable, Codable, Sendable, Identifiable {
    case exposure, contrast, saturation, warmth, tint, highlights, shadows, vibrance, sharpness, vignette

    var id: String { rawValue }

    var title: String {
        switch self {
        case .exposure: String(localized: "Brightness")
        case .contrast: String(localized: "Contrast")
        case .saturation: String(localized: "Saturation")
        case .warmth: String(localized: "Warmth")
        case .tint: String(localized: "Tint")
        case .highlights: String(localized: "Highlights")
        case .shadows: String(localized: "Shadows")
        case .vibrance: String(localized: "Vibrance")
        case .sharpness: String(localized: "Sharpness")
        case .vignette: String(localized: "Vignette")
        }
    }

    var symbol: String {
        switch self {
        case .exposure: "sun.max"
        case .contrast: "circle.lefthalf.filled"
        case .saturation: "drop"
        case .warmth: "thermometer.medium"
        case .tint: "paintpalette"
        case .highlights: "sun.max.circle"
        case .shadows: "moon"
        case .vibrance: "sparkles"
        case .sharpness: "triangle"
        case .vignette: "circle.dashed"
        }
    }

    /// Sharpness and vignette only go up from 0; everything else goes both ways.
    var range: ClosedRange<Double> {
        switch self {
        case .sharpness, .vignette: 0...1
        default: -1...1
        }
    }
}

// MARK: Crop

enum AspectPreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case free, square, fourFive, nineSixteen, sixteenNine

    var id: String { rawValue }

    var title: String {
        switch self {
        case .free: String(localized: "Free")
        case .square: String(localized: "Square")
        case .fourFive: "4:5"
        case .nineSixteen: "9:16"
        case .sixteenNine: "16:9"
        }
    }

    /// Width ÷ height, nil for free.
    var ratio: Double? {
        switch self {
        case .free: nil
        case .square: 1
        case .fourFive: 4.0 / 5.0
        case .nineSixteen: 9.0 / 16.0
        case .sixteenNine: 16.0 / 9.0
        }
    }
}

enum CropCorner: CaseIterable, Sendable { case topLeft, topRight, bottomLeft, bottomRight }

/// Rotate, flip, straighten and crop. `rect` is normalized (0…1, origin top-left) in the rotated, flipped and
/// straightened frame, so the same edit fits a photo of any resolution.
struct CropSettings: Codable, Equatable, Sendable {
    /// Clockwise quarter turns, 0…3.
    var quarterTurns = 0
    /// Mirrored left–right (after rotating).
    var flipped = false
    /// Degrees, −45…45. The photo is zoomed just enough that no empty corners show.
    var straighten = 0.0
    var aspect = AspectPreset.free
    var rect = CGRect(x: 0, y: 0, width: 1, height: 1)

    static let minimumSide = 0.08
    static let maxStraighten = 45.0

    var isIdentity: Bool { quarterTurns % 4 == 0 && !flipped && abs(straighten) < 0.01 && rect == CropSettings().rect }

    /// Pixel size after the quarter turns.
    func orientedSize(of size: CGSize) -> CGSize {
        quarterTurns % 2 == 0 ? size : CGSize(width: size.height, height: size.width)
    }

    /// Pixel size of the final cropped photo.
    func outputSize(for size: CGSize) -> CGSize {
        let oriented = orientedSize(of: size)
        return CGSize(width: (rect.width * oriented.width).rounded(), height: (rect.height * oriented.height).rounded())
    }

    /// The largest centred rect with the preset's shape (normalized) in a frame of `frame` pixels; the whole frame for free.
    static func centeredRect(for aspect: AspectPreset, in frame: CGSize) -> CGRect {
        guard let ratio = aspect.ratio, frame.width > 0, frame.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let frameRatio = frame.width / frame.height
        var w = 1.0, h = 1.0
        if ratio < frameRatio { w = ratio / frameRatio } else { h = frameRatio / ratio }
        return CGRect(x: (1 - w) / 2, y: (1 - h) / 2, width: w, height: h)
    }

    /// Zoom applied while straightening so the rotated photo still covers its whole frame.
    static func straightenScale(degrees: Double, frame: CGSize) -> Double {
        guard frame.width > 0, frame.height > 0 else { return 1 }
        let a = abs(degrees) * .pi / 180
        let c = cos(a), s = sin(a)
        return max(c + (frame.height / frame.width) * s, (frame.width / frame.height) * s + c)
    }

    mutating func setAspect(_ preset: AspectPreset, imageSize: CGSize) {
        aspect = preset
        rect = Self.centeredRect(for: preset, in: orientedSize(of: imageSize))
    }

    /// Turns 90° (clockwise when `clockwise`); the crop turns with the photo.
    mutating func rotate(clockwise: Bool = false, imageSize: CGSize) {
        quarterTurns = (quarterTurns + (clockwise ? 1 : 3)) % 4
        let r = rect
        rect = clockwise
            ? CGRect(x: 1 - r.maxY, y: r.minX, width: r.height, height: r.width)
            : CGRect(x: r.minY, y: 1 - r.maxX, width: r.height, height: r.width)
        // Presets keep their shape in the new orientation.
        if aspect.ratio != nil { rect = Self.centeredRect(for: aspect, in: orientedSize(of: imageSize)) }
    }

    mutating func flip() {
        flipped.toggle()
        rect.origin.x = 1 - rect.maxX
    }

    /// Moves the crop by a normalized offset, kept inside the photo.
    mutating func move(by delta: CGVector) {
        rect.origin.x = min(max(0, rect.origin.x + delta.dx), 1 - rect.width)
        rect.origin.y = min(max(0, rect.origin.y + delta.dy), 1 - rect.height)
    }

    /// Drags one corner to `point` (normalized), keeping the opposite corner fixed, the preset's shape and a minimum size.
    mutating func drag(_ corner: CropCorner, to point: CGPoint, imageSize: CGSize) {
        let frame = orientedSize(of: imageSize)
        let anchor: CGPoint
        switch corner {
        case .topLeft: anchor = CGPoint(x: rect.maxX, y: rect.maxY)
        case .topRight: anchor = CGPoint(x: rect.minX, y: rect.maxY)
        case .bottomLeft: anchor = CGPoint(x: rect.maxX, y: rect.minY)
        case .bottomRight: anchor = CGPoint(x: rect.minX, y: rect.minY)
        }
        let p = CGPoint(x: min(max(point.x, 0), 1), y: min(max(point.y, 0), 1))
        var w = max(abs(p.x - anchor.x), Self.minimumSide)
        var h = max(abs(p.y - anchor.y), Self.minimumSide)
        let towardsLeft = corner == .topLeft || corner == .bottomLeft
        let towardsTop = corner == .topLeft || corner == .topRight
        // Room available from the anchor in the dragged direction.
        let maxW = towardsLeft ? anchor.x : 1 - anchor.x
        let maxH = towardsTop ? anchor.y : 1 - anchor.y
        w = min(w, maxW); h = min(h, maxH)
        if let ratio = aspect.ratio, frame.width > 0, frame.height > 0 {
            // Normalized width ÷ height that gives the preset's pixel shape.
            let k = ratio * frame.height / frame.width
            if w / h > k { w = h * k } else { h = w / k }
            if w > maxW { w = maxW; h = w / k }
            if h > maxH { h = maxH; w = h * k }
        }
        rect = CGRect(x: towardsLeft ? anchor.x - w : anchor.x, y: towardsTop ? anchor.y - h : anchor.y, width: w, height: h)
    }

    /// For applying one edit to many photos: presets re-centre on each photo's own shape; a free crop is kept as-is.
    func fitted(to imageSize: CGSize) -> CropSettings {
        guard aspect.ratio != nil else { return self }
        var copy = self
        copy.rect = Self.centeredRect(for: aspect, in: orientedSize(of: imageSize))
        return copy
    }
}

// MARK: The edit

/// Everything a person changed about a photo. Kept on this phone only; the shared trip photo is never changed.
struct PhotoEdit: Codable, Equatable, Sendable {
    var look: EditLook = .none
    /// 0…1, how much of the look to apply.
    var lookIntensity = 1.0
    /// Adjustment → value in its `range`; 0 (no change) values are left out.
    private(set) var adjustments: [String: Double] = [:]
    var crop = CropSettings()

    static let identity = PhotoEdit()

    var isIdentity: Bool { look == .none && adjustments.isEmpty && crop.isIdentity }

    var changedAdjustments: [Adjustment] { Adjustment.allCases.filter { adjustments[$0.rawValue] != nil } }

    subscript(_ adjustment: Adjustment) -> Double {
        get { adjustments[adjustment.rawValue] ?? 0 }
        set {
            let value = min(max(newValue, adjustment.range.lowerBound), adjustment.range.upperBound)
            adjustments[adjustment.rawValue] = abs(value) < 0.005 ? nil : value
        }
    }

    /// Lowers the look's intensity, kept within 0…1.
    mutating func setIntensity(_ value: Double) { lookIntensity = min(max(value, 0), 1) }

    func encoded() throws -> Data { try JSONEncoder().encode(self) }
    static func decoded(_ data: Data) throws -> PhotoEdit { try JSONDecoder().decode(PhotoEdit.self, from: data) }
}

/// Undo/redo for the editor. Slider drags update `current` continuously and `commit()` once when the drag ends,
/// so one drag is one undo step.
struct EditHistory: Equatable, Sendable {
    private(set) var current: PhotoEdit
    private(set) var past: [PhotoEdit] = []
    private(set) var future: [PhotoEdit] = []
    private var checkpoint: PhotoEdit
    static let limit = 100

    init(_ edit: PhotoEdit = .identity) {
        current = edit
        checkpoint = edit
    }

    var canUndo: Bool { !past.isEmpty || current != checkpoint }
    var canRedo: Bool { !future.isEmpty }

    /// A live change (e.g. while dragging). Not an undo step until `commit()`.
    mutating func update(_ edit: PhotoEdit) { current = edit }

    /// A finished change: one undo step.
    mutating func apply(_ edit: PhotoEdit) {
        current = edit
        commit()
    }

    mutating func commit() {
        guard current != checkpoint else { return }
        past.append(checkpoint)
        if past.count > Self.limit { past.removeFirst(past.count - Self.limit) }
        future = []
        checkpoint = current
    }

    mutating func undo() {
        commit()
        guard let previous = past.popLast() else { return }
        future.append(current)
        current = previous
        checkpoint = previous
    }

    mutating func redo() {
        guard let next = future.popLast() else { return }
        past.append(current)
        current = next
        checkpoint = next
    }

    /// Back to the untouched photo, as one undoable step.
    mutating func resetAll() { apply(.identity) }
}

/// The last edit made to each photo on this phone, so reopening the editor picks up where you left off.
struct PhotoEditMemory {
    let defaults: UserDefaults
    static let key = "photos.edits"
    static let maxEntries = 200

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private var all: [String: Data] { defaults.dictionary(forKey: Self.key) as? [String: Data] ?? [:] }

    func edit(for photo: UUID) -> PhotoEdit? {
        all[photo.uuidString].flatMap { try? PhotoEdit.decoded($0) }
    }

    func remember(_ edit: PhotoEdit, for photo: UUID) {
        var entries = all
        if edit.isIdentity {
            entries[photo.uuidString] = nil
        } else if let data = try? edit.encoded() {
            entries[photo.uuidString] = data
        }
        if entries.count > Self.maxEntries {
            // Drop arbitrary old ones; this is a convenience, not a record.
            for key in entries.keys.sorted().prefix(entries.count - Self.maxEntries) where key != photo.uuidString { entries[key] = nil }
        }
        defaults.set(entries, forKey: Self.key)
    }
}
