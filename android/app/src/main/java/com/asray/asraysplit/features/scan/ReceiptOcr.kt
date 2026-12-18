package com.asray.asraysplit.features.scan

import android.graphics.Bitmap
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlin.math.abs

/** On-device OCR with ML Kit (bundled Latin model; nothing leaves the phone). Returns visual lines, top to bottom. */
object ReceiptOcr {
    suspend fun recognizeLines(bitmap: Bitmap): List<String> {
        val recognizer = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
        val text = suspendCancellableCoroutine { cont ->
            recognizer.process(InputImage.fromBitmap(bitmap, 0))
                .addOnSuccessListener { cont.resume(it) }
                .addOnFailureListener { cont.resumeWithException(it) }
        }
        recognizer.close()
        // Group ML Kit lines into visual rows (same baseline), left to right, like the iOS Vision grouping.
        data class Piece(val midY: Float, val minX: Int, val text: String)
        val tolerance = bitmap.height * 0.008f
        val pieces = text.textBlocks.flatMap { b -> b.lines.mapNotNull { l -> l.boundingBox?.let { Piece(it.exactCenterY(), it.left, l.text) } } }
            .sortedBy { it.midY }
        val rows = mutableListOf<MutableList<Piece>>()
        for (p in pieces) {
            val row = rows.lastOrNull()
            if (row != null && abs(row.map { it.midY }.average().toFloat() - p.midY) < tolerance) row += p else rows += mutableListOf(p)
        }
        return rows.map { r -> r.sortedBy { it.minX }.joinToString(" ") { it.text } }
    }
}
