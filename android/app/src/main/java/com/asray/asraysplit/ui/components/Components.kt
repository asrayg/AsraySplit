package com.asray.asraysplit.ui.components

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBackIos
import androidx.compose.material.icons.filled.CloudUpload
import androidx.compose.material.icons.filled.ErrorOutline
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material.icons.filled.WifiOff
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.core.money.Money
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.data.sync.SyncState
import com.asray.asraysplit.ui.theme.IosType
import com.asray.asraysplit.ui.theme.Theme
import com.asray.asraysplit.ui.theme.avatarColor
import com.asray.asraysplit.ui.theme.initials
import kotlin.math.abs

@Composable
fun Avatar(name: String, size: Dp = 36.dp, tint: Color? = null) {
    Box(Modifier.size(size).clip(CircleShape).background(tint ?: avatarColor(name)), contentAlignment = Alignment.Center) {
        Text(initials(name), color = Color.White, fontSize = (size.value * 0.38f).sp, fontWeight = FontWeight.SemiBold)
    }
}

/** Positive/negative money never relies on color alone: callers also use words or signs. */
@Composable
fun BalanceText(minor: Long, currency: CurrencyCode, style: TextStyle = IosType.headline) {
    val c = Theme.colors
    Text(Money(abs(minor), currency).formatted(), style = style, color = when { minor > 0 -> c.positive; minor < 0 -> c.negative; else -> c.secondaryLabel })
}

@Composable
fun Card(modifier: Modifier = Modifier, padding: Dp = 16.dp, onClick: (() -> Unit)? = null, content: @Composable ColumnScope.() -> Unit) {
    Column(
        modifier.fillMaxWidth().clip(RoundedCornerShape(20.dp)).background(Theme.colors.surface)
            .let { if (onClick != null) it.clickable(onClick = onClick) else it }.padding(padding),
        verticalArrangement = Arrangement.spacedBy(12.dp), content = content,
    )
}

@Composable
fun PrimaryButton(text: String, modifier: Modifier = Modifier, enabled: Boolean = true, icon: ImageVector? = null, onClick: () -> Unit) {
    val c = Theme.colors
    Row(
        modifier.fillMaxWidth().heightIn(min = 50.dp).clip(RoundedCornerShape(16.dp))
            .background(c.brand.copy(alpha = if (enabled) 1f else 0.4f)).clickable(enabled = enabled, onClick = onClick).padding(horizontal = 16.dp),
        horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically,
    ) {
        icon?.let { Icon(it, null, tint = c.onBrand, modifier = Modifier.size(20.dp)); Spacer(Modifier.width(8.dp)) }
        Text(text, style = IosType.headline, color = c.onBrand)
    }
}

@Composable
fun SecondaryButton(text: String, modifier: Modifier = Modifier, enabled: Boolean = true, icon: ImageVector? = null, tint: Color? = null, onClick: () -> Unit) {
    val c = Theme.colors
    Row(
        modifier.heightIn(min = 50.dp).clip(RoundedCornerShape(16.dp)).background(c.surfaceRaised)
            .clickable(enabled = enabled, onClick = onClick).padding(horizontal = 16.dp),
        horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically,
    ) {
        icon?.let { Icon(it, null, tint = tint ?: c.label, modifier = Modifier.size(20.dp)); if (text.isNotEmpty()) Spacer(Modifier.width(8.dp)) }
        if (text.isNotEmpty()) Text(text, style = IosType.headline, color = (tint ?: c.label).copy(alpha = if (enabled) 1f else 0.4f))
    }
}

/** iOS inset-grouped list section: uppercase footnote header, rounded white card, optional footer. */
@Composable
fun GroupedSection(header: String? = null, footer: String? = null, modifier: Modifier = Modifier, trailingHeader: (@Composable () -> Unit)? = null, content: @Composable ColumnScope.() -> Unit) {
    val c = Theme.colors
    Column(modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
        if (header != null || trailingHeader != null) {
            Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp, bottom = 6.dp, top = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(header?.uppercase() ?: "", style = IosType.footnote, color = c.secondaryLabel, modifier = Modifier.weight(1f))
                trailingHeader?.invoke()
            }
        }
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(c.surface), content = content)
        if (footer != null) Text(footer, style = IosType.footnote, color = c.secondaryLabel, modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 6.dp))
        Spacer(Modifier.height(22.dp))
    }
}

