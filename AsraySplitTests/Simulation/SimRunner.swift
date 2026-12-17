import Foundation
@testable import AsraySplit

/// Runs one scenario end to end and reports every invariant it broke.
@MainActor
final class SimRunner {
    let config: SimConfig
    let clock = SimClock()
    let server: InMemoryServer
    private(set) var phones: [SimPhone] = []
    private(set) var tripID = UUID()
    private var members: Set<Int> = []
    private var findings: [String] = []
    private var rng: SimRNG
    private var counter = 0
    private(set) var stepsRun = 0

    // What people did, to tell lost work from work they chose to throw away.
    private(set) var created: [ExpenseID: Int] = [:]
    private var cancelled: Set<UUID> = []
    private var discarded: Set<UUID> = []
    private var deletesIssued: Set<ExpenseID> = []
    private var settlementsRecorded: Set<UUID> = []
    private var chatSent: [UUID: Int] = [:]
    private var readAtStep: [Int: Int] = [:]
    private var sentAtStep: [UUID: Int] = [:]
    private var planItemsSaved: Set<UUID> = []
    private var invitesUsed: [String] = []
    /// Phones that lost access to the trip while holding unsynced changes: they must be told.
    private var owedLostNotice: Set<Int> = []
    /// What each phone showed as lost at the last check (kept after teardown for tests).
    private(set) var lostReports: [Int: [LostTripChanges]] = [:]
    /// Unsynced changes each phone held for the trip the last time it still showed the trip.
    private var queuedWhileVisible: [Int: Int] = [:]

    /// If the trip just disappeared from a phone that still held unsynced changes, that phone owes a notice.
    private func observe(_ index: Int) async {
        let phone = phones[index]
        if phone.store.trip(tripID) != nil {
            queuedWhileVisible[index] = ((try? await phone.store.local.operations()) ?? []).filter { $0.tripID == tripID }.count
        } else {
            if (queuedWhileVisible[index] ?? 0) > 0 { owedLostNotice.insert(index) }
            queuedWhileVisible[index] = 0
        }
    }

    init(config: SimConfig, seed: UInt64) {
        self.config = config
        rng = SimRNG(seed: seed ^ 0xA5A5)
        let clock = clock
        server = InMemoryServer(clock: { clock.now })
    }

    // MARK: Run

    func run(quiesceEvery: Int = 0) async -> [String] {
        do { try await setUp() } catch { return ["setup: \(error)"] }
        for (index, step) in config.steps.enumerated() {
            await perform(step)
            if case .leave(let p) = step, phones[p].store.trip(tripID) == nil { queuedWhileVisible[p] = 0 } // chose to leave
            for index in phones.indices { await observe(index) }
            await syncMembership()
            stepsRun += 1
            if quiesceEvery > 0, (index + 1) % quiesceEvery == 0 { await quiesceAndCheck(label: "mid@\(index + 1)") }
        }
        await quiesceAndCheck(label: "end")
        for phone in phones { await phone.tearDown() }
        return findings
    }

    private func setUp() async throws {
        for index in 0..<config.phones {
            phones.append(await SimPhone(name: ["Ana", "Ben", "Cleo"][index], server: server, clock: clock, skew: config.skews[index]))
        }
        var draft = TripDraft()
        draft.name = "Sim trip"
        draft.baseCurrency = config.baseCurrency
        draft.timezone = "Europe/Lisbon"
        draft.startDate = clock.now
        draft.endDate = clock.now.addingTimeInterval(7 * 86_400)
        draft.guestNames = Array(["Sam", "Maya"].prefix(config.placeholders))
        let trip = try await phones[0].store.createTrip(draft)
        tripID = trip.id
        members = [0]
        for index in 1..<phones.count { try await join(index, claim: index == 1 && config.placeholders > 0) }
        for phone in phones { await phone.store.syncNow() }
    }

    private func join(_ index: Int, claim: Bool) async throws {
        let owner = phones[0]
        let invite = try await owner.link.createInvite(tripID: tripID, role: .member, expiresInHours: 48, maxUses: 10, participantID: nil)
        invitesUsed.append(invite.code)
        let preview = try await phones[index].link.previewInvite(secret: invite.code)
        let target = claim ? preview.claimableParticipants.first?.id : nil
        _ = try await phones[index].store.acceptInvite(secret: invite.code, claim: target)
        members.insert(index)
    }

