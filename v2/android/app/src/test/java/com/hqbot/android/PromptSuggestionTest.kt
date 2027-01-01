package com.hqbot.android

import com.hqbot.android.suggestions.StudioApi
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class PromptSuggestionTest {
    private val ref = ThreadRef("otto", "stored", "Studio")
    private val enabled = obj(SUGGEST_NEXT_MESSAGE to true)
    private val words = "Compare the two prints"
    private fun chat(api: HqApi? = StudioApi()) = snapshot(ref, obj("session_id" to "live",
        "stored_session_id" to ref.sid, "subscription_id" to "sub", "execution_generation" to 3,
        "replay_epoch" to "epoch"), api)
    private fun start(turn: Any? = "a") = GatewayEvent("message.start", "live", obj("turn_id" to turn))
    private fun done(row: Int = 8) = GatewayEvent("message.complete", "live",
        obj("run_id" to "run-$row", "text" to "Two prints are ready.", "row_id" to row))
    private fun idea(turn: Any? = "a", text: Any? = "  $words\n") =
        GatewayEvent("prompt.suggestion", "live", obj("turn_id" to turn, "text" to text))
    private fun ready() = chat().consume(start()).consume(done()).consume(idea())
    private fun ChatSnapshot.offered() = offeredPrompt(enabled, Draft())?.text

    @Test fun requiresTheLatestCompletedTurnAndOnlyUsesTheGatewayText() {
        val pending = chat().consume(start())
        assertNull(pending.consume(idea()).consume(done()).offered())
        assertNull(chat().consume(done()).consume(idea()).offered())
        for (id in listOf(null, "", " ", 12)) {
            assertNull(chat().consume(start(id)).consume(done()).consume(idea(id)).offered())
        }
        val finished = pending.consume(done())
        for (bad in listOf(idea("b"), idea(7), idea(text = 7), idea(text = " \n"), idea(text = null))) {
            assertNull(finished.consume(bad).offered())
        }
        val offered = finished.consume(idea())
        assertEquals(words, offered.offered())
        assertSame(finished.rows, offered.rows)
        assertNull(offered.consume(start("b")).consume(done(10)).consume(idea()).offered())
        assertNull(offered.consume(start(null)).offered())
        assertEquals(words, offered.consume(GatewayEvent("turn.complete", "live", obj())).offered())
        assertNull(offered.consume(GatewayEvent("turn.error", "live", obj())).offered())
        assertNull(offered.consume(start("b")).consume(GatewayEvent("message.complete", "live", obj()))
            .consume(idea("b")).offered())
        assertNull(pending.consume(done().also { it.payload.put("turn_id", "older") }).consume(idea()).offered())
        assertEquals("Next", offered.copy(nextPrompt = null).consume(start("b")).consume(done(10))
            .consume(idea("b", "Next")).offered())
    }

    @Test fun rejectsOtherScopesReplaysAndPrivateOrMalformedFrames() {
        val finished = chat().consume(start()).consume(done().copy(sequence = 8))
        for (event in listOf(idea().copy(session = "elsewhere"), idea().copy(session = "stored"),
            idea().copy(sequence = 8, replayed = true))) assertNull(finished.consume(event).offered())
        for ((key, value) in listOf("execution_generation" to 2, "execution_generation" to 4,
            "execution_generation" to "invalid",
            "subscription_id" to "other", "replay_epoch" to "old", "stored_session_id" to "other",
            "profile_name" to "ivy", "account_id" to "another", "profile_id" to 7,
            "display_kind" to "hidden", "display_content" to "", "model_only" to true)) {
            assertNull(key, finished.consume(idea().also { it.payload.put(key, value) }).offered())
        }
        for (api in listOf(null, StudioApi(demo = true), StudioApi(profile = "ivy"))) {
            assertNull(chat(api).consume(start()).consume(done()).consume(idea()).offered())
        }
        val next = finished.consume(idea().copy(sequence = 9))
        assertEquals(9L, next.sequence)
        assertEquals(words, next.consume(idea(text = "Older").copy(sequence = 8)).offered())
        assertNull(next.consume(GatewayEvent("session.info", "live", obj("execution_generation" to 4))).offered())
    }

    @Test fun unavailableWhileBusyBlockedOrEditing() {
        val ready = ready()
        assertNull(ready.offeredPrompt(obj(), Draft()))
        assertNull(ready.offeredPrompt(obj(SUGGEST_NEXT_MESSAGE to "true"), Draft()))
        for (draft in listOf(Draft(" "), Draft(quote = "Reference"), Draft(links = listOf("https://example.com")),
            Draft(files = listOf(Picked("file", "proof.txt", "text/plain", 20))), Draft(recording = DraftMemo("memo")),
            Draft(uncertain = true), Draft(voice = true))) assertNull(ready.offeredPrompt(enabled, draft))
        val question = Question("q", "approval", "live", 3, "Allow?", "", emptyList(), "")
        for (state in listOf(ready.copy(running = true), ready.copy(held = true), ready.copy(runtime = ""),
            ready.copy(queue = listOf(Queued("pending", "Next", 3))), ready.copy(questions = listOf(question)),
            ready.copy(thread = ref.copy(archived = true)), ready.copy(thread = ref.copy(protected = true)),
            ready.copy(thread = ref.copy(profile = "ivy")), ready.copy(activeAdmission = "pending"))) {
            assertNull(state.offered())
        }
        assertEquals(words, ready.offered())
    }

    @Test fun reloadKeepsTheSameReplyButNeverRebindsToANewerOne() {
        val before = ready()
        val reply = before.rows.last().copy(key = "stored-8")
        val restored = chat().copy(rows = listOf(reply)).keepPromptFrom(before)
        assertEquals(words, restored.offered())
        val question = Bubble("9", "user", "Try again")
        val again = reply.copy(key = "stored-10", rowId = 10)
        for (changed in listOf(restored.copy(rows = emptyList()), restored.copy(rows = listOf(reply, question)),
            restored.copy(rows = listOf(reply, question, again)), restored.copy(runtime = "other"),
            restored.copy(subscription = "other"), restored.copy(replayEpoch = "new"), restored.copy(generation = 4))) {
            assertNull(changed.offered())
            assertNull(changed.copy(nextPrompt = null).keepPromptFrom(before).offered())
        }
        val renumbered = chat().copy(rows = listOf(reply.copy(rowId = null)))
        assertEquals(words, renumbered.keepPromptFrom(before).offered())
        assertNull(renumbered.copy(rows = listOf(question, reply.copy(rowId = null))).keepPromptFrom(before).offered())
        assertNull(chat(StudioApi(accountId = "other")).copy(rows = listOf(reply)).keepPromptFrom(before).offered())
        assertFalse(before.cache().toString().contains(words))
        assertNull(cachedSnapshot(before.cache())!!.nextPrompt)
        assertFalse(before.nextPrompt.toString().contains(words))
    }

    @Test fun searchAndSyncShareOnlyTheHermesChatSwitch() {
        for (engine in Engine.entries) {
            val hits = searchControls("next prompt", Directory.shown(engine, obj()), engine)
            if (engine == Engine.HERMES) {
                assertEquals("chat", hits.single().page)
                assertEquals(SUGGEST_NEXT_MESSAGE, hits.single().key)
            } else assertTrue(hits.isEmpty())
        }
        val codec = SharedDoc.SETTINGS
        assertTrue(SUGGEST_NEXT_MESSAGE in codec.localKeys)
        assertFalse(codec.project(obj()).has("hqn.suggestNextMessage"))
        val prefs = obj(SUGGEST_NEXT_MESSAGE to true, "prompt" to words, "draft" to words)
        val wire = codec.reconcile(null, codec.project(prefs), null, 12).update!!
        assertTrue(wire.child("data").child("hqn.suggestNextMessage").child("v").getBoolean("b"))
        assertFalse(wire.toString().contains(words))
        val peer = JSONObject()
        codec.adopt(peer, codec.reconcile(null, obj(), wire, 30).value)
        assertTrue(peer.getBoolean(SUGGEST_NEXT_MESSAGE))
        assertTrue(restorePreferences(exportPreferences(prefs)).getBoolean(SUGGEST_NEXT_MESSAGE))
        assertFalse(exportPreferences(prefs).toString().contains(words))
    }
}
