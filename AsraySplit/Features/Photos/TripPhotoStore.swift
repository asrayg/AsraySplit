import BackgroundTasks
import CryptoKit
import Foundation
import ImageIO
import MultipeerConnectivity
import Network
import Observation
import UIKit
import UniformTypeIdentifiers

/// Shared trip albums.
/// - Add many photos at once; each is resized to ≤2048 px JPEG with location/EXIF stripped.
/// - Nearby phones swap whatever the other is missing over Bluetooth / peer Wi-Fi as soon as they connect.
/// - The server copy (Supabase Storage) fills in the rest. Uploads/downloads are queued until the phone is on
///   Wi-Fi (never cellular or hotspot), then run automatically; iOS also wakes the app overnight while charging.
///   "Sync now" can override and use cellular.
@MainActor
@Observable
final class TripPhotoStore {
    static let backgroundTaskID = "com.asray.split.photosync"

    private(set) var photos: [UUID: TripPhoto] = [:]
    private(set) var pendingUpload: Set<UUID> = []
    /// Full-resolution copies on this phone not yet on the server.
    private(set) var pendingFullUpload: Set<UUID> = []
    private(set) var isSyncing = false
    private(set) var lastSync: Date?
    private(set) var importing = 0
    var userID: UserID?
    var displayName = ""
    /// Trips this phone belongs to; photos for other trips received nearby are ignored.
    var knownTrips: () -> Set<TripID> = { [] }

    private let service: any PhotoService
    private let nearby: NearbyMesh?
    private let directory: URL
    private var incomingMeta: [UUID: TripPhoto] = [:]
    private var incomingFiles: [UUID: URL] = [:]
    private var sending: Set<String> = []
    private let thumbnails = NSCache<NSUUID, UIImage>()
    private let pathMonitor = NWPathMonitor()
    /// True on Wi-Fi/Ethernet (unmetered, not Low Data Mode).
    private(set) var onWiFi = false

