package com.asray.asraysplit.features.photos.editor

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sqrt

/** A bundled trip look: a 3D colour table graded from the iOS before/after sets, plus its corner darkening. */
@Serializable
data class TripLook(val id: String, val name: String, val lut: String, val vignette: Vignette? = null) {
    @Serializable data class Vignette(val r2: Double, val r4: Double)
}

/** 8-bit 3D LUT (red fastest, then green, then blue), applied with trilinear interpolation. */
class Lut(val size: Int, private val data: ByteArray) {
    fun apply(r: Float, g: Float, b: Float, out: FloatArray) {
        val n = size - 1
        val fr = r.coerceIn(0f, 1f) * n; val fg = g.coerceIn(0f, 1f) * n; val fb = b.coerceIn(0f, 1f) * n
        val r0 = fr.toInt().coerceAtMost(n - 1); val g0 = fg.toInt().coerceAtMost(n - 1); val b0 = fb.toInt().coerceAtMost(n - 1)
        val dr = fr - r0; val dg = fg - g0; val db = fb - b0
        for (ch in 0..2) {
            fun v(ri: Int, gi: Int, bi: Int) = (data[((bi * size + gi) * size + ri) * 3 + ch].toInt() and 0xFF) / 255f
            val c00 = v(r0, g0, b0) * (1 - dr) + v(r0 + 1, g0, b0) * dr
            val c10 = v(r0, g0 + 1, b0) * (1 - dr) + v(r0 + 1, g0 + 1, b0) * dr
            val c01 = v(r0, g0, b0 + 1) * (1 - dr) + v(r0 + 1, g0, b0 + 1) * dr
            val c11 = v(r0, g0 + 1, b0 + 1) * (1 - dr) + v(r0 + 1, g0 + 1, b0 + 1) * dr
            out[ch] = (c00 * (1 - dg) + c10 * dg) * (1 - db) + (c01 * (1 - dg) + c11 * dg) * db
        }
    }
}

/** The bundled trip looks (from `assets/filters`). */
class TripLooks(private val context: Context) {
    val looks: List<TripLook> by lazy {
        runCatching { Json.decodeFromString(ListSerializer(TripLook.serializer()), context.assets.open("filters/looks.json").bufferedReader().readText()) }.getOrDefault(emptyList())
    }
    private val luts = mutableMapOf<String, Lut>()
    fun lut(look: TripLook): Lut? = luts[look.lut] ?: runCatching {
        val bytes = context.assets.open("filters/${look.lut}.lut").readBytes()
        Lut(bytes[0].toInt() and 0xFF, bytes.copyOfRange(1, bytes.size))
    }.getOrNull()?.also { luts[look.lut] = it }
}

/**
 * Renders a [PhotoEdit] (port of iOS `PhotoEditRenderer`): look → adjustments → rotate/flip/straighten/crop →
 * vignette. The same pipeline draws the preview (small copy) and the saved photo (full size).
 */
class PhotoEditRenderer(private val looks: TripLooks?) {

    fun render(edit: PhotoEdit, source: Bitmap): Bitmap {
        val colored = color(edit, source)
        var out = geometry(colored, edit.crop)
        if (edit[Adjustment.SHARPNESS] > 0) out = sharpen(out, edit[Adjustment.SHARPNESS])
        val tripVignette = (edit.look as? EditLook.Trip)?.let { t -> looks?.looks?.firstOrNull { it.id == t.id }?.vignette }
        if (edit[Adjustment.VIGNETTE] > 0 || tripVignette != null) out = vignette(out, edit[Adjustment.VIGNETTE], tripVignette, edit.lookIntensity)
        return out
    }

