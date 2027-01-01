package com.hqbot.android.compare

import com.hqbot.android.HqApi
import com.hqbot.android.obj
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ShoppingCardCheckTest {
    private val root = "/api/plugins/hermes-hq-push"
    private val status = obj("ok" to true, "shoppingCards" to true, "shoppingLongOrders" to true,
        "travelCards" to true, "actCards" to true)
    private val calls = mutableListOf<String>()
    private var active = true
    private var after: (String) -> Unit = {}
    private var ack = obj("ok" to true)
    private val api = object : HqApi {
        override var accountId = "fixture"
        override var profile = "ivy"
        override val profiles = listOf("ivy", "wren")
        override var readOnly = false
        override var demo = false
        override suspend fun request(path: String, method: String, body: JSONObject?, profile: String): JSONObject {
            assertNull(body)
            assertEquals("ivy", profile)
            assertTrue(path.startsWith(root))
            calls.add("$method " + path.removePrefix(root))
            after(method)
            return if (method == "GET") status else ack
        }
        override suspend fun rpc(method: String, params: JSONObject): JSONObject = error("Unexpected RPC")
        override suspend fun download(path: String, profile: String): ByteArray = error("Unexpected download")
        override suspend fun upload(path: String, name: String, bytes: ByteArray, profile: String): JSONObject =
            error("Unexpected upload")
    }
    private suspend fun repair() = checkCardSupport(api, repairShopping = true) { active }

    @Test fun inspectionIsReadOnlyAndRepairOnlyAcknowledgesMissingShoppingFamilies() = runBlocking {
        assertEquals(Support.UNCONFIRMED, checkCardSupport(api)?.longOrders)
        assertEquals(listOf("GET /status"), calls)
        calls.clear()
        val report = repair()!!
        assertEquals(Support.RESTORED, report.shopping)
        assertEquals(Support.RESTORED, report.longOrders)
        assertEquals(listOf("GET /status", "PUT /shopping/cards", "PUT /shopping/long/cards"), calls)
        calls.clear()
        status.put("shoppingCardsShown", true)
        ack = obj("ok" to false)
        assertEquals(Support.UNCONFIRMED, repair()?.longOrders)
        assertEquals(listOf("GET /status", "PUT /shopping/long/cards"), calls)
        calls.clear()
        status.put("shoppingLongOrdersShown", true)
        assertEquals(Support.READY, repair()?.longOrders)
        assertEquals(listOf("GET /status"), calls)
    }

    @Test fun missingDisabledAndMalformedFlagsNeverEnableAWrite() = runBlocking {
        status.put("shoppingCardsShown", true)
        for ((key, value) in listOf("shoppingLongOrders" to "true", "shoppingLongOrders" to false,
            "shoppingLongOrdersShown" to "false", "shoppingCards" to false, "profile" to "wren", "ok" to false)) {
            val original = status.opt(key)
            calls.clear()
            status.put(key, value)
            repair()
            assertEquals(key, listOf("GET /status"), calls)
            status.put(key, original)
        }
        calls.clear()
        status.remove("shoppingLongOrders")
        assertEquals(Support.UNKNOWN, repair()?.longOrders)
        assertEquals(listOf("GET /status"), calls)
    }

    @Test fun cartReviewRequiresTheSameSenderAndAllowsOnlyOneSubmission() {
        val now = 1_900_000_000_000L
        val args = """{"store":"Example Market","estimated":true,"currency":"USD","total":4,
            "items":[{"title":"Beans","price":4}],"approve_url":"https://app.link.com/activity/approve/fictional"}"""
        val card = parseComparisonCard("assistant", "row", "cart", "order_card", args, "done", now)!!
        val session = ComparisonSession({ api }, listOf(card))
        val request = session.read().propose(card, card.optionIds.single(), Ask.CHANGE, now, quantities = mapOf(0 to 2))!!
        var attempts = 0
        val sender = ComparisonSender("Ivy", "Test", emptySet()) { proposal, action, consent ->
            assertEquals(Ask.CHANGE, proposal.ask)
            assertFalse(consent)
            assertNull(action.approval)
            assertTrue(action.message.contains(": cancel]"))
            attempts++
            true
        }
        val review = DirectReview(request, request.action()!!, sender, session, now)
        assertFalse(review.confirm(null, false, now))
        assertFalse(review.confirm(sender, true, now))
        assertFalse(review.confirm(sender, false, now + REVIEW_LIFETIME_MS))
        assertEquals(0, attempts)
        assertTrue(review.confirm(sender, false, now))
        assertFalse(review.confirm(sender, false, now))
        assertEquals(1, attempts)
        assertTrue(calls.isEmpty())
    }

    @Test fun noWritesAfterALockSwitchOrDismissal() = runBlocking {
        api.readOnly = true
        assertNull(repair())
        api.readOnly = false
        api.demo = true
        assertNull(repair())
        assertTrue(calls.isEmpty())
        api.demo = false
        after = { api.profile = "wren" }
        assertNull(repair())
        assertEquals(listOf("GET /status"), calls)
        api.profile = "ivy"
        calls.clear()
        after = { if (it == "PUT") active = false }
        assertNull(repair())
        assertEquals(listOf("GET /status", "PUT /shopping/cards"), calls)
    }
}
