package com.asray.asraysplit.core.model

import com.asray.asraysplit.core.domain.LedgerExpenseFact
import com.asray.asraysplit.core.domain.LedgerSettlementFact
import com.asray.asraysplit.core.domain.ParticipantBalance
import com.asray.asraysplit.core.domain.SplitMethod
import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.core.money.Money
import com.asray.asraysplit.core.money.MoneyParser
import com.asray.asraysplit.core.support.Day
import com.asray.asraysplit.core.support.Dec
import com.asray.asraysplit.core.support.Id
import com.asray.asraysplit.core.support.Timestamp
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.longOrNull
import java.math.BigDecimal
import java.util.UUID

typealias ExpenseID = UUID

@Serializable
enum class ExpenseCategory(val title: String) {
    @SerialName("food") FOOD("Food"),
    @SerialName("groceries") GROCERIES("Groceries"),
    @SerialName("drinks") DRINKS("Drinks"),
    @SerialName("lodging") LODGING("Lodging"),
    @SerialName("transport") TRANSPORT("Transport"),
    @SerialName("flights") FLIGHTS("Flights"),
    @SerialName("activities") ACTIVITIES("Activities"),
    @SerialName("shopping") SHOPPING("Shopping"),
    @SerialName("fees") FEES("Fees"),
    @SerialName("health") HEALTH("Health"),
    @SerialName("other") OTHER("Other");

    val rawValue: String get() = name.lowercase()
}

@Serializable
enum class PaymentMethod(val title: String) {
    @SerialName("cash") CASH("Cash"),
    @SerialName("card") CARD("Card"),
    @SerialName("bank_transfer") BANK_TRANSFER("Bank transfer"),
    @SerialName("venmo") VENMO("Venmo"),
    @SerialName("paypal") PAYPAL("PayPal"),
    @SerialName("other") OTHER("Other"),
}

@Serializable
data class ExpenseShare(
    @SerialName("participant_id") val participantId: Id,
    @SerialName("amount_minor") val amountMinor: Long,
    @SerialName("base_amount_minor") val baseAmountMinor: Long? = null,
    @SerialName("input_value") val inputValue: Dec? = null,
)

@Serializable
data class ItemAssignee(
    @SerialName("participant_id") val participantId: Id,
    val weight: Dec = BigDecimal.ONE,
)

@Serializable
data class ExpenseItem(
    val id: Id = UUID.randomUUID(),
    val name: String,
    val quantity: Dec = BigDecimal.ONE,
    @SerialName("amount_minor") val amountMinor: Long,
    val assignees: List<ItemAssignee> = emptyList(),
)

/** Canonical expense as returned by `public.expense_json`. */
@Serializable
data class Expense(
    val id: Id,
    @SerialName("trip_id") val tripId: Id,
    @SerialName("description") val title: String,
    val merchant: String? = null,
    val notes: String? = null,
    val category: ExpenseCategory = ExpenseCategory.OTHER,
    @SerialName("payment_method") val paymentMethod: PaymentMethod = PaymentMethod.OTHER,
    @SerialName("spent_at") val spentAt: Timestamp,
    @SerialName("split_method") val splitMethod: SplitMethod = SplitMethod.EQUAL,
    @SerialName("original_minor") val originalMinor: Long,
    @SerialName("original_currency") val originalCurrency: CurrencyCode,
    @SerialName("base_minor") val baseMinor: Long,
    @SerialName("base_currency") val baseCurrency: CurrencyCode,
    @SerialName("exchange_rate") val exchangeRate: Dec = BigDecimal.ONE,
    @SerialName("rate_provider") val rateProvider: String? = null,
    @SerialName("rate_date") val rateDate: Timestamp? = null,
    @SerialName("tax_minor") val taxMinor: Long? = null,
    @SerialName("service_fee_minor") val serviceFeeMinor: Long? = null,
    @SerialName("tip_minor") val tipMinor: Long? = null,
    @SerialName("discount_minor") val discountMinor: Long? = null,
    val revision: Int = 1,
    @SerialName("idempotency_key") val idempotencyKey: Id,
    @SerialName("created_by") val createdBy: Id? = null,
    @SerialName("updated_by") val updatedBy: Id? = null,
    @SerialName("deleted_at") val deletedAt: Timestamp? = null,
    @SerialName("created_at") val createdAt: Timestamp? = null,
    @SerialName("updated_at") val updatedAt: Timestamp? = null,
    val payments: List<ExpenseShare> = emptyList(),
    val allocations: List<ExpenseShare> = emptyList(),
    val items: List<ExpenseItem> = emptyList(),
    val tags: List<String> = emptyList(),
    @SerialName("receipt_ids") val receiptIds: List<Id> = emptyList(),
) {
    val original get() = Money(originalMinor, originalCurrency)
    val base get() = Money(baseMinor, baseCurrency)
    val isDeleted get() = deletedAt != null
    val isForeignCurrency get() = originalCurrency != baseCurrency
    val payerIds get() = payments.map { it.participantId }

    fun baseShare(participant: ParticipantID): Long = allocations.firstOrNull { it.participantId == participant }?.baseAmountMinor ?: 0L

    val ledgerFact: LedgerExpenseFact
        get() = LedgerExpenseFact(
            id,
            payments.groupBy { it.participantId }.mapValues { e -> e.value.sumOf { it.baseAmountMinor ?: it.amountMinor } },
            allocations.groupBy { it.participantId }.mapValues { e -> e.value.sumOf { it.baseAmountMinor ?: it.amountMinor } },
        )

    fun matches(search: String, trip: Trip?): Boolean {
        val needle = search.trim().lowercase()
        if (needle.isEmpty()) return true
        val names = (payments + allocations).mapNotNull { trip?.participant(it.participantId)?.displayName?.lowercase() }
        val haystack = listOf(title, merchant ?: "", notes ?: "", category.title, tags.joinToString(" ")).map { it.lowercase() } + names
        if (haystack.any { it.contains(needle) }) return true
        val amount = runCatching { MoneyParser().parseDecimal(needle) }.getOrNull() ?: return false
        return amount.compareTo(original.decimalValue) == 0 || amount.compareTo(base.decimalValue) == 0
    }
}