    // MARK: Steps

    private func note(_ text: String) { findings.append(text) }

    private func trip(_ phone: SimPhone) -> Trip? { phone.store.trip(tripID) }

    private func liveExpenses(_ phone: SimPhone) async -> [CachedExpense] { await phone.store.allExpenses(tripID: tripID) }

    /// Who is on the trip is whatever the server says: a Leave whose reply was lost still happened.
    /// Expenses a person saved but never delivered before losing access can't arrive any more.
    private func syncMembership() async {
        guard let trip = await server.trips[tripID] else { return }
        let active = Set(trip.members.filter { $0.status == .active }.map(\.userId))
        let now = Set(phones.indices.filter { active.contains(phones[$0].userID) })
        let serverIDs = Set(await server.expenses.keys)
        for gone in members.subtracting(now) {
            for (id, phone) in created where phone == gone && !serverIDs.contains(id) { cancelled.insert(id) }
        }
        members = now
    }

    /// A phone that was removed but hasn't heard yet can still save locally; those can never arrive.
    private func markCreated(_ id: ExpenseID, by phone: Int) {
        created[id] = phone
        if !members.contains(phone) { cancelled.insert(id) }
    }

    private func nextTitle() -> String { counter += 1; return "E\(counter)" }

    /// Errors a person can hit doing this step, which the app reports in the UI (not invariant violations).
    private func expected(_ error: Error) -> Bool {
        let e = error.asAppError
        switch e {
        case .offline, .server, .notAuthorized, .notFound, .invite, .rateLimited: return true
        case .conflict(let code, _): return ["trip_archived", "owner_must_transfer", "unsettled_balance", "revision_conflict", "id_conflict"].contains(code)
        case .validation: return true
        default: return false
        }
    }

    private func attempt(_ label: String, _ body: () async throws -> Void) async {
        do { try await body() } catch {
            if !expected(error) { note("unexpected error in \(label): \(error.asAppError)") }
        }
    }

