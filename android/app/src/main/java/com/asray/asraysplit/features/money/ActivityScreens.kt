package com.asray.asraysplit.features.money

import android.content.Intent
import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.CompareArrows
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.DocumentScanner
import androidx.compose.material.icons.filled.Group
import androidx.compose.material.icons.filled.Lightbulb
import androidx.compose.material.icons.filled.Luggage
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material.icons.filled.PieChart
import androidx.compose.material.icons.filled.Receipt
import androidx.compose.material.icons.filled.Schedule
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.core.content.FileProvider
import com.asray.asraysplit.app.LocalAppModel
import com.asray.asraysplit.app.LocalNav
import com.asray.asraysplit.app.LocalStore
import com.asray.asraysplit.core.model.ActivityEvent
import com.asray.asraysplit.core.model.Receipt
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.core.model.UserID
import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.core.money.Money
import com.asray.asraysplit.core.model.TripSummary
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.core.support.asAppError
import com.asray.asraysplit.ui.components.Dates
import com.asray.asraysplit.ui.components.EmptyState
import com.asray.asraysplit.ui.components.ErrorBanner
import com.asray.asraysplit.ui.components.GroupedSection
import com.asray.asraysplit.ui.components.ListRow
import com.asray.asraysplit.ui.components.NavBar
import com.asray.asraysplit.ui.components.RowDivider
import com.asray.asraysplit.ui.components.Screen
import com.asray.asraysplit.ui.components.Toast
import com.asray.asraysplit.ui.theme.IosType
import com.asray.asraysplit.ui.theme.Theme
import kotlinx.coroutines.launch
import java.io.File
import java.time.Instant
import java.time.LocalDate
import java.time.temporal.ChronoUnit
import java.util.UUID
import kotlin.math.roundToInt

object ActivityText {
    fun icon(kind: String) = when {
        kind.startsWith("expense_deleted") -> Icons.Default.Delete
        kind.startsWith("expense") -> Icons.Default.Receipt
        kind.startsWith("settlement") -> Icons.AutoMirrored.Filled.CompareArrows
        kind.startsWith("member") || kind.startsWith("participant") || kind == "ownership_transferred" -> Icons.Default.Group
        kind.startsWith("receipt") -> Icons.Default.DocumentScanner
        else -> Icons.Default.Luggage
    }

    /** Human-readable, explainable activity line. Activity data keys are snake_case, exactly as stored. */
    fun describe(event: ActivityEvent, trip: Trip?, me: UserID?): String {
        val actor = when {
            event.actorId == null -> "Someone"
            event.actorId == me -> "You"
            else -> trip?.participantForUser(event.actorId)?.displayName ?: "A member"
        }
        val title = event.string("description") ?: ""
        val amount = run {
            val minor = event.long("amount_minor") ?: return@run ""
            val code = event.string("currency")?.let { runCatching { CurrencyCode.of(it) }.getOrNull() } ?: return@run ""
            Money(minor, code).formatted()
        }
        fun person(key: String) = event.string(key)?.let { runCatching { UUID.fromString(it) }.getOrNull() }?.let { trip?.nameOf(it) ?: "" } ?: ""
        return when (event.kind) {
            "trip_created" -> "$actor created the trip"
            "trip_updated" -> "$actor updated trip details"
            "trip_archived" -> "$actor archived the trip"
            "trip_unarchived" -> "$actor unarchived the trip"
            "member_joined" -> "$actor joined"
            "member_left" -> "$actor left the trip"
            "member_removed" -> "$actor removed a member"
            "member_role_changed" -> "$actor changed a member’s role"
            "ownership_transferred" -> "Trip ownership was transferred"
            "participant_added" -> "$actor added ${event.string("name") ?: "a traveler"}"
            "participant_renamed" -> "$actor renamed a traveler"
            "expense_created" -> "$actor added “$title” $amount"
            "expense_updated" -> "$actor edited “$title” $amount"
            "expense_deleted" -> "$actor deleted “$title” $amount"
            "expense_restored" -> "$actor restored “$title”"
            "settlement_recorded" -> "$actor recorded ${person("from_participant_id")} paying ${person("to_participant_id")} $amount"
            "settlement_deleted" -> "$actor deleted a payment"
            "receipt_scanned" -> "A receipt scan finished"
            "receipt_scan_failed" -> "A receipt scan failed"
            else -> event.kind.replace('_', ' ')
        }.trim()
    }
}

