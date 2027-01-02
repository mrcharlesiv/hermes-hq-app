package com.hqbot.android

import android.os.Looper
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.lifecycle.viewmodel.compose.viewModel
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class AgentMarketplaceTest {
    @get:Rule val ui = createComposeRule()

    @Test fun quickSearchAndToolbarOnlyOpenTheFirstVisibleListing() {
        val store = DemoStore(object : LocalStore {
            override fun read(key: String): JSONObject? = null
            override fun write(key: String, data: JSONObject) {}
            override fun remove(key: String) {}
            override fun removeHistory(account: String, legacy: Collection<String>) {}
            override fun removeAccount(account: String) {}
        })
        lateinit var model: HqModel
        ui.setContent {
            model = viewModel { HqModel(RuntimeEnvironment.getApplication(), store) }
            val api = model.api
            if (api != null && model.nav.page == "market-agents") {
                HqTheme(model.prefs) {
                    WithArtwork {
                        CompositionLocalProvider(LocalActionModel provides model) {
                            GatewayPage(model, api, "market-agents")
                        }
                    }
                }
            }
        }
        val main = Shadows.shadowOf(Looper.getMainLooper())
        ui.waitUntil(5000) { main.idle(); model.link == LinkState.SIGN_IN }
        ui.runOnIdle { model.demo() }
        ui.waitUntil(5000) { main.idle(); model.online && model.api != null }
        val original = ui.runOnIdle {
            model.savePageActions(PageActions(true))
            model.navigate("market-agents")
            model.bots
        }
        ui.waitUntil(5000) { ui.onAllNodesWithTag("agent.trail-guide").fetchSemanticsNodes().isNotEmpty() }
        val field = ui.onNodeWithTag("search-Search agents")
        field.performTextReplacement("Orchard")
        ui.onNodeWithTag("agent.trail-guide").assertIsSelected()
        field.performImeAction()
        ui.onNodeWithText("Trail Guide").assertIsDisplayed()
        ui.onNodeWithContentDescription("Back to previous list").performClick()
        field.assertTextContains("Orchard")
        field.performTextReplacement("no matching entry")
        field.performImeAction()
        ui.onNodeWithContentDescription("Back to previous list").assertDoesNotExist()
        ui.onNodeWithContentDescription("Clear search").performClick()
        ui.runOnIdle { model.savePageActions(PageActions(true, mapOf(ActionPage.AGENTS to PageAction.CHAT))) }
        ui.onNodeWithTag("page.chat.market-agents").assertIsDisplayed()
        ui.runOnIdle { model.savePageActions(PageActions(false)) }
        field.assertDoesNotExist()
        ui.onNodeWithContentDescription("Search agents").performClick()
        ui.onNodeWithText("Installed").performClick()
        field.performTextReplacement("Orchard")
        ui.onNodeWithContentDescription("Open first result").performClick()
        ui.onNodeWithText("Morning Edition").assertIsDisplayed()
        ui.onNodeWithContentDescription("Back to previous list").performClick()
        ui.onNodeWithContentDescription("Cancel search").performClick()
        field.assertDoesNotExist()
        ui.runOnIdle {
            assertEquals(original, model.bots)
            assertTrue(model.unconfirmed.isEmpty())
            assertNull(model.selected)
        }
    }
}
