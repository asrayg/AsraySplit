package com.asray.asraysplit.features.alarms

import android.Manifest
import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.net.Uri
import android.os.Build
import androidx.core.content.ContextCompat
import com.asray.asraysplit.MainActivity
import com.asray.asraysplit.R
import com.asray.asraysplit.core.model.AlarmPlanner
import com.asray.asraysplit.core.model.AlarmSound
import com.asray.asraysplit.core.support.JsonCoding
import kotlinx.serialization.builtins.ListSerializer
import java.time.Instant
import java.util.UUID

/** What the phone can do with alarms right now (iOS `AlarmLoudness`). */
data class AlarmReadiness(val notifications: Boolean, val exact: Boolean, val fullScreen: Boolean) {
    val ready get() = notifications && exact && fullScreen
}

/** Hands planned rings to the phone's clock (iOS `AlarmScheduling`). */
interface AlarmScheduling {
    val ringLimit: Int
    fun readiness(): AlarmReadiness
    fun replace(rings: List<AlarmPlanner.Ring>)
    /** Stops the "Still asleep?" follow-ups of one ring (after "I'm up"). */
    fun stopFollowUps(alarmId: UUID, occurrence: Instant)
    fun snooze(ring: AlarmPlanner.Ring, minutes: Int)
    fun cancelAll()
}

object NoAlarmScheduling : AlarmScheduling {
    override val ringLimit = 20
    override fun readiness() = AlarmReadiness(notifications = true, exact = true, fullScreen = true)
    override fun replace(rings: List<AlarmPlanner.Ring>) {}
    override fun stopFollowUps(alarmId: UUID, occurrence: Instant) {}
    override fun snooze(ring: AlarmPlanner.Ring, minutes: Int) {}
    override fun cancelAll() {}
}

/**
 * Android alarms: `AlarmManager.setAlarmClock` (shown as the next alarm, exempt from Doze) for each ring plus
 * follow-ups 1, 2 and 3 minutes later until "I'm up", like the iOS notification scheduler. Each ring posts an
 * insistent alarm-channel notification whose full-screen intent opens [AlarmRingActivity].
 */
class AndroidAlarmScheduler(private val context: Context) : AlarmScheduling {
    override val ringLimit = 20
    private val alarmManager = context.getSystemService(AlarmManager::class.java)
    private val prefs = context.getSharedPreferences("alarms", Context.MODE_PRIVATE)

    override fun readiness(): AlarmReadiness {
        val notifications = Build.VERSION.SDK_INT < 33 ||
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        val exact = Build.VERSION.SDK_INT < 31 || alarmManager.canScheduleExactAlarms()
        val fullScreen = Build.VERSION.SDK_INT < 34 || context.getSystemService(NotificationManager::class.java).canUseFullScreenIntent()
        return AlarmReadiness(notifications, exact, fullScreen)
    }

    override fun replace(rings: List<AlarmPlanner.Ring>) {
        val wanted = rings.take(ringLimit)
        val previous = storedPlan()
        val wantedKeys = wanted.map { key(it.alarmId, it.fireDate) }.toSet()
        previous.filter { key(it.alarmId, it.fireDate) !in wantedKeys }.forEach { cancel(it) }
        val stopped = prefs.getStringSet(STOPPED, emptySet())!!
        wanted.forEach { ring -> schedule(ring, followUps = key(ring.alarmId, ring.fireDate) !in stopped) }
        prefs.edit().putString(PLAN, JsonCoding.json.encodeToString(ListSerializer(AlarmPlanner.Ring.serializer()), wanted))
            .putStringSet(STOPPED, stopped.filter { it in wantedKeys }.toSet()).apply()
    }

    /** After a reboot or clock change: put the last plan back on the clock. */
    fun restore() { replace(storedPlan().filter { it.fireDate.isAfter(Instant.now().minusSeconds(240)) }) }

    override fun stopFollowUps(alarmId: UUID, occurrence: Instant) {
        val k = key(alarmId, occurrence)
        prefs.edit().putStringSet(STOPPED, prefs.getStringSet(STOPPED, emptySet())!! + k).apply()
        for (index in 0..AlarmPlanner.followUps.size) alarmManager.cancel(pending(alarmId, occurrence, index, null))
        context.getSystemService(NotificationManager::class.java).cancel(notificationId(alarmId, occurrence))
    }

