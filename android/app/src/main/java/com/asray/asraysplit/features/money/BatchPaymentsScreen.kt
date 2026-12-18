package com.asray.asraysplit.features.money

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.HelpOutline
import androidx.compose.material.icons.filled.AddCircleOutline
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Error
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.unit.dp
import com.asray.asraysplit.app.LocalAppModel
import com.asray.asraysplit.app.LocalNav
import com.asray.asraysplit.app.LocalStore
import com.asray.asraysplit.core.model.ParticipantID
import com.asray.asraysplit.core.model.PaymentMethod
import com.asray.asraysplit.core.model.PaymentParseResult
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.core.money.Money
import com.asray.asraysplit.features.money.BatchPaymentsModel.Phase
import com.asray.asraysplit.features.money.BatchPaymentsModel.Row
import com.asray.asraysplit.features.money.BatchPaymentsModel.RowStatus
import com.asray.asraysplit.ui.components.ErrorBanner
import com.asray.asraysplit.ui.components.FieldRow
import com.asray.asraysplit.ui.components.GroupedSection
import com.asray.asraysplit.ui.components.InlineField
import com.asray.asraysplit.ui.components.ListRow
import com.asray.asraysplit.ui.components.MoneyField
import com.asray.asraysplit.ui.components.NavBar
import com.asray.asraysplit.ui.components.PickerRow
import com.asray.asraysplit.ui.components.PrimaryButton
import com.asray.asraysplit.ui.components.RowDivider
import com.asray.asraysplit.ui.components.Screen
import com.asray.asraysplit.ui.components.Toast
import com.asray.asraysplit.ui.theme.IosType
import com.asray.asraysplit.ui.theme.Theme
import kotlinx.coroutines.launch
import java.util.UUID

/** "Record several payments": write or dictate who paid whom, review what was read, record them all. Same flow as iOS. */
@Composable
fun BatchPaymentsScreen(tripId: UUID) {
    val app = LocalAppModel.current
    val store = LocalStore.current
    val nav = LocalNav.current
    val tripState by store.state.collectAsState()
    val trip = tripState.trip(tripId) ?: return
    val model = remember(tripId) {
        BatchPaymentsModel(trip,
            parse = { text -> store.backend.ledger.parsePayments(trip.id, text) },
            record = { payload -> store.recordSettlement(payload, trip) })
    }
    val state by model.state.collectAsState()
    val scope = rememberCoroutineScope()
    val count = state.remaining.size
    val recordTitle = if (count == 1) "Record 1 payment" else "Record $count payments"

    fun record() = scope.launch {
        val recorded = model.recordAll()
        if (model.state.value.phase == Phase.DONE) {
            app.show(Toast(if (recorded == 1) "1 payment recorded" else "$recorded payments recorded"))
            nav.popBackStack()
        }
    }

    Screen(Modifier.imePadding()) {
        NavBar("Record several payments", onBack = { nav.popBackStack() }, backLabel = "Cancel")
        Column(Modifier.verticalScroll(rememberScrollState()).testTag("batchPayments")) {
            state.error?.let { ErrorBanner(it, Modifier.padding(start = 16.dp, end = 16.dp, bottom = 16.dp)) }
            if (state.phase == Phase.INPUT || state.phase == Phase.READING) {
                ComposeSection(state, model::setText)
                GroupedSection(footer = "You’ll check every payment before anything is recorded.") {
                    ListRow(if (state.phase == Phase.READING) "Reading payments…" else "Read payments",
                        icon = Icons.Default.AutoAwesome, titleColor = if (state.canRead) Theme.colors.brand else Theme.colors.tertiaryLabel,
                        modifier = Modifier.testTag("readPayments"),
                        trailing = if (state.phase == Phase.READING) { { CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp) } } else null,
                        onClick = if (state.canRead) { { scope.launch { model.read() } } } else null)
                }
            } else {
                ReviewContent(trip, state, model)
                Column(Modifier.padding(horizontal = 16.dp)) {
                    when {
                        state.isRecording -> Text("Recording ${state.recordedCount} of ${state.rows.size}…", style = IosType.footnote, color = Theme.colors.secondaryLabel,
                            modifier = Modifier.padding(start = 16.dp, bottom = 8.dp))
                        !state.canRecord && state.remaining.isNotEmpty() -> Text("Fix the highlighted payments to record them.", style = IosType.footnote,
                            color = Theme.colors.secondaryLabel, modifier = Modifier.padding(start = 16.dp, bottom = 8.dp))
                    }
                    if (state.remaining.isNotEmpty()) PrimaryButton(recordTitle, enabled = state.canRecord, modifier = Modifier.testTag("recordPayments")) { record() }
                    Spacer(Modifier.height(32.dp))
                }
            }
        }
    }
}

