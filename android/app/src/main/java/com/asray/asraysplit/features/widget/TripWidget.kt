package com.asray.asraysplit.features.widget

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Shader
import android.net.Uri
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.glance.GlanceId
import androidx.glance.GlanceModifier
import androidx.glance.GlanceTheme
import androidx.glance.Image
import androidx.glance.ImageProvider
import androidx.glance.LocalContext
import androidx.glance.LocalGlanceId
import androidx.glance.LocalSize
import androidx.glance.action.clickable
import androidx.glance.appwidget.GlanceAppWidget
import androidx.glance.appwidget.GlanceAppWidgetManager
import androidx.glance.appwidget.GlanceAppWidgetReceiver
import androidx.glance.appwidget.SizeMode
import androidx.glance.appwidget.action.actionStartActivity
import androidx.glance.appwidget.appWidgetBackground
import androidx.glance.appwidget.cornerRadius
import androidx.glance.appwidget.provideContent
import androidx.glance.appwidget.updateAll
import androidx.glance.background
import androidx.glance.layout.Alignment
import androidx.glance.layout.Box
import androidx.glance.layout.Column
import androidx.glance.layout.Row
import androidx.glance.layout.Spacer
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.fillMaxWidth
import androidx.glance.layout.height
import androidx.glance.layout.padding
import androidx.glance.layout.size
import androidx.glance.layout.width
import androidx.glance.text.FontWeight
import androidx.glance.text.Text
import androidx.glance.text.TextAlign
import androidx.glance.text.TextStyle
import androidx.glance.unit.ColorProvider
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.asray.asraysplit.MainActivity
import com.asray.asraysplit.R
import kotlinx.coroutines.flow.MutableStateFlow
import java.io.File
import java.time.Duration
import java.time.Instant
import java.util.concurrent.TimeUnit

/**
 * Home-screen trip widget: the trip photo (or its emoji on the trip colour) under a scrim, with the trip name and
 * "Day 3 of 7"; the wide size adds the next plan item and your balance. Reads only [WidgetStorage]; never the network.
 */
class TripWidget : GlanceAppWidget() {
    companion object {
        val SMALL = DpSize(110.dp, 110.dp)
        val WIDE = DpSize(250.dp, 110.dp)
    }

    override val sizeMode = SizeMode.Responsive(setOf(SMALL, WIDE))

    override suspend fun provideGlance(context: Context, id: GlanceId) {
        val appWidgetId = runCatching { GlanceAppWidgetManager(context).getAppWidgetId(id) }.getOrDefault(AppWidgetManager.INVALID_APPWIDGET_ID)
        provideContent {
            // Bumped by every snapshot write and scheduled refresh, so a running session redraws with fresh data.
            val tick by WidgetUpdater.ticks.collectAsState()
            val model = remember(tick) { WidgetModel.load(context, appWidgetId, Instant.now()) }
            GlanceTheme { TripWidgetView(model) }
        }
    }
}

/** What one placed widget draws, loaded from the snapshot. */
data class WidgetModel(val content: WidgetContent?, val art: Bitmap?, val hasSnapshot: Boolean) {
    companion object {
        fun load(context: Context, appWidgetId: Int, now: Instant): WidgetModel {
            val storage = WidgetStorage(context)
            val snapshot = storage.read()
            val trip = WidgetLogic.resolve(snapshot, storage.pickedTrip(appWidgetId), now)
            val content = trip?.let { WidgetLogic.content(it, now) }
            val art = content?.let { c -> storage.photo(c.photoFile)?.let(::decode) ?: emojiArt(c.emoji, c.colorHex) }
            return WidgetModel(content, art, snapshot.generatedAt > 0)
        }

        private fun decode(file: File): Bitmap? = runCatching { BitmapFactory.decodeFile(file.path) }.getOrNull()

        /** The trip's emoji on a diagonal gradient of its colour, for trips without a photo. */
        fun emojiArt(emoji: String, colorHex: String, width: Int = 640, height: Int = 400): Bitmap {
            val base = runCatching { android.graphics.Color.parseColor("#" + colorHex.removePrefix("#").take(6)) }.getOrDefault(0xFF23C58A.toInt())
            fun shade(color: Int, f: Float) = android.graphics.Color.rgb(
                (android.graphics.Color.red(color) * f).toInt().coerceIn(0, 255),
                (android.graphics.Color.green(color) * f).toInt().coerceIn(0, 255),
                (android.graphics.Color.blue(color) * f).toInt().coerceIn(0, 255))
            val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bitmap)
            canvas.drawPaint(Paint().apply { shader = LinearGradient(0f, 0f, width.toFloat(), height.toFloat(), shade(base, 1.0f), shade(base, 0.45f), Shader.TileMode.CLAMP) })
            val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { textSize = height * 0.42f; textAlign = Paint.Align.CENTER }
            canvas.drawText(emoji, width / 2f, height * 0.5f - (paint.descent() + paint.ascent()) / 2f - height * 0.06f, paint)
            return bitmap
        }
    }
}

