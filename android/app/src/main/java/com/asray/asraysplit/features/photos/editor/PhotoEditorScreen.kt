package com.asray.asraysplit.features.photos.editor

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Redo
import androidx.compose.material.icons.automirrored.filled.Undo
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.Crop
import androidx.compose.material.icons.filled.Flip
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material.icons.filled.RestartAlt
import androidx.compose.material.icons.filled.RotateLeft
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.FileProvider
import com.asray.asraysplit.app.LocalAppModel
import com.asray.asraysplit.core.model.TripPhoto
import com.asray.asraysplit.core.support.JsonCoding
import com.asray.asraysplit.features.photos.PhotoAlbum
import com.asray.asraysplit.features.photos.saveToGallery
import com.asray.asraysplit.ui.components.Toast
import com.asray.asraysplit.ui.theme.IosType
import com.asray.asraysplit.ui.theme.Theme
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.UUID
import kotlin.math.max
import kotlin.math.roundToInt

private enum class EditorMode(val title: String) { LOOKS("Filters"), ADJUST("Adjust"), CROP("Crop") }

/** The last edit made to each photo on this phone, so reopening the editor picks up where you left off (iOS `PhotoEditMemory`). */
object PhotoEditMemory {
    private const val KEY = "photos.edits"
    private val serializer = MapSerializer(String.serializer(), PhotoEdit.serializer())
    private fun all(context: Context): Map<String, PhotoEdit> = context.getSharedPreferences("settings", Context.MODE_PRIVATE).getString(KEY, null)
        ?.let { runCatching { JsonCoding.json.decodeFromString(serializer, it) }.getOrNull() } ?: emptyMap()
    fun edit(context: Context, photo: UUID) = all(context)[photo.toString()]
    fun remember(context: Context, edit: PhotoEdit, photo: UUID) {
        var entries = all(context).toMutableMap()
        if (edit.isIdentity) entries.remove(photo.toString()) else entries[photo.toString()] = edit
        if (entries.size > 200) entries = entries.entries.drop(entries.size - 200).associate { it.key to it.value }.toMutableMap()
        context.getSharedPreferences("settings", Context.MODE_PRIVATE).edit().putString(KEY, JsonCoding.json.encodeToString(serializer, entries)).apply()
    }
}

/** Decodes at most [maxSide] on the long side (full photos can be very large). */
fun decodeForEditing(bytes: ByteArray, maxSide: Int): Bitmap? {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
    var sample = 1
    while (max(bounds.outWidth, bounds.outHeight) / (sample * 2) >= maxSide) sample *= 2
    return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample; inMutable = false })
}

