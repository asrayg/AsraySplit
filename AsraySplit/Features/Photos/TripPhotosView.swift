import Photos
import PhotosUI
import SwiftUI

/// Saves photos into the user's Photos library (add-only permission), full quality where available.
/// With `filtered`, each photo is saved as a full-resolution copy with the album filter applied
/// (subject and background graded separately) instead of the unfiltered original.
@MainActor
func saveTripPhotosToLibrary(_ photos: [TripPhoto], app: AppModel, filtered: Bool = false) async {
    guard !photos.isEmpty else { return }
    guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else {
        app.show(Toast(message: String(localized: "Allow adding photos in Settings to save them."), style: .warning))
        return
    }
    var urls: [URL] = []
    var temporary: [URL] = []
    var reduced = 0
    var failed = 0
    for photo in photos {
        if filtered {
            guard let file = await app.env.photos.filteredFileForSaving(photo) else { failed += 1; continue }
            urls.append(file.url)
            temporary.append(file.url)
            if !file.isFull { reduced += 1 }
        } else {
            let file = await app.env.photos.fileForSaving(photo)
            urls.append(file.url)
            if !file.isFull { reduced += 1 }
        }
    }
    defer { for url in temporary { try? FileManager.default.removeItem(at: url) } }
    guard !urls.isEmpty else {
        app.show(Toast(message: String(localized: "Couldn't apply the filter. Try saving without it."), style: .warning))
        return
    }
    do {
        try await PHPhotoLibrary.shared().performChanges {
            for url in urls { PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: url, options: nil) }
        }
        let saved: String
        if filtered {
            saved = urls.count == 1 ? String(localized: "Saved with the filter.") : String(localized: "Saved \(urls.count) filtered photos to your library.")
        } else {
            saved = urls.count == 1 ? String(localized: "Saved to your library.") : String(localized: "Saved \(urls.count) photos to your library.")
        }
        // Photos added before full-quality saving, or whose full copy hasn't uploaded yet, only exist as album copies.
        var note = reduced == 0 ? "" : " " + String(localized: "\(reduced) only available in album quality.")
        if failed > 0 { note += " " + String(localized: "\(failed) couldn't be filtered.") }
        app.show(Toast(message: saved + note, style: reduced == 0 && failed == 0 ? .success : .info))
    } catch {
        app.report(error)
    }
}

func initials(of name: String) -> String {
    let letters = name.split(separator: " ").prefix(2).compactMap { $0.first }
    return letters.isEmpty ? "?" : String(letters).uppercased()
}

@MainActor
struct TripPhotosView: View {
    let tripID: TripID
    @Environment(AppModel.self) private var app
    @State private var picked: [PhotosPickerItem] = []
    @State private var viewing: TripPhoto?
    @State private var selecting = false
    @State private var selection: Set<UUID> = []
    @State private var saving = false
    @State private var editingSelection: EditBatch?
    @AppStorage("photos.sort") private var sort: PhotoSort = .recentlyAdded
    /// nil = All photos.
    @State private var folderFilter: UUID?
    @State private var naming: FolderNaming?
    @State private var folderName = ""
    @State private var deletingFolder: PhotoFolder?

    private enum FolderNaming: Identifiable { case new, rename(PhotoFolder); var id: String { if case .rename(let f) = self { f.id.uuidString } else { "new" } } }
    private var isLeader: Bool { app.env.store.trip(tripID)?.canManage() ?? false }