    // region colour
    private fun color(edit: PhotoEdit, source: Bitmap): Bitmap {
        val w = source.width; val h = source.height
        val px = IntArray(w * h)
        source.getPixels(px, 0, w, 0, 0, w, h)
        val tripLut = (edit.look as? EditLook.Trip)?.let { t -> looks?.looks?.firstOrNull { it.id == t.id }?.let { looks.lut(it) } }
        val classic = (edit.look as? EditLook.Classic)?.look
        val t = edit.lookIntensity.toFloat().coerceIn(0f, 1f)
        val ev = edit[Adjustment.EXPOSURE] * 1.5
        val expGain = 2.0.pow(ev).toFloat()
        val warmth = edit[Adjustment.WARMTH].toFloat(); val tint = edit[Adjustment.TINT].toFloat()
        val s = (edit[Adjustment.SHADOWS] * 0.12).toFloat(); val hl = (edit[Adjustment.HIGHLIGHTS] * 0.12).toFloat()
        val toneCurve = if (s != 0f || hl != 0f) floatArrayOf(0f, 0.25f + s, 0.5f + (s + hl) / 4, 0.75f + hl, 1f) else null
        val contrast = (1 + edit[Adjustment.CONTRAST] * 0.4).toFloat(); val saturation = (1 + edit[Adjustment.SATURATION]).toFloat()
        val vib = edit[Adjustment.VIBRANCE].toFloat()
        val toLinear = FloatArray(256) { srgbToLinear(it / 255f) }
        val c = FloatArray(3); val o = FloatArray(3)
        for (i in px.indices) {
            val p = px[i]
            c[0] = ((p shr 16) and 0xFF) / 255f; c[1] = ((p shr 8) and 0xFF) / 255f; c[2] = (p and 0xFF) / 255f
            if (tripLut != null) { tripLut.apply(c[0], c[1], c[2], o); mix(c, o, t) }
            else if (classic != null) { o[0] = c[0]; o[1] = c[1]; o[2] = c[2]; ClassicLookRecipe.apply(classic, o); mix(c, o, t) }
            if (expGain != 1f) for (k in 0..2) c[k] = linearToSrgb(srgbToLinearF(c[k], toLinear) * expGain)
            if (warmth != 0f || tint != 0f) Ops.temperature(c, 6500f - warmth * 2500f, tint * 60f)
            if (toneCurve != null) for (k in 0..2) c[k] = Ops.curve(c[k], toneCurve)
            if (contrast != 1f || saturation != 1f) Ops.controls(c, saturation, contrast, 0f)
            if (vib != 0f) Ops.vibrance(c, vib)
            px[i] = (p and 0xFF000000.toInt()) or (q(c[0]) shl 16) or (q(c[1]) shl 8) or q(c[2])
        }
        return Bitmap.createBitmap(px, w, h, Bitmap.Config.ARGB_8888)
    }

    private fun mix(c: FloatArray, o: FloatArray, t: Float) { for (k in 0..2) c[k] = c[k] + (o[k] - c[k]) * t }
    // endregion

