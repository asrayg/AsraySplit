import SwiftUI

/// State behind the photo editor: the edit (with undo/redo), the live preview and the look thumbnails.
@MainActor
@Observable
final class PhotoEditorModel {
    enum Mode: String, CaseIterable, Identifiable {
        case looks, adjust, crop
        var id: String { rawValue }
        var title: String {
            switch self {
            case .looks: String(localized: "Filters")
            case .adjust: String(localized: "Adjust")
            case .crop: String(localized: "Crop")
            }
        }
        var symbol: String {
            switch self {
            case .looks: "camera.filters"
            case .adjust: "slider.horizontal.3"
            case .crop: "crop.rotate"
            }
        }
    }

    struct LookOption: Identifiable, Equatable {
        let look: EditLook
        let title: String
        var id: String { look.key }
    }

    /// The photos being edited; the first is shown. More than one = the same edit is applied to all when saving.
    let photos: [TripPhoto]
    private(set) var history: EditHistory
    var mode: Mode = .looks
    var adjustment: Adjustment = .exposure
    private(set) var preview: UIImage?
    private(set) var original: UIImage?
    private(set) var thumbnails: [String: UIImage] = [:]
    private(set) var lookOptions: [LookOption] = []
    private(set) var isWorking = false
    private(set) var status: String?
    /// Size of the photo on screen (preview copy), for crop math.
    private(set) var imageSize: CGSize = .zero

    @ObservationIgnored private var renderer = PhotoEditRenderer(looks: nil)
    @ObservationIgnored private var source: CGImage?
    @ObservationIgnored private var autoLookID: String?
    @ObservationIgnored private var renderTask: Task<Void, Never>?
    @ObservationIgnored private let memory: PhotoEditMemory

    static let previewDimension = 1600
    static let thumbnailDimension = 160

    var edit: PhotoEdit { history.current }
    var photo: TripPhoto { photos[0] }
    var isBatch: Bool { photos.count > 1 }

    init(photos: [TripPhoto], memory: PhotoEditMemory = PhotoEditMemory()) {
        precondition(!photos.isEmpty)
        self.photos = photos
        self.memory = memory
        history = EditHistory(photos.count == 1 ? memory.edit(for: photos[0].id) ?? .identity : .identity)
    }

    // MARK: Loading

    func load(album: TripPhotoStore) async {
        let looks = await album.filterRenderer()
        renderer = PhotoEditRenderer(looks: looks)
        if history.current.look == .auto, album.filterChoices[photo.id] == nil, album.filtersAvailable { await album.makePreviewNow(photo.id) }
        autoLookID = album.filterChoices[photo.id]
        let url = album.fullFileURL(photo.id).isReadableFile ? album.fullFileURL(photo.id) : album.fileURL(photo.id)
        let small = Self.previewDimension, tiny = Self.thumbnailDimension
        let loaded = await Task.detached(priority: .userInitiated) {
            (PhotoEditRenderer.loadImage(at: url, maxPixelSize: small), PhotoEditRenderer.loadImage(at: url, maxPixelSize: tiny))
        }.value
        guard let image = loaded.0 else {
            status = String(localized: "This photo couldn't be opened.")
            return
        }
        source = image
        imageSize = CGSize(width: image.width, height: image.height)
        original = UIImage(cgImage: image)
        var options = [LookOption(look: .none, title: String(localized: "Original"))]
        if let looks {
            if autoLookID != nil || album.filtersAvailable { options.append(LookOption(look: .auto, title: String(localized: "Auto"))) }
            options += looks.catalog.filters.filter { !$0.definition.isPassthrough }.map { LookOption(look: .trip($0.definition.id), title: $0.definition.name) }
        }
        options += ClassicLook.allCases.map { LookOption(look: .classic($0), title: $0.title) }
        lookOptions = options
        schedulePreview()
        if let thumb = loaded.1 { await makeThumbnails(from: thumb) }
    }

    private func makeThumbnails(from image: CGImage) async {
        let renderer = renderer, options = lookOptions, auto = autoLookID
        for option in options {
            var draft = PhotoEdit()
            draft.look = option.look
            let edit = draft
            let rendered = await Task.detached(priority: .utility) { renderer.cgImage(edit, source: image, autoLookID: auto)?.image }.value
            if let rendered { thumbnails[option.id] = UIImage(cgImage: rendered) }
        }
    }

    // MARK: Editing

    /// A live change (slider moving). Call `commit()` when the gesture ends.
    func update(_ change: (inout PhotoEdit) -> Void) {
        var next = history.current
        change(&next)
        history.update(next)
        schedulePreview()
    }

    /// A finished change, one undo step.
    func apply(_ change: (inout PhotoEdit) -> Void) {
        update(change)
        commit()
    }

    func commit() { history.commit() }

    func undo() { history.undo(); schedulePreview() }
    func redo() { history.redo(); schedulePreview() }
    func resetAll() { history.resetAll(); schedulePreview() }

    func choose(_ look: EditLook) {
        apply { edit in
            if edit.look != look { edit.lookIntensity = 1 }
            edit.look = look
        }
    }

    func setAspect(_ preset: AspectPreset) { apply { $0.crop.setAspect(preset, imageSize: imageSize) } }
    func rotate() { apply { $0.crop.rotate(clockwise: false, imageSize: imageSize) } }
    func flip() { apply { $0.crop.flip() } }
    func resetCrop() { apply { $0.crop = CropSettings() } }

    // MARK: Preview

    /// While cropping, the preview shows the whole (rotated, straightened) frame and the crop box is drawn over it.
    var previewEdit: PhotoEdit {
        guard mode == .crop else { return edit }
        var whole = edit
        whole.crop.rect = CGRect(x: 0, y: 0, width: 1, height: 1)
        return whole
    }

    /// Re-renders the preview off the main thread; a newer change cancels an older render.
    func schedulePreview() {
        renderTask?.cancel()
        guard let source else { return }
        let renderer = renderer, edit = previewEdit, auto = autoLookID
        renderTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(12))
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) { renderer.cgImage(edit, source: source, autoLookID: auto) }.value
            guard !Task.isCancelled, let self, let result else { return }
            if self.autoLookID == nil, edit.look == .auto { self.autoLookID = result.tripLookID }
            self.preview = UIImage(cgImage: result.image)
        }
    }

    // MARK: Saving

    func save(app: AppModel) async -> Bool {
        commit()
        isWorking = true
        defer { isWorking = false }
        if !isBatch { memory.remember(edit, for: photo.id) }
        let result = await saveEditedPhotos(photos, edit: edit, app: app)
        status = result.message
        return result.saved > 0
    }

    /// A full-resolution edited copy for the share sheet (caller deletes it). Nil + a message when it fails.
    func shareFile(album: TripPhotoStore) async -> URL? {
        commit()
        isWorking = true
        defer { isWorking = false }
        memory.remember(edit, for: photo.id)
        guard let file = await album.editedFileForSaving(photo, edit: edit) else {
            status = String(localized: "Couldn't apply your edits.")
            return nil
        }
        return file.url
    }

    /// Keep the edit for next time when closing without saving.
    func rememberOnClose() {
        commit()
        if !isBatch { memory.remember(edit, for: photo.id) }
    }
}

private extension URL {
    var isReadableFile: Bool { FileManager.default.isReadableFile(atPath: path) }
}
