package com.asray.asraysplit.ui.components

import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Attractions
import androidx.compose.material.icons.filled.DirectionsCar
import androidx.compose.material.icons.filled.Flight
import androidx.compose.material.icons.filled.Hotel
import androidx.compose.material.icons.filled.LocalBar
import androidx.compose.material.icons.filled.LocalGroceryStore
import androidx.compose.material.icons.filled.MedicalServices
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material.icons.filled.Receipt
import androidx.compose.material.icons.filled.Restaurant
import androidx.compose.material.icons.filled.ShoppingBag
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.asray.asraysplit.core.model.ExpenseCategory
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.data.TripService
import com.asray.asraysplit.ui.theme.Theme
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap

val ExpenseCategory.icon: ImageVector
    get() = when (this) {
        ExpenseCategory.FOOD -> Icons.Default.Restaurant
        ExpenseCategory.GROCERIES -> Icons.Default.LocalGroceryStore
        ExpenseCategory.DRINKS -> Icons.Default.LocalBar
        ExpenseCategory.LODGING -> Icons.Default.Hotel
        ExpenseCategory.TRANSPORT -> Icons.Default.DirectionsCar
        ExpenseCategory.FLIGHTS -> Icons.Default.Flight
        ExpenseCategory.ACTIVITIES -> Icons.Default.Attractions
        ExpenseCategory.SHOPPING -> Icons.Default.ShoppingBag
        ExpenseCategory.FEES -> Icons.Default.Receipt
        ExpenseCategory.HEALTH -> Icons.Default.MedicalServices
        ExpenseCategory.OTHER -> Icons.Default.MoreHoriz
    }

@Composable
fun CategoryTile(category: ExpenseCategory, size: Dp = 40.dp) {
    val c = Theme.colors
    Box(Modifier.size(size).clip(RoundedCornerShape(12.dp)).background(c.surfaceRaised), contentAlignment = Alignment.Center) {
        Icon(category.icon, null, tint = c.brand, modifier = Modifier.size(size * 0.5f))
    }
}

/** Memory cache for trip icon photos keyed by (immutable) storage path. */
object TripIconCache {
    private val images = ConcurrentHashMap<String, ImageBitmap>()
    fun get(path: String) = images[path]
    fun store(path: String, bytes: ByteArray) = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap()?.also { images[path] = it }
    var loader: (suspend (String) -> ByteArray)? = null
}

@Composable
fun TripIconView(trip: Trip, size: Dp = 52.dp) = TripIconView(trip.emoji, trip.iconPath, size)

@Composable
fun TripIconView(emoji: String, iconPath: String?, size: Dp = 52.dp) {
    val c = Theme.colors
    var image by remember(iconPath) { mutableStateOf(iconPath?.let { TripIconCache.get(it) }) }
    LaunchedEffect(iconPath) {
        if (iconPath != null && image == null) runCatching { TripIconCache.loader?.invoke(iconPath)?.let { image = TripIconCache.store(iconPath, it) } }
    }
    val shape = RoundedCornerShape(size * 0.27f)
    Box(Modifier.size(size).clip(shape).background(c.surfaceRaised), contentAlignment = Alignment.Center) {
        val bitmap = image
        if (bitmap != null) Image(bitmap, null, contentScale = ContentScale.Crop, modifier = Modifier.size(size))
        else Text(emoji, fontSize = (size.value * 0.52f * 0.85f).sp)
    }
}

object Dates {
    private val shortDay = DateTimeFormatter.ofPattern("MMM d", Locale.getDefault())
    private val abbreviated = DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM)
    private val time = DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT)
    fun shortDay(date: LocalDate): String = date.format(shortDay)
    fun range(start: LocalDate?, end: LocalDate?): String? = if (start != null && end != null) "${shortDay(start)} – ${shortDay(end)}" else null
    /** "Dec 17", with the year only when it isn't this year (matches iOS expense rows). */
    fun shortDay(instant: Instant, zone: ZoneId = ZoneId.systemDefault()): String {
        val date = instant.atZone(zone).toLocalDate()
        return if (date.year == LocalDate.now(zone).year) date.format(java.time.format.DateTimeFormatter.ofPattern("MMM d")) else date.format(abbreviated)
    }
    fun abbreviated(instant: Instant, zone: ZoneId = ZoneId.systemDefault()): String = instant.atZone(zone).toLocalDate().format(abbreviated)
    fun abbreviated(date: LocalDate): String = date.format(abbreviated)
    fun dateTime(instant: Instant): String = instant.atZone(ZoneId.systemDefault()).let { "${it.toLocalDate().format(abbreviated)} at ${it.toLocalTime().format(time)}" }
    fun time(instant: Instant): String = instant.atZone(ZoneId.systemDefault()).toLocalTime().format(time)

    /** "2 hours ago" / "yesterday" style relative description. */
    fun relative(instant: Instant, now: Instant = Instant.now()): String {
        val seconds = java.time.Duration.between(instant, now).seconds
        return when {
            seconds < 60 -> "now"
            seconds < 3600 -> "${seconds / 60} min. ago"
            seconds < 86_400 -> "${seconds / 3600} hr. ago"
            seconds < 172_800 -> "yesterday"
            seconds < 604_800 -> "${seconds / 86_400} days ago"
            else -> abbreviated(instant)
        }
    }
}
