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

    override fun onlineChanges(): Flow<Boolean> = callbackFlow {
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) { trySend(true) }
            override fun onLost(network: Network) { trySend(isOnline) }
        }
        trySend(isOnline)
        manager?.registerNetworkCallback(NetworkRequest.Builder().addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build(), callback)
        awaitClose { manager?.unregisterNetworkCallback(callback) }
    }.distinctUntilChanged()
}

/** Everything a signed-in (or demo) session needs. Recreated on sign-in/out so accounts never share caches. */
class AppEnvironment(val backend: Backend, val store: TripStore, val local: LocalStore, val userId: java.util.UUID?, cacheDir: java.io.File? = null) {
    val chat = com.asray.asraysplit.features.chat.ChatStore(backend.chat, userId, "")
    val photos = com.asray.asraysplit.features.photos.PhotoAlbum(backend.photos, cacheDir?.let { java.io.File(it, userId?.toString() ?: "demo") }, userId, "")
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
    private val _env = MutableStateFlow<AppEnvironment?>(null)
    val env: StateFlow<AppEnvironment?> = _env
    val supabase: SupabaseBackend? = if (!forceDemo && SupabaseBackend.isConfigured) runCatching { SupabaseBackend.create() }.getOrNull() else null
    val isDemo get() = _env.value?.backend?.kind == Backend.Kind.DEMO
    private var authJob: Job? = null
    private var toastJob: Job? = null
    private val network: NetworkStatus = context?.let { AndroidNetworkStatus(it) } ?: AlwaysOnline

    fun start() {
        context?.getSharedPreferences("settings", Context.MODE_PRIVATE)?.getString("appearance", null)?.let { appearance.value = Appearance.valueOf(it) }
        val backend = supabase
        if (backend == null) { phase.value = Phase.SignedOut; return }
        authJob = scope.launch {
            backend.stateChanges().collect { state ->
                when (state) {
                    is AuthState.SignedIn -> if (_env.value?.userId != state.userId) openSession(backend.asBackend(), state.userId)
                    AuthState.SignedOut -> if (!isDemo) { closeSession(); phase.value = Phase.SignedOut }
                    AuthState.Unknown -> Unit
                }
            }
        }
    }

    fun setAppearance(value: Appearance) {
        appearance.value = value
        context?.getSharedPreferences("settings", Context.MODE_PRIVATE)?.edit()?.putString("appearance", value.name)?.apply()
    }

    private suspend fun openSession(backend: Backend, userId: java.util.UUID) {
        closeSession()
        val local: LocalStore = context?.let { RoomLocalStore.open(it, userId.toString().lowercase()) } ?: MemoryLocalStore()
        val store = TripStore(local, SyncEngine(local, backend.trips, backend.ledger, network), backend, network, scope).apply { currentUserId = userId }
        _env.value = AppEnvironment(backend, store, local, userId, context?.filesDir)
        try {
            val p = backend.account.fetchProfile()
            profile.value = p
            phase.value = if (p.onboardedAt == null || p.displayName.isBlank()) Phase.NeedsProfile else Phase.Ready
        } catch (t: Throwable) {
            // Offline launch with a cached session: go straight to the cached trips.
            phase.value = Phase.Ready
        }
        store.start()
    }

    private fun closeSession() {
        _env.value?.store?.stop()
        (_env.value?.local as? RoomLocalStore)?.close()
        _env.value = null
        profile.value = null
    }

    /** Demo mode: an in-memory server seeded with the Lisbon trip. Nothing is uploaded. */
    fun enterDemoMode() {
        scope.launch {
            val demo = InMemoryBackend()
            DemoData.seed(demo.server)
            val backend = demo.asBackend()
            closeSession()
            val local = MemoryLocalStore()
            val store = TripStore(local, SyncEngine(local, backend.trips, backend.ledger, AlwaysOnline), backend, AlwaysOnline, scope).apply { currentUserId = DemoData.DEMO_USER_ID }
            _env.value = AppEnvironment(backend, store, local, DemoData.DEMO_USER_ID)
            profile.value = backend.account.fetchProfile()
            store.reload()
            store.syncNow()
            phase.value = Phase.Ready
            store.start()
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
            runCatching { _env.value?.store?.wipeLocalData() }
            closeSession()
            if (!wasDemo) runCatching { supabase?.signOut() }
            phase.value = Phase.SignedOut
        }
    }

    /** Deletes the account server-side (Edge Function `delete-account`), then wipes this phone's cache. */
    suspend fun deleteAccount() {
        val env = _env.value ?: return
        env.backend.account.deleteAccount()
        runCatching { env.store.wipeLocalData() }
        closeSession()
        if (env.backend.kind != Backend.Kind.DEMO) runCatching { supabase?.signOut() }
        phase.value = Phase.SignedOut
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