    override fun snooze(ring: AlarmPlanner.Ring, minutes: Int) {
        stopFollowUps(ring.alarmId, ring.fireDate)
        set(Instant.now().plusSeconds(minutes * 60L), pending(ring.alarmId, ring.fireDate, SNOOZE_INDEX, ring))
    }

    override fun cancelAll() {
        storedPlan().forEach { cancel(it) }
        prefs.edit().clear().apply()
        context.getSystemService(NotificationManager::class.java).cancelAll()
    }

    private fun schedule(ring: AlarmPlanner.Ring, followUps: Boolean) {
        if (ring.fireDate.isAfter(Instant.now())) set(ring.fireDate, pending(ring.alarmId, ring.fireDate, 0, ring))
        if (!followUps) return
        AlarmPlanner.followUps.forEachIndexed { i, delay ->
            val at = ring.fireDate.plus(delay)
            if (at.isAfter(Instant.now())) set(at, pending(ring.alarmId, ring.fireDate, i + 1, ring))
        }
    }

    private fun cancel(ring: AlarmPlanner.Ring) {
        for (index in 0..AlarmPlanner.followUps.size) alarmManager.cancel(pending(ring.alarmId, ring.fireDate, index, null))
    }

    private fun set(at: Instant, operation: PendingIntent) {
        val millis = at.toEpochMilli()
        if (Build.VERSION.SDK_INT >= 31 && !alarmManager.canScheduleExactAlarms()) {
            // Without "Alarms & reminders" access the ring may be a few minutes late; the alarm screen asks for it.
            alarmManager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, millis, operation)
            return
        }
        val show = PendingIntent.getActivity(context, 0, Intent(context, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        alarmManager.setAlarmClock(AlarmManager.AlarmClockInfo(millis, show), operation)
    }

    private fun pending(alarmId: UUID, occurrence: Instant, index: Int, ring: AlarmPlanner.Ring?): PendingIntent {
        val intent = Intent(context, AlarmReceiver::class.java).setAction(AlarmReceiver.FIRE)
            .setData(Uri.parse("asraysplit-alarm://ring/$alarmId/${occurrence.epochSecond}/$index"))
        ring?.let { intent.putExtra(AlarmReceiver.EXTRA_RING, JsonCoding.json.encodeToString(AlarmPlanner.Ring.serializer(), it)).putExtra(AlarmReceiver.EXTRA_INDEX, index) }
        return PendingIntent.getBroadcast(context, 0, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }

    private fun storedPlan(): List<AlarmPlanner.Ring> = prefs.getString(PLAN, null)?.let {
        runCatching { JsonCoding.json.decodeFromString(ListSerializer(AlarmPlanner.Ring.serializer()), it) }.getOrNull()
    } ?: emptyList()

    companion object {
        private const val PLAN = "plan"
        private const val STOPPED = "stopped"
        const val SNOOZE_INDEX = 9
        fun key(alarmId: UUID, occurrence: Instant) = "$alarmId.${occurrence.epochSecond}"
        fun notificationId(alarmId: UUID, occurrence: Instant) = key(alarmId, occurrence).hashCode()

        fun channelId(sound: AlarmSound) = "trip_alarm_${sound.rawValue}"

        fun soundUri(context: Context, sound: AlarmSound): Uri {
            val res = when (sound) { AlarmSound.BEACON -> R.raw.alarm_beacon; AlarmSound.SIREN -> R.raw.alarm_siren; AlarmSound.CHIME -> R.raw.alarm_chime }
            return Uri.parse("android.resource://${context.packageName}/$res")
        }

        /** One high-importance channel per sound (a channel's sound is fixed once created). */
        fun ensureChannels(context: Context) {
            val manager = context.getSystemService(NotificationManager::class.java)
            val attributes = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM).setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build()
            AlarmSound.entries.forEach { sound ->
                manager.createNotificationChannel(NotificationChannel(channelId(sound), "Trip alarms (${sound.title})", NotificationManager.IMPORTANCE_HIGH).apply {
                    description = "Wake-ups you or your trip leader set. They ring until you tap “I’m up”."
                    setSound(soundUri(context, sound), attributes)
                    enableVibration(true)
                    vibrationPattern = longArrayOf(0, 600, 400, 600, 400, 600)
                    setBypassDnd(true)
                    lockscreenVisibility = android.app.Notification.VISIBILITY_PUBLIC
                })
            }
        }
    }
}
