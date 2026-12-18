package com.asray.asraysplit.data.push

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import com.asray.asraysplit.BuildConfig
import com.asray.asraysplit.data.AccountService
import com.google.firebase.FirebaseApp
import com.google.firebase.FirebaseOptions
import com.google.firebase.messaging.FirebaseMessaging
import kotlinx.coroutines.tasks.await

/**
 * Push registration. Android hands its Firebase Cloud Messaging token to `register_device` with platform
 * "android"; the server's dispatcher sends to FCM for those rows and to APNs for iPhones.
 */
interface PushRegistrar {
    val isSupported: Boolean
    suspend fun register(account: AccountService)
    suspend fun unregister(account: AccountService)
}

object NoPushRegistrar : PushRegistrar {
    override val isSupported = false
    override suspend fun register(account: AccountService) = Unit
    override suspend fun unregister(account: AccountService) = Unit
}

class FcmPushRegistrar private constructor(private val context: Context) : PushRegistrar {
    override val isSupported = true

    override suspend fun register(account: AccountService) {
        val token = FirebaseMessaging.getInstance().token.await()
        account.registerDevice(token, "production", context.packageName, BuildConfig.VERSION_NAME, "android")
    }

    override suspend fun unregister(account: AccountService) {
        val messaging = FirebaseMessaging.getInstance()
        runCatching { account.unregisterDevice(messaging.token.await()) }
        // A fresh token next time, so a later account on this phone never inherits this one's pushes.
        runCatching { messaging.deleteToken().await() }
    }

    companion object {
        const val CHANNEL_UPDATES = "trip_updates"
        const val CHANNEL_ALARMS = "trip_alarms_push"

        /** Initialises Firebase from BuildConfig (no google-services plugin). Null when the build has no Firebase config. */
        fun create(context: Context): PushRegistrar {
            if (BuildConfig.FIREBASE_APP_ID.isBlank() || BuildConfig.FIREBASE_API_KEY.isBlank()) return NoPushRegistrar
            if (FirebaseApp.getApps(context).isEmpty()) {
                FirebaseApp.initializeApp(context, FirebaseOptions.Builder()
                    .setApplicationId(BuildConfig.FIREBASE_APP_ID)
                    .setApiKey(BuildConfig.FIREBASE_API_KEY)
                    .setProjectId(BuildConfig.FIREBASE_PROJECT_ID)
                    .setGcmSenderId(BuildConfig.FIREBASE_SENDER_ID)
                    .build())
            }
            val manager = context.getSystemService(NotificationManager::class.java)
            manager?.createNotificationChannel(NotificationChannel(CHANNEL_UPDATES, "Trip updates", NotificationManager.IMPORTANCE_DEFAULT).apply {
                description = "Expenses, payments, chat and plan changes on your trips"
            })
            manager?.createNotificationChannel(NotificationChannel(CHANNEL_ALARMS, "Alarm changes", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "When your trip leader sets or changes an alarm for you"
            })
            return FcmPushRegistrar(context.applicationContext)
        }
    }
}