    private var album: TripPhotoStore { app.env.photos }
    private var title: String {
        guard selecting else { return String(localized: "Photos") }
        return selection.isEmpty ? String(localized: "Select photos") : String(localized: "\(selection.count) selected")
    }
    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 2)]

    var body: some View {
        // Photos sent in chat stay in the chat, not the album grid.
        let chatPhotoIDs = Set(app.env.chat.messages(for: tripID).compactMap { $0.deletedAt == nil ? $0.photoID : nil })
        let folders = album.folders(for: tripID)
        let filter = folders.contains { $0.id == folderFilter } ? folderFilter : nil
        let photos = album.photos(for: tripID, sortedBy: sort).filter { !chatPhotoIDs.contains($0.id) && (filter == nil || $0.folderId == filter) }
        ScrollView {
            statusBar(count: photos.count)
            expiryNotice(allCount: album.photos(for: tripID).count)
            if !folders.isEmpty || isLeader { folderBar(folders, selected: filter) }
            if photos.isEmpty && album.importing == 0 {
                ContentUnavailableView("No photos yet", systemImage: "photo.on.rectangle.angled")
                    .padding(.top, 40)
            }
            LazyVGrid(columns: columns, spacing: 2) {
                ForEach(photos) { photo in
                    Button {
                        if selecting { toggle(photo.id) } else { viewing = photo }
                    } label: {
                        PhotoThumb(photo: photo, selecting: selecting, selected: selection.contains(photo.id))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        // Pull down to sync with the server (and nearby phones' copies); allowed on cellular because it's explicit.
        .refreshable { await album.sync(tripIDs: [tripID], allowCellular: true) }
        .background(Color.canvas.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // Left: add photos (syncing happens on its own on Wi-Fi, or pull down to sync now).
            ToolbarItem(placement: .topBarLeading) {
                if !selecting {
                    PhotosPicker(selection: $picked, maxSelectionCount: 0, selectionBehavior: .ordered, matching: .images) {
                        Label("Add", systemImage: "plus")
                    }
                }
            }
            // Centre: the title with the sort button beside it, centred together.
            ToolbarItem(placement: .principal) {
                HStack(spacing: 6) {
                    Text(title).font(.headline).lineLimit(1)
                    if !selecting {
                        Menu {
                            Picker("Sort", selection: $sort) {
                                ForEach(PhotoSort.allCases) { Text($0.title).tag($0) }
                            }
                        } label: {
                            Image(systemName: "line.3.horizontal.decrease.circle").imageScale(.large)
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .accessibilityLabel(Text("Sort photos: \(sort.title)"))
                    }
                }
            }
            // Right: Select (green pill), or Done while selecting.
            ToolbarItem(placement: .topBarTrailing) {
                if selecting {
                    Button("Done") { selecting = false; selection = [] }
                } else {
                    Button { selecting = true } label: {
                        Text("Select")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(photos.isEmpty ? Color.secondary : Color.brand)
                            .padding(.horizontal, 12).padding(.vertical, 5)
                            .overlay(Capsule().strokeBorder(photos.isEmpty ? Color.secondary : Color.brand, lineWidth: 1.5))
                    }
                    .disabled(photos.isEmpty)
                }
            }
        }
        // Sits above the tab bar (a .bottomBar toolbar item is hidden behind it).
        .safeAreaInset(edge: .bottom) {
            if selecting {
                HStack(spacing: 10) {
                    Button(selection.count == photos.count ? "Deselect all" : "Select all") {
                        selection = selection.count == photos.count ? [] : Set(photos.map(\.id))
                    }
                    .frame(minHeight: 44)
                    Spacer()
                    if !folders.isEmpty {
                        Menu {
                            ForEach(folders) { folder in
                                Button(folder.name) { Task { await move(to: folder.id) } }
                            }
                            if filter != nil {
                                Button("Take out of this folder", role: .destructive) { Task { await move(to: nil) } }
                            }
                        } label: { Label("Move", systemImage: "folder").font(.headline) }
                        .buttonStyle(.bordered)
                        .disabled(selection.isEmpty)
                        .accessibilityIdentifier("moveToFolder")
                    }
                    Button { editingSelection = EditBatch(photos: photos.filter { selection.contains($0.id) }) } label: {
                        Label("Edit", systemImage: "slider.horizontal.3").font(.headline)
                    }
                    .buttonStyle(.bordered)
                    .disabled(selection.isEmpty || saving)
                    .accessibilityLabel(Text(selection.isEmpty ? "Edit and save" : "Edit and save \(selection.count) photos"))
                    .accessibilityIdentifier("editSelection")
                    Button { Task { await save(photos.filter { selection.contains($0.id) }) } } label: {
                        Group {
                            if saving { ProgressView() } else {
                                Label(selection.isEmpty ? "Save" : "Save \(selection.count)", systemImage: "square.and.arrow.down")
                            }
                        }
                        .font(.headline)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selection.isEmpty || saving)
                }
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(.horizontal, 12).padding(.bottom, 6)
            }
        }
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            Task { await importItems(items) }
        }
        .fullScreenCover(item: $viewing) { photo in
            PhotoViewer(photos: photos, start: photo)
        }
        .fullScreenCover(item: $editingSelection, onDismiss: {
            selecting = false
            selection = []
        }) { batch in
            PhotoEditorView(photos: batch.photos)
        }
        .task { await seedUITestPhotosIfNeeded() }
        .task {
            await album.refreshFolders(tripID: tripID)
            // Demo photos live on this phone, so there's no data cost to wait out: show the album straight away.
            if app.env.backend.kind == .demo { await album.sync(tripIDs: [tripID], allowCellular: true) }
        }
        // Backfill filter previews for photos added before previews existed (no-op when turned off).
        .task(id: photos.count) { album.ensurePreviews(photos.map(\.id)) }
    }

    /// UI tests (`-uiTestingPhotos`): two generated photos so the viewer and editor can be tested without the picker.
    private func seedUITestPhotosIfNeeded() async {
        guard ProcessInfo.processInfo.arguments.contains("-uiTestingPhotos"), album.photos(for: tripID).isEmpty else { return }
        let datas = [UIColor.systemTeal, UIColor.systemOrange].map { color in
            UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 900), format: {
                let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f
            }()).jpegData(withCompressionQuality: 0.9) { ctx in
                color.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 900))
                UIColor.white.setFill(); ctx.cgContext.fillEllipse(in: CGRect(x: 420, y: 270, width: 360, height: 360))
                UIColor.black.withAlphaComponent(0.3).setFill(); ctx.fill(CGRect(x: 0, y: 700, width: 1200, height: 200))
            }
        }
        _ = await album.add(datas, tripID: tripID)
    }

    private func toggle(_ id: UUID) {
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }

    private func save(_ photos: [TripPhoto]) async {
        saving = true
        defer { saving = false }
        await saveTripPhotosToLibrary(photos, app: app)
        if selecting { selecting = false; selection = [] }
    }

    private func folderBar(_ folders: [PhotoFolder], selected: UUID?) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                folderChip(String(localized: "All photos"), symbol: "photo.on.rectangle", on: selected == nil) { folderFilter = nil }
                ForEach(folders) { folder in
                    folderChip(folder.name, symbol: "folder", on: selected == folder.id) { folderFilter = folder.id }
                        .contextMenu {
                            if isLeader {
                                Button { folderName = folder.name; naming = .rename(folder) } label: { Label("Rename", systemImage: "pencil") }
                                Button(role: .destructive) { deletingFolder = folder } label: { Label("Delete folder", systemImage: "trash") }
                            }
                        }
                }
                if isLeader {
                    Button { folderName = ""; naming = .new } label: {
                        Label("New folder", systemImage: "folder.badge.plus")
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.35)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("newFolder")
                }
            }
            .padding(.horizontal, 12).padding(.bottom, 8)
        }
        .alert(naming.map { if case .rename = $0 { String(localized: "Rename folder") } else { String(localized: "New folder") } } ?? "",
               isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $folderName)
            Button("Cancel", role: .cancel) { naming = nil }
            Button("Save") { saveFolder() }
        } message: { Text("Everyone on the trip sees folders. Anyone can file their own photos; you can file anyone’s.") }
        .confirmationDialog("Delete “\(deletingFolder?.name ?? "")”?", isPresented: Binding(get: { deletingFolder != nil }, set: { if !$0 { deletingFolder = nil } }), titleVisibility: .visible) {
            Button("Delete folder", role: .destructive) {
                guard let folder = deletingFolder else { return }
                Task {
                    do { try await album.deleteFolder(folder); if folderFilter == folder.id { folderFilter = nil } } catch { app.report(error) }
                }
            }
        } message: { Text("The photos stay in All photos.") }
    }

    private func folderChip(_ title: String, symbol: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(on ? Color.brand : Color.surface, in: Capsule())
                .foregroundStyle(on ? Color.onBrand : Color.primary)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func saveFolder() {
        let target = naming
        naming = nil
        let name = folderName
        Task {
            do {
                if case .rename(let folder) = target {
                    try await album.saveFolder(tripID: tripID, id: folder.id, name: name)
                } else {
                    folderFilter = try await album.saveFolder(tripID: tripID, name: name).id
                }
            } catch { app.report(error) }
        }
    }

    private func move(to folderID: UUID?) async {
        do {
            try await album.move(Array(selection), tripID: tripID, to: folderID)
            let name = album.folders(for: tripID).first { $0.id == folderID }?.name
            app.show(Toast(message: name.map { String(localized: "Moved to \($0)") } ?? String(localized: "Taken out of the folder"), style: .success))
            selecting = false
            selection = []
        } catch { app.report(error) }
    }

    /// Trip photos are removed 14 days after the trip ends; the week before, say when and offer to save them.
    @ViewBuilder
    private func expiryNotice(allCount: Int) -> some View {
        if let trip = app.store.trip(tripID) {
            if let date = trip.photosExpireAt, date > .now, allCount > 0 {
                VStack(alignment: .leading, spacing: 10) {
                    Label {
                        Text("These photos will be removed on \(date.formatted(.dateTime.month(.wide).day())). Save the ones you want to keep.")
                    } icon: { Image(systemName: "clock.badge.exclamationmark").foregroundStyle(Color.warning) }
                    .font(.subheadline)
                    Button {
                        Task { await save(album.photos(for: tripID)) }
                    } label: {
                        Label(saving ? "Saving…" : "Save all \(allCount) to my phone", systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(saving)
                    .accessibilityIdentifier("saveAllBeforeExpiry")
                }
                .padding(14)
                .background(Color.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(.horizontal, 12).padding(.bottom, 10)
            } else if trip.photosPurgedAt != nil, allCount == 0 {
                Text("Photos from this trip were removed 14 days after it ended.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(.horizontal, 16).padding(.bottom, 10)
            }
        }
    }

    private func statusBar(count: Int) -> some View {
        let pending = album.pendingCount(for: tripID)
        let peers = app.env.nearby.peers.count
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("^[\(count) photo](inflect: true)").font(.subheadline.bold())
                Spacer()
                if album.isSyncing || album.importing > 0 || app.env.nearby.photosInFlight > 0 { ProgressView().controlSize(.small) }
            }
            Group {
                if album.importing > 0 { Text("Adding \(album.importing)…") }
                if peers > 0 { Text("\(peers) nearby") }
                if pending > 0 {
                    Text(album.onWiFi ? "Uploading \(pending)…" : "\(pending) waiting for Wi-Fi")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private func importItems(_ items: [PhotosPickerItem]) async {
        defer { app.eggs.photosAdded(items.count) }
        var skipped = 0
        // Load in small batches to keep memory flat with hundreds of photos.
        for batch in stride(from: 0, to: items.count, by: 8).map({ Array(items[$0..<min($0 + 8, items.count)]) }) {
            var datas: [Data] = []
            for item in batch { if let data = try? await item.loadTransferable(type: Data.self) { datas.append(data) } }
            let result = await album.importOriginals(datas, tripID: tripID)
            skipped += result.duplicates
        }
        if skipped > 0 {
            app.show(Toast(message: skipped == 1 ? String(localized: "You already added that photo — skipped.")
                                                  : String(localized: "You already added \(skipped) of these — skipped."), style: .info))
        }
    }
}

@MainActor
private struct PhotoThumb: View {
    let photo: TripPhoto
    var selecting = false
    var selected = false
    @Environment(AppModel.self) private var app

    var body: some View {
        Color.surface
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image = app.env.photos.thumbnail(photo.id, size: 140) {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .clipped()
            .overlay(alignment: .topTrailing) {
                // Who added it.
                Text(photo.uploaderName)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.black.opacity(0.35), in: Capsule())
                    .padding(4)
            }
            .overlay(alignment: .bottomLeading) {
                if app.env.photos.pendingUpload.contains(photo.id) {
                    Image(systemName: "icloud.slash").font(.caption2).padding(4).foregroundStyle(.white).shadow(radius: 2)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if selecting {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3).foregroundStyle(selected ? Color.brand : .white).padding(5)
                        .background(Circle().fill(.black.opacity(selected ? 0 : 0.25)).padding(3))
                }
            }
            .overlay { if selected { Color.brand.opacity(0.25) } }
            .accessibilityLabel(Text("Photo from \(photo.uploaderName)"))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Full-screen pager: pinch or double-tap to zoom, swipe sideways between photos, swipe down to close.
@MainActor
struct PhotoViewer: View {
    let photos: [TripPhoto]
    let start: TripPhoto
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @State private var current: UUID
    @State private var dragY: CGFloat = 0
    @State private var zoomed = false
    @State private var working = false
    @State private var sharing: SharedFile?
    /// Filtered render handed to the share sheet; deleted when the sheet closes.
    @State private var sharedTemporary: URL?
    @State private var editing: TripPhoto?

    init(photos: [TripPhoto], start: TripPhoto) {
        self.photos = photos
        self.start = start
        _current = State(initialValue: start.id)
    }

    private var photo: TripPhoto { photos.first { $0.id == current } ?? start }
    private var url: URL { app.env.photos.fileURL(current) }

    var body: some View {
        ZStack {
            Color.black.opacity(1 - min(0.7, Double(abs(dragY)) / 500)).ignoresSafeArea()
            TabView(selection: $current) {
                ForEach(photos) { item in
                    PhotoZoomView(url: app.env.photos.fileURL(item.id), zoomed: $zoomed, dragY: $dragY) { dismiss() }
                        .tag(item.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
            .offset(y: dragY)

            VStack {
                HStack(spacing: 18) {
                    Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 30)) }
                        .accessibilityLabel(Text("Close"))
                    Spacer(minLength: 16)
                    // Filters, adjustments and crop live in the editor.
                    Button { editing = photo } label: {
                        Text("Edit").font(.headline)
                            .padding(.horizontal, 14).frame(minHeight: 36)
                            .background(.white.opacity(0.2), in: Capsule())
                            .frame(minHeight: 44)
                    }
                    .accessibilityLabel(Text("Edit"))
                    .accessibilityIdentifier("photoEdit")
                    if working {
                        ProgressView().tint(.white).frame(width: 52)
                    } else {
                        Button { Task { await savePhoto() } } label: {
                            Image(systemName: "square.and.arrow.down").font(.system(size: 24))
                        }
                        .accessibilityLabel(Text("Save to Photos"))
                        Button { Task { await sharePhoto() } } label: {
                            Image(systemName: "square.and.arrow.up").font(.system(size: 24))
                        }
                        .accessibilityLabel(Text("Share"))
                    }
                    if photo.uploaderId != app.authState.userID {
                        Menu {
                            Button(role: .destructive) {
                                UIApplication.shared.open(app.env.config.reportURL(kind: "photo", id: photo.id, tripID: photo.tripId))
                            } label: { Label("Report photo", systemImage: "exclamationmark.bubble") }
                        } label: { Image(systemName: "ellipsis.circle").font(.system(size: 24)) }
                        .accessibilityLabel(Text("More"))
                    }
                }
                .foregroundStyle(.white).padding(.horizontal, 16).padding(.top, 8)
                Spacer()
                HStack(spacing: 8) {
                    Text(initials(of: photo.uploaderName)).font(.caption.bold()).frame(width: 26, height: 26).background(Color.brand, in: Circle())
                    Text("\(photo.uploaderName)\(photo.takenAt.map { " · " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "")")
                        .font(.footnote)
                }
                .foregroundStyle(.white).padding(.bottom, 12)
            }
            .opacity(zoomed || dragY != 0 ? 0 : 1)
            .animation(.easeOut(duration: 0.15), value: zoomed)
        }
        .background(ClearBackground())
        .statusBarHidden()
        .sheet(item: $sharing, onDismiss: {
            if let file = sharedTemporary { try? FileManager.default.removeItem(at: file) }
            sharedTemporary = nil
        }) { file in
            ActivitySheet(items: [file.url])
        }
        .fullScreenCover(item: $editing) { photo in
            PhotoEditorView(photos: [photo])
        }
    }

    private var album: TripPhotoStore { app.env.photos }

    private func savePhoto() async {
        working = true
        defer { working = false }
        await saveTripPhotosToLibrary([photo], app: app)
    }

    private func sharePhoto() async {
        sharing = SharedFile(url: url)
    }
}

/// Lets the dimming background fade over the screen underneath while dragging to dismiss.
private struct ClearBackground: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView { UIView() }
    func updateUIView(_ view: UIView, context: Context) {
        DispatchQueue.main.async { view.superview?.superview?.backgroundColor = .clear }
    }
}

/// Native zooming (UIScrollView, like the Photos app): pinch, double-tap to zoom in/out, pan while zoomed.
/// When not zoomed, a vertical drag moves the photo and a long enough drag closes the viewer.
private struct PhotoZoomView: UIViewRepresentable {
    let url: URL
    /// Filtered preview laid over the photo (nil = none) at `overlayOpacity`.
    var overlayURL: URL? = nil
    var overlayOpacity: Double = 1
    @Binding var zoomed: Bool
    @Binding var dragY: CGFloat
    let onClose: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 6
        scroll.bouncesZoom = true
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.backgroundColor = .clear

        let imageView = UIImageView(image: UIImage(contentsOfFile: url.path))
        context.coordinator.loadedURL = url
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        scroll.addSubview(imageView)
        context.coordinator.imageView = imageView

        let overlay = UIImageView()
        overlay.contentMode = .scaleAspectFit
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.frame = imageView.bounds
        imageView.addSubview(overlay)
        context.coordinator.overlayView = overlay
        context.coordinator.showOverlay(overlayURL, opacity: overlayOpacity)

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)

        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.panned(_:)))
        pan.delegate = context.coordinator
        scroll.addGestureRecognizer(pan)
        context.coordinator.dismissPan = pan
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.loadedURL != url, let imageView = context.coordinator.imageView {
            context.coordinator.loadedURL = url
            imageView.image = UIImage(contentsOfFile: url.path)
        }
        context.coordinator.showOverlay(overlayURL, opacity: overlayOpacity)
        DispatchQueue.main.async {
            guard let imageView = context.coordinator.imageView, scroll.zoomScale == 1, imageView.frame.size != scroll.bounds.size else { return }
            imageView.frame = scroll.bounds
            scroll.contentSize = scroll.bounds.size
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        var parent: PhotoZoomView
        weak var imageView: UIImageView?
        weak var dismissPan: UIPanGestureRecognizer?
        var loadedURL: URL?
        weak var overlayView: UIImageView?
        private var overlayURL: URL?

        func showOverlay(_ url: URL?, opacity: Double) {
            guard let overlayView else { return }
            if url != overlayURL {
                overlayURL = url
                overlayView.image = url.flatMap { UIImage(contentsOfFile: $0.path) }
            }
            overlayView.isHidden = url == nil
            overlayView.alpha = CGFloat(opacity)
        }

        init(_ parent: PhotoZoomView) { self.parent = parent }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            let isZoomed = scrollView.zoomScale > 1.01
            if parent.zoomed != isZoomed { parent.zoomed = isZoomed }
        }

        @objc func doubleTapped(_ tap: UITapGestureRecognizer) {
            guard let scroll = tap.view as? UIScrollView else { return }
            if scroll.zoomScale > 1.01 {
                scroll.setZoomScale(1, animated: true)
            } else {
                let point = tap.location(in: imageView)
                let size = CGSize(width: scroll.bounds.width / 2.5, height: scroll.bounds.height / 2.5)
                scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
            }
        }

        /// Swipe down (or up) to close, only when not zoomed.
        @objc func panned(_ pan: UIPanGestureRecognizer) {
            guard let scroll = pan.view as? UIScrollView, scroll.zoomScale <= 1.01 else { return }
            let translation = pan.translation(in: scroll)
            switch pan.state {
            case .changed:
                parent.dragY = translation.y
            case .ended, .cancelled:
                let velocity = pan.velocity(in: scroll).y
                if abs(translation.y) > 120 || abs(velocity) > 900 {
                    parent.onClose()
                } else {
                    withAnimation(.spring(duration: 0.25)) { parent.dragY = 0 }
                }
            default: break
            }
        }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard gesture === dismissPan, let pan = gesture as? UIPanGestureRecognizer, let scroll = pan.view as? UIScrollView else { return true }
            let velocity = pan.velocity(in: scroll)
            // Vertical drags when not zoomed; horizontal ones stay with the page swiper.
            return scroll.zoomScale <= 1.01 && abs(velocity.y) > abs(velocity.x)
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            gesture === dismissPan && other is UIPinchGestureRecognizer
        }
    }
}

/// Photos opened in the editor together.
struct EditBatch: Identifiable {
    let id = UUID()
    let photos: [TripPhoto]
}

/// A file handed to the share sheet.
struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }
}

/// The system share sheet.
struct ActivitySheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
