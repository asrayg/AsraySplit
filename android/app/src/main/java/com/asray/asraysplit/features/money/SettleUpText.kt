package com.asray.asraysplit.features.money

import com.asray.asraysplit.core.domain.SuggestedTransfer
import com.asray.asraysplit.core.domain.sortKey
import com.asray.asraysplit.core.model.ParticipantID
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.core.model.TripID
import com.asray.asraysplit.core.money.Money
import java.util.Locale

/** Plain-text "who pays whom" for the share sheet (group chat, Messages, WhatsApp). Same text as iOS `SettleUpShareText`. */
object SettleUpText {
    /** Opens the trip's balances in the app (app link), or the website if the app isn't installed. */
    fun tripLink(tripId: TripID, host: String): String = "https://$host/trip/${tripId.sortKey}/balances"

    /** Every suggested payment: "Maya → Sam €42.10". */
    fun summary(trip: Trip, transfers: List<SuggestedTransfer>, link: String?, locale: Locale = Locale.getDefault()): String {
        if (transfers.isEmpty()) return lines(listOf("${trip.name} ${trip.emoji}: everyone is settled up 🎉", link?.let(::linkLine)))
        return lines(listOf("💸 Settle up for ${trip.name} ${trip.emoji}") + transfers.map { line(it, trip, locale) } + listOf(link?.let { "\n" + linkLine(it) }))
    }

    /** Only the caller's own payments, both directions: what they owe first, then what they're owed. Null when settled. */
    fun mine(trip: Trip, me: ParticipantID, transfers: List<SuggestedTransfer>, link: String?, locale: Locale = Locale.getDefault()): String? {
        val owe = transfers.filter { it.from == me }.sortedByDescending { it.amountMinor }
        val owed = transfers.filter { it.to == me }.sortedByDescending { it.amountMinor }
        if (owe.isEmpty() && owed.isEmpty()) return null
        return lines(listOf("💸 Settling up for ${trip.name} ${trip.emoji}") + (owe + owed).map { line(it, trip, locale) } + listOf(link?.let { "\n" + linkLine(it) }))
    }

    fun line(transfer: SuggestedTransfer, trip: Trip, locale: Locale = Locale.getDefault()): String =
        "${trip.nameOf(transfer.from)} → ${trip.nameOf(transfer.to)} ${Money(transfer.amountMinor, trip.baseCurrency).formatted(locale)}"

    private fun linkLine(url: String) = "Open in AsraySplit: $url"

    private fun lines(parts: List<String?>): String = parts.mapNotNull { it?.trim(' ', '\t') }.filter { it.isNotEmpty() }.joinToString("\n")
}
