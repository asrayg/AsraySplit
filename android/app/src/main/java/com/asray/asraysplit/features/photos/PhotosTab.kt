package com.asray.asraysplit.features.photos

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.os.Build
import android.provider.MediaStore
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Cancel
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.CreateNewFolder
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.PhotoLibrary
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Schedule
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.FileProvider
import com.asray.asraysplit.app.LocalAppModel
import com.asray.asraysplit.app.LocalEnv
import com.asray.asraysplit.core.model.PhotoFolder
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.core.model.TripPhoto
import com.asray.asraysplit.core.support.asAppError
import com.asray.asraysplit.features.auth.IosTextField
import com.asray.asraysplit.ui.components.Avatar
import com.asray.asraysplit.ui.components.BarButton
import com.asray.asraysplit.ui.components.Dates
import com.asray.asraysplit.ui.components.EmptyState
import com.asray.asraysplit.ui.components.NavBar
import com.asray.asraysplit.ui.components.Toast
import com.asray.asraysplit.ui.theme.IosType
import com.asray.asraysplit.ui.theme.Theme
import kotlinx.coroutines.launch
import java.io.File
import java.util.UUID

enum class PhotoSort(val title: String) { TAKEN("Date taken"), ADDED("Date added") }

/** Saves JPEG bytes to the phone's gallery (Pictures/AsraySplit). */
fun saveToGallery(context: Context, bytes: ByteArray, name: String): Boolean = runCatching {
    val values = ContentValues().apply {
        put(MediaStore.Images.Media.DISPLAY_NAME, "$name.jpg")
        put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) put(MediaStore.Images.Media.RELATIVE_PATH, "Pictures/AsraySplit")
    }
    val uri = context.contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values) ?: return false
    context.contentResolver.openOutputStream(uri)?.use { it.write(bytes) }
    true
}.getOrDefault(false)

