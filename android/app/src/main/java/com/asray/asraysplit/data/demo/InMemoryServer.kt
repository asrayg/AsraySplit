package com.asray.asraysplit.data.demo

import com.asray.asraysplit.core.domain.Ledger
import com.asray.asraysplit.core.domain.SuggestedTransfer
import com.asray.asraysplit.core.domain.sortKey
import com.asray.asraysplit.core.model.ActivityEvent
import com.asray.asraysplit.core.model.ChatMessage
import com.asray.asraysplit.core.model.ChatReaction
import com.asray.asraysplit.core.model.Expense
import com.asray.asraysplit.core.model.ExpenseID
import com.asray.asraysplit.core.model.ExpensePayload
import com.asray.asraysplit.core.model.InvitePreview
import com.asray.asraysplit.core.model.ItinerarySave
import com.asray.asraysplit.core.model.MemberLocation
import com.asray.asraysplit.core.model.MemberStatus
import com.asray.asraysplit.core.model.NotificationPreferences
import com.asray.asraysplit.core.model.Participant
import com.asray.asraysplit.core.model.ParticipantID
import com.asray.asraysplit.core.model.PhotoFolder
import com.asray.asraysplit.core.model.Profile
import com.asray.asraysplit.core.model.Receipt
import com.asray.asraysplit.core.model.ReminderResult
import com.asray.asraysplit.core.model.ServerBalance
import com.asray.asraysplit.core.model.Settlement
import com.asray.asraysplit.core.model.SettlementPayload
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.core.model.TripDraft
import com.asray.asraysplit.core.model.TripID
import com.asray.asraysplit.core.model.TripInvite
import com.asray.asraysplit.core.model.TripItinerary
import com.asray.asraysplit.core.model.TripMember
import com.asray.asraysplit.core.model.TripPhoto
import com.asray.asraysplit.core.model.TripRole
import com.asray.asraysplit.core.model.TripSummary
import com.asray.asraysplit.core.model.UserID
import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.core.support.JsonCoding
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.security.SecureRandom
import java.time.Instant
import java.time.ZoneId
import java.util.UUID

/**
 * Process-local stand-in for the Supabase RPC layer used by demo mode, previews and tests. It enforces the same
 * invariants as the SQL functions (membership, roles, revisions, idempotency, archived trips, payload validation) so
 * client logic is exercised against realistic failures. Port of iOS `InMemoryServer`.
 */
class InMemoryServer(private val clock: () -> Instant = { Instant.now() }) {
    private val mutex = Mutex()
    private val profiles = mutableMapOf<UserID, Profile>()
    private val trips = mutableMapOf<TripID, Trip>()
    private val expenses = mutableMapOf<ExpenseID, Expense>()
    private val expenseKeys = mutableMapOf<UUID, Pair<ExpenseID, String>>()
    private val settlements = mutableMapOf<UUID, Settlement>()
    private val settlementKeys = mutableMapOf<UUID, UUID>()
    private val invites = mutableMapOf<UUID, Invite>()
    private val activity = mutableListOf<ActivityEvent>()
    private val messages = mutableMapOf<UUID, ChatMessage>()
    private val photos = mutableMapOf<UUID, TripPhoto>()
    private val photoData = mutableMapOf<String, ByteArray>()
    private val folders = mutableMapOf<UUID, PhotoFolder>()
    private val locations = mutableMapOf<Pair<TripID, UserID>, MemberLocation>()
    private val itineraries = mutableMapOf<TripID, TripItinerary>()
    private val receipts = mutableMapOf<UUID, Receipt>()
    private val receiptData = mutableMapOf<String, ByteArray>()
    private val preferences = mutableMapOf<UserID, NotificationPreferences>()
    private val alarms = mutableMapOf<UUID, com.asray.asraysplit.core.model.TripAlarm>()
    private var nextActivityId = 1L
    private val random = SecureRandom()

    private val _changes = MutableSharedFlow<TripID>(extraBufferCapacity = 64)
    /** Emits the trip whose data changed, like a realtime channel. */
    val changes: SharedFlow<TripID> = _changes

    private data class Invite(val invite: TripInvite, val participantId: ParticipantID?, var uses: Int = 0, var revoked: Boolean = false, val createdBy: UserID)

    private val _mutations = MutableSharedFlow<Unit>(extraBufferCapacity = 1, onBufferOverflow = kotlinx.coroutines.channels.BufferOverflow.DROP_OLDEST)
    /** Emits after anything is written, so demo mode can persist the server between launches. */
    val mutations: SharedFlow<Unit> = _mutations

    private suspend fun <T> locked(trip: TripID? = null, block: () -> T): T {
        val result = mutex.withLock(action = block)
        trip?.let { _changes.tryEmit(it); _mutations.tryEmit(Unit) }
        return result
    }

    // region persistence (demo mode survives restarts, like iOS)
    @kotlinx.serialization.Serializable
    data class Snapshot(
        val profiles: List<Profile> = emptyList(),
        val trips: List<Trip> = emptyList(),
        val expenses: List<Expense> = emptyList(),
        val expenseKeys: Map<String, List<String>> = emptyMap(),
        val settlements: List<Settlement> = emptyList(),
        val settlementKeys: Map<String, String> = emptyMap(),
        val activity: List<ActivityEvent> = emptyList(),
        val messages: List<ChatMessage> = emptyList(),
        val photos: List<TripPhoto> = emptyList(),
        val photoData: Map<String, String> = emptyMap(),
        val folders: List<PhotoFolder> = emptyList(),
        val itineraries: List<TripItinerary> = emptyList(),
        val receipts: List<Receipt> = emptyList(),
        val receiptData: Map<String, String> = emptyMap(),
        val preferences: Map<String, NotificationPreferences> = emptyMap(),
        val alarms: List<com.asray.asraysplit.core.model.TripAlarm> = emptyList(),
        val nextActivityId: Long = 1,
    )

