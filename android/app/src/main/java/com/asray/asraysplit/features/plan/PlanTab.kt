package com.asray.asraysplit.features.plan

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Alarm
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.CalendarMonth
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Place
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.asray.asraysplit.app.LocalAppModel
import com.asray.asraysplit.app.LocalStore
import com.asray.asraysplit.core.model.ItineraryDay
import com.asray.asraysplit.core.model.ItineraryItem
import com.asray.asraysplit.core.model.ItineraryLimits
import com.asray.asraysplit.core.model.ItinerarySave
import com.asray.asraysplit.core.model.ItinerarySourceKind
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.core.model.TripItinerary
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.core.support.asAppError
import com.asray.asraysplit.ui.components.BarButton
import com.asray.asraysplit.ui.components.EmptyState
import com.asray.asraysplit.ui.components.ErrorBanner
import com.asray.asraysplit.ui.components.FieldRow
import com.asray.asraysplit.ui.components.GroupedSection
import com.asray.asraysplit.ui.components.InlineField
import com.asray.asraysplit.ui.components.ListRow
import com.asray.asraysplit.ui.components.NavBar
import com.asray.asraysplit.ui.components.PrimaryButton
import com.asray.asraysplit.ui.components.RowDivider
import com.asray.asraysplit.ui.components.SecondaryButton
import com.asray.asraysplit.ui.components.Toast
import com.asray.asraysplit.ui.theme.IosType
import com.asray.asraysplit.ui.theme.Theme
import kotlinx.coroutines.launch
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle

object ItinerarySourceLabel {
    fun text(kind: ItinerarySourceKind, ref: String?) = when (kind) {
        ItinerarySourceKind.GOOGLE_DOC -> "Imported from a Google Doc."
        ItinerarySourceKind.PDF -> ref?.let { "Imported from $it." } ?: "Imported from a PDF."
        ItinerarySourceKind.IMAGES -> "Imported from screenshots."
        ItinerarySourceKind.TEXT -> "Imported from pasted text."
        ItinerarySourceKind.MANUAL -> "Added by hand."
    }
}