    // region geometry
    fun geometry(input: Bitmap, crop: CropSettings): Bitmap {
        if (crop.isIdentity) return input
        val turns = ((crop.quarterTurns % 4) + 4) % 4
        val (fw, fh) = crop.orientedSize(input.width, input.height)
        val m = Matrix()
        // Quarter turns about the centre, then flip, then straighten (zoomed to fill), all in the oriented frame.
        m.postTranslate(-input.width / 2f, -input.height / 2f)
        m.postRotate(90f * turns)
        if (crop.flipped) m.postScale(-1f, 1f)
        if (kotlin.math.abs(crop.straighten) >= 0.01) {
            val scale = CropSettings.straightenScale(crop.straighten, fw.toDouble(), fh.toDouble()).toFloat()
            m.postRotate(crop.straighten.toFloat()); m.postScale(scale, scale)
        }
        m.postTranslate(fw / 2f, fh / 2f)
        val r = crop.rect
        val cx = (r.x * fw).roundToInt(); val cy = (r.y * fh).roundToInt()
        val cw = max(1, (r.w * fw).roundToInt()); val ch = max(1, (r.h * fh).roundToInt())
        m.postTranslate(-cx.toFloat(), -cy.toFloat())
        val out = Bitmap.createBitmap(cw, ch, Bitmap.Config.ARGB_8888)
        Canvas(out).drawBitmap(input, m, Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG))
        return out
    }
    // endregion

    // region finishing
    private fun sharpen(input: Bitmap, amount: Double): Bitmap {
        val w = input.width; val h = input.height
        if (w < 3 || h < 3) return input
        val src = IntArray(w * h); input.getPixels(src, 0, w, 0, 0, w, h)
        val dst = src.copyOf()
        val k = (amount * 0.8).toFloat()
        for (y in 1 until h - 1) for (x in 1 until w - 1) {
            val i = y * w + x
            var out = src[i] and 0xFF000000.toInt()
            for (shift in intArrayOf(16, 8, 0)) {
                val c = (src[i] shr shift) and 0xFF
                val blur = (((src[i - 1] shr shift) and 0xFF) + ((src[i + 1] shr shift) and 0xFF) + ((src[i - w] shr shift) and 0xFF) + ((src[i + w] shr shift) and 0xFF)) / 4f
                out = out or ((c + (c - blur) * k).roundToInt().coerceIn(0, 255) shl shift)
            }
            dst[i] = out
        }
        return Bitmap.createBitmap(dst, w, h, Bitmap.Config.ARGB_8888)
    }

    private fun vignette(input: Bitmap, amount: Double, look: TripLook.Vignette?, lookStrength: Double): Bitmap {
        val w = input.width; val h = input.height
        val px = IntArray(w * h); input.getPixels(px, 0, w, 0, 0, w, h)
        val cx = w / 2f; val cy = h / 2f
        val corner = hypot(cx, cy)
        val radius = hypot(w.toFloat(), h.toFloat()) * 0.42f
        val intensity = (amount.coerceIn(0.0, 1.0) * 0.9).toFloat()
        for (y in 0 until h) for (x in 0 until w) {
            val d = hypot(x - cx, y - cy)
            var gain = 1f
            look?.let { v ->
                val r = (d / corner).toDouble()
                val full = (1 + v.r2 * r * r + v.r4 * r * r * r * r).coerceIn(0.5, 1.5)
                gain *= (1 + lookStrength * (full - 1)).toFloat()
            }
            if (intensity > 0) {
                // Core Image vignetteEffect: smooth falloff from `radius` outward.
                val t = ((d - radius * 0.4f) / (radius * 1.2f)).coerceIn(0f, 1f)
                gain *= 1 - intensity * (t * t * (3 - 2 * t))
            }
            if (gain == 1f) continue
            val p = px[y * w + x]
            fun ch(shift: Int) = q(linearToSrgb(srgbToLinear(((p shr shift) and 0xFF) / 255f) * gain))
            px[y * w + x] = (p and 0xFF000000.toInt()) or (ch(16) shl 16) or (ch(8) shl 8) or ch(0)
        }
        return Bitmap.createBitmap(px, w, h, Bitmap.Config.ARGB_8888)
    }
    // endregion

    companion object {
        fun q(v: Float) = (v.coerceIn(0f, 1f) * 255f + 0.5f).toInt()
        fun srgbToLinear(v: Float): Float = if (v <= 0.04045f) v / 12.92f else ((v + 0.055f) / 1.055f).toDouble().pow(2.4).toFloat()
        fun linearToSrgb(v: Float): Float { val x = v.coerceIn(0f, 1f); return if (x <= 0.0031308f) x * 12.92f else (1.055 * x.toDouble().pow(1 / 2.4) - 0.055).toFloat() }
        private fun srgbToLinearF(v: Float, table: FloatArray) = table[(v.coerceIn(0f, 1f) * 255f + 0.5f).toInt()]

        /** Downscaled copy for the live preview. */
        fun previewCopy(source: Bitmap, maxSide: Int = 1080): Bitmap {
            val scale = min(1f, maxSide.toFloat() / max(source.width, source.height))
            return if (scale >= 1f) source else Bitmap.createScaledBitmap(source, (source.width * scale).roundToInt(), (source.height * scale).roundToInt(), true)
        }
    }
}

/** Colour operations matching the Core Image filters the iOS editor uses (values are sRGB-encoded 0…1). */
object Ops {
    private fun luma(c: FloatArray) = 0.2126f * c[0] + 0.7152f * c[1] + 0.0722f * c[2]

    /** CIColorControls: brightness, contrast about mid-grey, saturation about luma. */
    fun controls(c: FloatArray, saturation: Float, contrast: Float, brightness: Float) {
        val y = luma(c)
        for (k in 0..2) {
            var v = y + (c[k] - y) * saturation
            v += brightness
            v = (v - 0.5f) * contrast + 0.5f
            c[k] = v.coerceIn(0f, 1f)
        }
    }

    /** CIVibrance: saturates muted colours more than already-vivid ones. */
    fun vibrance(c: FloatArray, amount: Float) {
        val mx = max(c[0], max(c[1], c[2])); val mn = min(c[0], min(c[1], c[2]))
        val sat = mx - mn
        val factor = 1 + amount * (1 - sat) * 0.9f
        val y = luma(c)
        for (k in 0..2) c[k] = (y + (c[k] - y) * factor).coerceIn(0f, 1f)
    }

