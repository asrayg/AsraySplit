package com.asray.asraysplit.features.trips

import android.content.Intent
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ExitToApp
import androidx.compose.material.icons.automirrored.filled.Notes
import androidx.compose.material.icons.filled.Archive
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.PersonAdd
import androidx.compose.material.icons.filled.TableChart
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import com.asray.asraysplit.app.LocalAppModel
import com.asray.asraysplit.app.LocalNav
import com.asray.asraysplit.app.LocalStore
import com.asray.asraysplit.app.Routes
import com.asray.asraysplit.core.model.MemberStatus
import com.asray.asraysplit.core.model.Participant
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.core.model.TripRole
import com.asray.asraysplit.core.money.Money
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.core.support.asAppError
import com.asray.asraysplit.data.TripStore
import com.asray.asraysplit.features.auth.IosTextField
import com.asray.asraysplit.ui.components.Avatar
import com.asray.asraysplit.ui.components.ErrorBanner
import com.asray.asraysplit.ui.components.FieldRow
import com.asray.asraysplit.ui.components.GroupedSection
import com.asray.asraysplit.ui.components.InlineField
import com.asray.asraysplit.ui.components.ListRow
import com.asray.asraysplit.ui.components.NavBar
import com.asray.asraysplit.ui.components.RowDivider
import com.asray.asraysplit.ui.components.Screen
import com.asray.asraysplit.ui.components.ToggleRow
import com.asray.asraysplit.ui.theme.IosType
import com.asray.asraysplit.ui.theme.Theme
import kotlinx.coroutines.launch
import java.io.File
import java.util.UUID

/** CSV export of a trip's expenses (iOS `TripExporter`), amounts as exact decimals. */
object TripExporter {
    /** CSV cell escaping; cells that a spreadsheet would run as a formula get a leading apostrophe. */
    fun escape(raw: String): String {
        val numeric = raw.matches(Regex("-?\\d+(\\.\\d+)?"))
        val value = if (!numeric && raw.isNotEmpty() && raw[0] in "=+-@\t\r") "'$raw" else raw
        return if (value.any { it == ',' || it == '"' || it == '\n' || it == '\r' }) "\"" + value.replace("\"", "\"\"") + "\"" else value
    }
    private fun csv(value: String) = escape(value)
    suspend fun csv(store: TripStore, trip: Trip): String {
        val rows = mutableListOf(listOf("Date", "Description", "Category", "Paid by", "Amount", "Currency", "Amount (${trip.baseCurrency.rawValue})", "Split", "Tags"))
        store.expenses(trip.id).reversed().forEach { (e, _) ->
            rows += listOf(e.spentAt.toString(), e.title, e.category.title, e.payments.joinToString("; ") { trip.nameOf(it.participantId) },
                e.original.decimalValue.toPlainString(), e.originalCurrency.rawValue, e.base.decimalValue.toPlainString(), e.splitMethod.name.lowercase(), e.tags.joinToString(" "))
        }
        return rows.joinToString("\n") { r -> r.joinToString(",") { csv(it) } }
    }

    suspend fun summary(store: TripStore, trip: Trip): String {
        val snapshot = store.balances(trip)
        val lines = mutableListOf("${trip.emoji} ${trip.name}")
        store.state.value.cachedTrip(trip.id)?.summary?.let { lines += "Spent: ${Money(it.totalSpentMinor, trip.baseCurrency).formatted()}" }
        snapshot.suggestions.forEach { lines += "${trip.nameOf(it.from)} → ${trip.nameOf(it.to)}: ${Money(it.amountMinor, trip.baseCurrency).formatted()}" }
        if (snapshot.suggestions.isEmpty()) lines += "Everyone is settled up."
        return lines.joinToString("\n")
    }
}

