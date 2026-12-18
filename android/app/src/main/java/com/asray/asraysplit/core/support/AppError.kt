package com.asray.asraysplit.core.support

import com.asray.asraysplit.core.domain.SplitError
import kotlinx.coroutines.CancellationException
import java.io.IOException
import java.net.ConnectException
import java.net.SocketTimeoutException
import java.net.UnknownHostException

/**
 * Typed application error surfaced to users. Server RPCs return machine-readable codes (see the error contract in
 * supabase/migrations/20261020000100_foundation.sql) which map here. Wording matches the iOS app.
 */
sealed class AppError(message: String) : Exception(message) {
    data object Offline : AppError("offline") { private fun readResolve(): Any = Offline }
    data object NotAuthenticated : AppError("not_authenticated") { private fun readResolve(): Any = NotAuthenticated }
    data class NotAuthorized(val code: String) : AppError(code)
    data object NotFound : AppError("not_found") { private fun readResolve(): Any = NotFound }
    data class Validation(val code: String, val detail: String?) : AppError(code)
    data class Conflict(val code: String, val currentRevision: Int?) : AppError(code)
    data class RateLimited(val detail: String?) : AppError("rate_limited")
    data class Server(val detail: String?) : AppError("server")
    data class Invite(val failure: InviteFailure) : AppError(failure.raw)
    data object NotConfigured : AppError("not_configured") { private fun readResolve(): Any = NotConfigured }
    data object Cancelled : AppError("cancelled") { private fun readResolve(): Any = Cancelled }
    data class Unexpected(val detail: String) : AppError(detail)

    enum class InviteFailure(val raw: String) {
        INVALID("invite_invalid"), EXPIRED("invite_expired"), REVOKED("invite_revoked"),
        EXHAUSTED("invite_exhausted"), PARTICIPANT_UNAVAILABLE("participant_unavailable");

        companion object { fun of(raw: String) = entries.firstOrNull { it.raw == raw } ?: INVALID }
    }

    /** Errors worth retrying automatically (the sync outbox keeps the operation). */
    val isTransient: Boolean get() = this is Offline || this is Server || this is RateLimited
    val isRevisionConflict: Boolean get() = this is Conflict && code == "revision_conflict"

    val title: String
        get() = when (this) {
            Offline -> "You’re offline"
            NotAuthenticated -> "Please sign in again"
            is NotAuthorized -> "Not allowed"
            NotFound -> "Not found"
            is Validation -> "Check the details"
            is Conflict -> if (code == "revision_conflict") "Someone else made changes" else "Couldn’t save"
            is RateLimited -> "Slow down a moment"
            is Server -> "Something went wrong"
            is Invite -> "Invite problem"
            NotConfigured -> "Sync isn’t set up"
            Cancelled -> "Cancelled"
            is Unexpected -> "Something went wrong"
        }

    val userMessage: String
        get() = when (this) {
            Offline -> "Your changes are saved on this phone and will sync when you’re back online."
            NotAuthenticated -> "Your session ended. Sign in to keep syncing."
            is NotAuthorized -> when (code) {
                "owner_required" -> "Only the trip owner can do this."
                "admin_required" -> "Only trip owners and admins can do this."
                "not_trip_member" -> "You’re no longer a member of this trip."
                else -> "You don’t have permission to do that."
            }
            NotFound -> "It may have been deleted by someone else."
            is Validation -> validationMessages[code] ?: detail ?: "Some details aren’t valid."
            is Conflict -> when (code) {
                "revision_conflict" -> "This was changed on another device. Review the latest version before saving yours."
                "trip_archived" -> "This trip is archived. Unarchive it to make changes."
                "unsettled_balance" -> "You still have an unsettled balance in this trip."
                "owner_must_transfer" -> "Transfer ownership or delete the trip before leaving."
                "idempotency_key_reused" -> "This change conflicts with one already saved. Discard it and try again."
                "nothing_owed" -> "This person doesn’t owe you anything."
                "base_currency_locked" -> "The trip currency can’t change after expenses or payments are added."
                "invalid_tag" -> "Tags can use letters a–z, numbers, - and _."
                else -> "This change conflicts with the latest data."
            }
            is RateLimited -> detail ?: "Too many attempts. Try again later."
            is Server -> detail ?: "Please try again in a moment."
            is Invite -> when (failure) {
                InviteFailure.INVALID -> "This invite link or code isn’t valid."
                InviteFailure.EXPIRED -> "This invite has expired. Ask for a new one."
                InviteFailure.REVOKED -> "This invite was revoked. Ask for a new one."
                InviteFailure.EXHAUSTED -> "This invite has already been used."
                InviteFailure.PARTICIPANT_UNAVAILABLE -> "That person is already linked to another account."
            }
            NotConfigured -> "This build isn’t connected to a server. You can keep using demo mode."
            Cancelled -> ""
            is Unexpected -> detail
        }