    /** CITemperatureAndTint from neutral 6500 K: a lower target warms the photo; positive tint moves toward magenta. */
    fun temperature(c: FloatArray, target: Float, tint: Float) {
        val t = (6500f - target) / 2500f
        val r = 1 + 0.14f * t; val b = 1 - 0.16f * t; val g = 1 - tint * 0.0018f
        c[0] = (c[0] * r).coerceIn(0f, 1f); c[1] = (c[1] * g).coerceIn(0f, 1f); c[2] = (c[2] * b).coerceIn(0f, 1f)
    }

    /** CIToneCurve through five points at x = 0, .25, .5, .75, 1 (piecewise linear). */
    fun curve(v: Float, ys: FloatArray): Float {
        val x = v.coerceIn(0f, 1f) * 4
        val i = x.toInt().coerceAtMost(3)
        val f = x - i
        return (ys[i] + (ys[i + 1] - ys[i]) * f).coerceIn(0f, 1f)
    }

    fun curve(v: Float, points: List<Pair<Float, Float>>): Float {
        val ys = FloatArray(5) { points[it].second }
        if (points[0].first != 0f) return v
        return curve(v, ys)
    }

    fun matrix(c: FloatArray, r: FloatArray, g: FloatArray, b: FloatArray, bias: FloatArray) {
        val (x, y, z) = Triple(c[0], c[1], c[2])
        c[0] = (x * r[0] + y * r[1] + z * r[2] + bias[0]).coerceIn(0f, 1f)
        c[1] = (x * g[0] + y * g[1] + z * g[2] + bias[1]).coerceIn(0f, 1f)
        c[2] = (x * b[0] + y * b[1] + z * b[2] + bias[2]).coerceIn(0f, 1f)
    }

    fun sqrtSafe(v: Float) = sqrt(max(0f, v))
}

/** The classic looks, same recipes as iOS `ClassicLookRecipe`. */
object ClassicLookRecipe {
    private val fadeCurve = floatArrayOf(0.1f, 0.3f, 0.52f, 0.74f, 0.93f)
    private val noirCurve = floatArrayOf(0f, 0.17f, 0.48f, 0.82f, 1f)
    private val instantCurve = floatArrayOf(0.06f, 0.27f, 0.53f, 0.77f, 0.96f)
    private val dramaticCurve = floatArrayOf(0f, 0.2f, 0.5f, 0.8f, 1f)

    fun apply(look: ClassicLook, c: FloatArray) {
        when (look) {
            ClassicLook.VIVID -> { Ops.controls(c, 1.18f, 1.1f, 0f); Ops.vibrance(c, 0.45f) }
            ClassicLook.WARM -> { Ops.temperature(c, 5200f, 6f); Ops.controls(c, 1.06f, 1.02f, 0f) }
            ClassicLook.COOL -> { Ops.temperature(c, 7900f, -4f); Ops.controls(c, 0.96f, 1.04f, 0f) }
            ClassicLook.MONO -> Ops.controls(c, 0f, 1.06f, 0f)
            ClassicLook.NOIR -> { Ops.controls(c, 0f, 1.35f, -0.03f); for (k in 0..2) c[k] = Ops.curve(c[k], noirCurve) }
            ClassicLook.FADE -> { for (k in 0..2) c[k] = Ops.curve(c[k], fadeCurve); Ops.controls(c, 0.78f, 1f, 0f) }
            ClassicLook.CHROME -> { Ops.controls(c, 1.22f, 1.16f, 0f); Ops.matrix(c, floatArrayOf(1.02f, 0f, 0f), floatArrayOf(0f, 1f, 0.02f), floatArrayOf(0f, 0.03f, 1.06f), floatArrayOf(0f, 0f, 0.01f)) }
            ClassicLook.INSTANT -> { for (k in 0..2) c[k] = Ops.curve(c[k], instantCurve); Ops.temperature(c, 5800f, 10f); Ops.controls(c, 0.86f, 1.04f, 0f) }
            ClassicLook.DRAMATIC -> { Ops.controls(c, 0.92f, 1.32f, -0.02f); for (k in 0..2) c[k] = Ops.curve(c[k], dramaticCurve) }
            ClassicLook.GOLDEN_HOUR -> {
                Ops.temperature(c, 4600f, 12f)
                Ops.matrix(c, floatArrayOf(1.06f, 0.02f, 0f), floatArrayOf(0.02f, 1f, 0f), floatArrayOf(0f, 0f, 0.9f), floatArrayOf(0.015f, 0.008f, 0f))
                Ops.controls(c, 1.08f, 1.03f, 0.01f)
            }
        }
    }
}
