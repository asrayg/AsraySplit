package com.asray.asraysplit.features.money

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Undo
import androidx.compose.material.icons.filled.CloudUpload
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Error
import androidx.compose.material.icons.filled.Receipt
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.asray.asraysplit.app.LocalAppModel
import com.asray.asraysplit.app.LocalNav
import com.asray.asraysplit.app.LocalStore
import com.asray.asraysplit.app.Routes
import com.asray.asraysplit.core.domain.SplitMethod
import com.asray.asraysplit.core.money.Money
import com.asray.asraysplit.core.support.asAppError
import com.asray.asraysplit.data.TripStore
import com.asray.asraysplit.data.local.CachedExpense
import com.asray.asraysplit.data.sync.OutboxKind
import com.asray.asraysplit.data.sync.OutboxOperation
import com.asray.asraysplit.data.sync.SyncState
import com.asray.asraysplit.ui.components.Avatar
import com.asray.asraysplit.ui.components.Dates
import com.asray.asraysplit.ui.components.EmptyState
import com.asray.asraysplit.ui.components.GroupedSection
import com.asray.asraysplit.ui.components.ListRow
import com.asray.asraysplit.ui.components.NavBar
import com.asray.asraysplit.ui.components.PrimaryButton
import com.asray.asraysplit.ui.components.RowDivider
import com.asray.asraysplit.ui.components.Screen
import com.asray.asraysplit.ui.components.SecondaryButton
import com.asray.asraysplit.ui.components.Toast
import com.asray.asraysplit.ui.components.icon
import com.asray.asraysplit.ui.theme.IosType
import com.asray.asraysplit.ui.theme.Theme
import kotlinx.coroutines.launch
import java.util.UUID

val OutboxKind.title: String
    get() = when (this) {
        OutboxKind.CREATE_EXPENSE -> "New expense"
        OutboxKind.UPDATE_EXPENSE -> "Expense edit"
        OutboxKind.DELETE_EXPENSE -> "Expense deletion"
        OutboxKind.RESTORE_EXPENSE -> "Expense restore"
        OutboxKind.RECORD_SETTLEMENT -> "Payment"
        OutboxKind.DELETE_SETTLEMENT -> "Payment deletion"
    }

