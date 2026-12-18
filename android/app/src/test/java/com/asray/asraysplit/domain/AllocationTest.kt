package com.asray.asraysplit.domain

import com.asray.asraysplit.core.domain.ItemizedSplit
import com.asray.asraysplit.core.domain.SplitError
import com.asray.asraysplit.core.domain.SplitRule
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.math.BigDecimal
import java.util.UUID

class AllocationTest {
    @Test fun equalSplitGivesRemainderToLowestIds() {
        val ids = fixedIds(3)
        val result = SplitRule.Equal(ids).allocate(100)
        assertEquals(34L, result[ids[0]]); assertEquals(33L, result[ids[1]]); assertEquals(33L, result[ids[2]])
    }

    @Test fun equalSplitIsIndependentOfInputOrder() {
        val ids = fixedIds(7)
        assertEquals(SplitRule.Equal(ids).allocate(1003), SplitRule.Equal(ids.reversed()).allocate(1003))
    }

    @Test fun negativeTotalsMirrorPositive() {
        val ids = fixedIds(3)
        assertEquals(SplitRule.Equal(ids).allocate(100).mapValues { -it.value }, SplitRule.Equal(ids).allocate(-100))
    }

    @Test fun zeroAmountRejected() {
        assertEquals(SplitError.ZeroAmount, assertThrows(SplitError::class.java) { SplitRule.Equal(fixedIds(2)).allocate(0) })
        assertEquals(SplitError.NoParticipants, assertThrows(SplitError::class.java) { SplitRule.Equal(emptyList()).allocate(10) })
    }

    @Test fun exactMustMatchTotal() {
        val ids = fixedIds(2)
        assertEquals(mapOf(ids[0] to 700L, ids[1] to 300L), SplitRule.Exact(mapOf(ids[0] to 700L, ids[1] to 300L)).allocate(1000))
        assertEquals(SplitError.SumMismatch(1000, 999), assertThrows(SplitError::class.java) { SplitRule.Exact(mapOf(ids[0] to 700L, ids[1] to 299L)).allocate(1000) })
        assertThrows(SplitError::class.java) { SplitRule.Exact(mapOf(ids[0] to 1100L, ids[1] to -100L)).allocate(1000) }
    }

    @Test fun percentages() {
        val ids = fixedIds(3)
        val thirds = mapOf(ids[0] to BigDecimal("33.3333"), ids[1] to BigDecimal("33.3333"), ids[2] to BigDecimal("33.3334"))
        assertEquals(10_000L, SplitRule.Percentage(thirds).allocate(10_000).values.sum())
        val error = assertThrows(SplitError::class.java) { SplitRule.Percentage(mapOf(ids[0] to BigDecimal(50), ids[1] to BigDecimal(49))).allocate(100) }
        assertTrue(error is SplitError.PercentagesMustTotal100)
        assertThrows(SplitError::class.java) { SplitRule.Percentage(mapOf(ids[0] to BigDecimal("50.00001"), ids[1] to BigDecimal("49.99999"))).allocate(100) }
        assertThrows(SplitError::class.java) { SplitRule.Percentage(mapOf(ids[0] to BigDecimal(150), ids[1] to BigDecimal(-50))).allocate(100) }
    }

    @Test fun sharesWithFractionalWeights() {
        val ids = fixedIds(3)
        val result = SplitRule.Shares(mapOf(ids[0] to BigDecimal(2), ids[1] to BigDecimal.ONE, ids[2] to BigDecimal("0.5"))).allocate(350)
        assertEquals(mapOf(ids[0] to 200L, ids[1] to 100L, ids[2] to 50L), result)
        assertThrows(SplitError::class.java) { SplitRule.Shares(mapOf(ids[0] to BigDecimal.ZERO, ids[1] to BigDecimal.ZERO)).allocate(350) }
        assertThrows(SplitError::class.java) { SplitRule.Shares(mapOf(ids[0] to BigDecimal("0.0001"))).allocate(350) }
    }

    @Test fun zeroShareParticipantGetsNothing() {
        val ids = fixedIds(3)
        val result = SplitRule.Shares(mapOf(ids[0] to BigDecimal.ONE, ids[1] to BigDecimal.ONE, ids[2] to BigDecimal.ZERO)).allocate(101)
        assertEquals(0L, result[ids[2]])
        assertEquals(101L, result.values.sum())
    }