    suspend fun snapshot(): Snapshot = mutex.withLock {
        val b64 = java.util.Base64.getEncoder()
        Snapshot(profiles.values.toList(), trips.values.toList(), expenses.values.toList(),
            expenseKeys.mapKeys { it.key.toString() }.mapValues { listOf(it.value.first.toString(), it.value.second) },
            settlements.values.toList(), settlementKeys.entries.associate { it.key.toString() to it.value.toString() },
            activity.toList(), messages.values.toList(), photos.values.toList(), photoData.mapValues { b64.encodeToString(it.value) },
            folders.values.toList(), itineraries.values.toList(), receipts.values.toList(), receiptData.mapValues { b64.encodeToString(it.value) },
            preferences.mapKeys { it.key.toString() }, alarms.values.toList(), nextActivityId)
    }

    suspend fun restore(s: Snapshot) = mutex.withLock {
        val b64 = java.util.Base64.getDecoder()
        profiles.clear(); s.profiles.forEach { profiles[it.id] = it }
        trips.clear(); s.trips.forEach { trips[it.id] = it }
        expenses.clear(); s.expenses.forEach { expenses[it.id] = it }
        expenseKeys.clear(); s.expenseKeys.forEach { (k, v) -> expenseKeys[UUID.fromString(k)] = UUID.fromString(v[0]) to v[1] }
        settlements.clear(); s.settlements.forEach { settlements[it.id] = it }
        settlementKeys.clear(); s.settlementKeys.forEach { (k, v) -> settlementKeys[UUID.fromString(k)] = UUID.fromString(v) }
        activity.clear(); activity += s.activity
        messages.clear(); s.messages.forEach { messages[it.id] = it }
        photos.clear(); s.photos.forEach { photos[it.id] = it }
        photoData.clear(); s.photoData.forEach { (k, v) -> photoData[k] = b64.decode(v) }
        folders.clear(); s.folders.forEach { folders[it.id] = it }
        itineraries.clear(); s.itineraries.forEach { itineraries[it.tripId] = it }
        receipts.clear(); s.receipts.forEach { receipts[it.id] = it }
        receiptData.clear(); s.receiptData.forEach { (k, v) -> receiptData[k] = b64.decode(v) }
        preferences.clear(); s.preferences.forEach { (k, v) -> preferences[UUID.fromString(k)] = v }
        alarms.clear(); s.alarms.forEach { alarms[it.id] = it }
        nextActivityId = s.nextActivityId
    }
    // endregion

    // region helpers
    private fun log(trip: TripID, kind: String, actor: UserID?, entity: UUID?, data: Map<String, Any?> = emptyMap()) {
        activity += ActivityEvent(nextActivityId++, trip, actor, kind, entity, buildJsonObject {
            data.forEach { (k, v) ->
                when (v) { is String -> put(k, v); is Long -> put(k, v); is Int -> put(k, v); is Boolean -> put(k, v); else -> {} }
            }
        }, clock())
    }

    private fun tripFor(id: TripID, user: UserID, minimum: TripRole = TripRole.MEMBER): Trip {
        val trip = trips[id] ?: throw AppError.NotFound
        val member = trip.members.firstOrNull { it.userId == user && it.status == MemberStatus.ACTIVE } ?: throw AppError.NotAuthorized("not_trip_member")
        if (member.role.rank < minimum.rank) throw AppError.NotAuthorized(if (minimum == TripRole.OWNER) "owner_required" else "admin_required")
        return trip.copy(myRole = member.role)
    }

    private fun writable(id: TripID, user: UserID, minimum: TripRole = TripRole.MEMBER): Trip {
        val trip = tripFor(id, user, minimum)
        if (trip.isArchived) throw AppError.Conflict("trip_archived", null)
        return trip
    }

    private fun view(trip: Trip, user: UserID) = trip.copy(myRole = trip.members.firstOrNull { it.userId == user && it.status == MemberStatus.ACTIVE }?.role)

    private fun save(trip: Trip, bump: Boolean = true): Trip {
        val updated = if (bump) trip.copy(revision = trip.revision + 1, updatedAt = clock()) else trip
        trips[trip.id] = updated.copy(myRole = null)
        return updated
    }

    private fun name(user: UserID) = profiles[user]?.displayName?.takeIf { it.isNotBlank() } ?: "Traveler"
    // endregion

    // region profiles
    suspend fun ensureProfile(user: UserID, name: String) = locked {
        if (profiles[user] == null) profiles[user] = Profile(user, name, null, CurrencyCode.USD, null)
    }

    suspend fun profile(user: UserID) = locked { profiles[user] ?: Profile(user, "", null, CurrencyCode.USD, null).also { profiles[user] = it } }

    suspend fun updateProfile(user: UserID, displayName: String, emoji: String?, currency: CurrencyCode): Profile = locked(null) {
        _mutations.tryEmit(Unit)
        val name = displayName.trim()
        if (name.isEmpty() || name.length > 60) throw AppError.Validation("invalid_display_name", "Use 1–60 characters.")
        val updated = (profiles[user] ?: Profile(user, name)).copy(displayName = name, avatarEmoji = emoji, defaultCurrency = currency, onboardedAt = profiles[user]?.onboardedAt ?: clock())
        profiles[user] = updated
        // Keep linked participants' names in sync like the server trigger.
        trips.values.toList().forEach { trip ->
            if (trip.participants.any { it.userId == user }) trips[trip.id] = trip.copy(participants = trip.participants.map { if (it.userId == user) it.copy(displayName = name) else it })
        }
        updated
    }

