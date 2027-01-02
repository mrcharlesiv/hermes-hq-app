package com.hqbot.android

import org.json.JSONObject

/** Only the owner of the account, profile and runtime is allowed to route into this reducer. */
internal fun ChatSnapshot.consume(event: GatewayEvent, stamp: Long = timeNow(), hermes: Boolean = true): ChatSnapshot {
    if (event.session.isBlank() || event.session !in setOf(runtime, thread.sid)) return this
    val data = event.payload
    val nextGeneration = data.optLong("execution_generation", generation)
    if (nextGeneration >= 0 && nextGeneration < generation) return this
    if (data.text("subscription_id").let { it.isNotEmpty() && subscription.isNotEmpty() && it != subscription }) return this
    val stampEpoch = data.text("replay_epoch")
    if (stampEpoch.isNotEmpty() && replayEpoch.isNotEmpty() && stampEpoch != replayEpoch) return this
    if (event.sequence > 0 && event.sequence <= sequence) return this
    if (nextGeneration == generation && recovered?.covers(event) == true) {
        return if (event.sequence <= sequence) this else copy(sequence = event.sequence)
    }
    if (event.name == "prompt.suggestion") return if (nextGeneration == generation) receivePrompt(event) else this
    val admission = data.text("admission_id")
    // A re-delivered completion can carry a newer transport sequence. Advance the
    // cursor without moving the old row to the end or ending a later run.
    if (event.name == "message.complete" && nextGeneration == generation && alreadyCompleted(data)) {
        return if (event.sequence <= sequence) this else copy(sequence = event.sequence)
    }
    val moved = if (admission.isNotEmpty() && event.name in setOf("message.start", "message.complete", "turn.started"))
        (transitioned.filterNot { it == admission } + admission).takeLast(64) else transitioned
    val step = work?.consume(event, generation >= 0 && nextGeneration > generation)
    val decision = decisions?.consume(event, nextGeneration, rows)
    val suggestion = suggestions?.event(event, nextGeneration)
    val baseChat = if (nextGeneration > generation && generation >= 0) beginGeneration() else this
    val live = baseChat.copy(liveInfo = if (event.session == runtime &&
        data.text("profile_name", "profile").let { it.isBlank() || it == thread.profile } &&
        data.text("stored_session_id").let { it.isBlank() || it == thread.sid })
        baseChat.liveInfo.incoming(event.name, data) else baseChat.liveInfo,
        activity = activity?.event(event, nextGeneration, stamp), decisions = decision?.log ?: decisions, suggestions = suggestion?.next ?: suggestions,
        rows = baseChat.rows.withDecisions(decision, stamp).withSuggestions(suggestion, stamp), generation = nextGeneration, transitioned = moved, work = step?.next ?: work,
        replayEpoch = stampEpoch.ifEmpty { replayEpoch }, sequence = maxOf(sequence, event.sequence),
        recovered = recovered?.takeIf { nextGeneration == generation &&
            event.name !in setOf("message.start", "turn.started", "message.delta", "message.replace", "message.complete") },
        // Hidden tools leave no bubble, but their turn still did work.
        turnHadTool = when (event.name) {
            "tool.start", "tool.started", "tool.progress", "tool.complete", "tool.end" -> true
            "message.start", "turn.started", "message.complete", "turn.complete", "turn.interrupted", "turn.error", "error" -> false
            else -> turnHadTool && nextGeneration == generation
        },
        nextPrompt = nextPrompt?.takeIf { it.generation == nextGeneration },
        providerWait = ProviderWait.next(baseChat.providerWait, event, baseChat.running),
        questions = if (nextGeneration > generation && generation >= 0) emptyList() else questions)
    if (event.name == "message.complete" && admission.isNotEmpty() && (
        data.text("outcome") == "steered" || (data.text("outcome") == "cancelled" &&
        data.isNull("execution_generation") && activeAdmission != admission))) {
        return live.copy(queue = live.queue.filterNot { it.key == admission })
    }
    if (suggestion?.suppress == true || decision?.suppressTool == true ||
        event.name.startsWith("tool.") && (data.decisionTool() || data.deckTool()))
        return if (event.name in setOf("tool.start", "tool.started")) live.copy(running = true) else live
    if (step?.hidden == true) return live.copy(running = true)
    val picture = if (event.session == runtime) live.screenshots?.event(when (event.name) {
        "tool.started" -> "tool.start"
        "tool.end" -> "tool.complete"
        else -> event.name
    }, data) else null
    fun stream(role: String, text: String, end: Boolean, replace: Boolean = false): ChatSnapshot {
        val run = data.text("run_id")
        val buffer = live.stream?.takeIf { role == "assistant" && it.matches(run) }
        val pending = live.rows.lastOrNull {
            it.role == role && (buffer?.key == it.key || it.partial && (run.isBlank() || run == it.key))
        }
        val body = when {
            end && (replace || text.isNotBlank()) -> text
            buffer != null -> replyText(buffer.source, streaming = true)
            else -> pending?.text.orEmpty() + text
        }
        val rowId = data.finalRowId().takeIf { end }
        val base = (pending ?: Bubble(buffer?.key ?: run.ifEmpty { id() }, role, "", stamp)).let {
            if (run.isNotBlank() && it.key != run) it.copy(key = run) else it
        }
        val offers = if (role == "assistant" && end) {
            val handled = live.rows.filter { it.role == "tool" }.flatMap { it.comparisons }.mapTo(hashSetOf()) { it.callId }
            data.comparisonOffers(base.key, stamp).filterNot { it.callId in handled }
        } else emptyList()
        val proposals = if (role == "assistant" && end) step?.replies ?: event.sampleWork.filter {
            it.scope.demo && it.scope.profile == thread.profile && it.scope.sessionId == thread.sid
        } else emptyList()
        val next = base.copy(text = body, partial = !end, rowId = rowId, comparisons = offers, workOffers = proposals,
            thinkingSeconds = if (role == "reasoning") data.thinkingSeconds() ?: base.thinkingSeconds else null,
            decisionDemo = event.sampleDecision, suggestionDemo = end && data.optBoolean("sample_suggestions"),
            protectedTurn = base.protectedTurn || offers.isNotEmpty() || proposals.isNotEmpty(),
            reactions = if (end && (data.has("reactions") || data.has("display_metadata"))) reactionList(data) else base.reactions,
            media = if (end && replace && body.isBlank()) emptyList() else base.media).withMedia(data)
        val finished = role == "assistant" && end
        val previous = live.rows.filterNot { it === pending || (run.isNotBlank() && it.key == run && it.role == role) }
        val before = if (finished) previous.settleTools() else previous
        val matchingInterim = if (finished && pending == null && next.text.isNotBlank())
            before.lastOrNull { it.role != "tool" && it.role != "reasoning" }?.takeIf {
                it.commentary && it.text == next.text && it.media == next.media
            } else null
        val result = when {
            body.isBlank() && end && next.media.isEmpty() && offers.isEmpty() && proposals.isEmpty() -> before
            matchingInterim != null -> before.filterNot { it === matchingInterim } + next
            else -> before + next
        }
        return live.copy(rows = result, running = !finished, stream = if (finished) null else live.stream)
    }
    return when (event.name) {
        "message.start", "turn.started" -> {
            val pending = live.queue.singleOrNull { admission.isNotBlank() && it.key == admission }
            val inline = pending?.takeIf { it.text.isNotBlank() && !it.automatic && live.rows.none { row -> row.role == "user" &&
                (row.admission == admission || it.inputId.isNotEmpty() && row.inputId == it.inputId) } }
            val next = if (inline == null) live.rows else live.rows + Bubble(inline.inputId.ifBlank { admission },
                "user", inline.text, stamp, inputId = inline.inputId, admission = admission,
                comparisonReply = inline.comparisonReply, protectedTurn = inline.comparisonReply != null)
            live.copy(rows = next, running = true, activeAdmission = admission, stream = live.stream?.takeUnless { it.sealed },
                nextPrompt = live.startPrompt(event),
                queue = if (pending != null) live.queue - pending else live.queue)
        }
        "message.delta", "message.replace", "message.interim" -> live.applyReplyFrame(event, stamp)
        "message.complete" -> {
            val hasText = data.has("display_content") || !data.isNull("text") || !data.isNull("content") || !data.publicBlock()
            val backendSilent = hermes && data.optBoolean("silent") && !data.has("error") &&
                data.text("status") !in setOf("error", "interrupted")
            val text = if (backendSilent || (hermes && voiceRecordNotice(data))) "" else replyText(data.publicMessage())
            stream("assistant", text, true, replace = hasText).copy(
                questions = live.questions.filter { it.rpcId != null && !it.expired() }, activeAdmission = "",
                queue = if (admission.isBlank()) live.queue else live.queue.filterNot { it.key == admission })
                .finishPrompt(this, event)
        }
        "thinking.delta", "reasoning.started", "turn.finishing" -> live
        "reasoning.delta", "reasoning.available", "reasoning.complete", "thinking.complete" -> {
            if (!live.running || !data.publicBlock()) return live
            val words = when {
                data.has("display_content") -> data.opt("display_content") as? String
                else -> data.opt("text") as? String ?: data.opt("delta") as? String
            }.orEmpty()
            if (words.isEmpty() && event.name == "reasoning.delta") live
            else stream("reasoning", words, event.name != "reasoning.delta")
        }
        "tool.start", "tool.started" -> {
            if (!data.publicBlock()) return live
            val toolKey = data.text("tool_id", "tool_call_id", "id").ifEmpty { id() }
            val offer = data.offer(toolKey, stamp, live = true)
            val protected = offer != null || data.comparisonTool()
            val tool = Bubble(toolKey, "tool",
                if (protected) "Preparing options…" else data.text("summary", "description").ifBlank { "Working…" },
                stamp, data.text("name", "tool_name"), partial = true, protectedTurn = protected, comparisons = listOfNotNull(offer))
            val index = live.rows.currentToolIndex(toolKey)
            when {
                index < 0 -> live.copy(rows = live.rows + tool, running = true)
                !live.rows[index].partial && !live.rows[index].missingResult -> live
                else -> live.copy(rows = live.rows.mapIndexed { i, row -> if (i == index) tool else row }, running = true)
            }
        }
        "tool.progress" -> {
            if (!data.publicBlock()) return live
            val key = data.text("tool_id", "id")
            val at = live.rows.currentToolIndex(key)
            if (at >= 0 && !live.rows[at].partial) return live
            if (at < 0) {
                val tool = Bubble(key.ifEmpty { id() }, "tool",
                    data.text("summary", "description").ifBlank { "Working…" }, stamp, data.text("name", "tool_name"), partial = true)
                live.copy(rows = live.rows + tool, running = true)
            } else {
                live.copy(rows = live.rows.mapIndexed { index, row ->
                    if (index == at && row.protectedTurn && row.role == "tool") row
                    else if (index == at) row.copy(
                        text = data.text("summary", "description").ifBlank { row.text },
                        label = data.text("name", "tool_name").ifBlank { row.label },
                    ) else row
                }, running = true)
            }
        }
        "tool.complete", "tool.end" -> {
            val key = data.text("tool_id", "tool_call_id", "id")
            val at = live.rows.currentToolIndex(key)
            if (at >= 0 && !live.rows[at].partial && !live.rows[at].missingResult) return live
            if (!data.publicBlock()) return live.copy(rows = live.rows.filterIndexed { index, _ -> index != at })
            if (picture != null && picture.callId == key) {
                val row = Bubble(key, "tool", picture.caption, picture.capturedAtMillis ?: stamp, picture.toolName,
                    admission = picture.admissionId.orEmpty(), screenshot = picture)
                return live.copy(rows = if (at < 0) live.rows + row else live.rows.mapIndexed { i, old -> if (i == at) row else old })
            }
            val result = (if (data.has("display_content")) data.publicMessage()
                else data.text("preview", "summary", "result_text", "result", "output")).ifBlank { if (data.optBoolean("error")) "Failed" else "Done" }
            val failed = data.failedTool()
            val proposal = live.rows.getOrNull(at)?.takeIf { it.protectedTurn && it.role == "tool" }
            if (proposal != null || data.comparisonTool()) {
                val offer = proposal?.comparisons.orEmpty()
                val verified = proposal != null && proposal.key == key && key.isNotBlank() &&
                    !data.comparisonVeto() && offer.isNotEmpty() && data.text("name", "tool_name").let {
                        it.isEmpty() || it == proposal.label
                    }
                return live.copy(rows = live.rows.mapIndexed { index, row ->
                    if (index != at || proposal == null) row else row.copy(
                        text = if (verified) "" else "These options are unavailable.",
                        failed = !verified, partial = false, comparisons = if (verified) offer.completed() else emptyList()
                    )
                })
            }
            val ref = ToolOutputRef.parse(data)?.takeIf { it.matches(live.thread) }
            val diff = data.toolDiff(live.rows.getOrNull(at)?.label?.takeIf { it.isNotBlank() } ?: data.text("name", "tool_name"))
            val clipped = result.length > 64_000 || data.optBoolean("truncated")
            if (at < 0 && key.isNotEmpty())
                live.copy(rows = live.rows + Bubble(key, "tool", result.take(64_000), stamp, data.text("name", "tool_name"),
                    failed = failed, toolOutput = ref, inlineDiff = diff, outputClipped = clipped))
            else live.copy(rows = live.rows.mapIndexed { index, row ->
                if (index == at) row.copy(text = result.take(64_000), partial = false, failed = failed, missingResult = false,
                    toolOutput = ref, inlineDiff = diff, outputClipped = clipped) else row
            })
        }
        "approval.request", "approval.pending", "clarify.request", "secret.request", "sudo.request" -> {
            val kind = event.name.substringBefore('.')
            val q = Question.parse(data, runtime, kind, event.rpcId)
            if (q == null && kind != "approval") return live
            // A replacement can keep the RPC handle while changing its public ID.
            // Even an unreadable replacement must retire the old Allow action.
            val family = data.text("family")
            val id = data.text("prompt_id", "request_id")
            val remaining = live.questions.filterNot { old ->
                old.kind == kind && old.family == family &&
                    (old.id == (q?.id ?: id) || kind == "approval" && event.rpcId != null && event.rpcId == old.rpcId)
            }
            if (q == null) live.copy(questions = remaining)
            else live.copy(questions = remaining + q, running = true)
        }
        "request.cancel" -> live.copy(questions = live.questions.filterNot {
            it.rpcId != null && it.rpcId.toString() == data.text("id")
        })
        "approval.cancelled", "approval.resolved", "approval.settled", "clarify.settled", "prompt.resolved", "prompt.expired" -> {
            val kind = when (event.name.substringBefore('.')) {
                "approval" -> "approval"
                "clarify" -> "clarify"
                else -> data.text("kind")
            }
            val prompt = data.text("prompt_id")
            val requests = (data.namesOf("request_ids") + data.text("request_id")).filter(String::isNotBlank)
            val fallback = data.text("id")
            val family = data.text("family")
            val candidates = live.questions.filter { q ->
                // An RPC ID addresses the response socket, never a settlement.
                q.session == runtime && q.serverRequest.isNotEmpty() && (q.generation < 0 || q.generation == nextGeneration) &&
                    (kind.isEmpty() || q.kind == kind) && q.family == family
            }
            val retired = when {
                prompt.isNotEmpty() -> {
                    val exact = candidates.filter { it.id == prompt }
                    // Hermes can report a sidecar request under prompt_id.
                    val matches = exact.ifEmpty { candidates.filter { it.rpcId != null && it.serverRequest == prompt } }
                    listOfNotNull(matches.singleOrNull())
                }
                requests.isNotEmpty() -> candidates.filter { it.serverRequest in requests }
                fallback.isNotEmpty() -> listOfNotNull(candidates.singleOrNull { it.id == fallback || it.serverRequest == fallback })
                else -> emptyList()
            }
            live.copy(questions = live.questions - retired.toSet())
        }
        "turn.interrupted", "turn.complete", "error", "turn.error" -> {
            val run = data.text("run_id")
            val hasText = (event.name == "turn.interrupted" || event.name == "turn.error") &&
                data.has("text") && !data.isNull("text")
            val text = if (hasText) replyText(data.publicMessage()) else ""
            val rows = if (hasText) {
                val pending = live.rows.lastOrNull { it.role == "assistant" && it.partial && (run.isBlank() || it.key == run) }
                val before = live.rows.filterNot { it === pending || (run.isNotBlank() && it.key == run && it.role == "assistant") }
                val settled = before.map { if (it.partial) it.copy(partial = false, comparisons = emptyList()) else it }
                if (text.isBlank()) settled
                else settled + (pending ?: Bubble(run.ifEmpty { id() }, "assistant", "", stamp)).copy(text = text, partial = false)
            } else {
                live.rows.map { if (it.partial) it.copy(partial = false, comparisons = emptyList()) else it }
            }
            live.copy(rows = rows, questions = emptyList(), running = false, activeAdmission = "", stream = null,
                nextPrompt = live.nextPrompt.takeIf { event.name == "turn.complete" })
        }
        "session.info" -> (if (data.opt("running") == false) live.quietStream() else live).copy(
            running = data.optBoolean("running", live.running),
            model = if (data.text("model").isNotBlank()) ModelChoice.parse(data) else live.model,
            queue = (data.optJSONArray("pending_submissions") ?: data.optJSONArray("pending"))?.objects()?.map {
                Queued.parse(it, nextGeneration)
            }?.filter { it.status != "started" } ?: live.queue,
            revision = maxOf(data.optLong("revision", live.revision), live.revision), held = data.optBoolean("queue_held", live.held),
            holdSupported = live.holdSupported || data.opt("queue_held") is Boolean)
        else -> live
    }
}

internal fun ChatSnapshot.alreadyCompleted(data: JSONObject): Boolean {
    val run = data.text("run_id")
    val stored = data.finalRowId()
    if (stored == null && run.isEmpty()) return false
    return rows.any { row ->
        row.role == "assistant" && !row.partial && !row.commentary && stream?.key != row.key && when {
            stored != null && row.rowId != null -> row.rowId == stored
            else -> run.isNotEmpty() && row.key == run
        }
    }
}

internal fun ChatSnapshot.cache(): JSONObject = obj("thread" to thread.json(), "model" to model.json(),
    "messages" to org.json.JSONArray(rows.filterNot {
        it.partial || it.decisionOnly || it.role == "reasoning" || it.comparisons.isNotEmpty() && it.text.isBlank() && it.media.isEmpty()
    }.takeLast(120).map(Bubble::json)))

internal fun cachedSnapshot(data: JSONObject): ChatSnapshot? {
    val thread = ThreadRef.parse(data.child("thread")) ?: return null
    return ChatSnapshot(thread, "", Bubble.history(data), model = ModelChoice.parse(data.child("model")))
}
