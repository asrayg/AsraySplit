package com.asray.asraysplit.core.domain

import com.asray.asraysplit.core.money.checkedSum
import com.asray.asraysplit.core.support.Id
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.util.UUID

/** Financial facts for one trip expressed in the trip's base currency (minor units). */
data class LedgerExpenseFact(val id: UUID, val payments: Map<UUID, Long>, val allocations: Map<UUID, Long>)

data class LedgerSettlementFact(val id: UUID, val from: UUID, val to: UUID, val amountMinor: Long)

data class ParticipantBalance(
    val participantId: UUID,
    val paidMinor: Long = 0,
    val owedMinor: Long = 0,
    val settlementsSentMinor: Long = 0,
    val settlementsReceivedMinor: Long = 0,
) {
    /**
     * Positive: the group owes this participant. Negative: this participant owes the group.
     * net = funded expenses − consumed allocations + settlements sent − settlements received
     */
    val netMinor: Long get() = paidMinor - owedMinor + settlementsSentMinor - settlementsReceivedMinor
}

@Serializable
data class SuggestedTransfer(
    @SerialName("from_participant_id") val from: Id,
    @SerialName("to_participant_id") val to: Id,
    @SerialName("amount_minor") val amountMinor: Long,
) {
    val id: String get() = "${from.sortKey}->${to.sortKey}"
}

sealed class LedgerError(message: String) : Exception(message) {
    data class UnbalancedExpense(val id: UUID) : LedgerError("unbalanced")
    data class InvalidSettlement(val id: UUID) : LedgerError("invalid settlement")
}

object Ledger {
    fun balances(participants: List<UUID>, expenses: List<LedgerExpenseFact>, settlements: List<LedgerSettlementFact>): List<ParticipantBalance> {
        val table = LinkedHashMap<UUID, ParticipantBalance>()
        participants.forEach { table[it] = ParticipantBalance(it) }
        fun row(id: UUID) = table[id] ?: ParticipantBalance(id)
        for (expense in expenses) {
            val paid = expense.payments.values.checkedSum()
            val owed = expense.allocations.values.checkedSum()
            if (paid != owed) throw LedgerError.UnbalancedExpense(expense.id)
            for ((id, amount) in expense.payments) table[id] = row(id).let { it.copy(paidMinor = it.paidMinor + amount) }
            for ((id, amount) in expense.allocations) table[id] = row(id).let { it.copy(owedMinor = it.owedMinor + amount) }
        }
        for (settlement in settlements) {
            if (settlement.from == settlement.to || settlement.amountMinor <= 0) throw LedgerError.InvalidSettlement(settlement.id)
            table[settlement.from] = row(settlement.from).let { it.copy(settlementsSentMinor = it.settlementsSentMinor + settlement.amountMinor) }
            table[settlement.to] = row(settlement.to).let { it.copy(settlementsReceivedMinor = it.settlementsReceivedMinor + settlement.amountMinor) }
        }
        return table.values.sortedBy { it.participantId.sortKey }
    }

