package com.asray.asraysplit.features.auth

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.asray.asraysplit.app.AppModel
import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.ui.components.BarButton
import com.asray.asraysplit.ui.components.GroupedSection
import com.asray.asraysplit.ui.components.ListRow
import com.asray.asraysplit.ui.components.NavBar
import com.asray.asraysplit.ui.components.Screen
import com.asray.asraysplit.ui.theme.Theme
import kotlinx.coroutines.launch

val AvatarEmojis = listOf("🧳", "😎", "🤠", "🦊", "🐼", "🐨", "🦄", "🐙", "🌵", "🌊", "🍕", "🎒", "🏄", "🚲", "⛰️", "🌸")

@Composable
fun AvatarPicker(selection: String?, onSelect: (String) -> Unit) {
    val c = Theme.colors
    FlowRow(Modifier.fillMaxWidth().padding(12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        AvatarEmojis.forEach { emoji ->
            Box(Modifier.size(44.dp).clip(CircleShape).background(if (emoji == selection) c.brand.copy(alpha = 0.25f) else c.surfaceRaised).clickable { onSelect(emoji) },
                contentAlignment = Alignment.Center) { Text(emoji, fontSize = 24.sp) }
        }
    }
}

@Composable
fun CurrencyPicker(selection: CurrencyCode, title: String = "Currency", onSelect: (CurrencyCode) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        ListRow(title, value = "${selection.rawValue} – ${selection.localizedName()}", chevron = true, onClick = { open = true })
        DropdownMenu(open, { open = false }) {
            (CurrencyCode.common + selection).distinct().sorted().forEach { code ->
                DropdownMenuItem(text = { Text("${code.rawValue} – ${code.localizedName()}") }, onClick = { onSelect(code); open = false })
            }
        }
    }
}

@Composable
fun ProfileSetupScreen(app: AppModel) {
    val profile by app.profile.collectAsState()
    var name by remember { mutableStateOf(profile?.displayName ?: "") }
    var emoji by remember { mutableStateOf(profile?.avatarEmoji ?: "🧳") }
    var currency by remember { mutableStateOf(CurrencyCode.deviceDefault()) }
    var saving by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    Screen(Modifier.statusBarsPadding()) {
        NavBar("Welcome", large = true) {
            BarButton("Continue", bold = true, enabled = name.isNotBlank() && !saving) {
                scope.launch { saving = true; app.completeProfile(name.trim(), emoji, currency); saving = false }
            }
        }
        Column(Modifier.verticalScroll(rememberScrollState())) {
            GroupedSection("What should friends call you?", footer = "Shown to people in trips you join.") {
                IosTextField(name, { name = it }, "Your name", Modifier.testTag("profileName"))
            }
            GroupedSection("Avatar") { AvatarPicker(emoji) { emoji = it } }
            GroupedSection("Home currency") { CurrencyPicker(currency) { currency = it } }
            Spacer(Modifier.height(24.dp))
        }
    }
}
