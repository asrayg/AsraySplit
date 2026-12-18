package com.asray.asraysplit.data.supabase

import com.asray.asraysplit.BuildConfig
import com.asray.asraysplit.core.domain.SuggestedTransfer
import com.asray.asraysplit.core.domain.sortKey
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
import com.asray.asraysplit.core.model.ReceiptDuplicate
import com.asray.asraysplit.core.model.ReceiptRegistration
import com.asray.asraysplit.core.model.ReminderResult
import com.asray.asraysplit.core.model.PaymentParseResult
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
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.core.support.JsonCoding
import com.asray.asraysplit.core.support.PostgresDate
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
import io.github.jan.supabase.SupabaseClient
import io.github.jan.supabase.auth.Auth
import io.github.jan.supabase.auth.FlowType
import io.github.jan.supabase.auth.OtpType
import io.github.jan.supabase.auth.SignOutScope
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.exception.AuthErrorCode
import io.github.jan.supabase.auth.exception.AuthRestException
import io.github.jan.supabase.auth.handleDeeplinks
import io.github.jan.supabase.auth.providers.Google
import io.github.jan.supabase.auth.providers.builtin.Email
import io.github.jan.supabase.auth.providers.builtin.IDToken
import io.github.jan.supabase.auth.status.SessionStatus
import io.github.jan.supabase.createSupabaseClient
import io.github.jan.supabase.exceptions.HttpRequestException
import io.github.jan.supabase.exceptions.RestException
import io.github.jan.supabase.functions.Functions
import io.github.jan.supabase.functions.functions
import io.github.jan.supabase.postgrest.Postgrest
import io.github.jan.supabase.postgrest.exception.PostgrestRestException
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Columns
import io.github.jan.supabase.realtime.PostgresAction
import io.github.jan.supabase.realtime.Realtime
import io.github.jan.supabase.realtime.channel
import io.github.jan.supabase.realtime.postgresChangeFlow
import io.github.jan.supabase.realtime.realtime
import io.github.jan.supabase.serializer.KotlinXSerializer
import io.github.jan.supabase.storage.Storage
import io.github.jan.supabase.storage.storage
import io.ktor.client.statement.bodyAsText
import io.ktor.http.ContentType
import io.ktor.http.HttpHeaders
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.merge
import kotlinx.coroutines.launch
import kotlinx.serialization.KSerializer
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import com.asray.asraysplit.core.model.TripAlarm
import com.asray.asraysplit.core.model.AlarmDraft
import com.asray.asraysplit.data.AlarmService
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.int
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonObject
import java.io.IOException
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.util.Locale
import java.util.UUID
import kotlin.time.Duration.Companion.seconds

/**
 * Supabase implementation of every service. RPC names, parameters and JSON shapes match the iOS
 * `SupabaseBackend.swift` exactly. Only the public (publishable) key is used; RLS protects the data.
 */
