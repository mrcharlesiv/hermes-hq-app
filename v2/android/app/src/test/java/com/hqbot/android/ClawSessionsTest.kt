package com.hqbot.android

import com.hqbot.android.claw.ClawBot
import com.hqbot.android.claw.ClawCodec
import com.hqbot.android.claw.ClawFilter
import com.hqbot.android.claw.ClawFixture
import com.hqbot.android.claw.ClawZone
import com.hqbot.android.claw.clawService
import com.hqbot.android.claw.endpoint
import com.hqbot.android.claw.hello
import com.hqbot.android.clawcron.readJob
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.junit.Assert.*
import org.junit.Test

class ClawSessionsTest {
    private val otto = ClawBot("otto", "Otto", "", true, "agent:otto:home", "", "", "", 0)
    private val bot = Bot("otto", "Otto", primaryChat = otto.mainKey)
    private val now = 1_800_000_000_000L

    private fun row(id: String, vararg fields: Pair<String, Any?>) =
        ClawCodec.session(otto, "agent:otto:$id", obj(*fields)).thread()

    private fun groups(rows: List<ThreadRef>, flipped: List<String> = emptyList(), results: Boolean = false) =
        clawSessionGroups(rows, listOf(bot), now, flipped, results, { it.activity == "needs-input" }, { it.pinned })

    @Test fun directChatsUseThePersonAndServiceWithoutRenamingOrReroutingAMainChat() {
        val direct = row("telegram:direct:peer", "derivedTitle" to "First message",
            "origin" to obj("provider" to " Telegram ", "label" to "Ivy (@ivy) id:5550100"))
        assertEquals("Ivy", direct.title)
        assertEquals("Telegram · Ivy", direct.clawTitle(direct.title, false))
        assertEquals("Telegram · Ivy", direct.clawTitle("Telegram · Ivy", false))
        assertTrue(direct.clawMatch("TELEGRAM", bot))
        assertTrue(direct.clawMatch("telegram · ivy", bot))
        assertTrue(direct.clawMatch("telegram ivy", bot))
        assertFalse(direct.clawMatch("WhatsApp Ivy", bot))
        assertEquals(threadKey("otto", "agent:otto:telegram:direct:peer"), direct.key)
        assertEquals("WhatsApp", clawService(row("whatsapp:dm:peer").savedInfo.source))
        assertEquals("Google Chat", clawService(row("room", "lastChannel" to "GoogleChat").savedInfo.source))
        assertEquals("WeChat", clawService(row("person", "source" to "weixin").savedInfo.source))
        val message = row("person", "channel" to "bluebubbles", "senderName" to "Wren")
        assertTrue(message.clawMatch("iMessage", bot))
        assertTrue(message.clawMatch("bluebubbles", bot))
        assertNull(clawService("unlisted-provider"))
        assertEquals(ClawZone.SIDE, row("local", "kind" to "direct", "channel" to "webchat").savedInfo.clawZone)
        val main = row("home", "channel" to "telegram")
        assertFalse(main.clawMatch("telegram", bot))
        assertEquals("Otto", main.clawTitle("Otto", true))
        assertTrue(groups(listOf(main)).single().hero)
        assertFalse(groups(listOf(row("side", "label" to "Main chat"))).single().hero)
    }

    @Test fun codingKeepsOnlyTheRepositoryNameAndBothEndsOfLongBranches() {
        val branch = "feature/one-middle-around-the-end"
        val coding = row("work", "worktree" to obj("path" to "/Users/me/site/", "branch" to branch))
        assertEquals(ClawZone.CODING, coding.savedInfo.clawZone)
        assertEquals("site ⎇ " + branch.take(11) + "…" + branch.takeLast(11), coding.savedInfo.codingPlace())
        assertTrue(coding.clawMatch("middle", bot))
        assertTrue(coding.clawMatch("SITE", bot))
        assertFalse(coding.json().toString().contains("/Users/"))
        assertEquals(coding.savedInfo, ThreadRef.parse(coding.json())!!.savedInfo)
        assertEquals("", row("chat", "branch" to "one").savedInfo.codingPlace())
        assertEquals("⎇ draft", row("acp:work", "branch" to "draft").savedInfo.codingPlace())
    }

