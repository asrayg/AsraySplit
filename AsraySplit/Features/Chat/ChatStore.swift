import Foundation
import Observation

/// Trip chat for all trips. Messages travel two ways and are merged by id:
/// - nearby phones over Bluetooth / peer Wi-Fi (instant, no internet), and
/// - Supabase (durable history, delivery when apart).
/// Your own messages stay "unsent" until the server confirms them; they retry automatically.
/// The on-device cache is just a cache — the server copy is the record.
@MainActor
@Observable
final class ChatStore {
    private(set) var byTrip: [TripID: [UUID: ChatMessage]] = [:]
    private(set) var unsent: Set<UUID> = []
    /// Edits/deletes of my messages that the server hasn't confirmed yet (newest local version).
    private(set) var pendingChanges: [UUID: ChatMessage] = [:]
    /// My messages the server refused for good (e.g. I was removed from the trip). Shown as "Not sent"; never retried.
    private(set) var failed: Set<UUID> = []
    /// Messages whose local edit/delete the server refused: the next server copy replaces the local one.
    private var refused: Set<UUID> = []
    /// When each message first reached this phone, by this phone's clock. Unread counts use it rather than the
    /// sender's `sentAt`, so a sender whose clock is behind can't slip a message in "before" I last read the chat.
    private(set) var arrivedAt: [UUID: Date] = [:]
    var userID: UserID?
    var displayName = ""

    private let service: any ChatService
    private let nearby: NearbyMesh?
    private let cacheURL: URL?
    private let defaults: UserDefaults
    private let now: () -> Date

    init(service: any ChatService, nearby: NearbyMesh?, cacheURL: URL? = URL.applicationSupportDirectory.appending(path: "chat-cache.json"),
         defaults: UserDefaults = .standard, now: @escaping () -> Date = { Date() }) {
        self.service = service
        self.nearby = nearby
        self.cacheURL = cacheURL
        self.defaults = defaults
        self.now = now
        lastRead = (defaults.dictionary(forKey: "chat.lastRead") as? [String: Double] ?? [:])
            .reduce(into: [:]) { result, item in if let id = UUID(uuidString: item.key) { result[id] = Date(timeIntervalSince1970: item.value) } }
        loadCache()
        nearby?.onChat = { [weak self] message in self?.receiveNearby(message) }
        nearby?.onReaction = { [weak self] trip, id, reaction, on in self?.applyReaction(trip, id, reaction, on: on) }
    }

    func messages(for tripID: TripID) -> [ChatMessage] {
        (byTrip[tripID] ?? [:]).values.filter { $0.deletedAt == nil }.sorted { ($0.sentAt, $0.id.uuidString) < ($1.sentAt, $1.id.uuidString) }
    }

    func isMine(_ message: ChatMessage) -> Bool { message.senderId != nil && message.senderId == userID }

    // MARK: Unread

    private(set) var lastRead: [TripID: Date] = [:]

    func unreadCount(for tripID: TripID) -> Int {
        let since = lastRead[tripID] ?? .distantPast
        return (byTrip[tripID] ?? [:]).values.filter { !isMine($0) && $0.deletedAt == nil && (arrivedAt[$0.id] ?? $0.sentAt) > since }.count
    }

    func markRead(_ tripID: TripID) {
        lastRead[tripID] = now()
        defaults.set(lastRead.reduce(into: [String: Double]()) { $0[$1.key.uuidString] = $1.value.timeIntervalSince1970 }, forKey: "chat.lastRead")
    }

    // MARK: Sending

    /// Sends what the person typed. Text longer than the server allows goes out as several messages rather than
    /// being cut off. Returns the last message sent.
    @discardableResult
    func send(_ text: String, tripID: TripID, announce: Bool = false, replyTo: UUID? = nil) async -> ChatMessage? {
        var last: ChatMessage?
        let start = now()
        for (index, part) in Self.parts(of: text).enumerated() {
            // Pieces of one long message keep their order everywhere (messages sort by send time).
            last = await sendOne(part, at: start.addingTimeInterval(Double(index) * 0.001), tripID: tripID, announce: announce,
                                 replyTo: index == 0 ? replyTo : nil)
        }
        return last
    }

