package com.asray.asraysplit.features.map

import android.content.Intent
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Cancel
import androidx.compose.material.icons.filled.Directions
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.asray.asraysplit.app.LocalAppModel
import com.asray.asraysplit.app.LocalStore
import com.asray.asraysplit.core.model.ItineraryDay
import com.asray.asraysplit.core.model.MemberLocation
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.ui.components.Avatar
import com.asray.asraysplit.ui.components.Dates
import com.asray.asraysplit.ui.components.NavBar
import com.asray.asraysplit.ui.components.Toast
import com.asray.asraysplit.ui.components.ToggleRow
import com.asray.asraysplit.ui.theme.IosType
import com.asray.asraysplit.ui.theme.Theme
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.osmdroid.tileprovider.tilesource.TileSourceFactory
import org.osmdroid.util.BoundingBox
import org.osmdroid.util.GeoPoint
import org.osmdroid.views.MapView
import org.osmdroid.views.overlay.Marker
import java.time.Instant

/** A place on the trip map: a friend's last shared position or a planned stop with coordinates. */
data class MapPlace(val id: String, val name: String, val subtitle: String, val lat: Double, val lng: Double, val isFriend: Boolean, val day: String? = null)

/**
 * Trip map (iOS `TripMapView`) drawn with OpenStreetMap tiles via osmdroid, so no Google Maps API key is needed.
 * Shows friends who share their location and itinerary stops that have coordinates.
 */
