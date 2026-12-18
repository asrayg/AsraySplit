package com.asray.asraysplit.domain

import com.asray.asraysplit.core.domain.Ledger
import com.asray.asraysplit.core.domain.LedgerError
import com.asray.asraysplit.core.domain.LedgerExpenseFact
import com.asray.asraysplit.core.domain.LedgerSettlementFact
import com.asray.asraysplit.core.domain.ParticipantBalance
import com.asray.asraysplit.core.domain.ReceiptDiscrepancy
import com.asray.asraysplit.core.domain.ReceiptReconciler
import com.asray.asraysplit.core.domain.ReceiptTotals
import com.asray.asraysplit.core.domain.SplitRule
import com.asray.asraysplit.core.domain.SuggestedTransfer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.UUID

class LedgerTest {
    private fun id() = UUID.randomUUID()

    @Test fun balancesFromExpensesAndSettlements() {
        val (a, b, c) = fixedIds(3)
        val dinner = LedgerExpenseFact(id(), mapOf(a to 9000L), mapOf(a to 3000L, b to 3000L, c to 3000L))
        val taxi = LedgerExpenseFact(id(), mapOf(b to 3000L), mapOf(a to 1000L, b to 1000L, c to 1000L))
        val settle = LedgerSettlementFact(id(), c, a, 2000)
        val net = Ledger.balances(listOf(a, b, c), listOf(dinner, taxi), listOf(settle)).associate { it.participantId to it.netMinor }
        assertEquals(9000L - 4000 - 2000, net[a]); assertEquals(3000L - 4000, net[b]); assertEquals(-4000L + 2000, net[c])
        assertEquals(0L, net.values.sum())
    }

    @Test fun directDebtsMatchBalancesAndNetPairs() {
        val (a, b, c) = fixedIds(3)
        val expenses = listOf(
            LedgerExpenseFact(id(), mapOf(a to 9001L), mapOf(a to 3000L, b to 3000L, c to 3001L)),
            LedgerExpenseFact(id(), mapOf(b to 2002L, c to 1001L), mapOf(a to 1001L, b to 1001L, c to 1001L)),
        )
        val settlements = listOf(LedgerSettlementFact(id(), c, a, 1000))
        val debts = Ledger.directDebts(expenses, settlements)
        for (balance in Ledger.balances(listOf(a, b, c), expenses, settlements)) {
            val incoming = debts.filter { it.to == balance.participantId }.sumOf { it.amountMinor }
            val outgoing = debts.filter { it.from == balance.participantId }.sumOf { it.amountMinor }
            assertEquals(balance.netMinor, incoming - outgoing)
        }
        assertEquals("one net debt per pair", debts.size, debts.map { setOf(it.from, it.to) }.toSet().size)
    }

    @Test fun fullSettlementZerosEveryone() {
        val ids = fixedIds(2)
        val balances = Ledger.balances(ids, listOf(LedgerExpenseFact(id(), mapOf(ids[0] to 1000L), mapOf(ids[0] to 500L, ids[1] to 500L))), listOf(LedgerSettlementFact(id(), ids[1], ids[0], 500)))
        assertTrue(balances.all { it.netMinor == 0L })
        assertTrue(Ledger.simplify(balances).isEmpty())
    }

    @Test fun rejectsUnbalancedExpenseAndSelfSettlement() {
        val ids = fixedIds(2)
        assertThrows(LedgerError::class.java) { Ledger.balances(ids, listOf(LedgerExpenseFact(id(), mapOf(ids[0] to 100L), mapOf(ids[1] to 99L))), emptyList()) }
        assertThrows(LedgerError::class.java) { Ledger.balances(ids, emptyList(), listOf(LedgerSettlementFact(id(), ids[0], ids[0], 1))) }
        assertThrows(LedgerError::class.java) { Ledger.balances(ids, emptyList(), listOf(LedgerSettlementFact(id(), ids[0], ids[1], 0))) }
    }

    @Test fun simplifyMatchesDatabaseFixture() {
        // Same fixture as supabase/tests/004_balances_test.sql.
        val ids = fixedIds(4)
        val balances = listOf(
            ParticipantBalance(ids[0], paidMinor = 10_000, owedMinor = 2_500),
            ParticipantBalance(ids[1], paidMinor = 0, owedMinor = 2_500),
            ParticipantBalance(ids[2], paidMinor = 0, owedMinor = 2_500),
            ParticipantBalance(ids[3], paidMinor = 0, owedMinor = 2_500),
        )
        assertEquals(listOf(SuggestedTransfer(ids[1], ids[0], 2_500), SuggestedTransfer(ids[2], ids[0], 2_500), SuggestedTransfer(ids[3], ids[0], 2_500)), Ledger.simplify(balances))
    }

    @Test fun propertySimplificationPreservesNetsAndUsesFewTransfers() {
        val rng = SeededGenerator(2026)
        repeat(2_000) {
            val ids = List(rng.int(2..10)) { UUID.randomUUID() }
            val expenses = List(rng.int(1..20)) {
                val total = rng.long(1L..100_000L)
                val payer = ids[rng.int(ids.indices)]
                val consumers = ids.filter { rng.bool() }.ifEmpty { listOf(payer) }
                LedgerExpenseFact(id(), mapOf(payer to total), SplitRule.Equal(consumers).allocate(total))
            }
            val balances = Ledger.balances(ids, expenses, emptyList())
            assertEquals(0L, balances.sumOf { it.netMinor })
            val transfers = Ledger.simplify(balances)
            val nonZero = balances.count { it.netMinor != 0L }
            assertTrue(transfers.size <= maxOf(nonZero - 1, 0))
            assertTrue(transfers.all { it.amountMinor > 0 && it.from != it.to })
            val after = Ledger.balances(ids, expenses, transfers.map { LedgerSettlementFact(id(), it.from, it.to, it.amountMinor) })
            assertTrue(after.all { it.netMinor == 0L })
        }
    }

    @Test fun reconciledReceipt() {
        assertTrue(ReceiptReconciler.isReconciled(ReceiptTotals(listOf(550, 800), 1350, taxMinor = 121, declaredTotalMinor = 1471)))
    }

    @Test fun detectsMismatches() {
        assertEquals(
            listOf(ReceiptDiscrepancy.ItemsDoNotMatchSubtotal(1350, 1360), ReceiptDiscrepancy.TotalMismatch(1481, 1471)),
            ReceiptReconciler.discrepancies(ReceiptTotals(listOf(550, 800), 1360, taxMinor = 121, declaredTotalMinor = 1471)),
        )
        assertEquals(listOf(ReceiptDiscrepancy.Empty), ReceiptReconciler.discrepancies(ReceiptTotals(emptyList())))
        assertEquals(listOf(ReceiptDiscrepancy.NegativeComponent), ReceiptReconciler.discrepancies(ReceiptTotals(listOf(100), taxMinor = -1)))
    }

    @Test fun vatInclusiveReceiptWithServiceFeeAndDiscount() {
        assertTrue(ReceiptReconciler.isReconciled(ReceiptTotals(listOf(1200, 950, 400), 2550, serviceFeeMinor = 255, tipMinor = 0, discountMinor = 300, declaredTotalMinor = 2505)))
    }
}
