package com.asray.asraysplit.features

import com.asray.asraysplit.core.domain.ReceiptReconciler
import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.features.scan.ReceiptScanResult
import com.asray.asraysplit.features.scan.ReceiptTextParser
import com.asray.asraysplit.features.scan.ScanReviewModel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.math.BigDecimal
import java.util.Locale
import java.util.UUID

class ReceiptTextParserTest {
    private val us = Locale.US

    @Test fun parsesSimpleReceipt() {
        val r = ReceiptTextParser.parse("CAFE MARGO\nTable 12\nLatte 5.50\n2 x Toast 8.00\nSubtotal 13.50\nTax 1.21\nTOTAL 14.71\nVISA 14.71", CurrencyCode.USD, us)
        assertEquals("Cafe Margo", r.merchant)
        assertEquals(listOf(550L, 800L), r.items.map { it.amountMinor })
        assertEquals(0, BigDecimal(2).compareTo(r.items.last().quantity))
        assertEquals(1350L, r.subtotalMinor)
        assertEquals(121L, r.taxMinor)
        assertEquals(1471L, r.totalMinor)
        assertTrue(ReceiptReconciler.isReconciled(r.totals))
        assertEquals(ReceiptScanResult.Source.ON_DEVICE, r.source)
    }

    @Test fun parsesEuropeanAndZeroDecimalReceipts() {
        val eu = ReceiptTextParser.parse("Taberna\nBacalhau 18,50\nVinho 12,00\nIVA 3,50\nTotal 34,00", CurrencyCode.of("EUR")!!, Locale.forLanguageTag("pt-PT"))
        assertEquals(listOf(1850L, 1200L), eu.items.map { it.amountMinor })
        assertEquals(350L, eu.taxMinor)
        assertEquals(3400L, eu.totalMinor)
        val jp = ReceiptTextParser.parse("ラーメン屋\nRamen ¥1,200\nGyoza ¥450\nTotal ¥1,650", CurrencyCode.of("JPY")!!, Locale.JAPAN)
        assertEquals(listOf(1200L, 450L), jp.items.map { it.amountMinor })
        assertEquals(1650L, jp.totalMinor)
    }

    @Test fun discountsAndServiceFees() {
        val r = ReceiptTextParser.parse("Shop\nShirt 40.00\nDiscount -5.00\nService charge 3.50\nTip 4.00\nTotal 42.50", CurrencyCode.USD, us)
        assertEquals(500L, r.discountMinor)
        assertEquals(350L, r.serviceFeeMinor)
        assertEquals(400L, r.tipMinor)
        assertTrue(ReceiptReconciler.isReconciled(r.totals))
    }

    @Test fun cloverReceiptTaxCountedOnceAndAddOnsMerged() {
        val lines = listOf(
            "EDELWEISS BAR & GRILL", "MARGINAL LA MONSERRATE CARR 2 LOCAL", "38", "LUQUILLO, PR 00773", "787 365 0888",
            "ORDER: S-4 - SOMBRILLA", "Dine In", "Cashier: XIOMARA C.", "28-Nov-2026 5:19:03P",
            "3 Piña Colada $24.00", "Bacardí Blanco $9.00",
            "1 Mofongo Relleno de Pollo $21.95", "Criolla $0.00",
            "1 Arroz con Vegetales $17.95", "Papas Fritas $0.00",
            "1 Coke $3.00",
            "1 Mofongo Relleno de $23.95", "Churrasco", "Criolla $0.00",
            "1 Filete de Mero $22.95", "Arroz y Habichuelas $0.00", "Empanado $0.00",
            "Subtotal $122.80",
            "City tax 1% $0.33", "City Tax 1% $0.90", "Reduced 6% $5.39", "State Tax 10.5% $3.47",
            "Total Taxes $10.09", "Total $132.89",
        )
        val r = ReceiptTextParser.parse(lines, CurrencyCode.USD, us)
        assertEquals("tax counted once", 1009L, r.taxMinor)
        assertEquals(12280L, r.subtotalMinor)
        assertEquals(13289L, r.totalMinor)
        assertEquals(6, r.items.size)
        assertEquals(12280L, r.items.sumOf { it.amountMinor })
        assertEquals("Bacardí add-on merged", 3300L, r.items.first().amountMinor)
        assertEquals(0, BigDecimal(3).compareTo(r.items.first().quantity))
        assertTrue("wrapped name joined", r.items.any { it.name.contains("Churrasco") })

        val trip = makeTrip()
        val ids = trip.participants.map { it.id }
        val model = ScanReviewModel(trip, r, null, ids[0])
        assertNull(model.shortfallMinor)
        model.lines.indices.forEach { model.lines[it] = model.lines[it].copy(assignees = mapOf(ids[0] to BigDecimal.ONE)) }
        model.lines[model.lines.size - 1] = model.lines.last().copy(assignees = mapOf(ids[1] to BigDecimal.ONE))
        val shares = model.perPerson
        assertEquals(13289L, shares.values.sum())
        assertEquals(2295L + 189L, shares[ids[1]])
    }

