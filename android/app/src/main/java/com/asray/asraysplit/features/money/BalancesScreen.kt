package com.asray.asraysplit.features.money

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.OpenInNew
import androidx.compose.material.icons.filled.CloudUpload
import androidx.compose.material.icons.automirrored.filled.PlaylistAdd
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.NotificationsActive
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Verified
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.asray.asraysplit.app.AppConfig
import com.asray.asraysplit.app.LocalAppModel
import com.asray.asraysplit.app.LocalNav
import com.asray.asraysplit.app.LocalStore
import com.asray.asraysplit.app.Routes
import com.asray.asraysplit.core.domain.SuggestedTransfer
import com.asray.asraysplit.core.model.PaymentMethod
import com.asray.asraysplit.core.model.SettlementPayload
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.core.money.Money
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.core.support.asAppError
import com.asray.asraysplit.data.BalanceSnapshot
import com.asray.asraysplit.data.local.CachedSettlement
import com.asray.asraysplit.ui.components.Avatar
import com.asray.asraysplit.ui.components.BalanceText
import com.asray.asraysplit.ui.components.BarButton
import com.asray.asraysplit.ui.components.BarIcon
import com.asray.asraysplit.ui.components.DateRow
import com.asray.asraysplit.ui.components.Dates
import com.asray.asraysplit.ui.components.ErrorBanner
import com.asray.asraysplit.ui.components.FieldRow
import com.asray.asraysplit.ui.components.GroupedSection
import com.asray.asraysplit.ui.components.InlineField
import com.asray.asraysplit.ui.components.ListRow
import com.asray.asraysplit.ui.components.MoneyField
import com.asray.asraysplit.ui.components.NavBar
import com.asray.asraysplit.ui.components.PickerRow
import com.asray.asraysplit.ui.components.RowDivider
import com.asray.asraysplit.ui.components.Screen
import com.asray.asraysplit.ui.components.SyncStateBadge
import com.asray.asraysplit.ui.components.Toast
import com.asray.asraysplit.ui.theme.IosType
import com.asray.asraysplit.ui.theme.Theme
import kotlinx.coroutines.launch
import java.time.LocalDate
import java.time.ZoneId
import java.util.UUID
import kotlin.math.abs

