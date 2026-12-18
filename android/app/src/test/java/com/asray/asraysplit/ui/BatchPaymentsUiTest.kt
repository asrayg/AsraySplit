package com.asray.asraysplit.ui

import android.app.Application
import android.content.Intent
import android.graphics.Bitmap
import androidx.activity.ComponentActivity
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import com.asray.asraysplit.app.AppModel
import com.asray.asraysplit.app.AppRoot
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.File

/** Demo trip → Balances → Share → Record several payments → review → record, through the real Compose UI. */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [35], application = Application::class, qualifiers = "w411dp-h891dp-xxhdpi")
class BatchPaymentsUiTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()

    /** Set SCREENSHOT_DIR to save PNGs of each step. */
    private fun snap(name: String) {
        val dir = System.getenv("SCREENSHOT_DIR")?.let(::File) ?: return
        dir.mkdirs()
        compose.waitForIdle()
        val bitmap = compose.onRoot().captureToImage().asAndroidBitmap()
        File(dir, "$name.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    private fun waitFor(tag: String? = null, text: String? = null) = compose.waitUntil(10_000) {
        compose.onAllNodes(if (tag != null) hasTestTag(tag) else hasText(text!!, substring = true)).fetchSemanticsNodes().isNotEmpty()
    }

    @Test fun shareThenRecordSeveralPayments() {
        val app = AppModel(context = null, forceDemo = true)
        app.start()
        compose.setContent { AppRoot(app) }

        compose.onNodeWithTag("demoButton").performClick()
        waitFor(text = "Lisbon Escape")
        compose.onNodeWithText("Lisbon Escape").performClick()
        waitFor(tag = "tripHeader")
        compose.onNodeWithTag("tripHeader").performClick()
        waitFor(tag = "balances")
        waitFor(text = "SUGGESTED PAYMENTS")
        snap("1-balances")

        // Share: the Android share sheet gets the plain-text summary.
        compose.onNodeWithTag("shareSettleUp").performClick()
        val chooser = shadowOf(compose.activity).nextStartedActivity
        assertEquals(Intent.ACTION_CHOOSER, chooser.action)
        @Suppress("DEPRECATION") val send = chooser.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)!!
        assertEquals(Intent.ACTION_SEND, send.action)
        val text = send.getStringExtra(Intent.EXTRA_TEXT)!!
        assertTrue(text, text.startsWith("💸 Settle up for Lisbon Escape"))
        assertTrue(text, text.contains("→") && text.contains("Open in AsraySplit: https://"))

        // Record several payments.
        compose.onNodeWithText("Record payment").performClick()
        waitFor(tag = "recordSeveral")
        snap("2-record-menu")
        compose.onNodeWithTag("recordSeveral").performClick()
        waitFor(tag = "batchText")
        compose.onNodeWithTag("batchText").performTextInput("Maya paid Sam 40, I paid Jordan 25 cash")
        snap("3-typed")
        compose.onNodeWithTag("readPayments").performClick()
        waitFor(text = "PAYMENT 2")
        compose.onNodeWithText("“Maya paid Sam 40”").assertExists()
        compose.onNodeWithText("“I paid Jordan 25 cash”").assertExists()
        snap("4-review")
        compose.onNodeWithTag("recordPayments").performScrollTo()
        compose.onNodeWithText("Record 2 payments").assertExists()
        snap("5-review-bottom")
        compose.onNodeWithTag("recordPayments").performClick()

        waitFor(tag = "balances")
        waitFor(text = "RECORDED PAYMENTS")
        compose.onNodeWithText("Maya → Sam").performScrollTo().assertExists()
        compose.onNodeWithText("You → Jordan").performScrollTo().assertExists()
        snap("6-recorded")
    }
}
