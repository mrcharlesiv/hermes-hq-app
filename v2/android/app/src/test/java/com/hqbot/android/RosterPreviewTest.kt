package com.hqbot.android

import org.junit.Assert.*
import org.junit.Test

class RosterPreviewTest {
    private val main = ThreadRef("ivy", "room", "Bot Chat", "Bring the samples", 1_800_000_000_000L, hidden = true)
    private val bot = requireNotNull(Bot.parse(obj("name" to "ivy", "canonical_session" to main.json())))
    private val project = main.copy(sid = "project", hidden = false, title = "Floor plan",
        preview = "At the entrance", updated = main.updated + 4000)

    @Test fun missingBindingNeverBorrowsAProjectPreviewOrDraft() {
        val rows = listOf(project.copy(projectId = "floor", cwd = "/studio"), main)
        val drafts = mapOf(project.key to Draft("Project draft"), main.key to Draft("Previous Bot Chat"))
        for (id in listOf("", " ")) {
            val unbound = bot.copy(primaryChat = id)
            val tap = primaryThread(unbound, rows)
            val shown = requireNotNull(rosterChat(unbound, rows))
            assertTrue(tap.fresh && tap.hidden)
            assertEquals(tap.key, shown.key)
            assertTrue(shown.preview.isBlank())
            assertNull(drafts[shown.key])
            assertEquals("New draft", (drafts + (tap.key to Draft("New draft")))[shown.key]?.text)
        }
    }

    @Test fun openingTheBotAndItsPreviewUseTheSameChatWhenTheProjectIsMoreRecent() {
        val rows = listOf(main, project)
        assertEquals(primaryThread(bot, rows), rosterChat(bot, rows))
        assertEquals(main.preview, rosterChat(bot, listOf(project))?.preview)
        assertEquals(main.updated, rosterChat(bot, emptyList())?.updated)
        assertFalse(bot.json().toString().contains(main.preview))
    }

    @Test fun aLaterMessageReplacesTheRosterSnapshotAndDeletionDoesNotExposeAnOldPreview() {
        val newer = main.copy(preview = "New reply", updated = main.updated + 1)
        assertEquals(newer, rosterChat(bot, listOf(newer)))
        assertNull(rosterChat(bot, listOf(main, project), setOf(main.key)))
        assertNull(rosterChat(bot, listOf(main.copy(archived = true), project)))
    }

    @Test fun explicitRestrictionsStillApplyToAHiddenCanonicalRow() {
        for (flag in listOf("task_owned", "read_only", "archived")) {
            val data = main.json().put(flag, true)
            val restricted = requireNotNull(Bot.parse(obj("name" to "ivy", "canonical_session" to data)))
            assertTrue(restricted.primaryPreview.isEmpty())
            assertEquals(0L, restricted.primaryUpdated)
            assertNull(rosterChat(restricted, emptyList()))
            assertNull(rosterChat(restricted, listOf(main)))
            assertNull(rosterChat(bot, listOf(requireNotNull(ThreadRef.parse(data)))))
        }
        assertTrue(managedChat(main.json()))
    }

    @Test fun conflictingProfileCannotSupplyTheMainIdOrPreview() {
        val data = main.json().put("profile_name", "other")
        val other = requireNotNull(Bot.parse(obj("name" to "ivy", "canonical_session" to data)))
        assertTrue(other.primaryChat.isEmpty())
        assertTrue(other.primaryPreview.isEmpty())
    }
}