@Composable
fun BalancesScreen(tripId: UUID) {
    val app = LocalAppModel.current
    val store = LocalStore.current
    val nav = LocalNav.current
    val c = Theme.colors
    val state by store.state.collectAsState()
    val trip = state.trip(tripId) ?: return
    var snapshot by remember { mutableStateOf(BalanceSnapshot.EMPTY) }
    var direct by remember { mutableStateOf<List<SuggestedTransfer>>(emptyList()) }
    var settlements by remember { mutableStateOf<List<CachedSettlement>>(emptyList()) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(state.version) {
        snapshot = store.balances(trip)
        direct = store.directDebts(trip)
        settlements = store.settlements(tripId).filter { !it.settlement.isDeleted }
    }
    val me = store.me(trip)?.id
    val currency = trip.baseCurrency
    val context = LocalContext.current

    fun remind(transfer: SuggestedTransfer) = scope.launch {
        val name = trip.nameOf(transfer.from)
        try {
            val result = store.backend.ledger.requestPaymentReminder(trip.id, transfer.from)
            // The server nudges by push and/or email, whichever the debtor allows.
            val message = when {
                result.queued -> "Reminded $name"
                result.reason == "already_reminded_today" -> "$name was already reminded today"
                result.reason == "opted_out" -> "$name has turned off payment reminders"
                result.reason == "no_account" -> "$name doesn’t have an account to remind"
                result.reason == "demo" -> "Reminders aren’t sent in demo mode"
                else -> "$name is already settled up"
            }
            app.show(Toast(message, if (result.queued) Toast.Style.SUCCESS else Toast.Style.INFO))
        } catch (t: Throwable) { app.report(t.asAppError) }
    }

    val link = SettleUpText.tripLink(trip.id, AppConfig.inviteHost)
    fun share(text: String) {
        val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_SUBJECT, "${trip.name}: settle up").putExtra(Intent.EXTRA_TEXT, text)
        runCatching { context.startActivity(Intent.createChooser(send, "Share settle-up")) }
    }

    Screen {
        NavBar("Balances", onBack = { nav.popBackStack() }) {
            BarIcon(Icons.Default.Share, "Share settle-up", modifier = Modifier.testTag("shareSettleUp")) { share(SettleUpText.summary(trip, snapshot.suggestions, link)) }
            if (!trip.isArchived) Box {
                var recordMenu by remember { mutableStateOf(false) }
                BarButton("Record payment") { recordMenu = true }
                DropdownMenu(recordMenu, { recordMenu = false }) {
                    DropdownMenuItem({ Text("Record payment") }, { recordMenu = false; nav.navigate(Routes.settle(trip.id)) },
                        leadingIcon = { Icon(Icons.Default.Add, null) })
                    DropdownMenuItem({ Text("Record several payments") }, { recordMenu = false; nav.navigate(Routes.settleBatch(trip.id)) },
                        leadingIcon = { Icon(Icons.AutoMirrored.Filled.PlaylistAdd, null) }, modifier = Modifier.testTag("recordSeveral"))
                }
            }
        }
        Column(Modifier.verticalScroll(rememberScrollState()).testTag("balances")) {
            if (snapshot.isProjected) GroupedSection {
                ListRow("Includes changes not yet confirmed by the server.", icon = Icons.Default.CloudUpload, iconTint = c.secondaryLabel, titleColor = c.secondaryLabel)
            }
            if (me != null) YouSection(trip, me, direct, currency,
                share = { SettleUpText.mine(trip, me, direct, link)?.let(::share) }) { debt -> nav.navigate(Routes.settle(trip.id, debt.from, debt.to, debt.amountMinor)) }
            GroupedSection("Suggested payments", footer = if (snapshot.suggestions.isEmpty()) null else "The fewest payments that settle everyone. Tap one to record it.") {
                if (snapshot.suggestions.isEmpty()) {
                    ListRow("Everyone is settled up", icon = Icons.Default.Verified, iconTint = c.positive, titleColor = c.positive)
                }
                snapshot.suggestions.forEachIndexed { i, transfer ->
                    if (i > 0) RowDivider()
                    var menu by remember { mutableStateOf(false) }
                    Box {
                        ListRow(trip.transferSentence(transfer.from, transfer.to, me),
                            onClick = { nav.navigate(Routes.settle(trip.id, transfer.from, transfer.to, transfer.amountMinor)) },
                            trailing = {
                                Text(Money(transfer.amountMinor, currency).formatted(), style = IosType.body.copy(fontWeight = FontWeight.Bold), color = c.label)
                                if (transfer.to == me) Icon(Icons.Default.NotificationsActive, "Remind ${trip.nameOf(transfer.from)}", tint = c.brand, modifier = Modifier.size(22.dp).padding(start = 2.dp)
                                    .then(Modifier.clickableSafe { remind(transfer) }))
                            })
                    }
                }
            }
            GroupedSection("Balances") {
                snapshot.balances.sortedByDescending { it.netMinor }.forEachIndexed { i, balance ->
                    if (i > 0) RowDivider(62.dp)
                    val name = trip.nameOf(balance.participantId)
                    ListRow(name, leading = { Avatar(name, 34.dp) }, trailing = {
                        Column(horizontalAlignment = Alignment.End) {
                            Text(when { balance.netMinor > 0 -> "is owed"; balance.netMinor < 0 -> "owes"; else -> "settled" }, style = IosType.caption, color = c.secondaryLabel)
                            BalanceText(balance.netMinor, currency, IosType.subheadline.copy(fontWeight = FontWeight.Bold))
                        }
                    })
                }
            }
            if (settlements.isNotEmpty()) GroupedSection("Recorded payments") {
                settlements.forEachIndexed { i, cached ->
                    if (i > 0) RowDivider()
                    val s = cached.settlement
                    var menu by remember { mutableStateOf(false) }
                    Box {
                        ListRow("${trip.nameOf(s.fromParticipantId)} → ${trip.nameOf(s.toParticipantId)}",
                            subtitle = "${s.method.title} · ${Dates.abbreviated(s.settledAt)}" + (s.reference?.let { " · $it" } ?: ""),
                            onClick = { if (!trip.isArchived) menu = true },
                            trailing = { SyncStateBadge(cached.syncState); Text(s.amount.formatted(), style = IosType.body, color = c.label) })
                        DropdownMenu(menu, { menu = false }) {
                            DropdownMenuItem({ Text("Delete", color = c.negative) }, {
                                menu = false
                                scope.launch { try { store.deleteSettlement(s) } catch (t: Throwable) { app.report(t.asAppError) } }
                            })
                        }
                    }
                }
            }
        }
    }
}

