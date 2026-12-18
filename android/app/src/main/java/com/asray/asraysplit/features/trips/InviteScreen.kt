package com.asray.asraysplit.features.trips

import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Share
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.asray.asraysplit.app.AppConfig
import com.asray.asraysplit.app.LocalAppModel
import com.asray.asraysplit.app.LocalNav
import com.asray.asraysplit.app.LocalStore
import com.asray.asraysplit.core.model.TripInvite
import com.asray.asraysplit.core.model.TripRole
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.core.support.asAppError
import com.asray.asraysplit.ui.components.BarButton
import com.asray.asraysplit.ui.components.Dates
import com.asray.asraysplit.ui.components.ErrorBanner
import com.asray.asraysplit.ui.components.GroupedSection
import com.asray.asraysplit.ui.components.ListRow
import com.asray.asraysplit.ui.components.NavBar
import com.asray.asraysplit.ui.components.PickerRow
import com.asray.asraysplit.ui.components.RowDivider
import com.asray.asraysplit.ui.components.Screen
import com.asray.asraysplit.ui.components.Toast
import com.asray.asraysplit.ui.theme.IosType
import com.asray.asraysplit.ui.theme.Theme
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import kotlinx.coroutines.launch
import java.util.UUID

fun qrBitmap(text: String, size: Int = 600): Bitmap {
    val matrix = QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, size, size, mapOf(EncodeHintType.MARGIN to 1))
    val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.RGB_565)
    for (x in 0 until size) for (y in 0 until size) bitmap.setPixel(x, y, if (matrix[x, y]) android.graphics.Color.BLACK else android.graphics.Color.WHITE)
    return bitmap
}

@Composable
fun InviteScreen(tripId: UUID) {
    val app = LocalAppModel.current
    val store = LocalStore.current
    val nav = LocalNav.current
    val c = Theme.colors
    val context = LocalContext.current
    val state by store.state.collectAsState()
    val trip = state.trip(tripId) ?: return
    var invite by remember { mutableStateOf<TripInvite?>(null) }
    var role by remember { mutableStateOf(TripRole.MEMBER) }
    var hours by remember { mutableIntStateOf(168) }
    var maxUses by remember { mutableIntStateOf(10) }
    var reservedFor by remember { mutableStateOf<UUID?>(null) }
    var working by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<AppError?>(null) }
    val scope = rememberCoroutineScope()
    val guests = trip.activeParticipants.filter { it.isGuest }

    Screen {
        NavBar("Invite", onBack = { nav.popBackStack() }) { BarButton("Done", bold = true) { nav.popBackStack() } }
        Column(Modifier.verticalScroll(rememberScrollState())) {
            error?.let { ErrorBanner(it, Modifier.padding(16.dp)) }
            val current = invite
            if (current != null) {
                val url = AppConfig.inviteLink(current.token)
                GroupedSection(footer = "Anyone with this link or code can join until it expires. You can revoke it at any time.") {
                    Column(Modifier.fillMaxWidth().padding(16.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        val qr = remember(url) { qrBitmap(url).asImageBitmap() }
                        Box(Modifier.clip(RoundedCornerShape(16.dp)).background(Color.White).padding(12.dp)) { Image(qr, "QR code", Modifier.size(220.dp)) }
                        SelectionContainer { Text(current.displayCode, style = IosType.title1.copy(fontFamily = FontFamily.Monospace, fontWeight = FontWeight.Bold), color = c.label, modifier = Modifier.testTag("inviteCode")) }
                        Text("Expires ${Dates.dateTime(current.expiresAt)} · up to ${current.maxUses} use(s)", style = IosType.footnote, color = c.secondaryLabel)
                    }
                    RowDivider()
                    ListRow("Share invite link", icon = Icons.Default.Share, titleColor = c.brand, onClick = {
                        val send = Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"; putExtra(Intent.EXTRA_SUBJECT, "Join ${trip.name}")
                            putExtra(Intent.EXTRA_TEXT, "Join “${trip.name}” on AsraySplit: $url — or enter code ${current.displayCode}")
                        }
                        context.startActivity(Intent.createChooser(send, null))
                    })
                }
                GroupedSection {
                    ListRow("Revoke invite", titleColor = c.negative, onClick = {
                        scope.launch {
                            try { store.backend.trips.revokeInvite(current.id); invite = null; app.show(Toast("Invite revoked")) } catch (t: Throwable) { error = t.asAppError }
                        }
                    })
                }
            } else {
                GroupedSection("Access") {
                    if (trip.canManage(TripRole.ADMIN)) {
                        PickerRow("Role", role, listOf(TripRole.MEMBER, TripRole.ADMIN), { it.title }) { role = it }
                        RowDivider()
                    }
                    PickerRow("Expires", hours, listOf(24, 168, 720), { mapOf(24 to "1 day", 168 to "1 week", 720 to "30 days")[it]!! }) { hours = it }
                    RowDivider()
                    PickerRow("Uses", maxUses, listOf(1, 5, 10, 25, 50), { if (it == 1) "1 person" else "$it people" }) { maxUses = it }
                }
                if (guests.isNotEmpty()) GroupedSection(footer = "Reserve the invite for a specific traveler so their existing expenses link to their account.") {
                    PickerRow("For", reservedFor, listOf<UUID?>(null) + guests.map { it.id }, { id -> id?.let { trip.nameOf(it) } ?: "Anyone" }) {
                        reservedFor = it; if (it != null) maxUses = 1
                    }
                }
                GroupedSection {
                    ListRow(if (working) "Creating…" else "Create invite", titleColor = c.brand, modifier = Modifier.testTag("createInvite"), onClick = {
                        if (working) return@ListRow
                        scope.launch {
                            working = true
                            try { invite = store.backend.trips.createInvite(trip.id, role, hours, maxUses, reservedFor); error = null } catch (t: Throwable) { error = t.asAppError }
                            working = false
                        }
                    })
                }
            }
        }
    }
}
