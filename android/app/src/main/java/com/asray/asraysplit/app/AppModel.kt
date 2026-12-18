package com.asray.asraysplit.app

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import com.asray.asraysplit.BuildConfig
import com.asray.asraysplit.core.model.Profile
import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.core.support.asAppError
import com.asray.asraysplit.data.AuthState
import com.asray.asraysplit.data.Backend
import com.asray.asraysplit.data.TripStore
import com.asray.asraysplit.data.demo.DemoData
import com.asray.asraysplit.data.demo.InMemoryBackend
import com.asray.asraysplit.data.local.LocalStore
import com.asray.asraysplit.data.local.MemoryLocalStore
import com.asray.asraysplit.data.local.RoomLocalStore
import com.asray.asraysplit.data.supabase.SupabaseBackend
import com.asray.asraysplit.data.sync.AlwaysOnline
import com.asray.asraysplit.data.sync.NetworkStatus
import com.asray.asraysplit.data.sync.SyncEngine
import com.asray.asraysplit.features.alarms.AlarmCenter
import com.asray.asraysplit.features.alarms.AlarmScheduling
import com.asray.asraysplit.features.alarms.AndroidAlarmScheduler
import com.asray.asraysplit.features.alarms.NoAlarmScheduling
import com.asray.asraysplit.ui.components.Toast
import com.asray.asraysplit.ui.theme.Appearance
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch

/** Static app configuration (iOS `AppConfig`). */
object AppConfig {
    val inviteHost: String = BuildConfig.INVITE_HOST
    val webBase = "https://$inviteHost"
    val supportUrl = "$webBase/support"
    val privacyUrl = "$webBase/privacy"
    val termsUrl = "$webBase/terms"
    val supportEmail: String = BuildConfig.SUPPORT_EMAIL
    val googleWebClientId: String = BuildConfig.GOOGLE_WEB_CLIENT_ID
    fun inviteLink(token: String) = "$webBase/join/$token"
}

class AndroidNetworkStatus(context: Context) : NetworkStatus {
    private val manager = context.getSystemService(ConnectivityManager::class.java)
    override val isOnline: Boolean
        get() = manager?.activeNetwork?.let { manager.getNetworkCapabilities(it)?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) } == true

    /** Wi-Fi/Ethernet: online and not metered (photo uploads wait for this, like iOS). */
    val isUnmetered: Boolean
        get() = isOnline && manager?.isActiveNetworkMetered == false

    override fun onlineChanges(): Flow<Boolean> = callbackFlow {
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) { trySend(true) }
            override fun onLost(network: Network) { trySend(isOnline) }
            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) { trySend(isOnline) }
        }
        trySend(isOnline)
        manager?.registerNetworkCallback(NetworkRequest.Builder().addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build(), callback)
        awaitClose { manager?.unregisterNetworkCallback(callback) }
    }.distinctUntilChanged()

    fun unmeteredChanges(): Flow<Boolean> = callbackFlow {
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) { trySend(isUnmetered) }
            override fun onLost(network: Network) { trySend(isUnmetered) }
            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) { trySend(isUnmetered) }
        }
        trySend(isUnmetered)
        manager?.registerDefaultNetworkCallback(callback)
        awaitClose { manager?.unregisterNetworkCallback(callback) }
    }.distinctUntilChanged()
}

/** Everything a signed-in (or demo) session needs. Recreated on sign-in/out so accounts never share caches. */
class AppEnvironment(
    val backend: Backend, val store: TripStore, val local: LocalStore, val userId: java.util.UUID?, cacheDir: java.io.File? = null,
    scheduler: AlarmScheduling = NoAlarmScheduling, alarmCache: java.io.File? = null, val settings: android.content.SharedPreferences? = null,
    onWiFi: () -> Boolean = { true },
) {
    val chat = com.asray.asraysplit.features.chat.ChatStore(backend.chat, userId, "")
    val photos = com.asray.asraysplit.features.photos.PhotoAlbum(backend.photos, cacheDir?.let { java.io.File(it, userId?.toString() ?: "demo") }, userId, "",
        onWiFi)
    val alarms = AlarmCenter(backend.alarms, scheduler, alarmCache).apply {
        currentUser = { userId }
        trips = { store.state.value.activeTrips }
    }
}

/**
 * App-wide state (iOS `AppModel`): which backend is active, the auth phase, the profile, toasts and errors.
 */