@Composable
private fun ComposeSection(state: BatchPaymentsModel.State, onChange: (String) -> Unit) {
    val c = Theme.colors
    GroupedSection("Who paid whom?") {
        // Top-aligned multiline editor (InlineField centres its text, which suits single lines only).
        BasicTextField(state.text, onChange, textStyle = IosType.body.copy(color = c.label), cursorBrush = SolidColor(c.brand),
            modifier = Modifier.fillMaxWidth().heightIn(min = 180.dp).padding(horizontal = 16.dp, vertical = 12.dp).testTag("batchText")
                .semantics { contentDescription = "Payments. Write who paid whom and how much, one payment per line or separated by commas." },
            decorationBox = { inner ->
                Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.TopStart) {
                    if (state.text.isEmpty()) Text(PLACEHOLDER, style = IosType.body, color = c.tertiaryLabel)
                    inner()
                }
            })
    }
    Column(Modifier.padding(start = 32.dp, end = 32.dp, top = 0.dp, bottom = 22.dp).offset(y = (-16).dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text("Write them however you like: names, amounts, Venmo or cash. “Me” and “I” mean you.", style = IosType.footnote, color = c.secondaryLabel)
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Icon(Icons.Default.Mic, null, tint = c.secondaryLabel, modifier = Modifier.size(16.dp))
            Text("Tap the microphone on the keyboard to say them instead.", style = IosType.footnote, color = c.secondaryLabel)
        }
        if (state.isTooLong) Text("That’s too long. Keep it under ${PaymentParseResult.MAX_TEXT_LENGTH} characters.", style = IosType.footnote, color = c.negative)
    }
}

@Composable
private fun ReviewContent(trip: Trip, state: BatchPaymentsModel.State, model: BatchPaymentsModel) {
    val c = Theme.colors
    if (state.unparsed.isNotEmpty()) GroupedSection("Couldn’t read", footer = "Fix these in your text, or add them below.") {
        state.unparsed.forEach { line ->
            ListRow(line, icon = Icons.AutoMirrored.Filled.HelpOutline, iconTint = c.secondaryLabel, titleColor = c.secondaryLabel)
            RowDivider(54.dp)
        }
        ListRow("Edit text and read again", titleColor = if (state.isRecording) c.tertiaryLabel else c.brand,
            onClick = if (state.isRecording) null else model::editText)
    }
    if (state.rows.isEmpty()) GroupedSection {
        ListRow("No payments found. Try lines like “Maya paid Sam 40”.", titleColor = c.secondaryLabel)
        RowDivider()
        ListRow("Edit text", titleColor = c.brand, onClick = model::editText)
    }
    state.rows.forEachIndexed { i, row ->
        key(row.id) { RowEditor(trip, i + 1, row, locked = state.isRecording || row.isRecorded, model) }
    }
    GroupedSection {
        ListRow("Add a payment", icon = Icons.Default.AddCircleOutline, titleColor = if (state.isRecording) c.tertiaryLabel else c.brand,
            modifier = Modifier.testTag("addPayment"), onClick = if (state.isRecording) null else model::addRow)
    }
}

