import SwiftUI
import UIKit
import ImageIO
import UniformTypeIdentifiers

/// Rules for a trip's icon: one emoji, or a square photo uploaded by an owner/admin.
enum TripIcon {
    static let quickPicks = ["✈️", "🏝️", "⛷️", "🚗", "🏕️", "🏙️", "🎉", "🏠", "🚆", "🗺️"]
    /// Pixel size of the uploaded square photo.
    static let photoSize = 512
    static let maxPhotoBytes = 2 * 1024 * 1024

    /// True when `text` is exactly one emoji (including flags, skin tones and ZWJ families).
    static func isSingleEmoji(_ text: String) -> Bool {
        guard text.count == 1, let character = text.first else { return false }
        let scalars = character.unicodeScalars
        guard let first = scalars.first else { return false }
        if first.properties.isEmojiPresentation { return true }
        // Text-default emoji (e.g. ✈ / ☀) count when followed by VS16 or part of a sequence;
        // plain digits, '#' and '*' are emoji-capable but are not emoji on their own.
        if first.properties.isEmoji {
            if scalars.count > 1 { return scalars.contains { $0.value == 0xFE0F || $0.value == 0x20E3 || $0.value == 0x200D || (0x1F3FB...0x1F3FF).contains($0.value) } }
            return first.value > 0x238C
        }
        return false
    }

    /// Trims input from an emoji text field and keeps only the last character typed.
    static func normalizedEmojiInput(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return "" }
        return String(last)
    }

    /// Center-crops to a square, downscales to `photoSize`, and re-encodes as JPEG (drops EXIF/GPS).
    nonisolated static func preparePhoto(_ original: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(original as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: photoSize * 3,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let side = min(image.width, image.height)
        guard side > 0, let square = image.cropping(to: CGRect(x: (image.width - side) / 2, y: (image.height - side) / 2, width: side, height: side)) else { return nil }
        let target = min(side, photoSize)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1; format.opaque = true
        let rendered = UIGraphicsImageRenderer(size: CGSize(width: target, height: target), format: format).image { _ in
            UIImage(cgImage: square).draw(in: CGRect(x: 0, y: 0, width: target, height: target))
        }
        for quality in [0.85, 0.7, 0.55] {
            if let data = rendered.jpegData(compressionQuality: quality), data.count <= maxPhotoBytes { return data }
        }
        return nil
    }
}

/// Memory + on-disk cache for trip icon photos, keyed by storage path (paths are immutable: a new
/// icon always gets a new path), so icons keep showing offline.
final class TripIconCache: @unchecked Sendable {
    static let shared = TripIconCache()

    private let memory = NSCache<NSString, UIImage>()
    private let directory: URL
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private let lock = NSLock()

    init(directory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("TripIcons", isDirectory: true)) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func fileURL(_ path: String) -> URL {
        directory.appendingPathComponent(path.replacingOccurrences(of: "/", with: "_"))
    }

    func cached(_ path: String) -> UIImage? {
        if let image = memory.object(forKey: path as NSString) { return image }
        guard let data = try? Data(contentsOf: fileURL(path)), let image = UIImage(data: data) else { return nil }
        memory.setObject(image, forKey: path as NSString)
        return image
    }

    func store(_ data: Data, for path: String) {
        guard let image = UIImage(data: data) else { return }
        memory.setObject(image, forKey: path as NSString)
        try? data.write(to: fileURL(path), options: .atomic)
    }

    func image(_ path: String, download: @escaping @Sendable (String) async throws -> Data) async -> UIImage? {
        if let image = cached(path) { return image }
        let task: Task<UIImage?, Never> = lock.withLock {
            if let existing = inFlight[path] { return existing }
            let task = Task<UIImage?, Never> { [weak self] in
                guard let data = try? await download(path) else { return nil }
                self?.store(data, for: path)
                return UIImage(data: data)
            }
            inFlight[path] = task
            return task
        }
        let image = await task.value
        lock.withLock { inFlight[path] = nil }
        return image
    }
}

/// The trip's icon tile: its photo when one is set and loadable, otherwise its emoji.
struct TripIconView: View {
    @Environment(TripStore.self) private var store
    let emoji: String
    let iconPath: String?
    var colorHex: String?
    var size: CGFloat = 52
    @State private var image: UIImage?

    init(trip: Trip, size: CGFloat = 52) {
        self.emoji = trip.emoji; self.iconPath = trip.iconPath; self.colorHex = trip.colorHex; self.size = size
    }

    init(emoji: String, iconPath: String? = nil, colorHex: String? = nil, size: CGFloat = 52) {
        self.emoji = emoji; self.iconPath = iconPath; self.colorHex = colorHex; self.size = size
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: size * 0.27, style: .continuous) }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                shape.fill(colorHex.map { Color(hex: $0).opacity(0.18) } ?? Color.clear)
                Text(emoji).font(.system(size: size * 0.52))
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .accessibilityHidden(true)
        .task(id: iconPath) {
            guard let iconPath else { image = nil; return }
            if let cached = TripIconCache.shared.cached(iconPath) { image = cached; return }
            let photos = store.backend.trips
            image = await TripIconCache.shared.image(iconPath) { try await photos.downloadTripIcon(path: $0) }
        }
    }
}
