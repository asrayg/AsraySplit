package com.asray.asraysplit.data.push

/**
 * Push-notification registration behind an interface so FCM can be plugged in later.
 *
 * The backend's `devices` table and push dispatcher only speak APNs today (environment is constrained to
 * 'sandbox'/'production'), so Android must NOT register FCM tokens there. Until the server gains an FCM sender,
 * the app uses [NoPushRegistrar] and relies on in-app realtime updates.
 */
interface PushRegistrar {
    val isSupported: Boolean
    suspend fun register()
    suspend fun unregister()
}

object NoPushRegistrar : PushRegistrar {
    override val isSupported = false
    override suspend fun register() = Unit
    override suspend fun unregister() = Unit
}
