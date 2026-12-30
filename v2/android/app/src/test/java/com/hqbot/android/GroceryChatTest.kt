package com.hqbot.android

import com.hqbot.android.compare.*
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class GroceryChatTest {
    private val now = 1_900_000_000_000L
    private val chat = ChatSnapshot(ThreadRef("ivy", "stored", "Test"), "live", generation = 2, revision = 8)
    private val items = JSONArray().apply {
        for (index in 1..24) put(obj("title" to "Item $index", "price" to 1, "group" to "Soup"))
    }
    private val terms = obj("store" to "Example Market", "currency" to "USD", "items" to items,
        "total" to 24, "estimated" to true, "pickup" to "Tomorrow")
    private fun row() = obj("role" to "assistant", "row_id" to 7, "timestamp" to now / 1000,
        "tool_calls" to JSONArray().put(obj("id" to "cart", "name" to "order_card", "args" to terms)))
    private val offer = row().comparisonOffers("7", now).single()
    private val card = offer.card
    private val id = card.optionIds.single()
    private val book = ReviewBook(listOf(card))
    private val change = book.propose(card, id, Ask.CHANGE, now, quantities = mapOf(23 to 2))!!
    private val pay = book.propose(card, id, Ask.ORDER, now)!!
    private fun allowed(request: Proposal, vararg more: JSONObject, at: Long = now): Boolean {
        val records = JSONArray().put(row())
        more.forEach { records.put(it) }
        val response = obj("session_id" to "live", "profile" to "ivy", "revision" to 8,
            "execution_generation" to 2, "rows" to records)
        return comparisonStillCurrent(chat, "cart", request, request.action()!!, response, at)
    }

    @Test fun confirmedEditsSurviveReconstructionOnlyAgainstTheSamePendingCart() {
        assertTrue(allowed(change))
        assertTrue(allowed(pay))
        assertFalse(allowed(change, at = now + 86_400_000L))
        assertFalse(allowed(change, obj("role" to "user", "row_id" to 8, "content" to pay.action()!!.message)))
        assertFalse(allowed(pay, obj("role" to "user", "row_id" to 8, "content" to change.action()!!.message)))
        assertFalse(allowed(change, obj("role" to "assistant", "row_id" to 8, "tool_calls" to JSONArray()
            .put(obj("id" to "later", "name" to "order_card", "args" to obj())))))
        items.getJSONObject(23).put("backup", "Other brand")
        assertFalse(allowed(change))
        assertFalse(allowed(pay))
        items.getJSONObject(23).remove("backup")
        terms.put("pickup", "Friday")
        assertFalse(allowed(change))
        terms.put("pickup", "Tomorrow").put("estimated", false)
        assertFalse(allowed(pay))
    }

    @Test fun aFailedOrShortOrderReceiptCanNeverApproveTheLongCart() {
        val summary = (card.content.items.single().kind as Kind.Order).summary
        fun result(value: Any) = obj("role" to "tool", "row_id" to 8, "name" to "order_card",
            "tool_call_id" to "cart", "content" to value)
        assertTrue(allowed(pay, result(obj("order" to "waiting", "id" to id).toString())))
        assertTrue(allowed(change, result(obj("ok" to true))))
        for (value in listOf("broken", obj("ok" to false), obj("order" to "waiting", "id" to summary.previousId),
            obj("order" to "charged", "id" to id), obj("ok" to true, "truncated" to true),
            obj("ok" to true, "items" to JSONArray()), obj("ok" to true, "id" to "o-00000000"))) {
            assertFalse(allowed(pay, result(value)))
            assertFalse(allowed(change, result(value)))
        }
    }

    @Test fun storedAndQueuedCartReceiptsCannotLeakInstructionsOrBeEdited() {
        val wire = change.action()!!.message
        assertTrue(wire.endsWith("- Item 24: 2 instead of 1"))
        assertNull(Draft("A note").withComparison(wire))
        assertThrows(GatewayError::class.java) { ensureOrdinaryMessage(wire) }
        val rows = Bubble.history(obj("messages" to JSONArray().put(row())
            .put(obj("row_id" to 8, "role" to "user", "content" to wire))))
        val queue = Queued.parse(obj("text" to wire, "admission_id" to "test", "status" to "queued",
            "controls" to JSONArray().put("edit").put("steer")), 1)
        assertTrue(queue.controls.isEmpty())
        assertEquals("Cart changes", rows.last().text)
        assertEquals(ComparisonReply(id, Ask.CHANGE), queue.comparisonReply)
        assertEquals(rows.last().comparisonReply, queue.comparisonReply)
        assertFalse(rows.last().json().toString().contains("Item 24"))
        for (snapshot in listOf(chat.copy(rows = rows), chat.copy(rows = rows.take(1), queue = listOf(queue)))) {
            val history = ReviewBook(snapshot.comparisonEvents())
            assertEquals(OrderStatus.ANSWERED, history.orderStatus(card, now))
            assertNull(history.propose(card, id, Ask.ORDER, now))
            assertNull(history.propose(card, id, Ask.CHANGE, now, quantities = mapOf(0 to 3)))
        }
    }
}