    @Test fun sectionsAreExclusiveAndFoldedSummaryUsesNewestEvenWhenSortedOldestFirst() {
        val older = row("old", "label" to "Older", "updatedAt" to now - 60_000)
        val latest = row("new", "label" to "Newer", "updatedAt" to now, "unread" to true)
        val rows = listOf(older, latest, row("home"), row("slack:group:team"), row("telegram:direct:peer"),
            row("acp:build"), row("cron:daily"), row("later", "wakeAt" to now + 1000),
            row("pin", "pinned" to true), row("ask", "pinned" to true).copy(activity = "needs-input"))
        val sections = groups(rows, listOf("SIDE"))
        assertEquals(listOf("Needs You", "", "Pinned", "Side chats", "Messages", "Groups", "Coding", "Snoozed",
            "1 automation session"), sections.map { it.title })
        assertEquals(rows.size, sections.flatMap { it.rows }.map { it.key }.distinct().size)
        assertEquals(rows.size, sections.sumOf { it.rows.size })
        assertEquals(listOf("Side chats", "Coding", "Snoozed", "1 automation session"),
            sections.filter { it.folded }.map { it.title })
        val side = sections.single { it.title == "Side chats" }
        assertEquals(latest, side.newest)
        assertEquals(now, side.newest!!.updated)
        assertTrue(groups(rows, listOf("PINNED")).single { it.title == "Pinned" }.folded)
        assertFalse(groups(listOf(row("acp:build")), listOf("CODING")).single().folded)
        val results = groups(rows, listOf("SIDE"), results = true).single()
        assertFalse(results.folded || results.hero)
        assertEquals(rows, results.rows)
        val ivy = Bot("ivy", "Ivy", primaryChat = "agent:ivy:home")
        val both = clawSessionGroups(listOf(row("home"), ThreadRef(ivy.key, ivy.primaryChat, "Bot Chat")),
            listOf(bot, ivy), now, emptyList(), false, { false }, { false })
        assertFalse(both.single().hero)
    }

    @Test fun snoozedIsDirectoryOnlyUntilItsWakeAndArchiveRemainsSeparate() {
        val at = 4_900_000_000_000L
        val payload = obj("sessions" to JSONArray().put(obj("key" to "agent:otto:nap", "snoozedUntil" to at,
            "pinned" to true, "hasActiveRun" to true, "unread" to true)))
        assertTrue(ClawCodec.sessions(otto, payload).sessions.isEmpty())
        val chat = ClawCodec.sessions(otto, payload, filter = ClawFilter.DIRECTORY).sessions.single().thread()
        fun matches(name: String, time: Long) = chat.clawFilter(name, time, null, true, chat.pinned)
        assertTrue(matches("All", now))
        for (name in listOf("Working", "Pinned", "Unread")) {
            assertFalse(matches(name, now))
            assertTrue(matches(name, at))
        }
        assertFalse(matches("Archived", now))
        val archived = chat.copy(archived = true)
        assertTrue(archived.clawFilter("Archived", now, null, true, true))
        assertFalse(archived.clawFilter("All", now, null, true, true))
        assertFalse(row("home", "wakeAt" to at).snoozed(now))
    }

    @Test fun listActivityIsLiveOnlyAndNeverDisplacesAnApproval() {
        val running = row("paper", "isRunning" to true)
        assertTrue(running.clawFilter("Working", now, null, true, false))
        assertEquals("", running.clawState(null, false))
        assertEquals("", ThreadRef.parse(running.json())!!.clawState(null, true))
        assertEquals("Working", running.clawState(ChatSnapshot(running, ""), true))
        val finished = ChatSnapshot(running, running.sid)
        assertEquals("", running.clawState(finished, true))
        assertEquals("", row("paper", "hasActiveRun" to false, "running" to true).clawState(null, true))
        val request = Question("approval", "approval", running.sid, 1, "Review", "", emptyList(), "")
        val waiting = finished.copy(running = true, questions = listOf(request))
        assertTrue(running.clawFilter("Needs You", now, waiting, true, false))
        assertFalse(running.clawFilter("Working", now, waiting, true, false))
    }

