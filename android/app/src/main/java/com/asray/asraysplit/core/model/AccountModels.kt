package com.asray.asraysplit.core.model

import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.core.support.Dec
import com.asray.asraysplit.core.support.Id
import com.asray.asraysplit.core.support.Timestamp
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import java.time.ZoneId

@Serializable
data class NotificationPreferences(
    @SerialName("push_enabled") val pushEnabled: Boolean = true,
    @SerialName("expense_changes") val expenseChanges: Boolean = true,
    val settlements: Boolean = true,
    val membership: Boolean = true,
    @SerialName("receipt_scans") val receiptScans: Boolean = true,
    @SerialName("plan_updates") val planUpdates: Boolean = true,
    @SerialName("daily_reminder") val dailyReminder: Boolean = false,
    @SerialName("show_details_on_lock_screen") val showDetailsOnLockScreen: Boolean = false,
    @SerialName("quiet_hours_start") val quietHoursStart: String? = null,
    @SerialName("quiet_hours_end") val quietHoursEnd: String? = null,
    val timezone: String = ZoneId.systemDefault().id,
    /** Settle-up reminder emails (sent through Resend). */
    @SerialName("email_reminders") val emailReminders: Boolean = true,
)

@Serializable
data class ReminderResult(val queued: Boolean, val reason: String? = null)

@Serializable
data class ExchangeRateQuote(
    val base: CurrencyCode,
    val quote: CurrencyCode,
    val rate: Dec,
    val provider: String,
    @SerialName("as_of") val asOf: Timestamp,
)

@Serializable
data class Receipt(
    val id: Id,
    @SerialName("trip_id") val tripId: Id,
    @SerialName("expense_id") val expenseId: Id? = null,
    @SerialName("settlement_id") val settlementId: Id? = null,
    @SerialName("uploaded_by") val uploadedBy: Id? = null,
    @SerialName("object_path") val objectPath: String,
    @SerialName("mime_type") val mimeType: String = "image/jpeg",
    @SerialName("byte_size") val byteSize: Int = 0,
    @SerialName("scan_status") val scanStatus: String = "none",
    @SerialName("scan_result") val scanResult: JsonElement? = null,
    @SerialName("scan_error") val scanError: String? = null,
    @SerialName("created_at") val createdAt: Timestamp,
)

@Serializable
data class ReceiptDuplicate(
    @SerialName("receipt_id") val receiptId: Id,
    @SerialName("expense_id") val expenseId: Id? = null,
    @SerialName("created_at") val createdAt: Timestamp,
    val exact: Boolean = false,
)

data class ReceiptRegistration(val receipt: Receipt, val duplicates: List<ReceiptDuplicate>)

data class PreparedReceipt(
    val id: java.util.UUID,
    val data: ByteArray,
    val mimeType: String,
    val fileExtension: String,
    val width: Int?,
    val height: Int?,
    val sha256: String,
    val perceptualHash: String?,
)
