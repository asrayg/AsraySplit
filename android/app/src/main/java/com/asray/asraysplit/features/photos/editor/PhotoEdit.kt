package com.asray.asraysplit.features.photos.editor

import kotlinx.serialization.Serializable
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/** Classic one-tap looks (iOS `ClassicLook`). */
@Serializable
enum class ClassicLook(val title: String) {
    VIVID("Vivid"), WARM("Warm"), COOL("Cool"), MONO("Mono"), NOIR("Noir"), FADE("Fade"), CHROME("Chrome"), INSTANT("Instant"), DRAMATIC("Dramatic"), GOLDEN_HOUR("Golden Hour")
}

/** The look applied before adjustments: nothing, a trip look (by id), or a classic look (iOS `EditLook`). */
@Serializable
sealed interface EditLook {
    val key: String
    @Serializable data object None : EditLook { override val key get() = "none" }
    @Serializable data class Trip(val id: String) : EditLook { override val key get() = "trip-$id" }
    @Serializable data class Classic(val look: ClassicLook) : EditLook { override val key get() = "classic-${look.name.lowercase()}" }
}

@Serializable
enum class Adjustment(val title: String, val bothWays: Boolean = true) {
    EXPOSURE("Brightness"), CONTRAST("Contrast"), SATURATION("Saturation"), WARMTH("Warmth"), TINT("Tint"),
    HIGHLIGHTS("Highlights"), SHADOWS("Shadows"), VIBRANCE("Vibrance"), SHARPNESS("Sharpness", false), VIGNETTE("Vignette", false);
    val range: ClosedFloatingPointRange<Double> get() = if (bothWays) -1.0..1.0 else 0.0..1.0
}

@Serializable
enum class AspectPreset(val title: String, val ratio: Double?) {
    FREE("Free", null), SQUARE("Square", 1.0), FOUR_FIVE("4:5", 4.0 / 5.0), NINE_SIXTEEN("9:16", 9.0 / 16.0), SIXTEEN_NINE("16:9", 16.0 / 9.0)
}

enum class CropCorner { TOP_LEFT, TOP_RIGHT, BOTTOM_LEFT, BOTTOM_RIGHT }

/** Normalized rect (0…1, origin top-left). */
@Serializable
data class NRect(val x: Double = 0.0, val y: Double = 0.0, val w: Double = 1.0, val h: Double = 1.0) {
    val maxX get() = x + w
    val maxY get() = y + h
}

/**
 * Rotate, flip, straighten and crop (iOS `CropSettings`). [rect] is normalized in the rotated, flipped and
 * straightened frame, so the same edit fits a photo of any resolution.
 */