    init(service: any PhotoService, nearby: NearbyMesh?,
         directory: URL = URL.applicationSupportDirectory.appending(path: "TripPhotos")) {
        self.service = service
        self.nearby = nearby
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        loadIndex()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let wifi = path.status == .satisfied && !path.isExpensive && !path.isConstrained
            Task { @MainActor [weak self] in self?.networkChanged(wifi: wifi) }
        }
        pathMonitor.start(queue: DispatchQueue(label: "photos.path"))
        guard let nearby else { return }
        nearby.onPeerConnected = { [weak self] peer in self?.offerInventory(to: peer) }
        nearby.onPhotoInventory = { [weak self] peer, theirs in self?.sendMissing(to: peer, theirs: theirs) }
        nearby.onPhotoMeta = { [weak self] photo in self?.receivedMeta(photo) }
        nearby.onPhotoFile = { [weak self] id, url in self?.receivedFile(id, url) }
    }

    /// Newest upload first (when it was added to the album, not when it was taken).
    func photos(for tripID: TripID) -> [TripPhoto] {
        photos.values.filter { $0.tripId == tripID && hasFile($0.id) }
            .sorted { ($0.uploadDate, $0.id.uuidString) > ($1.uploadDate, $1.id.uuidString) }
    }

    /// Fingerprints of originals this phone already added: "tripID|sha256" → photo ID.
    private var sourceHashes: [String: UUID] = [:]

    nonisolated static func fingerprint(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    struct ImportResult: Sendable {
        /// One ID per accepted original, in order (an existing ID for a repeat).
        var ids: [UUID] = []
        var added = 0
        var duplicates = 0
    }

    func fileURL(_ id: UUID) -> URL { directory.appending(path: "\(id.uuidString.lowercased()).jpg") }
    func fullFileURL(_ id: UUID) -> URL { directory.appending(path: "\(id.uuidString.lowercased())-full.jpg") }
    func hasFile(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: fileURL(id).path) }
    func pendingCount(for tripID: TripID) -> Int { pendingUpload.filter { photos[$0]?.tripId == tripID }.count }

    // MARK: Adding

    /// Imports original image data (any format UIKit reads). Returns how many were added.
    @discardableResult
    func add(_ originals: [Data], tripID: TripID) async -> Int { await importOriginals(originals, tripID: tripID).added }

    /// Photo IDs for the originals (used to post photos into chat). A photo added before reuses its ID.
    func addReturningIDs(_ originals: [Data], tripID: TripID) async -> [UUID] { await importOriginals(originals, tripID: tripID).ids }

    /// Adds originals, skipping any this phone already added to the trip (same file bytes).
    func importOriginals(_ originals: [Data], tripID: TripID) async -> ImportResult {
        importing += originals.count
        defer { importing -= originals.count }
        var result = ImportResult()
        var added: [TripPhoto] = []
        for original in originals {
            let key = "\(tripID.uuidString.lowercased())|\(Self.fingerprint(original))"
            if let existing = sourceHashes[key], photos[existing] != nil, hasFile(existing) {
                result.ids.append(existing)
                result.duplicates += 1
                continue
            }
            guard let processed = await Task.detached(priority: .userInitiated, operation: { Self.prepare(original) }).value else { continue }
            let photo = TripPhoto(id: UUID(), tripId: tripID, uploaderId: userID, uploaderName: displayName.isEmpty ? "Me" : displayName,
                                  width: processed.width, height: processed.height, byteSize: processed.data.count,
                                  takenAt: processed.takenAt, createdAt: Date())
            do {
                try write(processed.data, to: fileURL(photo.id))
                if let full = processed.fullData {
                    try write(full, to: fullFileURL(photo.id))
                    pendingFullUpload.insert(photo.id)
                }
                photos[photo.id] = photo
                pendingUpload.insert(photo.id)
                sourceHashes[key] = photo.id
                added.append(photo)
                result.ids.append(photo.id)
                result.added += 1
            } catch {
                Log.app.error("Saving photo failed")
            }
        }
        saveIndex()
        if let nearby { for peer in nearby.peers { sendPhotos(added, to: peer.id) } }
        scheduleOvernightSync()
        if onWiFi { Task { await sync(tripIDs: [tripID]) } }
        return result
    }

    struct Prepared: Sendable {
        let data: Data; let width: Int; let height: Int; let takenAt: Date?
        /// Full-resolution JPEG (location/EXIF removed), nil if it can't fit the 15 MB limit.
        var fullData: Data? = nil
    }

    /// Downscales to ≤2048 px and re-encodes as JPEG. Re-encoding without the source properties drops GPS/EXIF.
    nonisolated static func prepare(_ original: Data) -> Prepared? {
        guard let source = CGImageSourceCreateWithData(original as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: TripPhoto.maxDimension,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination), output.length <= TripPhoto.maxBytes else { return nil }

        var takenAt: Date?
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let stamp = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
            takenAt = formatter.date(from: stamp)
        }
        return Prepared(data: output as Data, width: image.width, height: image.height, takenAt: takenAt, fullData: fullResolution(source))
    }

    /// Re-encodes at the original pixel size (orientation applied, location/EXIF dropped), lowering
    /// JPEG quality only as far as needed to fit the storage limit.
    nonisolated static func fullResolution(_ source: CGImageSource) -> Data? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(w, h),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        for quality in [0.95, 0.9, 0.82, 0.72] {
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            if CGImageDestinationFinalize(destination), output.length <= TripPhoto.maxBytes { return output as Data }
        }
        return nil
    }

    // MARK: Nearby

    private func offerInventory(to peer: MCPeerID) {
        nearby?.sendPhotoInventory(photos.keys.filter(hasFile), to: peer)
    }

    private func sendMissing(to peer: MCPeerID, theirs: Set<UUID>) {
        let missing = photos.values.filter { !theirs.contains($0.id) && hasFile($0.id) }.sorted { $0.sortDate < $1.sortDate }
        sendPhotos(missing, to: peer)
    }

    private func sendPhotos(_ list: [TripPhoto], to peer: MCPeerID) {
        guard let nearby, !list.isEmpty else { return }
        Task {
            for photo in list {
                let key = "\(peer.displayName)|\(photo.id)"
                guard !sending.contains(key) else { continue }
                sending.insert(key)
                _ = await nearby.sendPhoto(photo, fileURL: fileURL(photo.id), to: peer)
                sending.remove(key)
            }
        }
    }

    private func receivedMeta(_ photo: TripPhoto) {
        guard knownTrips().contains(photo.tripId), photos[photo.id] == nil else { return }
        incomingMeta[photo.id] = photo
        if let file = incomingFiles.removeValue(forKey: photo.id) { receivedFile(photo.id, file) }
    }

    private func receivedFile(_ id: UUID, _ url: URL) {
        guard let meta = incomingMeta[id] else {
            incomingFiles[id] = url      // metadata may still be in flight
            return
        }
        defer { try? FileManager.default.removeItem(at: url) }
        incomingMeta[id] = nil
        // Untrusted input: must be a JPEG within limits.
        guard let data = try? Data(contentsOf: url), data.count <= TripPhoto.maxBytes, data.starts(with: [0xFF, 0xD8, 0xFF]),
              let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) == 1 else { return }
        do {
            try write(data, to: fileURL(id))
            var photo = meta
            photo.byteSize = data.count
            photos[id] = photo
            saveIndex()
        } catch {
            Log.app.error("Saving received photo failed")
        }
    }

    // MARK: Server sync

    private func networkChanged(wifi: Bool) {
        let cameOnline = wifi && !onWiFi
        onWiFi = wifi
        if cameOnline { Task { await sync(tripIDs: Array(knownTrips())) } }
    }

    /// Uploads this phone's new photos and downloads everyone else's. Safe to call repeatedly.
    /// Without `allowCellular` it does nothing off Wi-Fi — the queue waits and runs when Wi-Fi returns.
    func sync(tripIDs: [TripID], allowCellular: Bool = false) async {
        guard !isSyncing, allowCellular || onWiFi else { return }
        isSyncing = true
        defer { isSyncing = false; lastSync = Date() }

        for id in pendingUpload {
            guard let photo = photos[id], let data = try? Data(contentsOf: fileURL(id)) else { continue }
            do {
                let stored = try await service.uploadPhoto(photo, data: data)
                photos[id] = stored
                pendingUpload.remove(id)
                saveIndex()
            } catch {
                Log.app.notice("Photo upload deferred: \(error.asAppError.title, privacy: .public)")
            }
        }
        // Full-quality copies go up after their photo is registered (they're large, so Wi-Fi rules apply too).
        for id in pendingFullUpload where !pendingUpload.contains(id) {
            guard let photo = photos[id], let data = try? Data(contentsOf: fullFileURL(id)) else { pendingFullUpload.remove(id); continue }
            do {
                try await service.uploadFullPhoto(photo, data: data)
                pendingFullUpload.remove(id)
                saveIndex()
            } catch {
                Log.app.notice("Full-quality upload deferred: \(error.asAppError.title, privacy: .public)")
            }
        }
        for tripID in tripIDs {
            guard let remote = try? await service.listPhotos(tripID: tripID) else { continue }
            for photo in remote {
                if photos[photo.id] == nil || !hasFile(photo.id) {
                    guard let data = try? await service.downloadPhoto(photo), data.starts(with: [0xFF, 0xD8, 0xFF]) else { continue }
                    try? write(data, to: fileURL(photo.id))
                }
                if !pendingUpload.contains(photo.id) { photos[photo.id] = photo }
            }
            saveIndex()
        }
    }

    /// Asks iOS to run a sync tonight while the phone is charging and online (Wi-Fi is typical at that point).
    func scheduleOvernightSync() {
        let request = BGProcessingTaskRequest(identifier: Self.backgroundTaskID)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = true
        var tonight = Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 1), matchingPolicy: .nextTime) ?? Date()
        if tonight.timeIntervalSinceNow > 86_400 { tonight = Date() }
        request.earliestBeginDate = tonight
        do { try BGTaskScheduler.shared.submit(request) } catch {
            Log.app.notice("Overnight photo sync not scheduled (simulator or disabled)")
        }
    }

    // MARK: Saving to the phone

    /// The best file to save: this phone's full-quality copy, else the server's (downloaded now, on any
    /// network because the user asked), else the album copy. `isFull` is false for the album-copy fallback.
    func fileForSaving(_ photo: TripPhoto) async -> (url: URL, isFull: Bool) {
        let full = fullFileURL(photo.id)
        if FileManager.default.fileExists(atPath: full.path) { return (full, true) }
        if let data = try? await service.downloadFullPhoto(photo), data.starts(with: [0xFF, 0xD8, 0xFF]), data.count <= TripPhoto.maxBytes,
           (try? write(data, to: full)) != nil {
            return (full, true)
        }
        return (fileURL(photo.id), false)
    }

    // MARK: Viewing helpers

    func thumbnail(_ id: UUID, size: CGFloat) -> UIImage? {
        if let cached = thumbnails.object(forKey: id as NSUUID) { return cached }
        guard let source = CGImageSourceCreateWithURL(fileURL(id) as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: size * UIScreen.main.scale]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = UIImage(cgImage: cg)
        thumbnails.setObject(image, forKey: id as NSUUID)
        return image
    }

    // MARK: Storage

    private struct Index: Codable { var photos: [TripPhoto]; var pending: [UUID]; var pendingFull: [UUID]?; var sourceHashes: [String: UUID]? }
    private var indexURL: URL { directory.appending(path: "index.json") }

    private func write(_ data: Data, to url: URL) throws {
        // Readable after first unlock so the overnight sync can run while the phone is locked.
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexURL), let index = try? JSONDecoder().decode(Index.self, from: data) else { return }
        photos = Dictionary(index.photos.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        pendingUpload = Set(index.pending)
        pendingFullUpload = Set(index.pendingFull ?? [])
        sourceHashes = index.sourceHashes ?? [:]
    }

    private func saveIndex() {
        guard let data = try? JSONEncoder().encode(Index(photos: Array(photos.values), pending: Array(pendingUpload), pendingFull: Array(pendingFullUpload), sourceHashes: sourceHashes)) else { return }
        try? write(data, to: indexURL)
    }

    func wipe() {
        photos = [:]
        pendingUpload = []
        pendingFullUpload = []
        thumbnails.removeAllObjects()
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
}
