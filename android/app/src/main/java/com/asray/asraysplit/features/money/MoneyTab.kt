package com.asray.asraysplit.features.money

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Archive
import androidx.compose.material.icons.filled.BarChart
import androidx.compose.material.icons.filled.Balance
import androidx.compose.material.icons.filled.CameraAlt
import androidx.compose.material.icons.filled.CloudUpload
import androidx.compose.material.icons.filled.FilterList
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material.icons.filled.Alarm
import androidx.compose.material.icons.filled.Receipt
import androidx.compose.material.icons.filled.ReceiptLong
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.material3.rememberSwipeToDismissBoxState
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.asray.asraysplit.app.LocalAppModel
import com.asray.asraysplit.app.LocalNav
import com.asray.asraysplit.app.LocalStore
import com.asray.asraysplit.app.Routes
import com.asray.asraysplit.core.model.Expense
import com.asray.asraysplit.core.model.ExpenseCategory
import com.asray.asraysplit.core.model.ParticipantID
import com.asray.asraysplit.core.model.PaymentMethod
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.core.money.Money
import com.asray.asraysplit.core.support.asAppError
import com.asray.asraysplit.data.BalanceSnapshot
import com.asray.asraysplit.data.local.CachedExpense
import com.asray.asraysplit.data.sync.SyncState
import com.asray.asraysplit.ui.components.BalanceText
import com.asray.asraysplit.ui.components.BarButton
import com.asray.asraysplit.ui.components.BarIcon
import com.asray.asraysplit.ui.components.CategoryTile
import com.asray.asraysplit.ui.components.Dates
import com.asray.asraysplit.ui.components.EmptyState
import com.asray.asraysplit.ui.components.GroupedSection
import com.asray.asraysplit.ui.components.InlineField
import com.asray.asraysplit.ui.components.MoneyField
import com.asray.asraysplit.ui.components.NavBar
import com.asray.asraysplit.ui.components.PickerRow
import com.asray.asraysplit.ui.components.PrimaryButton
import com.asray.asraysplit.ui.components.RowDivider
import com.asray.asraysplit.ui.components.SyncStateBadge
import com.asray.asraysplit.ui.components.Toast
import com.asray.asraysplit.ui.components.ToggleRow
import com.asray.asraysplit.ui.components.TripIconView
import com.asray.asraysplit.ui.components.DateRow
import com.asray.asraysplit.ui.theme.IosType
import com.asray.asraysplit.ui.theme.Theme
import kotlinx.coroutines.launch
import java.time.LocalDate
import java.time.ZoneId
import kotlin.math.abs

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MoneyTab(trip: Trip, onBack: () -> Unit) {
    val app = LocalAppModel.current
    val store = LocalStore.current
    val nav = LocalNav.current
    val c = Theme.colors
    val state by store.state.collectAsState()
    var filter by remember { mutableStateOf(ExpenseFilter()) }
    var all by remember { mutableStateOf<List<CachedExpense>>(emptyList()) }
    var balances by remember { mutableStateOf(BalanceSnapshot.EMPTY) }
    var showFilters by remember { mutableStateOf(false) }
    var menu by remember { mutableStateOf(false) }
    var pendingDelete by remember { mutableStateOf<Expense?>(null) }
    var refreshing by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(state.version, trip.id) {
        balances = store.balances(trip)
        all = store.expenses(trip.id)
    }
    val expenses = if (filter.isActive) all.filter { filter.matches(it, trip) } else all
    val me = store.me(trip)?.id

    fun delete(expense: Expense) = scope.launch {
        try {
            store.deleteExpense(expense)
            app.show(Toast("Expense deleted", Toast.Style.INFO, undo = {
                store.expense(expense.id)?.let { runCatching { store.restoreExpense(it.expense) } }
            }))
        } catch (t: Throwable) { app.report(t.asAppError) }
    }

    Column(Modifier.fillMaxSize()) {
        NavBar(trip.name, onBack = onBack, backLabel = "Trips") {
            Box {
                BarIcon(Icons.Default.MoreHoriz, "More") { menu = true }
                DropdownMenu(menu, { menu = false }) {
                    DropdownMenuItem({ Text("Balances & settle up") }, { menu = false; nav.navigate(Routes.balances(trip.id)) }, leadingIcon = { Icon(Icons.Default.Balance, null) })
                    DropdownMenuItem({ Text("Receipts") }, { menu = false; nav.navigate(Routes.receipts(trip.id)) }, leadingIcon = { Icon(Icons.Default.ReceiptLong, null) })
                    DropdownMenuItem({ Text("History") }, { menu = false; nav.navigate(Routes.activity(trip.id)) }, leadingIcon = { Icon(Icons.Default.History, null) })
                    DropdownMenuItem({ Text("Insights") }, { menu = false; nav.navigate(Routes.insights(trip.id)) }, leadingIcon = { Icon(Icons.Default.BarChart, null) })
                    DropdownMenuItem({ Text("Alarms") }, { menu = false; nav.navigate(Routes.alarms(trip.id)) }, leadingIcon = { Icon(Icons.Default.Alarm, null) })
                    HorizontalDivider()
                    DropdownMenuItem({ Text("Trip settings") }, { menu = false; nav.navigate(Routes.tripSettings(trip.id)) }, leadingIcon = { Icon(Icons.Default.Settings, null) })
                }
            }
        }
        // Search field (iOS .searchable).
        Row(Modifier.padding(horizontal = 16.dp, vertical = 4.dp).fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(c.surfaceRaised).padding(horizontal = 8.dp, vertical = 7.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Default.Search, null, tint = c.secondaryLabel, modifier = Modifier.size(18.dp))
            Spacer(Modifier.width(6.dp))
            InlineField(filter.query, { filter = filter.copy(query = it) }, "Search description, person, tag or amount", Modifier.weight(1f).testTag("expenseSearch"))
        }
        PullToRefreshBox(refreshing, { scope.launch { refreshing = true; store.refresh(trip.id); refreshing = false } }, Modifier.weight(1f)) {
            LazyColumn(Modifier.fillMaxSize().testTag("moneyList")) {
                item {
                    Box(Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
                        TripHeader(trip, balances, state.cachedTrip(trip.id)?.summary?.totalSpentMinor, me) { nav.navigate(Routes.balances(trip.id)) }
                    }
                }
                item {
                    Row(Modifier.padding(start = 16.dp, end = 16.dp, bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        PrimaryButton("Add expense", Modifier.weight(1f).testTag("addExpense"), enabled = !trip.isArchived, icon = Icons.Default.Add) { nav.navigate(Routes.addExpense(trip.id)) }
                        Box(Modifier.size(50.dp).clip(RoundedCornerShape(16.dp)).background(c.surfaceRaised).clickable(enabled = !trip.isArchived) { nav.navigate(Routes.scan(trip.id)) },
                            contentAlignment = Alignment.Center) { Icon(Icons.Default.CameraAlt, "Scan receipt", tint = c.brand) }
                    }
                }
                if (trip.isArchived) item {
                    Row(Modifier.padding(horizontal = 32.dp, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Icon(Icons.Default.Archive, null, tint = c.secondaryLabel); Text("This trip is archived and read-only.", color = c.secondaryLabel)
                    }
                }
                item {
                    Row(Modifier.fillMaxWidth().padding(start = 32.dp, end = 24.dp, top = 12.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text((if (filter.isActive) "Matching expenses" else "Expenses (${all.size})").uppercase(), style = IosType.footnote, color = c.secondaryLabel, modifier = Modifier.weight(1f))
                        Row(Modifier.clickable { showFilters = true }, verticalAlignment = Alignment.CenterVertically) {
                            Icon(Icons.Default.FilterList, null, tint = c.brand, modifier = Modifier.size(18.dp))
                            Text(if (filter.activeCount > 0) " Filters (${filter.activeCount})" else " Filter", style = IosType.subheadline, color = c.brand)
                        }
                    }
                }
                if (expenses.isEmpty()) item {
                    EmptyState(if (filter.isActive) "No results for “${filter.query}”" else "No expenses yet", if (filter.isActive) Icons.Default.Search else Icons.Default.Receipt)
                }
                items(expenses, key = { it.expense.id }) { cached ->
                    val dismiss = rememberSwipeToDismissBoxState()
                    LaunchedEffect(dismiss.currentValue) {
                        if (dismiss.currentValue == SwipeToDismissBoxValue.EndToStart) { pendingDelete = cached.expense; dismiss.reset() }
                    }
                    val first = cached == expenses.first(); val last = cached == expenses.last()
                    Box(Modifier.padding(horizontal = 16.dp).clip(RoundedCornerShape(topStart = if (first) 10.dp else 0.dp, topEnd = if (first) 10.dp else 0.dp,
                        bottomStart = if (last) 10.dp else 0.dp, bottomEnd = if (last) 10.dp else 0.dp))) {
                        SwipeToDismissBox(dismiss, enableDismissFromStartToEnd = false, gesturesEnabled = !trip.isArchived, backgroundContent = {
                            Box(Modifier.fillMaxSize().background(Color(0xFFFF3B30)).padding(end = 20.dp), contentAlignment = Alignment.CenterEnd) { Text("Delete", color = Color.White) }
                        }) {
                            Column(Modifier.background(c.surface)) {
                                ExpenseRow(cached.expense, trip, cached.syncState, me) { nav.navigate(Routes.expense(trip.id, cached.expense.id)) }
                                if (!last) RowDivider(68.dp)
                            }
                        }
                    }
                }
                item { Spacer(Modifier.height(24.dp)) }
            }
        }
    }

    pendingDelete?.let { expense ->
        AlertDialog({ pendingDelete = null }, title = { Text("Delete this expense?") },
            text = { Text("Deleting is for mistakes. It does NOT settle anything — it removes this expense from everyone’s totals as if it never happened. If someone paid you back, tap Cancel and record a payment on the Balances screen instead.") },
            confirmButton = { TextButton({ pendingDelete = null; delete(expense) }) { Text("Delete (it was a mistake)", color = c.negative) } },
            dismissButton = { TextButton({ pendingDelete = null }) { Text("Cancel") } })
    }
    if (showFilters) {
        ModalBottomSheet({ showFilters = false }, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = c.canvas) {
            ExpenseFilterSheet(filter, trip) { applied -> applied?.let { filter = it }; showFilters = false }
        }
    }
}

@Composable
private fun TripHeader(trip: Trip, balances: BalanceSnapshot, spentMinor: Long?, me: ParticipantID?, onClick: () -> Unit) {
    val c = Theme.colors
    val net = balances.net(me)
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(c.surface).clickable(onClick = onClick).padding(18.dp).testTag("tripHeader"),
        verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            TripIconView(trip, 48.dp)
            Column {
                Dates.range(trip.startDate, trip.endDate)?.let { Text(it, style = IosType.headline, color = c.label) }
                Text("${trip.participants.size} people · ${trip.baseCurrency.rawValue}", style = IosType.subheadline, color = c.secondaryLabel)
            }
        }
        Row(verticalAlignment = Alignment.Bottom) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(when { net > 0 -> "You’re owed"; net < 0 -> "You owe"; else -> "You’re settled up" }, style = IosType.subheadline, color = c.secondaryLabel)
                BalanceText(net, trip.baseCurrency, IosType.title1.copy(fontWeight = FontWeight.Bold))
            }
            if (balances.isProjected) Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(end = 6.dp)) {
                Icon(Icons.Default.CloudUpload, null, tint = c.secondaryLabel, modifier = Modifier.size(14.dp))
                Text(" Includes unsynced changes", style = IosType.caption, color = c.secondaryLabel)
            }
            Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, tint = c.tertiaryLabel)
        }
        if (spentMinor != null) Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row {
                Text("Spent", style = IosType.caption.copy(fontWeight = FontWeight.Bold), color = c.label, modifier = Modifier.weight(1f))
                Text(Money(spentMinor, trip.baseCurrency).formatted(), style = IosType.caption, color = c.label)
            }
            trip.budgetMinor?.takeIf { it > 0 }?.let { budget ->
                LinearProgressIndicator(progress = { (spentMinor.toFloat() / budget.toFloat()).coerceAtMost(1f) }, Modifier.fillMaxWidth(),
                    color = if (spentMinor > budget) c.negative else c.brand, trackColor = c.surfaceRaised, drawStopIndicator = {})
            }
        }
    }
}

