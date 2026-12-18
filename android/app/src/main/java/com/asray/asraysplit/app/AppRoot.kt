package com.asray.asraysplit.app

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CalendarMonth
import androidx.compose.material.icons.filled.Forum
import androidx.compose.material.icons.filled.Map
import androidx.compose.material.icons.filled.MonetizationOn
import androidx.compose.material.icons.filled.PhotoLibrary
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import com.asray.asraysplit.features.auth.ProfileSetupScreen
import com.asray.asraysplit.features.auth.SignInScreen
import com.asray.asraysplit.features.chat.ChatTab
import com.asray.asraysplit.features.map.MapTab
import com.asray.asraysplit.features.money.ActivityScreen
import com.asray.asraysplit.features.money.BalancesScreen
import com.asray.asraysplit.features.money.ExpenseDetailScreen
import com.asray.asraysplit.features.money.ExpenseEditorScreen
import com.asray.asraysplit.features.money.InsightsScreen
import com.asray.asraysplit.features.money.MoneyTab
import com.asray.asraysplit.features.money.ReceiptsScreen
import com.asray.asraysplit.features.money.SettleUpScreen
import com.asray.asraysplit.features.money.SyncIssuesScreen
import com.asray.asraysplit.features.photos.PhotosTab
import com.asray.asraysplit.features.plan.PlanTab
import com.asray.asraysplit.features.scan.ScanReceiptScreen
import com.asray.asraysplit.features.settings.SettingsScreen
import com.asray.asraysplit.features.trips.InviteScreen
import com.asray.asraysplit.features.trips.JoinTripScreen
import com.asray.asraysplit.features.trips.TripEditorScreen
import com.asray.asraysplit.features.trips.TripSettingsScreen
import com.asray.asraysplit.features.trips.TripsHomeScreen
import com.asray.asraysplit.ui.components.EmptyState
import com.asray.asraysplit.ui.components.NavBar
import com.asray.asraysplit.ui.components.Screen
import com.asray.asraysplit.ui.components.ToastHost
import com.asray.asraysplit.ui.theme.AsraySplitTheme
import com.asray.asraysplit.ui.theme.IosType
import com.asray.asraysplit.ui.theme.Theme
import kotlinx.coroutines.launch
import java.util.UUID

@Composable
fun AppRoot(app: AppModel) {
    val appearance by app.appearance.collectAsState()
    AsraySplitTheme(appearance) {
        val phase by app.phase.collectAsState()
        val env by app.env.collectAsState()
        val toast by app.toast.collectAsState()
        val error by app.presentedError.collectAsState()
        CompositionLocalProvider(LocalAppModel provides app) {
            Box(Modifier.fillMaxSize().background(Theme.colors.canvas)) {
                Box(Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding()) {
                    when (phase) {
                        AppModel.Phase.Loading -> CircularProgressIndicator(Modifier.align(Alignment.Center), color = Theme.colors.brand)
                        AppModel.Phase.SignedOut -> SignInScreen(app)
                        AppModel.Phase.NeedsProfile -> ProfileSetupScreen(app)
                        AppModel.Phase.Ready -> env?.let { e -> CompositionLocalProvider(LocalStore provides e.store, LocalEnv provides e) { MainNav(app) } }
                    }
                }
                ToastHost(toast, onUndo = {
                    val undo = toast?.undo
                    app.toast.value = null
                    if (undo != null) app.scope.launch { runCatching { undo() } }
                }, Modifier.align(Alignment.BottomCenter).navigationBarsPadding().padding(bottom = 64.dp))
            }
            error?.let { e ->
                AlertDialog({ app.presentedError.value = null }, title = { Text(e.title) }, text = { Text(e.userMessage) },
                    confirmButton = { TextButton({ app.presentedError.value = null }) { Text("OK") } })
            }
        }
    }
}

private fun uuid(value: String?): UUID? = value?.takeIf { it.isNotBlank() }?.let { runCatching { UUID.fromString(it) }.getOrNull() }

