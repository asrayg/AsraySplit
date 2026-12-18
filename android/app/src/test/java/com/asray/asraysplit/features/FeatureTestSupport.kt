package com.asray.asraysplit.features

import com.asray.asraysplit.core.model.Participant
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.core.model.TripRole
import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.domain.fixedIds
import java.time.Instant
import java.util.UUID

fun makeTrip(currency: CurrencyCode = CurrencyCode.USD, names: List<String> = listOf("Ana", "Ben", "Cy")): Trip {
    val id = UUID.randomUUID()
    val ids = fixedIds(names.size)
    return Trip(id = id, name = "Test", baseCurrency = currency, createdAt = Instant.now(), updatedAt = Instant.now(), myRole = TripRole.OWNER,
        participants = names.mapIndexed { i, n -> Participant(ids[i], id, n) })
}
