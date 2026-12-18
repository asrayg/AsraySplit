package com.asray.asraysplit.ui

import android.app.Application
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import com.asray.asraysplit.app.AppModel
import com.asray.asraysplit.app.AppRoot
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** Demo trip → add expense → balances, driven through the real Compose UI (Robolectric). */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [35], application = Application::class)
class DemoFlowUiTest {
    @get:Rule val compose = createComposeRule()

    @Test fun demoTripAddExpenseThenBalances() {
        val app = AppModel(context = null, forceDemo = true)
        app.start()
        compose.setContent { AppRoot(app) }

        compose.onNodeWithTag("demoButton").performClick()
        compose.waitUntil(10_000) { compose.onAllNodes(hasText("Lisbon Escape")).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("Lisbon Escape").performClick()
        compose.waitUntil(10_000) { compose.onAllNodes(hasTestTag("addExpense")).fetchSemanticsNodes().isNotEmpty() }

        compose.onNodeWithTag("addExpense").performClick()
        compose.waitUntil(10_000) { compose.onAllNodes(hasTestTag("expenseTitle")).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("expenseTitle").performTextInput("Tram 28 tickets")
        compose.onNodeWithTag("expenseAmount").performTextInput("12.00")
        compose.onNodeWithText("Save").performClick()

        compose.waitUntil(10_000) { compose.onAllNodes(hasTestTag("expense-Tram 28 tickets")).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("tripHeader").performClick()
        compose.waitUntil(10_000) { compose.onAllNodes(hasTestTag("balances")).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("SUGGESTED PAYMENTS").assertExists()
        compose.onNodeWithText("Balances", substring = false).assertExists()
    }
}
