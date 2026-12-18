import PhotosUI
import SwiftUI

@MainActor
struct ChatView: View {
    let tripID: TripID
    @Environment(AppModel.self) private var app
    @Environment(TripStore.self) private var store
    @State private var draft = ""
    @State private var announce = false
    @State private var pinning = false
    @State private var editing: ChatMessage?
    @State private var replyingTo: ChatMessage?
    @State private var reactingTo: UUID?
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var choosingPhotos = false
    @State private var viewingPhoto: TripPhoto?
    /// How far the conversation is dragged left to reveal send times (like Messages).
    @GestureState private var timeReveal: CGFloat = 0
    static var quickReactions: [String] { ["❤️", "👍", "👎", "😂", "‼️", BuildFlavor.isCrew ? "🇵🇷" : "❓"] }
    @FocusState private var typing: Bool

    /// Announcements notify everyone loudly, so only one person per trip can send them (the server enforces
    /// this too): the trip owner, or Asray on the crew build's trip.
    private var canAnnounce: Bool {
        if BuildFlavor.isCrew { return UserDefaults.standard.string(forKey: AppModel.crewNameKey) == "Asray" }
        guard let owner = store.trip(tripID)?.ownerId else { return false }
        return owner == store.currentUserID
    }

    private var chat: ChatStore { app.env.chat }
    private var nearby: NearbyMesh { app.env.nearby }