private val White = ColorProvider(Color.White)
private val SoftWhite = ColorProvider(Color(0xE6FFFFFF))
private val Mint = ColorProvider(Color(0xFF6EEDB5))

@Composable
fun TripWidgetView(model: WidgetModel) {
    val context = LocalContext.current
    val content = model.content
    val open = Intent(context, MainActivity::class.java).setAction(Intent.ACTION_VIEW)
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        .apply { content?.let { data = Uri.parse("asraysplit://trip/${it.tripId}") } }
    val base = GlanceModifier.fillMaxSize().appWidgetBackground().cornerRadius(22.dp).clickable(actionStartActivity(open))
    if (content == null) {
        EmptyView(base, if (model.hasSnapshot) "No trips yet" else "Your trip, here", if (model.hasSnapshot) "Plan one in AsraySplit" else "Open AsraySplit to sign in")
        return
    }
    val wide = LocalSize.current.width >= TripWidget.WIDE.width
    Box(base.background(Color(0xFF1C1C1E))) {
        model.art?.let { Image(ImageProvider(it), contentDescription = null, contentScale = androidx.glance.layout.ContentScale.Crop, modifier = GlanceModifier.fillMaxSize()) }
        Image(ImageProvider(R.drawable.widget_scrim), contentDescription = null, contentScale = androidx.glance.layout.ContentScale.FillBounds, modifier = GlanceModifier.fillMaxSize())
        if (wide) WideLayout(content) else SmallLayout(content)
    }
}

@Composable
private fun SmallLayout(c: WidgetContent) {
    Column(GlanceModifier.fillMaxSize().padding(14.dp), verticalAlignment = Alignment.Bottom) {
        Text(c.name, maxLines = 2, style = TextStyle(color = White, fontSize = 16.sp, fontWeight = FontWeight.Bold))
        c.dayLabel?.let { Text(it, maxLines = 1, style = TextStyle(color = SoftWhite, fontSize = 13.sp, fontWeight = FontWeight.Medium)) }
    }
}

@Composable
private fun WideLayout(c: WidgetContent) {
    Column(GlanceModifier.fillMaxSize().padding(14.dp)) {
        Row(GlanceModifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            c.dayLabel?.let { Chip(it, null) }
            Spacer(GlanceModifier.defaultWeight())
            if (c.balance.kind != WidgetBalance.Kind.NONE) Chip(c.balance.text, when (c.balance.kind) {
                WidgetBalance.Kind.OWE -> Color(0xFFFFB86B)
                WidgetBalance.Kind.OWED -> Color(0xFF6EEDB5)
                else -> Color(0xFFFFFFFF)
            })
        }
        Spacer(GlanceModifier.defaultWeight())
        Text(c.name, maxLines = 1, style = TextStyle(color = White, fontSize = 19.sp, fontWeight = FontWeight.Bold))
        Spacer(GlanceModifier.height(2.dp))
        if (c.nextTitle != null) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                c.nextWhen?.takeIf { it.isNotEmpty() }?.let { Text("$it  ", maxLines = 1, style = TextStyle(color = Mint, fontSize = 13.sp, fontWeight = FontWeight.Bold)) }
                Text(c.nextTitle, maxLines = 1, style = TextStyle(color = SoftWhite, fontSize = 13.sp))
            }
        } else {
            Text("Nothing else planned", maxLines = 1, style = TextStyle(color = SoftWhite, fontSize = 13.sp))
        }
    }
}

