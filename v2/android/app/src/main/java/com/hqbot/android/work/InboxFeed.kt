package com.hqbot.android.work

import com.hqbot.android.GatewayError
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import org.json.JSONObject

internal const val INBOX_UNAVAILABLE = "This Hermes doesn’t have Inbox. Updating Hermes may add it."

/** Keep the verified request owner even when an older gateway omits the row's profile. */
internal data class Delivery(val owner: String, val row: JSONObject, val readOnly: Boolean) {
    val session = row.str("session_id")
    val key = "$owner:$session"
    val title = masked(row.str("job_name").orNull() ?: row.title.orNull() ?: row.str("job_id").orNull() ?: "Scheduled result")
    val preview = masked(row.str("preview"))
    val unread = row.optBoolean("unread")
    val delivered = parseMoment(row.str("delivered_at"))
}

internal data class InboxFeed(
    val rows: List<Delivery>, val unread: Int, val failed: List<String>, val limited: Boolean
) {
    fun find(owner: String, session: String) = rows.singleOrNull { it.owner == owner && it.session == session }

    fun withReadState(item: Delivery, read: Boolean): InboxFeed {
        if (item.readOnly || item.unread != read || find(item.owner, item.session) !== item) return this
        val changed = item.copy(row = item.row.copyJson().put("unread", !read))
        return copy(rows = rows.map { if (it === item) changed else it },
            unread = if (read) (unread - 1).coerceAtLeast(0) else unread.coerceAtMost(Int.MAX_VALUE - 1) + 1)
    }
}

/** Read in roster order, regardless of completion order. Some gateways mirror a session across
 * profiles. Count that delivery once while retaining totals beyond the 200 visible rows per Bot. */
internal suspend fun JobRepository.inboxFeed(profiles: List<String>): InboxFeed = coroutineScope {
    val seen = mutableSetOf<String>()
    val rows = mutableListOf<Delivery>()
    val failed = mutableListOf<String>()
    var error: Exception? = null
    var supported = false
    var limited = false
    var unread = 0L
    for (batch in profiles.distinct().chunked(4)) {
        val pages = batch.map { owner ->
            async {
                try {
                    Result.success(inbox(owner))
                } catch (cancel: CancellationException) {
                    throw cancel
                } catch (failure: Exception) {
                    Result.failure<Inbox>(failure)
                }
            }
        }.awaitAll()
        for ((index, result) in pages.withIndex()) {
            val owner = batch[index]
            val page = result.getOrNull()
            if (page == null) {
                val cause = result.exceptionOrNull()
                if (cause is GatewayError && cause.code == -32601) continue
                failed += owner
                if (error == null) error = cause as? Exception
                continue
            }
            supported = true
            limited = limited || page.rows.size >= 200
            val counts = page.rows.groupingBy { it.str("session_id") }.eachCount()
            var duplicates = 0
            for (row in page.rows) {
                val session = row.str("session_id")
                if (seen.add(session)) {
                    rows += Delivery(owner, row, page.readOnly || row.readOnly() || counts[session] != 1)
                } else if (row.optBoolean("unread")) duplicates++
            }
            unread += (page.unread - duplicates).coerceAtLeast(0)
        }
    }
    if (!supported) throw (error ?: IllegalStateException(INBOX_UNAVAILABLE))
    rows.sortWith(compareByDescending<Delivery> { it.delivered }.thenBy { it.session })
    InboxFeed(rows, unread.coerceAtMost(Int.MAX_VALUE.toLong()).toInt(), failed, limited)
}
