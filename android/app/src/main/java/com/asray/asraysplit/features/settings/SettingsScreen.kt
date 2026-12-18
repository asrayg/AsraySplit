package com.asray.asraysplit.features.settings

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.HelpOutline
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.FileDownload
import androidx.compose.material.icons.filled.PanTool
import androidx.compose.material.icons.filled.Sync
import androidx.compose.material.icons.filled.TheaterComedy
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import com.asray.asraysplit.BuildConfig
import com.asray.asraysplit.app.AppConfig
import com.asray.asraysplit.app.LocalAppModel
import com.asray.asraysplit.app.LocalNav
import com.asray.asraysplit.app.LocalStore
import com.asray.asraysplit.app.Routes
import com.asray.asraysplit.core.model.NotificationPreferences
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.core.support.asAppError
import com.asray.asraysplit.data.Backend
import com.asray.asraysplit.features.auth.AvatarPicker
import com.asray.asraysplit.features.auth.CurrencyPicker
import com.asray.asraysplit.features.auth.IosTextField
import com.asray.asraysplit.ui.components.BarButton
import com.asray.asraysplit.ui.components.ErrorBanner
import com.asray.asraysplit.ui.components.FieldRow
import com.asray.asraysplit.ui.components.GroupedSection
import com.asray.asraysplit.ui.components.InlineField
import com.asray.asraysplit.ui.components.ListRow
import com.asray.asraysplit.ui.components.NavBar
import com.asray.asraysplit.ui.components.PickerRow
import com.asray.asraysplit.ui.components.RowDivider
import com.asray.asraysplit.ui.components.Screen
import com.asray.asraysplit.ui.components.Toast
import com.asray.asraysplit.ui.components.ToggleRow
import com.asray.asraysplit.ui.theme.Appearance
import com.asray.asraysplit.ui.theme.IosType
import com.asray.asraysplit.ui.theme.Theme
import kotlinx.coroutines.launch
import java.io.File