    suspend fun preferences(user: UserID) = locked { preferences[user] ?: NotificationPreferences() }
    suspend fun savePreferences(user: UserID, prefs: NotificationPreferences) = locked { preferences[user] = prefs; _mutations.tryEmit(Unit); Unit }
    // endregion

    // region trips
    suspend fun trips(user: UserID): List<Trip> = locked {
        trips.values.filter { t -> t.members.any { it.userId == user && it.status == MemberStatus.ACTIVE } }
            .map { view(it, user) }.sortedByDescending { it.updatedAt }
    }

    suspend fun trip(id: TripID, user: UserID) = locked { tripFor(id, user) }

    suspend fun createTrip(draft: TripDraft, user: UserID): Trip = locked(draft.id) {
        trips[draft.id]?.let { existing -> return@locked view(existing, user) } // idempotent retry
        if (!draft.isValid) throw AppError.Validation("invalid_trip", "Give the trip a name.")
        val now = clock()
        val me = Participant(UUID.randomUUID(), draft.id, name(user), user)
        val guests = draft.guestNames.map { it.trim() }.filter { it.isNotEmpty() }.map { Participant(UUID.randomUUID(), draft.id, it) }
        val trip = Trip(
            id = draft.id, ownerId = user, name = draft.trimmedName, emoji = draft.emoji, colorHex = draft.colorHex,
            startDate = draft.startDate, endDate = draft.endDate, timezone = draft.timezone, baseCurrency = draft.baseCurrency,
            budgetMinor = draft.budgetMinor, revision = 1, createdAt = now, updatedAt = now,
            participants = listOf(me) + guests, members = listOf(TripMember(draft.id, user, me.id, TripRole.OWNER, MemberStatus.ACTIVE, now)),
        )
        trips[trip.id] = trip
        log(trip.id, "trip_created", user, trip.id, mapOf("name" to trip.name))
        view(trip, user)
    }

    suspend fun updateTrip(draft: TripDraft, expectedRevision: Int, user: UserID): Trip = locked(draft.id) {
        val trip = writable(draft.id, user, TripRole.ADMIN)
        if (trip.revision != expectedRevision) throw AppError.Conflict("revision_conflict", trip.revision)
        if (draft.baseCurrency != trip.baseCurrency && (expenses.values.any { it.tripId == trip.id && !it.isDeleted } || settlements.values.any { it.tripId == trip.id && !it.isDeleted }))
            throw AppError.Conflict("base_currency_locked", null)
        val updated = save(trip.copy(name = draft.trimmedName, emoji = draft.emoji, colorHex = draft.colorHex, startDate = draft.startDate, endDate = draft.endDate,
            timezone = draft.timezone, baseCurrency = draft.baseCurrency, budgetMinor = draft.budgetMinor))
        log(trip.id, "trip_updated", user, trip.id)
        updated.copy(myRole = trip.myRole)
    }

    suspend fun setArchived(id: TripID, archived: Boolean, user: UserID): Trip = locked(id) {
        val trip = tripFor(id, user, TripRole.ADMIN)
        val updated = save(trip.copy(archivedAt = if (archived) clock() else null))
        log(id, if (archived) "trip_archived" else "trip_unarchived", user, id)
        updated.copy(myRole = trip.myRole)
    }

    suspend fun deleteTrip(id: TripID, user: UserID) = locked(id) {
        tripFor(id, user, TripRole.OWNER)
        trips.remove(id)
        expenses.values.removeAll { it.tripId == id }
        settlements.values.removeAll { it.tripId == id }
        messages.values.removeAll { it.tripId == id }
        Unit
    }

    suspend fun setTripIcon(id: TripID, jpeg: ByteArray?, user: UserID): Trip = locked(id) {
        val trip = writable(id, user)
        val path = jpeg?.let { "${id.sortKey}/${UUID.randomUUID().sortKey}.jpg".also { p -> photoData[p] = it } }
        val updated = save(trip.copy(iconPath = path))
        log(id, "trip_updated", user, id, mapOf("icon" to (path != null)))
        updated.copy(myRole = trip.myRole)
    }

    suspend fun iconData(path: String): ByteArray = locked { photoData[path] ?: throw AppError.NotFound }

    suspend fun addParticipant(id: TripID, participantId: ParticipantID, name: String, user: UserID): Trip = locked(id) {
        val trip = writable(id, user)
        if (trip.participants.any { it.id == participantId }) return@locked trip
        val clean = name.trim()
        if (clean.isEmpty() || clean.length > 60) throw AppError.Validation("invalid_display_name", "Use 1–60 characters.")
        val updated = save(trip.copy(participants = trip.participants + Participant(participantId, id, clean)))
        log(id, "participant_added", user, participantId, mapOf("name" to clean))
        updated.copy(myRole = trip.myRole)
    }

    suspend fun renameParticipant(participantId: ParticipantID, name: String, user: UserID): Trip = locked {
        val owner = trips.values.firstOrNull { t -> t.participants.any { it.id == participantId } } ?: throw AppError.NotFound
        val trip = writable(owner.id, user)
        val clean = name.trim()
        if (clean.isEmpty() || clean.length > 60) throw AppError.Validation("invalid_display_name", "Use 1–60 characters.")
        val updated = save(trip.copy(participants = trip.participants.map { if (it.id == participantId) it.copy(displayName = clean) else it }))
        log(trip.id, "participant_renamed", user, participantId)
        updated.copy(myRole = trip.myRole)
    }.also { _changes.tryEmit(it.id) }
    // endregion

    // region invites
    private fun newCode(): String {
        val letters = "ABCDEFGHJKLMNPQRSTUVWXYZ"
        return (1..8).map { letters[random.nextInt(letters.length)] }.joinToString("")
    }

