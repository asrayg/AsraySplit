package com.asray.asraysplit.features.trips

import androidx.compose.foundation.Image
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Block
import androidx.compose.material.icons.filled.Check
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.asray.asraysplit.R
import com.asray.asraysplit.app.LocalAppModel
import com.asray.asraysplit.app.LocalNav
import com.asray.asraysplit.app.LocalStore
import com.asray.asraysplit.ui.components.GroupedSection
import com.asray.asraysplit.ui.components.ListRow
import com.asray.asraysplit.ui.components.NavBar
import com.asray.asraysplit.ui.components.RowDivider
import com.asray.asraysplit.ui.components.Screen
import com.asray.asraysplit.ui.theme.Theme
import kotlinx.coroutines.launch
import java.util.UUID

/** The icons a trip leader can pick (iOS `AppIconChoice`; raw values are shared with iOS through `trips.app_icon`). */
enum class AppIconChoice(val rawValue: String, val title: String, val drawable: Int) {
    STANDARD("Default", "Crew", R.drawable.icon_preview_default),
    MIDNIGHT("Midnight", "Midnight", R.drawable.icon_preview_midnight),
    BRUNCH("Brunch", "Brunch", R.drawable.icon_preview_brunch),
    SUNSET("Sunset", "Sunset", R.drawable.icon_preview_sunset),
    LINE("Line", "Line", R.drawable.icon_preview_line),
    CLASSIC("Classic", "Classic", R.drawable.icon_preview_classic);

    companion object { fun of(raw: String?) = entries.firstOrNull { it.rawValue == raw } }
}

@Composable
fun AppIconPreview(choice: AppIconChoice, size: Dp = 44.dp) {
    Image(painterResource(choice.drawable), choice.title, Modifier.size(size).clip(RoundedCornerShape(size / 4.4f))
        .border(0.5.dp, Theme.colors.separator, RoundedCornerShape(size / 4.4f)), contentScale = ContentScale.Crop)
}

/**
 * Trip leaders pick the icon everyone's home screen switches to. iPhones follow it; Android keeps the cat launcher
 * icon and shows the trip's pick in the app (the server field is the same).
 */
@Composable
fun TripAppIconScreen(tripId: UUID) {
    val app = LocalAppModel.current
    val store = LocalStore.current
    val nav = LocalNav.current
    val c = Theme.colors
    val state by store.state.collectAsState()
    val trip = state.trip(tripId) ?: return
    val current = AppIconChoice.of(trip.appIcon)
    val scope = rememberCoroutineScope()
    var saving by remember { mutableStateOf(false) }
    fun pick(choice: AppIconChoice?) {
        if (choice == current || saving) return
        saving = true
        scope.launch {
            runCatching { store.setTripAppIcon(trip.id, choice?.rawValue) }.onSuccess { nav.popBackStack() }.onFailure { app.report(it) }
            saving = false
        }
    }
    Screen {
        NavBar("Trip app icon", onBack = { nav.popBackStack() })
        Column(Modifier.verticalScroll(rememberScrollState())) {
            GroupedSection(footer = "Everyone on the trip switches to this icon on iPhone the next time they open the app. On Android it shows here and in trip settings.") {
                ListRow("Don’t change people’s icons", leading = { Icon(Icons.Default.Block, null, tint = c.secondaryLabel, modifier = Modifier.size(44.dp)) },
                    trailing = { if (current == null) Icon(Icons.Default.Check, null, tint = c.brand) }, onClick = { pick(null) }, modifier = Modifier.testTag("tripIcon-none"))
                AppIconChoice.entries.forEach { choice ->
                    RowDivider(72.dp)
                    ListRow(choice.title, leading = { AppIconPreview(choice) }, trailing = { if (choice == current) Icon(Icons.Default.Check, null, tint = c.brand) },
                        onClick = { pick(choice) }, modifier = Modifier.testTag("tripIcon-${choice.rawValue}"))
                }
            }
        }
    }
}