    @Test fun adjustments() {
        val ids = fixedIds(3)
        val result = SplitRule.Adjustment(mapOf(ids[0] to 1500L, ids[1] to -300L, ids[2] to 0L)).allocate(9000)
        assertEquals(9000L, result.values.sum())
        assertEquals(2600L + 1500, result[ids[0]])
        assertEquals(2600L - 300, result[ids[1]])
        assertEquals(2600L, result[ids[2]])
        assertEquals(SplitError.AdjustmentsExceedTotal, assertThrows(SplitError::class.java) { SplitRule.Adjustment(mapOf(ids[0] to 10_000L, ids[1] to 0L)).allocate(9000) })
    }

    @Test fun itemizedWithTaxTipAndDiscount() {
        val ids = fixedIds(3)
        val one = BigDecimal.ONE
        val split = ItemizedSplit(listOf(
            ItemizedSplit.Item(UUID.randomUUID(), 1600, mapOf(ids[0] to one)),
            ItemizedSplit.Item(UUID.randomUUID(), 1850, mapOf(ids[1] to one)),
            ItemizedSplit.Item(UUID.randomUUID(), 1100, mapOf(ids[0] to one, ids[1] to one, ids[2] to one)),
            ItemizedSplit.Item(UUID.randomUUID(), 700, mapOf(ids[2] to one)),
        ), taxMinor = 459, serviceFeeMinor = 0, tipMinor = 1050, discountMinor = 200)
        val result = SplitRule.Itemized(split).allocate(split.totalMinor)
        assertEquals(5250L + 459 + 1050 - 200, result.values.sum())
        assertTrue(result.getValue(ids[1]) > result.getValue(ids[2]))
    }

    @Test fun itemizedRejectsUnassignedItems() {
        val ids = fixedIds(2)
        val orphan = UUID.randomUUID()
        val split = ItemizedSplit(listOf(ItemizedSplit.Item(UUID.randomUUID(), 500, mapOf(ids[0] to BigDecimal.ONE)), ItemizedSplit.Item(orphan, 300, emptyMap())))
        assertEquals(SplitError.UnassignedItems(listOf(orphan)), assertThrows(SplitError::class.java) { split.allocate() })
    }

    @Test fun itemizedWeightedSharedItem() {
        val ids = fixedIds(2)
        val split = ItemizedSplit(listOf(ItemizedSplit.Item(UUID.randomUUID(), 900, mapOf(ids[0] to BigDecimal(2), ids[1] to BigDecimal.ONE))))
        assertEquals(mapOf(ids[0] to 600L, ids[1] to 300L), split.allocate())
    }

    @Test fun propertyAllocationsAlwaysSumToTotal() {
        val rng = SeededGenerator(42)
        repeat(5_000) {
            val ids = List(rng.int(1..12)) { UUID.randomUUID() }
            val total = rng.long(-10_000_000L..10_000_000L)
            if (total == 0L) return@repeat
            val weights = ids.associateWith { BigDecimal(rng.int(0..20)).divide(BigDecimal(4)) }
            if (weights.values.all { it.signum() == 0 }) return@repeat
            val equal = SplitRule.Equal(ids).allocate(total)
            assertEquals(total, equal.values.sum())
            assertTrue("Equal split differs by more than one minor unit", equal.values.max() - equal.values.min() <= 1)
            val shares = SplitRule.Shares(weights).allocate(total)
            assertEquals(total, shares.values.sum())
            for ((id, weight) in weights) if (weight.signum() == 0) assertEquals(0L, shares[id])
        }
    }

    @Test fun propertyLargeValuesDoNotOverflow() {
        val ids = fixedIds(5)
        val total = 9_000_000_000_000_000L
        assertEquals(total, SplitRule.Shares(ids.associateWith { BigDecimal(999_999) }).allocate(total).values.sum())
    }

    @Test fun propertyItemizedAlwaysReconciles() {
        val rng = SeededGenerator(7)
        repeat(1_000) {
            val ids = fixedIds(rng.int(1..6))
            val items = List(rng.int(1..15)) {
                val assignees = ids.filter { rng.bool() }.ifEmpty { listOf(ids[0]) }
                ItemizedSplit.Item(UUID.randomUUID(), rng.long(1L..50_000L), assignees.associateWith { BigDecimal(rng.int(1..3)) })
            }
            val split = ItemizedSplit(items, rng.long(0L..5_000L), rng.long(0L..2_000L), rng.long(0L..5_000L), rng.long(0L..1_000L))
            assertEquals(split.totalMinor, split.allocate().values.sum())
        }
    }
}