@Serializable
data class Settlement(
    val id: Id,
    @SerialName("trip_id") val tripId: Id,
    @SerialName("from_participant_id") val fromParticipantId: Id,
    @SerialName("to_participant_id") val toParticipantId: Id,
    @SerialName("amount_minor") val amountMinor: Long,
    val currency: CurrencyCode,
    @SerialName("base_amount_minor") val baseAmountMinor: Long,
    @SerialName("exchange_rate") val exchangeRate: Dec = BigDecimal.ONE,
    val method: PaymentMethod = PaymentMethod.CASH,
    val reference: String? = null,
    val note: String? = null,
    @SerialName("settled_at") val settledAt: Timestamp,
    val revision: Int = 1,
    @SerialName("idempotency_key") val idempotencyKey: Id,
    @SerialName("created_by") val createdBy: Id? = null,
    @SerialName("deleted_at") val deletedAt: Timestamp? = null,
) {
    val amount get() = Money(amountMinor, currency)
    val isDeleted get() = deletedAt != null
    val ledgerFact get() = LedgerSettlementFact(id, fromParticipantId, toParticipantId, baseAmountMinor)
}

@Serializable
data class ServerBalance(
    @SerialName("participant_id") val participantId: Id,
    @SerialName("paid_minor") val paidMinor: Long,
    @SerialName("owed_minor") val owedMinor: Long,
    @SerialName("sent_minor") val sentMinor: Long,
    @SerialName("received_minor") val receivedMinor: Long,
    @SerialName("net_minor") val netMinor: Long,
) {
    val participantBalance get() = ParticipantBalance(participantId, paidMinor, owedMinor, sentMinor, receivedMinor)
}

@Serializable
data class ActivityEvent(
    val id: Long,
    @SerialName("trip_id") val tripId: Id,
    @SerialName("actor_id") val actorId: Id? = null,
    val kind: String,
    @SerialName("entity_id") val entityId: Id? = null,
    val data: JsonObject = JsonObject(emptyMap()),
    @SerialName("created_at") val createdAt: Timestamp,
) {
    fun value(key: String): JsonElement? = data[key]
    fun string(key: String): String? = (data[key] as? JsonPrimitive)?.takeIf { it.isString }?.content
    fun long(key: String): Long? = (data[key] as? JsonPrimitive)?.let { it.longOrNull ?: it.content.toLongOrNull() }
}

@Serializable
data class TripSummary(
    @SerialName("trip_id") val tripId: Id,
    @SerialName("base_currency") val baseCurrency: CurrencyCode,
    @SerialName("budget_minor") val budgetMinor: Long? = null,
    @SerialName("total_spent_minor") val totalSpentMinor: Long = 0,
    @SerialName("expense_count") val expenseCount: Int = 0,
    @SerialName("by_category") val byCategory: List<CategoryTotal> = emptyList(),
    @SerialName("by_day") val byDay: List<DayTotal> = emptyList(),
    @SerialName("by_participant") val byParticipant: List<ParticipantTotal> = emptyList(),
) {
    @Serializable
    data class CategoryTotal(val category: ExpenseCategory, @SerialName("total_minor") val totalMinor: Long, val count: Int)
    @Serializable
    data class DayTotal(val day: Day, @SerialName("total_minor") val totalMinor: Long)
    @Serializable
    data class ParticipantTotal(@SerialName("participant_id") val participantId: Id, @SerialName("consumed_minor") val consumedMinor: Long, @SerialName("paid_minor") val paidMinor: Long)
}