class SupabaseBackend private constructor(val client: SupabaseClient) : AlarmService,
    AuthService, TripService, LedgerService, ReceiptService, AccountService, ExchangeRateService, RealtimeService,
    ChatService, PhotoService, LocationService, ItineraryService {

    companion object {
        const val REDIRECT = "asraysplit://auth-callback"
        const val RESET_REDIRECT = "asraysplit://auth-callback/reset"
        private const val RECEIPTS = "receipts"
        private const val ICONS = "trip-icons"
        private const val PHOTOS = "trip-photos"

        val isConfigured get() = BuildConfig.SUPABASE_URL.startsWith("https://") && BuildConfig.SUPABASE_PUBLISHABLE_KEY.isNotBlank()

        fun create(): SupabaseBackend = SupabaseBackend(createSupabaseClient(BuildConfig.SUPABASE_URL, BuildConfig.SUPABASE_PUBLISHABLE_KEY) {
            defaultSerializer = KotlinXSerializer(JsonCoding.json)
            install(Auth) {
                scheme = "asraysplit"
                host = "auth-callback"
                flowType = FlowType.PKCE
            }
            install(Postgrest)
            install(Functions)
            install(Storage)
            install(Realtime)
        })

        private fun id(value: UUID?): JsonElement = value?.let { JsonPrimitive(it.sortKey) } ?: JsonNull
        private fun str(value: String?): JsonElement = value?.let(::JsonPrimitive) ?: JsonNull
        private fun ts(value: Instant?): JsonElement = value?.let { JsonPrimitive(PostgresDate.timestamp(it)) } ?: JsonNull
        private fun day(value: LocalDate?): JsonElement = value?.let { JsonPrimitive(it.toString()) } ?: JsonNull

        /** Maps PostgREST / auth / transport errors to [AppError] using the server's error contract. */
        fun map(error: Throwable): AppError = when (error) {
            is AppError -> error
            is CancellationException -> throw error
            is PostgrestRestException -> {
                val code = error.error
                when (error.code) {
                    "42501" -> if (code == "not_authenticated") AppError.NotAuthenticated else AppError.NotAuthorized(code)
                    "PT404" -> AppError.NotFound
                    "PT409" -> {
                        val detail = error.details
                        val revision = runCatching {
                            val obj = if (detail is JsonPrimitive) JsonCoding.json.parseToJsonElement(detail.content).jsonObject else detail?.jsonObject
                            obj?.get("current_revision")?.jsonPrimitive?.intOrNull
                        }.getOrNull()
                        AppError.Conflict(code, revision)
                    }
                    "PT429" -> AppError.RateLimited(error.hint)
                    "22023", "P0001" -> AppError.Validation(code, error.hint)
                    "PGRST301", "PGRST302" -> AppError.NotAuthenticated
                    else -> AppError.Server(null)
                }
            }
            is AuthRestException -> when (error.errorCode) {
                AuthErrorCode.InvalidCredentials -> AppError.Validation("invalid_credentials", null)
                AuthErrorCode.EmailNotConfirmed -> AppError.Validation("email_not_confirmed", null)
                AuthErrorCode.UserAlreadyExists, AuthErrorCode.EmailExists -> AppError.Validation("email_exists", null)
                AuthErrorCode.WeakPassword -> AppError.Validation("weak_password", null)
                AuthErrorCode.SamePassword -> AppError.Validation("same_password", null)
                AuthErrorCode.OtpExpired -> AppError.Validation("otp_expired", null)
                AuthErrorCode.SignupDisabled -> AppError.Validation("signup_disabled", null)
                AuthErrorCode.OverEmailSendRateLimit, AuthErrorCode.OverRequestRateLimit -> AppError.RateLimited(null)
                AuthErrorCode.ValidationFailed, AuthErrorCode.EmailAddressInvalid -> AppError.Validation("invalid_email", null)
                else -> AppError.Server(error.errorDescription)
            }
            is RestException -> when (error.statusCode) {
                401 -> AppError.NotAuthenticated
                403 -> AppError.NotAuthorized(error.error)
                404 -> AppError.NotFound
                429 -> AppError.RateLimited(null)
                else -> AppError.Server(error.description)
            }
            is HttpRequestException, is IOException -> AppError.Offline
            else -> AppError.Unexpected(error.message ?: "Error")
        }
    }

    fun asBackend() = Backend(Backend.Kind.SUPABASE, this, this, this, this, this, this, this, this, this, this, this, this)

    private suspend fun <T> call(block: suspend () -> T): T = try { block() } catch (t: Throwable) { throw map(t) }

    private suspend fun rpcRaw(name: String, params: Map<String, JsonElement> = emptyMap()): String =
        call { client.postgrest.rpc(name, JsonObject(params)).data }

    private suspend fun <T> rpc(name: String, serializer: KSerializer<T>, params: Map<String, JsonElement> = emptyMap()): T {
        val data = rpcRaw(name, params)
        return try { JsonCoding.json.decodeFromString(serializer, data) } catch (e: Exception) { throw AppError.Server("Unexpected response from $name") }
    }

    private suspend fun rpcVoid(name: String, params: Map<String, JsonElement> = emptyMap()) { rpcRaw(name, params) }

    private suspend fun <T> inviteRpc(name: String, serializer: KSerializer<T>, params: Map<String, JsonElement>): T {
        val data = rpcRaw(name, params)
        val element = runCatching { JsonCoding.json.parseToJsonElement(data) }.getOrNull()
        val error = (element as? JsonObject)?.get("error")?.let { (it as? JsonPrimitive)?.content }
        if (error != null) throw AppError.Invite(AppError.InviteFailure.of(error))
        return try { JsonCoding.json.decodeFromString(serializer, data) } catch (e: Exception) { throw AppError.Server(null) }
    }

    private fun userId(): UserID = client.auth.currentUserOrNull()?.id?.let(UUID::fromString) ?: throw AppError.NotAuthenticated

    // region Auth
    private fun state(status: SessionStatus): AuthState = when (status) {
        is SessionStatus.Authenticated -> status.session.user?.let { AuthState.SignedIn(UUID.fromString(it.id), it.email) } ?: AuthState.SignedOut
        is SessionStatus.NotAuthenticated -> AuthState.SignedOut
        else -> AuthState.Unknown
    }

    override suspend fun currentState(): AuthState {
        client.auth.awaitInitialization()
        return state(client.auth.sessionStatus.value)
    }

    override fun stateChanges(): Flow<AuthState> = client.auth.sessionStatus.map(::state)

    /** Google ID token from Credential Manager. [nonce] is the raw nonce whose SHA-256 was sent to Google. */
    override suspend fun signInWithGoogle(idToken: String, nonce: String?) = call {
        client.auth.signInWith(IDToken) {
            this.idToken = idToken
            provider = Google
            this.nonce = nonce
        }
    }

    override suspend fun signUp(email: String, password: String): SignUpOutcome = call {
        client.auth.signUpWith(Email, redirectUrl = REDIRECT) { this.email = email; this.password = password }
        if (client.auth.currentSessionOrNull() != null) SignUpOutcome.SIGNED_IN else SignUpOutcome.CONFIRM_EMAIL
    }

    override suspend fun signIn(email: String, password: String) = call {
        client.auth.signInWith(Email) { this.email = email; this.password = password }
    }

    override suspend fun sendPasswordReset(email: String) = call { client.auth.resetPasswordForEmail(email, redirectUrl = RESET_REDIRECT) }
    override suspend fun updatePassword(newPassword: String) = call { client.auth.updateUser { password = newPassword }; Unit }

    override suspend fun verifyEmailCode(code: String, email: String, purpose: EmailCodePurpose) = call {
        client.auth.verifyEmailOtp(if (purpose == EmailCodePurpose.SIGN_UP) OtpType.Email.SIGNUP else OtpType.Email.RECOVERY, email, code)
        Unit
    }

    override suspend fun resendConfirmation(email: String) = call { client.auth.resendEmail(OtpType.Email.SIGNUP, email, redirectUrl = REDIRECT) }

    override suspend fun handleAuthCallback(url: String): Boolean {
        if (!url.startsWith(REDIRECT)) return false
        val code = android.net.Uri.parse(url).getQueryParameter("code") ?: return false
        call { client.auth.exchangeCodeForSession(code) }
        return true
    }

    override suspend fun signOut() = call { client.auth.signOut(SignOutScope.LOCAL) }
    // endregion

    // region Trips
    private val tripSerializer = Trip.serializer()

    override suspend fun fetchTrips() = rpc("list_my_trips", ListSerializer(tripSerializer))
    override suspend fun fetchTrip(id: TripID) = rpc("get_trip", tripSerializer, mapOf("p_trip_id" to id(id)))

    override suspend fun createTrip(draft: TripDraft) = rpc("create_trip", tripSerializer, mapOf(
        "p_trip_id" to id(draft.id), "p_name" to str(draft.trimmedName), "p_base_currency" to str(draft.baseCurrency.rawValue),
        "p_emoji" to str(draft.emoji), "p_color_hex" to str(draft.colorHex), "p_start_date" to day(draft.startDate), "p_end_date" to day(draft.endDate),
        "p_timezone" to str(draft.timezone), "p_budget_minor" to (draft.budgetMinor?.let(::JsonPrimitive) ?: JsonNull),
        "p_guest_names" to kotlinx.serialization.json.JsonArray(draft.guestNames.map { it.trim() }.filter { it.isNotEmpty() }.map(::JsonPrimitive)),
    ))

    override suspend fun updateTrip(draft: TripDraft, expectedRevision: Int) = rpc("update_trip", tripSerializer, mapOf(
        "p_trip_id" to id(draft.id), "p_expected_revision" to JsonPrimitive(expectedRevision), "p_name" to str(draft.trimmedName),
        "p_emoji" to str(draft.emoji), "p_color_hex" to str(draft.colorHex), "p_start_date" to day(draft.startDate), "p_end_date" to day(draft.endDate),
        "p_timezone" to str(draft.timezone), "p_base_currency" to str(draft.baseCurrency.rawValue),
        "p_budget_minor" to (draft.budgetMinor?.let(::JsonPrimitive) ?: JsonNull),
    ))

    override suspend fun setArchived(tripId: TripID, archived: Boolean) = rpc("set_trip_archived", tripSerializer, mapOf("p_trip_id" to id(tripId), "p_archived" to JsonPrimitive(archived)))
    override suspend fun deleteTrip(tripId: TripID) = rpcVoid("delete_trip", mapOf("p_trip_id" to id(tripId)))
    override suspend fun addParticipant(tripId: TripID, participantId: ParticipantID, name: String) =
        rpc("add_participant", tripSerializer, mapOf("p_trip_id" to id(tripId), "p_participant_id" to id(participantId), "p_display_name" to str(name)))
    override suspend fun renameParticipant(participantId: ParticipantID, name: String) =
        rpc("rename_participant", tripSerializer, mapOf("p_participant_id" to id(participantId), "p_display_name" to str(name)))
    override suspend fun createInvite(tripId: TripID, role: TripRole, expiresInHours: Int, maxUses: Int, participantId: ParticipantID?) =
        rpc("create_invite", TripInvite.serializer(), mapOf("p_trip_id" to id(tripId), "p_role" to str(role.rawValue),
            "p_expires_in_hours" to JsonPrimitive(expiresInHours), "p_max_uses" to JsonPrimitive(maxUses), "p_participant_id" to id(participantId)))
    override suspend fun revokeInvite(inviteId: UUID) = rpcVoid("revoke_invite", mapOf("p_invite_id" to id(inviteId)))
    override suspend fun previewInvite(secret: String): InvitePreview = inviteRpc("preview_invite", InvitePreview.serializer(), mapOf("p_secret" to str(secret)))
    override suspend fun acceptInvite(secret: String, claimParticipantId: ParticipantID?) =
        inviteRpc("accept_invite", tripSerializer, mapOf("p_secret" to str(secret), "p_claim_participant_id" to id(claimParticipantId)))
    override suspend fun setMemberRole(tripId: TripID, userId: UserID, role: TripRole) =
        rpc("set_member_role", tripSerializer, mapOf("p_trip_id" to id(tripId), "p_user_id" to id(userId), "p_role" to str(role.rawValue)))
    override suspend fun removeMember(tripId: TripID, userId: UserID) = rpc("remove_member", tripSerializer, mapOf("p_trip_id" to id(tripId), "p_user_id" to id(userId)))
    override suspend fun transferOwnership(tripId: TripID, to: UserID) = rpc("transfer_ownership", tripSerializer, mapOf("p_trip_id" to id(tripId), "p_new_owner_id" to id(to)))
    override suspend fun leaveTrip(tripId: TripID, acknowledgeUnsettled: Boolean) =
        rpcVoid("leave_trip", mapOf("p_trip_id" to id(tripId), "p_acknowledge_unsettled" to JsonPrimitive(acknowledgeUnsettled)))

    override suspend fun setTripAppIcon(tripId: TripID, icon: String?) =
        rpc("set_trip_app_icon", tripSerializer, mapOf("p_trip_id" to id(tripId), "p_icon" to (icon?.let { str(it) } ?: JsonNull)))

    // region Alarms (same RPCs as iOS)
    override suspend fun listAlarms(tripId: TripID) = rpc("list_trip_alarms", ListSerializer(TripAlarm.serializer()), mapOf("p_trip_id" to id(tripId)))
    override suspend fun saveAlarm(draft: AlarmDraft, expectedRevision: Int) = rpc("save_trip_alarm", TripAlarm.serializer(), mapOf(
        "p_trip_id" to id(draft.tripId), "p_alarm" to draft.payload, "p_expected_revision" to JsonPrimitive(expectedRevision)))
    override suspend fun deleteAlarm(id: UUID) { val alarmId = id; rpcVoid("delete_trip_alarm", mapOf("p_alarm_id" to Companion.id(alarmId))) }
    override suspend fun setAlarmAck(id: UUID, muted: Boolean?, acknowledged: Boolean?, occurrence: Instant?) = rpc("set_trip_alarm_ack", TripAlarm.serializer(), mapOf(
        "p_alarm_id" to Companion.id(id), "p_muted" to (muted?.let { JsonPrimitive(it) } ?: JsonNull),
        "p_acknowledged" to (acknowledged?.let { JsonPrimitive(it) } ?: JsonNull), "p_occurrence" to ts(occurrence)))
    // endregion

    override suspend fun setTripIcon(tripId: TripID, jpeg: ByteArray?): Trip {
        var path: JsonElement = JsonNull
        if (jpeg != null) {
            val objectPath = "${tripId.sortKey}/${UUID.randomUUID().sortKey}.jpg"
            call {
                client.storage.from(ICONS).upload(objectPath, jpeg) {
                    upsert = false; contentType = ContentType.Image.JPEG
                    httpOverride { headers.append(HttpHeaders.CacheControl, "max-age=604800") }
                }
            }
            path = JsonPrimitive(objectPath)
        }
        return rpc("set_trip_icon", tripSerializer, mapOf("p_trip_id" to id(tripId), "p_icon_path" to path))
    }

    override suspend fun downloadTripIcon(path: String) = call { client.storage.from(ICONS).downloadAuthenticated(path) }
    // endregion

    // region Ledger
    private fun payload(json: String): JsonElement = try { JsonCoding.json.parseToJsonElement(json) } catch (e: Exception) { throw AppError.Validation("malformed_payload", null) }

    override suspend fun fetchExpenses(tripId: TripID, updatedAfter: Instant?, afterId: ExpenseID?, limit: Int): ExpensePage {
        val expenses = rpc("list_expenses", ListSerializer(Expense.serializer()), mapOf("p_trip_id" to id(tripId), "p_updated_after" to ts(updatedAfter),
            "p_after_id" to id(afterId), "p_limit" to JsonPrimitive(limit)))
        return ExpensePage(expenses, expenses.size >= limit)
    }

    override suspend fun createExpense(tripId: TripID, payload: String) = rpc("create_expense", Expense.serializer(), mapOf("p_trip_id" to id(tripId), "p_payload" to payload(payload)))
    override suspend fun updateExpense(id: ExpenseID, expectedRevision: Int, payload: String) =
        rpc("update_expense", Expense.serializer(), mapOf("p_expense_id" to id(id), "p_expected_revision" to JsonPrimitive(expectedRevision), "p_payload" to payload(payload)))
    override suspend fun deleteExpense(id: ExpenseID, expectedRevision: Int) =
        rpc("delete_expense", Expense.serializer(), mapOf("p_expense_id" to id(id), "p_expected_revision" to JsonPrimitive(expectedRevision)))
    override suspend fun restoreExpense(id: ExpenseID, expectedRevision: Int) =
        rpc("restore_expense", Expense.serializer(), mapOf("p_expense_id" to id(id), "p_expected_revision" to JsonPrimitive(expectedRevision)))
    override suspend fun fetchSettlements(tripId: TripID) = rpc("list_settlements", ListSerializer(Settlement.serializer()), mapOf("p_trip_id" to id(tripId)))
    override suspend fun recordSettlement(tripId: TripID, payload: String) = rpc("record_settlement", Settlement.serializer(), mapOf("p_trip_id" to id(tripId), "p_payload" to payload(payload)))
    override suspend fun deleteSettlement(id: UUID, expectedRevision: Int) =
        rpc("delete_settlement", Settlement.serializer(), mapOf("p_settlement_id" to id(id), "p_expected_revision" to JsonPrimitive(expectedRevision)))
    override suspend fun fetchBalances(tripId: TripID) = rpc("trip_balances", ListSerializer(ServerBalance.serializer()), mapOf("p_trip_id" to id(tripId)))
    override suspend fun fetchSuggestedSettlements(tripId: TripID): List<SuggestedTransfer> = rpc("suggested_settlements", ListSerializer(SuggestedTransfer.serializer()), mapOf("p_trip_id" to id(tripId)))
    override suspend fun fetchSummary(tripId: TripID): TripSummary? = rpc("trip_summary", TripSummary.serializer(), mapOf("p_trip_id" to id(tripId)))
    override suspend fun fetchActivity(tripId: TripID, beforeId: Long?, limit: Int) = rpc("list_activity", ListSerializer(ActivityEvent.serializer()),
        mapOf("p_trip_id" to id(tripId), "p_before_id" to (beforeId?.let(::JsonPrimitive) ?: JsonNull), "p_limit" to JsonPrimitive(limit)))
    override suspend fun requestPaymentReminder(tripId: TripID, debtor: ParticipantID) =
        rpc("request_payment_reminder", ReminderResult.serializer(), mapOf("p_trip_id" to id(tripId), "p_debtor_participant_id" to id(debtor)))

    override suspend fun parsePayments(tripId: TripID, text: String): PaymentParseResult {
        val body = buildJsonObject { put("trip_id", tripId.sortKey); put("text", text) }
        val response = try { client.functions.invoke("parse-payments", body) } catch (t: Throwable) { throw functionError(t) }
        return try { JsonCoding.json.decodeFromString(PaymentParseResult.serializer(), response.bodyAsText()) }
        catch (e: Exception) { throw AppError.Server("The payment reader sent back something unexpected. Try again.") }
    }

    /**
     * Edge Functions answer errors as `{ "code", "message" }` with a matching status (supabase/functions/_shared/http.ts).
     * Keep the function's own message where it's meant for people.
     */
    private fun functionError(t: Throwable): AppError {
        if (t !is RestException) return map(t)
        val body = runCatching { JsonCoding.json.parseToJsonElement(t.error) as? JsonObject }.getOrNull()
        val code = (body?.get("code") as? JsonPrimitive)?.contentOrNull
        val message = (body?.get("message") as? JsonPrimitive)?.contentOrNull
        return when (t.statusCode) {
            401 -> AppError.NotAuthenticated
            403 -> AppError.NotAuthorized(code ?: "forbidden")
            404 -> AppError.NotFound
            400, 413, 422 -> AppError.Validation(code ?: "invalid_request", message)
            429 -> AppError.RateLimited(message ?: "You’ve read a lot of payments in a short time. Try again in a few minutes.")
            503 -> AppError.Server(message ?: "The payment reader is busy. Try again in a moment.")
            else -> AppError.Server(message)
        }
    }
    // endregion

    // region Receipts
    @kotlinx.serialization.Serializable
    private data class Registration(val receipt: Receipt, val duplicates: List<ReceiptDuplicate> = emptyList())

    override suspend fun uploadReceipt(receipt: PreparedReceipt, tripId: TripID): ReceiptRegistration {
        val path = "${tripId.sortKey}/${receipt.id.sortKey}.${receipt.fileExtension}"
        try {
            client.storage.from(RECEIPTS).upload(path, receipt.data) {
                upsert = false; contentType = ContentType.parse(receipt.mimeType)
                httpOverride { headers.append(HttpHeaders.CacheControl, "max-age=3600") }
            }
        } catch (t: Throwable) {
            // Retried upload of the same object is fine; registration below is idempotent.
            if (!(t is RestException && (t.statusCode == 409 || t.error.contains("exists", true) || (t.description ?: "").contains("exists", true)))) throw map(t)
        }
        val registration = rpc("register_receipt", Registration.serializer(), mapOf("p_payload" to buildJsonObject {
            put("id", receipt.id.sortKey); put("trip_id", tripId.sortKey); put("object_path", path); put("mime_type", receipt.mimeType)
            put("byte_size", receipt.data.size); put("width", receipt.width); put("height", receipt.height)
            put("sha256", receipt.sha256); put("perceptual_hash", receipt.perceptualHash)
        }))
        return ReceiptRegistration(registration.receipt, registration.duplicates)
    }

    override suspend fun fetchReceipts(tripId: TripID) = rpc("list_receipts", ListSerializer(Receipt.serializer()), mapOf("p_trip_id" to id(tripId)))
    override suspend fun attachReceipt(receiptId: UUID, expenseId: ExpenseID) = rpc("attach_receipt", Expense.serializer(), mapOf("p_receipt_id" to id(receiptId), "p_expense_id" to id(expenseId)))
    override suspend fun downloadReceipt(receipt: Receipt) = call { client.storage.from(RECEIPTS).downloadAuthenticated(receipt.objectPath) }
    override suspend fun deleteReceipt(receipt: Receipt) {
        rpcVoid("delete_receipt", mapOf("p_receipt_id" to id(receipt.id)))
        runCatching { client.storage.from(RECEIPTS).delete(receipt.objectPath) } // best effort; server cleanup guarantees it
    }
    // endregion

    // region Account
    private val profileColumns = Columns.list("id", "display_name", "avatar_emoji", "default_currency", "onboarded_at")

    override suspend fun fetchProfile(): Profile {
        val uid = userId()
        val data = call { client.from("profiles").select(profileColumns) { filter { eq("id", uid.sortKey) } }.data }
        return JsonCoding.json.decodeFromString(ListSerializer(Profile.serializer()), data).firstOrNull() ?: throw AppError.NotFound
    }

    override suspend fun updateProfile(displayName: String, avatarEmoji: String?, defaultCurrency: CurrencyCode): Profile {
        val uid = userId()
        val values = buildJsonObject {
            put("display_name", displayName.take(60)); put("onboarded_at", PostgresDate.timestamp(Instant.now()))
            put("avatar_emoji", avatarEmoji); put("default_currency", defaultCurrency.rawValue)
        }
        val data = call { client.from("profiles").update(values) { select(profileColumns); filter { eq("id", uid.sortKey) } }.data }
        return JsonCoding.json.decodeFromString(ListSerializer(Profile.serializer()), data).firstOrNull() ?: throw AppError.NotFound
    }

    override suspend fun fetchNotificationPreferences(): NotificationPreferences {
        val uid = userId()
        val data = call { client.from("notification_preferences").select { filter { eq("user_id", uid.sortKey) } }.data }
        return JsonCoding.json.decodeFromString(ListSerializer(NotificationPreferences.serializer()), data).firstOrNull() ?: NotificationPreferences()
    }

    override suspend fun saveNotificationPreferences(preferences: NotificationPreferences) {
        val uid = userId()
        val values = JsonObject(JsonCoding.json.encodeToJsonElement(NotificationPreferences.serializer(), preferences).jsonObject + ("user_id" to JsonPrimitive(uid.sortKey)))
        call { client.from("notification_preferences").upsert(values) { onConflict = "user_id" } }
    }

    override suspend fun setTripMuted(tripId: TripID, muted: Boolean) {
        val uid = userId()
        call { client.from("trip_notification_settings").upsert(buildJsonObject { put("user_id", uid.sortKey); put("trip_id", tripId.sortKey); put("muted", muted) }) { onConflict = "user_id,trip_id" } }
    }

    /** Android sends its FCM token with platform "android" (case preserved server-side). */
    override suspend fun registerDevice(token: String, environment: String, bundleId: String, appVersion: String?, platform: String) = rpcVoid("register_device", mapOf(
        "p_token" to str(token), "p_environment" to str(environment), "p_bundle_id" to str(bundleId), "p_app_version" to str(appVersion),
        "p_locale" to str(Locale.getDefault().toLanguageTag().replace('-', '_')), "p_timezone" to str(ZoneId.systemDefault().id), "p_platform" to str(platform)))

    override suspend fun unregisterDevice(token: String) = rpcVoid("unregister_device", mapOf("p_token" to str(token)))
    override suspend fun exportData(): String = rpcRaw("export_my_data")

    override suspend fun deleteAccount() {
        call { client.functions.invoke("delete-account", buildJsonObject { }) }
        runCatching { client.auth.signOut(SignOutScope.LOCAL) }
    }
    // endregion

    override suspend fun rate(from: CurrencyCode, to: CurrencyCode, on: LocalDate): ExchangeRateQuote {
        val response = call { client.functions.invoke("exchange-rates", buildJsonObject { put("base", from.rawValue); put("quote", to.rawValue); put("date", on.toString()) }) }
        return JsonCoding.json.decodeFromString(ExchangeRateQuote.serializer(), response.bodyAsText())
    }

    // region Realtime
    private fun tableChanges(channelName: String, tables: List<Pair<String, String?>>): Flow<Unit> = callbackFlow {
        val channel = client.channel(channelName)
        val flows = tables.map { (table, filter) ->
            channel.postgresChangeFlow<PostgresAction>(schema = "public") {
                this.table = table
                if (filter != null) this.filter = filter
            }
        }
        val job = launch { merge(*flows.toTypedArray()).collect { trySend(Unit) } }
        runCatching { channel.subscribe() }
        awaitClose {
            job.cancel()
            kotlinx.coroutines.GlobalScope.launch { runCatching { client.realtime.removeChannel(channel) } }
        }
    }

    override fun alarmChanges(tripId: TripID): Flow<Unit> {
        val key = tripId.sortKey
        return tableChanges("alarms:$key", listOf("trip_alarms" to "trip_id=eq.$key", "trip_alarm_acks" to "trip_id=eq.$key"))
    }

    override fun changes(tripId: TripID): Flow<Unit> {
        val key = tripId.sortKey
        return tableChanges("trip:$key",
            listOf("expenses", "settlements", "trip_members", "trip_participants", "receipts", "activity_events").map { it to "trip_id=eq.$key" } + ("trips" to "id=eq.$key"))
    }
    // endregion

    // region Chat
    private val messages = ListSerializer(ChatMessage.serializer())
    override suspend fun listMessages(tripId: TripID) = rpc("list_trip_messages", messages, mapOf("p_trip_id" to id(tripId)))
    override suspend fun postMessage(message: ChatMessage, announce: Boolean) = rpc("post_trip_message", ChatMessage.serializer(), mapOf(
        "p_trip_id" to id(message.tripId), "p_id" to id(message.id), "p_body" to str(message.body), "p_sent_at" to ts(message.sentAt),
        "p_announce" to JsonPrimitive(announce || message.isAnnouncement == true), "p_reply_to" to id(message.replyTo)))
    override suspend fun editMessage(id: UUID, body: String) = rpc("edit_trip_message", ChatMessage.serializer(), mapOf("p_id" to id(id), "p_body" to str(body)))
    override suspend fun deleteMessage(id: UUID) = rpc("delete_trip_message", ChatMessage.serializer(), mapOf("p_id" to id(id)))
    override suspend fun setReaction(messageId: UUID, emoji: String, on: Boolean) =
        rpcVoid("set_message_reaction", mapOf("p_message_id" to id(messageId), "p_emoji" to str(emoji), "p_on" to JsonPrimitive(on)))
    override fun messageChanges(tripId: TripID): Flow<Unit> {
        val key = tripId.sortKey
        return tableChanges("chat:$key", listOf("trip_messages" to "trip_id=eq.$key", "trip_message_reactions" to "trip_id=eq.$key"))
    }
    // endregion

    // region Photos
    private suspend fun uploadIgnoringExisting(path: String, data: ByteArray) {
        try {
            client.storage.from(PHOTOS).upload(path, data) {
                upsert = false; contentType = ContentType.Image.JPEG
                httpOverride { headers.append(HttpHeaders.CacheControl, "max-age=86400") }
            }
        } catch (t: Throwable) {
            if (!(t is RestException && (t.statusCode == 409 || t.error.contains("exists", true) || (t.description ?: "").contains("exists", true)))) throw map(t)
        }
    }

    override suspend fun listPhotos(tripId: TripID) = rpc("list_trip_photos", ListSerializer(TripPhoto.serializer()), mapOf("p_trip_id" to id(tripId)))
    override suspend fun uploadPhoto(photo: TripPhoto, data: ByteArray): TripPhoto {
        uploadIgnoringExisting(photo.objectPath, data)
        val params = mutableMapOf("p_trip_id" to id(photo.tripId), "p_id" to id(photo.id), "p_width" to JsonPrimitive(photo.width),
            "p_height" to JsonPrimitive(photo.height), "p_byte_size" to JsonPrimitive(data.size))
        photo.takenAt?.let { params["p_taken_at"] = ts(it) }
        return rpc("register_trip_photo", TripPhoto.serializer(), params)
    }
    override suspend fun downloadPhoto(photo: TripPhoto) = call { client.storage.from(PHOTOS).downloadAuthenticated(photo.objectPath) }
    override suspend fun uploadFullPhoto(photo: TripPhoto, data: ByteArray) = uploadIgnoringExisting(photo.fullObjectPath, data)
    override suspend fun downloadFullPhoto(photo: TripPhoto) = call { client.storage.from(PHOTOS).downloadAuthenticated(photo.fullObjectPath) }
    override suspend fun listPhotoFolders(tripId: TripID) = rpc("list_trip_photo_folders", ListSerializer(PhotoFolder.serializer()), mapOf("p_trip_id" to id(tripId)))
    override suspend fun savePhotoFolder(tripId: TripID, id: UUID, name: String) =
        rpc("save_trip_photo_folder", PhotoFolder.serializer(), mapOf("p_trip_id" to id(tripId), "p_id" to id(id), "p_name" to str(name)))
    override suspend fun deletePhotoFolder(id: UUID) = rpcVoid("delete_trip_photo_folder", mapOf("p_id" to id(id)))
    override suspend fun movePhotos(tripId: TripID, photoIds: List<UUID>, folderId: UUID?) = rpc("move_trip_photos", ListSerializer(TripPhoto.serializer()),
        mapOf("p_trip_id" to id(tripId), "p_photo_ids" to kotlinx.serialization.json.JsonArray(photoIds.map { id(it) }), "p_folder_id" to id(folderId)))
    // endregion

    // region Location
    override suspend fun updateMyLocation(tripId: TripID, latitude: Double, longitude: Double, accuracy: Double?, recordedAt: Instant) {
        val params = mutableMapOf("p_trip_id" to id(tripId), "p_latitude" to JsonPrimitive(latitude), "p_longitude" to JsonPrimitive(longitude), "p_recorded_at" to ts(recordedAt))
        accuracy?.let { params["p_accuracy"] = JsonPrimitive(it) }
        rpcVoid("update_my_location", params)
    }
    override suspend fun stopSharingLocation(tripId: TripID) = rpcVoid("stop_sharing_location", mapOf("p_trip_id" to id(tripId)))
    override suspend fun listMemberLocations(tripId: TripID) = rpc("list_member_locations", ListSerializer(MemberLocation.serializer()), mapOf("p_trip_id" to id(tripId)))
    override fun locationChanges(tripId: TripID): Flow<Unit> = tableChanges("locations:${tripId.sortKey}", listOf("member_locations" to "trip_id=eq.${tripId.sortKey}"))
    // endregion

    // region Itinerary
    override suspend fun fetchItinerary(tripId: TripID) = rpc("get_trip_itinerary", TripItinerary.serializer(), mapOf("p_trip_id" to id(tripId)))
    override suspend fun saveItinerary(save: ItinerarySave, expectedRevision: Int) = rpc("save_trip_itinerary", TripItinerary.serializer(), mapOf(
        "p_trip_id" to id(save.tripId), "p_expected_revision" to JsonPrimitive(expectedRevision),
        "p_days" to JsonCoding.json.encodeToJsonElement(ListSerializer(ItineraryDay.serializer()), save.days),
        "p_source_kind" to str(save.source?.kind?.raw), "p_source_ref" to str(save.source?.ref), "p_source_text" to str(save.source?.text)))
    // endregion
}