/** Edits one or more trip photos and saves copies to the phone (iOS `PhotoEditorView`). The shared photo never changes. */
@Composable
fun PhotoEditorScreen(photos: List<TripPhoto>, album: PhotoAlbum, close: () -> Unit) {
    val app = LocalAppModel.current
    val context = LocalContext.current
    val brand = Theme.colors.brand
    val scope = rememberCoroutineScope()
    val photo = photos.first()
    val batch = photos.size > 1
    val looks = remember { TripLooks(context.applicationContext) }
    val renderer = remember { PhotoEditRenderer(looks) }
    val history = remember { EditHistory(if (batch) PhotoEdit() else PhotoEditMemory.edit(context, photo.id) ?: PhotoEdit()) }
    var version by remember { mutableIntStateOf(0) }
    var mode by remember { mutableStateOf(EditorMode.LOOKS) }
    var original by remember { mutableStateOf<Bitmap?>(null) }
    var preview by remember { mutableStateOf<Bitmap?>(null) }
    var showOriginal by remember { mutableStateOf(false) }
    var working by remember { mutableStateOf(false) }
    var status by remember { mutableStateOf<String?>(null) }
    var adjustment by remember { mutableStateOf(Adjustment.EXPOSURE) }
    var confirmReset by remember { mutableStateOf(false) }
    var more by remember { mutableStateOf(false) }
    val thumbs = remember { mutableStateOf<Map<String, Bitmap>>(emptyMap()) }
    var renderJob by remember { mutableStateOf<Job?>(null) }
    version
    val edit = history.current

    fun changed() { version++ }
    fun update(e: PhotoEdit) { history.update(e); changed() }
    fun apply(e: PhotoEdit) { history.apply(e); changed() }

    LaunchedEffect(photo.id) {
        val bytes = album.data(photo) ?: return@LaunchedEffect
        val bmp = withContext(Dispatchers.Default) { decodeForEditing(bytes, 1600)?.let { PhotoEditRenderer.previewCopy(it, 1080) } } ?: return@LaunchedEffect
        original = bmp
        // Small previews of every look, for the strip.
        val small = withContext(Dispatchers.Default) { PhotoEditRenderer.previewCopy(bmp, 160) }
        val keys = listOf<EditLook>(EditLook.None) + looks.looks.map { EditLook.Trip(it.id) } + ClassicLook.entries.map { EditLook.Classic(it) }
        for (look in keys) {
            val t = withContext(Dispatchers.Default) { renderer.render(PhotoEdit(look = look), small) }
            thumbs.value = thumbs.value + (look.key to t)
        }
    }
    LaunchedEffect(version, original, mode) {
        val src = original ?: return@LaunchedEffect
        renderJob?.cancel()
        delay(40)
        // While cropping, the overlay shows the uncropped photo; the crop is applied once you leave Crop.
        val e = if (mode == EditorMode.CROP) edit.copy(crop = CropSettings(quarterTurns = edit.crop.quarterTurns, flipped = edit.crop.flipped, straighten = edit.crop.straighten)) else edit
        preview = withContext(Dispatchers.Default) { renderer.render(e, src) }
    }

    suspend fun renderFull(p: TripPhoto): ByteArray? = withContext(Dispatchers.Default) {
        val bytes = album.bestForSaving(p)?.first ?: return@withContext null
        val bmp = decodeForEditing(bytes, 4096) ?: return@withContext null
        val e = if (batch) edit.copy(crop = edit.crop.setAspect(edit.crop.aspect, bmp.width, bmp.height).takeIf { edit.crop.aspect.ratio != null } ?: edit.crop) else edit
        val out = renderer.render(e, bmp)
        ByteArrayOutputStream().also { out.compress(Bitmap.CompressFormat.JPEG, 92, it) }.toByteArray()
    }

    fun save() = scope.launch {
        history.commit(); working = true
        if (!batch) PhotoEditMemory.remember(context, edit, photo.id)
        var saved = 0
        for (p in photos) renderFull(p)?.let { if (saveToGallery(context, it, "trip-${p.id.toString().take(8)}-edit")) saved++ }
        working = false
        status = when { saved == 0 -> "Couldn't apply your edits."; saved == 1 -> "Saved with your edits."; else -> "Saved $saved edited photos." }
        if (saved > 0) { delay(900); app.show(Toast(status!!)); close() }
    }

    fun share() = scope.launch {
        history.commit(); working = true
        PhotoEditMemory.remember(context, edit, photo.id)
        val data = renderFull(photo)
        working = false
        if (data == null) { status = "Couldn't apply your edits."; return@launch }
        val f = File(File(context.cacheDir, "exports").apply { mkdirs() }, "photo-${photo.id.toString().take(8)}-edit.jpg").apply { writeBytes(data) }
        context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).apply {
            type = "image/jpeg"; putExtra(Intent.EXTRA_STREAM, FileProvider.getUriForFile(context, context.packageName + ".files", f)); addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }, null))
    }

    val white = Color.White
    val sliderColors = SliderDefaults.colors(thumbColor = white, activeTrackColor = brand, inactiveTrackColor = white.copy(alpha = 0.25f))
    Dialog({ history.commit(); if (!batch) PhotoEditMemory.remember(context, edit, photo.id); close() }, DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        Column(Modifier.fillMaxSize().background(Color.Black).systemBarsPadding()) {
            // Top bar
            Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("Cancel", color = white, style = IosType.body, modifier = Modifier.clickable { history.commit(); if (!batch) PhotoEditMemory.remember(context, edit, photo.id); close() }.padding(10.dp).testTag("editorCancel"))
                Spacer(Modifier.weight(1f))
                Icon(Icons.AutoMirrored.Filled.Undo, "Undo", tint = if (history.canUndo) white else white.copy(alpha = 0.3f), modifier = Modifier.size(44.dp).clickable(enabled = history.canUndo) { history.undo(); changed() }.padding(10.dp))
                Icon(Icons.AutoMirrored.Filled.Redo, "Redo", tint = if (history.canRedo) white else white.copy(alpha = 0.3f), modifier = Modifier.size(44.dp).clickable(enabled = history.canRedo) { history.redo(); changed() }.padding(10.dp))
                Box {
                    Icon(Icons.Default.MoreHoriz, "More", tint = white, modifier = Modifier.size(44.dp).clickable { more = true }.padding(10.dp))
                    DropdownMenu(more, { more = false }) { DropdownMenuItem({ Text("Reset all") }, { more = false; confirmReset = true }, enabled = !edit.isIdentity, leadingIcon = { Icon(Icons.Default.RestartAlt, null) }) }
                }
                Spacer(Modifier.weight(1f))
                if (!batch) Icon(Icons.Default.Share, "Share edited photo", tint = white, modifier = Modifier.size(44.dp).clickable(enabled = !working && preview != null) { share() }.padding(10.dp))
                Box(Modifier.clip(RoundedCornerShape(50)).background(brand).clickable(enabled = !working && preview != null) { save() }.padding(horizontal = 16.dp, vertical = 7.dp).testTag("editorSave")) {
                    if (working) CircularProgressIndicator(Modifier.size(18.dp), color = Color.Black, strokeWidth = 2.dp)
                    else Text(if (batch) "Save ${photos.size}" else "Save", color = Color.Black, style = IosType.body.copy(fontWeight = FontWeight.Bold))
                }
            }
            // Preview
            BoxWithConstraints(Modifier.weight(1f).fillMaxWidth().padding(horizontal = 12.dp)
                .pointerInput(mode) { if (mode != EditorMode.CROP) detectTapGestures(onPress = { showOriginal = true; tryAwaitRelease(); showOriginal = false }) }) {
                val image = if (showOriginal) original else preview ?: original
                if (image == null) CircularProgressIndicator(Modifier.align(Alignment.Center), color = white)
                else {
                    val density = LocalDensity.current
                    val cw = constraints.maxWidth.toFloat(); val ch = constraints.maxHeight.toFloat()
                    val scale = minOf(cw / image.width, ch / image.height)
                    val w = image.width * scale; val h = image.height * scale
                    val left = (cw - w) / 2; val top = (ch - h) / 2
                    Image(image.asImageBitmap(), if (showOriginal) "Original photo" else "Edited photo", Modifier.offset { IntOffset(left.roundToInt(), top.roundToInt()) }
                        .size(with(density) { w.toDp() }, with(density) { h.toDp() }), contentScale = ContentScale.FillBounds)
                    if (mode == EditorMode.CROP && !showOriginal) CropOverlay(edit.crop, left, top, w, h, image.width, image.height, { update(edit.copy(crop = it)) }) { history.commit(); changed() }
                }
                Column(Modifier.align(Alignment.TopCenter).padding(top = 8.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    if (showOriginal) Badge("Original")
                    if (batch) Badge("Editing ${photos.size} photos — the same edit is applied to each")
                    status?.let { Badge(it) }
                }
            }
            // Controls
            Column(Modifier.fillMaxWidth().padding(vertical = 8.dp)) {
                when (mode) {
                    EditorMode.LOOKS -> {
                        Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            val entries = listOf<Pair<EditLook, String>>(EditLook.None to "Original") + looks.looks.map { EditLook.Trip(it.id) to it.name } + ClassicLook.entries.map { EditLook.Classic(it) to it.title }
                            entries.forEach { (look, title) ->
                                val selected = edit.look == look
                                Column(Modifier.width(72.dp).clickable { apply(edit.copy(look = look, lookIntensity = if (selected) edit.lookIntensity else 1.0)) }.testTag("look-${look.key}"),
                                    horizontalAlignment = Alignment.CenterHorizontally) {
                                    Box(Modifier.size(64.dp).clip(RoundedCornerShape(10.dp)).background(Color.DarkGray)
                                        .border(if (selected) 2.dp else 0.dp, if (selected) brand else Color.Transparent, RoundedCornerShape(10.dp))) {
                                        thumbs.value[look.key]?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) }
                                    }
                                    Text(title, color = if (selected) brand else white.copy(alpha = 0.85f), style = IosType.caption2, maxLines = 1)
                                }
                            }
                        }
                        if (edit.look != EditLook.None) Slider(edit.lookIntensity.toFloat(), { update(edit.copy(lookIntensity = it.toDouble())) }, Modifier.padding(horizontal = 20.dp).height(36.dp),
                            onValueChangeFinished = { history.commit(); changed() }, colors = sliderColors)
                        Text("Hold the photo to compare with the original.", color = white.copy(alpha = 0.6f), style = IosType.caption, modifier = Modifier.align(Alignment.CenterHorizontally).padding(top = 4.dp))
                    }
                    EditorMode.ADJUST -> {
                        Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Adjustment.entries.forEach { a ->
                                val selected = a == adjustment
                                val changedValue = edit[a] != 0.0
                                Text(a.title, style = IosType.subheadline.copy(fontWeight = FontWeight.SemiBold), color = if (selected) Color.Black else white,
                                    modifier = Modifier.clip(RoundedCornerShape(50)).background(if (selected) white else if (changedValue) brand.copy(alpha = 0.35f) else white.copy(alpha = 0.12f))
                                        .clickable { adjustment = a }.padding(horizontal = 12.dp, vertical = 7.dp))
                            }
                        }
                        Row(Modifier.padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                            Slider(edit[adjustment].toFloat(), { update(edit.with(adjustment, it.toDouble())) }, Modifier.weight(1f).testTag("adjustSlider"),
                                valueRange = adjustment.range.start.toFloat()..adjustment.range.endInclusive.toFloat(), onValueChangeFinished = { history.commit(); changed() }, colors = sliderColors)
                            Text("${(edit[adjustment] * 100).roundToInt()}", color = white, style = IosType.footnote, modifier = Modifier.width(36.dp).padding(start = 6.dp))
                            Text("Reset", color = brand, style = IosType.subheadline, modifier = Modifier.clickable { apply(edit.with(adjustment, 0.0)) }.padding(8.dp))
                        }
                    }
                    EditorMode.CROP -> {
                        val src = original
                        Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            AspectPreset.entries.forEach { p ->
                                val selected = edit.crop.aspect == p
                                Text(p.title, style = IosType.subheadline.copy(fontWeight = FontWeight.SemiBold), color = if (selected) Color.Black else white,
                                    modifier = Modifier.clip(RoundedCornerShape(50)).background(if (selected) white else white.copy(alpha = 0.12f))
                                        .clickable { src?.let { apply(edit.copy(crop = edit.crop.setAspect(p, it.width, it.height))) } }.padding(horizontal = 12.dp, vertical = 7.dp))
                            }
                        }
                        Row(Modifier.padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                            Text("Straighten", color = white, style = IosType.footnote)
                            Slider(edit.crop.straighten.toFloat(), { update(edit.copy(crop = edit.crop.copy(straighten = it.toDouble()))) }, Modifier.weight(1f).padding(horizontal = 8.dp),
                                valueRange = -45f..45f, onValueChangeFinished = { history.commit(); changed() }, colors = sliderColors)
                            Text("${edit.crop.straighten.roundToInt()}°", color = white, style = IosType.footnote, modifier = Modifier.width(36.dp))
                        }
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
                            ToolButton(Icons.Default.RotateLeft, "Rotate") { src?.let { apply(edit.copy(crop = edit.crop.rotate(false, it.width, it.height))) } }
                            ToolButton(Icons.Default.Flip, "Flip") { apply(edit.copy(crop = edit.crop.flip())) }
                            ToolButton(Icons.Default.RestartAlt, "Reset") { apply(edit.copy(crop = CropSettings())) }
                        }
                    }
                }
            }
            // Mode picker
            Row(Modifier.fillMaxWidth().padding(top = 6.dp, bottom = 8.dp), horizontalArrangement = Arrangement.SpaceEvenly) {
                EditorMode.entries.forEach { m ->
                    val icon = when (m) { EditorMode.LOOKS -> Icons.Default.AutoAwesome; EditorMode.ADJUST -> Icons.Default.Tune; EditorMode.CROP -> Icons.Default.Crop }
                    Column(Modifier.clickable { history.commit(); mode = m }.padding(8.dp).testTag("editorMode-${m.name.lowercase()}"), horizontalAlignment = Alignment.CenterHorizontally) {
                        Icon(icon, null, tint = if (mode == m) brand else white.copy(alpha = 0.8f))
                        Text(m.title, color = if (mode == m) brand else white.copy(alpha = 0.8f), style = IosType.caption)
                    }
                }
            }
        }
        if (confirmReset) AlertDialog({ confirmReset = false }, title = { Text("Reset all edits?") },
            confirmButton = { TextButton({ confirmReset = false; history.resetAll(); changed() }) { Text("Reset") } },
            dismissButton = { TextButton({ confirmReset = false }) { Text("Cancel") } })
    }
}