    var body: some View {
        let messages = chat.messages(for: tripID)
        let lastMineID = messages.last(where: { chat.isMine($0) })?.id
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if messages.isEmpty {
                        ContentUnavailableView("No messages yet", systemImage: "bubble.left.and.bubble.right",
                                               description: Text("Messages you send here go to everyone on the trip."))
                            .padding(.top, 60)
                    }
                    ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                        let previous = index > 0 ? messages[index - 1] : nil
                        let next = index + 1 < messages.count ? messages[index + 1] : nil
                        if ChatLayout.showsTimeHeader(message, after: previous) {
                            Text(ChatLayout.header(for: message.sentAt))
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.top, index == 0 ? 4 : 14)
                                .padding(.bottom, 6)
                        }
                        row(message,
                            firstInGroup: !ChatLayout.groups(message, with: previous),
                            lastInGroup: !ChatLayout.groups(next, with: message),
                            showsStatus: message.id == lastMineID || chat.failed.contains(message.id))
                            .id(message.id)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .simultaneousGesture(
                DragGesture(minimumDistance: 24)
                    .updating($timeReveal) { value, state, _ in
                        guard abs(value.translation.width) > abs(value.translation.height) * 1.5 else { return }
                        state = min(0, max(-64, value.translation.width))
                    }
            )
            .animation(.interactiveSpring(response: 0.3, dampingFraction: 0.85), value: timeReveal)
            .onTapGesture { typing = false; withAnimation(.snappy(duration: 0.18)) { reactingTo = nil } }
            .onChange(of: messages.last?.id) { _, last in
                if let last { withAnimation { proxy.scrollTo(last, anchor: .bottom) } }
            }
            .onAppear { if let last = messages.last?.id { proxy.scrollTo(last, anchor: .bottom) } }
        }
        .safeAreaInset(edge: .top) { if !nearby.peers.isEmpty { nearbyBar } }
        .safeAreaInset(edge: .bottom) { composer }
        .background(Color(.systemBackground).ignoresSafeArea())
        .navigationTitle(store.trip(tripID)?.name ?? String(localized: "Chat"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await chat.refresh(tripID: tripID) }
        .onAppear { if app.tab == .chat { chat.markRead(tripID) } }
        .onChange(of: app.tab) { old, new in if old == .chat || new == .chat { chat.markRead(tripID) } }
        .onChange(of: messages.count) { _, _ in if app.tab == .chat { chat.markRead(tripID) } }
        .task { await chat.watch(tripID: tripID) }
        .photosPicker(isPresented: $choosingPhotos, selection: $pickedPhotos, maxSelectionCount: 10, selectionBehavior: .ordered, matching: .images)
        .onChange(of: pickedPhotos) { _, items in
            guard !items.isEmpty else { return }
            pickedPhotos = []
            Task { await sendPhotos(items) }
        }
        .fullScreenCover(item: $viewingPhoto) { photo in
            PhotoViewer(photos: app.env.photos.photos(for: tripID), start: photo)
        }
    }

    private func sendPhotos(_ items: [PhotosPickerItem]) async {
        var datas: [Data] = []
        for item in items { if let data = try? await item.loadTransferable(type: Data.self) { datas.append(data) } }
        let ids = await app.env.photos.addReturningIDs(datas, tripID: tripID)
        for id in ids { await chat.send(ChatMessage.photoBody(id), tripID: tripID) }
        if ids.count < items.count { app.show(Toast(message: String(localized: "Some photos couldn’t be added."), style: .warning)) }
    }

    private var nearbyBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "antenna.radiowaves.left.and.right")
            Text("Nearby: " + nearby.peers.map(\.name).joined(separator: ", ")).lineLimit(1)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .accessibilityElement(children: .combine)
    }

    // MARK: Composer (Messages-style: + on the left, rounded field with the send arrow inside)

    private var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var composer: some View {
        VStack(spacing: 0) {
            if let replyingTo, editing == nil {
                contextBar(title: "Replying to \(chat.isMine(replyingTo) ? String(localized: "yourself") : replyingTo.senderName)",
                           text: replyingTo.body, icon: "arrowshape.turn.up.left.fill") { self.replyingTo = nil }
            }
            if let editing {
                contextBar(title: "Editing message", text: editing.body, icon: "pencil") { self.editing = nil; draft = "" }
            }
            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    Button { choosingPhotos = true } label: { Label("Photos", systemImage: "photo.on.rectangle") }
                    Button { Task { await sendPin() } } label: { Label("Share my location", systemImage: "location.fill") }
                        .disabled(pinning)
                    if canAnnounce {
                        Button { announce.toggle() } label: {
                            Label(announce ? "Turn off announcement" : "Announcement to everyone", systemImage: "megaphone")
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 34, height: 34)
                        .background(Color(.systemGray5), in: Circle())
                }
                .tint(.secondary)
                .accessibilityLabel(Text("More: photos, location"))
                .accessibilityIdentifier("chatPlus")

                HStack(alignment: .bottom, spacing: 4) {
                    TextField(announce ? "Announcement" : "Message", text: $draft, axis: .vertical)
                        .focused($typing)
                        .lineLimit(1...6)
                        .padding(.leading, 14).padding(.vertical, 8)
                        .accessibilityIdentifier("chatField")
                    if canSend {
                        Button(action: send) {
                            Image(systemName: editing == nil ? "arrow.up.circle.fill" : "checkmark.circle.fill")
                                .font(.system(size: 28))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, announce ? Color.orange : ChatLayout.myBubble)
                        }
                        .padding(.trailing, 3).padding(.bottom, 3)
                        .accessibilityLabel(Text("Send"))
                        .accessibilityIdentifier("chatSend")
                        .transition(.scale.combined(with: .opacity))
                    }
                }
                .frame(minHeight: 36)
                .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(announce ? Color.orange : Color(.systemGray4), lineWidth: announce ? 1.5 : 1))
                .animation(.snappy(duration: 0.15), value: canSend)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
        }
        .background(.bar)
    }

    private func contextBar(title: LocalizedStringKey, text: String, icon: String, cancel: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(ChatLayout.myBubble)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.caption.bold())
                Text(text).font(.caption).lineLimit(1).foregroundStyle(.secondary)
            }
            Spacer()
            Button(action: cancel) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                .accessibilityLabel(Text("Cancel"))
        }
        .padding(.horizontal, 16).padding(.top, 8)
    }

    private func send() {
        let text = draft
        draft = ""
        if let original = editing {
            editing = nil
            Task { await chat.edit(original, to: text) }
            return
        }
        let loud = announce
        announce = false
        let reply = replyingTo?.id
        replyingTo = nil
        Task { await chat.send(text, tripID: tripID, announce: loud, replyTo: reply) }
        app.eggs.chatSent(text)
    }

    // MARK: Messages

    @ViewBuilder
    private func row(_ message: ChatMessage, firstInGroup: Bool, lastInGroup: Bool, showsStatus: Bool) -> some View {
        let mine = chat.isMine(message)
        let reactions = message.reactions ?? []
        VStack(alignment: mine ? .trailing : .leading, spacing: 2) {
            if !mine && firstInGroup {
                Text(message.senderName).font(.caption).foregroundStyle(.secondary)
                    .padding(.leading, 36 + 12).padding(.top, 6)
            }
            if let replyID = message.replyTo { replyQuote(replyID, mine: mine) }
            HStack(alignment: .bottom, spacing: 8) {
                if mine { Spacer(minLength: 56) }
                if !mine {
                    Group {
                        if lastInGroup { Avatar(name: message.senderName, size: 28, tint: Color(.systemGray)) } else { Color.clear }
                    }
                    .frame(width: 28, height: 28)
                }
                content(message, mine: mine, tail: lastInGroup)
                    .overlay(alignment: mine ? .topLeading : .topTrailing) {
                        if !reactions.isEmpty { tapbackBadge(message, reactions, mine: mine) }
                    }
                    .overlay(alignment: mine ? .topTrailing : .topLeading) {
                        if reactingTo == message.id { reactionBar(message).offset(y: -50) }
                    }
                    .padding(.top, reactions.isEmpty ? 0 : 14)
                    .onTapGesture(count: 2) { withAnimation(.snappy(duration: 0.18)) { reactingTo = message.id } }
                    .contextMenu { menu(message, mine: mine) }
                if !mine { Spacer(minLength: 56) }
            }
            .offset(x: timeReveal)
            .overlay(alignment: .trailing) {
                Text(message.sentAt, style: .time)
                    .font(.caption2).foregroundStyle(.secondary)
                    .offset(x: 64 + timeReveal)
                    .opacity(timeReveal < -8 ? 1 : 0)
                    .accessibilityHidden(true)
            }
            if message.editedAt != nil {
                Text("Edited").font(.caption2.weight(.medium)).foregroundStyle(ChatLayout.myBubble)
                    .padding(mine ? .trailing : .leading, mine ? 6 : 42)
            }
            if mine && showsStatus { status(message) }
        }
        .padding(.top, firstInGroup ? 8 : 2)
        .zIndex(reactingTo == message.id ? 1 : 0)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: Text("React")) { reactingTo = message.id }
    }

    @ViewBuilder
    private func content(_ message: ChatMessage, mine: Bool, tail: Bool) -> some View {
        if let photoID = message.photoID {
            ChatPhotoBubble(photoID: photoID, tripID: tripID) { viewingPhoto = $0 }
        } else if let pin = message.pinnedCoordinate {
            PinBubble(latitude: pin.latitude, longitude: pin.longitude, url: message.mapsURL)
        } else if message.isAnnouncement == true {
            Label(message.body, systemImage: "megaphone.fill")
                .padding(.horizontal, 12).padding(.vertical, 8)
                .padding(mine ? .trailing : .leading, MessageBubbleShape.tailRoom)
                .foregroundStyle(Color.primary)
                .background(MessageBubbleShape(mine: mine, tail: tail).fill(Color.orange.opacity(0.22)))
                .overlay(MessageBubbleShape(mine: mine, tail: tail).stroke(Color.orange, lineWidth: 1))
        } else if ChatLayout.isJumboEmoji(message.body) {
            Text(message.body).font(.system(size: 48)).padding(.vertical, 2)
        } else {
            Text(message.body)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .padding(mine ? .trailing : .leading, MessageBubbleShape.tailRoom)
                .foregroundStyle(mine ? Color.white : Color.primary)
                .background(MessageBubbleShape(mine: mine, tail: tail).fill(mine ? ChatLayout.myBubble : ChatLayout.theirBubble))
                .textSelection(.disabled)
        }
    }

    private func replyQuote(_ replyID: UUID, mine: Bool) -> some View {
        let original = chat.message(replyID, in: tripID)
        return HStack {
            if mine { Spacer(minLength: 80) }
            Text(original.map { $0.deletedAt == nil ? $0.body : String(localized: "Deleted message") } ?? "…")
                .font(.footnote).lineLimit(2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color(.systemGray4), lineWidth: 1))
                .padding(.leading, mine ? 0 : 36)
            if !mine { Spacer(minLength: 80) }
        }
        .accessibilityLabel(Text("Reply to: \(original?.body ?? "")"))
    }

    @ViewBuilder
    private func status(_ message: ChatMessage) -> some View {
        if chat.failed.contains(message.id) {
            Label("Not Delivered", systemImage: "exclamationmark.circle.fill")
                .font(.caption2.weight(.medium)).foregroundStyle(.red)
        } else if chat.unsent.contains(message.id) {
            Text("Sending…").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
        } else {
            Text("Delivered").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func menu(_ message: ChatMessage, mine: Bool) -> some View {
        Button { withAnimation(.snappy(duration: 0.18)) { reactingTo = message.id } } label: { Label("Tapback", systemImage: "face.smiling") }
        Button { replyingTo = message; editing = nil; typing = true } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
        if message.photoID == nil && message.pinnedCoordinate == nil {
            Button { UIPasteboard.general.string = message.body } label: { Label("Copy", systemImage: "doc.on.doc") }
        }
        if mine {
            if message.pinnedCoordinate == nil && message.photoID == nil {
                Button { editing = message; draft = message.body; typing = true } label: { Label("Edit", systemImage: "pencil") }
            }
            Button(role: .destructive) { Task { await chat.delete(message) } } label: { Label("Unsend", systemImage: "arrow.uturn.backward") }
        } else {
            Button(role: .destructive) {
                UIApplication.shared.open(app.env.config.reportURL(kind: "message", id: message.id, tripID: message.tripId))
            } label: { Label("Report", systemImage: "exclamationmark.bubble") }
        }
    }
}

extension ChatView {
    /// Double-tap a message (or long-press → Tapback) for the Messages-style row of reactions above it.
    private func reactionBar(_ message: ChatMessage) -> some View {
        let picked = Set((message.reactions ?? []).filter { $0.userId == chat.userID }.map(\.emoji))
        return HStack(spacing: 2) {
            ForEach(Self.quickReactions, id: \.self) { emoji in
                Button {
                    Task { await chat.toggleReaction(emoji, on: message) }
                    withAnimation(.snappy(duration: 0.18)) { reactingTo = nil }
                } label: {
                    Text(emoji).font(.title3).frame(width: 38, height: 38)
                        .background(picked.contains(emoji) ? ChatLayout.myBubble.opacity(0.85) : Color.clear, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("React \(emoji)"))
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        .fixedSize()
        .transition(.scale(scale: 0.8, anchor: .bottom).combined(with: .opacity))
    }

    /// The little bubble on the message's top corner, like a Messages tapback.
    private func tapbackBadge(_ message: ChatMessage, _ reactions: [ChatReaction], mine: Bool) -> some View {
        let groups = ReactionGroup.make(reactions)
        let mineReacted = reactions.contains { $0.userId == chat.userID }
        let names = groups.map { "\($0.emoji) " + $0.people.map(\.displayName).joined(separator: ", ") }.joined(separator: "; ")
        return Button { withAnimation(.snappy(duration: 0.18)) { reactingTo = message.id } } label: {
            HStack(spacing: 1) {
                ForEach(groups.prefix(3)) { Text($0.emoji).font(.system(size: 13)) }
                if reactions.count > 1 { Text("\(reactions.count)").font(.caption2.bold()).foregroundStyle(mineReacted ? .white : .secondary) }
            }
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(mineReacted ? ChatLayout.myBubble : Color(.systemGray5), in: Capsule())
            .overlay(Capsule().strokeBorder(Color(.systemBackground), lineWidth: 2))
        }
        .buttonStyle(.plain)
        .offset(x: mine ? -10 : 10, y: -14)
        .accessibilityLabel(Text("Reactions: \(names)"))
    }

    private func sendPin() async {
        pinning = true
        defer { pinning = false }
        guard let fix = await app.env.location.currentLocation() else {
            app.show(Toast(message: String(localized: "Couldn’t get your location. Check Location access in Settings."), style: .warning))
            return
        }
        let name = app.profile?.displayName ?? "Me"
        let body = ChatMessage.locationBody(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude, label: "\(name) is here")
        await chat.send(body, tripID: tripID)
    }
}

/// Layout rules borrowed from Messages: grouping, time headers, colors, big emoji.
enum ChatLayout {
    static let myBubble = Color(red: 0.04, green: 0.52, blue: 1.0)
    static let theirBubble = Color(.systemGray5)
    /// Messages from the same person within this many seconds share a group (one name, one tail, one avatar).
    static let groupGap: TimeInterval = 60 * 3
    /// A centered date/time header appears when this much time passed since the previous message.
    static let headerGap: TimeInterval = 60 * 15

    static func groups(_ message: ChatMessage?, with previous: ChatMessage?) -> Bool {
        guard let message, let previous else { return false }
        return message.senderId == previous.senderId && message.isAnnouncement != true && previous.isAnnouncement != true
            && message.sentAt.timeIntervalSince(previous.sentAt) < groupGap
    }

    static func showsTimeHeader(_ message: ChatMessage, after previous: ChatMessage?) -> Bool {
        guard let previous else { return true }
        return message.sentAt.timeIntervalSince(previous.sentAt) >= headerGap
    }

    /// "Today 1:45 PM", "Yesterday 9:02 AM", "Tuesday 6:10 PM", or "Mon, Dec 8 at 6:10 PM".
    static func header(for date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return String(localized: "Today \(time)") }
        if calendar.isDateInYesterday(date) { return String(localized: "Yesterday \(time)") }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day, days < 7 {
            return date.formatted(.dateTime.weekday(.wide)) + " " + time
        }
        return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) + " " + String(localized: "at") + " " + time
    }

    /// One to three emoji and nothing else are shown large, without a bubble.
    static func isJumboEmoji(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...3).contains(trimmed.count) else { return false }
        return trimmed.allSatisfy { ch in ch.unicodeScalars.contains { $0.properties.isEmojiPresentation } || (ch.unicodeScalars.count > 1 && ch.unicodeScalars.first!.properties.isEmoji) }
    }
}

/// A chat bubble with the Messages-style tail on the last message of a group.
struct MessageBubbleShape: Shape {
    let mine: Bool
    let tail: Bool
    static let tailRoom: CGFloat = 5

    func path(in rect: CGRect) -> Path {
        let radius: CGFloat = min(18, rect.height / 2)
        // Every bubble leaves room for a tail, so a group's bubbles line up whether or not they have one.
        let inset = Self.tailRoom
        let body = CGRect(x: mine ? 0 : inset, y: 0, width: rect.width - inset, height: rect.height)
        let path = Path(roundedRect: body, cornerRadius: radius, style: .continuous)
        guard tail else { return path }
        // Tail: curls out of the bottom corner on the sender's side.
        var t = Path()
        let edge = mine ? body.maxX : body.minX
        let dir: CGFloat = mine ? 1 : -1
        t.move(to: CGPoint(x: edge - dir * 12, y: rect.maxY - 14))
        t.addLine(to: CGPoint(x: edge, y: rect.maxY - 14))
        t.addQuadCurve(to: CGPoint(x: edge + dir * 5, y: rect.maxY), control: CGPoint(x: edge, y: rect.maxY - 3))
        t.addQuadCurve(to: CGPoint(x: edge - dir * 12, y: rect.maxY - 3), control: CGPoint(x: edge - dir * 4, y: rect.maxY))
        t.closeSubpath()
        // A union, not addPath: the mirrored tail winds the other way and would punch a hole under nonzero fill.
        return path.union(t)
    }
}

import MapKit

/// Map snapshot-style bubble for a 📍 message; tap opens Apple Maps.
@MainActor
private struct PinBubble: View {
    let latitude: Double
    let longitude: Double
    let url: URL?
    @Environment(\.openURL) private var openURL

    var body: some View {
        let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        Button { if let url { openURL(url) } } label: {
            Map(initialPosition: .region(MKCoordinateRegion(center: coordinate, latitudinalMeters: 600, longitudinalMeters: 600)), interactionModes: []) {
                Marker("", systemImage: "mappin", coordinate: coordinate)
            }
            .frame(width: 220, height: 140)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(alignment: .bottomLeading) {
                Label("Open in Maps", systemImage: "arrow.up.right.square").font(.caption2.bold())
                    .padding(6).background(.ultraThinMaterial, in: Capsule()).padding(6)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Shared location. Opens in Maps."))
    }
}


/// Photo message: shows the album photo (it may still be arriving over Bluetooth or from the server).
@MainActor
private struct ChatPhotoBubble: View {
    let photoID: UUID
    let tripID: TripID
    let open: (TripPhoto) -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        let album = app.env.photos
        Group {
            if let photo = album.photos[photoID], let image = album.thumbnail(photoID, size: 240), album.hasFile(photoID) {
                Button { open(photo) } label: {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: 220, height: 220 * min(1.5, max(0.6, CGFloat(photo.height) / CGFloat(max(photo.width, 1)))))
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Photo from \(photo.uploaderName)"))
            } else {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.surface)
                    .frame(width: 220, height: 160)
                    .overlay { VStack(spacing: 6) { ProgressView(); Text("Photo arriving…").font(.caption).foregroundStyle(.secondary) } }
                    .task { await album.sync(tripIDs: [tripID], allowCellular: true) }
            }
        }
    }
}

/// One emoji's reactions on a message, most-used first (ties by emoji).
struct ReactionGroup: Identifiable, Equatable {
    let emoji: String
    let people: [ChatReaction]
    var id: String { emoji }

    func includes(_ user: UserID?) -> Bool { people.contains { $0.userId == user } }

    static func make(_ reactions: [ChatReaction]) -> [ReactionGroup] {
        let byEmoji: [String: [ChatReaction]] = Dictionary(grouping: reactions, by: { (r: ChatReaction) -> String in r.emoji })
        let groups: [ReactionGroup] = byEmoji.map { (key: String, value: [ChatReaction]) -> ReactionGroup in
            ReactionGroup(emoji: key, people: value)
        }
        return groups.sorted { (a: ReactionGroup, b: ReactionGroup) -> Bool in
            if a.people.count != b.people.count { return a.people.count > b.people.count }
            return a.emoji < b.emoji
        }
    }
}

private struct ReactionChip: View {
    let group: ReactionGroup
    let mine: Bool
    let action: () -> Void

    var body: some View {
        let count: Int = group.people.count
        let title: String = count > 1 ? "\(group.emoji) \(count)" : group.emoji
        let names: String = group.people.map(\.displayName).joined(separator: ", ")
        let fill: Color = mine ? Color.brand.opacity(0.25) : Color.surface
        let stroke: Color = mine ? Color.brand : Color.clear
        return Button(action: action) {
            Text(title)
                .font(.caption)
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(fill, in: Capsule())
                .overlay(Capsule().stroke(stroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(group.emoji) from \(names)"))
    }
}
