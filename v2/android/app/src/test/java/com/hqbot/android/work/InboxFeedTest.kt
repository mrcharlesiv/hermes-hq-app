package com.hqbot.android.work

import com.hqbot.android.GatewayError
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class InboxFeedTest {
    private val api = RecordingApi(profile = "default")
    private val client = WorkClient(api)
    private val repo = JobRepository(client)

    private fun delivery(session: String, at: Long, unread: Boolean = true) =
        obj("session_id" to session, "job_name" to "Briefing", "delivered_at" to at, "unread" to unread)

    private fun page(vararg rows: JSONObject) = obj("items" to array(rows.toList()))

    @Test fun mergedListDeduplicatesInRosterOrderAndRoutesReadsToTheOrigin() = runBlocking {
        api.respond = { call ->
            when (call.path) {
                "inbox.list" -> when (call.profile) {
                    "default" -> page(delivery("mirror", 50), delivery("b", 60, false)).put("unread_count", 4)
                    "ivy" -> page(delivery("a", 60), delivery("mirror", 70))
                    else -> throw GatewayError(code = -32601)
                }
                "inbox.read" -> {
                    assertEquals("ivy", call.profile)
                    assertEquals("a", call.body?.str("session_id"))
                    obj("session_id" to "a", "unread" to false)
                }
                else -> error("Unexpected request")
            }
        }
        val feed = repo.inboxFeed(client.profiles + "ivy")
        assertEquals(3, api.calls.size)
        assertTrue(api.calls.all { it.path == "inbox.list" && it.profile != "all" })
        assertEquals(listOf("a", "b", "mirror"), feed.rows.map { it.session })
        assertEquals(listOf("ivy", "default", "default"), feed.rows.map { it.owner })
        assertFalse(feed.limited)
        assertEquals(5, feed.unread)
        assertNull(feed.find("ivy", "mirror"))
        val item = feed.rows.first()
        val next = feed.withReadState(item, true)
        assertEquals(4, next.unread)
        assertTrue(item.unread)
        assertFalse(next.rows.first().unread)
        assertSame(next, next.withReadState(item, true))
        repo.setRead(item.owner, item.session, true)
        assertEquals(4, repo.inboxFeed(client.profiles).unread)
        assertEquals(1, api.calls.count { it.path == "inbox.read" })
    }

    @Test fun mixedAccessAndPartialFailuresDoNotHideOrUnlockOtherDeliveries() = runBlocking {
        api.respond = { call ->
            when (call.profile) {
                "default" -> page(delivery("first", 1)).put("read_only", true)
                "ivy" -> page(delivery("second", 2), delivery("third", 3).put("can_write", false),
                    delivery("wrong", 4).put("profile", "default"))
                else -> throw GatewayError(code = 503)
            }
        }
        val feed = repo.inboxFeed(client.profiles)
        assertEquals(listOf("ops"), feed.failed)
        assertEquals(3, feed.unread)
        assertEquals(listOf(true, false, true), feed.rows.map { it.readOnly })
        assertSame(feed, feed.withReadState(feed.rows.first(), true))
        assertNull(feed.find("default", "second"))
        assertTrue(api.calls.all { it.path == "inbox.list" })
    }

    @Test fun unsupportedIsDistinctFromEmptyOfflineAndCancelled() = runBlocking {
        api.respond = { throw GatewayError(code = -32601) }
        val unsupported = runCatching { repo.inboxFeed(client.profiles) }.exceptionOrNull()
        assertEquals(INBOX_UNAVAILABLE, unsupported?.message)
        api.respond = { if (it.profile == "ivy") throw GatewayError("Offline", 503) else throw GatewayError(code = -32601) }
        assertEquals("Offline", runCatching { repo.inboxFeed(client.profiles) }.exceptionOrNull()?.message)
        api.respond = { if (it.profile == "ivy") page() else throw GatewayError(code = -32601) }
        assertTrue(repo.inboxFeed(client.profiles).rows.isEmpty())
        api.respond = { throw CancellationException() }
        expectFailure<CancellationException> { repo.inboxFeed(client.profiles) }
    }
}