    @Test fun shortListsCountFoldsAndOfferOnlyAvailableRoutesWithBackToSessions() {
        val rows = (1..4).map { row("side-$it") } + listOf(row("acp:one"), row("acp:two"), row("cron:one"))
        val short = groups(rows)
        assertTrue(short.offersShortcuts("", false, "All"))
        assertFalse(groups(rows, listOf("CODING")).offersShortcuts("", false, "All"))
        assertFalse(short.offersShortcuts("otto", false, "All"))
        assertFalse(short.offersShortcuts("", true, "All"))
        assertFalse(short.offersShortcuts("", false, "Archived"))
        fun routes(chat: Boolean, messages: Boolean, jobs: Boolean) =
            clawSessionPlaces(chat, messages, jobs, { true }, { true }).map { it.route }
        assertEquals(listOf(null, "openclaw:channels", "openclaw:jobs", "openclaw:skills"), routes(true, false, false))
        assertEquals(listOf(null, "openclaw:skills"), routes(true, true, true))
        assertEquals(listOf("openclaw:skills", "openclaw:memory"), routes(false, true, true))
        val limited = clawSessionPlaces(true, false, false, { it in setOf("sessions.create", "cron.list", "skills.status") },
            { it != "openclaw:skills" })
        assertEquals(listOf(ClawSessionPlace.CHAT, ClawSessionPlace.AUTOMATE), limited)
        val sessions = Navigation().select("sessions")
        for (route in ClawSessionPlace.entries.mapNotNull { it.route }) {
            assertTrue(Directory[route]!!.supports(Engine.OPENCLAW))
            assertEquals("sessions", sessions.direct(route).back().page)
        }
    }

    @Test fun upcomingJobsAreEnabledFutureRunsInTimeOrder() {
        fun job(id: String, at: Long, on: Boolean = true) = readJob(obj("id" to id, "agentId" to "otto", "name" to id,
            "enabled" to on, "state" to obj("nextRunAtMs" to at)), "otto")
        val jobs = listOf(job("later", now + 400), job("disabled", now + 10, false), job("past", now),
            job("last", now + 300), job("first", now + 100), job("second", now + 200))
        assertEquals(listOf("first", "second", "last"), upcomingJobs(jobs, now).map { it.title })
    }

    @Test fun gatewayOpensTheExactServiceSessionAndRetainsItsLabelThroughSparseHistory() = runBlocking<Unit> {
        ClawFixture().use { wire ->
            ClawConnection(endpoint, obj("token" to "fictional-token"), { _, save -> save() }, { _, _ -> }, {}, wire.factory)
                .use { connection ->
                    val gateway = ClawGateway("sample", "otto", connection)
                    wire.enqueue()
                    val connect = async { gateway.connect() }
                    wire.next("connect").ok(hello(methods = listOf("agents.list", "sessions.list", "chat.history", "cron.list")))
                    connect.await()
                    val bots = async { gateway.bots() }
                    val agents = obj("defaultId" to "otto", "agents" to JSONArray().put(obj("id" to "otto")))
                    wire.next("agents.list").ok(agents)
                    wire.next("sessions.list").ok(obj("sessions" to JSONArray()))
                    bots.await()
                    val key = "agent:otto:paper"
                    val rows = obj("sessions" to JSONArray().put(obj("key" to key, "channel" to "whatsapp",
                        "displayName" to "Wren", "sessionId" to "paper", "hasActiveRun" to true))
                        .put(obj("key" to "agent:ivy:paper", "displayName" to "Foreign")))
                    val list = wire.answer("sessions.list", rows) { gateway.syncSessions(emptyList()) }.first
                    assertEquals(2, list.size)
                    val selected = list.single { it.sid == key }
                    assertEquals("Working", selected.clawState(null, true))
                    val opening = async { gateway.open(selected, Draft()) }
                    val request = wire.next("chat.history")
                    assertEquals("otto", request.params.getString("agentId"))
                    assertEquals(key, request.params.getString("sessionKey"))
                    request.ok(obj("sessionKey" to key, "sessionId" to "paper", "messages" to JSONArray(),
                        "sessionInfo" to obj("hasActiveRun" to false, "derivedTitle" to "First question")))
                    val opened = opening.await()
                    assertEquals(selected.key, opened.thread.key)
                    assertEquals("WhatsApp · Wren", opened.thread.clawTitle(opened.thread.title, false))
                    assertFalse(opened.running)

                    val socket = checkNotNull(gateway.connectionEpoch)
                    val coming = async { gateway.sessionJobs.read(gateway, socket) { true } }
                    wire.next("agents.list").ok(agents)
                    val at = timeNow() + 600_000
                    wire.next("cron.list").ok(obj("jobs" to JSONArray()
                        .put(obj("id" to "paint", "agentId" to "otto", "name" to "Paint", "nextRunAtMs" to at))
                        .put(obj("id" to "paper", "agentId" to "ivy", "name" to "Paper", "nextRunAtMs" to at))))
                    val expected = listOf(ClawNextJob("Paint", at))
                    assertEquals(expected, coming.await())
                    assertEquals(expected, gateway.sessionJobs.read(gateway, socket) { true })
                    assertNull(gateway.sessionJobs.read(gateway, socket) { false })
                    assertEquals(1, wire.methods.count { it == "cron.list" })
                }
        }
    }
}
