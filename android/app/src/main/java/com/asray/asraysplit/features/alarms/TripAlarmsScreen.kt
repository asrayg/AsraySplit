package com.asray.asraysplit.features.alarms

import android.Manifest
import android.content.Intent
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Alarm
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Bedtime
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Groups
import androidx.compose.material.icons.filled.NotificationsOff
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.PlayCircle
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TimePicker
import androidx.compose.material3.rememberTimePickerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.LifecycleEventObserver
import com.asray.asraysplit.app.LocalAppModel
import com.asray.asraysplit.app.LocalEnv
import com.asray.asraysplit.app.LocalNav
import com.asray.asraysplit.app.LocalStore
import com.asray.asraysplit.core.model.AlarmDraft
import com.asray.asraysplit.core.model.AlarmPlanner
import com.asray.asraysplit.core.model.AlarmRules
import com.asray.asraysplit.core.model.AlarmSound
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.core.model.TripAlarm
import com.asray.asraysplit.core.model.UserID
import com.asray.asraysplit.ui.components.Avatar
import com.asray.asraysplit.ui.components.BarButton
import com.asray.asraysplit.ui.components.BarIcon
import com.asray.asraysplit.ui.components.DateRow
import com.asray.asraysplit.ui.components.EmptyState
import com.asray.asraysplit.ui.components.FieldRow
import com.asray.asraysplit.ui.components.GroupedSection
import com.asray.asraysplit.ui.components.InlineField
import com.asray.asraysplit.ui.components.ListRow
import com.asray.asraysplit.ui.components.NavBar
import com.asray.asraysplit.ui.components.PickerRow
import com.asray.asraysplit.ui.components.PrimaryButton
import com.asray.asraysplit.ui.components.RowDivider
import com.asray.asraysplit.ui.components.Screen
import com.asray.asraysplit.ui.components.SecondaryButton
import com.asray.asraysplit.ui.components.Toast
import com.asray.asraysplit.ui.components.ToggleRow
import com.asray.asraysplit.ui.theme.IosType
import com.asray.asraysplit.ui.theme.Theme
import kotlinx.coroutines.launch
import java.time.LocalDate
import java.time.ZoneId
import java.util.TimeZone
import java.util.UUID

