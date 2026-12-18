package com.asray.asraysplit.features.trips

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.RadioButtonUnchecked
import androidx.compose.material.icons.filled.Verified
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.asray.asraysplit.app.LocalNav
import com.asray.asraysplit.app.LocalStore
import com.asray.asraysplit.app.Routes
import com.asray.asraysplit.core.model.InvitePreview
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.core.support.asAppError
import com.asray.asraysplit.ui.components.Avatar
import com.asray.asraysplit.ui.components.Dates
import com.asray.asraysplit.ui.components.ErrorBanner
import com.asray.asraysplit.ui.components.GroupedSection
import com.asray.asraysplit.ui.components.ListRow
import com.asray.asraysplit.ui.components.NavBar
import com.asray.asraysplit.ui.components.PrimaryButton
import com.asray.asraysplit.ui.components.RowDivider
import com.asray.asraysplit.ui.components.Screen
import com.asray.asraysplit.ui.components.SecondaryButton
import com.asray.asraysplit.ui.components.TripIconView
import com.asray.asraysplit.ui.theme.IosType
import com.asray.asraysplit.ui.theme.Theme
import kotlinx.coroutines.launch
import java.util.UUID

@Composable
fun JoinTripScreen(secret: String) {
    val store = LocalStore.current
    val nav = LocalNav.current
    val c = Theme.colors
    var preview by remember { mutableStateOf<InvitePreview?>(null) }
    var error by remember { mutableStateOf<AppError?>(null) }
    var claim by remember { mutableStateOf<UUID?>(null) }
    var joining by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(secret) {
        try { preview = store.backend.trips.previewInvite(secret) } catch (t: Throwable) { error = t.asAppError }
    }
    fun open(id: UUID) { nav.popBackStack(); nav.navigate(Routes.trip(id)) }

    Screen {
        NavBar("Join trip", onBack = { nav.popBackStack() }, backLabel = "Cancel")
        Column(Modifier.verticalScroll(rememberScrollState()).padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
            val p = preview
            when {
                error != null -> {
                    ErrorBanner(error!!)
                    SecondaryButton("Close", Modifier.fillMaxWidth()) { nav.popBackStack() }
                }
                p == null -> CircularProgressIndicator(color = c.brand)
                else -> {
                    TripIconView(p.emoji, null, 88.dp)
                    Text(p.name, style = IosType.title1, color = c.label, textAlign = TextAlign.Center)
                    p.invitedBy?.let { Text("Invited by $it", style = IosType.body, color = c.secondaryLabel) }
                    Text("${p.memberCount} member(s) · ${p.baseCurrency.rawValue}", style = IosType.subheadline, color = c.secondaryLabel)
                    Dates.range(p.startDate, p.endDate)?.let { Text(it, style = IosType.subheadline, color = c.secondaryLabel) }
                    if (p.alreadyMember) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            Icon(Icons.Default.Verified, null, tint = c.brand); Text("You’re already in this trip", color = c.brand)
                        }
                        PrimaryButton("Open trip") { open(p.tripId) }
                    } else {
                        if (p.claimableParticipants.isNotEmpty() && p.reservedParticipantId == null) {
                            Column(Modifier.fillMaxWidth()) {
                                Text("Are you one of these travelers?", style = IosType.headline, color = c.label)
                                Text("Pick your name so expenses already recorded for you count toward your balance.", style = IosType.footnote, color = c.secondaryLabel, modifier = Modifier.padding(bottom = 8.dp))
                                GroupedSection(modifier = Modifier.padding(horizontal = 0.dp)) {
                                    p.claimableParticipants.forEach { person ->
                                        ListRow(person.displayName, leading = { Avatar(person.displayName, 30.dp) }, onClick = { claim = person.id }, trailing = {
                                            Icon(if (claim == person.id) Icons.Default.CheckCircle else Icons.Default.RadioButtonUnchecked, null, tint = if (claim == person.id) c.brand else c.tertiaryLabel)
                                        })
                                        RowDivider(58.dp)
                                    }
                                    ListRow("I’m someone new", onClick = { claim = null }, trailing = {
                                        Icon(if (claim == null) Icons.Default.CheckCircle else Icons.Default.RadioButtonUnchecked, null, tint = if (claim == null) c.brand else c.tertiaryLabel)
                                    })
                                }
                            }
                        }
                        PrimaryButton(if (joining) "Joining…" else "Join ${p.name}", enabled = !joining && !p.exhausted) {
                            scope.launch {
                                joining = true
                                try { open(store.acceptInvite(secret, claim).id) } catch (t: Throwable) { error = t.asAppError }
                                joining = false
                            }
                        }
                        Text("Members can see the trip’s expenses, receipts and balances.", style = IosType.footnote, color = c.secondaryLabel, textAlign = TextAlign.Center)
                    }
                }
            }
        }
    }
}