    suspend fun createInvite(id: TripID, role: TripRole, hours: Int, maxUses: Int, participantId: ParticipantID?, user: UserID): TripInvite = locked {
        val trip = writable(id, user, if (role == TripRole.MEMBER) TripRole.MEMBER else TripRole.ADMIN)
        if (role == TripRole.OWNER) throw AppError.Validation("invalid_role", null)
        if (participantId != null && trip.participant(participantId)?.isGuest != true) throw AppError.Invite(AppError.InviteFailure.PARTICIPANT_UNAVAILABLE)
        val bytes = ByteArray(24).also(random::nextBytes)
        val token = java.util.Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
        val invite = TripInvite(UUID.randomUUID(), id, token, newCode(), role, clock().plusSeconds(hours * 3600L), maxUses)
        invites[invite.id] = Invite(invite, participantId, createdBy = user)
        invite
    }

    suspend fun revokeInvite(inviteId: UUID, user: UserID) = locked {
        val invite = invites[inviteId] ?: throw AppError.NotFound
        writable(invite.invite.tripId, user)
        invite.revoked = true
    }

    private fun findInvite(secret: String): Invite {
        val normalized = secret.trim().replace("-", "").replace(" ", "")
        val invite = invites.values.firstOrNull { it.invite.token == secret.trim() || it.invite.code.equals(normalized, ignoreCase = true) }
            ?: throw AppError.Invite(AppError.InviteFailure.INVALID)
        if (invite.revoked) throw AppError.Invite(AppError.InviteFailure.REVOKED)
        if (invite.invite.expiresAt < clock()) throw AppError.Invite(AppError.InviteFailure.EXPIRED)
        return invite
    }

    suspend fun previewInvite(secret: String, user: UserID): InvitePreview = locked {
        val invite = findInvite(secret)
        val trip = trips[invite.invite.tripId] ?: throw AppError.Invite(AppError.InviteFailure.INVALID)
        InvitePreview(
            tripId = trip.id, name = trip.name, emoji = trip.emoji, startDate = trip.startDate, endDate = trip.endDate,
            baseCurrency = trip.baseCurrency, role = invite.invite.role, expiresAt = invite.invite.expiresAt,
            invitedBy = name(invite.createdBy), memberCount = trip.activeMembers.size,
            alreadyMember = trip.activeMembers.any { it.userId == user }, exhausted = invite.uses >= invite.invite.maxUses,
            reservedParticipantId = invite.participantId,
            claimableParticipants = if (invite.participantId == null) trip.activeParticipants.filter { it.isGuest }.map { InvitePreview.Claimable(it.id, it.displayName) } else emptyList(),
        )
    }

    suspend fun acceptInvite(secret: String, claim: ParticipantID?, user: UserID): Trip = locked {
        val invite = findInvite(secret)
        val trip = trips[invite.invite.tripId] ?: throw AppError.Invite(AppError.InviteFailure.INVALID)
        trip.members.firstOrNull { it.userId == user && it.status == MemberStatus.ACTIVE }?.let { return@locked view(trip, user) }
        if (invite.uses >= invite.invite.maxUses) throw AppError.Invite(AppError.InviteFailure.EXHAUSTED)
        val target = invite.participantId ?: claim
        val now = clock()
        val participant: Participant = if (target != null) {
            val p = trip.participant(target)?.takeIf { it.isGuest && it.archivedAt == null } ?: throw AppError.Invite(AppError.InviteFailure.PARTICIPANT_UNAVAILABLE)
            p.copy(userId = user, displayName = profiles[user]?.displayName?.takeIf { it.isNotBlank() } ?: p.displayName)
        } else {
            trip.participants.firstOrNull { it.userId == user } ?: Participant(UUID.randomUUID(), trip.id, name(user), user)
        }
        invite.uses += 1
        val participants = if (trip.participants.any { it.id == participant.id }) trip.participants.map { if (it.id == participant.id) participant else it } else trip.participants + participant
        val members = trip.members.filterNot { it.userId == user } + TripMember(trip.id, user, participant.id, invite.invite.role, MemberStatus.ACTIVE, now)
        save(trip.copy(participants = participants, members = members))
        log(trip.id, "member_joined", user, participant.id)
        view(trips.getValue(trip.id), user)
    }.also { _changes.tryEmit(it.id) }

    suspend fun setMemberRole(id: TripID, target: UserID, role: TripRole, user: UserID): Trip = locked(id) {
        val trip = writable(id, user, TripRole.ADMIN)
        if (role == TripRole.OWNER) throw AppError.Validation("invalid_role", null)
        val member = trip.members.firstOrNull { it.userId == target && it.status == MemberStatus.ACTIVE } ?: throw AppError.NotFound
        if (member.role == TripRole.OWNER) throw AppError.NotAuthorized("owner_required")
        val updated = save(trip.copy(members = trip.members.map { if (it.userId == target) it.copy(role = role) else it }))
        log(id, "member_role_changed", user, null)
        updated.copy(myRole = trip.myRole)
    }

    suspend fun removeMember(id: TripID, target: UserID, user: UserID): Trip = locked(id) {
        val trip = writable(id, user, TripRole.ADMIN)
        val member = trip.members.firstOrNull { it.userId == target && it.status == MemberStatus.ACTIVE } ?: throw AppError.NotFound
        if (member.role.rank >= trip.myRole!!.rank) throw AppError.NotAuthorized("owner_required")
        val updated = save(trip.copy(
            members = trip.members.map { if (it.userId == target) it.copy(status = MemberStatus.REMOVED) else it },
            participants = trip.participants.map { if (it.userId == target) it.copy(userId = null) else it },
        ))
        log(id, "member_removed", user, null)
        updated.copy(myRole = trip.myRole)
    }

