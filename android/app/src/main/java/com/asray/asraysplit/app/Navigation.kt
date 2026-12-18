package com.asray.asraysplit.app

import kotlinx.coroutines.launch

import androidx.compose.runtime.compositionLocalOf
import androidx.navigation.NavController
import com.asray.asraysplit.data.TripStore
import java.util.UUID

val LocalAppModel = compositionLocalOf<AppModel> { error("No AppModel") }
val LocalStore = compositionLocalOf<TripStore> { error("No TripStore") }
val LocalNav = compositionLocalOf<NavController> { error("No NavController") }
val LocalEnv = compositionLocalOf<AppEnvironment> { error("No environment") }

/** Route strings (iOS `Route` + sheets). */
object Routes {
    const val TRIPS = "trips"
    const val TRIP = "trip/{tripId}?tab={tab}"
    fun trip(id: UUID, tab: String? = null) = "trip/$id" + (tab?.let { "?tab=$it" } ?: "")
    const val NEW_TRIP = "newTrip"
    const val EDIT_TRIP = "trip/{tripId}/edit"
    fun editTrip(id: UUID) = "trip/$id/edit"
    const val ADD_EXPENSE = "trip/{tripId}/expense/new?scan={scan}"
    fun addExpense(id: UUID, scan: String? = null) = "trip/$id/expense/new" + (scan?.let { "?scan=$it" } ?: "")
    const val DUPLICATE_EXPENSE = "trip/{tripId}/expense/{expenseId}/duplicate"
    fun duplicateExpense(trip: UUID, expense: UUID) = "trip/$trip/expense/$expense/duplicate"
    const val EDIT_EXPENSE = "trip/{tripId}/expense/{expenseId}/edit"
    fun editExpense(trip: UUID, expense: UUID) = "trip/$trip/expense/$expense/edit"
    const val EXPENSE = "trip/{tripId}/expense/{expenseId}"
    fun expense(trip: UUID, expense: UUID) = "trip/$trip/expense/$expense"
    const val BALANCES = "trip/{tripId}/balances"
    fun balances(id: UUID) = "trip/$id/balances"
    const val SETTLE = "trip/{tripId}/settle?from={from}&to={to}&amount={amount}"
    fun settle(id: UUID, from: UUID? = null, to: UUID? = null, amount: Long? = null) =
        "trip/$id/settle?from=${from ?: ""}&to=${to ?: ""}&amount=${amount ?: ""}"
    const val SETTLE_BATCH = "trip/{tripId}/settleBatch"
    fun settleBatch(id: UUID) = "trip/$id/settleBatch"
    const val ACTIVITY = "trip/{tripId}/activity"
    fun activity(id: UUID) = "trip/$id/activity"
    const val RECEIPTS = "trip/{tripId}/receipts"
    fun receipts(id: UUID) = "trip/$id/receipts"
    const val INSIGHTS = "trip/{tripId}/insights"
    fun insights(id: UUID) = "trip/$id/insights"
    const val TRIP_SETTINGS = "trip/{tripId}/settings"
    fun tripSettings(id: UUID) = "trip/$id/settings"
    const val INVITE = "trip/{tripId}/invite"
    fun invite(id: UUID) = "trip/$id/invite"
    const val JOIN = "join/{secret}"
    fun join(secret: String) = "join/$secret"
    const val ALARMS = "trip/{tripId}/alarms"
    fun alarms(id: UUID) = "trip/$id/alarms"
    const val PHOTO_EDIT = "trip/{tripId}/photos/{photoId}/edit"
    fun photoEdit(trip: UUID, photo: UUID) = "trip/$trip/photos/$photo/edit"
    const val TRIP_APP_ICON = "trip/{tripId}/appIcon"
    fun tripAppIcon(id: UUID) = "trip/$id/appIcon"
    const val SETTINGS = "settings"
    const val SYNC_ISSUES = "syncIssues"
    const val SCAN = "scan?trip={tripId}"
    fun scan(trip: UUID?) = "scan?trip=${trip ?: ""}"
}

object DeepLinks {
    /** The trip id in a widget link (`asraysplit://trip/<uuid>`), or null if it isn't one. */
    fun tripId(segment: String?): UUID? = segment?.takeIf { it.length == 36 }?.let { runCatching { UUID.fromString(it) }.getOrNull() }

    /** Same rule as iOS `DeepLink.isValidSecret`. */
    fun isValidSecret(value: String): Boolean {
        val cleaned = value.replace("-", "")
        return cleaned.length in 8..64 && cleaned.all { it.code < 128 && (it.isLetterOrDigit() || it == '_') }
    }

    /** A short code as typed, or the secret inside a pasted invite link (https://<host>/join/<token>). */
    fun inviteSecret(entry: String, host: String = AppConfig.inviteHost): String? {
        val text = entry.trim()
        val uri = runCatching { android.net.Uri.parse(text) }.getOrNull()
        if (uri?.scheme != null) {
            val scheme = uri.scheme?.lowercase()
            val okHost = scheme == "asraysplit" || uri.host?.lowercase()?.removePrefix("www.") == host.lowercase()
            if (!okHost) return null
            val parts = (listOfNotNull(uri.host.takeIf { scheme == "asraysplit" }) + uri.pathSegments)
            if (parts.firstOrNull() == "join") {
                parts.getOrNull(1)?.takeIf(::isValidSecret)?.let { return it }
                uri.getQueryParameter("code")?.takeIf(::isValidSecret)?.let { return it }
            }
            return null
        }
        return text.takeIf(::isValidSecret)
    }

    /** Routes an incoming URL: Supabase auth callbacks go to the auth client, invite links open the join screen. */
    fun handle(app: AppModel, url: String) {
        val uri = runCatching { android.net.Uri.parse(url) }.getOrNull() ?: return
        if (uri.scheme == "asraysplit" && uri.host == "auth-callback") {
            app.supabase?.let { backend -> app.scope.launch { runCatching { backend.handleAuthCallback(url) }.onFailure { app.report(it) } } }
            return
        }
        if (uri.scheme == "asraysplit" && uri.host == "trip") {
            tripId(uri.pathSegments.firstOrNull())?.let { app.pendingTrip.value = it }
            return
        }
        inviteSecret(url)?.let { app.pendingJoin.value = it }
    }
}
