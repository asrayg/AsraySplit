package com.asray.asraysplit.features.money

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.ErrorOutline
import androidx.compose.material.icons.filled.RadioButtonUnchecked
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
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
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.asray.asraysplit.app.LocalAppModel
import com.asray.asraysplit.app.LocalNav
import com.asray.asraysplit.app.LocalStore
import com.asray.asraysplit.core.domain.SplitMethod
import com.asray.asraysplit.core.model.Expense
import com.asray.asraysplit.core.model.ExpenseCategory
import com.asray.asraysplit.core.model.PaymentMethod
import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.core.money.Money
import com.asray.asraysplit.core.money.MoneyParser
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.core.support.JsonCoding
import com.asray.asraysplit.core.support.asAppError
import com.asray.asraysplit.ui.components.BarButton
import com.asray.asraysplit.ui.components.Dates
import com.asray.asraysplit.ui.components.DateRow
import com.asray.asraysplit.ui.components.ErrorBanner
import com.asray.asraysplit.ui.components.FieldRow
import com.asray.asraysplit.ui.components.GroupedSection
import com.asray.asraysplit.ui.components.InlineField
import com.asray.asraysplit.ui.components.ListRow
import com.asray.asraysplit.ui.components.NavBar
import com.asray.asraysplit.ui.components.PickerRow
import com.asray.asraysplit.ui.components.RowDivider
import com.asray.asraysplit.ui.components.Screen
import com.asray.asraysplit.ui.components.Toast
import com.asray.asraysplit.ui.components.icon
import com.asray.asraysplit.ui.theme.IosType
import com.asray.asraysplit.ui.theme.Theme
import kotlinx.coroutines.launch
import java.math.BigDecimal
import java.time.ZoneId
import java.util.UUID

/** Decimal entry (percentages, shares, exchange rates). */
@Composable
fun DecimalField(value: BigDecimal?, placeholder: String, maxFractionDigits: Int, modifier: Modifier = Modifier, onChange: (BigDecimal?) -> Unit) {
    val parser = remember { MoneyParser() }
    var text by remember { mutableStateOf(value?.stripTrailingZeros()?.toPlainString() ?: "") }
    InlineField(text, { new ->
        text = new
        onChange(runCatching { parser.parseDecimal(new) }.getOrNull()?.takeIf { it.scale() <= maxFractionDigits || it.stripTrailingZeros().scale() <= maxFractionDigits })
    }, placeholder, modifier, keyboardType = KeyboardType.Decimal, align = TextAlign.End)
}

@Composable
private fun MinorField(value: Long?, currency: CurrencyCode, placeholder: String, modifier: Modifier = Modifier, style: androidx.compose.ui.text.TextStyle = IosType.body, onChange: (Long?) -> Unit) {
    val parser = remember { MoneyParser() }
    var text by remember(currency) { mutableStateOf(value?.let { parser.editableString(Money(it, currency)) } ?: "") }
    InlineField(text, { new ->
        text = new
        onChange(if (new.isBlank()) null else runCatching { parser.parse(new, currency, allowNegative = true).minorUnits }.getOrNull())
    }, placeholder, modifier, style = style, keyboardType = KeyboardType.Decimal, align = TextAlign.End)
}

