package com.hqbot.android

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ApprovalReviewTest {
    private val thread = ThreadRef("ivy", "stored", "Studio")
    private val chat = ChatSnapshot(thread, "live", generation = 4)
    private fun approval() = obj("kind" to "approval", "execution_generation" to 4,
        "prompt_id" to "prompt", "request_id" to "server", "description" to "Review two routines",
        "choices" to JSONArray(listOf("once", "deny")))
    private fun routine(name: String = "Sort pencils") = approval().put("approval_kind", "schedule")
        .put("jobs", JSONArray(listOf(obj("index" to 1, "name" to name),
            obj("index" to 3, "name" to "Send postcards", "summary" to "Friday"))))
    private fun state(row: JSONObject = routine()) = obj("session_id" to "live", "stored_session_id" to "stored",
        "profile" to "ivy", "subscription_id" to "sub", "execution_generation" to 4, "prompts" to JSONArray().put(row))

    @Test fun retiringTheServerRequestLeavesOtherApprovalsAndClarificationsOpen() {
        val other = approval().put("prompt_id", "other").put("request_id", "second")
        val question = approval().put("kind", "clarify").put("question", "Which day?")
        val both = chat.consume(GatewayEvent("approval.request", "live", approval(), 1, "rpc"))
            .consume(GatewayEvent("approval.request", "live", other, 2))
            .consume(GatewayEvent("clarify.request", "live", question, 3))
        assertEquals(3, both.questions.size)
        val first = both.questions.first()
        assertEquals("rpc", first.rpcId)
        val alert = AlertTarget("studio", thread.profile, thread.sid, timeNow(), "token", AlertKind.APPROVAL,
            first.id, first.proof())
        assertEquals(first, alert.question(both, timeNow()))
        fun end(field: String, id: String, session: String = "live", generation: Int = 4,
                name: String = "approval.settled") = GatewayEvent(name, session,
            obj(field to id, "execution_generation" to generation), 4)
        for (ignored in listOf(end("id", "rpc"), end("prompt_id", "prompt", generation = 3),
            end("request_id", "server", session = "another"))) {
            assertEquals(both.questions, both.consume(ignored).questions)
        }
        for (event in listOf(end("prompt_id", "prompt"), end("prompt_id", "server"), end("request_id", "server"),
            end("request_id", "server", name = "approval.resolved"))) {
            val next = both.consume(event)
            assertEquals(4L, next.sequence)
            assertEquals(both.questions.drop(1), next.questions)
            assertNull(alert.question(next, timeNow()))
            assertEquals(next.questions, next.consume(event.copy(sequence = 5)).questions)
        }
    }

    @Test fun bothFormatsRequireAnExplicitCurrentSelectionAndDenyOmitsIt() {
        val active = snapshot(thread, state())
        val question = active.questions.single()
        val jobs = requireNotNull(question.review).jobs
        assertEquals(listOf("Sort pencils", "Send postcards"), jobs.map { it.name })
        assertEquals("Friday", jobs.last().summary)
        val sidecar = requireNotNull(Question.parse(routine(), "live", "approval", "rpc"))
        for (include in listOf(emptySet(), setOf(0), setOf(2), setOf(1, 7))) {
            assertThrows(GatewayError::class.java) { verifiedAnswer(active, question, "once", state(), include) }
            assertThrows(GatewayError::class.java) { sidecarAnswer(sidecar, "once", include = include) }
        }
        assertEquals("[3]", verifiedAnswer(active, question, "once", state(), setOf(3)).getJSONArray("include").toString())
        assertEquals("[1,3]", sidecarAnswer(sidecar, "once", include = setOf(3, 1)).getJSONArray("include").toString())
        assertFalse(verifiedAnswer(active, question, "deny", state()).has("include"))
        assertFalse(sidecarAnswer(sidecar, "deny").has("include"))
        assertThrows(GatewayError::class.java) { sidecarAnswer(sidecar, "deny", include = setOf(1)) }
    }

    @Test fun aReplacedRpcCannotStillAllowTheOldSelection() {
        val original = chat.consume(GatewayEvent("approval.request", "live", routine(), 1, "rpc"))
        val other = approval().put("prompt_id", "other").put("request_id", "second")
        val both = original.consume(GatewayEvent("approval.request", "live", other, 2, "other-rpc"))
        val old = original.questions.single()
        val changed = routine("New work").put("prompt_id", "updated")
        val replaced = both.consume(GatewayEvent("approval.request", "live", changed, 3, "rpc"))
        assertFalse(old in replaced.questions)
        assertEquals(listOf("other", "updated"), replaced.questions.map { it.id })
        val unreadable = obj("prompt_id" to "prompt", "execution_generation" to 4, "request_id" to "")
        val discarded = both.consume(GatewayEvent("approval.request", "live", unreadable, 3, "rpc"))
        assertEquals(listOf("other"), discarded.questions.map { it.id })
        val canonical = chat.consume(GatewayEvent("approval.request", "live", routine(), 1))
        assertTrue(canonical.consume(GatewayEvent("approval.request", "live", unreadable, 2)).questions.isEmpty())
    }

    @Test fun anyChangeToWhatWasReviewedRequiresAFreshDecision() {
        val active = snapshot(thread, state())
        val q = active.questions.single()
        for (changed in listOf(
            routine("Wash brushes"), routine().put("why", "End of shift"), routine().put("title", "New work"),
            routine().put("runs_on", "device"), routine().put("approval_kind", "schedule_edit"),
            routine().put("boundary", obj("availability" to "unavailable")),
            routine().put("effect", obj("action" to "draft", "recipients" to JSONArray(listOf("a@example.com")))),
            routine().put("file_diff", obj("path" to "sample.txt", "diff" to "+Text")),
            routine().put("edit_changes", JSONArray().put(JSONArray(listOf("sample.txt", "A", "B"))))
        )) {
            val current = state(changed)
            assertNotEquals(q.context, snapshot(thread, current).questions.single().context)
            assertThrows(GatewayError::class.java) { verifiedAnswer(active, q, "once", current, setOf(1)) }
        }
    }

    @Test fun incompleteUnknownOrClippedDetailsCanNeverBeAllowed() {
        val titleOnly = approval().put("title", "Schedule?").put("approval_kind", "schedule")
            .also { it.remove("description") }
        val duplicate = routine().apply { getJSONArray("jobs").getJSONObject(1).put("index", 1) }
        val fractional = routine().apply { getJSONArray("jobs").getJSONObject(0).put("index", 1.2) }
        for (row in listOf(titleOnly, duplicate, fractional, routine("a".repeat(401)),
            routine().put("jobs", "invalid"), approval().put("approval_kind", "unknown"),
            approval().put("effect", obj("action" to "send")), approval().put("file_diff",
                obj("path" to "sample.txt", "diff" to "+Text", "partial" to true)))) {
            val q = requireNotNull(Question.parse(row, "live", "approval", "rpc"))
            assertEquals(listOf("deny"), q.choices)
            assertTrue(q.explanation.contains("gateway"))
            assertThrows(GatewayError::class.java) { sidecarAnswer(q, "once") }
            assertEquals("deny", sidecarAnswer(q, "deny").text("choice"))
        }
        val spend = approval().put("approval_kind", "spend").put("description", "Spend one sample credit")
        val offered = requireNotNull(Question.parse(spend, "live"))
        assertTrue("once" in offered.choices)
        assertTrue(offered.explanation.contains("one sample credit"))
        spend.remove("choices")
        assertTrue(requireNotNull(Question.parse(spend, "live")).readOnly)
        val missingId = approval().also { it.remove("prompt_id"); it.remove("request_id") }
        assertNull(Question.parse(missingId, "live"))
        assertTrue(requireNotNull(Question.parse(missingId, "live", "approval", "rpc")).readOnly)
    }
}
