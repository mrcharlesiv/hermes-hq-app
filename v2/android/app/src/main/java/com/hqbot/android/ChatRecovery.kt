package com.hqbot.android

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject

/** REST has no socket cursor. Remember only the turn it actually finished, so a replay
 * cannot draw its deltas again or deliver a second completion sound. */
internal data class RecoveredReply(val row: Long, val run: String, val admission: String, val runtime: String) {
    fun covers(event: GatewayEvent): Boolean {
        if (event.name.substringBefore('.') !in setOf("message", "turn", "thinking", "reasoning", "tool")) return false
        val data = event.payload
        if (event.name == "message.complete") data.finalRowId()?.let { return it == row }
        val token = data.text("admission_id")
        val id = data.text("run_id")
        if (token.isNotEmpty() && admission.isNotEmpty()) return token == admission
        if (id.isNotEmpty() && run.isNotEmpty()) return id == run
        return event.replayed && (event.name !in setOf("turn.started", "message.start") ||
            token.isEmpty() && id.isEmpty())
    }
}

private fun JSONObject.forBot(profile: String) =
    listOf("profile", "profile_name").all { isNull(it) || opt(it) == profile }

private fun JSONObject.forThread(thread: ThreadRef) = forBot(thread.profile) &&
    listOf("session_id", "stored_session_id").all { isNull(it) || opt(it) == thread.sid }

private fun JSONObject.finishedReply(confirmedIdle: Boolean) = text("role") == "assistant" &&
    (text("finish_reason") == "stop" || confirmedIdle && isNull("finish_reason")) &&
    listOf("tool_calls", "toolCalls").all { isNull(it) || optJSONArray(it)?.length() == 0 } &&
    !optBoolean("partial") && !optBoolean("pending") && !failedTool() && replyText(publicMessage()).isNotBlank()

private fun Bubble.samePrompt(other: Bubble): Boolean {
    if (role != "user" || other.role != "user") return false
    if (admission.isNotBlank() && other.admission.isNotBlank() && admission != other.admission) return false
    if (inputId.isNotBlank() && other.inputId.isNotBlank() && inputId != other.inputId) return false
    if (rowId != null && other.rowId != null) return rowId == other.rowId
    return admission.isNotBlank() && admission == other.admission || inputId.isNotBlank() && inputId == other.inputId
}

private fun List<Bubble>.newestId() = maxOfOrNull { it.rowId ?: 0L } ?: 0L

private fun ChatSnapshot.livePrompt(fresh: List<Bubble>): Int? {
    val i = rows.indexOfLast { it.role == "user" }
    val prompt = rows.getOrNull(i) ?: return null
    if (prompt.partial || prompt.failed || activeAdmission.isNotBlank() && prompt.admission.isNotBlank() &&
        activeAdmission != prompt.admission) return null
    // A new run started elsewhere may have no user row here yet. Its predecessor's
    // completed reply cannot stand in for it.
    if (rows.drop(i + 1).any { it.role == "assistant" && !it.partial && !it.commentary && it.key != stream?.key })
        return null
    val at = fresh.indexOfLast { it.role == "user" }
    val stored = fresh.getOrNull(at) ?: return null
    if (activeAdmission.isNotBlank() && stored.admission.isNotBlank() && activeAdmission != stored.admission) return null
    if (prompt.samePrompt(stored)) return at
    // Legacy acknowledgements omit row ids. Only an unambiguous, newer copy of our
    // prompt can bridge that gap. Never override a conflicting identity with text.
    if (prompt.rowId != null || prompt.inputId.isNotBlank() && stored.inputId.isNotBlank() ||
        prompt.admission.isNotBlank() && stored.admission.isNotBlank() || prompt.text.isBlank() ||
        prompt.text.trim() != stored.text.trim() || stored.time > 0 && stored.time < prompt.time - 10_000) return null
    val floor = rows.take(i).newestId()
    if (floor == 0L && (stored.time <= 0 || prompt.time <= 0)) return null
    return at.takeIf { fresh.count { it.role == "user" && (it.rowId ?: 0L) > floor } == 1 &&
        (stored.rowId ?: 0L) > floor }
}

/** A tail is additive. Never replace the loaded prefix, local sends, queue or draft
 * with a server page. While a turn runs, only replace its own unfinished suffix. */
