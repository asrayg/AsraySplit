package com.asray.asraysplit.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp
import androidx.compose.material3.Typography

/** iOS-matching palette (DesignSystem/Theme.swift + UIKit system colors). */
@Immutable
data class AppColors(
    val brand: Color,
    val onBrand: Color,
    val positive: Color,
    val negative: Color,
    val warning: Color,
    /** systemGroupedBackground */
    val canvas: Color,
    /** secondarySystemGroupedBackground */
    val surface: Color,
    /** tertiarySystemFill */
    val surfaceRaised: Color,
    val label: Color,
    val secondaryLabel: Color,
    val tertiaryLabel: Color,
    val separator: Color,
    val systemBlue: Color,
    val bubbleMine: Color,
    val bubbleTheirs: Color,
    val onBubbleTheirs: Color,
    val isDark: Boolean,
)

val LightAppColors = AppColors(
    brand = Color(0xFF0B7F57), onBrand = Color.White, positive = Color(0xFF0B7F57), negative = Color(0xFFB4471A), warning = Color(0xFF8A5A00),
    canvas = Color(0xFFF2F2F7), surface = Color.White, surfaceRaised = Color(0x1F767680),
    label = Color.Black, secondaryLabel = Color(0x993C3C43), tertiaryLabel = Color(0x4D3C3C43), separator = Color(0x4A3C3C43),
    systemBlue = Color(0xFF007AFF), bubbleMine = Color(0xFF0A85FF), bubbleTheirs = Color(0xFFE5E5EA), onBubbleTheirs = Color.Black, isDark = false,
)

val DarkAppColors = AppColors(
    brand = Color(0xFF6EEDB5), onBrand = Color(0xFF062018), positive = Color(0xFF6EEDB5), negative = Color(0xFFFFA36B), warning = Color(0xFFFFC857),
    canvas = Color.Black, surface = Color(0xFF1C1C1E), surfaceRaised = Color(0x3D767680),
    label = Color.White, secondaryLabel = Color(0x99EBEBF5), tertiaryLabel = Color(0x4DEBEBF5), separator = Color(0x99545458),
    systemBlue = Color(0xFF0A84FF), bubbleMine = Color(0xFF0A85FF), bubbleTheirs = Color(0xFF2C2C2E), onBubbleTheirs = Color.White, isDark = true,
)

val LocalAppColors = staticCompositionLocalOf { LightAppColors }

/** Avatar palette: systemBlue, Indigo, Orange, Pink, Teal, Purple, Brown, brand green. */
val AvatarPalette = listOf(
    Color(0xFF007AFF), Color(0xFF5856D6), Color(0xFFFF9500), Color(0xFFFF2D55),
    Color(0xFF30B0C7), Color(0xFFAF52DE), Color(0xFFA2845E), Color(0xFF0A8057),
)

/** Same djb2 hash as iOS so a person gets the same color on both platforms. */
fun avatarColor(name: String): Color {
    var hash = 5381u
    name.lowercase().codePoints().forEach { hash = hash * 33u + it.toUInt() }
    return AvatarPalette[(hash % AvatarPalette.size.toUInt()).toInt()]
}

fun initials(name: String): String =
    name.split(" ").filter { it.isNotBlank() }.take(2).mapNotNull { it.firstOrNull()?.toString() }.joinToString("").uppercase().ifEmpty { "?" }

/** iOS Dynamic Type sizes (Large). */
object IosType {
    val largeTitle = TextStyle(fontSize = 34.sp, fontWeight = FontWeight.Bold, lineHeight = 41.sp, letterSpacing = 0.37.sp)
    val title1 = TextStyle(fontSize = 28.sp, fontWeight = FontWeight.Bold, lineHeight = 34.sp)
    val title2 = TextStyle(fontSize = 22.sp, fontWeight = FontWeight.Bold, lineHeight = 28.sp)
    val title3 = TextStyle(fontSize = 20.sp, fontWeight = FontWeight.SemiBold, lineHeight = 25.sp)
    val headline = TextStyle(fontSize = 17.sp, fontWeight = FontWeight.SemiBold, lineHeight = 22.sp, letterSpacing = (-0.41).sp)
    val body = TextStyle(fontSize = 17.sp, lineHeight = 22.sp, letterSpacing = (-0.41).sp)
    val callout = TextStyle(fontSize = 16.sp, lineHeight = 21.sp)
    val subheadline = TextStyle(fontSize = 15.sp, lineHeight = 20.sp, letterSpacing = (-0.24).sp)
    val footnote = TextStyle(fontSize = 13.sp, lineHeight = 18.sp, letterSpacing = (-0.08).sp)
    val caption = TextStyle(fontSize = 12.sp, lineHeight = 16.sp)
    val caption2 = TextStyle(fontSize = 11.sp, lineHeight = 13.sp)
}

enum class Appearance { SYSTEM, LIGHT, DARK }

@Composable
fun AsraySplitTheme(appearance: Appearance = Appearance.SYSTEM, content: @Composable () -> Unit) {
    val dark = when (appearance) { Appearance.SYSTEM -> isSystemInDarkTheme(); Appearance.LIGHT -> false; Appearance.DARK -> true }
    val c = if (dark) DarkAppColors else LightAppColors
    val scheme = if (dark) darkColorScheme(
        primary = c.brand, onPrimary = c.onBrand, background = c.canvas, onBackground = c.label, surface = c.surface, onSurface = c.label,
        surfaceVariant = Color(0xFF2C2C2E), onSurfaceVariant = c.secondaryLabel, error = c.negative, outline = c.separator,
        surfaceContainer = c.surface, surfaceContainerHigh = Color(0xFF2C2C2E), surfaceContainerLow = c.surface, secondaryContainer = Color(0xFF2C2C2E),
    ) else lightColorScheme(
        primary = c.brand, onPrimary = c.onBrand, background = c.canvas, onBackground = c.label, surface = c.surface, onSurface = c.label,
        surfaceVariant = Color(0xFFE5E5EA), onSurfaceVariant = c.secondaryLabel, error = c.negative, outline = c.separator,
        surfaceContainer = c.surface, surfaceContainerHigh = Color.White, surfaceContainerLow = c.surface, secondaryContainer = Color(0xFFE5E5EA),
    )
    val typography = Typography(
        displaySmall = IosType.largeTitle, headlineMedium = IosType.title1, headlineSmall = IosType.title2, titleLarge = IosType.title3,
        titleMedium = IosType.headline, bodyLarge = IosType.body, bodyMedium = IosType.subheadline, bodySmall = IosType.footnote,
        labelLarge = IosType.headline, labelMedium = IosType.footnote, labelSmall = IosType.caption,
    )
    CompositionLocalProvider(LocalAppColors provides c) {
        MaterialTheme(colorScheme = scheme, typography = typography, content = content)
    }
}

object Theme {
    val colors: AppColors @Composable get() = LocalAppColors.current
}

fun Color.Companion.fromHex(hex: String, fallback: Color = Color(0xFF23C58A)): Color =
    hex.removePrefix("#").toLongOrNull(16)?.let { Color(0xFF000000 or it) } ?: fallback