private fun Modifier.clickableSafe(onClick: () -> Unit) = this.clickable(onClick = onClick)

@Composable
private fun YouSection(trip: Trip, me: UUID, direct: List<SuggestedTransfer>, currency: CurrencyCode, share: () -> Unit, open: (SuggestedTransfer) -> Unit) {
    val c = Theme.colors
    val owedToMe = direct.filter { it.to == me }.sortedByDescending { it.amountMinor }
    val iOwe = direct.filter { it.from == me }.sortedByDescending { it.amountMinor }
    val total = owedToMe.sumOf { it.amountMinor } - iOwe.sumOf { it.amountMinor }
    GroupedSection("You", footer = "Tap someone to settle up.", trailingHeader = if (total != 0L) {
        { Text(if (total > 0) "Owed ${Money(total, currency).formatted()}" else "You owe ${Money(-total, currency).formatted()}", style = IosType.footnote, color = c.secondaryLabel) }
    } else null) {
        if (owedToMe.isEmpty() && iOwe.isEmpty()) ListRow("You’re all settled up", icon = Icons.Default.Verified, iconTint = c.positive, titleColor = c.positive)
        (owedToMe.map { Triple(it, trip.nameOf(it.from), true) } + iOwe.map { Triple(it, trip.nameOf(it.to), false) }).forEachIndexed { i, (debt, name, positive) ->
            if (i > 0) RowDivider(60.dp)
            ListRow(name, subtitle = if (positive) "owes you" else "you owe", leading = { Avatar(name, 32.dp) }, onClick = { open(debt) }, trailing = {
                Text(Money(debt.amountMinor, currency).formatted(), style = IosType.body.copy(fontWeight = FontWeight.Bold), color = if (positive) c.positive else c.negative)
            })
        }
        if (owedToMe.isNotEmpty() || iOwe.isNotEmpty()) {
            RowDivider()
            ListRow("Share mine", icon = Icons.Default.Share, titleColor = c.brand, modifier = Modifier.testTag("shareMine").semantics { contentDescription = "Share your payments" }, onClick = share)
        }
    }
}