    func perform(_ step: SimStep) async {
        switch step {
        case .addExpense(let p, let seed):
            await addExpense(p, seed: seed, times: 1)
        case .doubleTapSave(let p, let seed):
            await addExpense(p, seed: seed, times: 2)
        case .wrongPayerThenFix(let p, let seed):
            let phone = phones[p]
            guard let trip = trip(phone), let me = phone.store.me(in: trip), let wrong = trip.participants.first(where: { $0.id != me.id }) else { return }
            guard let payload = SimGenerator.payload(seed: seed, trip: trip, title: nextTitle(), now: phone.now, payer: wrong.id) else { return }
            await attempt("wrong payer") {
                try await phone.store.saveExpense(payload, in: trip)
                markCreated(payload.id, by: p)
                guard let saved = await phone.store.expense(payload.id)?.expense else { return }
                var fixed = payload
                fixed.payments = [.init(participantId: me.id, amountMinor: payload.amountMinor)]
                try await phone.store.saveExpense(fixed, in: trip, editing: saved)
            }
        case .editExpense(let p, let pick, let seed):
            let phone = phones[p]
            guard let trip = trip(phone) else { return }
            let list = await liveExpenses(phone)
            guard !list.isEmpty else { return }
            let target = list[pick % list.count].expense
            guard let payload = SimGenerator.payload(seed: seed, trip: trip, id: target.id, idempotencyKey: target.idempotencyKey,
                                                     title: target.title + "′", now: phone.now) else { return }
            await attempt("edit") { try await phone.store.saveExpense(payload, in: trip, editing: target) }
        case .deleteExpense(let p, let pick):
            await delete(p, pick: pick, thenRestore: false)
        case .deleteThenRestore(let p, let pick):
            await delete(p, pick: pick, thenRestore: true)
        case .restoreExpense(let p, let pick):
            let phone = phones[p]
            let gone = await phone.store.expenses(tripID: tripID, query: ExpenseQuery(includeDeleted: true, limit: 100_000)).filter { $0.expense.deletedAt != nil }
            guard !gone.isEmpty else { return }
            await attempt("restore") { try await phone.store.restoreExpense(gone[pick % gone.count].expense) }
        case .settle(let p, let pick, let kind):
            await settle(p, pick: pick, kind: kind)
        case .undoSettlement(let p, let pick):
            let phone = phones[p]
            let live = await phone.store.settlements(tripID: tripID).filter { $0.settlement.deletedAt == nil }
            guard !live.isEmpty else { return }
            await attempt("undo settlement") { try await phone.store.deleteSettlement(live[pick % live.count].settlement) }
        case .offline(let p): phones[p].setOnline(false)
        case .online(let p): phones[p].setOnline(true)
        case .fault(let p, let fault): phones[p].link.queue(fault)
        case .sync(let p):
            let phone = phones[p]
            await phone.store.syncNow()
            await phone.chat.refresh(tripID: tripID)
        case .restart(let p):
            await restart(p)
        case .renameSelf(let p, let seed):
            let phone = phones[p]
            guard let trip = trip(phone), let me = phone.store.me(in: trip) else { return }
            await attempt("rename") { try await phone.store.renameParticipant(me, name: "\(phone.name) \(seed % 100)") }
        case .addPlaceholder(let seed):
            let owner = phones[0]
            guard let trip = trip(owner) else { return }
            await attempt("add placeholder") { try await owner.store.addParticipant(to: trip, name: "Guest \(seed % 1000)") }
        case .archive(let archived):
            let owner = phones[0]
            guard let trip = trip(owner) else { return }
            await attempt("archive") { try await owner.store.setArchived(trip, archived: archived) }
        case .removeMember(let p):
            let owner = phones[0]
            guard p != 0, members.contains(p), let trip = trip(owner),
                  let member = trip.members.first(where: { $0.userId == phones[p].userID && $0.status == .active }) else { return }
            await attempt("remove member") {
                try await owner.store.removeMember(member, from: trip)
            }
        case .leave(let p):
            let phone = phones[p]
            guard p != 0, members.contains(p), let trip = trip(phone) else { return }
            await attempt("leave") {
                try await phone.store.leaveTrip(trip, acknowledgeUnsettled: true)
            }
        case .rejoin(let p, let claim):
            guard p != 0, !members.contains(p) else { return }
            await attempt("rejoin") { try await join(p, claim: claim) }
        case .reuseInvite(let p):
            let phone = phones[p]
            guard members.contains(p), let code = invitesUsed.last else { return }
            await attempt("reuse invite") {
                _ = try await phone.store.acceptInvite(secret: code, claim: nil)
                let mine = await server.trips[tripID]?.participants.filter { $0.userId == phone.userID }.count ?? 0
                if mine != 1 { note("joining twice left \(mine) participants for \(phone.name)") }
            }
        case .revokedInvite(let p):
            let owner = phones[0], phone = phones[p]
            guard !members.contains(p) else { return }
            await attempt("revoked invite") {
                let invite = try await owner.link.createInvite(tripID: tripID, role: .member, expiresInHours: 1, maxUses: 1, participantID: nil)
                try await owner.link.revokeInvite(invite.id)
                do {
                    _ = try await phone.store.acceptInvite(secret: invite.code, claim: nil)
                    note("a revoked invite let \(phone.name) join")
                } catch {}
            }
        case .promote(let p):
            let owner = phones[0]
            guard members.contains(p), let trip = trip(owner), let member = trip.members.first(where: { $0.userId == phones[p].userID && $0.status == .active }) else { return }
            await attempt("promote") { try await owner.store.setRole(.admin, for: member, in: trip) }
        case .advanceClock(let minutes):
            clock.advance(Double(minutes) * 60)
        case .chatSend(let p, let kind):
            await chatSend(p, kind: kind)
        case .chatBurst(let p, let count):
            for _ in 0..<count { await chatSend(p, kind: 0) }
        case .chatEdit(let p, let pick):
            let phone = phones[p]
            let mine = phone.chat.messages(for: tripID).filter { phone.chat.isMine($0) }
            guard !mine.isEmpty else { return }
            let message = mine[pick % mine.count]
            await phone.chat.edit(message, to: message.body + " (fixed typo)")
        case .chatDelete(let p, let pick):
            let phone = phones[p]
            let mine = phone.chat.messages(for: tripID).filter { phone.chat.isMine($0) }
            guard !mine.isEmpty else { return }
            await phone.chat.delete(mine[pick % mine.count])
        case .chatReact(let p, let pick, let emoji):
            let phone = phones[p]
            let all = phone.chat.messages(for: tripID)
            guard !all.isEmpty else { return }
            await phone.chat.toggleReaction(["❤️", "😂", "👍", "🔥"][emoji], on: all[pick % all.count])
        case .chatRead(let p):
            phones[p].chat.markRead(tripID)
            readAtStep[p] = stepsRun
        case .announce(let p):
            // The megaphone only shows for the trip owner (ChatView.canAnnounce); the server enforces the same.
            guard members.contains(p), trip(phones[p])?.ownerId == phones[p].userID else { return }
            if let message = await phones[p].chat.send("Meet in the lobby at 8", tripID: tripID, announce: true) {
                chatSent[message.id] = p
                sentAtStep[message.id] = stepsRun
            }
        case .photoAdd(let p, let count, let shared):
            let phone = phones[p]
            guard phone.store.trip(tripID) != nil else { return }
            let data = (0..<count).map { _ in shared ? SimGenerator.jpeg(seed: 42) : SimGenerator.jpeg(seed: rng.next()) }
            _ = await phone.photos.add(data, tripID: tripID)
        case .photoSync(let p):
            await phones[p].photos.sync(tripIDs: [tripID], allowCellular: true)
        case .planEdit(let p, let seed):
            await planEdit(p, seed: seed)
        }
    }

