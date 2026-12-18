package com.asray.asraysplit.features.widget

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import com.asray.asraysplit.core.support.JsonCoding
import java.io.ByteArrayOutputStream
import java.io.File

/**
 * The widget's files in app-private storage (`files/widget/`): `snapshot.json`, the downscaled trip photos, and
 * which trip each placed widget shows. Never backed up (the app disables backup), never shared.
 */
class WidgetStorage(context: Context) {
    private val app = context.applicationContext
    val dir: File = File(app.filesDir, "widget")
    private val file = File(dir, "snapshot.json")
    private val picks = app.getSharedPreferences("widget_picks", Context.MODE_PRIVATE)

    fun read(): WidgetSnapshot = runCatching {
        if (!file.exists()) WidgetSnapshot.EMPTY
        else JsonCoding.json.decodeFromString(WidgetSnapshot.serializer(), file.readText())
    }.getOrDefault(WidgetSnapshot.EMPTY)

    @Synchronized
    fun write(snapshot: WidgetSnapshot) {
        dir.mkdirs()
        val tmp = File(dir, "snapshot.json.tmp")
        tmp.writeText(JsonCoding.json.encodeToString(WidgetSnapshot.serializer(), snapshot))
        if (!tmp.renameTo(file)) { file.delete(); tmp.renameTo(file) }
        // Photos no trip points at any more (photo changed, trip left) are deleted.
        val keep = snapshot.trips.mapNotNull { it.photoFile }.toSet()
        dir.listFiles { f -> f.name.endsWith(".jpg") && f.name !in keep }?.forEach { it.delete() }
    }

    fun photo(name: String?): File? = name?.let { File(dir, it) }?.takeIf { it.exists() }

    fun savePhoto(name: String, jpeg: ByteArray) {
        dir.mkdirs()
        val tmp = File(dir, "$name.tmp")
        tmp.writeBytes(jpeg)
        tmp.renameTo(File(dir, name))
    }

    /** Sign-out and account deletion: nothing about the account stays on the home screen. */
    @Synchronized
    fun wipe() {
        dir.deleteRecursively()
        picks.edit().clear().apply()
    }

    fun pickedTrip(appWidgetId: Int): String? = picks.getString("trip.$appWidgetId", null)
    fun setPickedTrip(appWidgetId: Int, tripId: String?) {
        picks.edit().apply { if (tripId == null) remove("trip.$appWidgetId") else putString("trip.$appWidgetId", tripId) }.apply()
    }
    fun forget(appWidgetId: Int) = setPickedTrip(appWidgetId, null)

    companion object {
        /** Widget photos stay well under the RemoteViews bitmap budget and ~500 KB on disk. */
        const val MAX_PHOTO_BYTES = 500 * 1024
        const val MAX_PHOTO_DIMENSION = 640

        /** Decodes [bytes], scales the longer side to [maxDimension] and re-encodes as JPEG under [maxBytes]. */
        fun downscale(bytes: ByteArray, maxDimension: Int = MAX_PHOTO_DIMENSION, maxBytes: Int = MAX_PHOTO_BYTES): ByteArray? {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
            var sample = 1
            while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= maxDimension) sample *= 2
            val decoded = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample }) ?: return null
            val scale = minOf(1f, maxDimension.toFloat() / maxOf(decoded.width, decoded.height))
            val bitmap = if (scale < 1f) Bitmap.createScaledBitmap(decoded, (decoded.width * scale).toInt().coerceAtLeast(1),
                (decoded.height * scale).toInt().coerceAtLeast(1), true) else decoded
            var quality = 85
            while (true) {
                val out = ByteArrayOutputStream()
                bitmap.compress(Bitmap.CompressFormat.JPEG, quality, out)
                if (out.size() <= maxBytes || quality <= 40) return out.toByteArray().takeIf { it.size <= maxBytes }
                quality -= 15
            }
        }
    }
}