@Composable
fun PhotosTab(trip: Trip, onBack: () -> Unit) {
    val app = LocalAppModel.current
    val env = LocalEnv.current
    val c = Theme.colors
    val context = LocalContext.current
    val album = env.photos
    val state by album.state.collectAsState()
    var folder by remember { mutableStateOf<UUID?>(null) }
    var sort by remember { mutableStateOf(PhotoSort.TAKEN) }
    var selecting by remember { mutableStateOf(false) }
    var selection by remember { mutableStateOf(setOf<UUID>()) }
    var viewing by remember { mutableStateOf<TripPhoto?>(null) }
    var naming by remember { mutableStateOf<PhotoFolder?>(null) }
    var namingNew by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf<PhotoFolder?>(null) }
    var moveMenu by remember { mutableStateOf(false) }
    var sortMenu by remember { mutableStateOf(false) }
    var importing by remember { mutableStateOf(0) }
    var editing by remember { mutableStateOf<List<TripPhoto>?>(null) }
    var savingAll by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(trip.id) { album.displayName = app.profile.value?.displayName ?: ""; album.refresh(trip.id) }
    val folders = state.folders[trip.id].orEmpty()
    val all = album.photos(trip.id, state)
    val photos = all.filter { folder == null || it.folderId == folder }.let { list -> if (sort == PhotoSort.TAKEN) list.sortedByDescending { it.sortDate } else list.sortedByDescending { it.uploadDate } }
    val pending = state.pendingUpload.count { id -> all.any { it.id == id } }
    suspend fun saveBest(list: List<TripPhoto>): Int = list.count { p -> album.bestForSaving(p)?.let { saveToGallery(context, it.first, "trip-${p.id.toString().take(8)}") } == true }
    val title = folders.firstOrNull { it.id == folder }?.name ?: "Photos"

    val picker = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(50)) { uris ->
        if (uris.isEmpty()) return@rememberLauncherForActivityResult
        scope.launch {
            importing = uris.size
            val datas = uris.mapNotNull { u -> runCatching { context.contentResolver.openInputStream(u)?.use { it.readBytes() } }.getOrNull() }
            val added = album.add(datas, trip.id, folder)
            importing = 0
            if (added.size < uris.size) app.show(Toast("Some photos couldn’t be added.", Toast.Style.WARNING))
        }
    }

    Column(Modifier.fillMaxSize()) {
        NavBar(title, onBack = onBack, backLabel = "Trips") {
            if (selecting) BarButton("Done", bold = true) { selecting = false; selection = emptySet() }
            else {
                if (photos.isNotEmpty()) BarButton("Select") { selecting = true }
                Box {
                    BarButton("Sort") { sortMenu = true }
                    DropdownMenu(sortMenu, { sortMenu = false }) { PhotoSort.entries.forEach { s -> DropdownMenuItem({ Text((if (s == sort) "✓ " else "") + s.title) }, { sort = s; sortMenu = false }) } }
                }
                Row(Modifier.clickable { picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }.padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Default.Add, null, tint = c.brand); Text("Add", style = IosType.body, color = c.brand)
                }
            }
        }
        // Folders
        Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 6.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Chip("All photos", Icons.Default.PhotoLibrary, folder == null) { folder = null }
            folders.forEach { f ->
                var menu by remember { mutableStateOf(false) }
                Box {
                    Chip(f.name, Icons.Default.Folder, folder == f.id, onLong = { menu = true }) { folder = f.id }
                    DropdownMenu(menu, { menu = false }) {
                        DropdownMenuItem({ Text("Rename") }, { menu = false; naming = f })
                        DropdownMenuItem({ Text("Delete folder", color = c.negative) }, { menu = false; deleting = f })
                    }
                }
            }
            Chip("New folder", Icons.Default.CreateNewFolder, false) { namingNew = true }
        }
        Row(Modifier.padding(horizontal = 16.dp, vertical = 4.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(if (photos.size == 1) "1 photo" else "${photos.size} photos", style = IosType.subheadline.copy(fontWeight = FontWeight.Bold), color = c.label)
            if (importing > 0) Text("Adding $importing…", style = IosType.subheadline, color = c.secondaryLabel)
            if (pending > 0) {
                Text(if (state.onWiFi) "Uploading $pending…" else "$pending waiting for Wi-Fi", style = IosType.subheadline, color = c.secondaryLabel)
                if (!state.onWiFi && !state.syncing) Text("Sync now", style = IosType.subheadline, color = c.brand,
                    modifier = Modifier.clickable { scope.launch { album.sync(allowCellular = true) } }.testTag("photosSyncNow"))
            }
        }
        // Trip photos are removed 14 days after the trip ends; the week before, say when and offer to save them.
        val expires = trip.photosExpireAt
        if (expires != null && expires.isAfter(java.time.Instant.now()) && all.isNotEmpty()) {
            Column(Modifier.padding(horizontal = 12.dp, vertical = 6.dp).fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(c.surface).padding(14.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Default.Schedule, null, tint = c.warning, modifier = Modifier.size(18.dp))
                    Text("  These photos will be removed on ${expires.atZone(java.time.ZoneId.systemDefault()).format(java.time.format.DateTimeFormatter.ofPattern("MMMM d"))}. Save the ones you want to keep.",
                        style = IosType.subheadline, color = c.label)
                }
                com.asray.asraysplit.ui.components.SecondaryButton(if (savingAll) "Saving…" else "Save all ${all.size} to my phone", Modifier.fillMaxWidth().testTag("saveAllBeforeExpiry"),
                    enabled = !savingAll, icon = Icons.Default.Download) {
                    scope.launch { savingAll = true; val ok = saveBest(all); savingAll = false; app.show(Toast(if (ok == 1) "Saved 1 photo" else "Saved $ok photos")) }
                }
            }
        } else if (trip.photosPurgedAt != null && all.isEmpty()) {
            Text("Photos from this trip were removed 14 days after it ended.", style = IosType.footnote, color = c.secondaryLabel, modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp))
        }
        Box(Modifier.weight(1f)) {
            if (photos.isEmpty()) EmptyState("No photos yet", Icons.Default.PhotoLibrary)
            LazyVerticalGrid(GridCells.Fixed(3), Modifier.fillMaxSize(), horizontalArrangement = Arrangement.spacedBy(2.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                items(photos, key = { it.id }) { photo ->
                    Box(Modifier.aspectRatio(1f).clickable {
                        if (selecting) selection = if (photo.id in selection) selection - photo.id else selection + photo.id else viewing = photo
                    }) {
                        Thumb(photo, album, Modifier.fillMaxSize())
                        if (selecting) Icon(if (photo.id in selection) Icons.Default.CheckCircle else Icons.Default.Cancel, null,
                            tint = if (photo.id in selection) c.brand else Color.White.copy(alpha = 0.6f), modifier = Modifier.align(Alignment.BottomEnd).padding(4.dp))
                    }
                }
            }
        }
        if (selecting) {
            HorizontalDivider(thickness = 0.5.dp, color = c.separator)
            Row(Modifier.fillMaxWidth().background(c.surface).padding(horizontal = 16.dp, vertical = 10.dp), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                BarButton(if (selection.size == photos.size) "Deselect all" else "Select all") { selection = if (selection.size == photos.size) emptySet() else photos.map { it.id }.toSet() }
                Box {
                    BarButton("Move", enabled = selection.isNotEmpty()) { moveMenu = true }
                    DropdownMenu(moveMenu, { moveMenu = false }) {
                        folders.forEach { f -> DropdownMenuItem({ Text(f.name) }, { moveMenu = false; scope.launch { runCatching { album.move(trip.id, selection.toList(), f.id) }.onFailure { app.report(it) }; selecting = false; selection = emptySet() } }) }
                        if (folder != null) DropdownMenuItem({ Text("Take out of this folder", color = c.negative) }, { moveMenu = false; scope.launch { runCatching { album.move(trip.id, selection.toList(), null) }.onFailure { app.report(it) }; selecting = false; selection = emptySet() } })
                    }
                }
                BarButton("Edit", enabled = selection.isNotEmpty()) { editing = photos.filter { it.id in selection } }
                BarButton(if (selection.isEmpty()) "Save" else "Save ${selection.size}", enabled = selection.isNotEmpty()) {
                    scope.launch {
                        val ok = saveBest(photos.filter { it.id in selection })
                        app.show(Toast(if (ok == 1) "Saved 1 photo" else "Saved $ok photos"))
                        selecting = false; selection = emptySet()
                    }
                }
            }
        }
    }

    viewing?.let { start -> PhotoViewer(photos, start, album, onEdit = { editing = listOf(it) }) { viewing = null } }
    editing?.let { list -> com.asray.asraysplit.features.photos.editor.PhotoEditorScreen(list, album) { editing = null; selecting = false; selection = emptySet() } }
    if (namingNew || naming != null) {
        var text by remember(naming, namingNew) { mutableStateOf(naming?.name ?: "") }
        AlertDialog({ namingNew = false; naming = null }, title = { Text(if (naming != null) "Rename folder" else "New folder") },
            text = { Column { Text("Everyone on the trip sees folders. Anyone can file their own photos; you can file anyone’s.", style = IosType.footnote); IosTextField(text, { text = it.take(PhotoFolder.MAX_NAME) }, "Name") } },
            confirmButton = { TextButton({
                val name = text.trim(); val existing = naming
                namingNew = false; naming = null
                if (name.isNotEmpty()) scope.launch { runCatching { album.saveFolder(trip.id, name, existing?.id ?: UUID.randomUUID()) }.onFailure { app.report(it) } }
            }) { Text("Save") } },
            dismissButton = { TextButton({ namingNew = false; naming = null }) { Text("Cancel") } })
    }
    deleting?.let { f ->
        AlertDialog({ deleting = null }, title = { Text("Delete “${f.name}”?") }, text = { Text("The photos stay in All photos.") },
            confirmButton = { TextButton({ deleting = null; if (folder == f.id) folder = null; scope.launch { runCatching { album.deleteFolder(trip.id, f.id) }.onFailure { app.report(it) } } }) { Text("Delete folder", color = c.negative) } },
            dismissButton = { TextButton({ deleting = null }) { Text("Cancel") } })
    }
}