    private func addExpense(_ p: Int, seed: UInt64, times: Int) async {
        let phone = phones[p]
        guard let trip = trip(phone), let payload = SimGenerator.payload(seed: seed, trip: trip, title: nextTitle(), now: phone.now) else { return }
        for _ in 0..<times {
            await attempt("add expense") {
                try await phone.store.saveExpense(payload, in: trip)
                markCreated(payload.id, by: p)
            }
        }
    }

    private func delete(_ p: Int, pick: Int, thenRestore: Bool) async {
        let phone = phones[p]
        let list = await liveExpenses(phone)
        guard !list.isEmpty else { return }
        let target = list[pick % list.count].expense
        await attempt("delete") {
            try await phone.store.deleteExpense(target)
            deletesIssued.insert(target.id)
            guard let tombstone = await phone.store.expense(target.id)?.expense else {
                cancelled.insert(target.id) // never reached the server; deleting it just drops it
                return
            }
            if thenRestore { try await phone.store.restoreExpense(tombstone) }
        }
    }

    private func settle(_ p: Int, pick: Int, kind: Int) async {
        let phone = phones[p]
        guard let trip = trip(phone) else { return }
        let snapshot = await phone.store.balances(for: trip)
        var from: ParticipantID, to: ParticipantID, amount: Int64
        if kind == 3 || snapshot.suggestions.isEmpty {
            guard trip.participants.count >= 2 else { return }
            let a = trip.participants[pick % trip.participants.count], b = trip.participants[(pick + 1) % trip.participants.count]
            (from, to, amount) = (a.id, b.id, Int64(500 + pick))
        } else {
            let t = snapshot.suggestions[pick % snapshot.suggestions.count]
            from = t.from
            to = t.to
            amount = kind == 0 ? t.amountMinor : kind == 1 ? max(1, t.amountMinor / 2) : t.amountMinor + t.amountMinor / 2
        }
        let payload = SettlementPayload(fromParticipantId: from, toParticipantId: to, amountMinor: amount, currency: trip.baseCurrency,
                                        exchangeRate: nil, rateProvider: nil, rateDate: nil, method: .cash, reference: nil, note: nil, settledAt: phone.now)
        await attempt("settle") {
            try await phone.store.recordSettlement(payload, in: trip)
            settlementsRecorded.insert(payload.id)
        }
    }