@Composable
fun ExpenseEditorScreen(tripId: UUID, expenseId: UUID?, duplicateOf: UUID? = null, usePrefill: Boolean = false) {
    val app = LocalAppModel.current
    val store = LocalStore.current
    val nav = LocalNav.current
    val c = Theme.colors
    val state by store.state.collectAsState()
    val trip = state.trip(tripId) ?: return
    var model by remember { mutableStateOf<ExpenseEditorModel?>(null) }
    var tick by remember { mutableIntStateOf(0) }
    var saving by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<AppError?>(null) }
    var customTag by remember { mutableStateOf("") }
    val scope = rememberCoroutineScope()
    LaunchedEffect(Unit) {
        val editing: Expense? = expenseId?.let { store.expense(it)?.expense }
        val duplicating = duplicateOf?.let { store.expense(it)?.expense }
        val defaults = runCatching { store.local.value(DefaultSplit.key(tripId))?.let { JsonCoding.json.decodeFromString(DefaultSplit.serializer(), it) } }.getOrNull()
        model = ExpenseEditorModel(trip, editing, duplicating, defaults, store.me(trip)?.id).also { m ->
            if (usePrefill && editing == null) app.pendingPrefill?.let { m.apply(it); app.pendingPrefill = null }
            if (m.needsRate && m.exchangeRate == null) launch { m.loadRate(store.backend.rates); tick++ }
        }
    }
    val m = model ?: return
    tick // read so every edit recomposes
    fun update(block: ExpenseEditorModel.() -> Unit) { m.block(); tick++ }

    fun save() = scope.launch {
        saving = true
        try {
            val payload = m.makePayload()
            store.saveExpense(payload, trip, m.editing)
            runCatching { store.local.setValue(DefaultSplit.key(tripId), JsonCoding.json.encodeToString(DefaultSplit.serializer(), m.defaultSplit)) }
            app.show(Toast(if (state.isOnline) "Expense saved" else "Saved offline — will sync later"))
            nav.popBackStack()
        } catch (t: Throwable) { error = t.asAppError }
        saving = false
    }

    Screen(Modifier.imePadding()) {
        NavBar(if (m.isEditing) "Edit expense" else if (duplicateOf != null) "Duplicate expense" else "Add expense", onBack = { nav.popBackStack() }, backLabel = "Cancel") {
            BarButton("Save", bold = true, enabled = m.canSave && !saving) { save() }
        }
        Column(Modifier.verticalScroll(rememberScrollState()).testTag("expenseEditor")) {
            error?.let { ErrorBanner(it, Modifier.padding(16.dp)) }
            GroupedSection {
                FieldRow { InlineField(m.title, { v -> update { title = v } }, "Description", Modifier.fillMaxWidth().testTag("expenseTitle")) }
                RowDivider()
                Row(Modifier.padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                    var open by remember { mutableStateOf(false) }
                    Box {
                        Text(m.currency.rawValue, style = IosType.headline, color = c.label, modifier = Modifier.clip(RoundedCornerShape(50)).background(c.surfaceRaised)
                            .clickable { open = true }.padding(horizontal = 10.dp, vertical = 6.dp))
                        DropdownMenu(open, { open = false }) {
                            (CurrencyCode.common + trip.baseCurrency + m.currency).distinct().sorted().forEach { code ->
                                DropdownMenuItem({ Text(code.rawValue) }, { open = false; update { setCurrency(code) }; scope.launch { m.loadRate(store.backend.rates); tick++ } })
                            }
                        }
                    }
                    Spacer(Modifier.width(12.dp))
                    MinorField(m.amountMinor, m.currency, "0", Modifier.weight(1f).testTag("expenseAmount"), IosType.largeTitle.copy(fontSize = 34.sp)) { v -> update { amountMinor = v } }
                }
                if (m.needsRate) { RowDivider(); RateRow(m, onChange = { tick++ }, reload = { scope.launch { m.loadRate(store.backend.rates); tick++ } }) }
                RowDivider()
                DateRow("Date", m.spentAt.atZone(ZoneId.systemDefault()).toLocalDate()) { d ->
                    update { spentAt = d.atTime(spentAt.atZone(ZoneId.systemDefault()).toLocalTime()).atZone(ZoneId.systemDefault()).toInstant() }
                }
            }
            GroupedSection("Paid by") {
                PickerRow("Paid by", m.payerId, trip.activeParticipants.map { it.id }, { id -> id?.let { trip.nameOf(it) } ?: "Choose" }) { v -> update { payerId = v } }
                RowDivider()
                PickerRow("Method", m.paymentMethod, PaymentMethod.entries.toList(), { it.title }) { v -> update { paymentMethod = v } }
            }
            SplitSection(m, onChange = { tick++ })
            GroupedSection("Category") {
                PickerRow("Category", m.category, ExpenseCategory.entries.toList(), { it.title }) { v -> update { category = v } }
            }
            GroupedSection("Tags & notes") {
                if (m.tags.isNotEmpty()) {
                    Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 10.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        m.tags.forEach { tag ->
                            Text("#$tag", color = c.brand, modifier = Modifier.clip(RoundedCornerShape(50)).background(c.brand.copy(alpha = 0.15f))
                                .clickable { update { tags.remove(tag) } }.padding(horizontal = 10.dp, vertical = 6.dp))
                        }
                    }
                    RowDivider()
                }
                FieldRow {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        InlineField(customTag, { customTag = it }, "Add tag (e.g. reimbursable)", Modifier.weight(1f))
                        Text("Add", color = if (customTag.isEmpty()) c.tertiaryLabel else c.brand, modifier = Modifier.padding(start = 12.dp)
                            .clickable(enabled = customTag.isNotEmpty()) { update { addTag(customTag) }; customTag = "" })
                    }
                }
                RowDivider()
                FieldRow { InlineField(m.merchant, { v -> update { merchant = v } }, "Merchant (optional)", Modifier.fillMaxWidth()) }
                RowDivider()
                FieldRow { InlineField(m.notes, { v -> update { notes = v } }, "Notes", Modifier.fillMaxWidth(), singleLine = false) }
            }
            m.validationMessage?.let { message ->
                GroupedSection {
                    Row(Modifier.padding(16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Icon(Icons.Default.Info, null, tint = c.secondaryLabel, modifier = Modifier.size(18.dp))
                        Text(message, style = IosType.footnote, color = c.secondaryLabel, modifier = Modifier.testTag("validationMessage"))
                    }
                }
            }
        }
    }
}