    suspend fun transferOwnership(id: TripID, to: UserID, user: UserID): Trip = locked(id) {
        val trip = writable(id, user, TripRole.OWNER)
        if (trip.members.none { it.userId == to && it.status == MemberStatus.ACTIVE }) throw AppError.NotFound
        val updated = save(trip.copy(ownerId = to, members = trip.members.map {
            when (it.userId) { to -> it.copy(role = TripRole.OWNER); user -> it.copy(role = TripRole.ADMIN); else -> it }
        }))
        log(id, "ownership_transferred", user, null)
        view(updated, user)
    }

    suspend fun leaveTrip(id: TripID, acknowledgeUnsettled: Boolean, user: UserID) = locked(id) {
        val trip = tripFor(id, user)
        if (trip.myRole == TripRole.OWNER && trip.activeMembers.size > 1) throw AppError.Conflict("owner_must_transfer", null)
        val me = trip.participantForUser(user)
        val net = me?.let { p -> balancesLocked(trip).firstOrNull { it.participantId == p.id }?.netMinor } ?: 0
        if (net != 0L && !acknowledgeUnsettled) throw AppError.Conflict("unsettled_balance", null)
        save(trip.copy(members = trip.members.map { if (it.userId == user) it.copy(status = MemberStatus.LEFT) else it }))
        log(id, "member_left", user, me?.id)
    }
    // endregion

    // region ledger
    private fun canonicalPayload(payload: String) = JsonCoding.json.parseToJsonElement(payload).toString()

    suspend fun createExpense(tripId: TripID, payload: String, user: UserID): Expense = locked(tripId) {
        val trip = writable(tripId, user)
        val p = JsonCoding.json.decodeFromString<ExpensePayload>(payload)
        expenseKeys[p.idempotencyKey]?.let { (id, fingerprint) ->
            if (fingerprint != canonicalPayload(payload)) throw AppError.Conflict("idempotency_key_reused", null)
            return@locked expenses.getValue(id)
        }
        if (expenses.containsKey(p.id)) throw AppError.Conflict("idempotency_key_reused", null)
        p.validate(trip.baseCurrency, trip.participants.map { it.id }.toSet())
        val expense = p.optimisticExpense(tripId, trip.baseCurrency, 1, user, clock())
        expenses[expense.id] = expense
        expenseKeys[p.idempotencyKey] = expense.id to canonicalPayload(payload)
        log(tripId, "expense_created", user, expense.id, mapOf("description" to expense.title, "amount_minor" to expense.originalMinor, "currency" to expense.originalCurrency.rawValue))
        expense
    }

    suspend fun updateExpense(id: ExpenseID, expectedRevision: Int, payload: String, user: UserID): Expense = locked {
        val current = expenses[id] ?: throw AppError.NotFound
        val trip = writable(current.tripId, user)
        if (current.isDeleted) throw AppError.NotFound
        if (current.revision != expectedRevision) throw AppError.Conflict("revision_conflict", current.revision)
        val p = JsonCoding.json.decodeFromString<ExpensePayload>(payload)
        p.validate(trip.baseCurrency, trip.participants.map { it.id }.toSet())
        val updated = p.copy(id = id, idempotencyKey = current.idempotencyKey).optimisticExpense(current.tripId, trip.baseCurrency, current.revision + 1, current.createdBy, clock())
            .copy(createdAt = current.createdAt, updatedBy = user)
        expenses[id] = updated
        log(current.tripId, "expense_updated", user, id, mapOf("description" to updated.title, "amount_minor" to updated.originalMinor, "currency" to updated.originalCurrency.rawValue))
        updated
    }.also { _changes.tryEmit(it.tripId) }

    suspend fun setExpenseDeleted(id: ExpenseID, expectedRevision: Int, deleted: Boolean, user: UserID): Expense = locked {
        val current = expenses[id] ?: throw AppError.NotFound
        writable(current.tripId, user)
        if (current.revision != expectedRevision) throw AppError.Conflict("revision_conflict", current.revision)
        if (current.isDeleted == deleted) return@locked current
        val updated = current.copy(deletedAt = if (deleted) clock() else null, revision = current.revision + 1, updatedAt = clock(), updatedBy = user)
        expenses[id] = updated
        log(current.tripId, if (deleted) "expense_deleted" else "expense_restored", user, id, mapOf("description" to current.title, "amount_minor" to current.originalMinor, "currency" to current.originalCurrency.rawValue))
        updated
    }.also { _changes.tryEmit(it.tripId) }

    suspend fun listExpenses(tripId: TripID, updatedAfter: Instant?, afterId: ExpenseID?, limit: Int, user: UserID): List<Expense> = locked {
        tripFor(tripId, user)
        expenses.values.filter { it.tripId == tripId }
            .sortedWith(compareBy<Expense>({ it.updatedAt ?: Instant.EPOCH }, { it.id.sortKey }))
            .filter { e ->
                val u = e.updatedAt ?: Instant.EPOCH
                updatedAfter == null || u > updatedAfter || (u == updatedAfter && afterId != null && e.id.sortKey > afterId.sortKey)
            }
            .take(limit)
    }

    suspend fun listSettlements(tripId: TripID, user: UserID): List<Settlement> = locked {
        tripFor(tripId, user)
        settlements.values.filter { it.tripId == tripId }.sortedByDescending { it.settledAt }
    }

