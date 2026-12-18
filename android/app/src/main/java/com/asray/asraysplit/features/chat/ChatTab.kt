package com.asray.asraysplit.features.chat

import android.content.ClipData
import android.content.Intent
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.OpenInNew
import androidx.compose.material.icons.automirrored.filled.Reply
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ArrowUpward
import androidx.compose.material.icons.filled.Campaign
import androidx.compose.material.icons.filled.Cancel
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.ErrorOutline
import androidx.compose.material.icons.filled.Forum
import androidx.compose.material.icons.filled.LocationOn
import androidx.compose.material.icons.filled.PhotoLibrary
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.asray.asraysplit.app.AppConfig
import com.asray.asraysplit.app.LocalAppModel
import com.asray.asraysplit.app.LocalEnv
import com.asray.asraysplit.app.LocalStore
import com.asray.asraysplit.core.model.ChatMessage
import com.asray.asraysplit.core.model.ChatReaction
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.features.map.DeviceLocation
import com.asray.asraysplit.ui.components.Avatar
import com.asray.asraysplit.ui.components.EmptyState
import com.asray.asraysplit.ui.components.NavBar
import com.asray.asraysplit.ui.components.Toast
import com.asray.asraysplit.ui.theme.IosType
import com.asray.asraysplit.ui.theme.Theme
import kotlinx.coroutines.launch
import java.time.Duration
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.time.temporal.ChronoUnit
import java.util.Locale

object ChatLayout {
    val myBubble = Color(0xFF0A85FF)
    val quickReactions = listOf("❤️", "👍", "👎", "😂", "‼️", "❓")
    private val groupGap: Duration = Duration.ofMinutes(3)
    private val headerGap: Duration = Duration.ofMinutes(15)

    fun groups(message: ChatMessage?, previous: ChatMessage?): Boolean {
        if (message == null || previous == null) return false
        return message.senderId == previous.senderId && message.isAnnouncement != true && previous.isAnnouncement != true &&
            Duration.between(previous.sentAt, message.sentAt) < groupGap
    }

    fun showsTimeHeader(message: ChatMessage, previous: ChatMessage?) = previous == null || Duration.between(previous.sentAt, message.sentAt) >= headerGap

    fun header(date: Instant, now: Instant = Instant.now(), zone: ZoneId = ZoneId.systemDefault()): String {
        val local = date.atZone(zone)
        val time = local.toLocalTime().format(DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT))
        val days = ChronoUnit.DAYS.between(local.toLocalDate(), now.atZone(zone).toLocalDate())
        return when {
            days == 0L -> "Today $time"
            days == 1L -> "Yesterday $time"
            days in 2..6 -> local.format(DateTimeFormatter.ofPattern("EEEE", Locale.getDefault())) + " " + time
            else -> local.format(DateTimeFormatter.ofPattern("EEE, MMM d", Locale.getDefault())) + " at " + time
        }
    }

    /** 1–3 emoji and nothing else renders large, like iMessage. */
    fun isJumboEmoji(text: String): Boolean {
        val t = text.trim()
        if (t.isEmpty()) return false
        val it = java.text.BreakIterator.getCharacterInstance(); it.setText(t)
        var count = 0; var start = it.first(); var end = it.next()
        while (end != java.text.BreakIterator.DONE) {
            val cluster = t.substring(start, end)
            val cp = cluster.codePointAt(0)
            val emoji = Character.getType(cp) == Character.OTHER_SYMBOL.toInt() || cp in 0x1F000..0x1FAFF || cluster.contains('\uFE0F')
            if (!emoji) return false
            count++; start = end; end = it.next()
        }
        return count in 1..3
    }
}