@Composable
fun RowDivider(startIndent: Dp = 16.dp) = HorizontalDivider(Modifier.padding(start = startIndent), thickness = 0.5.dp, color = Theme.colors.separator)

/** One row in a grouped section (like a SwiftUI `List` row / `NavigationLink`). */
@Composable
fun ListRow(
    title: String,
    modifier: Modifier = Modifier,
    subtitle: String? = null,
    value: String? = null,
    icon: ImageVector? = null,
    iconTint: Color? = null,
    titleColor: Color? = null,
    chevron: Boolean = false,
    leading: (@Composable () -> Unit)? = null,
    trailing: (@Composable RowScope.() -> Unit)? = null,
    onClick: (() -> Unit)? = null,
) {
    val c = Theme.colors
    Row(
        modifier.fillMaxWidth().defaultMinSize(minHeight = 44.dp).let { if (onClick != null) it.clickable(onClick = onClick) else it }
            .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        leading?.invoke()
        icon?.let { Icon(it, null, tint = iconTint ?: c.brand, modifier = Modifier.size(22.dp)) }
        Column(Modifier.weight(1f)) {
            Text(title, style = IosType.body, color = titleColor ?: c.label, maxLines = 2, overflow = TextOverflow.Ellipsis)
            subtitle?.let { Text(it, style = IosType.footnote, color = c.secondaryLabel) }
        }
        value?.let { Text(it, style = IosType.body, color = c.secondaryLabel, maxLines = 1) }
        trailing?.invoke(this)
        if (chevron) Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, tint = c.tertiaryLabel, modifier = Modifier.size(20.dp))
    }
}

@Composable
fun SyncStateBadge(state: SyncState) {
    val c = Theme.colors
    when (state) {
        SyncState.SYNCED -> Unit
        SyncState.PENDING -> Icon(Icons.Default.CloudUpload, "Waiting to sync", tint = c.secondaryLabel, modifier = Modifier.size(16.dp))
        SyncState.FAILED -> Icon(Icons.Default.ErrorOutline, "Sync failed", tint = c.negative, modifier = Modifier.size(16.dp))
        SyncState.CONFLICT -> Icon(Icons.Default.Warning, "Changed on another device, needs review", tint = c.warning, modifier = Modifier.size(16.dp))
    }
}