@Composable
private fun Chip(title: String, icon: androidx.compose.ui.graphics.vector.ImageVector, selected: Boolean, onLong: (() -> Unit)? = null, onClick: () -> Unit) {
    val c = Theme.colors
    Row(Modifier.clip(RoundedCornerShape(50)).background(if (selected) c.brand else c.surfaceRaised)
        .combinedClickable(onClick = onClick, onLongClick = onLong).padding(horizontal = 12.dp, vertical = 7.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, tint = if (selected) c.onBrand else c.label, modifier = Modifier.size(16.dp))
        Text(" $title", style = IosType.subheadline, color = if (selected) c.onBrand else c.label)
    }
}

@Composable
fun Thumb(photo: TripPhoto, album: PhotoAlbum, modifier: Modifier = Modifier, size: Int = 360, scale: ContentScale = ContentScale.Crop) {
    var image by remember(photo.id) { mutableStateOf<ImageBitmap?>(null) }
    LaunchedEffect(photo.id) { image = album.thumbnail(photo, size) }
    Box(modifier.background(Theme.colors.surfaceRaised)) { image?.let { Image(it, null, Modifier.fillMaxSize(), contentScale = scale) } }
}

@Composable
private fun PhotoViewer(photos: List<TripPhoto>, start: TripPhoto, album: PhotoAlbum, onEdit: (TripPhoto) -> Unit, close: () -> Unit) {
    val app = LocalAppModel.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val pager = rememberPagerState(photos.indexOfFirst { it.id == start.id }.coerceAtLeast(0)) { photos.size }
    Dialog(close, DialogProperties(usePlatformDefaultWidth = false)) {
        Box(Modifier.fillMaxSize().background(Color.Black)) {
            HorizontalPager(pager, Modifier.fillMaxSize()) { page -> Thumb(photos[page], album, Modifier.fillMaxSize(), 2048, ContentScale.Fit) }
            val photo = photos.getOrNull(pager.currentPage)
            Row(Modifier.fillMaxWidth().padding(16.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Icon(Icons.Default.Cancel, "Close", tint = Color.White, modifier = Modifier.size(30.dp).clickable(onClick = close))
                Box(Modifier.weight(1f))
                Text("Edit", color = Color.White, style = IosType.headline, modifier = Modifier.clickable { photo?.let(onEdit) }.padding(horizontal = 6.dp).testTag("photoEdit"))
                Icon(Icons.Default.Download, "Save", tint = Color.White, modifier = Modifier.size(28.dp).clickable {
                    photo ?: return@clickable
                    scope.launch { val ok = album.bestForSaving(photo)?.first?.let { saveToGallery(context, it, "trip-${photo.id.toString().take(8)}") } == true; app.show(Toast(if (ok) "Saved to Photos" else "Couldn’t save", if (ok) Toast.Style.SUCCESS else Toast.Style.WARNING)) }
                })
                Icon(Icons.Default.Share, "Share", tint = Color.White, modifier = Modifier.size(28.dp).clickable {
                    photo ?: return@clickable
                    scope.launch {
                        val data = album.data(photo) ?: return@launch
                        val f = File(File(context.cacheDir, "exports").apply { mkdirs() }, "photo-${photo.id.toString().take(8)}.jpg").apply { writeBytes(data) }
                        context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).apply {
                            type = "image/jpeg"; putExtra(Intent.EXTRA_STREAM, FileProvider.getUriForFile(context, context.packageName + ".files", f)); addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }, null))
                    }
                })
            }
            photo?.let { p ->
                Row(Modifier.align(Alignment.BottomStart).padding(16.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Avatar(p.uploaderName, 26.dp, Theme.colors.brand)
                    Text(p.uploaderName + (p.takenAt?.let { " · " + Dates.dateTime(it) } ?: ""), style = IosType.footnote, color = Color.White)
                }
            }
        }
    }
}
