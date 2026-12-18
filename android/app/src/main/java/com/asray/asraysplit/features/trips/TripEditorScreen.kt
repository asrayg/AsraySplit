package com.asray.asraysplit.features.trips

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Photo
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.asray.asraysplit.app.LocalAppModel
import com.asray.asraysplit.app.LocalNav
import com.asray.asraysplit.app.LocalStore
import com.asray.asraysplit.app.Routes
import com.asray.asraysplit.core.model.TripDraft
import com.asray.asraysplit.core.model.TripRole
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.core.support.asAppError
import com.asray.asraysplit.features.auth.CurrencyPicker
import com.asray.asraysplit.ui.components.BarButton
import com.asray.asraysplit.ui.components.DateRow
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
import com.asray.asraysplit.ui.components.ToggleRow
import com.asray.asraysplit.ui.components.TripIconView
import com.asray.asraysplit.ui.theme.IosType
import com.asray.asraysplit.ui.theme.Theme
import com.asray.asraysplit.ui.theme.fromHex
import kotlinx.coroutines.launch
import java.io.ByteArrayOutputStream
import java.time.ZoneId
import java.util.UUID

object TripIcon {
    val quickPicks = listOf("✈️", "🏝️", "⛷️", "🚗", "🏕️", "🏙️", "🎉", "🏠", "🚆", "🗺️")
    val colors = listOf("23C58A", "3B82F6", "8B5CF6", "EC4899", "F97316", "EAB308", "14B8A6", "64748B")
    const val PHOTO_SIZE = 512

    /** Center-crops to a square, downscales to 512px and re-encodes as JPEG (drops EXIF/GPS). */
    fun preparePhoto(bytes: ByteArray): ByteArray? {
        val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return null
        val side = minOf(bitmap.width, bitmap.height)
        val square = Bitmap.createBitmap(bitmap, (bitmap.width - side) / 2, (bitmap.height - side) / 2, side, side)
        val target = minOf(side, PHOTO_SIZE)
        val scaled = Bitmap.createScaledBitmap(square, target, target, true)
        for (q in listOf(85, 70, 55)) {
            val out = ByteArrayOutputStream()
            scaled.compress(Bitmap.CompressFormat.JPEG, q, out)
            if (out.size() <= 2 * 1024 * 1024) return out.toByteArray()
        }
        return null
    }
}

