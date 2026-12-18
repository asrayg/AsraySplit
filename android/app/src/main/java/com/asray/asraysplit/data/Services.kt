package com.asray.asraysplit.data

import com.asray.asraysplit.core.domain.SuggestedTransfer
import com.asray.asraysplit.core.model.ActivityEvent
import com.asray.asraysplit.core.model.ChatMessage
import com.asray.asraysplit.core.model.ExchangeRateQuote
import com.asray.asraysplit.core.model.Expense
import com.asray.asraysplit.core.model.ExpenseID
import com.asray.asraysplit.core.model.InvitePreview
import com.asray.asraysplit.core.model.ItineraryDay
import com.asray.asraysplit.core.model.ItinerarySave
import com.asray.asraysplit.core.model.MemberLocation
import com.asray.asraysplit.core.model.NotificationPreferences
import com.asray.asraysplit.core.model.ParticipantID
import com.asray.asraysplit.core.model.PhotoFolder
import com.asray.asraysplit.core.model.PreparedReceipt
import com.asray.asraysplit.core.model.Profile
import com.asray.asraysplit.core.model.Receipt
import com.asray.asraysplit.core.model.ReceiptRegistration
import com.asray.asraysplit.core.model.ReminderResult
import com.asray.asraysplit.core.model.ServerBalance
import com.asray.asraysplit.core.model.Settlement
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.core.model.TripDraft
import com.asray.asraysplit.core.model.TripID
import com.asray.asraysplit.core.model.TripInvite
import com.asray.asraysplit.core.model.TripItinerary
import com.asray.asraysplit.core.model.TripPhoto
import com.asray.asraysplit.core.model.TripRole
import com.asray.asraysplit.core.model.TripSummary
import com.asray.asraysplit.core.model.UserID
import com.asray.asraysplit.core.money.CurrencyCode
import kotlinx.coroutines.flow.Flow
import java.time.Instant
import java.time.LocalDate
import java.util.UUID

/** Mirrors the iOS service protocols (AsraySplit/Data/Repositories/Services.swift). */
sealed interface AuthState {
    data object Unknown : AuthState
    data object SignedOut : AuthState
    data class SignedIn(val userId: UserID, val email: String?) : AuthState

    val user: UserID? get() = (this as? SignedIn)?.userId
}

enum class SignUpOutcome { SIGNED_IN, CONFIRM_EMAIL }
enum class EmailCodePurpose { SIGN_UP, PASSWORD_RESET }

interface AuthService {
    suspend fun currentState(): AuthState
    fun stateChanges(): Flow<AuthState>
    /** Google ID token from Credential Manager, exchanged with Supabase Auth (provider "google"). */
    suspend fun signInWithGoogle(idToken: String, nonce: String?)
    suspend fun signUp(email: String, password: String): SignUpOutcome
    suspend fun signIn(email: String, password: String)
    suspend fun sendPasswordReset(email: String)
    suspend fun updatePassword(newPassword: String)
    suspend fun verifyEmailCode(code: String, email: String, purpose: EmailCodePurpose)
    suspend fun resendConfirmation(email: String)
    suspend fun handleAuthCallback(url: String): Boolean
    suspend fun signOut()
}

interface TripService {
    suspend fun fetchTrips(): List<Trip>
    suspend fun fetchTrip(id: TripID): Trip
    suspend fun createTrip(draft: TripDraft): Trip
    suspend fun updateTrip(draft: TripDraft, expectedRevision: Int): Trip
    suspend fun setArchived(tripId: TripID, archived: Boolean): Trip
    suspend fun deleteTrip(tripId: TripID)
    suspend fun addParticipant(tripId: TripID, participantId: ParticipantID, name: String): Trip
    suspend fun renameParticipant(participantId: ParticipantID, name: String): Trip
    suspend fun createInvite(tripId: TripID, role: TripRole, expiresInHours: Int, maxUses: Int, participantId: ParticipantID?): TripInvite
    suspend fun revokeInvite(inviteId: UUID)
    suspend fun previewInvite(secret: String): InvitePreview
    suspend fun acceptInvite(secret: String, claimParticipantId: ParticipantID?): Trip
    suspend fun setMemberRole(tripId: TripID, userId: UserID, role: TripRole): Trip
    suspend fun removeMember(tripId: TripID, userId: UserID): Trip
    suspend fun transferOwnership(tripId: TripID, to: UserID): Trip
    suspend fun leaveTrip(tripId: TripID, acknowledgeUnsettled: Boolean)
    suspend fun setTripIcon(tripId: TripID, jpeg: ByteArray?): Trip
    suspend fun downloadTripIcon(path: String): ByteArray
    /** Owner/admin only: the app icon members' phones follow (null clears it). */
    suspend fun setTripAppIcon(tripId: TripID, icon: String?): Trip
}

data class ExpensePage(val expenses: List<Expense>, val hasMore: Boolean)

interface LedgerService {
    suspend fun fetchExpenses(tripId: TripID, updatedAfter: Instant?, afterId: ExpenseID?, limit: Int): ExpensePage
    /** [payload] is the exact JSON stored in the outbox; it is sent unchanged on every retry. */
    suspend fun createExpense(tripId: TripID, payload: String): Expense
    suspend fun updateExpense(id: ExpenseID, expectedRevision: Int, payload: String): Expense
    suspend fun deleteExpense(id: ExpenseID, expectedRevision: Int): Expense
    suspend fun restoreExpense(id: ExpenseID, expectedRevision: Int): Expense
    suspend fun fetchSettlements(tripId: TripID): List<Settlement>
    suspend fun recordSettlement(tripId: TripID, payload: String): Settlement
    suspend fun deleteSettlement(id: UUID, expectedRevision: Int): Settlement
    suspend fun fetchBalances(tripId: TripID): List<ServerBalance>
    suspend fun fetchSuggestedSettlements(tripId: TripID): List<SuggestedTransfer>
    suspend fun fetchSummary(tripId: TripID): TripSummary?
    suspend fun fetchActivity(tripId: TripID, beforeId: Long?, limit: Int): List<ActivityEvent>
    /** Sends a push and/or email nudge to the debtor (server decides which, per their settings). */
    suspend fun requestPaymentReminder(tripId: TripID, debtor: ParticipantID): ReminderResult
    /** Reads free text ("maya venmo'd sam 40…") into payment suggestions (`parse-payments`). Untrusted: review before recording. */
    suspend fun parsePayments(tripId: TripID, text: String): com.asray.asraysplit.core.model.PaymentParseResult
}