internal fun ChatSnapshot.withReturnPage(page: JSONObject, api: HqApi? = null, confirmedIdle: Boolean = false): ChatSnapshot {
    if (thread.fresh || !page.forThread(thread) || api != null && api.profile != thread.profile ||
        questions.isNotEmpty()) return this
    val raw = page.historyRows()
    val last = raw.lastOrNull() ?: return this
    if (raw.any { !it.forBot(thread.profile) || !it.isNull("stored_session_id") && it.opt("stored_session_id") != thread.sid })
        return this
    val busy = running || detachedRuntime.isNotBlank() || stream != null || rows.any { it.partial }
    if (busy && (!last.finishedReply(confirmedIdle) ||
        last.optLong("execution_generation", generation) != generation ||
        last.text("admission_id").let { it.isNotBlank() && activeAdmission.isNotBlank() && it != activeAdmission }))
        return this
    val cards = suggestions?.withPage(page, earlier = true)
    val fresh = Bubble.history(page, api?.workScope(thread.sid, runtime), suggestions = cards)
    val newest = fresh.lastOrNull() ?: return this
    val through = rows.newestId()
    val end = newest.rowId ?: return this
    if (end <= through || newest.key != last.bubbleKey(raw.lastIndex)) return this
    val next: List<Bubble>
    if (busy) {
        if (newest.role != "assistant" || newest.commentary || newest.text.isBlank()) return this
        val prompt = livePrompt(fresh) ?: return this
        val at = rows.indexOfLast { it.role == "user" }
        val local = rows[at]
        val stored = fresh[prompt]
        val anchor = local.copy(rowId = stored.rowId ?: local.rowId)
        next = rows.take(at) + anchor + fresh.drop(prompt + 1)
    } else {
        // Insert new history ahead of any as-yet unrecorded local prompts.
        val joint = rows.indexOfLast { it.rowId != null }
        val tail = rows.drop(joint + 1)
        val additions = fresh.filter { (it.rowId ?: 0L) > through }
        val pending = tail.filter { local -> local.role == "user" && additions.none { local.samePrompt(it) } }
        val prefix = rows.take(joint + 1)
        // A completion can arrive without its row id. Only reconcile it against
        // the same prompt, never by matching a later turn's reply text.
        val localAnswer = tail.lastOrNull { it.role == "assistant" && !it.commentary }
        val retained = if (localAnswer == null) tail.filterNot { it.role == "user" } else {
            val prompt = rows.lastOrNull { it.role == "user" } ?: return this
            val stored = fresh.indexOfLast { prompt.samePrompt(it) }
            if (stored < 0) return this
            val sameTurn = fresh.drop(stored + 1).takeWhile { it.role != "user" }
            if (sameTurn.none { it.role == "assistant" && it.text == localAnswer.text }) return this
            emptyList()
        }
        next = prefix + retained + additions + pending
    }
    if (next.distinctBy(Bubble::key).size != next.size) return this
    val recovered = if (newest.role == "assistant" && !newest.commentary)
        RecoveredReply(end, last.text("run_id").ifBlank { stream?.run.orEmpty() },
            last.text("admission_id").ifBlank { activeAdmission }, runtime.ifBlank { detachedRuntime }) else null
    val added = raw.count { it.optLong("row_id") > through }
    val pagination = page.child("pagination")
    val offset = if (through == 0L && pagination.optBoolean("has_more"))
        pagination.optInt("next_offset").takeIf { it > 0 } else older?.plus(added)
    return copy(rows = next, running = false, detachedRuntime = "", stream = null, providerWait = null,
        activeAdmission = "", suggestions = cards, nextPrompt = null, recovered = recovered, turnHadTool = false,
        older = offset, activity = activity?.withPage(page, earlier = false))
}

/** Use the account's authenticated REST client directly. A foreground read must
 * be able to finish while the Bot socket is still exchanging its ticket. */
internal suspend fun GatewayHttp.returnPage(chat: ChatSnapshot, api: HermesGateway?, confirmedIdle: Boolean = false): ChatSnapshot {
    val thread = chat.thread
    if (thread.fresh || api != null && api.profile != thread.profile) return chat
    suspend fun read(limit: Int) = historyPage(thread, api?.historyHello, 0, limit)
    return withContext(Dispatchers.Default) {
        var page = read(24)
        val through = chat.rows.newestId()
        if (chat.rows.isNotEmpty() && page.forThread(thread) && page.child("pagination").optBoolean("has_more") &&
            (through == 0L || page.historyRows().none { it.optLong("row_id") == through })) page = read(120)
        chat.withReturnPage(page, api, confirmedIdle)
    }
}

private val activeStatuses = setOf("starting", "waiting", "working", "streaming", "running")