@Composable
fun ExpenseDetailScreen(tripId: UUID, expenseId: UUID) {
    val app = LocalAppModel.current
    val store = LocalStore.current
    val nav = LocalNav.current
    val c = Theme.colors
    val state by store.state.collectAsState()
    var cached by remember { mutableStateOf<CachedExpense?>(null) }
    var loaded by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(state.version) { cached = store.expense(expenseId); loaded = true }
    val trip = state.trip(tripId)

    Screen {
        NavBar("Expense", onBack = { nav.popBackStack() }) {
            val e = cached?.expense
            if (e != null && trip != null && !trip.isArchived && !e.isDeleted) {
                com.asray.asraysplit.ui.components.BarButton("Edit") { nav.navigate(Routes.editExpense(tripId, expenseId)) }
            }
        }
        val current = cached
        when {
            current != null && trip != null -> Column(Modifier.verticalScroll(rememberScrollState())) {
                val expense = current.expense
                Column(Modifier.fillMaxWidth().padding(16.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Icon(expense.category.icon, null, tint = c.brand, modifier = Modifier.size(40.dp))
                    Text(expense.title, style = IosType.title2.copy(fontWeight = FontWeight.Bold), color = c.label, textAlign = TextAlign.Center)
                    Text(expense.original.formatted(), style = IosType.largeTitle, color = c.label)
                    if (expense.isForeignCurrency) {
                        Text("${expense.base.formatted()} at 1 ${expense.originalCurrency.rawValue} = ${expense.exchangeRate.stripTrailingZeros().toPlainString()} ${expense.baseCurrency.rawValue}",
                            style = IosType.footnote, color = c.secondaryLabel)
                        Text("Rate: ${expense.rateProvider ?: "manual"}${expense.rateDate?.let { ", " + Dates.abbreviated(it) } ?: ""}", style = IosType.caption, color = c.secondaryLabel)
                    }
                    Text(Dates.dateTime(expense.spentAt), style = IosType.caption, color = c.secondaryLabel)
                    if (expense.isDeleted) Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Default.Delete, null, tint = c.negative); Text("Deleted", color = c.negative, style = IosType.subheadline.copy(fontWeight = FontWeight.Bold))
                    }
                }
                val operation = state.operation(expense.id)
                if (operation != null && operation.state != SyncState.PENDING) {
                    GroupedSection { SyncProblemView(operation, store) }
                } else if (current.syncState == SyncState.PENDING) {
                    GroupedSection { ListRow("Saved on this phone. Waiting to sync.", icon = Icons.Default.CloudUpload, iconTint = c.secondaryLabel, titleColor = c.secondaryLabel) }
                }
                GroupedSection("Details") {
                    ListRow("Paid by", value = expense.payments.joinToString(", ") { trip.nameOf(it.participantId) })
                    RowDivider(); ListRow("Method", value = expense.paymentMethod.title)
                    RowDivider(); ListRow("Split", value = expense.splitMethod.title)
                    RowDivider(); ListRow("Category", value = expense.category.title)
                    expense.merchant?.let { RowDivider(); ListRow("Merchant", value = it) }
                    if (expense.tags.isNotEmpty()) { RowDivider(); ListRow("Tags", value = expense.tags.joinToString(" ") { "#$it" }) }
                    expense.notes?.let { RowDivider(); Text(it, style = IosType.callout, color = c.label, modifier = Modifier.padding(16.dp)) }
                }
                if (expense.items.isNotEmpty()) GroupedSection("Items") {
                    expense.items.forEachIndexed { i, item ->
                        if (i > 0) RowDivider()
                        val name = if (item.quantity.compareTo(java.math.BigDecimal.ONE) == 0) item.name else "${item.quantity.stripTrailingZeros().toPlainString()}× ${item.name}"
                        ListRow(name, subtitle = item.assignees.joinToString(", ") { trip.nameOf(it.participantId) },
                            value = Money(item.amountMinor, expense.originalCurrency).formatted())
                    }
                    listOf("Tax" to expense.taxMinor, "Service fee" to expense.serviceFeeMinor, "Tip" to expense.tipMinor, "Discount" to expense.discountMinor?.let { -it })
                        .forEach { (title, minor) -> if (minor != null && minor != 0L) { RowDivider(); ListRow(title, value = Money(minor, expense.originalCurrency).formatted()) } }
                }
                GroupedSection("Who owes what") {
                    expense.allocations.forEachIndexed { i, share ->
                        if (i > 0) RowDivider(58.dp)
                        val name = trip.nameOf(share.participantId)
                        val input = share.inputValue?.stripTrailingZeros()?.toPlainString()
                        ListRow(name, leading = { Avatar(name, 30.dp) },
                            subtitle = when { input == null -> null; expense.splitMethod == SplitMethod.PERCENTAGE -> "$input%"; expense.splitMethod == SplitMethod.SHARES -> "$input share(s)"; else -> null },
                            trailing = {
                                Column(horizontalAlignment = Alignment.End) {
                                    Text(Money(share.amountMinor, expense.originalCurrency).formatted(), style = IosType.body.copy(fontWeight = FontWeight.Bold), color = c.label)
                                    if (expense.isForeignCurrency) share.baseAmountMinor?.let { Text(Money(it, expense.baseCurrency).formatted(), style = IosType.caption, color = c.secondaryLabel) }
                                }
                            })
                    }
                }
                if (expense.receiptIds.isNotEmpty()) GroupedSection("Receipt") {
                    expense.receiptIds.forEachIndexed { i, id ->
                        if (i > 0) RowDivider()
                        ListRow("Receipt ${i + 1}", icon = Icons.Default.Receipt, chevron = true, onClick = { nav.navigate(Routes.receipts(tripId)) })
                    }
                }
                if (!trip.isArchived) GroupedSection {
                    if (expense.isDeleted) {
                        ListRow("Restore expense", icon = Icons.AutoMirrored.Filled.Undo, titleColor = c.brand, onClick = {
                            scope.launch { try { store.restoreExpense(expense) } catch (t: Throwable) { app.report(t.asAppError) } }
                        })
                    } else {
                        ListRow("Edit expense", icon = Icons.Default.Edit, titleColor = c.brand, onClick = { nav.navigate(Routes.editExpense(tripId, expenseId)) })
                        RowDivider()
                        ListRow("Duplicate", icon = Icons.Default.ContentCopy, titleColor = c.brand, onClick = { nav.navigate(Routes.duplicateExpense(tripId, expenseId)) })
                        RowDivider()
                        ListRow("Delete expense", icon = Icons.Default.Delete, iconTint = c.negative, titleColor = c.negative, onClick = { confirmDelete = true })
                    }
                }
                if (confirmDelete) AlertDialog({ confirmDelete = false }, title = { Text("Delete this expense?") },
                    text = { Text("Deleting is for mistakes. It does NOT settle anything — it removes this expense from everyone’s totals as if it never happened. If someone paid you back, tap Cancel and record a payment on the Balances screen instead.") },
                    confirmButton = { TextButton({
                        confirmDelete = false
                        scope.launch {
                            try {
                                store.deleteExpense(expense)
                                app.show(Toast("Expense deleted", undo = { store.expense(expense.id)?.let { runCatching { store.restoreExpense(it.expense) } } }))
                                nav.popBackStack()
                            } catch (t: Throwable) { app.report(t.asAppError) }
                        }
                    }) { Text("Delete (it was a mistake)", color = c.negative) } },
                    dismissButton = { TextButton({ confirmDelete = false }) { Text("Cancel") } })
            }
            loaded -> EmptyState("Expense unavailable", Icons.Default.Receipt, "It may have been deleted on another device.")
            else -> CircularProgressIndicator(Modifier.padding(32.dp).align(Alignment.CenterHorizontally), color = c.brand)
        }
    }
}