/** Rounded bubble with an iMessage-style tail at the bottom corner. */
class MessageBubbleShape(private val mine: Boolean, private val tail: Boolean) : Shape {
    override fun createOutline(size: Size, layoutDirection: LayoutDirection, density: Density): Outline {
        val d = density.density
        val radius = minOf(18f * d, size.height / 2)
        val inset = if (tail) 5f * d else 0f
        val left = if (mine) 0f else inset
        val right = if (mine) size.width - inset else size.width
        val body = Path().apply { addRoundRect(RoundRect(left, 0f, right, size.height, CornerRadius(radius))) }
        if (!tail) return Outline.Generic(body)
        val edge = if (mine) right else left
        val dir = if (mine) 1f else -1f
        val h = size.height
        val tailPath = Path().apply {
            moveTo(edge - dir * 12 * d, h - 14 * d)
            lineTo(edge, h - 14 * d)
            quadraticTo(edge, h - 3 * d, edge + dir * 5 * d, h)
            quadraticTo(edge - dir * 4 * d, h, edge - dir * 12 * d, h - 3 * d)
            close()
        }
        // Union, not append: opposite winding would punch a hole where the tail overlaps the body.
        return Outline.Generic(Path().apply { op(body, tailPath, androidx.compose.ui.graphics.PathOperation.Union) })
    }
}

data class ReactionGroup(val emoji: String, val people: List<ChatReaction>) {
    companion object {
        fun make(reactions: List<ChatReaction>) = reactions.groupBy { it.emoji }.map { ReactionGroup(it.key, it.value) }
            .sortedWith(compareByDescending<ReactionGroup> { it.people.size }.thenBy { it.emoji })
    }
}

