package com.hqbot.android

import android.app.Application
import android.os.Looper
import android.text.method.PasswordTransformationMethod
import android.view.View
import android.view.ViewGroup
import android.widget.EditText
import androidx.compose.foundation.layout.Column
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.test.core.app.ApplicationProvider
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowDialog

/** A masked field belongs to Hermes' own private requests. An answer to a Bot's question is part of the chat. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class ChatQuestionsTest {
    @get:Rule
    val compose = createComposeRule()

    private class Memory : LocalStore {
        private val values = mutableMapOf<String, JSONObject>()
        override fun read(key: String) = values[key]
        override fun write(key: String, data: JSONObject) { values[key] = data }
        override fun remove(key: String) { values.remove(key) }
        override fun removeAccount(account: String) = Unit
        override fun removeHistory(account: String, legacy: Collection<String>) = Unit
    }

    private val code = "What is the verification code from your email?"

    private fun settle(ready: () -> Boolean) = compose.waitUntil(5_000) {
        Shadows.shadowOf(Looper.getMainLooper()).idle()
        ready()
    }

    private fun show(kind: String, row: JSONObject): Question {
        val model = HqModel(ApplicationProvider.getApplicationContext<Application>(), Memory())
        compose.setContent {
            Column {
                val chat = model.chat
                if (chat != null) for (question in chat.questions) QuestionCard(model, question)
                model.activeQuestion?.let { QuestionReview(model, it) }
            }
        }
        settle { !model.switching }
        compose.runOnUiThread { model.demo() }
        settle { model.account != null && model.bot != null && model.online }
        compose.runOnUiThread { model.openBot(model.bots.first()) }
        settle { model.chat?.runtime?.isNotBlank() == true }
        val chat = model.chat!!
        val question = requireNotNull(Question.parse(row.put("request_id", "ask"), chat.runtime, kind, "rpc"))
        compose.runOnUiThread { model.chats[chat.thread.key] = chat.copy(questions = listOf(question)) }
        compose.waitForIdle()
        return question
    }

    private fun ordinary(tag: String) {
        compose.onNodeWithText("Protected input requested").assertDoesNotExist()
        compose.onNodeWithText("Answer").performClick()
        compose.onNodeWithText("Protected answer").assertDoesNotExist()
        compose.onNodeWithText("Skip").assertExists()
        compose.onNodeWithTag(tag).performTextInput("482910")
        compose.onNodeWithTag(tag).assert(SemanticsMatcher.keyNotDefined(SemanticsProperties.Password))
            .assertTextContains("482910")
        assertTrue(dialogFields().isEmpty())
    }

    private fun dialogFields(): List<EditText> {
        fun all(view: View): List<EditText> = listOfNotNull(view as? EditText) +
            if (view is ViewGroup) (0 until view.childCount).flatMap { all(view.getChildAt(it)) } else emptyList()
        return all(checkNotNull(ShadowDialog.getLatestDialog()?.window).decorView)
    }

    @Test fun aQuestionThatAsksForACodeUsesTheOrdinaryField() {
        val question = show("clarify", obj("question" to code))
        compose.onNodeWithText("Your input is needed").assertIsDisplayed()
        compose.onNodeWithText(code).assertIsDisplayed()
        ordinary("clarify." + question.inputs().single().key)
    }

    @Test fun oneOfSeveralQuestionsThatNamesAPasswordUsesTheOrdinaryField() {
        show("clarify", obj("questions" to JSONArray()
            .put(obj("qid" to "place", "question" to "Which shop?"))
            .put(obj("qid" to "secret", "question" to "What is the password?", "input_type" to "password"))))
        compose.onNodeWithText("2 questions").assertIsDisplayed()
        ordinary("clarify.secret")
    }

    @Test fun hermesOwnPrivateRequestStaysMasked() {
        val question = show("secret", obj("prompt" to code))
        compose.onNodeWithText("Protected input requested").assertIsDisplayed()
        compose.onNodeWithText(code).assertDoesNotExist()
        compose.onNodeWithText("Answer").performClick()
        compose.onNodeWithText("Protected answer").assertExists()
        compose.onNode(hasText("isn’t saved here", substring = true)).assertExists()
        compose.onNodeWithText("Decline").assertExists()
        assertTrue(dialogFields().single().transformationMethod is PasswordTransformationMethod)
        assertEquals("482910", sidecarAnswer(question, "482910").text("value"))
    }
}