    /// Splits text into pieces the server accepts. The server counts Unicode scalars (Postgres `char_length`),
    /// not the characters a person sees, so a message of 2,000 emoji can be several times over the limit.
    /// Pieces break at the last space or newline when there is one.
    static func parts(of text: String, limit: Int = ChatMessage.maxLength) -> [String] {
        var rest = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        var parts: [String] = []
        while !rest.isEmpty {
            var end = rest.startIndex
            var scalars = 0
            var lastBreak: String.Index?
            while end < rest.endIndex {
                let size = rest[end].unicodeScalars.count
                if scalars + size > limit { break }
                scalars += size
                if rest[end].isWhitespace { lastBreak = end }
                end = rest.index(after: end)
            }
            if end < rest.endIndex, let lastBreak, lastBreak > rest.startIndex { end = lastBreak }
            if end == rest.startIndex { end = rest.index(after: end) } // a single character over the limit
            let piece = rest[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { parts.append(piece) }
            rest = rest[end...].drop { $0.isWhitespace }
        }
        return parts
    }

    /// The longest prefix the server accepts.
    static func clamp(_ text: String) -> String { parts(of: text).first ?? "" }

    private func sendOne(_ body: String, at sentAt: Date, tripID: TripID, announce: Bool, replyTo: UUID?) async -> ChatMessage? {
        guard !body.isEmpty else { return nil }
        let message = ChatMessage(id: UUID(), tripId: tripID, senderId: userID, senderName: displayName.isEmpty ? "Me" : displayName,
                                  body: body, sentAt: sentAt, createdAt: nil, isAnnouncement: announce ? true : nil, replyTo: replyTo)
        insert(message)
        unsent.insert(message.id)
        saveCache()
        nearby?.broadcast(message)
        await upload(message)
        return message
    }

    // MARK: Reactions

    /// Reactions waiting for the server: key "messageID|emoji" → on/off.
    private(set) var pendingReactions: [String: Bool] = [:]

    func message(_ id: UUID, in tripID: TripID) -> ChatMessage? { byTrip[tripID]?[id] }

    func toggleReaction(_ emoji: String, on message: ChatMessage) async {
        guard let userID else { return }
        let mine = (byTrip[message.tripId]?[message.id]?.reactions ?? []).contains { $0.userId == userID && $0.emoji == emoji }
        let reaction = ChatReaction(emoji: emoji, userId: userID, displayName: displayName.isEmpty ? "Me" : displayName)
        applyReaction(message.tripId, message.id, reaction, on: !mine)
        nearby?.broadcastReaction(tripID: message.tripId, messageID: message.id, reaction: reaction, on: !mine)
        pendingReactions["\(message.id.uuidString)|\(emoji)"] = !mine
        saveCache()
        await flushReactions()
    }

    private func applyReaction(_ tripID: TripID, _ id: UUID, _ reaction: ChatReaction, on: Bool) {
        guard var m = byTrip[tripID]?[id] else { return }
        var list = (m.reactions ?? []).filter { !($0.userId == reaction.userId && $0.emoji == reaction.emoji) }
        if on { list.append(reaction) }
        m.reactions = list
        byTrip[tripID]?[id] = m
    }

    private func flushReactions() async {
        for (key, on) in pendingReactions {
            let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2, let id = UUID(uuidString: parts[0]) else { pendingReactions[key] = nil; continue }
            if unsent.contains(id) { continue }   // the message itself hasn't reached the server yet
            do {
                try await service.setReaction(messageID: id, emoji: parts[1], on: on)
                if pendingReactions[key] == on { pendingReactions[key] = nil }
            } catch let error as AppError where error == .notFound || Self.isPermanent(error) {
                pendingReactions[key] = nil
            } catch {}
        }
        saveCache()
    }

    // MARK: Editing

    func edit(_ message: ChatMessage, to text: String) async {
        let body = Self.clamp(text)
        guard isMine(message), !body.isEmpty, body != message.body else { return }
        var changed = byTrip[message.tripId]?[message.id] ?? message
        changed.body = body
        changed.editedAt = now()
        await apply(changed)
    }

    func delete(_ message: ChatMessage) async {
        guard isMine(message) else { return }
        var changed = byTrip[message.tripId]?[message.id] ?? message
        changed.body = ""
        changed.deletedAt = now()
        await apply(changed)
    }

    private func apply(_ changed: ChatMessage) async {
        byTrip[changed.tripId, default: [:]][changed.id] = changed
        nearby?.broadcast(changed)
        if unsent.contains(changed.id) {
            // An edit goes out with the post. A delete cancels the send — and, since an earlier try may have
            // reached the server even though its reply was lost, also asks the server to delete it (a "not found"
            // just means it never arrived).
            if changed.deletedAt != nil {
                unsent.remove(changed.id)
                pendingChanges[changed.id] = changed
            }
        } else if failed.contains(changed.id) {
            // Refused by the server for good ("Not sent"): deleting it only tidies this phone.
            if changed.deletedAt != nil { failed.remove(changed.id) }
        } else {
            pendingChanges[changed.id] = changed
        }
        saveCache()
        await flushChanges()
    }

    private func flushChanges() async {
        for (id, change) in pendingChanges {
            do {
                let stored = change.deletedAt != nil ? try await service.deleteMessage(id: id) : try await service.editMessage(id: id, body: change.body)
                if pendingChanges[id]?.version == change.version { pendingChanges[id] = nil }
                insert(stored, fromServer: true)
            } catch let error as AppError where error == .notFound || Self.isPermanent(error) {
                // Gone, or I'm no longer allowed to change it (e.g. removed from the trip): stop retrying, and
                // let the server's copy replace the change it refused so this phone doesn't drift from everyone else.
                pendingChanges[id] = nil
                refused.insert(id)
            } catch {
                // Offline: retried on the next flush.
            }
        }
        saveCache()
    }

    /// Fetches server history and retries this trip's unsent messages.
    func refresh(tripID: TripID) async {
        await flush(tripID: tripID)
        do {
            let remote = try await service.listMessages(tripID: tripID)
            remote.forEach { insert($0, fromServer: true) }
            saveCache()
        } catch {
            Log.app.notice("Chat refresh failed: \(error.asAppError.title, privacy: .public)")
        }
    }

    /// Keeps a trip's chat live while the screen is open: realtime pushes plus a slow retry loop.
    func watch(tripID: TripID) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in
                for await _ in self.service.messageChanges(tripID: tripID) { await self.refresh(tripID: tripID) }
            }
            group.addTask { @MainActor in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(20))
                    await self.flush(tripID: tripID)
                }
            }
        }
    }

    func flush(tripID: TripID) async {
        await flushChanges()
        await flushReactions()
        for id in unsent {
            guard let message = byTrip[tripID]?[id] else { continue }
            await upload(message)
        }
    }

    private func upload(_ message: ChatMessage) async {
        do {
            let stored = try await service.postMessage(message)
            unsent.remove(message.id)
            // Edited/deleted while the post was in flight: send that change next.
            // (Compare content, not times: the server may have pulled a fast clock's send time back to its own.)
            if let local = byTrip[message.tripId]?[message.id], local.body != stored.body || (local.deletedAt == nil) != (stored.deletedAt == nil) {
                pendingChanges[message.id] = local
            }
            insert(stored, fromServer: true)
            saveCache()
        } catch let error as AppError where Self.isPermanent(error) {
            // The server won't ever take it (removed from the trip, not allowed to announce, …): stop retrying and
            // show it as not sent instead of a clock that never goes away.
            unsent.remove(message.id)
            failed.insert(message.id)
            saveCache()
        } catch {
            // Offline or server error: stays unsent and retries later. Nearby phones already have it.
        }
    }

    /// Errors a retry can't fix.
    static func isPermanent(_ error: AppError) -> Bool {
        switch error {
        case .notAuthorized, .validation, .conflict: true
        default: false
        }
    }

    // MARK: Receiving

    private func receiveNearby(_ message: ChatMessage) {
        if let existing = byTrip[message.tripId]?[message.id], existing.version >= message.version { return }
        // Only the sender may change a message; ignore edits that claim someone else's message.
        if let existing = byTrip[message.tripId]?[message.id], existing.senderId != message.senderId { return }
        var clean = message
        clean.body = Self.clamp(clean.body)
        clean.senderName = String(clean.senderName.prefix(60))
        insert(clean)
        saveCache()
    }

    /// Keeps whichever copy is newest, and never lets a server copy undo an edit that's still queued.
    /// Merges a message. A server copy wins on send time even when it's "older": the server caps send times at its
    /// own clock, and every phone must sort by the same times or the conversation reads differently on each.
    private func insert(_ message: ChatMessage, fromServer: Bool = false) {
        if arrivedAt[message.id] == nil { arrivedAt[message.id] = now() }
        if let pending = pendingChanges[message.id], pending.version > message.version { return }
        let existing = byTrip[message.tripId]?[message.id]
        if let existing, existing.version > message.version {
            let sameContent = existing.body == message.body && (existing.deletedAt == nil) == (message.deletedAt == nil)
            guard fromServer, sameContent || refused.contains(message.id) else { return }
        }
        if fromServer { refused.remove(message.id) }
        var merged = message
        if merged.reactions == nil { merged.reactions = existing?.reactions }   // edit/post responses carry no reactions
        // Keep my not-yet-synced reaction changes on top of the server's list.
        if let userID {
            for (key, on) in pendingReactions where key.hasPrefix(message.id.uuidString + "|") {
                let emoji = String(key.dropFirst(message.id.uuidString.count + 1))
                var list = (merged.reactions ?? []).filter { !($0.userId == userID && $0.emoji == emoji) }
                if on { list.append(ChatReaction(emoji: emoji, userId: userID, displayName: displayName)) }
                merged.reactions = list
            }
        }
        byTrip[message.tripId, default: [:]][message.id] = merged
    }

    // MARK: Cache

    private struct Cache: Codable {
        var messages: [ChatMessage]; var unsent: [UUID]; var changes: [ChatMessage]?; var reactions: [String: Bool]?
        var arrived: [UUID: Date]?; var failed: [UUID]?; var refused: [UUID]?
    }

    func wipe() {
        byTrip = [:]
        unsent = []
        failed = []
        refused = []
        arrivedAt = [:]
        pendingChanges = [:]
        pendingReactions = [:]
        if let cacheURL { try? FileManager.default.removeItem(at: cacheURL) }
    }

    private func loadCache() {
        guard let cacheURL, let data = try? Data(contentsOf: cacheURL), let cache = try? JSONDecoder().decode(Cache.self, from: data) else { return }
        // Restore arrival times first so a relaunch doesn't make old messages look new (older caches: use sentAt).
        arrivedAt = cache.arrived ?? Dictionary(cache.messages.map { ($0.id, $0.sentAt) }, uniquingKeysWith: { a, _ in a })
        failed = Set(cache.failed ?? [])
        refused = Set(cache.refused ?? [])
        cache.messages.forEach { insert($0) }
        unsent = Set(cache.unsent)
        pendingChanges = Dictionary((cache.changes ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        pendingReactions = cache.reactions ?? [:]
    }

    private func saveCache() {
        guard let cacheURL else { return }
        let cache = Cache(messages: byTrip.values.flatMap(\.values), unsent: Array(unsent), changes: Array(pendingChanges.values), reactions: pendingReactions,
                          arrived: arrivedAt, failed: Array(failed), refused: Array(refused))
        guard let data = try? JSONEncoder().encode(cache) else { return }
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: cacheURL, options: [.atomic, .completeFileProtection])
    }
}