/** A trip's alarms: mine and the group's (iOS `TripAlarmsView`). Leaders set group alarms and see who's up. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun TripAlarmsScreen(tripId: UUID) {
    val app = LocalAppModel.current
    val env = LocalEnv.current
    val store = LocalStore.current
    val nav = LocalNav.current
    val c = Theme.colors
    val center = env.alarms
    val storeState by store.state.collectAsState()
    val state by center.state.collectAsState()
    val trip = storeState.trip(tripId)
    val me = env.userId
    val scope = rememberCoroutineScope()
    var editing by remember { mutableStateOf<Pair<AlarmDraft, Int>?>(null) }
    var pendingDelete by remember { mutableStateOf<TripAlarm?>(null) }
    var addMenu by remember { mutableStateOf(false) }
    LaunchedEffect(tripId) { center.refresh(tripId) }
    LaunchedEffect(tripId) { runCatching { center.watch(tripId) } }

    if (trip == null) { Screen { NavBar("Alarms", onBack = { nav.popBackStack() }); EmptyState("Trip unavailable", Icons.Default.Alarm) }; return }
    editing?.let { (draft, revision) -> AlarmEditor(trip, draft, revision) { editing = null }; return }

    val all = state.alarms[tripId].orEmpty()
    val order = compareBy<TripAlarm>({ it.alarmDate ?: "9999" }, { it.alarmTime })
    val forMe = all.filter { AlarmRules.targets(it, me) }.sortedWith(order)
    val forOthers = all.filter { it.kind == TripAlarm.Kind.GROUP && !AlarmRules.targets(it, me) }.sortedWith(order)
    val leader = AlarmRules.canCreateGroupAlarms(trip)
    fun startNew(kind: TripAlarm.Kind) { editing = AlarmDraft(tripId = trip.id, kind = kind, timezone = trip.timezone, alarmDate = defaultDate(trip), targetAll = true) to 0 }

    Screen {
        NavBar("Alarms", onBack = { nav.popBackStack() }) {
            if (!trip.isArchived) Box {
                BarIcon(Icons.Default.Add, "Add alarm") { if (leader) addMenu = true else startNew(TripAlarm.Kind.PERSONAL) }
                DropdownMenu(addMenu, { addMenu = false }) {
                    DropdownMenuItem({ Text("Alarm for me") }, { addMenu = false; startNew(TripAlarm.Kind.PERSONAL) }, leadingIcon = { Icon(Icons.Default.Person, null) })
                    DropdownMenuItem({ Text("Alarm for the group") }, { addMenu = false; startNew(TripAlarm.Kind.GROUP) }, leadingIcon = { Icon(Icons.Default.Groups, null) })
                }
            }
        }
        Column(Modifier.verticalScroll(rememberScrollState())) {
            ReadinessNotice(center.scheduler)
            state.problems[tripId]?.let { p ->
                Row(Modifier.padding(horizontal = 20.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Default.Warning, null, tint = c.warning, modifier = Modifier.size(16.dp)); Text("  $p", style = IosType.footnote, color = c.warning)
                }
            }
            if (forMe.isEmpty() && forOthers.isEmpty()) {
                EmptyState("No alarms", Icons.Default.Alarm, if (leader) "Set a wake-up for yourself, or for the group." else "Set a wake-up for yourself. Trip leaders can also set alarms for you.") {
                    if (!trip.isArchived) {
                        PrimaryButton("Add an alarm", Modifier.padding(top = 8.dp).testTag("addPersonalAlarm")) { startNew(TripAlarm.Kind.PERSONAL) }
                        if (leader) SecondaryButton("Alarm for the group", Modifier.fillMaxWidth().testTag("addGroupAlarm")) { startNew(TripAlarm.Kind.GROUP) }
                    }
                }
            }
            listOf("For you" to forMe, "For others" to forOthers).forEach { (header, list) ->
                if (list.isNotEmpty()) GroupedSection(header) {
                    list.forEachIndexed { i, alarm ->
                        if (i > 0) RowDivider()
                        val mine = header == "For you"
                        val canEdit = AlarmRules.canEdit(alarm, trip, me)
                        val muted = alarm.ack(me)?.muted == true
                        val ringing = if (mine) center.unacknowledgedRing(alarm, me) else null
                        var menu by remember(alarm.id) { mutableStateOf(false) }
                        Box {
                            Column(Modifier.fillMaxWidth().combinedClickable(onClick = { if (canEdit) editing = AlarmDraft(alarm) to alarm.revision }, onLongClick = { menu = true })
                                .padding(horizontal = 16.dp, vertical = 10.dp)) {
                                AlarmRow(alarm, trip, me, muted, showAcks = !mine || (alarm.kind == TripAlarm.Kind.GROUP && canEdit))
                                if (ringing != null) Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                                    Text("I’m up", style = IosType.subheadline.copy(fontWeight = FontWeight.SemiBold), color = c.onBrand,
                                        modifier = Modifier.clip(RoundedCornerShape(50)).background(c.brand).clickable { scope.launch { center.acknowledge(alarm.id, alarm.tripId, ringing) } }
                                            .padding(horizontal = 14.dp, vertical = 6.dp).testTag("imUp"))
                                }
                            }
                            DropdownMenu(menu, { menu = false }) {
                                if (mine && alarm.kind == TripAlarm.Kind.GROUP && !trip.isArchived) DropdownMenuItem({ Text(if (muted) "Unmute on my phone" else "Mute on my phone") }, {
                                    menu = false; scope.launch { runCatching { center.setMuted(alarm, !muted) }.onFailure { app.report(it) } }
                                })
                                if (canEdit) DropdownMenuItem({ Text("Delete", color = c.negative) }, { menu = false; pendingDelete = alarm })
                            }
                        }
                    }
                }
            }
        }
    }
    pendingDelete?.let { alarm ->
        AlertDialog({ pendingDelete = null }, title = { Text("Delete this alarm?") },
            text = { Text(if (alarm.kind == TripAlarm.Kind.GROUP) "It stops ringing for everyone it was set for." else "It stops ringing on your phone.") },
            confirmButton = { TextButton({ pendingDelete = null; scope.launch { runCatching { center.delete(alarm) }.onFailure { app.report(it) } } }) { Text("Delete", color = c.negative) } },
            dismissButton = { TextButton({ pendingDelete = null }) { Text("Cancel") } })
    }
}

/** Asks for what alarms need on this phone: notifications, exact "Alarms & reminders", and full-screen rings. */
@Composable
private fun ReadinessNotice(scheduler: AlarmScheduling) {
    val context = LocalContext.current
    val c = Theme.colors
    var tick by remember { mutableIntStateOf(0) }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle) {
        val observer = LifecycleEventObserver { _, e -> if (e == Lifecycle.Event.ON_RESUME) tick++ }
        lifecycle.addObserver(observer); onDispose { lifecycle.removeObserver(observer) }
    }
    val notify = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { tick++ }
    tick
    val r = scheduler.readiness()
    if (r.ready) return
    val (message, button, action) = when {
        !r.notifications -> Triple("Allow notifications so alarms can ring.", "Allow notifications", {
            if (Build.VERSION.SDK_INT >= 33) notify.launch(Manifest.permission.POST_NOTIFICATIONS) })
        !r.exact -> Triple("Allow “Alarms & reminders” so alarms ring right on time.", "Open settings", {
            if (Build.VERSION.SDK_INT >= 31) context.startActivity(Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM, Uri.parse("package:${context.packageName}"))) })
        else -> Triple("Allow full-screen alarms so they show over the lock screen.", "Open settings", {
            if (Build.VERSION.SDK_INT >= 34) context.startActivity(Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT, Uri.parse("package:${context.packageName}"))) })
    }
    GroupedSection {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Default.Alarm, null, tint = c.warning, modifier = Modifier.size(18.dp)); Text("  $message", style = IosType.subheadline, color = c.label)
            }
            Text(button, style = IosType.body.copy(fontWeight = FontWeight.SemiBold), color = c.brand, modifier = Modifier.clickable { action() }.testTag("allowAlarms"))
        }
    }
}