@Serializable
data class CropSettings(
    val quarterTurns: Int = 0,
    val flipped: Boolean = false,
    val straighten: Double = 0.0,
    val aspect: AspectPreset = AspectPreset.FREE,
    val rect: NRect = NRect(),
) {
    val isIdentity get() = quarterTurns % 4 == 0 && !flipped && abs(straighten) < 0.01 && rect == NRect()

    fun orientedSize(w: Int, h: Int): Pair<Int, Int> = if (quarterTurns % 2 == 0) w to h else h to w

    fun setAspect(preset: AspectPreset, w: Int, h: Int): CropSettings {
        val (fw, fh) = orientedSize(w, h)
        return copy(aspect = preset, rect = centeredRect(preset, fw.toDouble(), fh.toDouble()))
    }

    /** Turns 90° (clockwise when [clockwise]); the crop turns with the photo. */
    fun rotate(clockwise: Boolean, w: Int, h: Int): CropSettings {
        val r = rect
        var next = copy(quarterTurns = (quarterTurns + if (clockwise) 1 else 3) % 4,
            rect = if (clockwise) NRect(1 - r.maxY, r.x, r.h, r.w) else NRect(r.y, 1 - r.maxX, r.h, r.w))
        if (aspect.ratio != null) { val (fw, fh) = next.orientedSize(w, h); next = next.copy(rect = centeredRect(aspect, fw.toDouble(), fh.toDouble())) }
        return next
    }

    fun flip() = copy(flipped = !flipped, rect = rect.copy(x = 1 - rect.maxX))

    fun move(dx: Double, dy: Double) = copy(rect = rect.copy(x = (rect.x + dx).coerceIn(0.0, 1 - rect.w), y = (rect.y + dy).coerceIn(0.0, 1 - rect.h)))

    /** Drags one corner to (px, py) (normalized), keeping the opposite corner fixed, the preset's shape and a minimum size. */
    fun drag(corner: CropCorner, px: Double, py: Double, w: Int, h: Int): CropSettings {
        val (fw, fh) = orientedSize(w, h)
        val (ax, ay) = when (corner) {
            CropCorner.TOP_LEFT -> rect.maxX to rect.maxY; CropCorner.TOP_RIGHT -> rect.x to rect.maxY
            CropCorner.BOTTOM_LEFT -> rect.maxX to rect.y; CropCorner.BOTTOM_RIGHT -> rect.x to rect.y
        }
        val x = px.coerceIn(0.0, 1.0); val y = py.coerceIn(0.0, 1.0)
        var nw = max(abs(x - ax), MIN_SIDE); var nh = max(abs(y - ay), MIN_SIDE)
        val left = corner == CropCorner.TOP_LEFT || corner == CropCorner.BOTTOM_LEFT
        val top = corner == CropCorner.TOP_LEFT || corner == CropCorner.TOP_RIGHT
        val maxW = if (left) ax else 1 - ax
        val maxH = if (top) ay else 1 - ay
        nw = min(nw, maxW); nh = min(nh, maxH)
        aspect.ratio?.let { ratio ->
            val k = ratio * fh / fw
            if (nw / nh > k) nw = nh * k else nh = nw / k
            if (nw > maxW) { nw = maxW; nh = nw / k }
            if (nh > maxH) { nh = maxH; nw = nh * k }
        }
        return copy(rect = NRect(if (left) ax - nw else ax, if (top) ay - nh else ay, nw, nh))
    }

    companion object {
        const val MIN_SIDE = 0.08
        const val MAX_STRAIGHTEN = 45.0

        fun centeredRect(aspect: AspectPreset, fw: Double, fh: Double): NRect {
            val ratio = aspect.ratio ?: return NRect()
            if (fw <= 0 || fh <= 0) return NRect()
            val frameRatio = fw / fh
            var w = 1.0; var h = 1.0
            if (ratio < frameRatio) w = ratio / frameRatio else h = frameRatio / ratio
            return NRect((1 - w) / 2, (1 - h) / 2, w, h)
        }

        /** Zoom applied while straightening so the rotated photo still covers its whole frame. */
        fun straightenScale(degrees: Double, fw: Double, fh: Double): Double {
            if (fw <= 0 || fh <= 0) return 1.0
            val a = Math.toRadians(abs(degrees)); val c = cos(a); val s = sin(a)
            return max(c + (fh / fw) * s, (fw / fh) * s + c)
        }
    }
}

/** Everything a person changed about a photo. Kept on this phone only; the shared trip photo is never changed. */
@Serializable
data class PhotoEdit(
    val look: EditLook = EditLook.None,
    val lookIntensity: Double = 1.0,
    val adjustments: Map<Adjustment, Double> = emptyMap(),
    val crop: CropSettings = CropSettings(),
) {
    val isIdentity get() = look == EditLook.None && adjustments.isEmpty() && crop.isIdentity
    operator fun get(a: Adjustment): Double = adjustments[a] ?: 0.0
    fun with(a: Adjustment, value: Double): PhotoEdit {
        val v = value.coerceIn(a.range.start, a.range.endInclusive)
        return copy(adjustments = if (abs(v) < 0.005) adjustments - a else adjustments + (a to v))
    }
}

/** Undo/redo (iOS `EditHistory`): slider drags update [current] live and [commit] once when the drag ends. */
class EditHistory(initial: PhotoEdit = PhotoEdit()) {
    var current: PhotoEdit = initial; private set
    private val past = ArrayDeque<PhotoEdit>()
    private val future = ArrayDeque<PhotoEdit>()
    private var checkpoint = initial
    val canUndo get() = past.isNotEmpty() || current != checkpoint
    val canRedo get() = future.isNotEmpty()

    fun update(edit: PhotoEdit) { current = edit }
    fun apply(edit: PhotoEdit) { current = edit; commit() }
    fun commit() {
        if (current == checkpoint) return
        past.addLast(checkpoint); while (past.size > 100) past.removeFirst()
        future.clear(); checkpoint = current
    }
    fun undo() { commit(); val prev = past.removeLastOrNull() ?: return; future.addLast(current); current = prev; checkpoint = prev }
    fun redo() { val next = future.removeLastOrNull() ?: return; past.addLast(current); current = next; checkpoint = next }
    fun resetAll() = apply(PhotoEdit())
}
