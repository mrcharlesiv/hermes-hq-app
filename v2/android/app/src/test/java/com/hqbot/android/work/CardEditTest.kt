package com.hqbot.android.work

import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class CardEditTest {
    private val card = obj("id" to "k7", "status" to "triage", "title" to "Studio", "body" to "Hang the prints", "priority" to 1)

    @Test fun onlyChangedFieldsMakeAnEditorDirty() {
        val fresh = CardEdit("paper", CardForm("Captured title"), CardCapture("Captured title"), null)
        assertFalse(fresh.dirty)
        fresh.draft = fresh.draft.copy(body = "Two sheets")
        assertTrue(fresh.dirty)
        val existing = CardEdit("paper", CardForm.read(card), null, card)
        assertFalse(existing.dirty)
        existing.draft = existing.draft.copy(title = "Gallery")
        assertTrue(existing.dirty)
        assertFalse("$existing".contains("Gallery"))
    }

    @Test fun aKeptEditStillFindsAChangeMadeElsewhereAndWritesNothing() {
        val api = RecordingApi()
        val board = BoardRepository(WorkClient(api))
        val edit = CardEdit("paper", CardForm.read(card), null, card)
        edit.draft = edit.draft.copy(title = "Gallery")
        api.respond = { obj("task" to card.copyJson().put("body", "Frame the prints")) }
        runBlocking { expectFailure<WorkConflict> { board.patch("paper", edit.base!!, obj("title" to edit.draft.title)) } }
        assertTrue(api.calls.isNotEmpty() && api.calls.all { it.method == "GET" })
        assertEquals("Gallery", edit.draft.title)
    }
}