/** Clamps a parsed or hand-edited itinerary to the server's limits (iOS `ItineraryValidator`, simplified). */
object ItineraryValidator {
    fun clean(days: List<ItineraryDay>): List<ItineraryDay> = days.take(ItineraryLimits.MAX_DAYS).map { d ->
        d.copy(title = d.title?.trim()?.take(ItineraryLimits.MAX_TITLE)?.ifEmpty { null },
            items = d.items.take(ItineraryLimits.MAX_ITEMS_PER_DAY).mapNotNull { i ->
                val title = i.title.trim().take(ItineraryLimits.MAX_TITLE)
                if (title.isEmpty()) null else i.copy(title = title, time = i.time?.trim()?.take(ItineraryLimits.MAX_TIME)?.ifEmpty { null },
                    place = i.place?.trim()?.take(ItineraryLimits.MAX_PLACE)?.ifEmpty { null }, notes = i.notes?.trim()?.take(ItineraryLimits.MAX_NOTES)?.ifEmpty { null })
            })
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PlanTab(trip: Trip, onBack: () -> Unit) {
    val app = LocalAppModel.current
    val store = LocalStore.current
    val c = Theme.colors
    val context = LocalContext.current
    var itinerary by remember { mutableStateOf<TripItinerary?>(null) }
    var loadError by remember { mutableStateOf<AppError?>(null) }
    var reload by remember { mutableIntStateOf(0) }
    var showImport by remember { mutableStateOf(false) }
    var editingDays by remember { mutableStateOf<List<ItineraryDay>?>(null) }
    val scope = rememberCoroutineScope()
    val canEdit = trip.canManage() && !trip.isArchived
    LaunchedEffect(trip.id, reload) {
        try { itinerary = store.backend.itinerary.fetchItinerary(trip.id); loadError = null } catch (t: Throwable) { loadError = t.asAppError }
    }

    suspend fun save(days: List<ItineraryDay>, source: ItinerarySave.Source?) {
        val current = itinerary ?: TripItinerary.empty(trip.id)
        itinerary = store.backend.itinerary.saveItinerary(ItinerarySave(trip.id, ItineraryValidator.clean(days), source), current.revision)
        app.show(Toast("Itinerary saved"))
    }

    Column(Modifier.fillMaxSize()) {
        NavBar("Itinerary", onBack = onBack, backLabel = "Trips") {
            val nav = com.asray.asraysplit.app.LocalNav.current
            com.asray.asraysplit.ui.components.BarIcon(Icons.Default.Alarm, "Alarms") { nav.navigate(com.asray.asraysplit.app.Routes.alarms(trip.id)) }
            if (canEdit && itinerary?.days?.isNotEmpty() == true) BarButton("Edit") { editingDays = itinerary?.days }
        }
        val it = itinerary
        when {
            it == null && loadError == null -> CircularProgressIndicator(Modifier.padding(32.dp).align(Alignment.CenterHorizontally), color = c.brand)
            it == null || it.days.isEmpty() -> EmptyState("No itinerary yet", Icons.Default.CalendarMonth,
                loadError?.userMessage ?: if (canEdit) "Import a Google Doc, PDF or screenshots." else "The trip organizer hasn’t added a plan yet.") {
                if (canEdit) {
                    PrimaryButton("Import itinerary", Modifier.padding(top = 8.dp)) { showImport = true }
                    SecondaryButton("Add by hand", Modifier.fillMaxWidth()) { editingDays = listOf(ItineraryDay(date = trip.startDate?.toString())) }
                }
                if (loadError != null) SecondaryButton("Try again", Modifier.fillMaxWidth()) { reload++ }
            }
            else -> Column(Modifier.verticalScroll(rememberScrollState()).testTag("itinerary")) {
                it.days.forEach { day ->
                    val date = day.day?.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.FULL)) ?: "No date"
                    GroupedSection(date.uppercase(), trailingHeader = null) {
                        day.title?.let { t -> Text(t, style = IosType.headline, color = c.label, modifier = Modifier.padding(start = 16.dp, top = 12.dp, end = 16.dp)) }
                        day.items.forEachIndexed { i, item ->
                            if (i > 0) RowDivider(100.dp) else if (day.title != null) RowDivider(16.dp)
                            Row(Modifier.fillMaxWidth().clickable(enabled = item.place != null || item.hasCoordinate) {
                                val uri = if (item.hasCoordinate) "geo:${item.latitude},${item.longitude}?q=${item.latitude},${item.longitude}(${Uri.encode(item.title)})" else "geo:0,0?q=${Uri.encode(item.place)}"
                                runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(uri))) }
                            }.padding(horizontal = 16.dp, vertical = 10.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                                Text(item.time ?: "", style = IosType.subheadline.copy(fontWeight = FontWeight.SemiBold), color = c.brand, modifier = Modifier.width(72.dp), maxLines = 2)
                                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                    Text(item.title, style = IosType.body, color = c.label)
                                    item.place?.let { p -> Row(verticalAlignment = Alignment.CenterVertically) {
                                        Icon(Icons.Default.Place, null, tint = c.secondaryLabel, modifier = Modifier.size(12.dp)); Text(" $p", style = IosType.caption, color = c.secondaryLabel)
                                    } }
                                    item.notes?.let { n -> Text(n, style = IosType.caption, color = c.secondaryLabel) }
                                }
                            }
                        }
                    }
                }
                it.sourceKind?.let { kind ->
                    GroupedSection {
                        ListRow(ItinerarySourceLabel.text(kind, it.sourceRef), titleColor = c.secondaryLabel)
                        if (kind == ItinerarySourceKind.GOOGLE_DOC && it.sourceRef != null) {
                            RowDivider(); ListRow("Open the Google Doc", titleColor = c.brand, onClick = { runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(it.sourceRef))) } })
                        }
                    }
                }
                if (canEdit) GroupedSection { ListRow("Import itinerary", icon = Icons.Default.Download, titleColor = c.brand, onClick = { showImport = true }) }
            }
        }
    }

    if (showImport) ModalBottomSheet({ showImport = false }, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = c.canvas) {
        ImportSheet(trip, onCancel = { showImport = false }) { days, text ->
            showImport = false
            scope.launch { try { save(days, ItinerarySave.Source(ItinerarySourceKind.TEXT, null, text.take(ItineraryLimits.MAX_SOURCE_TEXT))) } catch (t: Throwable) { app.report(t) } }
        }
    }
    editingDays?.let { days ->
        ModalBottomSheet({ editingDays = null }, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = c.canvas) {
            DaysEditor(days, onCancel = { editingDays = null }) { edited ->
                editingDays = null
                scope.launch { try { save(edited, itinerary?.sourceKind?.let { k -> ItinerarySave.Source(k, itinerary?.sourceRef, itinerary?.sourceText) } ?: ItinerarySave.Source(ItinerarySourceKind.MANUAL, null, null)) } catch (t: Throwable) { app.report(t) } }
            }
        }
    }
}

