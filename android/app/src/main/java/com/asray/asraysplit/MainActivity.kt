package com.asray.asraysplit

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import com.asray.asraysplit.app.AppRoot
import com.asray.asraysplit.app.DeepLinks

class MainActivity : ComponentActivity() {
    private val app get() = (application as AsraySplitApplication).model

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        handle(intent)
        setContent { AppRoot(app) }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handle(intent)
    }

    private fun handle(intent: Intent?) {
        val data = intent?.data?.toString() ?: return
        DeepLinks.handle(app, data)
    }
}