/** One alarm: big time, name, when, who it's for, and (for leaders) who's up. */
@Composable
fun AlarmRow(alarm: TripAlarm, trip: Trip, me: UserID?, muted: Boolean, showAcks: Boolean) {
    val c = Theme.colors
    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(AlarmPlanner.timeText(alarm), fontSize = 30.sp, fontWeight = FontWeight.SemiBold, color = if (alarm.enabled && !muted) c.label else c.secondaryLabel, modifier = Modifier.weight(1f))
            if (muted) Icon(Icons.Default.NotificationsOff, "Muted", tint = c.secondaryLabel, modifier = Modifier.size(18.dp))
            if (!alarm.enabled) Text(" Off", style = IosType.caption, color = c.secondaryLabel)
        }
        Text(alarm.label, style = IosType.headline, color = c.label)
        Text(subtitle(alarm, trip, me), style = IosType.subheadline, color = c.secondaryLabel)
        alarm.note?.let { Text(it, style = IosType.footnote, color = c.secondaryLabel) }
        if (showAcks && alarm.kind == TripAlarm.Kind.GROUP) {
            Row(Modifier.horizontalScroll(rememberScrollState()).padding(top = 2.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                AlarmRules.targetMembers(alarm, trip).forEach { m ->
                    val ack = alarm.ack(m.userId)
                    val name = trip.participantForUser(m.userId)?.displayName ?: "Someone"
                    val (icon, tint) = when {
                        ack?.muted == true -> Icons.Default.NotificationsOff to c.secondaryLabel
                        ack?.acknowledgedAt != null -> Icons.Default.CheckCircle to c.positive
                        else -> Icons.Default.Bedtime to c.secondaryLabel
                    }
                    Row(Modifier.clip(RoundedCornerShape(50)).background(c.surfaceRaised).padding(horizontal = 8.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                        Icon(icon, null, tint = tint, modifier = Modifier.size(14.dp)); Text(" $name", style = IosType.caption, color = c.label)
                    }
                }
            }
        }
    }
}

