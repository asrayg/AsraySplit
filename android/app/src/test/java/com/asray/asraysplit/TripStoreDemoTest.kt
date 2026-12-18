package com.asray.asraysplit

import com.asray.asraysplit.core.domain.SplitMethod
import com.asray.asraysplit.core.domain.SplitRule
import com.asray.asraysplit.core.model.ExpenseCategory
import com.asray.asraysplit.core.model.ExpensePayload
import com.asray.asraysplit.core.model.PaymentMethod
import com.asray.asraysplit.data.TripStore
import com.asray.asraysplit.data.demo.DemoData
import com.asray.asraysplit.data.demo.InMemoryBackend
import com.asray.asraysplit.data.local.MemoryLocalStore
import com.asray.asraysplit.data.sync.AlwaysOnline
import com.asray.asraysplit.data.sync.NetworkStatus
import com.asray.asraysplit.data.sync.SyncEngine
import com.asray.asraysplit.data.sync.SyncState
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant

/** End-to-end store tests against the in-memory server: optimistic writes, outbox drain, server-authoritative balances. */
class TripStoreDemoTest {
    private class Toggle(online: Boolean) : NetworkStatus {
        val flow = MutableStateFlow(online)
        override val isOnline get() = flow.value
        override fun onlineChanges(): Flow<Boolean> = flow
    }

    private suspend fun setUp(scope: TestScope, network: NetworkStatus = AlwaysOnline): Pair<TripStore, InMemoryBackend> {
        val demo = InMemoryBackend()
        DemoData.seed(demo.server)
        val backend = demo.asBackend()
        val local = MemoryLocalStore()
        val store = TripStore(local, SyncEngine(local, backend.trips, backend.ledger, network), backend, network, scope.backgroundScope)
            .apply { currentUserId = DemoData.DEMO_USER_ID }
        store.reload(); store.syncNow()
        return store to demo
    }

    private fun payload(store: TripStore, amount: Long): ExpensePayload {
        val trip = store.state.value.activeTrips.first()
        val ids = trip.activeParticipants.map { it.id }
        return ExpensePayload(title = "Pastéis", category = ExpenseCategory.FOOD, paymentMethod = PaymentMethod.CARD, spentAt = Instant.now(), splitMethod = SplitMethod.EQUAL,
            amountMinor = amount, currency = trip.baseCurrency, payments = listOf(ExpensePayload.Share(store.me(trip)!!.id, amount)),
            allocations = SplitRule.Equal(ids).allocate(amount).map { ExpensePayload.Share(it.key, it.value) })
    }

    @Test fun demoTripLoadsWithServerBalances() = runTest {
        val (store, _) = setUp(this)
        val trip = store.state.value.activeTrips.single { it.name == "Lisbon Escape" }
        val snapshot = store.balances(trip)
        assertFalse(snapshot.isProjected)
        assertEquals(0L, snapshot.balances.sumOf { it.netMinor })
        assertTrue(store.expenses(trip.id).size >= 5)
    }

    @Test fun onlineSaveSyncsAndBalancesStayZeroSum() = runTest {
        val (store, _) = setUp(this)
        val trip = store.state.value.activeTrips.first()
        val before = store.balances(trip).net(store.me(trip)!!.id)
        store.saveExpense(payload(store, 3000), trip)
        store.syncNow()
        val after = store.balances(trip)
        assertFalse(after.isProjected)
        assertEquals(0L, after.balances.sumOf { it.netMinor })
        val expected = before + 3000 - 3000 / trip.activeParticipants.size
        assertTrue(kotlin.math.abs(expected - after.net(store.me(trip)!!.id)) <= trip.activeParticipants.size)
        assertTrue(store.expenses(trip.id).all { it.syncState == SyncState.SYNCED })
    }

    @Test fun offlineSaveIsProjectedThenSyncs() = runTest {
        val network = Toggle(false)
        val (store, _) = setUp(this, network)
        network.flow.value = true; store.syncNow(); network.flow.value = false
        val trip = store.state.value.activeTrips.first()
        store.saveExpense(payload(store, 1200), trip)
        assertEquals(1, store.unsyncedCount())
        assertTrue(store.balances(trip).isProjected)
        network.flow.value = true
        store.syncNow()
        assertEquals(0, store.unsyncedCount())
        assertFalse(store.balances(trip).isProjected)
    }
}