interface ReceiptService {
    suspend fun uploadReceipt(receipt: PreparedReceipt, tripId: TripID): ReceiptRegistration
    suspend fun fetchReceipts(tripId: TripID): List<Receipt>
    suspend fun attachReceipt(receiptId: UUID, expenseId: ExpenseID): Expense
    suspend fun downloadReceipt(receipt: Receipt): ByteArray
    suspend fun deleteReceipt(receipt: Receipt)
}

interface AccountService {
    suspend fun fetchProfile(): Profile
    suspend fun updateProfile(displayName: String, avatarEmoji: String?, defaultCurrency: CurrencyCode): Profile
    suspend fun fetchNotificationPreferences(): NotificationPreferences
    suspend fun saveNotificationPreferences(preferences: NotificationPreferences)
    suspend fun setTripMuted(tripId: TripID, muted: Boolean)
    suspend fun registerDevice(token: String, environment: String, bundleId: String, appVersion: String?, platform: String = "android")
    suspend fun unregisterDevice(token: String)
    /** JSON export of everything the server holds about the user (`export_my_data`). */
    suspend fun exportData(): String
    suspend fun deleteAccount()
}

interface ExchangeRateService {
    suspend fun rate(from: CurrencyCode, to: CurrencyCode, on: LocalDate): ExchangeRateQuote
}

interface RealtimeService {
    /** Emits whenever anything in the trip's ledger changes server-side; consumers refresh (never apply deltas). */
    fun changes(tripId: TripID): Flow<Unit>
}

interface ChatService {
    suspend fun listMessages(tripId: TripID): List<ChatMessage>
    suspend fun postMessage(message: ChatMessage, announce: Boolean = false): ChatMessage
    suspend fun editMessage(id: UUID, body: String): ChatMessage
    suspend fun deleteMessage(id: UUID): ChatMessage
    suspend fun setReaction(messageId: UUID, emoji: String, on: Boolean)
    fun messageChanges(tripId: TripID): Flow<Unit>
}

interface ItineraryService {
    suspend fun fetchItinerary(tripId: TripID): TripItinerary
    suspend fun saveItinerary(save: ItinerarySave, expectedRevision: Int): TripItinerary
}

interface PhotoService {
    suspend fun listPhotos(tripId: TripID): List<TripPhoto>
    suspend fun uploadPhoto(photo: TripPhoto, data: ByteArray): TripPhoto
    suspend fun downloadPhoto(photo: TripPhoto): ByteArray
    suspend fun uploadFullPhoto(photo: TripPhoto, data: ByteArray)
    suspend fun downloadFullPhoto(photo: TripPhoto): ByteArray
    suspend fun listPhotoFolders(tripId: TripID): List<PhotoFolder>
    suspend fun savePhotoFolder(tripId: TripID, id: UUID, name: String): PhotoFolder
    suspend fun deletePhotoFolder(id: UUID)
    suspend fun movePhotos(tripId: TripID, photoIds: List<UUID>, folderId: UUID?): List<TripPhoto>
}

interface LocationService {
    suspend fun updateMyLocation(tripId: TripID, latitude: Double, longitude: Double, accuracy: Double?, recordedAt: Instant)
    suspend fun stopSharingLocation(tripId: TripID)
    suspend fun listMemberLocations(tripId: TripID): List<MemberLocation>
    fun locationChanges(tripId: TripID): Flow<Unit>
}

interface AlarmService {
    /** The trip's alarms the caller can see: their personal ones and group alarms for them (leaders see every group alarm). */
    suspend fun listAlarms(tripId: TripID): List<com.asray.asraysplit.core.model.TripAlarm>
    /** Creates (`expectedRevision` 0, idempotent on `draft.id`) or updates an alarm. */
    suspend fun saveAlarm(draft: com.asray.asraysplit.core.model.AlarmDraft, expectedRevision: Int): com.asray.asraysplit.core.model.TripAlarm
    /** Idempotent: deleting an alarm that's already gone succeeds. */
    suspend fun deleteAlarm(id: UUID)
    /** The caller's own state for an alarm. Null leaves a field unchanged. */
    suspend fun setAlarmAck(id: UUID, muted: Boolean?, acknowledged: Boolean?, occurrence: java.time.Instant?): com.asray.asraysplit.core.model.TripAlarm
    fun alarmChanges(tripId: TripID): Flow<Unit>
}

/** Everything the app talks to, bundled so demo mode and Supabase are interchangeable (iOS `Backend`). */
class Backend(
    val kind: Kind,
    val auth: AuthService,
    val trips: TripService,
    val ledger: LedgerService,
    val receipts: ReceiptService,
    val account: AccountService,
    val rates: ExchangeRateService,
    val realtime: RealtimeService,
    val chat: ChatService,
    val photos: PhotoService,
    val locations: LocationService,
    val itinerary: ItineraryService,
    val alarms: AlarmService,
) {
    enum class Kind { SUPABASE, DEMO }
}