@Composable
fun ActivityScreen(tripId: UUID) {
    val store = LocalStore.current
    val nav = LocalNav.current
    val c = Theme.colors
    val state by store.state.collectAsState()
    var events by remember { mutableStateOf<List<ActivityEvent>>(emptyList()) }
    var refreshing by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(state.version) { events = store.activity(tripId) }
    Screen {
        NavBar("Activity", onBack = { nav.popBackStack() })
        PullToRefreshBox(refreshing, { scope.launch { refreshing = true; store.refresh(tripId); refreshing = false } }, Modifier.weight(1f)) {
            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
                if (events.isEmpty()) EmptyState("No activity yet", Icons.Default.Schedule)
                else GroupedSection {
                    events.forEachIndexed { i, event ->
                        if (i > 0) RowDivider(52.dp)
                        Row(Modifier.padding(16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            Icon(ActivityText.icon(event.kind), null, tint = c.brand, modifier = Modifier.width(24.dp))
                            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                Text(ActivityText.describe(event, state.trip(tripId), store.currentUserId), style = IosType.subheadline, color = c.label)
                                Text(Dates.relative(event.createdAt), style = IosType.caption, color = c.secondaryLabel)
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
fun ReceiptsScreen(tripId: UUID) {
    val app = LocalAppModel.current
    val store = LocalStore.current
    val nav = LocalNav.current
    var receipts by remember { mutableStateOf<List<Receipt>>(emptyList()) }
    var error by remember { mutableStateOf<AppError?>(null) }
    var loading by remember { mutableStateOf(true) }
    var reload by remember { mutableIntStateOf(0) }
    LaunchedEffect(reload) {
        loading = true
        try { receipts = store.backend.receipts.fetchReceipts(tripId); error = null } catch (t: Throwable) { error = t.asAppError }
        loading = false
    }
    Screen {
        NavBar("Receipts", onBack = { nav.popBackStack() })
        Column(Modifier.verticalScroll(rememberScrollState())) {
            error?.let { ErrorBanner(it, Modifier.padding(16.dp)) { reload++ } }
            if (receipts.isEmpty() && !loading && error == null) EmptyState("No receipts", Icons.Default.Receipt)
            if (receipts.isNotEmpty()) GroupedSection {
                receipts.forEachIndexed { i, r ->
                    if (i > 0) RowDivider(76.dp)
                    ReceiptThumbnailRow(r) { reload++ }
                }
            }
        }
    }
}

/** Shows one private receipt (downloaded with the user's session), with view/share/delete. */
@Composable
fun ReceiptThumbnailRow(receipt: Receipt, onDeleted: () -> Unit) {
    val app = LocalAppModel.current
    val store = LocalStore.current
    val c = Theme.colors
    val context = LocalContext.current
    var bytes by remember { mutableStateOf<ByteArray?>(null) }
    var image by remember { mutableStateOf<ImageBitmap?>(null) }
    var menu by remember { mutableStateOf(false) }
    var full by remember { mutableStateOf(false) }
    var confirm by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(receipt.id) {
        runCatching { store.backend.receipts.downloadReceipt(receipt) }.getOrNull()?.let { data ->
            bytes = data; image = BitmapFactory.decodeByteArray(data, 0, data.size)?.asImageBitmap()
        }
    }
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Box(Modifier.size(48.dp, 60.dp).clip(RoundedCornerShape(8.dp)).background(c.surfaceRaised).clickable { if (image != null) full = true }, contentAlignment = Alignment.Center) {
            image?.let { Image(it, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) } ?: Icon(Icons.Default.Receipt, null, tint = c.secondaryLabel)
        }
        Column(Modifier.weight(1f)) {
            Text(Dates.dateTime(receipt.createdAt), style = IosType.subheadline, color = c.label)
            Text(if (receipt.expenseId == null) "Not attached to an expense" else "Attached", style = IosType.caption, color = c.secondaryLabel)
        }
        Box {
            Icon(Icons.Default.MoreHoriz, "More", tint = c.brand, modifier = Modifier.clickable { menu = true })
            DropdownMenu(menu, { menu = false }) {
                DropdownMenuItem({ Text("View") }, { menu = false; full = true }, enabled = image != null)
                DropdownMenuItem({ Text("Save or share") }, {
                    menu = false
                    bytes?.let { data ->
                        val dir = File(context.cacheDir, "exports").apply { mkdirs() }
                        val f = File(dir, "receipt-${receipt.id.toString().take(8)}.jpg").apply { writeBytes(data) }
                        context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).apply {
                            type = "image/jpeg"; putExtra(Intent.EXTRA_STREAM, FileProvider.getUriForFile(context, context.packageName + ".files", f)); addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }, null))
                    }
                }, enabled = bytes != null)
                DropdownMenuItem({ Text("Delete image", color = c.negative) }, { menu = false; confirm = true })
            }
        }
    }
    if (full) image?.let { img -> Dialog({ full = false }) { Image(img, "Receipt", Modifier.fillMaxWidth().clickable { full = false }, contentScale = ContentScale.Fit) } }
    if (confirm) AlertDialog({ confirm = false }, title = { Text("Delete this receipt image?") },
        text = { Text("The expense stays; only the stored image is removed for everyone.") },
        confirmButton = { TextButton({
            confirm = false
            scope.launch { try { store.backend.receipts.deleteReceipt(receipt); onDeleted(); app.show(Toast("Receipt deleted")) } catch (t: Throwable) { app.report(t.asAppError) } }
        }) { Text("Delete", color = c.negative) } },
        dismissButton = { TextButton({ confirm = false }) { Text("Cancel") } })
}

/** Explainable insights computed from the trip's own facts (server summary). No generated advice. */
object TripInsights {
    data class Insight(val id: String, val text: String)

    fun make(summary: TripSummary, trip: Trip, now: LocalDate = LocalDate.now()): List<Insight> {
        if (summary.expenseCount <= 0) return emptyList()
        val out = mutableListOf<Insight>()
        fun money(minor: Long) = Money(minor, summary.baseCurrency).formatted()
        summary.byCategory.firstOrNull()?.takeIf { summary.totalSpentMinor > 0 }?.let { top ->
            val share = (top.totalMinor.toDouble() / summary.totalSpentMinor * 100).roundToInt()
            out += Insight("top-category", "${top.category.title} is the biggest category: ${money(top.totalMinor)}, $share% of all spending.")
        }
        if (summary.byDay.isNotEmpty()) {
            val average = summary.totalSpentMinor / summary.byDay.size
            out += Insight("daily", "Average of ${money(average)} per day with spending, over ${summary.byDay.size} day(s).")
            if (summary.byDay.size > 1) summary.byDay.maxByOrNull { it.totalMinor }?.let { peak ->
                out += Insight("peak", "Highest day: ${Dates.abbreviated(peak.day)} at ${money(peak.totalMinor)}.")
            }
        }
        summary.budgetMinor?.takeIf { it > 0 }?.let { budget ->
            val remaining = budget - summary.totalSpentMinor
            val end = trip.endDate
            out += when {
                remaining < 0 -> Insight("budget", "Over budget by ${money(-remaining)}.")
                end != null && end.isAfter(now) -> {
                    val days = maxOf(1L, ChronoUnit.DAYS.between(now, end))
                    Insight("budget", "${money(remaining)} left in the budget — about ${money(remaining / days)} per remaining day.")
                }
                else -> Insight("budget", "Finished ${money(remaining)} under budget.")
            }
        }
        summary.byParticipant.maxByOrNull { it.paidMinor }?.takeIf { it.paidMinor > 0 }?.let {
            out += Insight("payer", "${trip.nameOf(it.participantId)} has paid the most: ${money(it.paidMinor)}.")
        }
        return out
    }
}

@Composable
fun InsightsScreen(tripId: UUID) {
    val store = LocalStore.current
    val nav = LocalNav.current
    val c = Theme.colors
    val state by store.state.collectAsState()
    val cached = state.cachedTrip(tripId)
    val summary = cached?.summary
    Screen {
        NavBar("Insights", onBack = { nav.popBackStack() })
        if (cached == null || summary == null) { EmptyState("No insights yet", Icons.Default.PieChart, "Insights appear after expenses sync."); return@Screen }
        val trip = cached.trip
        Column(Modifier.verticalScroll(rememberScrollState())) {
            GroupedSection("Highlights", footer = "Based on ${summary.expenseCount} expenses in ${summary.baseCurrency.rawValue}, as of the last sync.") {
                TripInsights.make(summary, trip).forEachIndexed { i, insight ->
                    if (i > 0) RowDivider(52.dp)
                    ListRow(insight.text, icon = Icons.Default.Lightbulb)
                }
            }
            GroupedSection("By category") {
                val max = summary.byCategory.maxOfOrNull { it.totalMinor }?.coerceAtLeast(1) ?: 1
                summary.byCategory.forEachIndexed { i, row ->
                    if (i > 0) RowDivider()
                    Column(Modifier.padding(horizontal = 16.dp, vertical = 10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Row { Text(row.category.title, style = IosType.body, color = c.label, modifier = Modifier.weight(1f)); Text(Money(row.totalMinor, summary.baseCurrency).formatted(), style = IosType.body, color = c.secondaryLabel) }
                        Box(Modifier.fillMaxWidth(row.totalMinor.toFloat() / max).height(10.dp).clip(RoundedCornerShape(3.dp)).background(c.brand))
                    }
                }
            }
            if (summary.byDay.size > 1) GroupedSection("By day") {
                val max = summary.byDay.maxOf { it.totalMinor }.coerceAtLeast(1)
                Row(Modifier.fillMaxWidth().height(180.dp).padding(16.dp), horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.Bottom) {
                    summary.byDay.forEach { d ->
                        Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally) {
                            Box(Modifier.fillMaxWidth().fillMaxSize((d.totalMinor.toFloat() / max).coerceAtLeast(0.02f) * 0.85f).clip(RoundedCornerShape(3.dp)).background(c.brand))
                            Text(d.day.dayOfMonth.toString(), style = IosType.caption2, color = c.secondaryLabel)
                        }
                    }
                }
            }
            GroupedSection("By person") {
                summary.byParticipant.forEachIndexed { i, row ->
                    if (i > 0) RowDivider()
                    ListRow(trip.nameOf(row.participantId), trailing = {
                        Column(horizontalAlignment = Alignment.End) {
                            Text("consumed ${Money(row.consumedMinor, summary.baseCurrency).formatted()}", style = IosType.body, color = c.label)
                            Text("paid ${Money(row.paidMinor, summary.baseCurrency).formatted()}", style = IosType.caption, color = c.secondaryLabel)
                        }
                    })
                }
            }
        }
    }
}
