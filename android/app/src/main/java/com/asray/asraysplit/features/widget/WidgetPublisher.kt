package com.asray.asraysplit.features.widget

import android.content.Context
import com.asray.asraysplit.app.AppEnvironment
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.core.model.TripID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.time.Duration
import java.time.Instant

/**
 * Keeps the widget snapshot current. The app (never the widget) reads trips and balances from the [TripStore],
 * fetches each trip's itinerary and photo through the signed-in backend, and writes the result to [WidgetStorage];
 * then it asks the widgets to redraw. Runs whenever trip data changes, when the app goes to the background, and
 * when a plan push arrives.
 */
class WidgetPublisher(context: Context, private val scope: CoroutineScope, private val now: () -> Instant = { Instant.now() }) {
    private val app = context.applicationContext
    private val storage = WidgetStorage(app)
    private val mutex = Mutex()
    private var env: AppEnvironment? = null
    private var job: Job? = null
    private val plans = mutableMapOf<TripID, Pair<Instant, List<WidgetPlanItem>>>()

    fun attach(env: AppEnvironment) {
        detach()
        this.env = env
        job = scope.launch {
            env.store.state.map { it.loaded to it.version }.distinctUntilChanged().collectLatest { (loaded, _) ->
                if (!loaded) return@collectLatest
                delay(1_000) // Coalesce bursts (sync, realtime) into one write.
                publish(env, refreshPlans = false)
            }
        }
    }

    fun detach() {
        job?.cancel(); job = null
        env = null
        plans.clear()
    }

    /** App backgrounded, or a plan changed elsewhere: write now. */
    fun publishNow(refreshPlans: Boolean) {
        val current = env ?: return
        scope.launch { runCatching { publish(current, refreshPlans) } }
    }

    /** Sign-out / account deletion: drop everything the widget knows and show the signed-out state. */
    fun wipe() {
        detach()
        scope.launch {
            mutex.withLock { withContext(Dispatchers.IO) { storage.wipe() } }
            runCatching { WidgetUpdater.refresh(app) }
        }
    }

    private suspend fun publish(env: AppEnvironment, refreshPlans: Boolean) = mutex.withLock {
        if (this.env !== env) return@withLock
        val previous = withContext(Dispatchers.IO) { storage.read() }
        val trips = env.store.state.value.activeTrips.map { trip ->
            val balances = runCatching { env.store.balances(trip) }.getOrNull()
            val me = env.store.me(trip)?.id
            val photo = photo(env, trip, previous.trip(trip.id.toString().lowercase()))
            WidgetLogic.trip(trip, me, balances?.net(me) ?: 0, balances?.suggestions.orEmpty(),
                plan(env, trip, previous, refreshPlans), photo?.second, photoPath = photo?.first)
        }
        if (this.env !== env) return@withLock
        withContext(Dispatchers.IO) { storage.write(WidgetSnapshot(generatedAt = now().toEpochMilli(), trips = trips)) }
        runCatching { WidgetUpdater.refresh(app) }
    }

    /** The trip's dated plan items, refetched at most every 15 minutes unless asked; the last known plan when offline. */
    private suspend fun plan(env: AppEnvironment, trip: Trip, previous: WidgetSnapshot, force: Boolean): List<WidgetPlanItem> {
        val cached = plans[trip.id]
        if (!force && cached != null && Duration.between(cached.first, now()) < PLAN_TTL) return cached.second
        return runCatching { WidgetLogic.planItems(env.backend.itinerary.fetchItinerary(trip.id).days) }
            .onSuccess { plans[trip.id] = now() to it }
            .getOrElse { cached?.second ?: previous.trip(trip.id.toString().lowercase())?.plan.orEmpty() }
    }

    /**
     * (storage path, file name) of the trip's downscaled photo. An unchanged photo is reused; a new one is downloaded
     * once. If the download fails the previous photo stays (with its old path, so the next write retries).
     */
    private suspend fun photo(env: AppEnvironment, trip: Trip, previous: WidgetTrip?): Pair<String, String>? {
        val path = trip.iconPath ?: return null
        val old = previous?.let { p -> p.iconPath?.let { ip -> p.photoFile?.takeIf { storage.photo(it) != null }?.let { ip to it } } }
        if (old?.first == path) return old
        return runCatching {
            val bytes = env.backend.trips.downloadTripIcon(path)
            withContext(Dispatchers.Default) { WidgetStorage.downscale(bytes) }?.let { jpeg ->
                val name = "${trip.id.toString().lowercase()}-${Integer.toHexString(path.hashCode())}.jpg"
                withContext(Dispatchers.IO) { storage.savePhoto(name, jpeg) }
                path to name
            }
        }.getOrNull() ?: old
    }

    companion object { private val PLAN_TTL: Duration = Duration.ofMinutes(15) }
}