class AppModel(private val context: Context?, private val forceDemo: Boolean = false) {
    sealed interface Phase {
        data object Loading : Phase
        data object SignedOut : Phase
        data object NeedsProfile : Phase
        data object Ready : Phase
    }

    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    val phase = MutableStateFlow<Phase>(Phase.Loading)
    val profile = MutableStateFlow<Profile?>(null)
    val toast = MutableStateFlow<Toast?>(null)
    val presentedError = MutableStateFlow<AppError?>(null)
    val appearance = MutableStateFlow(Appearance.SYSTEM)
    /** Hand-off from the receipt scanner to the expense editor. */
    var pendingPrefill: com.asray.asraysplit.features.money.ExpensePrefill? = null
    /** Invite secret from a deep link that arrived before sign-in. */
    val pendingJoin = MutableStateFlow<String?>(null)
    /** Trip to open from a widget tap (`asraysplit://trip/<id>`). */
    val pendingTrip = MutableStateFlow<java.util.UUID?>(null)
    private val _env = MutableStateFlow<AppEnvironment?>(null)
    val env: StateFlow<AppEnvironment?> = _env
    val supabase: SupabaseBackend? = if (!forceDemo && SupabaseBackend.isConfigured) runCatching { SupabaseBackend.create() }.getOrNull() else null
    val isDemo get() = _env.value?.backend?.kind == Backend.Kind.DEMO
    private var authJob: Job? = null
    private var toastJob: Job? = null
    private val network: NetworkStatus = context?.let { AndroidNetworkStatus(it) } ?: AlwaysOnline
    val settings: android.content.SharedPreferences? = context?.getSharedPreferences("settings", Context.MODE_PRIVATE)
    private val scheduler: AlarmScheduling = context?.let { AndroidAlarmScheduler(it) } ?: NoAlarmScheduling
    /** Home-screen widget snapshot writer; null without an Android context (unit tests). */
    val widgets: com.asray.asraysplit.features.widget.WidgetPublisher? = context?.let { com.asray.asraysplit.features.widget.WidgetPublisher(it, scope) }
    private var demoSaveJob: Job? = null
    private val demoFile get() = context?.filesDir?.let { java.io.File(it, "demo/server.json") }

    fun start() {
        settings?.getString("appearance", null)?.let { appearance.value = Appearance.valueOf(it) }
        // Demo mode survives restarts (like iOS): reopen the saved demo trip instead of the sign-in screen.
        if (forceDemo.not() && settings?.getBoolean("demo.active", false) == true) { enterDemoMode(restore = true); return }
        startAuth(listenOnly = false)
    }

    private fun startAuth(listenOnly: Boolean) {
        val backend = supabase
        if (backend == null) { if (!listenOnly) phase.value = Phase.SignedOut; return }
        authJob = scope.launch {
            backend.stateChanges().collect { state ->
                when (state) {
                    is AuthState.SignedIn -> if (_env.value?.userId != state.userId && !isDemo) openSession(backend.asBackend(), state.userId)
                    AuthState.SignedOut -> if (!isDemo) { closeSession(); widgets?.wipe(); phase.value = Phase.SignedOut }
                    AuthState.Unknown -> Unit
                }
            }
        }
    }

    fun setAppearance(value: Appearance) {
        appearance.value = value
        settings?.edit()?.putString("appearance", value.name)?.apply()
    }

    private suspend fun openSession(backend: Backend, userId: java.util.UUID) {
        closeSession()
        val local: LocalStore = context?.let { RoomLocalStore.open(it, userId.toString().lowercase()) } ?: MemoryLocalStore()
        val store = TripStore(local, SyncEngine(local, backend.trips, backend.ledger, network), backend, network, scope).apply { currentUserId = userId }
        val env = AppEnvironment(backend, store, local, userId, context?.filesDir, scheduler,
            context?.filesDir?.let { java.io.File(it, "alarms/${userId.toString().lowercase()}.json") }, settings,
            onWiFi = { (network as? AndroidNetworkStatus)?.isUnmetered ?: true })
        _env.value = env
        try {
            val p = backend.account.fetchProfile()
            profile.value = p
            phase.value = if (p.onboardedAt == null || p.displayName.isBlank()) Phase.NeedsProfile else Phase.Ready
        } catch (t: Throwable) {
            // Offline launch with a cached session: go straight to the cached trips.
            phase.value = Phase.Ready
        }
        store.start()
        startAlarms(env)
        registerPush(env)
        widgets?.attach(env)
    }

    /** FCM (or nothing, when the build has no Firebase config or there's no Android context). */
    private val push: com.asray.asraysplit.data.push.PushRegistrar by lazy {
        context?.let { com.asray.asraysplit.data.push.FcmPushRegistrar.create(it) } ?: com.asray.asraysplit.data.push.NoPushRegistrar
    }

    private fun registerPush(env: AppEnvironment) {
        if (env.backend.kind == Backend.Kind.DEMO || !push.isSupported) return
        scope.launch { runCatching { push.register(env.backend.account) } }
    }

    /** Firebase rotated this phone's token: send the new one. */
    fun pushTokenChanged() { _env.value?.let { registerPush(it) } }

    /** An alarm or plan push arrived: re-read alarms so this phone rings at the new times. */
    fun pushWake() {
        _env.value?.let { env -> scope.launch { runCatching { env.alarms.refreshAll() } } }
        widgets?.publishNow(refreshPlans = true)
    }

    /** The app left the screen: make sure the home-screen widget has the latest numbers and plan. */
    fun backgrounded() { widgets?.publishNow(refreshPlans = true) }