    @Test fun subtotalVariantsAreNotMistakenForTotal() {
        for (label in listOf("Sub-Total", "SUB TOTAL", "Sub Ttl", "SUBTOTAL")) {
            val r = ReceiptTextParser.parse(listOf("Cafe", "Latte $5.50", "Toast $8.00", "$label $13.50", "Tax $1.21", "Total $14.71"), CurrencyCode.USD, us)
            assertEquals(label, 1350L, r.subtotalMinor)
            assertEquals(label, 1471L, r.totalMinor)
            assertEquals(label, 121L, r.taxMinor)
        }
    }

    @Test fun unlabeledSubtotalAmongTotalsIsRecovered() {
        val r = ReceiptTextParser.parse(listOf("Cafe", "Latte $5.50", "Toast $8.00", "Total Items $13.50", "Tax $1.21", "Total $14.71"), CurrencyCode.USD, us)
        assertEquals(1350L, r.subtotalMinor)
        assertEquals(1471L, r.totalMinor)
    }

    @Test fun reconcileTaxFixesDoubleCountedTax() {
        val doubled = ReceiptScanResult(items = listOf(ReceiptScanResult.Item(name = "A", amountMinor = 10000)), subtotalMinor = 10000, taxMinor = 2018,
            totalMinor = 11009, confidence = 0.8, source = ReceiptScanResult.Source.AI)
        assertEquals(1009L, ReceiptTextParser.reconcileTax(doubled).taxMinor)
    }

    @Test fun discrepancyRequiresConfirmation() {
        val trip = makeTrip()
        val r = ReceiptScanResult(items = listOf(ReceiptScanResult.Item(name = "A", amountMinor = 500)), totalMinor = 999, confidence = 0.5, source = ReceiptScanResult.Source.ON_DEVICE)
        val model = ScanReviewModel(trip, r, null, trip.participants[0].id)
        model.assignAll(model.lines[0].id)
        assertNotNull(model.blockingIssue)
        model.acceptDiscrepancy = true
        assertNull(model.blockingIssue)
    }

    @Test fun itemizedPayloadReconciles() {
        val trip = makeTrip()
        val ids = trip.participants.map { it.id }
        val r = ReceiptScanResult(merchant = "Cafe", currency = CurrencyCode.USD, items = listOf(ReceiptScanResult.Item(name = "Latte", amountMinor = 550), ReceiptScanResult.Item(name = "Toast", amountMinor = 800)),
            subtotalMinor = 1350, taxMinor = 121, tipMinor = 200, totalMinor = 1671, confidence = 0.9, source = ReceiptScanResult.Source.AI)
        val model = ScanReviewModel(trip, r, UUID.randomUUID(), ids[0])
        assertEquals(2, model.unassignedLines.size)
        assertNotNull(model.blockingIssue)
        model.toggle(ids[0], model.lines[0].id)
        model.assignAll(model.lines[1].id)
        assertNull(model.blockingIssue)
        val payload = model.makePayload()
        assertEquals(1671L, payload.amountMinor)
        assertEquals(1671L, payload.allocations.sumOf { it.amountMinor })
        assertEquals(1, payload.receiptIds.size)
        payload.validate(CurrencyCode.USD, ids.toSet())
    }

    @Test fun missedTaxCanBeAddedFromShortfall() {
        val trip = makeTrip()
        val r = ReceiptScanResult(merchant = "Bodega", currency = CurrencyCode.USD, items = listOf(ReceiptScanResult.Item(name = "Water", amountMinor = 400), ReceiptScanResult.Item(name = "Chips", amountMinor = 600)),
            totalMinor = 1115, confidence = 0.8, source = ReceiptScanResult.Source.ON_DEVICE)
        val model = ScanReviewModel(trip, r, UUID.randomUUID(), trip.participants[0].id)
        assertEquals(115L, model.shortfallMinor)
        model.addShortfallAsTax()
        assertEquals(115L, model.taxMinor)
        assertNull(model.shortfallMinor)
        model.assignEveryoneToAll()
        assertNull(model.blockingIssue)
        assertEquals(1115L, model.makePayload().amountMinor)
    }

    @Test fun puertoRicoSalesTaxRoundsHalfUp() {
        val trip = makeTrip()
        val r = ReceiptScanResult(items = listOf(ReceiptScanResult.Item(name = "A", amountMinor = 1000), ReceiptScanResult.Item(name = "B", amountMinor = 333)), confidence = 1.0, source = ReceiptScanResult.Source.MANUAL)
        val model = ScanReviewModel(trip, r, null, trip.participants[0].id)
        assertEquals(153L, model.taxAmount(BigDecimal("11.5")))
    }
}
