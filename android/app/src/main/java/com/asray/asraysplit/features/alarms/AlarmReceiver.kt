package com.asray.asraysplit.features.alarms

import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import com.asray.asraysplit.AsraySplitApplication
import com.asray.asraysplit.R
import com.asray.asraysplit.core.model.AlarmPlanner
import com.asray.asraysplit.core.support.JsonCoding
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/** Rings an alarm (posts the full-screen alarm notification) and handles "I'm up", snooze and reboots. */
class AlarmReceiver : BroadcastReceiver() {
    companion object {
        const val FIRE = "com.asray.asraysplit.alarm.FIRE"
        const val UP = "com.asray.asraysplit.alarm.UP"
        const val SNOOZE = "com.asray.asraysplit.alarm.SNOOZE"
        const val EXTRA_RING = "ring"
        const val EXTRA_INDEX = "index"

        fun ring(intent: Intent): AlarmPlanner.Ring? = intent.getStringExtra(EXTRA_RING)?.let {
            runCatching { JsonCoding.json.decodeFromString(AlarmPlanner.Ring.serializer(), it) }.getOrNull()
        }

        fun actionIntent(context: Context, action: String, ring: AlarmPlanner.Ring): PendingIntent {
            val intent = Intent(context, AlarmReceiver::class.java).setAction(action)
                .setData(android.net.Uri.parse("asraysplit-alarm://$action/${ring.alarmId}/${ring.fireDate.epochSecond}"))
                .putExtra(EXTRA_RING, JsonCoding.json.encodeToString(AlarmPlanner.Ring.serializer(), ring))
            return PendingIntent.getBroadcast(context, 0, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        }

        /** Handles "I'm up" / snooze from the notification or the ring screen. */
        fun respond(context: Context, action: String, ring: AlarmPlanner.Ring) {
            val app = (context.applicationContext as AsraySplitApplication).model
            val scheduler = AndroidAlarmScheduler(context)
            context.getSystemService(NotificationManager::class.java).cancel(AndroidAlarmScheduler.notificationId(ring.alarmId, ring.fireDate))
            if (action == SNOOZE) scheduler.snooze(ring, 5) else scheduler.stopFollowUps(ring.alarmId, ring.fireDate)
            if (action == UP) {
                app.scope.launch {
                    // A cold start may still be opening the session; wait briefly, then tell the leader.
                    val env = withTimeoutOrNull(10_000) { app.env.filterNotNull().first() } ?: return@launch
                    env.alarms.acknowledge(ring.alarmId, ring.tripId, ring.fireDate)
                }
            }
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            FIRE -> ring(intent)?.let { post(context, it, intent.getIntExtra(EXTRA_INDEX, 0)) }
            UP, SNOOZE -> ring(intent)?.let { respond(context, intent.action!!, it) }
            Intent.ACTION_BOOT_COMPLETED, Intent.ACTION_MY_PACKAGE_REPLACED, Intent.ACTION_TIME_CHANGED, Intent.ACTION_TIMEZONE_CHANGED,
            "android.app.action.SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED" -> {
                val pending = goAsync()
                CoroutineScope(Dispatchers.Default).launch {
                    try {
                        AndroidAlarmScheduler(context).restore()
                        // The clock or zone moved: the trip widget's "Day N" and next plan item may have too.
                        runCatching { com.asray.asraysplit.features.widget.WidgetUpdater.refresh(context) }
                    } finally { pending.finish() }
                }
            }
        }
    }

    private fun post(context: Context, ring: AlarmPlanner.Ring, index: Int) {
        AndroidAlarmScheduler.ensureChannels(context)
        val title = if (index == 0 || index == AndroidAlarmScheduler.SNOOZE_INDEX) "⏰ ${ring.label}" else "⏰ Still asleep? ${ring.label}"
        val body = ring.note ?: "Tap “I’m up” to stop the reminders."
        val screen = Intent(context, AlarmRingActivity::class.java)
            .setData(android.net.Uri.parse("asraysplit-alarm://screen/${ring.alarmId}/${ring.fireDate.epochSecond}"))
            .putExtra(EXTRA_RING, JsonCoding.json.encodeToString(AlarmPlanner.Ring.serializer(), ring))
            .putExtra(EXTRA_INDEX, index)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_USER_ACTION)
        val full = PendingIntent.getActivity(context, 0, screen, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val notification = NotificationCompat.Builder(context, AndroidAlarmScheduler.channelId(ring.sound))
            .setSmallIcon(R.drawable.ic_stat_alarm)
            .setContentTitle(title)
            .setContentText(body)
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setSound(AndroidAlarmScheduler.soundUri(context, ring.sound), android.media.AudioManager.STREAM_ALARM)
            .setOngoing(true)
            .setAutoCancel(false)
            .setContentIntent(full)
            .setFullScreenIntent(full, true)
            .addAction(0, "I’m up", actionIntent(context, UP, ring))
            .addAction(0, "Snooze 5 min", actionIntent(context, SNOOZE, ring))
            .build()
        notification.flags = notification.flags or Notification.FLAG_INSISTENT
        runCatching { context.getSystemService(NotificationManager::class.java).notify(AndroidAlarmScheduler.notificationId(ring.alarmId, ring.fireDate), notification) }
    }
}
