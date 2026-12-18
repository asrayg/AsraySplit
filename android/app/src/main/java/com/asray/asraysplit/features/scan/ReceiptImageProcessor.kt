package com.asray.asraysplit.features.scan

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.media.ExifInterface
import com.asray.asraysplit.core.model.PreparedReceipt
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import java.util.UUID

/**
 * Normalizes receipts before upload (iOS `ReceiptImageProcessor`): fixes orientation, downsizes to ≤2400 px,
 * re-encodes as JPEG (stripping EXIF/GPS) and computes the SHA-256 and 64-bit dHash used for duplicate detection.
 */
object ReceiptImageProcessor {
    const val MAX_DIMENSION = 2400
    const val JPEG_QUALITY = 72

    class TooSmall : Exception("This image is too small to read.")
    class Unreadable : Exception("This image couldn’t be read.")

    fun decode(original: ByteArray): Bitmap {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(original, 0, original.size, bounds)
        if (bounds.outWidth <= 0) throw Unreadable()
        var sample = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= MAX_DIMENSION) sample *= 2
        var bitmap = BitmapFactory.decodeByteArray(original, 0, original.size, BitmapFactory.Options().apply { inSampleSize = sample }) ?: throw Unreadable()
        val rotation = when (runCatching { ExifInterface(ByteArrayInputStream(original)).getAttributeInt(ExifInterface.TAG_ORIENTATION, 1) }.getOrDefault(1)) {
            ExifInterface.ORIENTATION_ROTATE_90 -> 90f; ExifInterface.ORIENTATION_ROTATE_180 -> 180f; ExifInterface.ORIENTATION_ROTATE_270 -> 270f; else -> 0f
        }
        if (rotation != 0f) bitmap = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, Matrix().apply { postRotate(rotation) }, true)
        return bitmap
    }

    fun prepare(image: Bitmap, id: UUID = UUID.randomUUID()): PreparedReceipt {
        if (image.width < 200 || image.height < 200) throw TooSmall()
        val scale = minOf(1f, MAX_DIMENSION.toFloat() / maxOf(image.width, image.height))
        val w = Math.round(image.width * scale); val h = Math.round(image.height * scale)
        val rendered = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        Canvas(rendered).apply { drawColor(Color.WHITE); drawBitmap(Bitmap.createScaledBitmap(image, w, h, true), 0f, 0f, null) }
        val out = ByteArrayOutputStream()
        if (!rendered.compress(Bitmap.CompressFormat.JPEG, JPEG_QUALITY, out)) throw Unreadable()
        val data = out.toByteArray()
        return PreparedReceipt(id, data, "image/jpeg", "jpg", w, h, sha256(data), differenceHash(rendered))
    }

    fun sha256(data: ByteArray): String = MessageDigest.getInstance("SHA-256").digest(data).joinToString("") { "%02x".format(it) }

    /** 64-bit dHash: robust to re-encoding and small crops. */
    fun differenceHash(image: Bitmap): String {
        val small = Bitmap.createScaledBitmap(image, 9, 8, true)
        var hash = 0UL
        for (row in 0 until 8) for (col in 0 until 8) {
            hash = hash shl 1
            if (gray(small.getPixel(col, row)) > gray(small.getPixel(col + 1, row))) hash = hash or 1UL
        }
        return hash.toString(16).padStart(16, '0')
    }

    private fun gray(p: Int) = (Color.red(p) * 299 + Color.green(p) * 587 + Color.blue(p) * 114) / 1000
}
