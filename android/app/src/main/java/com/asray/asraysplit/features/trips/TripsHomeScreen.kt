package com.asray.asraysplit.features.trips

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.AddCircle
import androidx.compose.material.icons.filled.CloudOff
import androidx.compose.material.icons.filled.DocumentScanner
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Luggage
import androidx.compose.material.icons.filled.PersonAdd
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.asray.asraysplit.app.DeepLinks
import com.asray.asraysplit.app.LocalAppModel
import com.asray.asraysplit.app.LocalNav
import com.asray.asraysplit.app.LocalStore
import com.asray.asraysplit.app.Routes
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.features.auth.IosTextField
import com.asray.asraysplit.ui.components.Avatar
import com.asray.asraysplit.ui.components.BalanceText
import com.asray.asraysplit.ui.components.Dates
import com.asray.asraysplit.ui.components.ErrorBanner
import com.asray.asraysplit.ui.components.ListRow
import com.asray.asraysplit.ui.components.PrimaryButton
import com.asray.asraysplit.ui.components.RowDivider
import com.asray.asraysplit.ui.components.Screen
import com.asray.asraysplit.ui.components.SecondaryButton
import com.asray.asraysplit.ui.components.Toast
import com.asray.asraysplit.ui.components.TripIconView
import com.asray.asraysplit.ui.theme.IosType
import com.asray.asraysplit.ui.theme.Theme
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TripsHomeScreen() {
    val app = LocalAppModel.current
    val store = LocalStore.current
    val nav = LocalNav.current
    val c = Theme.colors
    val state by store.state.collectAsState()
    val profile by app.profile.collectAsState()
    val scope = rememberCoroutineScope()
    var menu by remember { mutableStateOf(false) }
    var showJoin by remember { mutableStateOf(false) }
    var showArchived by remember { mutableStateOf(false) }

    Screen {
        Box(Modifier.fillMaxWidth().height(44.dp).padding(horizontal = 12.dp)) {
            Box(Modifier.align(Alignment.CenterStart).clip(CircleShape).clickable { nav.navigate(Routes.SETTINGS) }.testTag("settingsButton")) {
                Avatar(profile?.displayName ?: "?", 30.dp)
            }
            Box(Modifier.align(Alignment.CenterEnd)) {
                Icon(Icons.Default.AddCircle, "Add", tint = c.brand, modifier = Modifier.size(30.dp).clip(CircleShape).clickable { menu = true }.testTag("addMenu"))
                DropdownMenu(menu, { menu = false }) {
                    DropdownMenuItem({ Text("New trip") }, { menu = false; nav.navigate(Routes.NEW_TRIP) }, leadingIcon = { Icon(Icons.Default.Add, null) })
                    DropdownMenuItem({ Text("Join with code") }, { menu = false; showJoin = true }, leadingIcon = { Icon(Icons.Default.PersonAdd, null) })
                    DropdownMenuItem({ Text("Scan receipt") }, { menu = false; nav.navigate(Routes.scan(null)) }, leadingIcon = { Icon(Icons.Default.DocumentScanner, null) })
                }
            }
        }
        PullToRefreshBox(state.isRefreshing, { scope.launch { store.syncNow() } }, Modifier.weight(1f)) {
            LazyColumn(Modifier.fillMaxWidth()) {
                item { Text("Trips", style = IosType.largeTitle, color = c.label, modifier = Modifier.padding(start = 16.dp, bottom = 8.dp)) }
                if (!state.isOnline) item { ErrorBanner(AppError.Offline, Modifier.padding(horizontal = 16.dp, vertical = 4.dp)) }
                else state.lastSyncError?.takeIf { it !is AppError.Offline }?.let { error ->
                    item { ErrorBanner(error, Modifier.padding(horizontal = 16.dp, vertical = 4.dp)) { scope.launch { store.syncNow() } } }
                }
                if (state.problemOperations.isNotEmpty()) item {
                    Column(Modifier.padding(16.dp).clip(androidx.compose.foundation.shape.RoundedCornerShape(10.dp)).background(c.surface)) {
                        ListRow("${state.problemOperations.size} change(s) need attention", icon = Icons.Default.CloudOff, iconTint = c.warning, titleColor = c.warning, chevron = true,
                            onClick = { nav.navigate(Routes.SYNC_ISSUES) })
                    }
                }
                if (state.loaded && state.trips.isEmpty()) item {
                    Column(Modifier.fillMaxWidth().padding(horizontal = 32.dp, vertical = 24.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(14.dp)) {
                        Icon(Icons.Default.Luggage, null, tint = c.brand, modifier = Modifier.size(44.dp))
                        Text("No trips yet", style = IosType.title3.copy(fontWeight = FontWeight.Bold), color = c.label)
                        Text("Create a trip, then invite friends with a link, QR code or short code.", style = IosType.body, color = c.secondaryLabel, textAlign = TextAlign.Center)
                        PrimaryButton("Create a trip") { nav.navigate(Routes.NEW_TRIP) }
                        SecondaryButton("Join with a code", Modifier.fillMaxWidth()) { showJoin = true }
                    }
                } else if (state.activeTrips.isNotEmpty()) item {
                    TripList(state.activeTrips)
                }
                if (state.archivedTrips.isNotEmpty()) item {
                    Column(Modifier.padding(16.dp).clip(androidx.compose.foundation.shape.RoundedCornerShape(10.dp)).background(c.surface)) {
                        ListRow("Archived (${state.archivedTrips.size})", onClick = { showArchived = !showArchived }, trailing = {
                            Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, tint = c.brand, modifier = Modifier.rotate(if (showArchived) 90f else 0f))
                        })
                        if (showArchived) state.archivedTrips.forEach { RowDivider(); TripRow(it) }
                    }
                }
                item { Spacer(Modifier.height(40.dp)) }
            }
        }
    }
    if (showJoin) JoinCodeDialog(onDismiss = { showJoin = false }) { entry ->
        showJoin = false
        val secret = DeepLinks.inviteSecret(entry)
        if (secret != null) nav.navigate(Routes.join(secret)) else app.show(Toast("That code doesn’t look right.", Toast.Style.WARNING))
    }
}