@Composable
private fun RowEditor(trip: Trip, index: Int, row: Row, locked: Boolean, model: BatchPaymentsModel) {
    val c = Theme.colors
    val people = listOf<ParticipantID?>(null) + trip.activeParticipants.map { it.id }
    fun name(id: ParticipantID?) = id?.let { trip.nameOf(it) } ?: "Choose"
    val highlight = row.needsCheck && !row.isRecorded
    Column(Modifier.testTag("paymentRow${index - 1}")) {
        Row(Modifier.fillMaxWidth().padding(start = 32.dp, end = 20.dp, top = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text("PAYMENT $index", style = IosType.footnote, color = c.secondaryLabel)
                if (row.sourceText.isNotBlank()) Text("“${row.sourceText}”", style = IosType.footnote.copy(fontStyle = FontStyle.Italic), color = c.secondaryLabel, maxLines = 3)
            }
            if (!locked) IconButton({ model.delete(row.id) }, Modifier.size(36.dp).testTag("deleteRow${index - 1}")) {
                Icon(Icons.Default.Delete, "Remove payment $index", tint = c.negative, modifier = Modifier.size(20.dp))
            }
        }
        GroupedSection(modifier = Modifier.padding(top = 6.dp)) {
            Column(if (highlight) Modifier.background(c.warning.copy(alpha = 0.12f)) else Modifier) {
                if (highlight) {
                    ListRow("Check this one: the names or amount weren’t clear.", icon = Icons.Default.Warning, iconTint = c.warning, titleColor = c.warning)
                    RowDivider()
                }
                if (locked) {
                    ListRow("From", value = name(row.from)); RowDivider()
                    ListRow("To", value = name(row.to)); RowDivider()
                    ListRow("Amount", value = row.amountMinor?.let { Money(it, trip.baseCurrency).formatted() } ?: ""); RowDivider()
                    ListRow("Method", value = row.method.title)
                    if (row.note.isNotBlank()) { RowDivider(); ListRow(row.note, titleColor = c.secondaryLabel) }
                } else {
                    PickerRow("From", row.from, people, ::name) { model.setFrom(row.id, it) }
                    RowDivider()
                    PickerRow("To", row.to, people, ::name) { model.setTo(row.id, it) }
                    RowDivider()
                    MoneyField("Amount", row.amountMinor, trip.baseCurrency, modifier = Modifier.testTag("rowAmount${index - 1}")) { model.setAmount(row.id, it) }
                    RowDivider()
                    PickerRow("Method", row.method, PaymentMethod.entries.toList(), { it.title }) { model.setMethod(row.id, it) }
                    RowDivider()
                    FieldRow { InlineField(row.note, { model.setNote(row.id, it) }, "Note (optional)", Modifier.fillMaxWidth()) }
                }
                StatusRow(row)
            }
        }
    }
}

@Composable
private fun StatusRow(row: Row) {
    val c = Theme.colors
    when (row.status) {
        RowStatus.RECORDED -> { RowDivider(); ListRow("Recorded", icon = Icons.Default.CheckCircle, iconTint = c.positive, titleColor = c.positive) }
        RowStatus.RECORDING -> { RowDivider(); ListRow("Recording…", leading = { CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp) }) }
        RowStatus.FAILED -> { RowDivider(); ListRow(row.error?.userMessage ?: "Didn’t record", icon = Icons.Default.Error, iconTint = c.negative, titleColor = c.negative) }
        RowStatus.PENDING -> row.problem?.let {
            RowDivider()
            ListRow(it, icon = Icons.Outlined.Info, iconTint = c.secondaryLabel, titleColor = c.secondaryLabel)
        }
    }
}

private const val PLACEHOLDER = "maya venmo'd sam 40, jordan paid me back 25 cash, sam paid maya 12.50 for tapas"