@Composable
private fun MainNav(app: AppModel) {
    val nav = rememberNavController()
    val pendingJoin by app.pendingJoin.collectAsState()
    LaunchedEffect(pendingJoin) {
        pendingJoin?.let { app.pendingJoin.value = null; nav.navigate(Routes.join(it)) }
    }
    // Widget tap: open that trip on top of the trip list.
    val pendingTrip by app.pendingTrip.collectAsState()
    LaunchedEffect(pendingTrip) {
        pendingTrip?.let { id ->
            app.pendingTrip.value = null
            nav.navigate(Routes.trip(id)) { popUpTo(Routes.TRIPS) }
        }
    }
    CompositionLocalProvider(LocalNav provides nav) {
        NavHost(nav, startDestination = Routes.TRIPS) {
            composable(Routes.TRIPS) { TripsHomeScreen() }
            composable(Routes.TRIP, arguments = listOf(navArgument("tab") { type = NavType.StringType; nullable = true; defaultValue = null })) { entry ->
                uuid(entry.arguments?.getString("tripId"))?.let { TripShell(it, entry.arguments?.getString("tab")) }
            }
            composable(Routes.NEW_TRIP) { TripEditorScreen(null) }
            composable(Routes.EDIT_TRIP) { e -> uuid(e.arguments?.getString("tripId"))?.let { TripEditorScreen(it) } }
            composable(Routes.ADD_EXPENSE, arguments = listOf(navArgument("scan") { type = NavType.StringType; nullable = true; defaultValue = null })) { e ->
                uuid(e.arguments?.getString("tripId"))?.let { ExpenseEditorScreen(it, null, usePrefill = e.arguments?.getString("scan") != null) }
            }
            composable(Routes.EDIT_EXPENSE) { e -> ExpenseEditorScreen(uuid(e.arguments?.getString("tripId"))!!, uuid(e.arguments?.getString("expenseId"))) }
            composable(Routes.DUPLICATE_EXPENSE) { e -> ExpenseEditorScreen(uuid(e.arguments?.getString("tripId"))!!, null, duplicateOf = uuid(e.arguments?.getString("expenseId"))) }
            composable(Routes.EXPENSE) { e -> ExpenseDetailScreen(uuid(e.arguments?.getString("tripId"))!!, uuid(e.arguments?.getString("expenseId"))!!) }
            composable(Routes.BALANCES) { e -> BalancesScreen(uuid(e.arguments?.getString("tripId"))!!) }
            composable(Routes.SETTLE, arguments = listOf(
                navArgument("from") { type = NavType.StringType; nullable = true; defaultValue = null },
                navArgument("to") { type = NavType.StringType; nullable = true; defaultValue = null },
                navArgument("amount") { type = NavType.StringType; nullable = true; defaultValue = null },
            )) { e ->
                SettleUpScreen(uuid(e.arguments?.getString("tripId"))!!, uuid(e.arguments?.getString("from")), uuid(e.arguments?.getString("to")), e.arguments?.getString("amount")?.toLongOrNull())
            }
            composable(Routes.SETTLE_BATCH) { e -> com.asray.asraysplit.features.money.BatchPaymentsScreen(uuid(e.arguments?.getString("tripId"))!!) }
            composable(Routes.ACTIVITY) { e -> ActivityScreen(uuid(e.arguments?.getString("tripId"))!!) }
            composable(Routes.RECEIPTS) { e -> ReceiptsScreen(uuid(e.arguments?.getString("tripId"))!!) }
            composable(Routes.INSIGHTS) { e -> InsightsScreen(uuid(e.arguments?.getString("tripId"))!!) }
            composable(Routes.TRIP_SETTINGS) { e -> TripSettingsScreen(uuid(e.arguments?.getString("tripId"))!!) }
            composable(Routes.INVITE) { e -> InviteScreen(uuid(e.arguments?.getString("tripId"))!!) }
            composable(Routes.JOIN) { e -> JoinTripScreen(e.arguments?.getString("secret") ?: "") }
            composable(Routes.ALARMS) { e -> com.asray.asraysplit.features.alarms.TripAlarmsScreen(uuid(e.arguments?.getString("tripId"))!!) }
            composable(Routes.TRIP_APP_ICON) { e -> com.asray.asraysplit.features.trips.TripAppIconScreen(uuid(e.arguments?.getString("tripId"))!!) }
            composable(Routes.SETTINGS) { SettingsScreen() }
            composable(Routes.SYNC_ISSUES) { SyncIssuesScreen() }
            composable(Routes.SCAN, arguments = listOf(navArgument("tripId") { type = NavType.StringType; nullable = true; defaultValue = null })) { e ->
                ScanReceiptScreen(uuid(e.arguments?.getString("tripId")))
            }
        }
    }
}

enum class TripTab(val key: String, val title: String, val icon: ImageVector) {
    MONEY("money", "Money", Icons.Default.MonetizationOn),
    CHAT("chat", "Chat", Icons.Default.Forum),
    PHOTOS("photos", "Photos", Icons.Default.PhotoLibrary),
    PLAN("plan", "Plan", Icons.Default.CalendarMonth),
    MAP("map", "Map", Icons.Default.Map),
}

/** A trip opens into five tabs, like the iOS app's TabView: Money, Chat, Photos, Plan, Map. */
@Composable
fun TripShell(tripId: UUID, initialTab: String?) {
    val store = LocalStore.current
    val nav = LocalNav.current
    val c = Theme.colors
    val state by store.state.collectAsState()
    var tab by rememberSaveable { mutableStateOfTab(initialTab) }
    val trip = state.trip(tripId)
    LaunchedEffect(tripId) { store.refresh(tripId) }
    Screen {
        if (trip == null) {
            NavBar("", onBack = { nav.popBackStack() }, backLabel = "Trips")
            EmptyState("Trip unavailable", Icons.Default.Map, "It may have been deleted, or you were removed.")
            return@Screen
        }
        val back = { nav.popBackStack(); Unit }
        Box(Modifier.weight(1f)) {
            when (TripTab.entries.first { it.key == tab }) {
                TripTab.MONEY -> MoneyTab(trip, back)
                TripTab.CHAT -> ChatTab(trip, back)
                TripTab.PHOTOS -> PhotosTab(trip, back)
                TripTab.PLAN -> PlanTab(trip, back)
                TripTab.MAP -> MapTab(trip, back)
            }
        }
        HorizontalDivider(thickness = 0.5.dp, color = c.separator)
        Row(Modifier.fillMaxWidth().background(c.surface).padding(top = 6.dp, bottom = 4.dp), horizontalArrangement = Arrangement.SpaceAround) {
            TripTab.entries.forEach { t ->
                val selected = t.key == tab
                Column(Modifier.weight(1f).clickable { tab = t.key }.testTag("tab-${t.key}"), horizontalAlignment = Alignment.CenterHorizontally) {
                    Icon(t.icon, t.title, tint = if (selected) c.brand else c.secondaryLabel, modifier = Modifier.size(26.dp))
                    Text(t.title, style = IosType.caption2, color = if (selected) c.brand else c.secondaryLabel)
                }
            }
        }
    }
}

private fun mutableStateOfTab(initial: String?) = androidx.compose.runtime.mutableStateOf(TripTab.entries.firstOrNull { it.key == initial }?.key ?: TripTab.MONEY.key)