@Composable
fun ExpenseRow(expense: Expense, trip: Trip, syncState: SyncState, me: ParticipantID?, onClick: () -> Unit) {
    val c = Theme.colors
    Row(Modifier.fillMaxWidth().clickable(onClick = onClick).padding(horizontal = 16.dp, vertical = 10.dp).testTag("expense-${expense.title}"),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        CategoryTile(expense.category, 40.dp)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(expense.title, style = IosType.subheadline.copy(fontWeight = FontWeight.Bold), color = c.label, maxLines = 1, modifier = Modifier.weight(1f, fill = false))
                SyncStateBadge(syncState)
            }
            val payers = expense.payments.joinToString(", ") { trip.nameOf(it.participantId) }
            Text("$payers paid · ${Dates.abbreviated(expense.spentAt)}", style = IosType.caption, color = c.secondaryLabel, maxLines = 1)
        }
        Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(expense.original.formatted(), style = IosType.subheadline.copy(fontWeight = FontWeight.Bold), color = c.label)
            if (me != null) {
                val paid = expense.payments.firstOrNull { it.participantId == me }?.baseAmountMinor ?: 0L
                val owed = expense.baseShare(me)
                val net = paid - owed
                val amount = Money(abs(net), expense.baseCurrency).formatted()
                when {
                    net > 0 -> Text("you lent $amount", style = IosType.caption2, color = c.positive)
                    net < 0 -> Text("you borrowed $amount", style = IosType.caption2, color = c.negative)
                    owed == 0L && paid == 0L -> Text("not involved", style = IosType.caption2, color = c.secondaryLabel)
                }
            }
        }
        Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, tint = c.tertiaryLabel, modifier = Modifier.size(18.dp))
    }
}

