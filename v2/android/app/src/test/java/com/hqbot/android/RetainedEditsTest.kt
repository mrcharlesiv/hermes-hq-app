package com.hqbot.android

import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import kotlinx.coroutines.test.runTest
import org.junit.Assert.*
import org.junit.Test

class RetainedEditsTest {
    private fun note(account: String, profile: String) = NoteEdit(
        Star("memory:$profile", "Paper", "Memory", true, 0, false),
        LearningEntry("memory:$profile", "Use white paper", true, true, account, profile))

    private fun message(profile: String): Pair<String, MessageEdit> {
        val ref = ThreadRef(profile, "chat", "Color")
        val rows = listOf(Bubble("7", "user", "First?", rowId = 7), Bubble("8", "assistant", "First.", rowId = 8))
        val chat = ChatSnapshot(ref, "rt", rows, generation = 2, revision = 4)
        return ref.key to MessageEdit(TurnPlan.from(chat, rows[0], RevisionKind.EDIT, RevisionProtocol.CANONICAL)!!)
    }

    @Test fun fieldsKeepTheCursorWhileTheFormOwnsTheWords() {
        val cursors = FieldCursors()
        var text = "Oak"
        cursors.update("Note", text, TextFieldValue("Oak frame", TextRange(3))) { text = it }
        assertEquals("Oak frame", text)
        assertEquals(TextRange(3), cursors.value("Note", text).selection)
        var changes = 0
        cursors.update("Note", text, TextFieldValue("Oak frame", TextRange(1, 4))) { changes++ }
        assertEquals(0, changes)
        assertEquals(TextRange(1, 4), cursors.value("Note", text).selection)
        // The form can replace or refuse the words. The field always shows the form's copy.
        assertEquals("Ash", cursors.value("Note", "Ash").text)
        assertEquals("", cursors.value("Title", "").text)
    }

    @Test fun aNoteDraftOpensOnlyForItsOwnAccountAndBot() = runTest {
        val sample = SampleWorkspace()
        val ivy = DemoGateway("ivy", sample, this) {}
        val otto = DemoGateway("default", sample, this) {}
        val edits = RetainedEdits()
        val draft = note(ivy.accountId, "ivy")
        edits.note = draft
        assertSame(draft, edits.noteFor(ivy))
        assertNull(edits.noteFor(otto))
        edits.note = note("another-account", "ivy")
        assertNull(edits.noteFor(ivy))
    }

    @Test fun aNoteChangedElsewhereRefusesTheKeptDraft() = runTest {
        val ivy = DemoGateway("ivy", SampleWorkspace(), this) {}
        val star = learningHistory(ivy.rpc("learning.frames")).stars.first()
        val draft = NoteEdit(star, ivy.learningEntry(star, true))
        draft.text = "My unsaved note"
        ivy.changeLearningNote(star, ivy.learningEntry(star, true), "A newer fictional note") { true }
        assertTrue(runCatching { ivy.changeLearningNote(star, draft.entry, draft.text) { true } }.isFailure)
        assertEquals("My unsaved note", draft.text)
        val latest = learningHistory(ivy.rpc("learning.frames")).stars.first()
        assertEquals("A newer fictional note", ivy.learningEntry(latest, true).content)
    }

    @Test fun onlyChangedWordsProtectABotAndRemovingABotDropsOnlyItsDrafts() {
        val edits = RetainedEdits()
        edits.note = note("studio", "ivy")
        val (ottoKey, otto) = message("default")
        val (ivyKey, ivy) = message("ivy")
        edits.messages[ottoKey] = otto
        edits.messages[ivyKey] = ivy
        edits.groups.open("studio", "ivy")
        edits.groups.open("studio", "default")
        assertTrue(edits.dirtyProfiles().isEmpty())
        edits.note!!.text = "Use cream paper"
        otto.text = "Second?"
        assertEquals(setOf("ivy", "default"), edits.dirtyProfiles())
        edits.forgetProfile("ivy")
        assertNull(edits.note)
        assertEquals(setOf(ottoKey), edits.messages.keys.toSet())
        assertNull(edits.groups.find("studio", "ivy"))
        assertNotNull(edits.groups.find("studio", "default"))
    }

    @Test fun changingAccountsClearsEveryDraftAndLogsNeverShowTheWords() {
        val edits = RetainedEdits()
        edits.note = note("studio", "ivy")
        edits.bot = BotEdit(BotEditPlace.ROSTER).apply { handle = "wren" }
        val (key, draft) = message("ivy")
        draft.text = "A private sentence"
        edits.messages[key] = draft
        edits.groups.open("studio", "ivy").name = "Print room"
        assertFalse("$draft ${edits.bot} ${edits.note} ${edits.groups.find("studio", "ivy")}"
            .contains(Regex("private|wren|paper|Print")))
        edits.clear()
        assertNull(edits.note)
        assertNull(edits.bot)
        assertTrue(edits.messages.isEmpty())
        assertNull(edits.groups.find("studio", "ivy"))
    }
}
