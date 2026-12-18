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
class PhotoAlbum(private val service: PhotoService, private val cacheDir: File?, var userId: UserID?, var displayName: String) {
    data class State(
        val photos: Map<UUID, TripPhoto> = emptyMap(),
        val folders: Map<TripID, List<PhotoFolder>> = emptyMap(),
        val pendingUpload: Set<UUID> = emptySet(),
        val version: Int = 0,
    )

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()
    private val memory = mutableMapOf<String, ImageBitmap>()
    private val bytes = mutableMapOf<UUID, ByteArray>()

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
            _state.update { s -> s.copy(photos = s.photos + (photo.id to photo), pendingUpload = s.pendingUpload + photo.id, version = s.version + 1) }
            ids += photo.id
        }
        retryUploads()
        ids
    }

    suspend fun retryUploads() {
        for (id in _state.value.pendingUpload) {
            val photo = _state.value.photos[id] ?: continue
            val data = load(id) ?: continue
            try {
                val stored = service.uploadPhoto(photo, data)
                _state.update { s -> s.copy(photos = s.photos + (id to stored), pendingUpload = s.pendingUpload - id, version = s.version + 1) }
            } catch (t: Throwable) {
                if (ChatStore.isPermanent(t.asAppError)) _state.update { it.copy(pendingUpload = it.pendingUpload - id) }
            }
        }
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
    private fun store(id: UUID, data: ByteArray) { bytes[id] = data; runCatching { file(id)?.writeBytes(data) } }
    private fun load(id: UUID): ByteArray? = bytes[id] ?: file(id)?.takeIf { it.exists() }?.readBytes()?.also { bytes[id] = it }

    data class Prepared(val data: ByteArray, val width: Int, val height: Int, val takenAt: Instant?)

    companion object {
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