@Composable
private fun ExpenseFilterSheet(filter: ExpenseFilter, trip: Trip, done: (ExpenseFilter?) -> Unit) {
    var draft by remember { mutableStateOf(filter) }
    val zone = ZoneId.systemDefault()
    Column {
        NavBar("Filter", actions = { BarButton("Apply", bold = true) { done(draft) } })
        Row(Modifier.padding(horizontal = 8.dp)) { BarButton("Reset") { draft = ExpenseFilter(query = filter.query) } }
        Column(Modifier.verticalScroll(rememberScrollState())) {
            val people = listOf<ParticipantID?>(null) + trip.participants.map { it.id }
            GroupedSection("People") {
                PickerRow("Paid by", draft.payer, people, { id -> id?.let { trip.nameOf(it) } ?: "Anyone" }) { draft = draft.copy(payer = it) }
                RowDivider()
                PickerRow("Includes", draft.participant, people, { id -> id?.let { trip.nameOf(it) } ?: "Anyone" }) { draft = draft.copy(participant = it) }
            }
            GroupedSection("Details") {
                PickerRow("Category", draft.category, listOf<ExpenseCategory?>(null) + ExpenseCategory.entries, { it?.title ?: "Any" }) { draft = draft.copy(category = it) }
                RowDivider()
                PickerRow("Payment method", draft.paymentMethod, listOf<PaymentMethod?>(null) + PaymentMethod.entries, { it?.title ?: "Any" }) { draft = draft.copy(paymentMethod = it) }
                RowDivider()
                PickerRow("Receipt", draft.hasReceipt, listOf(null, true, false), { when (it) { null -> "Any"; true -> "With receipt"; false -> "Without receipt" } }) { draft = draft.copy(hasReceipt = it) }
                RowDivider()
                ToggleRow("Only unsynced changes", draft.onlyUnsynced) { draft = draft.copy(onlyUnsynced = it) }
            }
            GroupedSection("Date") {
                ToggleRow("From", draft.from != null) { on -> draft = draft.copy(from = if (on) (trip.startDate ?: LocalDate.now()).atStartOfDay(zone).toInstant() else null) }
                draft.from?.let { f -> RowDivider(); DateRow("From", f.atZone(zone).toLocalDate()) { d -> draft = draft.copy(from = d.atStartOfDay(zone).toInstant()) } }
                RowDivider()
                ToggleRow("To", draft.to != null) { on -> draft = draft.copy(to = if (on) LocalDate.now().plusDays(1).atStartOfDay(zone).toInstant().minusMillis(1) else null) }
                draft.to?.let { t -> RowDivider(); DateRow("To", t.atZone(zone).toLocalDate()) { d -> draft = draft.copy(to = d.plusDays(1).atStartOfDay(zone).toInstant().minusMillis(1)) } }
            }
            GroupedSection("Amount (${trip.baseCurrency.rawValue})") {
                MoneyField("Minimum", draft.minBaseMinor, trip.baseCurrency) { draft = draft.copy(minBaseMinor = it) }
                RowDivider()
                MoneyField("Maximum", draft.maxBaseMinor, trip.baseCurrency) { draft = draft.copy(maxBaseMinor = it) }
            }
            Spacer(Modifier.height(32.dp))
        }
    }
}
