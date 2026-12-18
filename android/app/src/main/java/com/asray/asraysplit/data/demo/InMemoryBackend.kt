package com.asray.asraysplit.data.demo

import com.asray.asraysplit.core.domain.SuggestedTransfer
import com.asray.asraysplit.core.model.ChatMessage
import com.asray.asraysplit.core.model.ExchangeRateQuote
import com.asray.asraysplit.core.model.Expense
import com.asray.asraysplit.core.model.ExpenseID
import com.asray.asraysplit.core.model.ItinerarySave
import com.asray.asraysplit.core.model.NotificationPreferences
import com.asray.asraysplit.core.model.ParticipantID
import com.asray.asraysplit.core.model.PhotoFolder
import com.asray.asraysplit.core.model.PreparedReceipt
import com.asray.asraysplit.core.model.Profile
import com.asray.asraysplit.core.model.Receipt
import com.asray.asraysplit.core.model.ReceiptRegistration
import com.asray.asraysplit.core.model.TripDraft
import com.asray.asraysplit.core.model.TripID
import com.asray.asraysplit.core.model.TripPhoto
import com.asray.asraysplit.core.model.TripRole
import com.asray.asraysplit.core.model.UserID
import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.core.support.JsonCoding
import com.asray.asraysplit.data.AccountService
import com.asray.asraysplit.data.AuthService
import com.asray.asraysplit.data.AuthState
import com.asray.asraysplit.data.Backend
import com.asray.asraysplit.data.ChatService
import com.asray.asraysplit.data.EmailCodePurpose
import com.asray.asraysplit.data.ExchangeRateService
import com.asray.asraysplit.data.ExpensePage
import com.asray.asraysplit.data.ItineraryService
import com.asray.asraysplit.data.LedgerService
import com.asray.asraysplit.data.LocationService
import com.asray.asraysplit.data.PhotoService
import com.asray.asraysplit.data.RealtimeService
import com.asray.asraysplit.data.ReceiptService
import com.asray.asraysplit.data.SignUpOutcome
import com.asray.asraysplit.data.TripService
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.flow.map
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.math.BigDecimal
import java.time.Instant
import java.time.LocalDate
import java.util.UUID