@Composable
private fun Badge(text: String) {
    Text(text, color = Color.White, style = IosType.footnote.copy(fontWeight = FontWeight.SemiBold),
        modifier = Modifier.clip(RoundedCornerShape(50)).background(Color.Black.copy(alpha = 0.6f)).padding(horizontal = 12.dp, vertical = 6.dp))
}

@Composable
private fun ToolButton(icon: androidx.compose.ui.graphics.vector.ImageVector, title: String, onClick: () -> Unit) {
    Column(Modifier.clickable(onClick = onClick).padding(8.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Icon(icon, title, tint = Color.White); Text(title, color = Color.White, style = IosType.caption)
    }
}

/** The crop box over the photo: drag inside to move it, drag a corner to resize (keeping the aspect preset). */
@Composable
private fun CropOverlay(crop: CropSettings, left: Float, top: Float, w: Float, h: Float, imageW: Int, imageH: Int, onChange: (CropSettings) -> Unit, onEnd: () -> Unit) {
    val density = LocalDensity.current
    val r = crop.rect
    val bx = left + (r.x * w).toFloat(); val by = top + (r.y * h).toFloat(); val bw = (r.w * w).toFloat(); val bh = (r.h * h).toFloat()
    val handle = with(density) { 28.dp.toPx() }
    var current by remember { mutableStateOf(crop) }
    current = crop
    Box(Modifier.fillMaxSize().pointerInput(left, top, w, h) {
        var corner: CropCorner? = null
        detectDragGestures(onDragStart = { p ->
            val c = current.rect
            val x0 = left + (c.x * w).toFloat(); val y0 = top + (c.y * h).toFloat(); val x1 = x0 + (c.w * w).toFloat(); val y1 = y0 + (c.h * h).toFloat()
            corner = listOf(CropCorner.TOP_LEFT to (x0 to y0), CropCorner.TOP_RIGHT to (x1 to y0), CropCorner.BOTTOM_LEFT to (x0 to y1), CropCorner.BOTTOM_RIGHT to (x1 to y1))
                .firstOrNull { (_, pt) -> kotlin.math.abs(p.x - pt.first) < handle && kotlin.math.abs(p.y - pt.second) < handle }?.first
        }, onDragEnd = { corner = null; onEnd() }) { change, drag ->
            change.consume()
            val c = corner
            val next = if (c != null) current.drag(c, ((change.position.x - left) / w).toDouble(), ((change.position.y - top) / h).toDouble(), imageW, imageH)
            else current.move((drag.x / w).toDouble(), (drag.y / h).toDouble())
            current = next
            onChange(next)
        }
    }) {
        // Dim outside the crop, then the frame and corner handles.
        val dim = Color.Black.copy(alpha = 0.55f)
        with(density) {
            Box(Modifier.offset { IntOffset(left.roundToInt(), top.roundToInt()) }.size(w.toDp(), (by - top).coerceAtLeast(0f).toDp()).background(dim))
            Box(Modifier.offset { IntOffset(left.roundToInt(), (by + bh).roundToInt()) }.size(w.toDp(), (top + h - by - bh).coerceAtLeast(0f).toDp()).background(dim))
            Box(Modifier.offset { IntOffset(left.roundToInt(), by.roundToInt()) }.size((bx - left).coerceAtLeast(0f).toDp(), bh.toDp()).background(dim))
            Box(Modifier.offset { IntOffset((bx + bw).roundToInt(), by.roundToInt()) }.size((left + w - bx - bw).coerceAtLeast(0f).toDp(), bh.toDp()).background(dim))
            Box(Modifier.offset { IntOffset(bx.roundToInt(), by.roundToInt()) }.size(bw.toDp(), bh.toDp()).border(2.dp, Color.White).testTag("cropBox"))
            listOf(bx to by, bx + bw to by, bx to by + bh, bx + bw to by + bh).forEach { (x, y) ->
                Box(Modifier.offset { IntOffset((x - 9.dp.toPx()).roundToInt(), (y - 9.dp.toPx()).roundToInt()) }.size(18.dp).clip(RoundedCornerShape(4.dp)).background(Color.White))
            }
        }
    }
}
