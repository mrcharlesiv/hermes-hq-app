@file:OptIn(androidx.compose.ui.test.ExperimentalTestApi::class)

package com.hqbot.android

import androidx.compose.ui.input.key.Key
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.compose.ui.text.TextRange
import org.junit.Assert.*

internal fun ChatPrefsQaFlows.suggestNextMessage() {
    val empty = state { draft() }
    val take = hasTestTag("composer.suggestion.take")
    val words = "Compare the first two prints and explain how the paper changes the colors in each one."
    fun suggest(turn: String, row: Int) {
        wire.event("message.start", "turn_id" to turn)
        wire.history += obj("row_id" to row, "role" to "assistant", "content" to "The prints are ready.")
        wire.event("message.complete", "run_id" to turn, "row_id" to row, "text" to "The prints are ready.")
        wire.event("prompt.suggestion", "turn_id" to turn, "text" to "  $words ")
        waitState("turn completed") { chat?.nextPrompt?.turn == turn && chat?.nextPrompt?.text == words }
    }
    fun field() = tag("composer")
    fun accepted() {
        chat(draft = empty.copy(text = words))
        absent(take)
        assertEquals(TextRange(words.length), field().fetchSemanticsNode().config[SemanticsProperties.TextSelectionRange])
        wire.settled()
        field().performTextClearance()
        node(take)
    }

    suggest("first", 12)
    absent(take)
    settings()
    toggle(SUGGEST_NEXT_MESSAGE, SUGGEST_NEXT_TITLE, true)
    backToChat(empty)
    node(take and hasContentDescription("Use Suggestion")).assertIsDisplayed()
    val actions = field().fetchSemanticsNode().config[SemanticsActions.CustomActions]
    val use = actions.single { it.label == "Use Suggestion" }
    assertTrue(actions.any { it.label == "Dismiss Suggestion" })
    tap(take)
    accepted()
    field().performTextReplacement("Mine")
    absent(take)
    // A stale TalkBack action must not overwrite text entered after the offer appeared.
    assertFalse(ui.runOnIdle { use.action() })
    assertEquals("Mine", state { draft().text })
    field().performTextClearance()
    for (key in listOf(Key.Tab, Key.DirectionRight)) {
        node(take)
        field().performClick().assertIsFocused().performKeyInput { pressKey(key) }
        accepted()
    }
    field().performClick().performKeyInput { pressKey(Key.Escape) }
    absent(take)
    chat(draft = empty)
    suggest("second", 14)
    node(take)
    search(SUGGEST_NEXT_TITLE, "next prompt", SUGGEST_NEXT_MESSAGE)
    toggle(SUGGEST_NEXT_MESSAGE, SUGGEST_NEXT_TITLE, false)
    backToChat(empty)
    absent(take)
}

internal fun ChatPrefsQaFlows.composerLists() {
    val draft = write("  9) [x] Print 🚀")
    settings()
    toggle("returnSends", "Return sends a message", true)
    backToChat(draft)
    val field = tag("composer")
    field.performClick().performTextInputSelection(TextRange(draft.text.length))
    field.performKeyInput {
        keyDown(Key.ShiftLeft)
        pressKey(Key.Enter)
        keyUp(Key.ShiftLeft)
    }
    chat(draft = draft.copy(text = draft.text + "\n  10) [ ] "))
    field.performKeyInput {
        keyDown(Key.AltLeft)
        pressKey(Key.Enter)
        keyUp(Key.AltLeft)
    }
    chat(draft = draft.copy(text = draft.text + "\n"))
    wire.settled()
}
