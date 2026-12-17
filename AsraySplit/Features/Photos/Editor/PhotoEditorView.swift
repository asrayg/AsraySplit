import SwiftUI

/// Filters, adjustments and crop for saving or sharing trip photos. Edits stay on this phone; the shared photo
/// everyone sees is never changed.
@MainActor
struct PhotoEditorView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model: PhotoEditorModel
    @State private var showOriginal = false
    @State private var sharing: SharedFile?
    /// The edited copy handed to the share sheet; deleted when the sheet closes.
    @State private var sharedTemporary: URL?
    @State private var confirmReset = false
    private let snap = UISelectionFeedbackGenerator()

    init(photos: [TripPhoto]) {
        _model = State(initialValue: PhotoEditorModel(photos: photos))
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            previewArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            controls
                .padding(.top, 8)
            modePicker
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
        .tint(Color.brand)
        .environment(\.colorScheme, .dark)
        .task { await model.load(album: app.env.photos) }
        .onChange(of: model.mode) { _, _ in model.schedulePreview() }
        .sheet(item: $sharing, onDismiss: {
            if let file = sharedTemporary { try? FileManager.default.removeItem(at: file) }
            sharedTemporary = nil
        }) { file in
            ActivitySheet(items: [file.url])
        }
        .confirmationDialog("Reset all edits?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) { model.resetAll() }
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 4) {
            Button("Cancel") {
                model.rememberOnClose()
                dismiss()
            }
            .frame(minHeight: 44)
            .accessibilityIdentifier("editorCancel")
            Spacer()
            Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .frame(width: 44, height: 44)
                .disabled(!model.history.canUndo)
                .accessibilityLabel(Text("Undo"))
            Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .frame(width: 44, height: 44)
                .disabled(!model.history.canRedo)
                .accessibilityLabel(Text("Redo"))
            Menu {
                Button(role: .destructive) { confirmReset = true } label: { Label("Reset all", systemImage: "arrow.counterclockwise") }
                    .disabled(model.edit.isIdentity)
            } label: { Image(systemName: "ellipsis.circle") }
                .frame(width: 44, height: 44)
                .accessibilityLabel(Text("More"))
            Spacer()
            if !model.isBatch {
                Button { Task { await share() } } label: { Image(systemName: "square.and.arrow.up") }
                    .frame(width: 44, height: 44)
                    .disabled(model.isWorking || model.preview == nil)
                    .accessibilityLabel(Text("Share edited photo"))
                    .accessibilityIdentifier("editorShare")
            }
            Button { Task { await save() } } label: {
                Group {
                    if model.isWorking { ProgressView().tint(.black) } else { Text(model.isBatch ? "Save \(model.photos.count)" : "Save").bold() }
                }
                .frame(minWidth: 56, minHeight: 34)
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(.black)
            .disabled(model.isWorking || model.preview == nil)
            .accessibilityLabel(Text(model.isBatch ? "Save \(model.photos.count) edited photos to Photos" : "Save edited photo to Photos"))
            .accessibilityIdentifier("editorSave")
        }
        .font(.body)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    // MARK: Preview

    private var previewArea: some View {
        GeometryReader { proxy in
            let image = showOriginal ? model.original : (model.preview ?? model.original)
            ZStack {
                if let image {
                    let frame = fittedRect(image.size, in: proxy.size)
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                        .accessibilityLabel(Text(showOriginal ? "Original photo" : "Edited photo"))
                    if model.mode == .crop && !showOriginal {
                        CropOverlay(crop: Binding(get: { model.edit.crop }, set: { new in model.update { $0.crop = new } }),
                                    frame: frame, imageSize: model.imageSize) { model.commit() }
                    }
                } else {
                    ProgressView().tint(.white).position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                }
            }
            .contentShape(Rectangle())
            // Press and hold to compare with the original (not while cropping: that drags the crop box).
            .onLongPressGesture(minimumDuration: 0.15, maximumDistance: 30, perform: {}, onPressingChanged: { pressing in
                if model.mode != .crop { showOriginal = pressing }
            })
            .overlay(alignment: .top) {
                VStack(spacing: 6) {
                    if showOriginal { badge("Original") }
                    if model.isBatch { badge("Editing \(model.photos.count) photos — the same edit is applied to each") }
                    if let status = model.status { badge(status).accessibilityIdentifier("editorStatus") }
                }
                .padding(.top, 8)
            }
        }
        .padding(.horizontal, 12)
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.black.opacity(0.6), in: Capsule())
    }

    private func fittedRect(_ size: CGSize, in container: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        let scale = min(container.width / size.width, container.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: (container.width - w) / 2, y: (container.height - h) / 2, width: w, height: h)
    }

    // MARK: Controls

    @ViewBuilder private var controls: some View {
        switch model.mode {
        case .looks: looksPanel
        case .adjust: adjustPanel
        case .crop: cropPanel
        }
    }

    private var looksPanel: some View {
        VStack(spacing: 10) {
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(model.lookOptions) { option in
                            lookCell(option).id(option.id)
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .accessibilityIdentifier("lookStrip")
                .onAppear { reader.scrollTo(model.edit.look.key, anchor: .center) }
            }
            .frame(height: 104)
            if model.edit.look != .none {
                sliderRow(title: String(localized: "Intensity"), value: model.edit.lookIntensity * 100, format: "%.0f%%") {
                    Slider(value: Binding(get: { model.edit.lookIntensity }, set: { v in model.update { $0.setIntensity(v) } }), in: 0...1) { editing in
                        if !editing { model.commit() }
                    }
                    .accessibilityLabel(Text("Filter intensity"))
                    .accessibilityValue(Text("\(Int((model.edit.lookIntensity * 100).rounded())) percent"))
                    .accessibilityIdentifier("lookIntensity")
                }
            } else {
                Text("Hold the photo to compare with the original.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(minHeight: 44)
            }
        }
    }

    private func lookCell(_ option: PhotoEditorModel.LookOption) -> some View {
        let selected = model.edit.look == option.look
        return Button { model.choose(option.look) } label: {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.1))
                    if let thumb = model.thumbnails[option.id] {
                        Image(uiImage: thumb).resizable().scaledToFill()
                    }
                }
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? Color.brand : .clear, lineWidth: 3))
                Text(option.title)
                    .font(.caption2.weight(selected ? .bold : .regular))
                    .lineLimit(1)
                    .frame(width: 72)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(option.title))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("look-\(option.id)")
    }

    private var adjustPanel: some View {
        let adjustment = model.adjustment
        let value = model.edit[adjustment]
        return VStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(Adjustment.allCases) { item in
                        let selected = item == adjustment
                        let changed = model.edit[item] != 0
                        Button { model.adjustment = item } label: {
                            VStack(spacing: 6) {
                                Image(systemName: item.symbol)
                                    .font(.title3)
                                    .frame(width: 48, height: 48)
                                    .background(Circle().fill(selected ? Color.white.opacity(0.22) : Color.white.opacity(0.08)))
                                    .overlay(Circle().strokeBorder(changed ? Color.brand : .clear, lineWidth: 2))
                                Text(item.title).font(.caption2.weight(selected ? .bold : .regular)).lineLimit(1)
                            }
                            .frame(minWidth: 64)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(changed ? "\(item.title), changed" : item.title))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("adjust-\(item.rawValue)")
                    }
                }
                .padding(.horizontal, 12)
            }
            .frame(height: 84)
            sliderRow(title: adjustment.title, value: value * 100, format: "%+.0f", reset: value != 0 ? { model.apply { $0[adjustment] = 0 } } : nil) {
                Slider(value: Binding(get: { model.edit[adjustment] }, set: { v in setAdjustment(adjustment, v) }), in: adjustment.range) { editing in
                    if !editing { model.commit() }
                }
                .accessibilityLabel(Text(adjustment.title))
                .accessibilityValue(Text("\(Int((value * 100).rounded()))"))
                .accessibilityIdentifier("adjustSlider")
            }
        }
    }

    /// Snaps to 0 near the middle, with a tick, so "no change" is easy to find.
    private func setAdjustment(_ adjustment: Adjustment, _ raw: Double) {
        let snapped = abs(raw) < 0.04 ? 0 : raw
        let before = model.edit[adjustment]
        if snapped == 0, before != 0 { snap.selectionChanged() }
        model.update { $0[adjustment] = snapped }
    }

    private var cropPanel: some View {
        let crop = model.edit.crop
        return VStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(AspectPreset.allCases) { preset in
                        let selected = crop.aspect == preset
                        Button { model.setAspect(preset) } label: {
                            Text(preset.title)
                                .font(.subheadline.weight(selected ? .bold : .regular))
                                .padding(.horizontal, 14)
                                .frame(minHeight: 44)
                                .foregroundStyle(selected ? Color.black : Color.white)
                                .background(selected ? Color.white : Color.white.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Aspect \(preset.title)"))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("aspect-\(preset.rawValue)")
                    }
                }
                .padding(.horizontal, 12)
            }
            sliderRow(title: String(localized: "Straighten"), value: crop.straighten, format: "%+.1f°",
                      reset: crop.straighten != 0 ? { model.apply { $0.crop.straighten = 0 } } : nil) {
                Slider(value: Binding(get: { model.edit.crop.straighten }, set: { v in
                    let snapped = abs(v) < 0.6 ? 0 : v
                    if snapped == 0, model.edit.crop.straighten != 0 { snap.selectionChanged() }
                    model.update { $0.crop.straighten = snapped }
                }), in: -CropSettings.maxStraighten...CropSettings.maxStraighten) { editing in
                    if !editing { model.commit() }
                }
                .accessibilityLabel(Text("Straighten"))
                .accessibilityValue(Text("\(Int(crop.straighten.rounded())) degrees"))
            }
            HStack(spacing: 24) {
                Button { model.rotate() } label: { Label("Rotate", systemImage: "rotate.left") }
                    .accessibilityIdentifier("cropRotate")
                Button { model.flip() } label: { Label("Flip", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") }
                    .accessibilityIdentifier("cropFlip")
                Button { model.resetCrop() } label: { Label("Reset", systemImage: "arrow.counterclockwise") }
                    .disabled(crop.isIdentity)
            }
            .font(.subheadline)
            .frame(minHeight: 44)
        }
    }

    private func sliderRow<S: View>(title: String, value: Double, format: String, reset: (() -> Void)? = nil, @ViewBuilder slider: () -> S) -> some View {
        VStack(spacing: 2) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold))
                Spacer()
                Text(String(format: format, value)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                if let reset {
                    Button("Reset", action: reset).font(.subheadline).frame(minHeight: 44)
                }
            }
            .frame(minHeight: 44)
            slider()
        }
        .padding(.horizontal, 20)
    }

    private var modePicker: some View {
        HStack {
            ForEach(PhotoEditorModel.Mode.allCases) { mode in
                let selected = model.mode == mode
                Button { model.mode = mode } label: {
                    VStack(spacing: 4) {
                        Image(systemName: mode.symbol).font(.title3)
                        Text(mode.title).font(.caption.weight(selected ? .bold : .regular))
                    }
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(selected ? Color.brand : Color.white.opacity(0.8))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("editorMode-\(mode.rawValue)")
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 4)
    }

    // MARK: Actions

    private func save() async {
        if await model.save(app: app) {
            try? await Task.sleep(for: .milliseconds(900))
            dismiss()
        }
    }

    private func share() async {
        if let url = await model.shareFile(album: app.env.photos) {
            sharedTemporary = url
            sharing = SharedFile(url: url)
        }
    }
}

/// The crop box over the photo: drag inside to move it, drag a corner to resize (keeping the aspect preset).
private struct CropOverlay: View {
    @Binding var crop: CropSettings
    let frame: CGRect
    let imageSize: CGSize
    let onEnd: () -> Void
    @State private var moveStart: CGRect?

    var body: some View {
        let r = crop.rect
        let box = CGRect(x: frame.minX + r.minX * frame.width, y: frame.minY + r.minY * frame.height,
                         width: r.width * frame.width, height: r.height * frame.height)
        ZStack {
            Color.clear
            // Dim everything outside the box.
            Path { path in
                path.addRect(frame)
                path.addRect(box)
            }
            .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)
            // Rule-of-thirds grid and border.
            Path { path in
                for i in 1...2 {
                    let x = box.minX + box.width * CGFloat(i) / 3, y = box.minY + box.height * CGFloat(i) / 3
                    path.move(to: CGPoint(x: x, y: box.minY)); path.addLine(to: CGPoint(x: x, y: box.maxY))
                    path.move(to: CGPoint(x: box.minX, y: y)); path.addLine(to: CGPoint(x: box.maxX, y: y))
                }
            }
            .stroke(Color.white.opacity(0.35), lineWidth: 0.5)
            .allowsHitTesting(false)
            Rectangle()
                .strokeBorder(Color.white, lineWidth: 1.5)
                .frame(width: box.width, height: box.height)
                .position(x: box.midX, y: box.midY)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        let start = moveStart ?? crop.rect
                        moveStart = start
                        var next = crop
                        next.rect = start
                        next.move(by: CGVector(dx: value.translation.width / frame.width, dy: value.translation.height / frame.height))
                        crop = next
                    }
                    .onEnded { _ in moveStart = nil; onEnd() })
                .accessibilityLabel(Text("Crop area"))
            ForEach(Array(CropCorner.allCases.enumerated()), id: \.offset) { _, corner in
                let point = position(of: corner, in: box)
                CornerHandle(corner: corner)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .position(point)
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("cropOverlay"))
                        .onChanged { value in
                            var next = crop
                            next.drag(corner, to: CGPoint(x: (value.location.x - frame.minX) / frame.width,
                                                          y: (value.location.y - frame.minY) / frame.height), imageSize: imageSize)
                            crop = next
                        }
                        .onEnded { _ in onEnd() })
                    .accessibilityHidden(true)
            }
        }
        .coordinateSpace(name: "cropOverlay")
    }

    private func position(of corner: CropCorner, in box: CGRect) -> CGPoint {
        switch corner {
        case .topLeft: CGPoint(x: box.minX, y: box.minY)
        case .topRight: CGPoint(x: box.maxX, y: box.minY)
        case .bottomLeft: CGPoint(x: box.minX, y: box.maxY)
        case .bottomRight: CGPoint(x: box.maxX, y: box.maxY)
        }
    }
}

private struct CornerHandle: View {
    let corner: CropCorner

    var body: some View {
        Path { path in
            let l: CGFloat = 16, c = CGPoint(x: 22, y: 22)
            let dx: CGFloat = (corner == .topLeft || corner == .bottomLeft) ? 1 : -1
            let dy: CGFloat = (corner == .topLeft || corner == .topRight) ? 1 : -1
            path.move(to: CGPoint(x: c.x + dx * l, y: c.y))
            path.addLine(to: c)
            path.addLine(to: CGPoint(x: c.x, y: c.y + dy * l))
        }
        .stroke(Color.white, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
    }
}
