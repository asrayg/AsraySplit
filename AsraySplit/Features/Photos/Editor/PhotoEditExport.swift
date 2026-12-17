import ImageIO
import Photos
import SwiftUI

/// Where saved photos go. The real one is the Photos library; UI tests swap in one that just counts.
protocol PhotoLibraryWriting: Sendable {
    func requestAddAccess() async -> Bool
    func add(_ files: [URL]) async throws
}

struct SystemPhotoLibrary: PhotoLibraryWriting {
    func requestAddAccess() async -> Bool { await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized }
    func add(_ files: [URL]) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            for url in files { PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: url, options: nil) }
        }
    }
}

/// UI tests: no permission prompt, nothing written.
struct DiscardingPhotoLibrary: PhotoLibraryWriting {
    func requestAddAccess() async -> Bool { true }
    func add(_ files: [URL]) async throws {}
}

enum PhotoLibrary {
    static let writer: any PhotoLibraryWriting = ProcessInfo.processInfo.arguments.contains("-uiTesting")
        ? DiscardingPhotoLibrary() : SystemPhotoLibrary()
}

extension TripPhotoStore {
    /// A full-resolution edited copy: the best original (this phone's full copy, else the server's full copy, else
    /// the album copy — see `fileForSaving`) through the same pipeline as the editor preview. Written to a temporary
    /// file the caller deletes. Nil if rendering fails (the caller tells the user; it never saves the unedited photo).
    /// `fitCrop`: re-centre an aspect-preset crop on this photo's own shape (applying one edit to many photos).
    func editedFileForSaving(_ photo: TripPhoto, edit: PhotoEdit, fitCrop: Bool = false) async -> (url: URL, isFull: Bool)? {
        if edit.look == .auto, filterChoices[photo.id] == nil { await makePreviewNow(photo.id) }
        let autoLookID = filterChoices[photo.id]
        let renderer = PhotoEditRenderer(looks: await filterRenderer())
        let original = await fileForSaving(photo)
        let source = original.url
        let target = FileManager.default.temporaryDirectory.appending(path: "\(photo.id.uuidString.lowercased())-edited-\(UUID().uuidString).jpg")
        let output = await Task.detached(priority: .userInitiated) { () -> PhotoEditRenderer.Output? in
            var edit = edit
            if fitCrop, let image = PhotoEditRenderer.loadImage(at: source, maxPixelSize: 64) {
                edit.crop = edit.crop.fitted(to: CGSize(width: image.width, height: image.height))
            }
            return try? renderer.render(imageAt: source, edit: edit, maxPixelSize: nil, quality: 0.95, autoLookID: autoLookID)
        }.value
        guard let output, (try? output.data.write(to: target, options: .atomic)) != nil else {
            Log.app.error("Editing photo for saving failed")
            return nil
        }
        return (target, original.isFull)
    }
}

/// Saves edited copies of `photos` to the library. Returns a short message for the editor to show.
@MainActor
@discardableResult
func saveEditedPhotos(_ photos: [TripPhoto], edit: PhotoEdit, app: AppModel, library: any PhotoLibraryWriting = PhotoLibrary.writer) async -> (saved: Int, message: String) {
    guard !photos.isEmpty else { return (0, "") }
    guard await library.requestAddAccess() else {
        let message = String(localized: "Allow adding photos in Settings to save them.")
        app.show(Toast(message: message, style: .warning))
        return (0, message)
    }
    var files: [URL] = []
    var reduced = 0, failed = 0
    for (index, photo) in photos.enumerated() {
        guard let file = await app.env.photos.editedFileForSaving(photo, edit: edit, fitCrop: index > 0) else { failed += 1; continue }
        files.append(file.url)
        if !file.isFull { reduced += 1 }
    }
    defer { for url in files { try? FileManager.default.removeItem(at: url) } }
    guard !files.isEmpty else {
        let message = String(localized: "Couldn't apply your edits, so nothing was saved.")
        app.show(Toast(message: message, style: .warning))
        return (0, message)
    }
    do {
        try await library.add(files)
    } catch {
        app.report(error)
        return (0, String(localized: "Couldn't save to Photos."))
    }
    var message = files.count == 1 ? String(localized: "Saved with your edits.") : String(localized: "Saved \(files.count) edited photos.")
    if reduced > 0 { message += " " + String(localized: "\(reduced) only available in album quality.") }
    if failed > 0 { message += " " + String(localized: "\(failed) couldn't be edited.") }
    app.show(Toast(message: message, style: reduced == 0 && failed == 0 ? .success : .info))
    return (files.count, message)
}