@Composable
fun ErrorBanner(error: AppError, modifier: Modifier = Modifier, retry: (() -> Unit)? = null) {
    val c = Theme.colors
    Row(modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(c.surfaceRaised).padding(12.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Icon(if (error is AppError.Offline) Icons.Default.WifiOff else Icons.Default.Warning, null, tint = if (error is AppError.Offline) c.secondaryLabel else c.warning)
        Column(Modifier.weight(1f)) {
            Text(error.title, style = IosType.subheadline.copy(fontWeight = FontWeight.Bold), color = c.label)
            Text(error.userMessage, style = IosType.footnote, color = c.secondaryLabel)
        }
        retry?.let { Text("Retry", style = IosType.subheadline.copy(fontWeight = FontWeight.Bold), color = c.brand, modifier = Modifier.clickable(onClick = it)) }
    }
}

/** SwiftUI `ContentUnavailableView`. */
@Composable
fun EmptyState(title: String, icon: ImageVector, message: String? = null, modifier: Modifier = Modifier, actions: (@Composable ColumnScope.() -> Unit)? = null) {
    val c = Theme.colors
    Column(modifier.fillMaxWidth().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Icon(icon, null, tint = c.secondaryLabel, modifier = Modifier.size(48.dp))
        Text(title, style = IosType.title2, color = c.label)
        message?.let { Text(it, style = IosType.subheadline, color = c.secondaryLabel, textAlign = androidx.compose.ui.text.style.TextAlign.Center) }
        actions?.let { Spacer(Modifier.height(8.dp)); it() }
    }
}

data class Toast(val message: String, val style: Style = Style.SUCCESS, val undo: (suspend () -> Unit)? = null) {
    enum class Style { SUCCESS, INFO, WARNING }
}

@Composable
fun ToastHost(toast: Toast?, onUndo: () -> Unit, modifier: Modifier = Modifier) {
    val c = Theme.colors
    AnimatedVisibility(toast != null, modifier = modifier, enter = slideInVertically { it } + fadeIn(), exit = slideOutVertically { it } + fadeOut()) {
        val t = toast ?: return@AnimatedVisibility
        Surface(shape = RoundedCornerShape(50), color = c.surface, shadowElevation = 8.dp, modifier = Modifier.padding(16.dp)) {
            Row(Modifier.padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Icon(when (t.style) { Toast.Style.SUCCESS -> Icons.Default.CheckCircle; Toast.Style.WARNING -> Icons.Default.ErrorOutline; else -> Icons.Default.Info }, null,
                    tint = if (t.style == Toast.Style.WARNING) c.warning else c.brand)
                Text(t.message, style = IosType.subheadline.copy(fontWeight = FontWeight.SemiBold), color = c.label)
                if (t.undo != null) Text("Undo", style = IosType.subheadline.copy(fontWeight = FontWeight.Bold), color = c.brand, modifier = Modifier.clickable(onClick = onUndo))
            }
        }
    }
}

/** iOS navigation bar: back chevron + title (inline), optional trailing actions. */
@Composable
fun NavBar(title: String, onBack: (() -> Unit)? = null, backLabel: String = "Back", large: Boolean = false, actions: @Composable RowScope.() -> Unit = {}) {
    val c = Theme.colors
    Column(Modifier.fillMaxWidth().background(c.canvas)) {
        // Leading, centred title, trailing. The title gets whatever is left between the two sides (like UIKit),
        // so a busy trailing side never draws over it.
        androidx.compose.ui.layout.Layout(
            contents = listOf(
                {
                    if (onBack != null) Row(Modifier.clip(RoundedCornerShape(8.dp)).clickable(onClick = onBack).padding(horizontal = 4.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBackIos, "Back", tint = c.brand, modifier = Modifier.size(20.dp))
                        Text(backLabel, style = IosType.body, color = c.brand, maxLines = 1)
                    }
                },
                { if (!large) Text(title, style = IosType.headline, color = c.label, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                { Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp), content = actions) },
            ),
            modifier = Modifier.fillMaxWidth().height(44.dp).padding(horizontal = 8.dp),
        ) { (lead, mid, trail), constraints ->
            val w = constraints.maxWidth; val h = constraints.maxHeight
            val loose = constraints.copy(minWidth = 0, minHeight = 0)
            val t = trail.map { it.measure(loose) }
            val tw = t.maxOfOrNull { it.width } ?: 0
            val l = lead.map { it.measure(loose.copy(maxWidth = (w - tw).coerceAtLeast(0))) }
            val lw = l.maxOfOrNull { it.width } ?: 0
            val gap = 8.dp.roundToPx()
            val m = mid.map { it.measure(loose.copy(maxWidth = (w - lw - tw - 2 * gap).coerceAtLeast(0))) }
            layout(w, h) {
                l.forEach { it.place(0, (h - it.height) / 2) }
                t.forEach { it.place(w - it.width, (h - it.height) / 2) }
                m.forEach {
                    val lo = lw + gap; val hi = (w - tw - gap - it.width).coerceAtLeast(lo)
                    if (it.width > 0) it.place(((w - it.width) / 2).coerceIn(lo, hi), (h - it.height) / 2)
                }
            }
        }
        if (large) Text(title, style = IosType.largeTitle, color = c.label, modifier = Modifier.padding(start = 16.dp, bottom = 8.dp))
    }
}

/** Text-only toolbar action ("Cancel", "Save"). */
@Composable
fun BarButton(text: String, bold: Boolean = false, enabled: Boolean = true, onClick: () -> Unit) {
    val c = Theme.colors
    Text(text, style = if (bold) IosType.headline else IosType.body, color = if (enabled) c.brand else c.tertiaryLabel,
        modifier = Modifier.clip(RoundedCornerShape(8.dp)).clickable(enabled = enabled, onClick = onClick).padding(horizontal = 8.dp, vertical = 8.dp))
}

@Composable
fun BarIcon(icon: ImageVector, description: String, tint: Color? = null, modifier: Modifier = Modifier, onClick: () -> Unit) {
    Box(modifier.size(40.dp).clip(CircleShape).clickable(onClick = onClick), contentAlignment = Alignment.Center) {
        Icon(icon, description, tint = tint ?: Theme.colors.brand, modifier = Modifier.size(24.dp))
    }
}

@Composable
fun Screen(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    Column(modifier.fillMaxSize().background(Theme.colors.canvas), content = content)
}

val ScreenPadding = PaddingValues(bottom = 32.dp)
