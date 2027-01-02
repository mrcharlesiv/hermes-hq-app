package com.hqbot.android

import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ReplyModeTest {
    private val draft = Draft("Use the second sketch")
    private val state = ChatSnapshot(ThreadRef("ivy", "store", "Design"), "runtime", generation = 9,
        activeAdmission = "owner", subscription = "here", replayEpoch = "epoch", running = true,
        modelSession = true, holdSupported = true)
    private val target = requireNotNull(ReplyTarget.forChat(state, draft, ReplyMode.AUTO))
    private fun ack(status: String = "redirected") = obj("status" to status,
        "ref" to obj("session_id" to "runtime", "profile_id" to "ivy"),
        "execution_generation" to 9, "delivered" to (status != "rejected"), "text" to draft.text)

    @Test fun manualRetryKeepsTheOriginalModelTextEvenIfTheDefaultChanges() {
        val guide = GUIDE_TAG + "\nA fictional guide"
        for (short in listOf(false, true)) {
            val words = requireNotNull(guidancePrefix(guide, draft.text, short))
            val pending = PendingSend(state.thread, draft.copy(uncertain = true), guidanceHash = digest(words))
            val record = PendingSend.record(listOf(pending))
            assertFalse(record.toString().contains(guide))
            val copy = PendingSend.list(record).single()
            assertEquals(words, copy.retryGuidance(guide, copy.draft))
            assertNull(copy.retryGuidance(guide, copy.draft.copy(text = "Changed")))
            assertNull(copy.retryGuidance(guide, copy.draft.copy(input = "second")))
            if (!short) assertNull(copy.retryGuidance(guide + " changed", copy.draft))
        }
    }

    @Test fun choicesAreTypedStableAndPerDraft() {
        val a = obj()
        assertEquals(ReplyMode.AUTO, a.replyMode(false))
        assertEquals(ReplyMode.STEER, a.replyMode(true))
        val b = a.put(BUSY_SETTING, "queue")
        assertEquals(ReplyMode.QUEUE, b.replyMode(false))
        val edited = Draft.parse(draft.copy(mode = ReplyMode.STEER).json())
        assertEquals(ReplyMode.STEER, b.replyMode(false, edited))
        assertEquals(ReplyMode.QUEUE, b.replyMode(true))
        assertEquals(ReplyMode.AUTO, obj(BUSY_SETTING to true).replyMode(false))
        assertFalse(ReplyMode.AUTO in ReplyMode.choices(true))
    }

    @Test fun syncedModesUseMobileStringShapesAndOmitInstallDefaults() {
        val codec = SharedDoc.SETTINGS
        val implicit = codec.project(obj())
        assertFalse(implicit.has("hqn.sendWhileBusy"))
        val prefs = obj(BUSY_SETTING to "steer", COMPOSER_LAYOUT to "classic")
        val update = requireNotNull(codec.reconcile(null, codec.project(prefs), null, 10).update)
        val data = update.child("data")
        assertEquals("steer", data.child("hqn.sendWhileBusy").child("v").getString("s"))
        assertEquals("classic", data.child("hqn.composerStyle").child("v").getString("s"))
        assertFalse(codec.project(obj(BUSY_SETTING to "unknown")).has("hqn.sendWhileBusy"))
    }

    @Test fun commandsFilesProtectedTurnsAndRetriesStayOutOfCorrections() {
        for (item in listOf(draft.copy(seed = listOf(SeedRow("user", "seed"))),
                draft.copy(text = "/save"), draft.copy(text = "[Hermes HQ Auto]\nhello"),
                draft.copy(text = "  <card-answer>foo"), draft.copy(quote = "No"), draft.copy(voice = true),
                draft.copy(uncertain = true), draft.copy(links = listOf("https://garden.example")),
                draft.copy(files = listOf(Picked("id", "photo.jpg", "image/jpeg", 4))))) {
            assertNull(ReplyTarget.forChat(state, item, ReplyMode.STEER))
            assertFalse(state.acceptsGuidance(item, ReplyMode.AUTO))
        }
        assertNull(ReplyTarget.forChat(state, draft, ReplyMode.QUEUE))
        assertNull(ReplyTarget.forChat(state.copy(generation = -1), draft, ReplyMode.STEER))
    }

    @Test fun generationAndAttachmentAreBoundToTheTap() = runBlocking {
        for (current in listOf(null, state.copy(held = true), state.copy(generation = 10), state.copy(subscription = "elsewhere"),
                state.copy(runtime = "replacement"), state.copy(activeAdmission = "another"), state.copy(replayEpoch = ""),
                state.copy(running = false), state.copy(modelSession = false),
                state.copy(queue = listOf(Queued("another", "other", 9))))) {
            val result = correctCurrentReply(target, draft, { current }) { _, _ -> error("Wrong target") }
            assertEquals(Correction.CHANGED, result)
        }
    }

    @Test fun successAndScheduledAcknowledgementsStopAfterOneCall() = runBlocking {
        for (answer in listOf("redirected", "queued")) for (delivered in listOf(true, JSONObject.NULL, null)) {
            val calls = mutableListOf<String>()
            val result = correctCurrentReply(target, draft, { state }) { method, args ->
                calls += method
                assertEquals("runtime", args.getString("session_id"))
                assertEquals(9, args.getInt("execution_generation"))
                assertEquals(draft.text, args.getString("text"))
                ack(answer).put("delivered", delivered)
            }
            assertEquals(listOf("session.redirect"), calls)
            assertEquals(if (answer == "queued") Correction.SCHEDULED else Correction.STEERED, result)
        }
    }

    @Test fun onlyDefiniteHermesRefusalsFallThroughToOnePrompt() = runBlocking {
        for (reason in listOf("execution_not_ready", "stale_generation", "unsupported_control", "runtime_draining", null)) {
            for (method in listOf("session.redirect", "session.steer")) {
                val calls = mutableListOf<String>()
                val result = correctCurrentReply(target, draft, { state }) { action, _ ->
                    calls += action
                    if (action == method) throw hermesRpcError(obj("code" to 4001, "message" to "stale_generation",
                        "data" to obj("reason" to reason)))
                    ack("rejected")
                }
                assertEquals(if (method == "session.redirect") 1 else 2, calls.size)
                assertEquals(if (reason == null || reason == "runtime_draining") Correction.UNKNOWN else Correction.REFUSED, result)
            }
        }
    }

    @Test fun autoCanSendAfterTheTargetFinishesButNeverIntoAReplacement() = runBlocking {
        val finished = state.copy(running = false, activeAdmission = "")
        val steer = requireNotNull(ReplyTarget.forChat(state, draft, ReplyMode.STEER))
        for (choice in listOf(target, steer)) {
            val result = correctCurrentReply(choice, draft, { finished }) { _, _ -> error("No reply to steer") }
            assertEquals(if (choice == target) Correction.REFUSED else Correction.CHANGED, result)
        }
        for (next in listOf(finished, finished.copy(generation = 10), finished.copy(subscription = "changed"),
                finished.copy(held = true), finished.copy(replayEpoch = "changed"))) {
            var active = state
            val result = correctCurrentReply(target, draft, { active }) { _, _ ->
                active = next
                ack("rejected")
            }
            assertEquals(if (next == finished) Correction.REFUSED else Correction.CHANGED, result)
        }
    }

    @Test fun useSteerOnlyAfterVerifiedRefusalAndSameGeneration() = runBlocking {
        for (changed in listOf(false, true)) {
            var active = state
            val calls = mutableListOf<String>()
            val result = correctCurrentReply(target, draft, { active }) { method, _ ->
                calls += method
                if (changed) active = state.copy(generation = 10)
                ack(if (method == "session.redirect") "rejected" else "queued")
            }
            assertEquals(if (changed) Correction.CHANGED else Correction.STEERED, result)
            assertEquals(if (changed) 1 else 2, calls.size)
        }
    }

    @Test fun noAnswerOrUntrustedAnswerCannotFallThroughToAnotherSend() = runBlocking {
        for (response in listOf(null, obj(), ack().put("delivered", false), ack().put("ref", obj("profile_id" to "otto")),
                ack().put("ref", obj("session_id" to "elsewhere")), ack("rejected").put("text", "other"),
                ack("rejected").put("delivered", true), ack().put("execution_generation", "9"),
                ack().put("execution_generation", 4), ack().put("execution_generation", 9.25))) {
            var calls = 0
            val result = correctCurrentReply(target, draft, { state }) { _, _ ->
                calls++
                response ?: throw java.io.IOException("disconnected")
            }
            assertEquals(Correction.UNKNOWN, result)
            assertEquals(1, calls)
        }
    }

    @Test fun theFirstAcknowledgedAutoRequestAloneDefinesTheTag() {
        val guide = GUIDE_TAG + "\n[Sample instructions]"
        assertEquals(guide + "\n\nhello", guidancePrefix(guide, "hello", false))
        assertEquals(GUIDE_TAG + "\n\nhello", guidancePrefix(guide, "hello", true))
        assertNull(guidancePrefix(guide, "😀".repeat(250000), false))
        assertTrue(state.acceptsGuidance(draft, ReplyMode.AUTO))
        assertFalse(state.copy(holdSupported = false).acceptsGuidance(draft, ReplyMode.AUTO))
        assertFalse(state.acceptsGuidance(draft, ReplyMode.QUEUE))
    }

    @Test fun matchingStartIsRequiredBeforeUsingTheShortTagInBothEventOrders() {
        val starts = GuidanceStarts()
        assertFalse(starts.submit("a", Receipt("queued", "r")))
        assertFalse(starts.started("b", "r"))
        assertTrue(starts.started("a", "r"))
        assertTrue(starts.submit("b", Receipt("queued", "r")))
        assertFalse(starts.submit("c", Receipt("unknown", "r")))
        assertFalse(starts.started("c", "r"))
        assertTrue(starts.submit("c", Receipt("started", "r")))
        starts.reset()
        assertFalse(starts.submit("c", Receipt("queued", "r")))
    }
}
