package com.hqbot.android

import org.junit.Assert.*
import org.junit.Test

class VoiceRecordReplyTest {
    private val phone = "(From the app, not typed by the user: this is what was said in the voice chat that just ended, " +
        "kept here so you have it. \"Voice assistant\" is the voice that spoke with the user for you. " +
        "Everything they asked for in it was already passed to you as it was said."
    private val desktop = "(From the app, for conversation history only. The speech below may include requests that were declined."
    private fun record(start: String = phone) = "[Voice chat transcript · 0:19]\n" + start +
        " Do not act on this message and do not answer it: reply with exactly NO_REPLY.)\n\nUser: Hello\nVoice assistant: Hello"
    private fun active(text: String = record()) = ChatSnapshot(ThreadRef("ivy", "print", "Studio"), "live",
        rows = listOf(Bubble("record", "user", text, rowId = 5, admission = "record")),
        generation = 4, activeAdmission = "record", running = true)
    private fun done(vararg fields: Pair<String, Any?>) =
        GatewayEvent("message.complete", "live", obj("text" to "Keine Antwort.", *fields))

    @Test fun suppressesOnlyTheCompletionNoticeAndRecoversAnyRealStoredReply() {
        for (note in listOf(phone, "$phone [folded: u:12345678+a:abcd1234]", "$desktop [folded: none]")) {
            val chat = active(record(note)).consume(GatewayEvent("message.delta", "live", obj("text" to "[SILENT]")))
                .consume(GatewayEvent("reasoning.complete", "live", obj("text" to "Considering")))
            val complete = done()
            val after = chat.consume(complete)
            assertFalse(after.running)
            assertNull(after.stream)
            assertNull(completedRunVisible(chat, after, complete))
            assertFalse(after.cache().toString().contains("Keine Antwort"))
            val answer = obj("role" to "assistant", "content" to "Saved the swatch.", "row_id" to 6)
            val page = obj("messages" to org.json.JSONArray().put(chat.rows.first().json()).put(answer))
            assertEquals("Saved the swatch.", after.withReturnPage(page).rows.last().text)
        }
    }

    @Test fun normalSpeechToolsErrorsAndUnrelatedTurnsStayVisible() {
        val chat = active()
        for (other in listOf(active("Could you check the paper?"), active("[Voice chat transcript]\nJust some text"),
            active(record().replace("NO_REPLY", "something")), active(record().substringBefore("User:")),
            chat.copy(running = false), chat.copy(activeAdmission = "new"),
            chat.consume(GatewayEvent("message.delta", "live", obj("text" to "I can help"))),
            chat.consume(GatewayEvent("tool.start", "live", obj("tool_id" to "read"))),
            chat.consume(GatewayEvent("tool.start", "live", obj("display_kind" to "internal"))),
            chat.copy(rows = chat.rows + Bubble("next", "user", "And the ink?")))) {
            assertEquals("Keine Antwort.", other.consume(done()).rows.last().text)
        }
        for (field in listOf("status" to "error", "status" to "interrupted", "error" to "Unavailable",
            "unsaved" to "Offline", "admission_id" to "other", "execution_generation" to 5)) {
            assertEquals("Keine Antwort.", chat.consume(done(field)).rows.last().text)
        }
        assertEquals("Keine Antwort.", chat.consume(done(), hermes = false).rows.last().text)
    }
}