    /** Re-reads every trip's alarms once trips load, and keeps re-planning rings as trips change. */
    private fun startAlarms(env: AppEnvironment) {
        env.alarms.reschedule()
        // Photo uploads wait for Wi-Fi; send them when it comes back.
        (network as? AndroidNetworkStatus)?.let { n -> scope.launch { n.unmeteredChanges().collect { if (_env.value === env) env.photos.networkChanged() } } }
        scope.launch {
            var loaded = emptySet<java.util.UUID>()
            env.store.state.collect { s ->
                if (_env.value !== env) return@collect
                val ids = s.activeTrips.map { it.id }.toSet()
                if (ids != loaded) { loaded = ids; env.alarms.refreshAll() }
            }
        }
    }

    private fun closeSession() {
        widgets?.detach()
        _env.value?.store?.stop()
        (_env.value?.local as? RoomLocalStore)?.close()
        _env.value = null
        profile.value = null
    }

    /** Demo mode: an in-memory server seeded with the Lisbon trip. Nothing is uploaded; it's saved on this phone. */
    fun enterDemoMode(restore: Boolean = false) {
        scope.launch {
            val demo = InMemoryBackend()
            val saved = if (restore) demoFile?.takeIf { it.exists() }?.let { f ->
                runCatching { kotlinx.coroutines.withContext(Dispatchers.IO) { com.asray.asraysplit.core.support.JsonCoding.json.decodeFromString(
                    com.asray.asraysplit.data.demo.InMemoryServer.Snapshot.serializer(), f.readText()) } }.getOrNull()
            } else null
            if (saved != null) demo.server.restore(saved) else DemoData.seed(demo.server)
            val backend = demo.asBackend()
            closeSession()
            settings?.edit()?.putBoolean("demo.active", true)?.apply()
            val local = MemoryLocalStore()
            val store = TripStore(local, SyncEngine(local, backend.trips, backend.ledger, AlwaysOnline), backend, AlwaysOnline, scope).apply { currentUserId = DemoData.DEMO_USER_ID }
            val env = AppEnvironment(backend, store, local, DemoData.DEMO_USER_ID, context?.cacheDir, scheduler, null, settings)
            _env.value = env
            profile.value = backend.account.fetchProfile()
            store.reload()
            store.syncNow()
            phase.value = Phase.Ready
            store.start()
            startAlarms(env)
            widgets?.attach(env)
            persistDemo(demo)
        }
    }

    private fun persistDemo(demo: InMemoryBackend) {
        val file = demoFile ?: return
        demoSaveJob?.cancel()
        demoSaveJob = scope.launch {
            suspend fun save() {
                val snapshot = demo.server.snapshot()
                kotlinx.coroutines.withContext(Dispatchers.IO) {
                    file.parentFile?.mkdirs()
                    val tmp = java.io.File(file.parentFile, "server.json.tmp")
                    tmp.writeText(com.asray.asraysplit.core.support.JsonCoding.json.encodeToString(com.asray.asraysplit.data.demo.InMemoryServer.Snapshot.serializer(), snapshot))
                    tmp.renameTo(file)
                }
            }
            save()
            demo.server.mutations.collect { delay(400); runCatching { save() } }
        }
    }

    suspend fun completeProfile(name: String, emoji: String?, currency: CurrencyCode) {
        val env = _env.value ?: return
        try {
            profile.value = env.backend.account.updateProfile(name, emoji, currency)
            phase.value = Phase.Ready
            env.store.syncNow()
        } catch (t: Throwable) { report(t) }
    }

    fun signOut() {
        scope.launch {
            val wasDemo = isDemo
            leaveDemo()
            _env.value?.alarms?.wipe()
            // Unregister while still signed in (the RPC needs the session).
            if (!wasDemo) _env.value?.let { env -> runCatching { push.unregister(env.backend.account) } }
            runCatching { _env.value?.store?.wipeLocalData() }
            closeSession()
            if (!wasDemo) runCatching { supabase?.signOut() }
            widgets?.wipe()
            phase.value = Phase.SignedOut
        }
    }

    /** Deletes the account server-side (Edge Function `delete-account`), then wipes this phone's cache. */
    suspend fun deleteAccount() {
        val env = _env.value ?: return
        env.backend.account.deleteAccount()
        leaveDemo()
        env.alarms.wipe()
        runCatching { env.store.wipeLocalData() }
        closeSession()
        if (env.backend.kind != Backend.Kind.DEMO) runCatching { supabase?.signOut() }
        widgets?.wipe()
        phase.value = Phase.SignedOut
    }

    private fun leaveDemo() {
        demoSaveJob?.cancel(); demoSaveJob = null
        settings?.edit()?.remove("demo.active")?.apply()
        demoFile?.delete()
        // A restored demo session skipped auth; start listening so signing in works.
        if (authJob == null) scope.launch { delay(50); if (!isDemo) startAuth(listenOnly = true) }
    }

    fun show(t: Toast) {
        toast.value = t
        toastJob?.cancel()
        toastJob = scope.launch { delay(if (t.undo != null) 5000 else 2500); toast.value = null }
    }

    fun report(t: Throwable) {
        val error = t.asAppError
        if (error is AppError.Cancelled) return
        presentedError.value = error
    }
}