@Composable
fun SettleUpScreen(tripId: UUID, initialFrom: UUID?, initialTo: UUID?, initialAmount: Long?) {
    val app = LocalAppModel.current
    val store = LocalStore.current
    val nav = LocalNav.current
    val c = Theme.colors
    val context = LocalContext.current
    val state by store.state.collectAsState()
    val trip = state.trip(tripId) ?: return
    var from by remember { mutableStateOf(initialFrom) }
    var to by remember { mutableStateOf(initialTo) }
    var amount by remember { mutableStateOf(initialAmount) }
    var method by remember { mutableStateOf(PaymentMethod.CASH) }
    var reference by remember { mutableStateOf("") }
    var note by remember { mutableStateOf("") }
    var date by remember { mutableStateOf(LocalDate.now()) }
    var error by remember { mutableStateOf<AppError?>(null) }
    var saving by remember { mutableStateOf(false) }
    var suggestions by remember { mutableStateOf<List<SuggestedTransfer>>(emptyList()) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(Unit) {
        suggestions = store.balances(trip).suggestions
        if (from == null && to == null) {
            val me = store.me(trip)?.id
            suggestions.firstOrNull { it.from == me }?.let { from = it.from; to = it.to; amount = it.amountMinor }
        }
    }
    val owed = suggestions.firstOrNull { it.from == from && it.to == to }
    val valid = from != null && to != null && from != to && (amount ?: 0) > 0

    Screen(Modifier.imePadding()) {
        NavBar("Record payment", onBack = { nav.popBackStack() }, backLabel = "Cancel") {
            BarButton("Record", bold = true, enabled = valid && !saving) {
                scope.launch {
                    saving = true
                    try {
                        val payload = SettlementPayload(fromParticipantId = from!!, toParticipantId = to!!, amountMinor = amount!!, currency = trip.baseCurrency,
                            method = method, reference = reference.ifBlank { null }, note = note.ifBlank { null },
                            settledAt = date.atTime(java.time.LocalTime.now()).atZone(ZoneId.systemDefault()).toInstant())
                        store.recordSettlement(payload, trip)
                        app.show(Toast("Payment recorded"))
                        nav.popBackStack()
                    } catch (t: Throwable) { error = t.asAppError }
                    saving = false
                }
            }
        }
        Column(Modifier.verticalScroll(rememberScrollState())) {
            error?.let { ErrorBanner(it, Modifier.padding(16.dp)) }
            GroupedSection {
                PickerRow("From", from, listOf<UUID?>(null) + trip.participants.map { it.id }, { id -> id?.let { trip.nameOf(it) } ?: "Choose" }) { from = it }
                RowDivider()
                PickerRow("To", to, listOf<UUID?>(null) + trip.participants.map { it.id }, { id -> id?.let { trip.nameOf(it) } ?: "Choose" }) { to = it }
                RowDivider()
                androidx.compose.runtime.key(amount == owed?.amountMinor) {
                    MoneyField("Amount", amount, trip.baseCurrency, modifier = Modifier.testTag("settleAmount")) { amount = it }
                }
                if (owed != null && owed.amountMinor != amount) {
                    RowDivider()
                    ListRow("Full amount: ${Money(owed.amountMinor, trip.baseCurrency).formatted()}", titleColor = c.brand, onClick = { amount = owed.amountMinor })
                }
            }
            GroupedSection("How") {
                PickerRow("Method", method, PaymentMethod.entries.toList(), { it.title }) { method = it }
                RowDivider()
                FieldRow { InlineField(reference, { reference = it }, "Reference (optional)", Modifier.fillMaxWidth()) }
                RowDivider()
                FieldRow { InlineField(note, { note = it }, "Note (optional)", Modifier.fillMaxWidth()) }
                RowDivider()
                DateRow("Date", date) { date = it }
                paymentAppLink(trip, method, amount)?.let { link ->
                    RowDivider()
                    ListRow("Open ${method.title}", icon = Icons.AutoMirrored.Filled.OpenInNew, titleColor = c.brand, onClick = {
                        runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(link))) }
                    })
                }
            }
        }
    }
}

/** Payment apps are opened by deep link only; nothing is paid in-app. */
private fun paymentAppLink(trip: Trip, method: PaymentMethod, amount: Long?): String? {
    amount ?: return null
    val value = Money(amount, trip.baseCurrency).decimalValue.toPlainString()
    return when {
        method == PaymentMethod.VENMO && trip.baseCurrency == CurrencyCode.USD -> "venmo://paycharge?txn=pay&amount=$value&note=${Uri.encode(trip.name)}"
        method == PaymentMethod.PAYPAL -> "https://www.paypal.com/myaccount/transfer/homepage/pay"
        else -> null
    }
}
