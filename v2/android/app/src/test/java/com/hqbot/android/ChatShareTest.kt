package com.hqbot.android

import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.junit.Assert.*
import org.junit.Test

class ChatShareTest {
    private val saved = ThreadRef("default", "proof", "  New cover  ")
    private val first = Bubble("u", "user", "Choose a cover.")
    private val last = Bubble("a", "assistant", " <think>blue</think> Use lime.\n\n\n\nOr indigo. ")
    private val snapshot = ChatSnapshot(saved, "live", listOf(last), older = 13)

    @Test fun sharingPagesDeduplicatesTheBoundaryAndKeepsIPhoneSpacing() = runBlocking {
        val offsets = mutableListOf<Int>()
        val result = chatShareText(snapshot, "  Ivy  ") { offset ->
            offsets += offset
            if (offset == 13) listOf(first, last) to 45 else listOf(Bubble("older", "assistant", "Welcome.")) to null
        }
        assertEquals(listOf(13, 45), offsets)
        assertEquals("New cover\n\nIvy:\nWelcome.\n\nYou:\nChoose a cover.\n\nIvy:\nUse lime.\n\nOr indigo.\n", result)
        assertEquals(13, snapshot.older)
    }

    @Test fun allNonConversationContentIsExcludedRegardlessOfToolPreferences() = runBlocking {
        val rows = listOf(first, last.copy(partial = true), last.copy(decisionOnly = true),
            last.copy(commentary = true), last.copy(failed = true),
            Bubble("private", "reasoning", "not visible"), Bubble("meta", "system", "notice"),
            Bubble("call", "tool", "output"), last.copy(text = "<analysis>hidden</analysis>"))
        val result = chatShareText(snapshot.copy(rows = rows, older = null), "") { error("unexpected fetch") }
        assertEquals("New cover\n\nYou:\nChoose a cover.\n", result)
    }

    @Test fun malformedOrUnavailablePagesNeverReturnAPartialTranscript() {
        assertThrows(GatewayError::class.java) {
            runBlocking { chatShareText(snapshot, "Maple") { listOf(first) to it } }
        }
        assertThrows(GatewayError::class.java) {
            runBlocking { chatShareText(snapshot, "Maple") { throw statusError(409) } }
        }
        assertThrows(GatewayError::class.java) {
            runBlocking { chatShareText(snapshot.copy(rows = emptyList(), older = null), "Maple") { error("page") } }
        }
    }

    @Test fun localPositionsOnTwoPagesAreNotTheSameMessage() = runBlocking {
        val result = chatShareText(snapshot.copy(rows = listOf(first.copy(key = "user-0"))), "Ivy") {
            listOf(first.copy(key = "user-0")) to null
        }
        assertEquals("New cover\n\nYou:\nChoose a cover.\n\nYou:\nChoose a cover.\n", result)
    }

    @Test fun mixedPagesKeepRepeatedTextLiteralIdsAndTheCurrentBoundary() = runBlocking {
        fun page(offset: Int, vararg rows: Pair<String?, String>) = Bubble.history(obj("messages" to
            JSONArray(rows.map { (id, text) -> obj("role" to "user", "id" to id, "content" to text) })),
            pageOffset = offset)
        val current = page(0, "user-0" to "Boundary", null to "Again", "a" to "New", "a" to "Another")
        val old = page(4, null to "Again", "a" to "Old", "user-0" to "Boundary")
        val merged = historyPrefix(old, current) + current
        assertEquals(listOf("Again", "Old", "Boundary", "Again", "New", "Another"), merged.map(Bubble::text))
        assertSame(current.first(), merged[2])
        assertEquals("user-0", merged[2].storedKey)
        assertNull(merged.first().storedKey)
        val restored = requireNotNull(cachedSnapshot(snapshot.copy(rows = merged).cache()))
        assertEquals(merged.map(Bubble::key), restored.rows.map(Bubble::key))
        assertEquals(merged.map(Bubble::storedKey), restored.rows.map(Bubble::storedKey))
        val before = chatShareText(snapshot.copy(rows = current), "Ivy") { old to null }
        val after = chatShareText(snapshot.copy(rows = merged, older = null), "Ivy") { error("unexpected fetch") }
        assertEquals(before, after)
        assertEquals(merged.map(Bubble::text), after.split("You:\n").drop(1).map(String::trim))
        assertEquals(old, historyPrefix(old, page(0, "user-0" to "Changed")))
    }
}