@Composable
private fun TripList(trips: List<Trip>) {
    val c = Theme.colors
    Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp).clip(androidx.compose.foundation.shape.RoundedCornerShape(10.dp)).background(c.surface)) {
        trips.forEachIndexed { i, trip -> if (i > 0) RowDivider(82.dp); TripRow(trip) }
    }
}

@Composable
fun TripRow(trip: Trip) {
    val store = LocalStore.current
    val nav = LocalNav.current
    val c = Theme.colors
    val state by store.state.collectAsState()
    var net by remember { mutableLongStateOf(0L) }
    LaunchedEffect(state.version, trip.id) { net = store.balances(trip).net(store.me(trip)?.id) }
    val subtitle = listOfNotNull("${trip.activeParticipants.size} people", Dates.range(trip.startDate, trip.endDate), "Archived".takeIf { trip.isArchived }).joinToString(" · ")
    Row(Modifier.fillMaxWidth().clickable { nav.navigate(Routes.trip(trip.id)) }.padding(horizontal = 16.dp, vertical = 10.dp).testTag("trip-${trip.name}"),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
        TripIconView(trip, 52.dp)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(trip.name, style = IosType.headline, color = c.label)
            Text(subtitle, style = IosType.caption, color = c.secondaryLabel)
        }
        Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(if (net > 0) "you’re owed" else if (net < 0) "you owe" else "settled", style = IosType.caption2, color = c.secondaryLabel)
            if (net != 0L) BalanceText(net, trip.baseCurrency, IosType.subheadline.copy(fontWeight = FontWeight.Bold))
        }
        Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, tint = c.tertiaryLabel, modifier = Modifier.size(20.dp))
    }
}

@Composable
fun JoinCodeDialog(onDismiss: () -> Unit, onContinue: (String) -> Unit) {
    var code by remember { mutableStateOf("") }
    AlertDialog(onDismiss, title = { Text("Join a trip") }, text = {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text("Enter the 8-character code, or paste the invite link a trip member shared with you.")
            IosTextField(code, { code = it }, "Code or invite link", Modifier.testTag("joinCodeField"))
        }
    }, confirmButton = { TextButton({ onContinue(code.trim()) }) { Text("Continue") } }, dismissButton = { TextButton(onDismiss) { Text("Cancel") } })
}