private fun subtitle(alarm: TripAlarm, trip: Trip, me: UserID?): String {
    val parts = mutableListOf(AlarmPlanner.scheduleText(alarm))
    if (alarm.timezone != TimeZone.getDefault().id) parts += TimeZone.getTimeZone(alarm.timezone).getDisplayName(false, TimeZone.SHORT)
    when (alarm.kind) {
        TripAlarm.Kind.PERSONAL -> parts += "Just you"
        TripAlarm.Kind.GROUP -> {
            parts += if (alarm.targetAll) "Everyone" else "For " + AlarmRules.targetMembers(alarm, trip).joinToString(", ") { trip.participantForUser(it.userId)?.displayName ?: "Someone" }
            if (alarm.createdBy != me) trip.participantForUser(alarm.createdBy)?.displayName?.let { parts += "Set by $it" }
        }
    }
    return parts.joinToString(" · ")
}

/** Tomorrow in the trip's time zone (or the trip's first day if it hasn't started). */
fun defaultDate(trip: Trip, today: LocalDate = LocalDate.now(AlarmPlanner.zone(trip.timezone))): String {
    var day = today.plusDays(1)
    trip.startDate?.let { if (it.isAfter(day)) day = it }
    return day.toString()
}

/** Create or edit an alarm (iOS `AlarmEditorView`). Times are in the trip's time zone. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun AlarmEditor(trip: Trip, initial: AlarmDraft, revision: Int, close: () -> Unit) {
    val app = LocalAppModel.current
    val env = LocalEnv.current
    val c = Theme.colors
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var draft by remember { mutableStateOf(initial) }
    var repeats by remember { mutableStateOf(initial.repeatDays.isNotEmpty()) }
    var day by remember { mutableStateOf(runCatching { LocalDate.parse(initial.alarmDate ?: defaultDate(trip)) }.getOrDefault(LocalDate.now())) }
    var error by remember { mutableStateOf<String?>(null) }
    var saving by remember { mutableStateOf(false) }
    var picking by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    var player by remember { mutableStateOf<MediaPlayer?>(null) }
    DisposableEffect(Unit) { onDispose { player?.release() } }
    val isNew = revision == 0
    val (hour, minute) = AlarmPlanner.time(draft.alarmTime) ?: (7 to 0)
    val zone = AlarmPlanner.zone(draft.timezone)

    fun finalDraft() = if (repeats) draft.copy(alarmDate = null) else draft.copy(repeatDays = emptyList(), alarmDate = day.toString())
    fun save() {
        val d = finalDraft()
        d.problem?.let { error = it; return }
        saving = true
        scope.launch {
            try {
                val saved = env.alarms.save(d, revision)
                if (saved == null) app.show(Toast("Saved on this phone. It’ll sync when you’re online.", Toast.Style.INFO))
                close()
            } catch (t: Throwable) { error = (t as? com.asray.asraysplit.core.support.AppError)?.userMessage ?: t.message }
            saving = false
        }
    }

    Screen(Modifier.imePadding()) {
        NavBar(if (!isNew) "Edit alarm" else if (draft.kind == TripAlarm.Kind.GROUP) "Group alarm" else "New alarm", onBack = close, backLabel = "Cancel") {
            BarButton("Save", bold = true, enabled = !saving && draft.label.isNotBlank()) { save() }
        }
        Column(Modifier.verticalScroll(rememberScrollState())) {
            error?.let { e -> GroupedSection { ListRow(e, icon = Icons.Default.Warning, iconTint = c.warning, titleColor = c.warning) } }
            GroupedSection(footer = if (zone != ZoneId.systemDefault()) "Times are in the trip’s time zone (${TimeZone.getTimeZone(zone).getDisplayName(false, TimeZone.LONG)})." else null) {
                FieldRow { InlineField(draft.label, { draft = draft.copy(label = it.take(120)) }, if (draft.kind == TripAlarm.Kind.GROUP) "Airport shuttle" else "Wake up", Modifier.fillMaxWidth().testTag("alarmLabel")) }
                RowDivider()
                ListRow("Time", value = AlarmPlanner.timeText(TripAlarm(draft.id, trip.id, trip.id, draft.kind, "", null, null, draft.alarmTime, emptyList(), draft.timezone)),
                    onClick = { picking = true }, modifier = Modifier.testTag("alarmTime"))
            }
            GroupedSection("When") {
                Row(Modifier.padding(12.dp).clip(RoundedCornerShape(9.dp)).background(c.surfaceRaised).padding(2.dp)) {
                    listOf(false to "Once", true to "Repeats").forEach { (value, title) ->
                        Text(title, style = IosType.subheadline.copy(fontWeight = FontWeight.SemiBold), color = c.label,
                            modifier = Modifier.weight(1f).clip(RoundedCornerShape(7.dp)).background(if (repeats == value) c.surface else c.surfaceRaised)
                                .clickable { repeats = value }.padding(vertical = 7.dp), textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                    }
                }
                RowDivider()
                if (repeats) {
                    Row(Modifier.fillMaxWidth().padding(12.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                        (1..7).forEach { iso ->
                            val on = iso in draft.repeatDays
                            Box(Modifier.size(40.dp).clip(CircleShape).background(if (on) c.brand else c.surfaceRaised)
                                .clickable { draft = draft.copy(repeatDays = if (on) draft.repeatDays - iso else (draft.repeatDays + iso).sorted()) }, contentAlignment = Alignment.Center) {
                                Text(AlarmPlanner.weekdaySymbol(iso).take(2), style = IosType.footnote.copy(fontWeight = FontWeight.SemiBold), color = if (on) c.onBrand else c.label)
                            }
                        }
                    }
                } else DateRow("Date", day) { day = it }
            }
            if (draft.kind == TripAlarm.Kind.GROUP) GroupedSection("Who’s it for", footer = "They’ll get the alarm on their phones. They can mute it for themselves.") {
                ToggleRow("Everyone", draft.targetAll) { draft = draft.copy(targetAll = it) }
                if (!draft.targetAll) trip.activeMembers.forEach { m ->
                    val name = trip.participantForUser(m.userId)?.displayName ?: "Someone"
                    val selected = m.userId in draft.targetUserIds
                    RowDivider()
                    ListRow(if (m.userId == env.userId && !name.equals("You", true)) "$name (you)" else name,
                        leading = { Avatar(name, 28.dp) },
                        trailing = { if (selected) Icon(Icons.Default.Check, null, tint = c.brand) },
                        onClick = { draft = draft.copy(targetUserIds = if (selected) draft.targetUserIds - m.userId else draft.targetUserIds + m.userId) })
                }
            }
            GroupedSection("Sound") {
                PickerRow("Sound", draft.sound, AlarmSound.entries.toList(), { it.title }) { draft = draft.copy(sound = it) }
                RowDivider()
                ListRow("Play", icon = Icons.Default.PlayCircle, titleColor = c.brand, onClick = {
                    player?.release()
                    player = MediaPlayer().apply {
                        setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM).build())
                        setDataSource(context, AndroidAlarmScheduler.soundUri(context, draft.sound)); prepare(); start()
                    }
                })
            }
            GroupedSection {
                FieldRow { InlineField(draft.note, { draft = draft.copy(note = it.take(500)) }, "Note (optional)", Modifier.fillMaxWidth(), singleLine = false) }
                if (!isNew) { RowDivider(); ToggleRow("On", draft.enabled) { draft = draft.copy(enabled = it) } }
            }
            if (!isNew) GroupedSection { ListRow("Delete alarm", titleColor = c.negative, onClick = { confirmDelete = true }) }
        }
    }
    if (picking) {
        val state = rememberTimePickerState(hour, minute)
        AlertDialog({ picking = false }, confirmButton = { TextButton({ draft = draft.copy(alarmTime = "%02d:%02d".format(state.hour, state.minute)); picking = false }) { Text("Done") } },
            dismissButton = { TextButton({ picking = false }) { Text("Cancel") } }, text = { TimePicker(state) })
    }
    if (confirmDelete) {
        AlertDialog({ confirmDelete = false }, title = { Text("Delete this alarm?") },
            confirmButton = { TextButton({
                confirmDelete = false
                scope.launch {
                    env.alarms.alarms(trip.id).firstOrNull { it.id == draft.id }?.let { runCatching { env.alarms.delete(it) }.onFailure { e -> app.report(e) } }
                    close()
                }
            }) { Text("Delete", color = c.negative) } },
            dismissButton = { TextButton({ confirmDelete = false }) { Text("Cancel") } })
    }
}
