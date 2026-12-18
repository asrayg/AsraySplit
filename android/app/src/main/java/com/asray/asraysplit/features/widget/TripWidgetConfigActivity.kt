package com.asray.asraysplit.features.widget

import android.app.Activity
import android.appwidget.AppWidgetManager
import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.lifecycleScope
import com.asray.asraysplit.ui.components.GroupedSection
import com.asray.asraysplit.ui.components.ListRow
import com.asray.asraysplit.ui.components.RowDivider
import com.asray.asraysplit.ui.theme.AsraySplitTheme
import com.asray.asraysplit.ui.theme.IosType
import com.asray.asraysplit.ui.theme.Theme
import kotlinx.coroutines.launch
import java.time.Instant

/**
 * Picks which trip a widget shows. Lists trips from the widget snapshot (no network). "Current trip" follows
 * whichever trip is happening now or next. Optional on Android 12+ (the widget works without it, and the user can
 * reconfigure it by long-pressing the widget).
 */
class TripWidgetConfigActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val appWidgetId = intent?.extras?.getInt(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID) ?: AppWidgetManager.INVALID_APPWIDGET_ID
        // Backing out before choosing cancels placement on older launchers.
        setResult(Activity.RESULT_CANCELED, Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, appWidgetId))
        if (appWidgetId == AppWidgetManager.INVALID_APPWIDGET_ID) { finish(); return }
        val storage = WidgetStorage(this)
        enableEdgeToEdge()
        setContent {
            AsraySplitTheme {
                val snapshot = remember { storage.read() }
                PickTrip(snapshot, storage.pickedTrip(appWidgetId)) { tripId ->
                    storage.setPickedTrip(appWidgetId, tripId)
                    lifecycleScope.launch {
                        runCatching { WidgetUpdater.refresh(this@TripWidgetConfigActivity) }
                        setResult(Activity.RESULT_OK, Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, appWidgetId))
                        finish()
                    }
                }
            }
        }
    }
}

@Composable
private fun PickTrip(snapshot: WidgetSnapshot, picked: String?, onPick: (String?) -> Unit) {
    val c = Theme.colors
    val now = Instant.now()
    val auto = WidgetLogic.defaultTrip(snapshot.trips, now)
    Column(Modifier.fillMaxSize().background(c.canvas).safeDrawingPadding().verticalScroll(rememberScrollState())) {
        Text("Widget trip", style = IosType.largeTitle, color = c.label, modifier = Modifier.padding(start = 20.dp, top = 24.dp, bottom = 16.dp))
        if (snapshot.generatedAt == 0L) {
            Text("Open AsraySplit and sign in first; your trips will show up here.", style = IosType.body, color = c.secondaryLabel,
                modifier = Modifier.padding(horizontal = 20.dp))
            GroupedSection(modifier = Modifier.padding(top = 16.dp)) { ListRow("Done", titleColor = c.brand, onClick = { onPick(null) }) }
            return@Column
        }
        GroupedSection(footer = "The current trip switches by itself when your next trip starts.") {
            ListRow("Current trip", subtitle = auto?.name ?: "No trips yet", icon = Icons.Default.AutoAwesome,
                trailing = { if (picked == null) Icon(Icons.Default.Check, "Selected", tint = c.brand) },
                modifier = Modifier.testTag("widget-pick-auto"), onClick = { onPick(null) })
        }
        if (snapshot.trips.isNotEmpty()) GroupedSection("Always show") {
            snapshot.trips.forEachIndexed { i, trip ->
                if (i > 0) RowDivider(56.dp)
                ListRow(trip.name, subtitle = WidgetLogic.dayLabel(trip, now),
                    leading = { Text(trip.emoji, fontSize = 24.sp) },
                    trailing = { if (picked == trip.id) Icon(Icons.Default.Check, "Selected", tint = c.brand) },
                    modifier = Modifier.testTag("widget-pick-${trip.name}"), onClick = { onPick(trip.id) })
            }
        }
    }
}
