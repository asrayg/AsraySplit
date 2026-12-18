package com.asray.asraysplit.push

import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import androidx.core.app.NotificationCompat
import com.asray.asraysplit.AsraySplitApplication
import com.asray.asraysplit.MainActivity
import com.asray.asraysplit.R
import com.asray.asraysplit.data.push.FcmPushRegistrar
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

/** Receives FCM pushes. In the background the system shows them; in the foreground we post them ourselves. */
class PushService : FirebaseMessagingService() {
    private val model get() = (application as AsraySplitApplication).model

    override fun onNewToken(token: String) {
        model.pushTokenChanged()
    }

    override fun onMessageReceived(message: RemoteMessage) {
        val data = message.data
        // Alarm and plan changes: re-read them so the phone's rings and reminders match the server.
        if (data["wake"] == "1") model.pushWake()
        val note = message.notification ?: return
        val alarm = data["kind"].orEmpty().startsWith("alarm_")
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val notification = NotificationCompat.Builder(this, if (alarm) FcmPushRegistrar.CHANNEL_ALARMS else FcmPushRegistrar.CHANNEL_UPDATES)
            .setSmallIcon(if (alarm) R.drawable.ic_stat_alarm else R.drawable.ic_stat_notify)
            .setContentTitle(note.title)
            .setContentText(note.body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(note.body))
            .setAutoCancel(true)
            .setContentIntent(open)
            .build()
        getSystemService(NotificationManager::class.java)?.notify(data["trip_id"] ?: "general", (data["entity_id"] ?: message.messageId ?: "").hashCode(), notification)
    }
}