@Composable
fun ChatTab(trip: Trip, onBack: () -> Unit) {
    val app = LocalAppModel.current
    val env = LocalEnv.current
    val c = Theme.colors
    val chat = env.chat
    val context = LocalContext.current
    val profile by app.profile.collectAsState()
    val state by chat.state.collectAsState()
    val messages = chat.messages(trip.id, state)
    val lastMineId = messages.lastOrNull { chat.isMine(it) }?.id
    var draft by remember { mutableStateOf("") }
    var announce by remember { mutableStateOf(false) }
    var editing by remember { mutableStateOf<ChatMessage?>(null) }
    var replyingTo by remember { mutableStateOf<ChatMessage?>(null) }
    var reactingTo by remember { mutableStateOf<java.util.UUID?>(null) }
    var plusMenu by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val listState = rememberLazyListState()
    val canAnnounce = trip.ownerId != null && trip.ownerId == LocalStore.current.currentUserId
    LaunchedEffect(profile) { chat.displayName = profile?.displayName ?: ""; env.photos.displayName = profile?.displayName ?: "" }
    LaunchedEffect(trip.id) { chat.refresh(trip.id); env.photos.refresh(trip.id) }
    LaunchedEffect(trip.id) { runCatching { chat.watch(trip.id) } }
    LaunchedEffect(messages.size) { chat.markRead(trip.id); if (messages.isNotEmpty()) listState.animateScrollToItem(messages.size - 1) }

    val photoPicker = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(10)) { uris ->
        if (uris.isEmpty()) return@rememberLauncherForActivityResult
        scope.launch {
            val datas = uris.mapNotNull { u -> runCatching { context.contentResolver.openInputStream(u)?.use { it.readBytes() } }.getOrNull() }
            val ids = env.photos.add(datas, trip.id)
            ids.forEach { chat.send(ChatMessage.photoBody(it), trip.id) }
            if (ids.size < uris.size) app.show(Toast("Some photos couldn’t be added.", Toast.Style.WARNING))
        }
    }
    fun sendPin() = scope.launch {
        val fix = DeviceLocation.current(context)
        if (fix == null) { app.show(Toast("Couldn’t get your location. Check Location access in Settings.", Toast.Style.WARNING)); return@launch }
        chat.send(ChatMessage.locationBody(fix.latitude, fix.longitude, "${profile?.displayName ?: "Me"} is here"), trip.id)
    }
    val locationPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { granted ->
        if (granted.values.any { it }) sendPin() else app.show(Toast("Couldn’t get your location. Check Location access in Settings.", Toast.Style.WARNING))
    }

    fun send() {
        val text = draft
        draft = ""
        editing?.let { original -> editing = null; scope.launch { chat.edit(original, text) }; return }
        val loud = announce; announce = false
        val reply = replyingTo?.id; replyingTo = null
        scope.launch { chat.send(text, trip.id, loud, reply) }
    }

    Column(Modifier.fillMaxSize().background(c.surface).imePadding()) {
        NavBar(trip.name, onBack = onBack, backLabel = "Trips")
        HorizontalDivider(thickness = 0.5.dp, color = c.separator)
        Box(Modifier.weight(1f)) {
            if (messages.isEmpty()) EmptyState("No messages yet", Icons.Default.Forum, "Messages you send here go to everyone on the trip.", Modifier.padding(top = 60.dp))
            LazyColumn(Modifier.fillMaxSize().clickable(interactionSource = null, indication = null) { reactingTo = null }.testTag("chatList"),
                state = listState, contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 12.dp, vertical = 8.dp)) {
                itemsIndexed(messages, key = { _, m -> m.id }) { index, message ->
                    val previous = messages.getOrNull(index - 1)
                    val next = messages.getOrNull(index + 1)
                    Column {
                        if (ChatLayout.showsTimeHeader(message, previous)) {
                            Text(ChatLayout.header(message.sentAt), style = IosType.caption2.copy(fontWeight = FontWeight.Medium), color = c.secondaryLabel,
                                modifier = Modifier.fillMaxWidth().padding(top = if (index == 0) 4.dp else 14.dp, bottom = 6.dp), textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                        }
                        MessageRow(message, chat, trip, !ChatLayout.groups(message, previous), !ChatLayout.groups(next, message),
                            message.id == lastMineId || message.id in state.failed, state, reactingTo == message.id,
                            onReact = { reactingTo = message.id },
                            onPick = { emoji -> reactingTo = null; scope.launch { chat.toggleReaction(emoji, message) } },
                            onReply = { replyingTo = message; editing = null },
                            onEdit = { editing = message; draft = message.body },
                            onUnsend = { scope.launch { chat.delete(message) } },
                            onReport = { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("${AppConfig.supportUrl}?report=message&id=${message.id}&trip=${message.tripId}"))) })
                    }
                }
            }
        }
        // Composer
        Column(Modifier.fillMaxWidth().background(c.canvas)) {
            replyingTo?.takeIf { editing == null }?.let { r ->
                ContextBar("Replying to ${if (chat.isMine(r)) "yourself" else r.senderName}", r.body, Icons.AutoMirrored.Filled.Reply) { replyingTo = null }
            }
            editing?.let { e -> ContextBar("Editing message", e.body, Icons.Default.Edit) { editing = null; draft = "" } }
            Row(Modifier.padding(horizontal = 10.dp, vertical = 8.dp), verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Box {
                    Box(Modifier.size(34.dp).clip(CircleShape).background(c.surfaceRaised).clickable { plusMenu = true }, contentAlignment = Alignment.Center) {
                        Icon(Icons.Default.Add, "More", tint = c.secondaryLabel)
                    }
                    DropdownMenu(plusMenu, { plusMenu = false }) {
                        DropdownMenuItem({ Text("Photos") }, { plusMenu = false; photoPicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) },
                            leadingIcon = { Icon(Icons.Default.PhotoLibrary, null) })
                        DropdownMenuItem({ Text("Share my location") }, {
                            plusMenu = false
                            if (DeviceLocation.hasPermission(context)) sendPin() else locationPermission.launch(DeviceLocation.permissions)
                        }, leadingIcon = { Icon(Icons.Default.LocationOn, null) })
                        if (canAnnounce) DropdownMenuItem({ Text(if (announce) "Turn off announcement" else "Announcement to everyone") }, { plusMenu = false; announce = !announce },
                            leadingIcon = { Icon(Icons.Default.Campaign, null) })
                    }
                }
                val accent = if (announce) Color(0xFFFF9500) else ChatLayout.myBubble
                Row(Modifier.weight(1f).heightIn(min = 36.dp).clip(RoundedCornerShape(18.dp)).background(c.surface)
                    .border(if (announce) 1.5.dp else 1.dp, if (announce) accent else c.separator, RoundedCornerShape(18.dp)),
                    verticalAlignment = Alignment.Bottom) {
                    Box(Modifier.weight(1f).padding(start = 14.dp, top = 8.dp, bottom = 8.dp, end = 4.dp)) {
                        if (draft.isEmpty()) Text(if (announce) "Announcement" else "Message", style = IosType.body, color = c.tertiaryLabel)
                        BasicTextField(draft, { draft = it }, Modifier.fillMaxWidth().testTag("chatInput"), textStyle = IosType.body.copy(color = c.label),
                            maxLines = 6, cursorBrush = SolidColor(accent))
                    }
                    if (draft.isNotBlank()) {
                        Box(Modifier.padding(3.dp).size(30.dp).clip(CircleShape).background(accent).clickable { send() }.testTag("chatSend"), contentAlignment = Alignment.Center) {
                            Icon(if (editing == null) Icons.Default.ArrowUpward else Icons.Default.Check, "Send", tint = Color.White, modifier = Modifier.size(20.dp))
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun ContextBar(title: String, text: String, icon: androidx.compose.ui.graphics.vector.ImageVector, cancel: () -> Unit) {
    val c = Theme.colors
    Row(Modifier.padding(start = 16.dp, end = 16.dp, top = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Icon(icon, null, tint = ChatLayout.myBubble)
        Column(Modifier.weight(1f)) {
            Text(title, style = IosType.caption.copy(fontWeight = FontWeight.Bold), color = c.label)
            Text(text, style = IosType.caption, color = c.secondaryLabel, maxLines = 1)
        }
        Icon(Icons.Default.Cancel, "Cancel", tint = c.secondaryLabel, modifier = Modifier.clickable(onClick = cancel))
    }
}

@Composable
private fun MessageRow(
    message: ChatMessage, chat: ChatStore, trip: Trip, firstInGroup: Boolean, lastInGroup: Boolean, showsStatus: Boolean,
    state: ChatStore.State, reacting: Boolean, onReact: () -> Unit, onPick: (String) -> Unit, onReply: () -> Unit, onEdit: () -> Unit,
    onUnsend: () -> Unit, onReport: () -> Unit,
) {
    val c = Theme.colors
    val mine = chat.isMine(message)
    val reactions = message.reactions.orEmpty()
    var menu by remember { mutableStateOf(false) }
    val clipboard = LocalClipboard.current
    val scope = rememberCoroutineScope()
    Column(Modifier.fillMaxWidth().padding(top = if (firstInGroup) 8.dp else 2.dp), horizontalAlignment = if (mine) Alignment.End else Alignment.Start) {
        if (!mine && firstInGroup) Text(message.senderName, style = IosType.caption, color = c.secondaryLabel, modifier = Modifier.padding(start = 48.dp, top = 6.dp))
        message.replyTo?.let { replyId ->
            val original = chat.message(replyId, message.tripId)
            Text(original?.let { if (it.deletedAt == null) it.body else "Deleted message" } ?: "…", style = IosType.footnote, color = c.secondaryLabel, maxLines = 2,
                modifier = Modifier.padding(start = if (mine) 80.dp else 36.dp, end = if (mine) 0.dp else 80.dp)
                    .border(1.dp, c.separator, RoundedCornerShape(14.dp)).padding(horizontal = 10.dp, vertical = 6.dp))
        }
        if (reacting) ReactionBar(message, chat, onPick)
        Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            if (mine) Spacer(Modifier.width(56.dp))
            if (!mine) Box(Modifier.size(28.dp)) { if (lastInGroup) Avatar(message.senderName, 28.dp, Color(0xFF8E8E93)) }
            Box(Modifier.weight(1f, fill = false).padding(top = if (reactions.isEmpty()) 0.dp else 14.dp)) {
                Box(Modifier.combinedClickable(onClick = {}, onDoubleClick = onReact, onLongClick = { menu = true })) {
                    BubbleContent(message, mine, lastInGroup)
                }
                if (reactions.isNotEmpty()) {
                    val groups = ReactionGroup.make(reactions)
                    val mineReacted = reactions.any { it.userId == chat.userId }
                    Row(Modifier.align(if (mine) Alignment.TopStart else Alignment.TopEnd).offset(x = if (mine) (-10).dp else 10.dp, y = (-14).dp)
                        .clip(RoundedCornerShape(50)).background(c.surface).padding(2.dp).clip(RoundedCornerShape(50))
                        .background(if (mineReacted) ChatLayout.myBubble else c.bubbleTheirs).clickable(onClick = onReact).padding(horizontal = 6.dp, vertical = 3.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        groups.take(3).forEach { Text(it.emoji, fontSize = 13.sp) }
                        if (reactions.size > 1) Text("${reactions.size}", style = IosType.caption2.copy(fontWeight = FontWeight.Bold), color = if (mineReacted) Color.White else c.secondaryLabel)
                    }
                }
                DropdownMenu(menu, { menu = false }) {
                    DropdownMenuItem({ Text("Tapback") }, { menu = false; onReact() })
                    DropdownMenuItem({ Text("Reply") }, { menu = false; onReply() })
                    if (message.photoId == null && message.pinnedCoordinate == null) DropdownMenuItem({ Text("Copy") }, {
                        menu = false; scope.launch { clipboard.setClipEntry(androidx.compose.ui.platform.ClipEntry(ClipData.newPlainText("message", message.body))) }
                    })
                    if (mine) {
                        if (message.photoId == null && message.pinnedCoordinate == null) DropdownMenuItem({ Text("Edit") }, { menu = false; onEdit() })
                        DropdownMenuItem({ Text("Unsend", color = c.negative) }, { menu = false; onUnsend() })
                    } else DropdownMenuItem({ Text("Report", color = c.negative) }, { menu = false; onReport() })
                }
            }
            if (!mine) Spacer(Modifier.width(56.dp))
        }
        if (message.editedAt != null) Text("Edited", style = IosType.caption2.copy(fontWeight = FontWeight.Medium), color = ChatLayout.myBubble,
            modifier = Modifier.padding(start = if (mine) 0.dp else 42.dp, end = if (mine) 6.dp else 0.dp))
        if (mine && showsStatus) {
            when (message.id) {
                in state.failed -> Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Default.ErrorOutline, null, tint = Color(0xFFFF3B30), modifier = Modifier.size(12.dp))
                    Text(" Not Delivered", style = IosType.caption2.copy(fontWeight = FontWeight.Medium), color = Color(0xFFFF3B30))
                }
                in state.unsent -> Text("Sending…", style = IosType.caption2.copy(fontWeight = FontWeight.Medium), color = c.secondaryLabel)
                else -> Text("Delivered", style = IosType.caption2.copy(fontWeight = FontWeight.Medium), color = c.secondaryLabel, modifier = Modifier.testTag("delivered"))
            }
        }
    }
}

@Composable
private fun ReactionBar(message: ChatMessage, chat: ChatStore, onPick: (String) -> Unit) {
    val c = Theme.colors
    val picked = message.reactions.orEmpty().filter { it.userId == chat.userId }.map { it.emoji }.toSet()
    Row(Modifier.padding(bottom = 4.dp).shadow(8.dp, RoundedCornerShape(50)).clip(RoundedCornerShape(50)).background(c.surface).padding(horizontal = 6.dp, vertical = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(2.dp)) {
        ChatLayout.quickReactions.forEach { emoji ->
            Box(Modifier.size(38.dp).clip(CircleShape).background(if (emoji in picked) ChatLayout.myBubble.copy(alpha = 0.85f) else Color.Transparent)
                .clickable { onPick(emoji) }, contentAlignment = Alignment.Center) { Text(emoji, fontSize = 20.sp) }
        }
    }
}

@Composable
private fun BubbleContent(message: ChatMessage, mine: Boolean, tail: Boolean) {
    val c = Theme.colors
    val context = LocalContext.current
    val photoId = message.photoId
    val pin = message.pinnedCoordinate
    when {
        photoId != null -> ChatPhotoBubble(photoId, message.tripId)
        pin != null -> Column(Modifier.width(220.dp).clip(RoundedCornerShape(16.dp)).background(c.surfaceRaised)
            .clickable { message.mapsUrl?.let { u -> runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("geo:${pin.first},${pin.second}?q=${pin.first},${pin.second}"))) } } }
            .padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Default.LocationOn, null, tint = Color(0xFFFF3B30), modifier = Modifier.size(28.dp))
                Text(message.body.lineSequence().first().removePrefix("📍").trim(), style = IosType.subheadline.copy(fontWeight = FontWeight.SemiBold), color = c.label)
            }
            Text("%.4f, %.4f".format(Locale.US, pin.first, pin.second), style = IosType.caption, color = c.secondaryLabel)
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.AutoMirrored.Filled.OpenInNew, null, tint = c.brand, modifier = Modifier.size(14.dp))
                Text(" Open in Maps", style = IosType.caption2.copy(fontWeight = FontWeight.Bold), color = c.brand)
            }
        }
        message.isAnnouncement == true -> {
            val shape = MessageBubbleShape(mine, tail)
            Row(Modifier.clip(shape).background(Color(0xFFFF9500).copy(alpha = 0.22f)).border(1.dp, Color(0xFFFF9500), shape).padding(horizontal = 12.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Default.Campaign, null, tint = c.label, modifier = Modifier.size(18.dp))
                Text(" " + message.body, style = IosType.body, color = c.label)
            }
        }
        ChatLayout.isJumboEmoji(message.body) -> Text(message.body, fontSize = 48.sp, modifier = Modifier.padding(vertical = 2.dp))
        else -> Text(message.body, style = IosType.body, color = if (mine) Color.White else c.onBubbleTheirs,
            modifier = Modifier.clip(MessageBubbleShape(mine, tail)).background(if (mine) ChatLayout.myBubble else c.bubbleTheirs)
                .padding(start = if (!mine && tail) 17.dp else 12.dp, end = if (mine && tail) 17.dp else 12.dp, top = 7.dp, bottom = 7.dp))
    }
}

@Composable
private fun ChatPhotoBubble(photoId: java.util.UUID, tripId: java.util.UUID) {
    val env = LocalEnv.current
    val c = Theme.colors
    val album by env.photos.state.collectAsState()
    val photo = album.photos[photoId]
    var image by remember { mutableStateOf<ImageBitmap?>(null) }
    LaunchedEffect(photo) { if (photo != null) image = env.photos.thumbnail(photo, 480) else env.photos.refresh(tripId) }
    val img = image
    if (photo != null && img != null) {
        val ratio = (photo.height.toFloat() / maxOf(photo.width, 1)).coerceIn(0.6f, 1.5f)
        Image(img, "Photo", Modifier.width(220.dp).size(220.dp, (220 * ratio).dp).clip(RoundedCornerShape(16.dp)), contentScale = ContentScale.Crop)
    } else {
        Column(Modifier.size(220.dp, 160.dp).clip(RoundedCornerShape(16.dp)).background(c.surfaceRaised), horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center) {
            CircularProgressIndicator(Modifier.size(22.dp), color = c.secondaryLabel, strokeWidth = 2.dp)
            Text("Photo arriving…", style = IosType.caption, color = c.secondaryLabel, modifier = Modifier.padding(top = 6.dp))
        }
    }
}
