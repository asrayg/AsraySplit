package com.asray.asraysplit.features.scan

import android.graphics.Bitmap
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.CameraAlt
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.ErrorOutline
import androidx.compose.material.icons.filled.PhotoLibrary
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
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
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import com.asray.asraysplit.app.LocalAppModel
import com.asray.asraysplit.app.LocalNav
import com.asray.asraysplit.app.LocalStore
import com.asray.asraysplit.app.Routes
import com.asray.asraysplit.core.model.ExpenseCategory
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.core.money.Money
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.core.support.asAppError
import com.asray.asraysplit.ui.components.BarButton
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
import com.asray.asraysplit.ui.components.SecondaryButton
import com.asray.asraysplit.ui.components.ToggleRow
import com.asray.asraysplit.ui.components.Toast
import com.asray.asraysplit.ui.theme.IosType
import com.asray.asraysplit.ui.theme.Theme
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.util.Locale
import java.util.UUID

@Composable
fun ScanReceiptScreen(initialTripId: UUID?) {
    val app = LocalAppModel.current
    val store = LocalStore.current
    val nav = LocalNav.current
    val c = Theme.colors
    val context = LocalContext.current
    val state by store.state.collectAsState()
    var tripId by remember { mutableStateOf(initialTripId ?: state.activeTrips.singleOrNull()?.id) }
    val trip = state.trip(tripId)
    var image by remember { mutableStateOf<Bitmap?>(null) }
    var reading by remember { mutableStateOf(false) }
    var model by remember { mutableStateOf<ScanReviewModel?>(null) }
    var error by remember { mutableStateOf<AppError?>(null) }
    var duplicateWarning by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val cameraFile = remember { File(File(context.cacheDir, "camera").apply { mkdirs() }, "receipt.jpg") }
    val cameraUri = remember { FileProvider.getUriForFile(context, context.packageName + ".files", cameraFile) }

    fun process(bytes: ByteArray, t: Trip) = scope.launch {
        reading = true; error = null
        try {
            val bitmap = withContext(Dispatchers.Default) { ReceiptImageProcessor.decode(bytes) }
            image = bitmap
            val lines = runCatching { ReceiptOcr.recognizeLines(bitmap) }.getOrDefault(emptyList())
            val result = ReceiptTextParser.parse(lines, t.baseCurrency, Locale.getDefault())
            val m = ScanReviewModel(t, result, null, store.me(t)?.id)
            model = m
            // Keep the original receipt: upload it (private bucket). Offline: the expense saves without it.
            runCatching {
                val prepared = withContext(Dispatchers.Default) { ReceiptImageProcessor.prepare(bitmap) }
                val reg = store.backend.receipts.uploadReceipt(prepared, t.id)
                m.receiptId = reg.receipt.id
                duplicateWarning = reg.duplicates.isNotEmpty()
            }.onFailure { app.show(Toast("Receipt image couldn’t be uploaded; the expense will save without it.", Toast.Style.WARNING)) }
        } catch (t2: Throwable) { error = t2.asAppError }
        reading = false
    }
    val takePicture = rememberLauncherForActivityResult(ActivityResultContracts.TakePicture()) { ok ->
        if (ok && trip != null) cameraFile.readBytes().let { process(it, trip) }
    }
    val pickImage = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri: Uri? ->
        if (uri != null && trip != null) context.contentResolver.openInputStream(uri)?.use { it.readBytes() }?.let { process(it, trip) }
    }

    val m = model
    if (m != null && trip != null) { ScanReviewScreen(m, image, duplicateWarning, onCancel = { model = null; image = null }); return }

    Screen {
        NavBar("Scan receipt", onBack = { nav.popBackStack() }, backLabel = "Cancel")
        Column(Modifier.verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            error?.let { ErrorBanner(it) }
            if (trip == null) {
                Text("Which trip is this for?", style = IosType.headline, color = c.label)
                GroupedSection(modifier = Modifier.padding(0.dp)) {
                    state.activeTrips.forEachIndexed { i, t -> if (i > 0) RowDivider(); ListRow("${t.emoji} ${t.name}", chevron = true, onClick = { tripId = t.id }) }
                }
                return@Column
            }
            if (reading) {
                Column(Modifier.fillMaxWidth().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    image?.let { Image(it.asImageBitmap(), null, Modifier.height(240.dp).clip(RoundedCornerShape(12.dp)), contentScale = ContentScale.Fit) }
                    CircularProgressIndicator(color = c.brand)
                    Text("Reading receipt…", style = IosType.body, color = c.secondaryLabel)
                }
                return@Column
            }
            Text("Scan a receipt to split it item by item.", style = IosType.title3, color = c.label)
            Text("Text is read on this phone. Nothing is sent to an AI. You’ll review every item before saving, and the original photo is kept with the expense.",
                style = IosType.footnote, color = c.secondaryLabel)
            PrimaryButton("Take photo", icon = Icons.Default.CameraAlt) { takePicture.launch(cameraUri) }
            SecondaryButton("Choose from library", Modifier.fillMaxWidth(), icon = Icons.Default.PhotoLibrary) { pickImage.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }
            SecondaryButton("Enter items by hand", Modifier.fillMaxWidth(), icon = Icons.Default.Edit) {
                model = ScanReviewModel(trip, ReceiptScanResult(currency = trip.baseCurrency, items = listOf(ReceiptScanResult.Item(name = "", amountMinor = 0)), confidence = 1.0,
                    source = ReceiptScanResult.Source.MANUAL), null, store.me(trip)?.id)
            }
        }
    }
}