    private func chatSend(_ p: Int, kind: Int) async {
        let phone = phones[p]
        guard phone.store.trip(tripID) != nil else { return }
        let text: String
        switch kind {
        case 1: text = "🎉🎉"
        case 2: text = String(repeating: "Long story about the ferry. ", count: 120)
        case 6: text = String(repeating: "👍🏽🇵🇹", count: 900) // 1,800 characters, 5,400 Unicode scalars
        case 3: text = "   \n "
        case 4: text = "📍 Taberna da Rua"
        default: text = "Dinner at 8? #\(counter)"
        }
        counter += 1
        let replyTo = kind == 5 ? phone.chat.messages(for: tripID).last?.id : nil
        let before = Set(phone.chat.messages(for: tripID).map(\.id))
        let sent = await phone.chat.send(text, tripID: tripID, replyTo: replyTo)
        if kind == 3, sent != nil { note("a blank chat message was sent") }
        let new = phone.chat.messages(for: tripID).filter { !before.contains($0.id) }
        if kind != 3, sent == nil { note("a chat message was silently not sent") }
        // Pieces come back in send order unless the server clamped a fast clock to its own time.
        let kept = new.map(\.body).joined(separator: " ").filter { !$0.isWhitespace }
        if kind != 3, phone.skew <= 0 ? kept != text.filter({ !$0.isWhitespace }) : kept.count != text.filter({ !$0.isWhitespace }).count {
            note("a long chat message lost text or order when sent")
        }
        for message in new {
            if message.body.unicodeScalars.count > ChatMessage.maxLength { note("a chat message longer than the server limit was queued") }
            chatSent[message.id] = p
            sentAtStep[message.id] = stepsRun
        }
    }

    private func planEdit(_ p: Int, seed: UInt64) async {
        let phone = phones[p]
        guard let trip = trip(phone), phone.store.trip(tripID) != nil else { return }
        let item = ItineraryItem(time: "\(9 + Int(seed % 10)):00", title: "Plan \(seed % 1000)", place: nil, notes: nil)
        // A person opens the plan, adds a stop and taps Save; if someone saved meanwhile the app reloads and they save again.
        for _ in 0..<2 {
            do {
                let current = try await phone.link.fetchItinerary(tripID: trip.id)
                var days = current.days
                if days.isEmpty { days = [ItineraryDay(date: PostgresDate.day(trip.startDate ?? clock.now), title: nil, items: [])] }
                days[0].items.append(item)
                _ = try await phone.link.saveItinerary(ItinerarySave(tripID: trip.id, days: days, source: nil), expectedRevision: current.revision)
                planItemsSaved.insert(item.id)
                return
            } catch let error as AppError where error.isRevisionConflict {
                continue
            } catch {
                if !expected(error) { note("unexpected error saving the plan: \(error.asAppError)") }
                return
            }
        }
    }

    private func restart(_ p: Int) async {
        let phone = phones[p]
        let before = await snapshot(phone)
        await phone.restart()
        let after = await snapshot(phone)
        if before != after { note("restart changed \(phone.name)'s local data: \(before.diff(after))") }
    }

    private struct LocalSnapshot: Equatable {
        var expenses: [String]
        var operations: [String]
        var messages: [String]
        var unsent: [String]
        func diff(_ other: LocalSnapshot) -> String {
            "expenses \(expenses.count)→\(other.expenses.count), ops \(operations.count)→\(other.operations.count), messages \(messages.count)→\(other.messages.count), unsent \(unsent.count)→\(other.unsent.count)"
        }
    }

    private func snapshot(_ phone: SimPhone) async -> LocalSnapshot {
        let expenses = await phone.store.expenses(tripID: tripID, query: ExpenseQuery(includeDeleted: true, limit: 100_000))
            .map { "\($0.expense.id)|\($0.expense.revision)|\($0.syncState)|\($0.expense.deletedAt == nil)" }.sorted()
        let operations = ((try? await phone.store.local.operations()) ?? []).map { "\($0.id)|\($0.kind)|\($0.state)" }.sorted()
        let messages = phone.chat.messages(for: tripID).map { "\($0.id)|\($0.body)" }.sorted()
        return LocalSnapshot(expenses: expenses, operations: operations, messages: messages, unsent: phone.chat.unsent.map(\.uuidString).sorted())
    }

    // MARK: Quiescence

