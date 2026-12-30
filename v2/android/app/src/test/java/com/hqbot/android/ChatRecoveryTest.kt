package com.hqbot.android

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.test.runTest
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ChatRecoveryTest {
    private val ref = ThreadRef("ivy", "gallery", "Prints")
    private val old = Bubble("7", "assistant", "Ready.", rowId = 7)
    private val local = Bubble("send", "user", "Check the ink", inputId = "hq-send", admission = "ink",
        rowId = 8, quote = "Blue")
    private val idle = ChatSnapshot(ref, "live", listOf(old), generation = 3, sequence = 9, older = 100,
        subscription = "viewer", replayEpoch = "day")
    private val running = idle.copy(rows = listOf(old, local), running = true, activeAdmission = "ink",
        queue = listOf(Queued("next", "Then the paper", 3)), held = true)
        .consume(GatewayEvent("message.delta", "live", obj("run_id" to "run", "text" to "Checking")))
    private fun prompt() = obj("role" to "user", "content" to local.text, "row_id" to 8, "submission_id" to "hq-send")
    private fun answer() = obj("role" to "assistant", "content" to "Enough for ten prints.",
        "finish_reason" to "stop", "row_id" to 11)
    private fun page(vararg rows: JSONObject) = obj("profile" to ref.profile, "session_id" to ref.sid,
        "messages" to JSONArray(rows.toList()))
    private fun frame(type: String, seq: Long, vararg params: Pair<String, Any?>) =
        GatewayEvent(type, "live", obj(*params), seq, replayed = true)

    @Test fun idleReturnInsertsTheMissingTurnAheadOfLocalMessagesWithoutResolvingDelivery() {
        val pending = local.copy(key = "later", rowId = null, inputId = "hq-later", admission = "")
        val active = idle.copy(rows = listOf(old, pending))
        val stored = page(old.json(), prompt(), answer())
        val fresh = active.withReturnPage(stored)
        assertEquals(listOf("7", "8", "11", "later"), fresh.rows.map { it.key })
        assertSame(old, fresh.rows.first())
        assertSame(pending, fresh.rows.last())
        assertEquals(102, fresh.older)
        assertEquals(idle.sequence, fresh.sequence)
        assertSame(fresh, fresh.withReturnPage(stored))
        val resumed = idle.copy(subscription = "new", sequence = 12)
        val merged = resumed.afterReconnect(fresh)
        assertEquals(fresh.rows, merged.rows)
        assertEquals("new", merged.subscription)
        assertEquals(12L, merged.sequence)
        val draft = Draft("Check the ink", quote = "Blue", input = "later", uncertain = true)
        // Only the wire snapshot can confirm delivery. A local echo is still visible in the merged transcript.
        assertTrue(PendingSend(ref, draft).matches(merged))
        assertFalse(PendingSend(ref, draft).matches(resumed))
        assertEquals(draft, Draft.parse(draft.json()))
    }

    @Test fun onlyACompletedStoredAnswerToThisPromptCanReplaceTheLiveRow() {
        val checking = obj("role" to "assistant", "content" to "Checking", "finish_reason" to "tool_calls",
            "tool_calls" to JSONArray().put(obj("id" to "read")), "row_id" to 9)
        val step = obj("role" to "tool", "content" to "Full", "row_id" to 10)
        val fresh = running.withReturnPage(page(prompt(), checking, step, answer()))
        assertEquals(listOf("Ready.", local.text, "Checking", "Full", "Enough for ten prints."), fresh.rows.map { it.text })
        assertEquals(local, fresh.rows[1])
        assertEquals(running.queue, fresh.queue)
        assertTrue(fresh.held)
        assertFalse(fresh.running)
        assertTrue(fresh.rows.none { it.partial })
        assertNull(fresh.stream)
        assertEquals("", fresh.activeAdmission)
        val cached = cachedSnapshot(fresh.cache())!!
        assertEquals(fresh.rows.map { it.text }, cached.rows.map { it.text })
        assertEquals("Blue", cached.rows[1].quote)
        for (last in listOf(checking, step, answer().also { it.remove("finish_reason") },
            answer().put("tool_calls", JSONArray().put(obj("id" to "more"))), answer().put("partial", true),
            answer().put("phase", "commentary"), answer().put("content", "[SILENT]"),
            answer().put("display_content", ""), answer().put("display_kind", "hidden"))) {
            assertSame(running, running.withReturnPage(page(prompt(), last)))
        }
        val noReason = answer().also { it.remove("finish_reason") }
        assertFalse(running.withReturnPage(page(prompt(), noReason), confirmedIdle = true).running)
    }

    @Test fun legacyPromptsRequireANewerUnambiguousStoredMatch() {
        val legacy = running.copy(rows = listOf(old, local.copy(rowId = null), running.rows.last()))
        val stored = prompt().also { it.remove("submission_id") }
        assertFalse(legacy.withReturnPage(page(stored, answer())).running)
        assertSame(legacy, legacy.withReturnPage(page(stored.put("row_id", 5), answer())))
        assertSame(legacy, legacy.withReturnPage(page(prompt().put("row_id", 8), stored.put("row_id", 9), answer())))
    }

    @Test fun staleAnswersConflictingIdentitiesAndOtherScopesCannotSettleALiveTurn() {
        for (bad in listOf(page(prompt().put("row_id", 6), answer()),
            page(prompt().put("submission_id", "hq-elsewhere"), answer()),
            page(prompt().put("admission_id", "another"), answer()),
            page(prompt(), prompt().put("row_id", 9).put("submission_id", "new"), answer()),
            page(prompt(), answer().put("execution_generation", 4)), page(prompt(), answer().put("admission_id", "later")),
            page(prompt(), answer().put("profile_name", "otto")), page(prompt(), answer()).put("profile", "otto"),
            page(prompt(), answer()).put("session_id", "other"), page(prompt(), answer()).put("stored_session_id", "other"),
            page(prompt(), answer()).put("display_messages", JSONArray()), page(answer()))) {
            assertSame(running, running.withReturnPage(bad))
        }
        val changed = idle.copy(thread = ref.copy(profile = "wren"))
        assertSame(changed, changed.afterReconnect(running))
        val pending = running.copy(rows = listOf(old, local.copy(partial = true)))
        assertSame(pending, pending.withReturnPage(page(prompt(), answer())))
    }

    @Test fun disconnectRetainsTheLiveBubbleUntilItsOwnStoredReplyAndReplayCannotDuplicateIt() {
        val detached = running.copy(runtime = "", detachedRuntime = running.runtime, running = false)
        val incomplete = page(prompt(), answer().put("finish_reason", "tool_calls"))
        assertSame(detached, detached.withReturnPage(incomplete))
        val resumed = running.copy(rows = listOf(old, local), stream = null, subscription = "rebound")
        assertEquals(running.stream, resumed.afterReconnect(detached).stream)
        val returned = detached.withReturnPage(page(prompt(), answer()))
        assertNull(returned.stream)
        val ready = idle.copy(rows = listOf(old, local)).afterReconnect(returned)
        val delta = ready.consume(frame("message.delta", 10, "text" to "prints."))
        val end = delta.consume(frame("message.complete", 11, "text" to "Enough for ten prints.",
            "final_assistant_row_id" to 11))
        assertEquals(ready.copy(sequence = 11), end)
        assertEquals(1, end.rows.count { it.rowId == 11L })
        val next = end.consume(GatewayEvent("message.start", "live", obj("run_id" to "second"), 12))
            .consume(GatewayEvent("message.delta", "live", obj("run_id" to "second", "text" to "New answer"), 13))
        assertTrue(next.running)
        assertEquals("New answer", next.rows.last().text)
        assertEquals(next.copy(sequence = 14), next.consume(frame("message.complete", 14,
            "final_assistant_row_id" to 11, "text" to "Enough for ten prints.")))
        assertFalse(next.consume(GatewayEvent("message.complete", "live", obj("run_id" to "second"), 15)).running)
    }

    @Test fun quietChecksTheRightBotAndRuntimeAndOnlyResumesAnUnlistedSession() = runTest {
        for (status in listOf("starting", "waiting", "working", "streaming", "running", "idle")) {
            val ended = running.quietTurnEnded { method, params ->
                assertEquals("session.active_list", method)
                assertEquals("ivy", params.text("profile"))
                obj("sessions" to JSONArray().put(obj("session_id" to "live", "status" to status, "running" to false)))
            }
            assertEquals(status == "idle", ended)
        }
        for (busy in listOf(true, false)) {
            val calls = mutableListOf<String>()
            val ended = running.quietTurnEnded { method, params ->
                calls += method
                assertEquals("ivy", params.text("profile"))
                if (method == "session.active_list") obj("sessions" to JSONArray().put(obj("id" to "other")))
                else {
                    assertEquals("gallery", params.text("session_id"))
                    assertTrue(params.optBoolean("omit_messages"))
                    obj("session_id" to "live", "stored_session_id" to "gallery", "running" to busy)
                }
            }
            assertEquals(listOf("session.active_list", "session.resume"), calls)
            assertEquals(!busy, ended)
        }
    }

    @Test fun unlistedTurnsWaitThroughLostRepliesAndRefuseForeignOrAmbiguousSnapshots() = runTest {
        suspend fun unlisted(answer: suspend () -> JSONObject) = running.quietTurnEnded { method, _ ->
            if (method == "session.active_list") obj("sessions" to JSONArray()) else answer()
        }
        fun resumed() = obj("session_id" to "live", "stored_session_id" to ref.sid, "running" to false)
        assertFalse(running.quietTurnEnded { _, _ -> delay(16_000); obj() })
        assertFalse(unlisted { delay(16_000); resumed() })
        assertFalse(unlisted { throw GatewayError() })
        assertFalse(unlisted { throw statusError(401) })
        assertTrue(unlisted { throw statusError(4007) })
        for (other in listOf(resumed().put("profile", "wren"), resumed().put("session_id", "other"),
            resumed().put("stored_session_id", "other"), resumed().put("execution_generation", 7),
            resumed().put("inflight", obj("assistant" to "Working")), resumed().also { it.remove("running") }))
            assertFalse(unlisted { other })
        assertTrue(running.quietTurnEnded(readOnly = true) { method, params ->
            assertEquals("session.resume", method)
            assertTrue(GatewayReads.permits(method, params))
            resumed()
        })
        try {
            unlisted { throw CancellationException("Left this chat") }
            fail("A cancelled probe must stop")
        } catch (_: CancellationException) { }
    }
}