/** Explains a failed or conflicting change and offers the user's choices. */
@Composable
fun SyncProblemView(operation: OutboxOperation, store: TripStore) {
    val c = Theme.colors
    val scope = rememberCoroutineScope()
    Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        if (operation.state == SyncState.CONFLICT) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Icon(Icons.Default.Warning, null, tint = c.warning); Text("Changed on another device", style = IosType.headline, color = c.warning)
            }
            Text("Someone saved a newer version while your edit was waiting. Choose which version to keep.", style = IosType.footnote, color = c.label)
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                SecondaryButton("Keep theirs", Modifier.weight(1f)) { scope.launch { store.discard(operation) } }
                PrimaryButton("Keep mine", Modifier.weight(1f)) { scope.launch { store.keepMine(operation) } }
            }
        } else {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Icon(Icons.Default.Error, null, tint = c.negative); Text("Couldn’t sync this change", style = IosType.headline, color = c.negative)
            }
            Text(operation.errorMessage ?: "The server rejected this change.", style = IosType.footnote, color = c.label)
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                SecondaryButton("Discard", Modifier.weight(1f), tint = c.negative) { scope.launch { store.discard(operation) } }
                PrimaryButton("Retry", Modifier.weight(1f)) { scope.launch { store.retry(operation) } }
            }
        }
    }
}

@Composable
fun SyncIssuesScreen() {
    val store = LocalStore.current
    val nav = LocalNav.current
    val state by store.state.collectAsState()
    Screen {
        NavBar("Sync issues", onBack = { nav.popBackStack() })
        Column(Modifier.verticalScroll(rememberScrollState())) {
            if (state.problemOperations.isEmpty()) EmptyState("All changes synced", Icons.Default.CloudUpload)
            state.problemOperations.forEach { op ->
                GroupedSection(state.trip(op.tripId)?.name ?: "Trip") {
                    Text(op.kind.title, style = IosType.subheadline.copy(fontWeight = FontWeight.Bold), color = Theme.colors.label, modifier = Modifier.padding(start = 16.dp, top = 12.dp))
                    SyncProblemView(op, store)
                }
            }
        }
    }
}