    /// Everyone back online; problems resolved the way a person would (keep mine / keep theirs / discard); repeat until quiet.
    func quiesceAndCheck(label: String) async {
        for phone in phones { phone.setOnline(true); phone.link.clearFaults() }
        for round in 0..<8 {
            var outstanding = 0
            for (index, phone) in phones.enumerated() {
                await observe(index)
                await phone.store.sync.drain(force: true)
                await phone.store.syncNow()
                await observe(index)
                await phone.chat.refresh(tripID: tripID)
                await phone.photos.sync(tripIDs: [tripID], allowCellular: true)
                for operation in phone.store.problemOperations {
                    // Codes that mean the app sent something the server's contract rejects — never the person's fault.
                    if let code = operation.errorCode, ["idempotency_key_reused", "malformed_payload", "invalid_split", "invalid_amount", "invalid_payload"].contains(code) {
                        note("\(label): \(operation.kind) rejected by the server with \(code)")
                    }
                    if operation.errorMessage == nil { note("\(label): a \(operation.kind) problem on \(phone.name) has no message for the user") }
                    if members.contains(index), phone.store.trip(operation.tripID) == nil {
                        note("\(label): a \(operation.kind) problem on \(phone.name) belongs to a trip the phone no longer shows")
                    }
                    if operation.state == .conflict, rng.chance(0.5), operation.serverRevision != nil {
                        await phone.store.keepMine(operation)
                    } else if operation.state == .failed, round == 0, rng.chance(0.3), members.contains(index) {
                        await phone.store.retry(operation)
                    } else {
                        discarded.insert(operation.entityID)
                        await phone.store.discard(operation)
                    }
                }
                outstanding += phone.store.operations.count
            }
            if outstanding == 0, round > 0 { break }
        }
        for (index, phone) in phones.enumerated() {
            await phone.store.syncNow()
            await observe(index)
            await phone.chat.refresh(tripID: tripID)
            await phone.photos.sync(tripIDs: [tripID], allowCellular: true)
        }
        await checkInvariants(label)
    }

    // MARK: Invariants