    /** Short machine code stored on failed outbox operations. */
    val errorCode: String
        get() = when (this) {
            is Validation -> this.code
            is Conflict -> this.code
            is NotAuthorized -> this.code
            Offline -> "offline"
            NotFound -> "not_found"
            is RateLimited -> "rate_limited"
            is Server -> "server_error"
            NotAuthenticated -> "not_authenticated"
            else -> "unexpected"
        }

    companion object {
        val validationMessages = mapOf(
            "invalid_itinerary" to "Every plan item needs a title, and dates must be real days.",
            "itinerary_too_large" to "This itinerary is too long. Remove some days or items and try again.",
            "invalid_credentials" to "That email and password don’t match. Check them or reset your password.",
            "email_not_confirmed" to "Confirm your email first: enter the code we emailed you.",
            "email_exists" to "An account with this email already exists. Sign in instead.",
            "weak_password" to "Choose a stronger password: at least 8 characters with letters and numbers.",
            "same_password" to "Your new password must be different from the old one.",
            "invalid_email" to "Enter a valid email address.",
            "signup_disabled" to "New accounts can’t be created right now.",
            "link_expired" to "That link has expired or was already used. Request a new one.",
            "otp_expired" to "That code is wrong or has expired. Check the latest email, or send a new code.",
            "folder_exists" to "There’s already a folder with that name.",
            "invalid_folder" to "Folder names are 1–40 characters.",
            "too_many_folders" to "A trip can have up to 50 folders.",
            "photo_not_uploaded" to "These photos are still uploading. Try again once they’re up.",
            "invalid_amount" to "Enter an amount other than zero.",
            "description_required" to "Add a short description.",
            "allocations_mismatch" to "Everyone’s shares must add up to the total.",
            "payments_mismatch" to "Payments must add up to the total.",
            "receipt_unreconciled" to "Items, tax, tip and discounts must add up to the total.",
            "unassigned_items" to "Assign every item to at least one person.",
            "unknown_participant" to "Someone in this split isn’t part of the trip.",
            "exchange_rate_required" to "Add an exchange rate for this currency.",
            "unsupported_currency" to "That currency isn’t supported.",
            "invalid_timezone" to "Choose a valid time zone.",
            "invalid_parties" to "Choose two different people.",
            "mixed_signs" to "Shares must all be positive (or all negative for refunds).",
        )
    }
}

/** Normalizes any thrown error into an [AppError]. */
val Throwable.asAppError: AppError
    get() = when (this) {
        is AppError -> this
        is CancellationException -> AppError.Cancelled
        is UnknownHostException, is ConnectException, is SocketTimeoutException -> AppError.Offline
        is IOException -> if (message?.contains("Unable to resolve host") == true || message?.contains("timeout", true) == true) AppError.Offline else AppError.Server(null)
        is SplitError -> AppError.Validation("split", userMessage)
        else -> AppError.Unexpected(message ?: this::class.simpleName ?: "Error")
    }
