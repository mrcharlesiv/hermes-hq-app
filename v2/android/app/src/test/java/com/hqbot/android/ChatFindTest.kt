package com.hqbot.android

import org.json.JSONArray
import org.junit.Assert.*
import org.junit.Test

class ChatFindTest {
    private val rows = listOf(
        Bubble("a", "user", "Bring the map."),
        Bubble("b", "tool", "checking", label = "Map files"),
        Bubble("c", "assistant", "A map, a MAP and a 🗺 map."),
    )
    @Test fun eachOccurrenceHasItsOwnSelectionAndWraps() {
        val index = ChatIndex.find(rows, " map ")
        assertEquals(listOf("c", "c", "c", "b", "a"), index.hits.map { it.row })
        val newest = index.byOccurrence.getValue(stableConversationKeys(rows).last())
        assertEquals(3, newest.size)
        assertEquals(listOf(2, 9, rows.last().text.lastIndexOf("map")), newest.map { it.offset })
        assertTrue(index.hits[3].label)
        assertEquals(index.hits[0], index.move(index.hits.last(), 1))
        assertEquals(index.hits.last(), index.move(index.hits.first(), -1))
    }
    @Test fun earlierPagesAndNewArrivalsKeepTheSameTextSelected() {
        val selected = ChatIndex.find(rows, "map").hits[1]
        val changed = listOf(Bubble("x", "user", "map")) + rows + Bubble("y", "user", "map again")
        val index = ChatIndex.find(changed, "map")
        assertEquals(index.hits[2], selected)
        assertEquals("a", index.move(selected, 3)!!.row)
        assertEquals("x", index.move(selected, 4)!!.row)
    }
    @Test fun duplicateGatewayIdsNavigateHighlightAndScrollByOccurrence() {
        val ids = listOf("a", "a", "a#1", "load-older", "phone-results", "question/ask//1", "message/1")
        val parsed = Bubble.history(obj("messages" to JSONArray(ids.mapIndexed { i, key ->
            obj("id" to key, "role" to "user", "content" to if (i < 2) "map" else "the map")
        })))
        assertEquals(ids, parsed.map(Bubble::key))
        val keys = stableConversationKeys(parsed)
        assertEquals(ids.size, keys.toSet().size)
        assertFalse(keys.any { it in setOf("load-older", "phone-results", "question/ask//1") })
        val index = ChatIndex.find(parsed, "map")
        assertEquals(keys.reversed(), index.hits.map(ChatHit::occurrence))
        val first = index.hits.last()
        val second = index.hits[index.hits.lastIndex - 1]
        assertNotEquals(first, second)
        assertEquals(first, index.move(second, 1))
        assertEquals(second, index.move(first, -1))
        assertEquals(first, index.move(index.hits.first(), -1))
        assertEquals(index.hits.first(), index.move(first, 1))
        assertEquals(parsed.size, index.byOccurrence.size)
        assertEquals(listOf(first), index.byOccurrence[keys[0]])
        assertEquals(listOf(second), index.byOccurrence[keys[1]])

        val changed = listOf(Bubble("a", "user", "map")) + parsed + Bubble("a", "user", "map")
        val updated = ChatIndex.find(changed, "map")
        assertEquals(second, updated.hits[updated.hits.lastIndex - 2])
        assertEquals(keys, stableConversationKeys(changed).drop(1).dropLast(1))
    }
    @Test fun literalsOnlyAndBoundedWork() {
        assertTrue(ChatIndex.find(rows, ".*").hits.isEmpty())
        assertNull(ChatIndex.find(rows, "\n  ").move(null, 1))
        val match = ChatIndex.find(listOf(Bubble("a", "assistant", "abc".repeat(3000))), "abc", limit = 64)
        assertEquals(64, match.hits.size)
        assertTrue(match.limited)
    }
    @Test fun concealedThinkingIsNotIndexed() {
        val before = rows + Bubble("z", "reasoning", "map")
        val visible = ChatSnapshot(ThreadRef("ivy", "floor", "Gallery"), "active", before).timeline(obj(), "map")
        val index = ChatIndex.find(visible.rows, "map")
        assertFalse(index.hits.any { it.row == "z" })
        assertFalse(index.byOccurrence.containsKey(stableConversationKeys(before).last()))
    }
}