    private func checkInvariants(_ label: String) async {
        let serverExpenses = await server.expenses.values.filter { $0.tripId == tripID }
        let serverLive = Dictionary(uniqueKeysWithValues: serverExpenses.filter { $0.deletedAt == nil }.map { ($0.id, "\($0.revision)|\($0.baseMinor)") })
        let serverSettlements = Set(await server.settlements.values.filter { $0.tripId == tripID && $0.deletedAt == nil }.map(\.id))
        let owner = phones[0]
        let canonical = try? await server.balances(tripID, for: owner.userID).map(\.participantBalance)
        if let canonical, canonical.reduce(Int64(0), { $0 + $1.netMinor }) != 0 { note("\(label): server balances don't sum to zero") }
        let serverMessages = await server.chatMessages.values.filter { $0.tripId == tripID && $0.deletedAt == nil }
        let serverPhotos = Set(await server.tripPhotos.values.map(\.0).filter { $0.tripId == tripID }.map(\.id))

        // No duplicates: one server row per idempotency key.
        let keys = serverExpenses.map(\.idempotencyKey)
        if Set(keys).count != keys.count { note("\(label): duplicate expenses on the server") }

        // No lost work: everything someone saved is on the server unless they chose to throw it away.
        for (id, phone) in created where !discarded.contains(id) && !cancelled.contains(id) {
            if !serverExpenses.contains(where: { $0.id == id }) { note("\(label): an expense \(phones[phone].name) saved never reached the server") }
        }
        for expense in serverExpenses where expense.deletedAt != nil && !deletesIssued.contains(expense.id) {
            note("\(label): an expense was deleted that nobody deleted")
        }
        for id in serverSettlements where !settlementsRecorded.contains(id) { note("\(label): a settlement appeared that nobody recorded") }

        var suggestionSets: [[SuggestedTransfer]] = []
        var messageOrders: [[UUID]] = []
        for (index, phone) in phones.enumerated() {
            if !phone.store.operations.isEmpty { note("\(label): \(phone.name)'s outbox didn't drain (\(phone.store.operations.map { "\($0.kind)/\($0.state)/\($0.errorCode ?? "-")" }))") }
            lostReports[index] = phone.store.lostChanges
            guard members.contains(index) else {
                if phone.store.trip(tripID) != nil { note("\(label): \(phone.name) still sees the trip after leaving or being removed") }
                if owedLostNotice.contains(index), !phone.store.lostChanges.contains(where: { $0.tripId == tripID && !$0.items.isEmpty }) {
                    note("\(label): \(phone.name)'s offline changes were dropped without telling them")
                }
                if !phone.chat.unsent.filter({ chatSent[$0] == index }).isEmpty { note("\(label): \(phone.name) keeps retrying chat messages for a trip they left") }
                continue
            }
            guard let trip = phone.store.trip(tripID) else { note("\(label): \(phone.name) lost the trip while still a member"); continue }
            let local = await phone.store.allExpenses(tripID: tripID)
            let localLive = Dictionary(local.map { ($0.expense.id, "\($0.expense.revision)|\($0.expense.baseMinor)") }, uniquingKeysWith: { a, _ in a })
            if localLive != serverLive {
                let missing = Set(serverLive.keys).subtracting(localLive.keys).count
                let extra = Set(localLive.keys).subtracting(serverLive.keys).count
                let stale = serverLive.filter { localLive[$0.key] != nil && localLive[$0.key] != $0.value }.count
                note("\(label): \(phone.name)'s expenses differ from the server (missing \(missing), extra \(extra), stale \(stale))")
            }
            if local.contains(where: { $0.syncState != .synced }) { note("\(label): \(phone.name) has expenses stuck unsynced") }
            let settlements = Set(await phone.store.settlements(tripID: tripID).filter { $0.settlement.deletedAt == nil }.map(\.settlement.id))
            if settlements != serverSettlements { note("\(label): \(phone.name)'s settlements differ from the server") }
            let snapshot = await phone.store.balances(for: trip)
            if snapshot.isProjected { note("\(label): \(phone.name) still shows projected balances") }
            if snapshot.balances.reduce(Int64(0), { $0 + $1.netMinor }) != 0 { note("\(label): \(phone.name)'s balances don't sum to zero") }
            if let canonical, snapshot.balances.map(\.netMinor) != canonical.sorted(by: { $0.participantID.sortKey < $1.participantID.sortKey }).map(\.netMinor) {
                note("\(label): \(phone.name)'s balances differ from the server")
            }
            suggestionSets.append(snapshot.suggestions)

            // Chat: same messages, same order, nothing stuck, unread where it should be.
            let refused = phone.chat.failed
            let delivered = Set(await server.chatMessages.keys)
            for id in refused where chatSent[id] == index && delivered.contains(id) {
                note("\(label): \(phone.name) shows a delivered message as not sent")
            }
            let messages = phone.chat.messages(for: tripID).filter { !refused.contains($0.id) }
            if Set(messages.map(\.id)) != Set(serverMessages.map(\.id)) {
                note("\(label): \(phone.name)'s chat differs from the server (\(messages.count) vs \(serverMessages.count))")
            }
            for message in messages {
                if let remote = serverMessages.first(where: { $0.id == message.id }), remote.body != message.body {
                    note("\(label): \(phone.name) shows an old version of a chat message")
                }
            }
            messageOrders.append(messages.map(\.id))
            if !phone.chat.unsent.isEmpty { note("\(label): \(phone.name) has chat messages stuck unsent") }
            // Someone else's message that reached the server after this phone last opened the chat must count as unread.
            let lastRead = readAtStep[index] ?? -1
            let owed = serverMessages.contains { $0.senderId != phone.userID && (sentAtStep[$0.id] ?? -1) > lastRead }
            if owed, phone.chat.unreadCount(for: tripID) == 0 {
                note("\(label): \(phone.name) missed an unread message (clock skew \(Int(phone.skew))s)")
            }

            // Photos: everyone ends up with the whole album.
            let localPhotos = Set(phone.photos.photos.values.filter { $0.tripId == tripID }.map(\.id))
            if !serverPhotos.isSubset(of: localPhotos) { note("\(label): \(phone.name) is missing album photos") }
            if phone.photos.pendingCount(for: tripID) > 0 { note("\(label): \(phone.name) has photos stuck uploading") }
        }
        if Set(suggestionSets.map { $0.map { "\($0.from)>\($0.to):\($0.amountMinor)" } }).count > 1 { note("\(label): phones suggest different payments") }
        if Set(messageOrders).count > 1 { note("\(label): phones show chat messages in a different order") }

        // Plan: no saved stop disappears.
        if let plan = try? await server.itinerary(tripID, for: owner.userID) {
            let present = Set(plan.days.flatMap(\.items).map(\.id))
            if !planItemsSaved.isSubset(of: present) { note("\(label): a saved plan stop disappeared") }
        }
    }
}
