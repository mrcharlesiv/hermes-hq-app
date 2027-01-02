package com.hqbot.android

import android.app.Application
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.unit.dp
import androidx.test.core.app.ApplicationProvider
import org.json.JSONObject
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class ChatHeadingTest {
    @get:Rule val compose = createComposeRule()

    private object Empty : LocalStore {
        override fun read(key: String): JSONObject? = null
        override fun write(key: String, data: JSONObject) = Unit
        override fun remove(key: String) = Unit
        override fun removeAccount(account: String) = Unit
        override fun removeHistory(account: String, legacy: Collection<String>) = Unit
    }

    @Test fun narrowTitleKeepsTheActivityWithoutItsFaceAndSaysItOnce() {
        val model = HqModel(ApplicationProvider.getApplicationContext<Application>(), Empty)
        var activity by mutableStateOf("searching")
        var active by mutableStateOf(true)
        compose.setContent {
            Box(Modifier.width(260.dp)) {
                ChatHeading(model, ThreadRef("ivy", "gallery", "Gallery hours"), Bot("ivy", "Ivy", activity = activity),
                    "Gallery hours", "", active, tablet = false, canCall = true, onCall = {}, actions = {})
            }
        }
        val state = SemanticsProperties.StateDescription
        fun announced(label: String) {
            compose.onNodeWithTag("chat.title").assert(SemanticsMatcher.expectValue(state, label))
            compose.onAllNodes(SemanticsMatcher.expectValue(state, label), useUnmergedTree = true).assertCountEquals(1)
        }
        announced("Searching")
        compose.runOnIdle { activity = "" }
        announced("Working")
        compose.runOnIdle { active = false }
        compose.onNodeWithTag("chat.title").assert(SemanticsMatcher.keyNotDefined(state))
    }
}
