package com.asray.asraysplit

import android.app.Application
import com.asray.asraysplit.app.AppModel
import com.asray.asraysplit.ui.components.TripIconCache
import org.osmdroid.config.Configuration

class AsraySplitApplication : Application() {
    lateinit var model: AppModel
        private set

    override fun onCreate() {
        super.onCreate()
        // osmdroid requires a user agent; use the package name, never personal data.
        Configuration.getInstance().userAgentValue = packageName
        model = AppModel(this)
        TripIconCache.loader = { path -> model.env.value?.backend?.trips?.downloadTripIcon(path) ?: ByteArray(0) }
        model.start()
        // Backgrounded: refresh the home-screen widget's snapshot.
        androidx.lifecycle.ProcessLifecycleOwner.get().lifecycle.addObserver(object : androidx.lifecycle.DefaultLifecycleObserver {
            override fun onStop(owner: androidx.lifecycle.LifecycleOwner) = model.backgrounded()
        })
    }
}