@Composable
private fun ImportSheet(trip: Trip, onCancel: () -> Unit, onSave: (List<ItineraryDay>, String) -> Unit) {
    val c = Theme.colors
    var text by remember { mutableStateOf("") }
    val parsed = remember(text) { ItineraryValidator.clean(ItineraryTextParser(trip.startDate, trip.endDate).parse(text)) }
    Column(Modifier.heightIn(min = 400.dp)) {
        NavBar("Import itinerary", onBack = onCancel, backLabel = "Cancel") {
            BarButton("Save", bold = true, enabled = parsed.any { it.items.isNotEmpty() }) { onSave(parsed, text) }
        }
        Column(Modifier.verticalScroll(rememberScrollState())) {
            GroupedSection("Paste your plan", footer = "Copy the text from a Google Doc, PDF, notes or a message. Dates start days; times start activities. Nothing is sent to an AI.") {
                FieldRow { InlineField(text, { text = it }, "Fri, Nov 28\n9am Breakfast @ Café\n2pm Museum", Modifier.fillMaxWidth().heightIn(min = 140.dp).testTag("importText"), singleLine = false) }
            }
            if (parsed.isNotEmpty()) GroupedSection("Preview") {
                parsed.forEach { d ->
                    ListRow(d.day?.toString() ?: d.title ?: "No date", subtitle = "${d.items.size} item(s)" + (d.title?.let { t -> " · $t" } ?: ""))
                    RowDivider()
                }
            }
        }
    }
}

@Composable
private fun DaysEditor(initial: List<ItineraryDay>, onCancel: () -> Unit, onSave: (List<ItineraryDay>) -> Unit) {
    val c = Theme.colors
    var days by remember { mutableStateOf(initial) }
    var confirmClear by remember { mutableStateOf(false) }
    Column {
        NavBar("Edit itinerary", onBack = onCancel, backLabel = "Cancel") { BarButton("Save", bold = true) { onSave(days) } }
        Column(Modifier.verticalScroll(rememberScrollState())) {
            days.forEachIndexed { di, day ->
                fun update(d: ItineraryDay) { days = days.toMutableList().also { it[di] = d } }
                GroupedSection("Day ${di + 1}") {
                    FieldRow("Date") { InlineField(day.date ?: "", { v -> update(day.copy(date = v.trim().ifEmpty { null })) }, "yyyy-mm-dd", Modifier.fillMaxWidth()) }
                    RowDivider()
                    FieldRow("Title") { InlineField(day.title ?: "", { v -> update(day.copy(title = v.ifEmpty { null })) }, "Optional", Modifier.fillMaxWidth()) }
                    day.items.forEachIndexed { ii, item ->
                        fun updateItem(i: ItineraryItem) = update(day.copy(items = day.items.toMutableList().also { it[ii] = i }))
                        RowDivider()
                        Row(Modifier.padding(horizontal = 16.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            InlineField(item.time ?: "", { v -> updateItem(item.copy(time = v.ifEmpty { null })) }, "Time", Modifier.width(72.dp))
                            Column(Modifier.weight(1f)) {
                                InlineField(item.title, { v -> updateItem(item.copy(title = v)) }, "Activity", Modifier.fillMaxWidth())
                                InlineField(item.place ?: "", { v -> updateItem(item.copy(place = v.ifEmpty { null })) }, "Place", Modifier.fillMaxWidth(), style = IosType.caption)
                            }
                            Icon(Icons.Default.Delete, "Delete", tint = c.negative, modifier = Modifier.clickable { update(day.copy(items = day.items.filterIndexed { i, _ -> i != ii })) })
                        }
                    }
                    RowDivider()
                    ListRow("Add activity", icon = Icons.Default.Add, titleColor = c.brand, onClick = { update(day.copy(items = day.items + ItineraryItem(title = ""))) })
                    RowDivider()
                    ListRow("Delete day", icon = Icons.Default.Delete, iconTint = c.negative, titleColor = c.negative, onClick = { days = days.filterIndexed { i, _ -> i != di } })
                }
            }
            GroupedSection {
                ListRow("Add day", icon = Icons.Default.Add, titleColor = c.brand, onClick = {
                    val next = days.lastOrNull()?.day?.plusDays(1)?.toString()
                    days = days + ItineraryDay(date = next)
                })
            }
        }
    }
}