    suspend fun recordSettlement(tripId: TripID, payload: String, user: UserID): Settlement = locked(tripId) {
        val trip = writable(tripId, user)
        val p = JsonCoding.json.decodeFromString<SettlementPayload>(payload)
        settlementKeys[p.idempotencyKey]?.let { return@locked settlements.getValue(it) }
        if (p.fromParticipantId == p.toParticipantId || trip.participant(p.fromParticipantId) == null || trip.participant(p.toParticipantId) == null)
            throw AppError.Validation("invalid_parties", null)
        if (p.amountMinor <= 0) throw AppError.Validation("invalid_amount", null)
        if (p.currency != trip.baseCurrency && (p.exchangeRate?.signum() ?: 0) <= 0) throw AppError.Validation("exchange_rate_required", null)
        val settlement = p.optimisticSettlement(tripId, trip.baseCurrency, user)
        settlements[settlement.id] = settlement
        settlementKeys[p.idempotencyKey] = settlement.id
        log(tripId, "settlement_recorded", user, settlement.id, mapOf(
            "from_participant_id" to p.fromParticipantId.toString(), "to_participant_id" to p.toParticipantId.toString(),
            "amount_minor" to p.amountMinor, "currency" to p.currency.rawValue))
        settlement
    }

    suspend fun deleteSettlement(id: UUID, expectedRevision: Int, user: UserID): Settlement = locked {
        val current = settlements[id] ?: throw AppError.NotFound
        writable(current.tripId, user)
        if (current.revision != expectedRevision) throw AppError.Conflict("revision_conflict", current.revision)
        if (current.isDeleted) return@locked current
        val updated = current.copy(deletedAt = clock(), revision = current.revision + 1)
        settlements[id] = updated
        log(current.tripId, "settlement_deleted", user, id)
        updated
    }.also { _changes.tryEmit(it.tripId) }

    private fun balancesLocked(trip: Trip): List<ServerBalance> {
        val facts = expenses.values.filter { it.tripId == trip.id && !it.isDeleted }.map { it.ledgerFact }
        val pays = settlements.values.filter { it.tripId == trip.id && !it.isDeleted }.map { it.ledgerFact }
        return Ledger.balances(trip.participants.map { it.id }, facts, pays).map {
            ServerBalance(it.participantId, it.paidMinor, it.owedMinor, it.settlementsSentMinor, it.settlementsReceivedMinor, it.netMinor)
        }
    }

    suspend fun balances(tripId: TripID, user: UserID): List<ServerBalance> = locked { balancesLocked(tripFor(tripId, user)) }

    suspend fun suggestions(tripId: TripID, user: UserID): List<SuggestedTransfer> = locked {
        Ledger.simplify(balancesLocked(tripFor(tripId, user)).map { it.participantBalance })
    }

    suspend fun summary(tripId: TripID, user: UserID): TripSummary = locked {
        val trip = tripFor(tripId, user)
        val live = expenses.values.filter { it.tripId == tripId && !it.isDeleted }
        val zone = runCatching { ZoneId.of(trip.timezone) }.getOrDefault(ZoneId.of("UTC"))
        TripSummary(
            tripId = tripId, baseCurrency = trip.baseCurrency, budgetMinor = trip.budgetMinor,
            totalSpentMinor = live.sumOf { it.baseMinor }, expenseCount = live.size,
            byCategory = live.groupBy { it.category }.map { (c, l) -> TripSummary.CategoryTotal(c, l.sumOf { it.baseMinor }, l.size) }.sortedByDescending { it.totalMinor },
            byDay = live.groupBy { it.spentAt.atZone(zone).toLocalDate() }.map { (d, l) -> TripSummary.DayTotal(d, l.sumOf { it.baseMinor }) }.sortedBy { it.day },
            byParticipant = trip.participants.map { p ->
                TripSummary.ParticipantTotal(p.id, live.sumOf { it.baseShare(p.id) }, live.sumOf { e -> e.payments.filter { it.participantId == p.id }.sumOf { it.baseAmountMinor ?: 0 } })
            },
        )
    }

    suspend fun activity(tripId: TripID, beforeId: Long?, limit: Int, user: UserID): List<ActivityEvent> = locked {
        tripFor(tripId, user)
        activity.filter { it.tripId == tripId && (beforeId == null || it.id < beforeId) }.sortedByDescending { it.id }.take(limit)
    }

    suspend fun remind(tripId: TripID, debtor: ParticipantID, user: UserID): ReminderResult = locked {
        val trip = tripFor(tripId, user)
        val net = balancesLocked(trip).firstOrNull { it.participantId == debtor }?.netMinor ?: 0
        if (net >= 0) throw AppError.Conflict("nothing_owed", null)
        ReminderResult(queued = false, reason = "demo")
    }
    // endregion

    // region receipts
    suspend fun registerReceipt(tripId: TripID, id: UUID, ext: String, mime: String, data: ByteArray, user: UserID): Receipt = locked(tripId) {
        writable(tripId, user)
        receipts[id]?.let { return@locked it }
        val path = "${tripId.sortKey}/${id.sortKey}.$ext"
        receiptData[path] = data
        Receipt(id, tripId, null, null, user, path, mime, data.size, "none", null, null, clock()).also { receipts[id] = it }
    }
    suspend fun listReceipts(tripId: TripID, user: UserID) = locked { tripFor(tripId, user); receipts.values.filter { it.tripId == tripId }.sortedByDescending { it.createdAt } }
    suspend fun attachReceipt(receiptId: UUID, expenseId: ExpenseID, user: UserID): Expense = locked {
        val receipt = receipts[receiptId] ?: throw AppError.NotFound
        val expense = expenses[expenseId] ?: throw AppError.NotFound
        writable(expense.tripId, user)
        receipts[receiptId] = receipt.copy(expenseId = expenseId)
        expense.copy(receiptIds = (expense.receiptIds + receiptId).distinct()).also { expenses[expenseId] = it }
    }
    suspend fun receiptBytes(receipt: Receipt) = locked { receiptData[receipt.objectPath] ?: throw AppError.NotFound }
    suspend fun deleteReceipt(id: UUID, user: UserID) = locked {
        val receipt = receipts[id] ?: return@locked
        writable(receipt.tripId, user)
        receipts.remove(id); receiptData.remove(receipt.objectPath)
        receipt.expenseId?.let { eid -> expenses[eid]?.let { expenses[eid] = it.copy(receiptIds = it.receiptIds - id) } }
    }
    // endregion