@Composable
fun MapTab(trip: Trip, onBack: () -> Unit) {
    val app = LocalAppModel.current
    val store = LocalStore.current
    val c = Theme.colors
    val context = LocalContext.current
    var friends by remember { mutableStateOf<List<MemberLocation>>(emptyList()) }
    var days by remember { mutableStateOf<List<ItineraryDay>>(emptyList()) }
    var dayFilter by remember { mutableStateOf<String?>(null) }
    var selected by remember { mutableStateOf<MapPlace?>(null) }
    val prefs = remember { context.getSharedPreferences("location", android.content.Context.MODE_PRIVATE) }
    var sharing by remember { mutableStateOf(prefs.getBoolean("share-${trip.id}", false)) }
    val scope = rememberCoroutineScope()
    val me = store.currentUserId

    LaunchedEffect(trip.id) {
        runCatching { days = store.backend.itinerary.fetchItinerary(trip.id).days }
        runCatching { friends = store.backend.locations.listMemberLocations(trip.id) }
    }
    LaunchedEffect(trip.id) { runCatching { store.backend.locations.locationChanges(trip.id).collect { friends = store.backend.locations.listMemberLocations(trip.id) } } }
    // While sharing and this screen is open, post a fresh position every minute.
    LaunchedEffect(sharing) {
        while (sharing) {
            DeviceLocation.current(context)?.let { fix ->
                runCatching { store.backend.locations.updateMyLocation(trip.id, fix.latitude, fix.longitude, fix.accuracy.toDouble(), Instant.ofEpochMilli(fix.time)) }
                runCatching { friends = store.backend.locations.listMemberLocations(trip.id) }
            }
            delay(60_000)
        }
    }
    fun setSharing(on: Boolean) {
        sharing = on
        prefs.edit().putBoolean("share-${trip.id}", on).apply()
        if (!on) scope.launch { runCatching { store.backend.locations.stopSharingLocation(trip.id) }; runCatching { friends = store.backend.locations.listMemberLocations(trip.id) } }
    }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { granted ->
        if (granted.values.any { it }) setSharing(true) else app.show(Toast("Location access is off. Turn it on in Settings to share.", Toast.Style.WARNING))
    }

    val others = friends.filter { it.userId != me }
    val stops = days.filter { dayFilter == null || it.date == dayFilter }.flatMap { d ->
        d.items.filter { it.hasCoordinate }.map { MapPlace(it.id.toString(), it.title, listOfNotNull(it.time, it.place).joinToString(" · "), it.latitude!!, it.longitude!!, false, d.date) }
    }
    val places = friends.map { MapPlace(it.userId.toString(), if (it.userId == me) "You" else it.displayName, Dates.relative(it.recordedAt), it.latitude, it.longitude, true) } + stops

    Column(Modifier.fillMaxSize()) {
        NavBar("Map", onBack = onBack, backLabel = "Trips")
        val datedDays = days.mapNotNull { it.date }.distinct()
        if (datedDays.isNotEmpty()) Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 4.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            DayChip("All days", dayFilter == null) { dayFilter = null; selected = null }
            datedDays.forEach { d -> DayChip(runCatching { Dates.abbreviated(java.time.LocalDate.parse(d)) }.getOrDefault(d), dayFilter == d) { dayFilter = d; selected = null } }
        }
        Box(Modifier.weight(1f)) {
            OsmMap(places) { selected = it }
            selected?.let { s ->
                Row(Modifier.align(Alignment.BottomCenter).padding(12.dp).fillMaxWidth().shadow(6.dp, RoundedCornerShape(14.dp)).clip(RoundedCornerShape(14.dp)).background(c.surface).padding(12.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Column(Modifier.weight(1f)) {
                        Text(s.name, style = IosType.subheadline.copy(fontWeight = FontWeight.Bold), color = c.label)
                        if (s.subtitle.isNotEmpty()) Text(s.subtitle, style = IosType.caption, color = c.secondaryLabel, maxLines = 2)
                    }
                    Row(Modifier.clip(RoundedCornerShape(50)).background(c.brand).clickable {
                        runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("google.navigation:q=${s.lat},${s.lng}"))) }
                            .onFailure { runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("geo:${s.lat},${s.lng}?q=${s.lat},${s.lng}"))) } }
                    }.padding(horizontal = 12.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Default.Directions, null, tint = c.onBrand, modifier = Modifier.size(18.dp)); Text(" Go", color = c.onBrand, style = IosType.subheadline)
                    }
                    Icon(Icons.Default.Cancel, "Close", tint = c.secondaryLabel, modifier = Modifier.clickable { selected = null })
                }
            }
        }
        Column(Modifier.background(c.surface)) {
            ToggleRow("Share my location", sharing) { on ->
                if (on && !DeviceLocation.hasPermission(context)) permission.launch(DeviceLocation.permissions) else setSharing(on)
            }
            if (others.isEmpty()) Text("Nobody else is sharing yet. Ask friends on this trip to turn on “Share my location”.", style = IosType.footnote, color = c.secondaryLabel,
                modifier = Modifier.padding(start = 16.dp, end = 16.dp, bottom = 12.dp))
            else Row(Modifier.horizontalScroll(rememberScrollState()).padding(start = 12.dp, end = 12.dp, bottom = 12.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                others.forEach { f ->
                    Row(Modifier.clip(RoundedCornerShape(12.dp)).background(c.surfaceRaised).clickable { selected = places.firstOrNull { it.id == f.userId.toString() } }.padding(8.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Avatar(f.displayName, 28.dp)
                        Column {
                            Text(f.displayName, style = IosType.caption.copy(fontWeight = FontWeight.Bold), color = c.label)
                            Text(Dates.relative(f.recordedAt), style = IosType.caption2, color = c.secondaryLabel)
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun DayChip(title: String, selected: Boolean, onClick: () -> Unit) {
    val c = Theme.colors
    Text(title, style = IosType.subheadline, color = if (selected) c.onBrand else c.label,
        modifier = Modifier.clip(RoundedCornerShape(50)).background(if (selected) c.brand else c.surfaceRaised).clickable(onClick = onClick).padding(horizontal = 12.dp, vertical = 6.dp))
}

@Composable
private fun OsmMap(places: List<MapPlace>, onSelect: (MapPlace) -> Unit) {
    val context = LocalContext.current
    val map = remember {
        MapView(context).apply {
            setTileSource(TileSourceFactory.MAPNIK)
            setMultiTouchControls(true)
            controller.setZoom(3.0)
        }
    }
    DisposableEffect(Unit) { map.onResume(); onDispose { map.onPause(); map.onDetach() } }
    var fitted by remember { mutableStateOf("") }
    AndroidView({ map }, Modifier.fillMaxSize()) { view ->
        view.overlays.removeAll { it is Marker }
        places.forEach { p ->
            view.overlays += Marker(view).apply {
                position = GeoPoint(p.lat, p.lng)
                title = p.name
                setAnchor(Marker.ANCHOR_CENTER, Marker.ANCHOR_BOTTOM)
                setOnMarkerClickListener { _, _ -> onSelect(p); true }
            }
        }
        val key = places.joinToString { it.id }
        if (key != fitted && places.isNotEmpty()) {
            fitted = key
            view.post {
                if (places.size == 1) { view.controller.setZoom(15.0); view.controller.setCenter(GeoPoint(places[0].lat, places[0].lng)) }
                else runCatching { view.zoomToBoundingBox(BoundingBox.fromGeoPoints(places.map { GeoPoint(it.lat, it.lng) }).increaseByScale(1.3f), false) }
            }
        }
        view.invalidate()
    }
}