@Composable
fun SettingsScreen() {
    val app = LocalAppModel.current
    val store = LocalStore.current
    val nav = LocalNav.current
    val c = Theme.colors
    val context = LocalContext.current
    val profile by app.profile.collectAsState()
    val appearance by app.appearance.collectAsState()
    val state by store.state.collectAsState()
    var name by remember { mutableStateOf(profile?.displayName ?: "") }
    var emoji by remember { mutableStateOf(profile?.avatarEmoji) }
    var currency by remember { mutableStateOf(profile?.defaultCurrency ?: com.asray.asraysplit.core.money.CurrencyCode.deviceDefault()) }
    var prefs by remember { mutableStateOf<NotificationPreferences?>(null) }
    var error by remember { mutableStateOf<AppError?>(null) }
    var exporting by remember { mutableStateOf(false) }
    var confirmSignOut by remember { mutableStateOf(false) }
    var unsynced by remember { mutableIntStateOf(0) }
    var confirmDelete by remember { mutableStateOf(false) }
    var changingPassword by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val isDemo = store.backend.kind == Backend.Kind.DEMO
    LaunchedEffect(Unit) { prefs = runCatching { store.backend.account.fetchNotificationPreferences() }.getOrNull() ?: NotificationPreferences() }
    val dirty = profile != null && (name.trim() != profile?.displayName || emoji != profile?.avatarEmoji || currency != profile?.defaultCurrency)

    fun savePrefs(p: NotificationPreferences) {
        prefs = p
        scope.launch { try { store.backend.account.saveNotificationPreferences(p) } catch (t: Throwable) { error = t.asAppError } }
    }
    fun open(url: String) = runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) }

    Screen {
        NavBar("Settings", onBack = { nav.popBackStack() }) {
            if (dirty) BarButton("Save", bold = true, enabled = name.isNotBlank()) {
                scope.launch { app.completeProfile(name.trim(), emoji, currency); app.show(Toast("Profile saved")) }
            }
        }
        Column(Modifier.verticalScroll(rememberScrollState())) {
            error?.let { ErrorBanner(it, Modifier.padding(16.dp)) }
            GroupedSection("Profile") {
                FieldRow { InlineField(name, { name = it.take(60) }, "Your name", Modifier.fillMaxWidth()) }
                RowDivider()
                AvatarPicker(emoji) { emoji = it }
                RowDivider()
                CurrencyPicker(currency, "Default currency") { currency = it }
                if (isDemo) { RowDivider(); ListRow("Demo mode · data stays on this phone", icon = Icons.Default.TheaterComedy, iconTint = c.secondaryLabel, titleColor = c.secondaryLabel) }
            }
            GroupedSection("Appearance") {
                PickerRow("Theme", appearance, Appearance.entries.toList(), { when (it) { Appearance.SYSTEM -> "System"; Appearance.LIGHT -> "Light"; Appearance.DARK -> "Dark" } }) { app.setAppearance(it) }
            }
            GroupedSection(footer = "Changes save on this phone first and sync automatically.") {
                ListRow("Sync", icon = Icons.Default.Sync, chevron = true, onClick = { nav.navigate(Routes.SYNC_ISSUES) }, value = when {
                    !state.isOnline -> "Offline"
                    state.problemOperations.isNotEmpty() -> "${state.problemOperations.size} issue(s)"
                    state.operations.isNotEmpty() -> "${state.operations.size} pending"
                    else -> "Up to date"
                })
            }
            prefs?.let { p ->
                GroupedSection("Notifications", footer = "Push notifications on Android are coming soon; these preferences sync to your account. Amounts and places stay hidden on the lock screen unless you turn that on. To mute one trip, use its settings.") {
                    ToggleRow("Push notifications", p.pushEnabled) { savePrefs(p.copy(pushEnabled = it)) }
                    if (p.pushEnabled) {
                        RowDivider(); ToggleRow("Expenses added or changed", p.expenseChanges) { savePrefs(p.copy(expenseChanges = it)) }
                        RowDivider(); ToggleRow("Payments recorded", p.settlements) { savePrefs(p.copy(settlements = it)) }
                        RowDivider(); ToggleRow("People joining or leaving", p.membership) { savePrefs(p.copy(membership = it)) }
                        RowDivider(); ToggleRow("Receipt scans finished", p.receiptScans) { savePrefs(p.copy(receiptScans = it)) }
                        RowDivider(); ToggleRow("Plan changes", p.planUpdates) { savePrefs(p.copy(planUpdates = it)) }
                        RowDivider(); ToggleRow("Show amounts on lock screen", p.showDetailsOnLockScreen) { savePrefs(p.copy(showDetailsOnLockScreen = it)) }
                    }
                    RowDivider(); ToggleRow("Daily “log today’s spending” reminder", p.dailyReminder) { savePrefs(p.copy(dailyReminder = it)) }
                    RowDivider(); ToggleRow("Email me settle-up reminders", p.emailReminders) { savePrefs(p.copy(emailReminders = it)) }
                }
            }
            GroupedSection("Your data") {
                ListRow(if (exporting) "Exporting…" else "Export my data", icon = Icons.Default.FileDownload, titleColor = c.brand, onClick = {
                    if (exporting) return@ListRow
                    scope.launch {
                        exporting = true
                        try {
                            val json = store.backend.account.exportData()
                            val f = File(File(context.cacheDir, "exports").apply { mkdirs() }, "asray-split-export.json").apply { writeText(json) }
                            context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).apply {
                                type = "application/json"; putExtra(Intent.EXTRA_STREAM, FileProvider.getUriForFile(context, context.packageName + ".files", f)); addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }, null))
                        } catch (t: Throwable) { error = t.asAppError }
                        exporting = false
                    }
                })
                RowDivider(); ListRow("Privacy policy", icon = Icons.Default.PanTool, titleColor = c.brand, onClick = { open(AppConfig.privacyUrl) })
                RowDivider(); ListRow("Terms of service", icon = Icons.Default.Description, titleColor = c.brand, onClick = { open(AppConfig.termsUrl) })
                RowDivider(); ListRow("Help & support", icon = Icons.AutoMirrored.Filled.HelpOutline, titleColor = c.brand, onClick = { open(AppConfig.supportUrl) })
            }
            GroupedSection {
                if (!isDemo) { ListRow("Change password", titleColor = c.brand, onClick = { changingPassword = true }); RowDivider() }
                ListRow("Sign out", titleColor = c.brand, modifier = Modifier.testTag("signOut"), onClick = { scope.launch { unsynced = store.unsyncedCount(); confirmSignOut = true } })
                RowDivider()
                ListRow("Delete account", titleColor = c.negative, onClick = { confirmDelete = true })
            }
            Text("AsraySplit ${BuildConfig.VERSION_NAME}", style = IosType.footnote, color = c.secondaryLabel, modifier = Modifier.padding(horizontal = 32.dp, vertical = 8.dp))
        }
    }

    if (confirmSignOut) AlertDialog({ confirmSignOut = false }, title = { Text("Sign out?") },
        text = { Text(if (unsynced > 0) "$unsynced change(s) haven’t synced yet and will be lost. Connect to the internet first to keep them." else "Trip data cached on this phone will be removed.") },
        confirmButton = { TextButton({ confirmSignOut = false; app.signOut() }) { Text(if (unsynced > 0) "Sign out and discard $unsynced change(s)" else "Sign out", color = c.negative) } },
        dismissButton = { TextButton({ confirmSignOut = false }) { Text("Cancel") } })
    if (confirmDelete) {
        var text by remember { mutableStateOf("") }
        var deleting by remember { mutableStateOf(false) }
        AlertDialog({ if (!deleting) confirmDelete = false }, title = { Text("Delete account") },
            text = {
                Column {
                    Text("This permanently deletes your account. It can’t be undone.", style = IosType.headline)
                    Text("Your profile, devices, uploaded receipts and photos, and trips only you belong to are deleted. In shared trips, your name becomes “Former traveler”.", style = IosType.footnote, modifier = Modifier.padding(vertical = 8.dp))
                    IosTextField(text, { text = it.uppercase() }, "Type DELETE to confirm")
                }
            },
            confirmButton = { TextButton({
                deleting = true
                scope.launch { try { app.deleteAccount(); confirmDelete = false } catch (t: Throwable) { error = t.asAppError; confirmDelete = false }; deleting = false }
            }, enabled = text == "DELETE" && !deleting) { Text(if (deleting) "Deleting…" else if (isDemo) "Delete demo account" else "Delete account", color = c.negative) } },
            dismissButton = { TextButton({ confirmDelete = false }, enabled = !deleting) { Text("Cancel") } })
    }
    if (changingPassword) {
        var pw by remember { mutableStateOf("") }
        AlertDialog({ changingPassword = false }, title = { Text("Change password") },
            text = { Column { Text("At least 8 characters.", style = IosType.footnote); IosTextField(pw, { pw = it }, "New password", password = true) } },
            confirmButton = { TextButton({
                changingPassword = false
                scope.launch { try { store.backend.auth.updatePassword(pw); app.show(Toast("Password changed")) } catch (t: Throwable) { error = t.asAppError } }
            }, enabled = pw.length >= 8) { Text("Save") } },
            dismissButton = { TextButton({ changingPassword = false }) { Text("Cancel") } })
    }
}