@Composable
private fun ScanReviewScreen(m: ScanReviewModel, image: Bitmap?, duplicate: Boolean, onCancel: () -> Unit) {
    val app = LocalAppModel.current
    val store = LocalStore.current
    val nav = LocalNav.current
    val c = Theme.colors
    val trip = m.trip
    var tick by remember { mutableIntStateOf(0) }
    var saving by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<AppError?>(null) }
    val scope = rememberCoroutineScope()
    tick
    fun changed() { tick++ }
    val currency = m.currency
    Screen(Modifier.imePadding()) {
        NavBar("Review receipt", onBack = onCancel, backLabel = "Back") {
            BarButton("Save", bold = true, enabled = m.blockingIssue == null && !saving) {
                scope.launch {
                    saving = true
                    try {
                        store.saveExpense(m.makePayload(), trip)
                        app.show(Toast(if (store.state.value.isOnline) "Expense saved" else "Saved offline — will sync later"))
                        nav.popBackStack()
                    } catch (t: Throwable) { error = t.asAppError }
                    saving = false
                }
            }
        }
        Column(Modifier.verticalScroll(rememberScrollState())) {
            error?.let { ErrorBanner(it, Modifier.padding(16.dp)) }
            if (duplicate) GroupedSection { ListRow("This looks like a receipt you already scanned.", icon = Icons.Default.Warning, iconTint = c.warning) }
            if (m.source != ReceiptScanResult.Source.MANUAL) GroupedSection(footer = "Read on this phone. Check every line — scanned amounts can be wrong.") {
                Row(Modifier.padding(12.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                    image?.let { Image(it.asImageBitmap(), "Receipt", Modifier.size(56.dp, 72.dp).clip(RoundedCornerShape(8.dp)), contentScale = ContentScale.Crop) }
                    Text(if (m.overallConfidence >= 0.6) "Totals add up." else "Low confidence — please check the items and totals.", style = IosType.subheadline,
                        color = if (m.overallConfidence >= 0.6) c.positive else c.warning)
                }
            }
            GroupedSection("Receipt") {
                FieldRow { InlineField(m.merchant, { m.merchant = it; changed() }, "Merchant", Modifier.fillMaxWidth()) }
                RowDivider()
                PickerRow("Paid by", m.payerId, trip.activeParticipants.map { it.id }, { id -> id?.let { trip.nameOf(it) } ?: "Choose" }) { m.payerId = it; changed() }
                RowDivider()
                PickerRow("Category", m.category, ExpenseCategory.entries.toList(), { it.title }) { m.category = it; changed() }
            }
            GroupedSection("Items", trailingHeader = { Text("Everyone shares all", style = IosType.footnote, color = c.brand, modifier = Modifier.clickable { m.assignEveryoneToAll(); changed() }) }) {
                m.lines.forEachIndexed { index, line ->
                    if (index > 0) RowDivider()
                    Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            if (line.isLowConfidence) Icon(Icons.Default.ErrorOutline, "Check this line", tint = c.warning, modifier = Modifier.size(16.dp))
                            InlineField(line.name, { v -> m.lines[index] = line.copy(name = v); changed() }, "Item", Modifier.weight(1f))
                            androidx.compose.runtime.key(line.id) {
                                AmountInput(line.amountMinor, currency, Modifier.width(100.dp)) { v -> m.lines[index] = m.lines[index].copy(amountMinor = v); changed() }
                            }
                            Icon(Icons.Default.Delete, "Delete item", tint = c.secondaryLabel, modifier = Modifier.size(20.dp).clickable { m.lines.removeAt(index); changed() })
                        }
                        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            trip.activeParticipants.forEach { p ->
                                val on = p.id in line.assignees
                                Text(p.displayName, style = IosType.caption, color = if (on) c.onBrand else c.label,
                                    modifier = Modifier.clip(RoundedCornerShape(50)).background(if (on) c.brand else c.surfaceRaised).clickable { m.toggle(p.id, line.id); changed() }
                                        .padding(horizontal = 10.dp, vertical = 5.dp))
                            }
                        }
                    }
                }
                RowDivider()
                ListRow("Add item", icon = Icons.Default.Add, titleColor = c.brand, onClick = { m.lines += ScanReviewModel.Line(name = "", amountMinor = null); changed() })
            }
            GroupedSection("Tax, tip & fees", footer = "Tax, tip and fees are shared in proportion to what each person had.") {
                MoneyField("Tax", m.taxMinor, currency) { m.taxMinor = it; changed() }
                RowDivider(); MoneyField("Service fee", m.serviceFeeMinor, currency) { m.serviceFeeMinor = it; changed() }
                RowDivider(); MoneyField("Tip", m.tipMinor, currency) { m.tipMinor = it; changed() }
                RowDivider(); MoneyField("Discount", m.discountMinor, currency) { m.discountMinor = it; changed() }
                RowDivider(); MoneyField("Printed total", m.declaredTotalMinor, currency) { m.declaredTotalMinor = it; m.acceptDiscrepancy = false; changed() }
                m.shortfallMinor?.let { gap ->
                    RowDivider()
                    Row(Modifier.padding(16.dp), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                        Text("${Money(gap, currency).formatted()} short:", style = IosType.footnote, color = c.warning)
                        Text("Add as tax", style = IosType.footnote, color = c.brand, modifier = Modifier.clickable { m.addShortfallAsTax(); changed() })
                        Text("Add as tip", style = IosType.footnote, color = c.brand, modifier = Modifier.clickable { m.addShortfallAsTip(); changed() })
                    }
                }
            }
            GroupedSection("Total") {
                ListRow("Items", value = Money(m.itemsSum, currency).formatted())
                RowDivider()
                ListRow("Total", value = Money(m.computedTotal, currency).formatted())
                m.discrepancies.forEach { d -> RowDivider(); ListRow(d.message, icon = Icons.Default.Warning, iconTint = c.warning, titleColor = c.warning) }
                if (m.discrepancies.isNotEmpty()) { RowDivider(); ToggleRow("Save anyway with this difference", m.acceptDiscrepancy) { m.acceptDiscrepancy = it; changed() } }
            }
            val shares = m.perPerson
            if (shares.isNotEmpty()) GroupedSection("Each person") {
                shares.entries.sortedByDescending { it.value }.forEachIndexed { i, (id, minor) ->
                    if (i > 0) RowDivider()
                    ListRow(trip.nameOf(id), value = Money(minor, currency).formatted())
                }
            }
            m.blockingIssue?.let { Text(it, style = IosType.footnote, color = c.secondaryLabel, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth().padding(16.dp)) }
        }
    }
}

@Composable
private fun AmountInput(value: Long?, currency: com.asray.asraysplit.core.money.CurrencyCode, modifier: Modifier, onChange: (Long?) -> Unit) {
    val parser = remember { com.asray.asraysplit.core.money.MoneyParser() }
    var text by remember { mutableStateOf(value?.let { parser.editableString(Money(it, currency)) } ?: "") }
    InlineField(text, { v -> text = v; onChange(if (v.isBlank()) null else runCatching { parser.parse(v, currency, allowNegative = true).minorUnits }.getOrNull()) },
        "0.00", modifier, keyboardType = androidx.compose.ui.text.input.KeyboardType.Decimal, align = TextAlign.End)
}