/** Demo-mode backend: every service is served by one [InMemoryServer] acting as the signed-in demo user. */
class InMemoryBackend(
    val server: InMemoryServer = InMemoryServer(),
    private val user: UserID = DemoData.DEMO_USER_ID,
) : AuthService, TripService, LedgerService, ReceiptService, AccountService, ExchangeRateService, RealtimeService,
    ChatService, PhotoService, LocationService, ItineraryService, com.asray.asraysplit.data.AlarmService {

    private val state = MutableStateFlow<AuthState>(AuthState.SignedIn(user, null))

    fun asBackend() = Backend(Backend.Kind.DEMO, this, this, this, this, this, this, this, this, this, this, this, this)

    override suspend fun listAlarms(tripId: TripID) = server.alarms(tripId, user)
    override suspend fun saveAlarm(draft: com.asray.asraysplit.core.model.AlarmDraft, expectedRevision: Int) = server.saveAlarm(draft, expectedRevision, user)
    override suspend fun deleteAlarm(id: java.util.UUID) = server.deleteAlarm(id, user)
    override suspend fun setAlarmAck(id: java.util.UUID, muted: Boolean?, acknowledged: Boolean?, occurrence: java.time.Instant?) =
        server.setAlarmAck(id, muted, acknowledged, occurrence, user)
    override fun alarmChanges(tripId: TripID): kotlinx.coroutines.flow.Flow<Unit> =
        kotlinx.coroutines.flow.flow { server.changes.collect { if (it == tripId) emit(Unit) } }
    override suspend fun setTripAppIcon(tripId: TripID, icon: String?) = server.setTripAppIcon(tripId, icon, user)

    // Auth: demo is always signed in as the demo user.
    override suspend fun currentState(): AuthState = state.value
    override fun stateChanges(): Flow<AuthState> = state
    override suspend fun signInWithGoogle(idToken: String, nonce: String?) = Unit
    override suspend fun signUp(email: String, password: String) = SignUpOutcome.SIGNED_IN
    override suspend fun signIn(email: String, password: String) = Unit
    override suspend fun sendPasswordReset(email: String) = Unit
    override suspend fun updatePassword(newPassword: String) = Unit
    override suspend fun verifyEmailCode(code: String, email: String, purpose: EmailCodePurpose) = Unit
    override suspend fun resendConfirmation(email: String) = Unit
    override suspend fun handleAuthCallback(url: String) = false
    override suspend fun signOut() { state.value = AuthState.SignedOut }

    // Trips
    override suspend fun fetchTrips() = server.trips(user)
    override suspend fun fetchTrip(id: TripID) = server.trip(id, user)
    override suspend fun createTrip(draft: TripDraft) = server.createTrip(draft, user)
    override suspend fun updateTrip(draft: TripDraft, expectedRevision: Int) = server.updateTrip(draft, expectedRevision, user)
    override suspend fun setArchived(tripId: TripID, archived: Boolean) = server.setArchived(tripId, archived, user)
    override suspend fun deleteTrip(tripId: TripID) = server.deleteTrip(tripId, user)
    override suspend fun addParticipant(tripId: TripID, participantId: ParticipantID, name: String) = server.addParticipant(tripId, participantId, name, user)
    override suspend fun renameParticipant(participantId: ParticipantID, name: String) = server.renameParticipant(participantId, name, user)
    override suspend fun createInvite(tripId: TripID, role: TripRole, expiresInHours: Int, maxUses: Int, participantId: ParticipantID?) =
        server.createInvite(tripId, role, expiresInHours, maxUses, participantId, user)
    override suspend fun revokeInvite(inviteId: UUID) = server.revokeInvite(inviteId, user)
    override suspend fun previewInvite(secret: String) = server.previewInvite(secret, user)
    override suspend fun acceptInvite(secret: String, claimParticipantId: ParticipantID?) = server.acceptInvite(secret, claimParticipantId, user)
    override suspend fun setMemberRole(tripId: TripID, userId: UserID, role: TripRole) = server.setMemberRole(tripId, userId, role, user)
    override suspend fun removeMember(tripId: TripID, userId: UserID) = server.removeMember(tripId, userId, user)
    override suspend fun transferOwnership(tripId: TripID, to: UserID) = server.transferOwnership(tripId, to, user)
    override suspend fun leaveTrip(tripId: TripID, acknowledgeUnsettled: Boolean) = server.leaveTrip(tripId, acknowledgeUnsettled, user)
    override suspend fun setTripIcon(tripId: TripID, jpeg: ByteArray?) = server.setTripIcon(tripId, jpeg, user)
    override suspend fun downloadTripIcon(path: String) = server.iconData(path)

    // Ledger
    override suspend fun fetchExpenses(tripId: TripID, updatedAfter: Instant?, afterId: ExpenseID?, limit: Int): ExpensePage {
        val page = server.listExpenses(tripId, updatedAfter, afterId, limit + 1, user)
        return ExpensePage(page.take(limit), page.size > limit)
    }
    override suspend fun createExpense(tripId: TripID, payload: String) = server.createExpense(tripId, payload, user)
    override suspend fun updateExpense(id: ExpenseID, expectedRevision: Int, payload: String) = server.updateExpense(id, expectedRevision, payload, user)
    override suspend fun deleteExpense(id: ExpenseID, expectedRevision: Int) = server.setExpenseDeleted(id, expectedRevision, true, user)
    override suspend fun restoreExpense(id: ExpenseID, expectedRevision: Int) = server.setExpenseDeleted(id, expectedRevision, false, user)
    override suspend fun fetchSettlements(tripId: TripID) = server.listSettlements(tripId, user)
    override suspend fun recordSettlement(tripId: TripID, payload: String) = server.recordSettlement(tripId, payload, user)
    override suspend fun deleteSettlement(id: UUID, expectedRevision: Int) = server.deleteSettlement(id, expectedRevision, user)
    override suspend fun fetchBalances(tripId: TripID) = server.balances(tripId, user)
    override suspend fun fetchSuggestedSettlements(tripId: TripID): List<SuggestedTransfer> = server.suggestions(tripId, user)
    override suspend fun fetchSummary(tripId: TripID) = server.summary(tripId, user)
    override suspend fun fetchActivity(tripId: TripID, beforeId: Long?, limit: Int) = server.activity(tripId, beforeId, limit, user)
    override suspend fun requestPaymentReminder(tripId: TripID, debtor: ParticipantID) = server.remind(tripId, debtor, user)
    /** Offline stand-in for the `parse-payments` AI: a deterministic reader for simple lines. */
    override suspend fun parsePayments(tripId: TripID, text: String): com.asray.asraysplit.core.model.PaymentParseResult {
        if (text.isBlank() || text.length > com.asray.asraysplit.core.model.PaymentParseResult.MAX_TEXT_LENGTH) throw AppError.Validation("invalid_text", null)
        val trip = server.trip(tripId, user)
        return com.asray.asraysplit.features.money.PaymentTextParser.parse(text, trip, trip.participantForUser(user)?.id)
    }

    // Receipts
    override suspend fun uploadReceipt(receipt: PreparedReceipt, tripId: TripID) =
        ReceiptRegistration(server.registerReceipt(tripId, receipt.id, receipt.fileExtension, receipt.mimeType, receipt.data, user), emptyList())
    override suspend fun fetchReceipts(tripId: TripID) = server.listReceipts(tripId, user)
    override suspend fun attachReceipt(receiptId: UUID, expenseId: ExpenseID): Expense = server.attachReceipt(receiptId, expenseId, user)
    override suspend fun downloadReceipt(receipt: Receipt) = server.receiptBytes(receipt)
    override suspend fun deleteReceipt(receipt: Receipt) { server.deleteReceipt(receipt.id, user) }

    // Account
    override suspend fun fetchProfile(): Profile = server.profile(user)
    override suspend fun updateProfile(displayName: String, avatarEmoji: String?, defaultCurrency: CurrencyCode) = server.updateProfile(user, displayName, avatarEmoji, defaultCurrency)
    override suspend fun fetchNotificationPreferences() = server.preferences(user)
    override suspend fun saveNotificationPreferences(preferences: NotificationPreferences) = server.savePreferences(user, preferences)
    override suspend fun setTripMuted(tripId: TripID, muted: Boolean) = Unit
    override suspend fun registerDevice(token: String, environment: String, bundleId: String, appVersion: String?, platform: String) = Unit
    override suspend fun unregisterDevice(token: String) = Unit
    override suspend fun exportData(): String = JsonCoding.pretty.encodeToString(kotlinx.serialization.json.JsonObject.serializer(), buildJsonObject {
        put("profile", JsonCoding.json.encodeToJsonElement(Profile.serializer(), server.profile(user)))
        put("trips", JsonCoding.json.encodeToJsonElement(kotlinx.serialization.builtins.ListSerializer(com.asray.asraysplit.core.model.Trip.serializer()), server.trips(user)))
        put("note", "Demo data stays on this device.")
    })
    override suspend fun deleteAccount() { state.value = AuthState.SignedOut }

    // Rates: demo uses a fixed table so foreign-currency flows work offline. Not real market data.
    override suspend fun rate(from: CurrencyCode, to: CurrencyCode, on: LocalDate): ExchangeRateQuote {
        val perUsd = mapOf("USD" to "1", "EUR" to "0.92", "GBP" to "0.79", "JPY" to "149.5", "CAD" to "1.36", "AUD" to "1.52", "MXN" to "17.1", "INR" to "83.2", "CHF" to "0.88")
        val a = perUsd[from.rawValue]?.let(::BigDecimal) ?: throw AppError.Validation("unsupported_currency", null)
        val b = perUsd[to.rawValue]?.let(::BigDecimal) ?: throw AppError.Validation("unsupported_currency", null)
        return ExchangeRateQuote(from, to, b.divide(a, 10, java.math.RoundingMode.HALF_UP).stripTrailingZeros(), "demo", Instant.now())
    }

    override fun changes(tripId: TripID): Flow<Unit> = server.changes.filter { it == tripId }.map { }

    // Chat
    override suspend fun listMessages(tripId: TripID) = server.listMessages(tripId, user)
    override suspend fun postMessage(message: ChatMessage, announce: Boolean) = server.postMessage(message, announce, user)
    override suspend fun editMessage(id: UUID, body: String) = server.editMessage(id, body, user)
    override suspend fun deleteMessage(id: UUID) = server.deleteMessage(id, user)
    override suspend fun setReaction(messageId: UUID, emoji: String, on: Boolean) { server.setReaction(messageId, emoji, on, user) }
    override fun messageChanges(tripId: TripID): Flow<Unit> = changes(tripId)

    // Photos
    override suspend fun listPhotos(tripId: TripID) = server.listPhotos(tripId, user)
    override suspend fun uploadPhoto(photo: TripPhoto, data: ByteArray) = server.uploadPhoto(photo, data, false, user)
    override suspend fun downloadPhoto(photo: TripPhoto) = server.photoBytes(photo.objectPath)
    override suspend fun uploadFullPhoto(photo: TripPhoto, data: ByteArray) { server.uploadPhoto(photo, data, true, user) }
    override suspend fun downloadFullPhoto(photo: TripPhoto) = server.photoBytes(photo.fullObjectPath)
    override suspend fun listPhotoFolders(tripId: TripID) = server.listFolders(tripId, user)
    override suspend fun savePhotoFolder(tripId: TripID, id: UUID, name: String): PhotoFolder = server.saveFolder(tripId, id, name, user)
    override suspend fun deletePhotoFolder(id: UUID) = server.deleteFolder(id, user)
    override suspend fun movePhotos(tripId: TripID, photoIds: List<UUID>, folderId: UUID?) = server.movePhotos(tripId, photoIds, folderId, user)

    // Location
    override suspend fun updateMyLocation(tripId: TripID, latitude: Double, longitude: Double, accuracy: Double?, recordedAt: Instant) =
        server.updateLocation(tripId, latitude, longitude, accuracy, recordedAt, user)
    override suspend fun stopSharingLocation(tripId: TripID) = server.stopLocation(tripId, user)
    override suspend fun listMemberLocations(tripId: TripID) = server.listLocations(tripId, user)
    override fun locationChanges(tripId: TripID): Flow<Unit> = changes(tripId)

    // Itinerary
    override suspend fun fetchItinerary(tripId: TripID) = server.itinerary(tripId, user)
    override suspend fun saveItinerary(save: ItinerarySave, expectedRevision: Int) = server.saveItinerary(save, expectedRevision, user)
}
