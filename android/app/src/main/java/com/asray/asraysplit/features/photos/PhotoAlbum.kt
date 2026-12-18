package com.asray.asraysplit.features.photos

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import com.asray.asraysplit.core.model.PhotoFolder
import com.asray.asraysplit.core.model.TripID
import com.asray.asraysplit.core.model.TripPhoto
import com.asray.asraysplit.core.model.UserID
import com.asray.asraysplit.core.support.asAppError
import com.asray.asraysplit.data.PhotoService
import com.asray.asraysplit.features.chat.ChatStore
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.withContext
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.UUID

/**
 * Shared trip album (port of iOS `TripPhotoStore`, simplified): photos are downscaled to ≤2048 px and re-encoded as
 * JPEG (dropping GPS/EXIF), kept in an on-device cache, and uploaded; other members' photos are downloaded on demand.
 */
/**
 * Shared trip albums (iOS `TripPhotoStore`): each photo is resized to ≤2048 px with EXIF/location removed, and a
 * full-resolution copy (the `-full.jpg` object) is kept for saving. Uploads wait for Wi-Fi (unmetered), like iOS;
 * "Sync now" sends them over mobile data too.
 */
class PhotoAlbum(
    private val service: PhotoService, private val cacheDir: File?, var userId: UserID?, var displayName: String,
    private val onWiFi: () -> Boolean = { true },
) {
    data class State(
        val photos: Map<UUID, TripPhoto> = emptyMap(),
        val folders: Map<TripID, List<PhotoFolder>> = emptyMap(),
        val pendingUpload: Set<UUID> = emptySet(),
        /** Full-resolution copies on this phone not yet on the server. */
        val pendingFullUpload: Set<UUID> = emptySet(),
        val onWiFi: Boolean = true,
        val syncing: Boolean = false,
        val version: Int = 0,
    )

    @kotlinx.serialization.Serializable
    private data class Index(val pending: List<TripPhoto> = emptyList(), val pendingFull: List<TripPhoto> = emptyList())

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()
    private val memory = mutableMapOf<String, ImageBitmap>()
    private val bytes = mutableMapOf<UUID, ByteArray>()
    private val syncLock = kotlinx.coroutines.sync.Mutex()

    init { loadIndex() }

    fun photos(tripId: TripID, s: State = _state.value) = s.photos.values.filter { it.tripId == tripId }.sortedByDescending { it.sortDate }

    suspend fun refresh(tripId: TripID) {
        runCatching { service.listPhotos(tripId) }.getOrNull()?.let { remote ->
            _state.update { s -> s.copy(photos = s.photos.filterValues { it.tripId != tripId || it.id in s.pendingUpload } + remote.associateBy { it.id }, version = s.version + 1) }
        }
        runCatching { service.listPhotoFolders(tripId) }.getOrNull()?.let { f -> _state.update { it.copy(folders = it.folders + (tripId to f)) } }
        retryUploads()
    }

    /** Adds photos from the picker. Returns the ids of the ones that could be prepared. */
    suspend fun add(originals: List<ByteArray>, tripId: TripID, folderId: UUID? = null): List<UUID> = withContext(Dispatchers.Default) {
        val ids = mutableListOf<UUID>()
        for (original in originals) {
            val prepared = prepare(original) ?: continue
            val photo = TripPhoto(UUID.randomUUID(), tripId, userId, displayName, prepared.width, prepared.height, prepared.data.size,
                prepared.takenAt, Instant.now(), folderId)
            store(photo.id, prepared.data)
            val full = runCatching { fullResolution(original) }.getOrNull()
            full?.let { data -> runCatching { fullFile(photo.id)?.writeBytes(data) } }
            _state.update { s -> s.copy(photos = s.photos + (photo.id to photo), pendingUpload = s.pendingUpload + photo.id,
                pendingFullUpload = if (full != null && cacheDir != null) s.pendingFullUpload + photo.id else s.pendingFullUpload, version = s.version + 1) }
            ids += photo.id
        }
        saveIndex()
        retryUploads()
        ids
    }

    /** Network changed: on Wi-Fi, send what's waiting. */
    suspend fun networkChanged() {
        val wifi = onWiFi()
        val cameOnline = wifi && !_state.value.onWiFi
        _state.update { it.copy(onWiFi = wifi) }
        if (cameOnline) sync()
    }

    suspend fun retryUploads() = sync(allowCellular = false)

    /** Uploads waiting photos, then their full-quality copies. Without [allowCellular] it waits for Wi-Fi. */
    suspend fun sync(allowCellular: Boolean = false) {
        _state.update { it.copy(onWiFi = onWiFi()) }
        if (!allowCellular && !_state.value.onWiFi) return
        if (!syncLock.tryLock()) return
        _state.update { it.copy(syncing = true) }
        try {
            for (id in _state.value.pendingUpload) {
                val photo = _state.value.photos[id] ?: continue
                val data = load(id) ?: continue
                try {
                    val stored = service.uploadPhoto(photo, data)
                    _state.update { s -> s.copy(photos = s.photos + (id to stored), pendingUpload = s.pendingUpload - id, version = s.version + 1) }
                } catch (t: Throwable) {
                    if (ChatStore.isPermanent(t.asAppError)) _state.update { it.copy(pendingUpload = it.pendingUpload - id, pendingFullUpload = it.pendingFullUpload - id) }
                }
            }
            // Full-quality copies go up after their photo is registered (they're large, so the Wi-Fi rule applies too).
            for (id in _state.value.pendingFullUpload) {
                if (id in _state.value.pendingUpload) continue
                val photo = _state.value.photos[id]
                val data = fullFile(id)?.takeIf { it.exists() }?.readBytes()
                if (photo == null || data == null) { _state.update { it.copy(pendingFullUpload = it.pendingFullUpload - id) }; continue }
                try {
                    service.uploadFullPhoto(photo, data)
                    _state.update { it.copy(pendingFullUpload = it.pendingFullUpload - id) }
                } catch (t: Throwable) {
                    if (ChatStore.isPermanent(t.asAppError)) _state.update { it.copy(pendingFullUpload = it.pendingFullUpload - id) }
                }
            }
        } finally {
            _state.update { it.copy(syncing = false) }
            syncLock.unlock()
            saveIndex()
        }
    }

    /**
     * The best bytes to save: this phone's full-quality copy, else the server's (downloaded now, on any network
     * because the person asked), else the album copy. Second value is false for the album-copy fallback.
     */
    suspend fun bestForSaving(photo: TripPhoto): Pair<ByteArray, Boolean>? {
        fullFile(photo.id)?.takeIf { it.exists() }?.readBytes()?.let { return it to true }
        runCatching { service.downloadFullPhoto(photo) }.getOrNull()
            ?.takeIf { it.size in 4..TripPhoto.MAX_BYTES && it[0] == 0xFF.toByte() && it[1] == 0xD8.toByte() }
            ?.let { data -> runCatching { fullFile(photo.id)?.writeBytes(data) }; return data to true }
        return data(photo)?.let { it to false }
    }

    suspend fun move(tripId: TripID, ids: List<UUID>, folderId: UUID?) {
        val moved = service.movePhotos(tripId, ids, folderId)
        _state.update { s -> s.copy(photos = s.photos + moved.associateBy { it.id }, version = s.version + 1) }
    }

    suspend fun saveFolder(tripId: TripID, name: String, id: UUID = UUID.randomUUID()) {
        service.savePhotoFolder(tripId, id, name)
        refresh(tripId)
    }

    suspend fun deleteFolder(tripId: TripID, id: UUID) { service.deletePhotoFolder(id); refresh(tripId) }

    /** JPEG bytes of a photo: local cache first, then the server. */
    suspend fun data(photo: TripPhoto): ByteArray? = load(photo.id) ?: runCatching { service.downloadPhoto(photo) }.getOrNull()?.also { store(photo.id, it) }

    suspend fun thumbnail(photo: TripPhoto, size: Int = 360): ImageBitmap? {
        memory["${photo.id}-$size"]?.let { return it }
        val data = data(photo) ?: return null
        return withContext(Dispatchers.Default) {
            val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(data, 0, data.size, opts)
            var sample = 1
            while (opts.outWidth / (sample * 2) >= size && opts.outHeight / (sample * 2) >= size) sample *= 2
            BitmapFactory.decodeByteArray(data, 0, data.size, BitmapFactory.Options().apply { inSampleSize = sample })?.asImageBitmap()
        }?.also { memory["${photo.id}-$size"] = it }
    }

    private fun file(id: UUID) = cacheDir?.let { File(it, "photos").apply { mkdirs() }.resolve("$id.jpg") }
    private fun fullFile(id: UUID) = cacheDir?.let { File(it, "photos").apply { mkdirs() }.resolve("${id.toString().lowercase()}-full.jpg") }
    private fun indexFile() = cacheDir?.let { File(it, "photos").apply { mkdirs() }.resolve("index.json") }

    private fun saveIndex() {
        val f = indexFile() ?: return
        val s = _state.value
        runCatching { f.writeText(com.asray.asraysplit.core.support.JsonCoding.json.encodeToString(Index.serializer(),
            Index(s.pendingUpload.mapNotNull { s.photos[it] }, s.pendingFullUpload.mapNotNull { s.photos[it] }))) }
    }

    private fun loadIndex() {
        val f = indexFile()?.takeIf { it.exists() } ?: return
        val index = runCatching { com.asray.asraysplit.core.support.JsonCoding.json.decodeFromString(Index.serializer(), f.readText()) }.getOrNull() ?: return
        _state.value = State(photos = (index.pending + index.pendingFull).associateBy { it.id }, pendingUpload = index.pending.map { it.id }.toSet(),
            pendingFullUpload = index.pendingFull.map { it.id }.toSet())
    }
    private fun store(id: UUID, data: ByteArray) { bytes[id] = data; runCatching { file(id)?.writeBytes(data) } }
    private fun load(id: UUID): ByteArray? = bytes[id] ?: file(id)?.takeIf { it.exists() }?.readBytes()?.also { bytes[id] = it }

    data class Prepared(val data: ByteArray, val width: Int, val height: Int, val takenAt: Instant?)

    companion object {
        /**
         * Re-encodes at the original pixel size (orientation applied, location/EXIF dropped), lowering JPEG quality
         * only as far as needed to fit the storage limit (iOS `fullResolution`). Null if it can't fit.
         */
        fun fullResolution(original: ByteArray): ByteArray? {
            var bitmap = BitmapFactory.decodeByteArray(original, 0, original.size) ?: return null
            val exif = runCatching { ExifInterface(ByteArrayInputStream(original)) }.getOrNull()
            val rotation = when (exif?.getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)) {
                ExifInterface.ORIENTATION_ROTATE_90 -> 90f; ExifInterface.ORIENTATION_ROTATE_180 -> 180f; ExifInterface.ORIENTATION_ROTATE_270 -> 270f; else -> 0f
            }
            if (rotation != 0f) bitmap = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, Matrix().apply { postRotate(rotation) }, true)
            for (quality in listOf(95, 90, 82, 72)) {
                val out = ByteArrayOutputStream()
                bitmap.compress(Bitmap.CompressFormat.JPEG, quality, out)
                if (out.size() <= TripPhoto.MAX_BYTES) return out.toByteArray()
            }
            return null
        }

        /** Downscales to ≤2048 px, applies EXIF orientation, re-encodes as JPEG (drops GPS/EXIF). */
        fun prepare(original: ByteArray, maxDimension: Int = TripPhoto.MAX_DIMENSION): Prepared? {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(original, 0, original.size, bounds)
            if (bounds.outWidth <= 0) return null
            var sample = 1
            while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= maxDimension) sample *= 2
            var bitmap = BitmapFactory.decodeByteArray(original, 0, original.size, BitmapFactory.Options().apply { inSampleSize = sample }) ?: return null
            val exif = runCatching { ExifInterface(ByteArrayInputStream(original)) }.getOrNull()
            val rotation = when (exif?.getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)) {
                ExifInterface.ORIENTATION_ROTATE_90 -> 90f; ExifInterface.ORIENTATION_ROTATE_180 -> 180f; ExifInterface.ORIENTATION_ROTATE_270 -> 270f; else -> 0f
            }
            val scale = minOf(1f, maxDimension.toFloat() / maxOf(bitmap.width, bitmap.height))
            if (rotation != 0f || scale < 1f) {
                val m = Matrix().apply { postScale(scale, scale); postRotate(rotation) }
                bitmap = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, m, true)
            }
            val takenAt = exif?.getAttribute(ExifInterface.TAG_DATETIME_ORIGINAL)?.let {
                runCatching { LocalDateTime.parse(it, DateTimeFormatter.ofPattern("yyyy:MM:dd HH:mm:ss")).atZone(ZoneId.systemDefault()).toInstant() }.getOrNull()
            }
            val out = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.JPEG, 80, out)
            if (out.size() > TripPhoto.MAX_BYTES) return null
            return Prepared(out.toByteArray(), bitmap.width, bitmap.height, takenAt)
        }
    }
}