    // region chat
    suspend fun listMessages(tripId: TripID, user: UserID): List<ChatMessage> = locked {
        tripFor(tripId, user)
        messages.values.filter { it.tripId == tripId }.sortedWith(compareBy({ it.sentAt }, { it.id.sortKey }))
    }

    suspend fun postMessage(message: ChatMessage, announce: Boolean, user: UserID): ChatMessage = locked(message.tripId) {
        val trip = writable(message.tripId, user)
        messages[message.id]?.let { return@locked it }
        val body = message.body.trim()
        if (body.isEmpty() || body.length > ChatMessage.MAX_LENGTH) throw AppError.Validation("invalid_message", "Messages can be up to 2,000 characters.")
        if (announce && !trip.canManage(TripRole.OWNER)) throw AppError.NotAuthorized("owner_required")
        val saved = message.copy(senderId = user, senderName = trip.participantForUser(user)?.displayName ?: name(user), body = body,
            createdAt = clock(), isAnnouncement = announce, reactions = emptyList())
        messages[saved.id] = saved
        saved
    }

    suspend fun editMessage(id: UUID, body: String, user: UserID): ChatMessage = locked {
        val m = messages[id] ?: throw AppError.NotFound
        if (m.senderId != user) throw AppError.NotAuthorized("not_sender")
        m.copy(body = body.trim(), editedAt = clock()).also { messages[id] = it }
    }.also { _changes.tryEmit(it.tripId) }

    suspend fun deleteMessage(id: UUID, user: UserID): ChatMessage = locked {
        val m = messages[id] ?: throw AppError.NotFound
        if (m.senderId != user) throw AppError.NotAuthorized("not_sender")
        m.copy(body = "", deletedAt = clock()).also { messages[id] = it }
    }.also { _changes.tryEmit(it.tripId) }

    suspend fun setReaction(messageId: UUID, emoji: String, on: Boolean, user: UserID) = locked {
        val m = messages[messageId] ?: throw AppError.NotFound
        val trip = tripFor(m.tripId, user)
        val others = (m.reactions ?: emptyList()).filterNot { it.userId == user }
        val reactions = if (on) others + ChatReaction(emoji, user, trip.participantForUser(user)?.displayName ?: name(user)) else others
        messages[messageId] = m.copy(reactions = reactions)
        m.tripId
    }.also { _changes.tryEmit(it) }
    // endregion

    // region photos
    suspend fun listPhotos(tripId: TripID, user: UserID) = locked { tripFor(tripId, user); photos.values.filter { it.tripId == tripId }.sortedByDescending { it.sortDate } }
    suspend fun uploadPhoto(photo: TripPhoto, data: ByteArray, full: Boolean, user: UserID): TripPhoto = locked(photo.tripId) {
        val trip = writable(photo.tripId, user)
        photoData[if (full) photo.fullObjectPath else photo.objectPath] = data
        if (full) return@locked photo
        photos[photo.id] ?: photo.copy(uploaderId = user, uploaderName = trip.participantForUser(user)?.displayName ?: name(user), createdAt = clock(), byteSize = data.size)
            .also { photos[it.id] = it }
    }
    suspend fun photoBytes(path: String) = locked { photoData[path] ?: throw AppError.NotFound }
    suspend fun listFolders(tripId: TripID, user: UserID) = locked { tripFor(tripId, user); folders.values.filter { it.tripId == tripId }.sortedBy { it.name.lowercase() } }
    suspend fun saveFolder(tripId: TripID, id: UUID, name: String, user: UserID): PhotoFolder = locked(tripId) {
        writable(tripId, user)
        val clean = name.trim()
        if (clean.isEmpty() || clean.length > PhotoFolder.MAX_NAME) throw AppError.Validation("invalid_folder", null)
        if (folders.values.any { it.tripId == tripId && it.id != id && it.name.equals(clean, true) }) throw AppError.Validation("folder_exists", null)
        (folders[id]?.copy(name = clean) ?: PhotoFolder(id, tripId, clean, clock())).also { folders[id] = it }
    }
    suspend fun deleteFolder(id: UUID, user: UserID) = locked {
        val folder = folders[id] ?: return@locked
        writable(folder.tripId, user)
        folders.remove(id)
        photos.values.filter { it.folderId == id }.forEach { photos[it.id] = it.copy(folderId = null) }
    }
    suspend fun movePhotos(tripId: TripID, ids: List<UUID>, folderId: UUID?, user: UserID): List<TripPhoto> = locked(tripId) {
        writable(tripId, user)
        ids.mapNotNull { photos[it] }.map { it.copy(folderId = folderId).also { p -> photos[p.id] = p } }
    }
    // endregion

    // region location + itinerary
    suspend fun updateLocation(tripId: TripID, lat: Double, lng: Double, accuracy: Double?, at: Instant, user: UserID) = locked(tripId) {
        val trip = tripFor(tripId, user)
        locations[tripId to user] = MemberLocation(tripId, user, trip.participantForUser(user)?.displayName ?: name(user), lat, lng, accuracy, at)
    }
    suspend fun stopLocation(tripId: TripID, user: UserID) = locked(tripId) { locations.remove(tripId to user); Unit }
    suspend fun listLocations(tripId: TripID, user: UserID) = locked { tripFor(tripId, user); locations.values.filter { it.tripId == tripId } }