@Composable
fun TripEditorScreen(tripId: UUID?) {
    val app = LocalAppModel.current
    val store = LocalStore.current
    val nav = LocalNav.current
    val c = Theme.colors
    val context = LocalContext.current
    val state by store.state.collectAsState()
    val existing = tripId?.let { state.trip(it) }
    val profile by app.profile.collectAsState()
    var draft by remember { mutableStateOf(existing?.let { TripDraft.from(it) } ?: TripDraft(baseCurrency = profile?.defaultCurrency ?: com.asray.asraysplit.core.money.CurrencyCode.deviceDefault())) }
    var hasDates by remember { mutableStateOf(existing == null || existing.startDate != null) }
    var customEmoji by remember { mutableStateOf("") }
    var guestName by remember { mutableStateOf("") }
    val guests = remember { mutableStateListOf<String>() }
    var error by remember { mutableStateOf<AppError?>(null) }
    var saving by remember { mutableStateOf(false) }
    var photo by remember { mutableStateOf<ByteArray?>(null) }
    var removePhoto by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val canEditIcon = existing == null || existing.canManage(TripRole.ADMIN)
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        uri ?: return@rememberLauncherForActivityResult
        val bytes = context.contentResolver.openInputStream(uri)?.use { it.readBytes() } ?: return@rememberLauncherForActivityResult
        photo = TripIcon.preparePhoto(bytes); removePhoto = false
    }

    fun addGuest() { val name = guestName.trim(); if (name.isNotEmpty() && name !in guests) guests += name; guestName = "" }

    fun save() = scope.launch {
        saving = true
        try {
            val final = draft.copy(startDate = if (hasDates) draft.startDate ?: java.time.LocalDate.now() else null, endDate = if (hasDates) draft.endDate ?: java.time.LocalDate.now() else null,
                guestNames = guests.toList())
            if (existing == null) {
                val trip = store.createTrip(final)
                photo?.let { runCatching { store.setTripIcon(trip.id, it) } }
                nav.popBackStack(); nav.navigate(Routes.trip(trip.id))
            } else {
                store.updateTrip(final, existing.revision)
                if (photo != null) store.setTripIcon(existing.id, photo) else if (removePhoto && existing.iconPath != null) store.setTripIcon(existing.id, null)
                nav.popBackStack()
            }
        } catch (t: Throwable) { error = t.asAppError }
        saving = false
    }

    Screen(Modifier.imePadding()) {
        NavBar(if (existing == null) "New trip" else "Edit trip", onBack = { nav.popBackStack() }, backLabel = "Cancel") {
            BarButton(if (existing == null) "Create" else "Save", bold = true, enabled = draft.trimmedName.isNotEmpty() && !saving) { save() }
        }
        Column(Modifier.verticalScroll(rememberScrollState())) {
            error?.let { ErrorBanner(it, Modifier.padding(16.dp)) }
            GroupedSection("Trip") {
                FieldRow { InlineField(draft.name, { draft = draft.copy(name = it.take(80)) }, "Trip name", Modifier.fillMaxWidth().testTag("tripName")) }
            }
            GroupedSection("Icon", footer = if (!canEditIcon) "Only the trip’s organizers can change its icon." else null) {
                Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                    if (photo != null) {
                        androidx.compose.foundation.Image(BitmapFactory.decodeByteArray(photo, 0, photo!!.size).asImageBitmap(), null,
                            Modifier.size(64.dp).clip(androidx.compose.foundation.shape.RoundedCornerShape(17.dp)), contentScale = androidx.compose.ui.layout.ContentScale.Crop)
                    } else TripIconView(draft.emoji, if (removePhoto) null else existing?.iconPath, 64.dp)
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        InlineField(customEmoji, { v -> val t = v.trim(); if (t.isNotEmpty()) { draft = draft.copy(emoji = t.takeLastCodePoints()); } ; customEmoji = "" }, "Any emoji", Modifier.fillMaxWidth())
                        if (canEditIcon) Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                            Text(if (photo != null || (existing?.iconPath != null && !removePhoto)) "Change photo" else "Use a photo", style = IosType.subheadline, color = c.brand,
                                modifier = Modifier.clickable { picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) })
                            if (photo != null || (existing?.iconPath != null && !removePhoto)) Text("Remove", style = IosType.subheadline, color = c.negative,
                                modifier = Modifier.clickable { photo = null; removePhoto = true })
                        }
                    }
                }
                RowDivider()
                FlowRow(Modifier.padding(8.dp)) {
                    TripIcon.quickPicks.forEach { e ->
                        Box(Modifier.clip(CircleShape).background(if (draft.emoji == e) c.brand.copy(alpha = 0.2f) else Color.Transparent).clickable { draft = draft.copy(emoji = e); photo = null }.padding(8.dp)) {
                            Text(e, fontSize = 24.sp)
                        }
                    }
                }
            }
            GroupedSection("Color") {
                Row(Modifier.padding(16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    TripIcon.colors.forEach { hex ->
                        Box(Modifier.size(30.dp).clip(CircleShape).background(Color.fromHex(hex))
                            .let { if (draft.colorHex.equals(hex, true)) it.border(3.dp, c.label, CircleShape) else it }.clickable { draft = draft.copy(colorHex = hex) })
                    }
                }
            }
            GroupedSection("Dates") {
                ToggleRow("Set trip dates", hasDates) { hasDates = it }
                if (hasDates) {
                    RowDivider(); DateRow("Starts", draft.startDate ?: java.time.LocalDate.now()) { d -> draft = draft.copy(startDate = d, endDate = maxOf(d, draft.endDate ?: d)) }
                    RowDivider(); DateRow("Ends", draft.endDate ?: java.time.LocalDate.now()) { d -> draft = draft.copy(endDate = maxOf(d, draft.startDate ?: d)) }
                }
                RowDivider()
                val zones = remember { (listOf(ZoneId.systemDefault().id) + ZoneId.getAvailableZoneIds().filter { it.contains('/') && !it.startsWith("Etc") && !it.startsWith("SystemV") }.sorted()).distinct() }
                PickerRow("Time zone", draft.timezone, (listOf(draft.timezone) + zones).distinct(), { it.replace('_', ' ') }) { draft = draft.copy(timezone = it) }
            }
            GroupedSection("Money", footer = "Balances are shown in the trip currency. Expenses in other currencies are converted with the rate saved on each expense.") {
                CurrencyPicker(draft.baseCurrency, "Trip currency") { draft = draft.copy(baseCurrency = it) }
                RowDivider()
                MoneyField("Budget (optional)", draft.budgetMinor, draft.baseCurrency) { draft = draft.copy(budgetMinor = it?.takeIf { v -> v > 0 }) }
            }
            if (existing == null) GroupedSection("Travelers", footer = "Add people now even if they never install the app. Anyone you invite later can claim their name.") {
                guests.forEach { g -> ListRow(g, trailing = { Text("Remove", style = IosType.subheadline, color = c.negative, modifier = Modifier.clickable { guests.remove(g) }) }); RowDivider() }
                FieldRow {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        InlineField(guestName, { guestName = it }, "Add a traveler’s name", Modifier.weight(1f).testTag("guestName"))
                        Text("Add", style = IosType.body, color = if (guestName.isBlank()) c.tertiaryLabel else c.brand, modifier = Modifier.clickable(enabled = guestName.isNotBlank()) { addGuest() }.padding(start = 12.dp))
                    }
                }
            }
        }
    }
}

private fun String.takeLastCodePoints(): String {
    // Keep the last user-perceived character (emoji may be several code points).
    val it = java.text.BreakIterator.getCharacterInstance()
    it.setText(this)
    val end = it.last()
    val start = it.previous()
    return if (start == java.text.BreakIterator.DONE) this else substring(start, end)
}