@Composable
fun TripSettingsScreen(tripId: UUID) {
    val app = LocalAppModel.current
    val store = LocalStore.current
    val nav = LocalNav.current
    val c = Theme.colors
    val context = LocalContext.current
    val state by store.state.collectAsState()
    val trip = state.trip(tripId) ?: return
    val scope = rememberCoroutineScope()
    var error by remember { mutableStateOf<AppError?>(null) }
    var muted by remember { mutableStateOf(false) }
    var newGuest by remember { mutableStateOf("") }
    var renaming by remember { mutableStateOf<Participant?>(null) }
    var confirmDelete by remember { mutableStateOf(false) }
    var confirmLeave by remember { mutableStateOf(false) }
    var leaveNeedsAck by remember { mutableStateOf(false) }
    val canAdmin = trip.canManage(TripRole.ADMIN)
    val isOwner = trip.myRole == TripRole.OWNER
    LaunchedEffect(state.version) { leaveNeedsAck = store.balances(trip).net(store.me(trip)?.id) != 0L }

    fun run(block: suspend () -> Unit) = scope.launch { try { block(); error = null } catch (t: Throwable) { error = t.asAppError } }

    fun share(text: String, file: Pair<String, String>? = null) {
        val intent = Intent(Intent.ACTION_SEND)
        if (file != null) {
            val dir = File(context.cacheDir, "exports").apply { mkdirs() }
            val f = File(dir, file.first).apply { writeText(file.second) }
            intent.type = "text/csv"
            intent.putExtra(Intent.EXTRA_STREAM, FileProvider.getUriForFile(context, context.packageName + ".files", f))
            intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        } else { intent.type = "text/plain"; intent.putExtra(Intent.EXTRA_TEXT, text) }
        context.startActivity(Intent.createChooser(intent, null))
    }

    fun role(p: Participant): String {
        val member = trip.members.firstOrNull { it.participantId == p.id && it.status == MemberStatus.ACTIVE }
        return when {
            member != null -> member.role.title + if (member.userId == store.currentUserId) " · You" else ""
            p.archivedAt != null -> "Removed"
            else -> "Guest"
        }
    }

    Screen {
        NavBar("Trip settings", onBack = { nav.popBackStack() })
        Column(Modifier.verticalScroll(rememberScrollState())) {
            error?.let { ErrorBanner(it, Modifier.padding(16.dp)) }
            GroupedSection {
                if (!trip.isArchived) { ListRow("Invite people", icon = Icons.Default.PersonAdd, titleColor = c.brand, onClick = { nav.navigate(Routes.invite(trip.id)) }) }
                if (canAdmin) { RowDivider(); ListRow("Edit trip details", icon = Icons.Default.Edit, titleColor = c.brand, onClick = { nav.navigate(Routes.editTrip(trip.id)) }) }
                // The leader's icon pick (iPhones switch to it; on Android it's shown here).
                val iconChoice = AppIconChoice.of(trip.appIcon)
                if (canAdmin || iconChoice != null) {
                    RowDivider()
                    ListRow("Everyone’s app icon", value = iconChoice?.title ?: "Off", chevron = canAdmin && !trip.isArchived,
                        trailing = iconChoice?.let { ch -> { AppIconPreview(ch, 28.dp) } },
                        onClick = if (canAdmin && !trip.isArchived) ({ nav.navigate(Routes.tripAppIcon(trip.id)) }) else null,
                        modifier = Modifier.testTag("tripAppIcon"))
                }
            }
            GroupedSection("People", footer = "Guests can be added without an account and claimed later when they join. Removed members lose access immediately; their past expenses keep their name.") {
                trip.participants.forEachIndexed { i, person ->
                    if (i > 0) RowDivider(62.dp)
                    var menu by remember { mutableStateOf(false) }
                    val member = trip.members.firstOrNull { it.participantId == person.id && it.status == MemberStatus.ACTIVE }
                    Box {
                        ListRow(person.displayName, subtitle = role(person), leading = { Avatar(person.displayName, 34.dp) }, onClick = { if (!trip.isArchived) menu = true })
                        DropdownMenu(menu, { menu = false }) {
                            if (person.isGuest || member?.userId == store.currentUserId || canAdmin) DropdownMenuItem({ Text("Rename") }, { menu = false; renaming = person })
                            if (member != null && canAdmin && member.userId != store.currentUserId && member.role != TripRole.OWNER) {
                                if (member.role == TripRole.MEMBER) DropdownMenuItem({ Text("Make admin") }, { menu = false; run { store.setRole(TripRole.ADMIN, member, trip) } })
                                if (member.role == TripRole.ADMIN) DropdownMenuItem({ Text("Make member") }, { menu = false; run { store.setRole(TripRole.MEMBER, member, trip) } })
                                if (isOwner) DropdownMenuItem({ Text("Transfer ownership") }, { menu = false; run { store.transferOwnership(trip, member) } })
                                DropdownMenuItem({ Text("Remove from trip", color = c.negative) }, { menu = false; run { store.removeMember(member, trip) } })
                            }
                        }
                    }
                }
                if (!trip.isArchived) {
                    RowDivider()
                    FieldRow {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            InlineField(newGuest, { newGuest = it }, "Add a traveler", Modifier.weight(1f))
                            Text("Add", style = IosType.body, color = if (newGuest.isBlank()) c.tertiaryLabel else c.brand,
                                modifier = Modifier.padding(start = 12.dp).clickable(enabled = newGuest.isNotBlank()) { val n = newGuest.trim(); newGuest = ""; run { store.addParticipant(trip, n) } })
                        }
                    }
                }
            }
            GroupedSection("Notifications") {
                ToggleRow("Mute this trip", muted) { v -> muted = v; run { store.backend.account.setTripMuted(trip.id, v) } }
            }
            GroupedSection("Export") {
                ListRow("Export CSV", icon = Icons.Default.TableChart, titleColor = c.brand, onClick = {
                    scope.launch { share("", "${trip.name.replace(Regex("[^A-Za-z0-9 ]"), "")}.csv" to TripExporter.csv(store, trip)) }
                })
                RowDivider()
                ListRow("Share summary", icon = Icons.AutoMirrored.Filled.Notes, titleColor = c.brand, onClick = { scope.launch { share(TripExporter.summary(store, trip)) } })
            }
            GroupedSection(footer = if (isOwner) "To leave a trip you own, transfer ownership to another member first." else null) {
                if (canAdmin) {
                    ListRow(if (trip.isArchived) "Unarchive trip" else "Archive trip", icon = Icons.Default.Archive, titleColor = c.brand, onClick = { run { store.setArchived(trip, !trip.isArchived) } })
                    RowDivider()
                }
                if (!isOwner || trip.activeMembers.size <= 1) {
                    ListRow("Leave trip", icon = Icons.AutoMirrored.Filled.ExitToApp, iconTint = c.negative, titleColor = c.negative, onClick = { confirmLeave = true })
                }
                if (isOwner) { RowDivider(); ListRow("Delete trip", icon = Icons.Default.Delete, iconTint = c.negative, titleColor = c.negative, onClick = { confirmDelete = true }) }
            }
        }
    }

    renaming?.let { person ->
        var text by remember(person) { mutableStateOf(person.displayName) }
        AlertDialog({ renaming = null }, title = { Text("Rename") }, text = { IosTextField(text, { text = it }, "Name") },
            confirmButton = { TextButton({ val n = text.trim(); renaming = null; if (n.isNotEmpty()) run { store.renameParticipant(person, n) } }) { Text("Save") } },
            dismissButton = { TextButton({ renaming = null }) { Text("Cancel") } })
    }
    if (confirmDelete) AlertDialog({ confirmDelete = false }, title = { Text("Delete ${trip.name}?") },
        text = { Text("All expenses, payments and receipts are permanently deleted for every member. This can’t be undone.") },
        confirmButton = { TextButton({ confirmDelete = false; run { store.deleteTrip(trip); nav.popBackStack(Routes.TRIPS, false) } }) { Text("Delete for everyone", color = c.negative) } },
        dismissButton = { TextButton({ confirmDelete = false }) { Text("Cancel") } })
    if (confirmLeave) AlertDialog({ confirmLeave = false }, title = { Text("Leave ${trip.name}?") },
        text = { Text(if (leaveNeedsAck) "You still have an unsettled balance. Others will keep seeing it under your name." else "You’ll lose access to this trip. Your past expenses stay in the ledger.") },
        confirmButton = { TextButton({ confirmLeave = false; run { store.leaveTrip(trip, leaveNeedsAck); nav.popBackStack(Routes.TRIPS, false) } }) {
            Text(if (leaveNeedsAck) "Leave with unsettled balance" else "Leave", color = c.negative) } },
        dismissButton = { TextButton({ confirmLeave = false }) { Text("Cancel") } })
}