/** Absence from a profile's active list isn't evidence of completion. On an
 * inconclusive answer keep waiting, without retrying or resubmitting the prompt. */
internal suspend fun ChatSnapshot.quietTurnEnded(readOnly: Boolean = false,
    rpc: suspend (String, JSONObject) -> JSONObject): Boolean {
    if (!running || runtime.isBlank() || thread.fresh || questions.isNotEmpty()) return false
    val profile = thread.profile
    suspend fun ask(method: String, params: JSONObject) = withTimeoutOrNull(15_000) { rpc(method, params) }
    fun current(data: JSONObject) = data.forBot(profile) &&
        data.text("stored_session_id").let { it.isEmpty() || it == thread.sid } &&
        data.text("replay_epoch").let { it.isEmpty() || replayEpoch.isEmpty() || it == replayEpoch } &&
        data.optLong("execution_generation", generation) == generation
    try {
        // Read-only connections permit only the ordinary, scoped session.resume.
        val entries = if (readOnly) emptyList() else {
            val list = ask("session.active_list", obj("profile" to profile)) ?: return false
            if (!list.forBot(profile) || list.optJSONArray("sessions") == null) return false
            list.rows("sessions").filter { it.text("id") == runtime || it.text("session_id") == runtime }
        }
        val entry = entries.singleOrNull()
        if (entries.isNotEmpty()) {
            if (entry == null || !current(entry) || entry.optBoolean("running") ||
                entry.text("status") in activeStatuses) return false
            return entry.opt("running") == false || entry.text("status") in setOf("idle", "complete", "error", "interrupted")
        }
        val resumed = try {
            val params = obj("profile" to profile, "session_id" to thread.sid)
            if (!readOnly) params.put("omit_messages", true)
            ask("session.resume", params) ?: return false
        } catch (e: GatewayError) {
            // Explicitly gone. A transport error, lost login or unsupported RPC proves nothing.
            return e.code == 4007 || e.code == 4001
        }
        val info = resumed.child("info")
        val stored = resumed.text("stored_session_id", "resumed").ifBlank { info.text("stored_session_id").ifBlank { runtime } }
        return current(resumed) && current(info) && resumed.text("session_id") == runtime && stored == thread.sid &&
            !info.optBoolean("running") && resumed.opt("running") == false && resumed.isNull("inflight") &&
            resumed.text("status") !in activeStatuses && info.text("status") !in activeStatuses
    } catch (e: CancellationException) {
        throw e
    } catch (_: Exception) {
        return false
    }
}

/** A socket resume can be older than the REST read it raced. Take subscription and
 * question state from the socket, but don't roll the transcript back or lose a local
 * admission that hasn't made it to storage yet. Never use a local row as a receipt. */
internal fun ChatSnapshot.afterReconnect(previous: ChatSnapshot?): ChatSnapshot {
    if (previous == null || previous.thread.key != thread.key) return this
    val through = rows.newestId()
    val recovered = previous.recovered?.takeIf { it.runtime.isEmpty() || it.runtime == runtime }
    val sameTurn = generation == previous.generation && (replayEpoch.isBlank() ||
        previous.replayEpoch.isBlank() || replayEpoch == previous.replayEpoch)
    if (running && sameTurn && runtime == previous.detachedRuntime && previous.stream != null &&
        through <= previous.rows.newestId() && (activeAdmission.isBlank() || activeAdmission == previous.activeAdmission)) {
        return copy(rows = previous.rows, older = previous.older, stream = previous.stream,
            turnHadTool = previous.turnHadTool, activeAdmission = activeAdmission.ifBlank { previous.activeAdmission })
    }
    if (recovered != null && through < recovered.row && questions.isEmpty() &&
        (previous.revision < 0 || revision <= previous.revision) && rows.none { it.role == "user" && it.rowId == null }) {
        return copy(rows = previous.rows, older = previous.older, recovered = recovered.takeIf { !running && sameTurn })
    }
    val pending = previous.rows.filter { local ->
        local.role == "user" && (local.inputId.isNotBlank() || local.admission.isNotBlank()) &&
            (local.rowId == null || local.rowId > through) && rows.none { it.key == local.key || it.samePrompt(local) } &&
            queue.none { it.key.isNotBlank() && it.key == local.admission || it.inputId.isNotBlank() && it.inputId == local.inputId }
    }
    return copy(rows = if (pending.isEmpty()) rows else rows + pending,
        recovered = recovered?.takeIf { !running && sameTurn && through == it.row })
}