@Composable
private fun Chip(text: String, dot: Color?) {
    Row(GlanceModifier.background(Color(0x66000000)).cornerRadius(12.dp).padding(horizontal = 9.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        dot?.let {
            Box(GlanceModifier.size(7.dp).cornerRadius(4.dp).background(it)) {}
            Spacer(GlanceModifier.width(5.dp))
        }
        Text(text, maxLines = 1, style = TextStyle(color = White, fontSize = 12.sp, fontWeight = FontWeight.Medium))
    }
}

@Composable
private fun EmptyView(modifier: GlanceModifier, title: String, subtitle: String) {
    Column(modifier.background(GlanceTheme.colors.widgetBackground).padding(16.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalAlignment = Alignment.CenterHorizontally) {
        Image(ImageProvider(R.mipmap.ic_launcher), contentDescription = null, modifier = GlanceModifier.size(40.dp))
        Spacer(GlanceModifier.height(8.dp))
        Text(title, maxLines = 1, style = TextStyle(color = GlanceTheme.colors.onSurface, fontSize = 15.sp, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center))
        Text(subtitle, maxLines = 2, style = TextStyle(color = GlanceTheme.colors.onSurfaceVariant, fontSize = 12.sp, textAlign = TextAlign.Center))
    }
}

/** 2×2 entry in the widget picker. */
open class TripWidgetReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget: GlanceAppWidget = TripWidget()

    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray) {
        super.onUpdate(context, appWidgetManager, appWidgetIds)
        WidgetUpdater.ticks.value = System.nanoTime()
        WidgetUpdater.schedule(context)
    }

    override fun onDeleted(context: Context, appWidgetIds: IntArray) {
        super.onDeleted(context, appWidgetIds)
        val storage = WidgetStorage(context)
        appWidgetIds.forEach(storage::forget)
    }
}

/** 4×2 entry in the widget picker: the same widget, placed wide. */
class TripWidgetWideReceiver : TripWidgetReceiver()

/** Redraws every placed widget and plans the next automatic redraw. */
object WidgetUpdater {
    val ticks = MutableStateFlow(0L)
    private const val WORK = "trip-widget-refresh"

    suspend fun refresh(context: Context) {
        ticks.value = System.nanoTime()
        TripWidget().updateAll(context.applicationContext)
        schedule(context)
    }

    /**
     * One WorkManager job at the next moment the text changes on its own (next plan item, trip-local midnight),
     * so "Day N" and the next item roll over with the app closed. `updatePeriodMillis` is the 30-minute backstop.
     */
    fun schedule(context: Context) {
        val app = context.applicationContext
        val placed = AppWidgetManager.getInstance(app).let { m ->
            listOf(TripWidgetReceiver::class.java, TripWidgetWideReceiver::class.java).sumOf { m.getAppWidgetIds(android.content.ComponentName(app, it)).size }
        }
        val work = WorkManager.getInstance(app)
        val now = Instant.now()
        val next = if (placed > 0) WidgetLogic.nextBoundary(WidgetStorage(app).read(), now) else null
        // Only cancel when no widget is placed: toggling WorkManager's receivers re-broadcasts widget updates.
        if (placed == 0) { work.cancelUniqueWork(WORK); return }
        if (next == null) return
        val delay = Duration.between(now, next).coerceAtLeast(Duration.ofMinutes(1))
        work.enqueueUniqueWork(WORK, ExistingWorkPolicy.REPLACE,
            OneTimeWorkRequestBuilder<WidgetRefreshWorker>().setInitialDelay(delay.toMillis(), TimeUnit.MILLISECONDS).build())
    }
}

class WidgetRefreshWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        WidgetUpdater.refresh(applicationContext)
        return Result.success()
    }
}