    suspend fun itinerary(tripId: TripID, user: UserID) = locked { tripFor(tripId, user); itineraries[tripId] ?: TripItinerary.empty(tripId) }
    suspend fun saveItinerary(save: ItinerarySave, expectedRevision: Int, user: UserID): TripItinerary = locked(save.tripId) {
        writable(save.tripId, user)
        val current = itineraries[save.tripId] ?: TripItinerary.empty(save.tripId)
        if (current.revision != expectedRevision) throw AppError.Conflict("revision_conflict", current.revision)
        if (save.days.any { d -> d.items.any { it.title.isBlank() } }) throw AppError.Validation("invalid_itinerary", null)
        TripItinerary(save.tripId, save.days, save.source?.kind ?: current.sourceKind, save.source?.ref ?: current.sourceRef,
            save.source?.text ?: current.sourceText, current.revision + 1, clock()).also { itineraries[save.tripId] = it }
    }
    // endregion

    // region alarms (mirrors list/save/delete_trip_alarm and set_trip_alarm_ack)
    private fun canSee(a: com.asray.asraysplit.core.model.TripAlarm, user: UserID, trip: Trip): Boolean =
        a.createdBy == user || (a.kind == com.asray.asraysplit.core.model.TripAlarm.Kind.GROUP &&
            (a.targetAll || user in a.targetUserIds || trip.canManage(TripRole.ADMIN)))

    suspend fun alarms(tripId: TripID, user: UserID) = locked {
        val trip = tripFor(tripId, user)
        alarms.values.filter { it.tripId == tripId && canSee(it, user, trip) }.sortedWith(compareBy({ it.alarmDate ?: "9999" }, { it.alarmTime }))
    }

    suspend fun saveAlarm(draft: com.asray.asraysplit.core.model.AlarmDraft, expectedRevision: Int, user: UserID) = locked(draft.tripId) {
        val trip = writable(draft.tripId, user)
        draft.problem?.let { throw AppError.Validation("invalid_alarm", it) }
        val group = draft.kind == com.asray.asraysplit.core.model.TripAlarm.Kind.GROUP
        if (group && !trip.canManage(TripRole.ADMIN)) throw AppError.NotAuthorized("admin_required")
        val existing = alarms[draft.id]
        if (expectedRevision == 0 && existing != null) return@locked existing
        if (expectedRevision != 0) {
            existing ?: throw AppError.NotFound
            if (existing.revision != expectedRevision) throw AppError.Conflict("revision_conflict", existing.revision)
        }
        com.asray.asraysplit.core.model.TripAlarm(draft.id, draft.tripId, existing?.createdBy ?: user, draft.kind, draft.label.trim(), draft.note.trim().ifEmpty { null },
            draft.alarmDate, draft.alarmTime, draft.repeatDays.sorted(), draft.timezone, draft.sound, group && draft.targetAll,
            if (!group) listOf(existing?.createdBy ?: user) else if (draft.targetAll) emptyList() else draft.targetUserIds,
            draft.enabled, (existing?.revision ?: 0) + 1, existing?.createdAt ?: clock(), clock(), existing?.acks ?: emptyList())
            .also { alarms[it.id] = it }
    }

    suspend fun deleteAlarm(id: UUID, user: UserID) {
        val tripId = mutex.withLock { alarms[id]?.tripId } ?: return
        locked(tripId) {
            val alarm = alarms[id] ?: return@locked
            val trip = tripFor(tripId, user)
            if (alarm.kind == com.asray.asraysplit.core.model.TripAlarm.Kind.PERSONAL) { if (alarm.createdBy != user) throw AppError.NotFound }
            else if (!trip.canManage(TripRole.ADMIN)) throw AppError.NotAuthorized("admin_required")
            alarms.remove(id)
        }
    }

    suspend fun setAlarmAck(id: UUID, muted: Boolean?, acknowledged: Boolean?, occurrence: Instant?, user: UserID): com.asray.asraysplit.core.model.TripAlarm {
        val tripId = mutex.withLock { alarms[id]?.tripId } ?: throw AppError.NotFound
        return locked(tripId) {
            val alarm = alarms[id] ?: throw AppError.NotFound
            tripFor(tripId, user)
            if (!com.asray.asraysplit.core.model.AlarmRules.targets(alarm, user)) throw AppError.NotAuthorized("not_alarm_target")
            val old = alarm.ack(user) ?: com.asray.asraysplit.core.model.TripAlarmAck(user)
            val ack = old.copy(muted = muted ?: old.muted,
                acknowledgedAt = when (acknowledged) { null -> old.acknowledgedAt; true -> clock(); false -> null },
                acknowledgedOccurrence = when (acknowledged) { null -> old.acknowledgedOccurrence; true -> occurrence; false -> null })
            alarm.copy(acks = alarm.acks.filter { it.userId != user } + ack).also { alarms[id] = it }
        }
    }

    suspend fun setTripAppIcon(id: TripID, icon: String?, user: UserID): Trip = locked(id) {
        val trip = writable(id, user, TripRole.ADMIN)
        if (icon != null && !icon.matches(Regex("^[A-Za-z0-9]{1,40}$"))) throw AppError.Validation("invalid_app_icon", null)
        save(trip.copy(appIcon = icon)).copy(myRole = trip.myRole)
    }
    // endregion

    fun notify(tripId: TripID) { _changes.tryEmit(tripId) }

    @Suppress("unused")
    private fun json(value: Any) = JsonPrimitive(value.toString())
}