@Composable
private fun RateRow(m: ExpenseEditorModel, onChange: () -> Unit, reload: () -> Unit) {
    val c = Theme.colors
    Column(Modifier.padding(horizontal = 16.dp, vertical = 10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("1 ${m.currency.rawValue} =", style = IosType.body, color = c.label)
            Box(Modifier.weight(1f).padding(horizontal = 8.dp)) {
                androidx.compose.runtime.key(m.exchangeRate) { DecimalField(m.exchangeRate, "Rate", 8, Modifier.fillMaxWidth()) { m.exchangeRate = it; m.rateStatus = ExpenseEditorModel.RateStatus.Manual; onChange() } }
            }
            Text(m.trip.baseCurrency.rawValue, style = IosType.body, color = c.label)
            Icon(Icons.Default.Refresh, "Fetch exchange rate", tint = c.brand, modifier = Modifier.padding(start = 8.dp).clickable(onClick = reload))
        }
        val status = m.rateStatus
        val text = when (status) {
            ExpenseEditorModel.RateStatus.Loading -> "Fetching rate…"
            is ExpenseEditorModel.RateStatus.Loaded -> "Rate from ${status.provider} for ${Dates.abbreviated(status.asOf)}. Saved with this expense."
            is ExpenseEditorModel.RateStatus.Failed -> status.message
            ExpenseEditorModel.RateStatus.Manual -> "Manual rate. It’s saved with this expense and never recalculated."
            ExpenseEditorModel.RateStatus.NotNeeded -> null
        }
        text?.let { Text(it, style = IosType.caption, color = if (status is ExpenseEditorModel.RateStatus.Failed) c.warning else c.secondaryLabel) }
        m.baseAmount?.let { Text("≈ ${it.formatted()} in trip currency", style = IosType.caption.copy(fontWeight = FontWeight.Bold), color = c.label) }
    }
}

@Composable
private fun SplitSection(m: ExpenseEditorModel, onChange: () -> Unit) {
    val c = Theme.colors
    GroupedSection("Split") {
        val methods = if (m.splitMethod == SplitMethod.ITEMIZED) SplitMethod.manual + SplitMethod.ITEMIZED else SplitMethod.manual
        PickerRow("Split", m.splitMethod, methods, { it.title }) { m.setSplitMethod(it); onChange() }
        if (m.splitMethod == SplitMethod.ITEMIZED) m.itemized?.let { src ->
            RowDivider()
            Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
                src.items.forEach { item ->
                    Row { Text(item.name, style = IosType.footnote, color = c.label, modifier = Modifier.weight(1f)); Text(Money(item.amountMinor, m.currency).formatted(), style = IosType.footnote, color = c.secondaryLabel) }
                    Text(item.assignees.joinToString(", ") { m.trip.nameOf(it.participantId) }.ifEmpty { "Unassigned" }, style = IosType.caption2, color = c.secondaryLabel)
                }
            }
        }
        val shares = m.allocation.getOrNull() ?: emptyMap()
        m.participants.forEach { person ->
            RowDivider()
            val included = person.id in m.included
            Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp).testTag("split-${person.displayName}"), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Box(Modifier.size(44.dp).clickable(enabled = m.splitMethod != SplitMethod.ITEMIZED) { m.toggle(person.id); onChange() }, contentAlignment = Alignment.Center) {
                    Icon(if (included) Icons.Default.CheckCircle else Icons.Default.RadioButtonUnchecked, person.displayName, tint = if (included) c.brand else c.secondaryLabel)
                }
                Text(person.displayName, style = IosType.body, color = c.label, maxLines = 1, modifier = Modifier.weight(1f))
                if (included) {
                    when (m.splitMethod) {
                        SplitMethod.EXACT -> MinorField(m.exactValues[person.id], m.currency, "0", Modifier.widthIn(max = 110.dp)) { m.exactValues[person.id] = it; onChange() }
                        SplitMethod.PERCENTAGE -> Row(verticalAlignment = Alignment.CenterVertically) {
                            DecimalField(m.percentValues[person.id], "0", 4, Modifier.widthIn(max = 70.dp)) { m.percentValues[person.id] = it; onChange() }
                            Text("%", color = c.secondaryLabel)
                        }
                        SplitMethod.SHARES -> DecimalField(m.shareValues[person.id], "1", 3, Modifier.widthIn(max = 60.dp)) { m.shareValues[person.id] = it; onChange() }
                        SplitMethod.ADJUSTMENT -> MinorField(m.adjustmentValues[person.id], m.currency, "+0", Modifier.widthIn(max = 90.dp)) { m.adjustmentValues[person.id] = it; onChange() }
                        else -> Unit
                    }
                    if (m.splitMethod != SplitMethod.EXACT) shares[person.id]?.let {
                        Text(Money(it, m.currency).formatted(), style = IosType.footnote, color = c.secondaryLabel, textAlign = TextAlign.End, modifier = Modifier.widthIn(min = 70.dp))
                    }
                }
            }
        }
        m.remainingExactMinor?.takeIf { it != 0L }?.let { WarningLine("${Money(it, m.currency).formatted()} left to assign") }
        m.remainingPercent?.takeIf { it.signum() != 0 }?.let { WarningLine("${it.stripTrailingZeros().toPlainString()}% left to assign") }
    }
}

@Composable
private fun WarningLine(text: String) {
    val c = Theme.colors
    RowDivider()
    Row(Modifier.padding(16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Icon(Icons.Default.ErrorOutline, null, tint = c.warning, modifier = Modifier.size(18.dp))
        Text(text, style = IosType.footnote, color = c.warning)
    }
}