    /**
     * Who owes whom directly, with no simplification: each expense's shares are charged to the people who actually
     * paid for it (pro rata, remainder to the largest payer), then settlements and opposite debts are netted per pair.
     * Totals per person always agree with [balances].
     */
    fun directDebts(expenses: List<LedgerExpenseFact>, settlements: List<LedgerSettlementFact>): List<SuggestedTransfer> {
        data class Pair(val low: UUID, val high: UUID)
        val net = HashMap<Pair, Long>() // positive: `low` owes `high`
        fun add(debtor: UUID, creditor: UUID, amount: Long) {
            if (debtor == creditor || amount == 0L) return
            if (debtor.sortKey < creditor.sortKey) net.merge(Pair(debtor, creditor), amount, Long::plus)
            else net.merge(Pair(creditor, debtor), -amount, Long::plus)
        }
        for (expense in expenses) {
            val total = expense.payments.values.sum()
            if (total <= 0) continue
            val payers = expense.payments.filter { it.value > 0 }.entries.sortedBy { it.key.sortKey }
            val largest = payers.maxWithOrNull(compareBy<Map.Entry<UUID, Long>> { it.value }.thenByDescending { it.key.sortKey }) ?: continue
            for ((debtor, owed) in expense.allocations.entries.sortedBy { it.key.sortKey }) {
                if (owed <= 0) continue
                val shares = LinkedHashMap<UUID, Long>()
                var assigned = 0L
                for ((payer, paid) in payers) {
                    val q = java.math.BigInteger.valueOf(owed).multiply(java.math.BigInteger.valueOf(paid)).divide(java.math.BigInteger.valueOf(total)).toLong()
                    shares[payer] = q
                    assigned += q
                }
                shares[largest.key] = (shares[largest.key] ?: 0L) + owed - assigned
                for ((payer, share) in shares) add(debtor, payer, share)
            }
        }
        for (settlement in settlements) add(settlement.from, settlement.to, -settlement.amountMinor)

        // Pro-rata rounding can leave a cent or two between the pairwise view and the balances. Move that residue
        // between the people involved so each person's pairwise total equals their balance exactly.
        val target = HashMap<UUID, Long>()
        for (expense in expenses) {
            for ((id, amount) in expense.payments) target.merge(id, amount, Long::plus)
            for ((id, amount) in expense.allocations) target.merge(id, -amount, Long::plus)
        }
        for (s in settlements) { target.merge(s.from, s.amountMinor, Long::plus); target.merge(s.to, -s.amountMinor, Long::plus) }
        val current = HashMap<UUID, Long>()
        for ((pair, amount) in net) { current.merge(pair.low, -amount, Long::plus); current.merge(pair.high, amount, Long::plus) }
        val residual = HashMap<UUID, Long>()
        for (id in target.keys + current.keys) residual[id] = (target[id] ?: 0L) - (current[id] ?: 0L)
        while (true) {
            val creditor = residual.entries.filter { it.value > 0 }
                .maxWithOrNull(compareBy<Map.Entry<UUID, Long>> { it.value }.thenByDescending { it.key.sortKey }) ?: break
            val debtor = residual.entries.filter { it.value < 0 }
                .minWithOrNull(compareBy<Map.Entry<UUID, Long>> { it.value }.thenByDescending { it.key.sortKey }) ?: break
            val amount = minOf(creditor.value, -debtor.value)
            val creditorKey = creditor.key
            val debtorKey = debtor.key
            add(debtorKey, creditorKey, amount)
            residual[creditorKey] = residual.getValue(creditorKey) - amount
            residual[debtorKey] = residual.getValue(debtorKey) + amount
        }
        return net.mapNotNull { (pair, amount) ->
            when {
                amount > 0 -> SuggestedTransfer(pair.low, pair.high, amount)
                amount < 0 -> SuggestedTransfer(pair.high, pair.low, -amount)
                else -> null
            }
        }.sortedBy { it.id }
    }

    /**
     * Greedy debt simplification: repeatedly settle the largest debtor against the largest creditor (ties by
     * ascending participant ID). Produces at most n−1 transfers, never changes anyone's net, and matches
     * `public.suggested_settlements` in the database exactly.
     */
    fun simplify(balances: List<ParticipantBalance>): List<SuggestedTransfer> {
        val remaining = HashMap<UUID, Long>()
        for (balance in balances) if (balance.netMinor != 0L) remaining[balance.participantId] = balance.netMinor
        val transfers = ArrayList<SuggestedTransfer>()
        while (true) {
            val creditor = remaining.entries.filter { it.value > 0 }
                .sortedWith(compareByDescending<Map.Entry<UUID, Long>> { it.value }.thenBy { it.key.sortKey }).firstOrNull() ?: break
            val debtor = remaining.entries.filter { it.value < 0 }
                .sortedWith(compareBy<Map.Entry<UUID, Long>> { it.value }.thenBy { it.key.sortKey }).firstOrNull() ?: break
            val creditorKey = creditor.key; val creditorValue = creditor.value
            val debtorKey = debtor.key; val debtorValue = debtor.value
            val amount = minOf(creditorValue, -debtorValue)
            transfers += SuggestedTransfer(debtorKey, creditorKey, amount)
            remaining[creditorKey] = creditorValue - amount
            remaining[debtorKey] = debtorValue + amount
            if (remaining[creditorKey] == 0L) remaining.remove(creditorKey)
            if (remaining[debtorKey] == 0L) remaining.remove(debtorKey)
        }
        return transfers
    }
}
