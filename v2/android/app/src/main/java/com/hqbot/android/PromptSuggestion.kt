package com.hqbot.android

import com.hqbot.android.suggestions.SuggestionScope
import com.hqbot.android.suggestions.belongsTo
import com.hqbot.android.suggestions.failed
import com.hqbot.android.suggestions.visible
import org.json.JSONObject

internal const val SUGGEST_NEXT_MESSAGE = "suggestNextMessage"
internal const val SUGGEST_NEXT_TITLE = "Suggest Next Message"

/** One live Hermes turn, never a history row, saved prompt or draft. See vendor/hermes/prompt-suggestion.ts. */
internal data class PromptSuggestion(
    val scope: SuggestionScope, val generation: Long, val subscription: String, val epoch: String,
    val turn: String, val after: ThreadAnchor? = null, val text: String? = null,
) {
    override fun toString() = "PromptSuggestion"

    fun owns(chat: ChatSnapshot) = scope == chat.suggestions?.scope && generation == chat.generation &&
        subscription == chat.subscription && epoch == chat.replayEpoch && scope.sessionId == chat.thread.sid &&
        scope.profile == chat.thread.profile && scope.runtimeSessionId == chat.runtime && chat.runtime.isNotBlank()

    fun current(chat: ChatSnapshot) = owns(chat) && chat.latestReply()?.let { after?.matches(it) } == true
}

private fun ChatSnapshot.latestReply() = rows.lastOrNull { it.role != "tool" && it.role != "reasoning" }
    ?.takeIf { it.role == "assistant" && !it.partial && !it.commentary && !it.failed }

private fun Bubble.anchor(thread: ThreadRef) = ThreadAnchor(thread.sid, key, rowId)

private fun ChatSnapshot.promptFrame(event: GatewayEvent, scope: SuggestionScope): Boolean {
    val data = event.payload
    if (event.session != runtime || scope.runtimeSessionId != runtime || scope.demo ||
        scope.sessionId.startsWith("room:") || scope.sessionId != thread.sid || scope.profile != thread.profile ||
        !data.isNull("subscription_id") && data.opt("subscription_id") != subscription ||
        !data.isNull("replay_epoch") && data.opt("replay_epoch") != replayEpoch) return false
    if (!data.isNull("execution_generation")) {
        val value = data.opt("execution_generation")
        if (value !is Int && value !is Long || (value as Number).toLong() != generation) return false
    }
    return runCatching { data.belongsTo(scope) && data.publicBlock() && !data.failed() }.getOrDefault(false)
}

internal fun ChatSnapshot.startPrompt(event: GatewayEvent): PromptSuggestion? {
    // Only an authenticated Hermes snapshot has this scope. A start without an ID retires the prior turn.
    if (event.name == "turn.started") return nextPrompt?.takeIf { it.after == null }
    val scope = suggestions?.scope ?: return null
    val turn = event.payload.opt("turn_id") as? String ?: return null
    if (turn.isBlank() || !promptFrame(event, scope)) return null
    return PromptSuggestion(scope, generation, subscription, replayEpoch, turn)
}

internal fun ChatSnapshot.finishPrompt(before: ChatSnapshot, event: GatewayEvent): ChatSnapshot {
    val prompt = nextPrompt ?: return this
    val data = event.payload
    val reply = latestReply()
    // A hidden, failed or empty completion can't attach the offer to a previous reply.
    val valid = prompt.after == null && prompt.owns(this) && reply != null && reply !== before.latestReply() &&
        promptFrame(event, prompt.scope) && (data.isNull("turn_id") || data.opt("turn_id") == prompt.turn) &&
        data.text("outcome") !in setOf("steered", "cancelled", "interrupted", "failed")
    return copy(nextPrompt = if (valid) prompt.copy(after = reply?.anchor(thread)) else null)
}

/** This frame owns no message, queue, card or activity data. Only advance its own subscription cursor. */
internal fun ChatSnapshot.receivePrompt(event: GatewayEvent): ChatSnapshot {
    val prompt = nextPrompt ?: return this
    val data = event.payload
    if (!promptFrame(event, prompt.scope) || !prompt.current(this) ||
        data.opt("turn_id") != prompt.turn || data.has("display_content") ||
        !runCatching { data.visible() }.getOrDefault(false)) return this
    val words = (data.opt("text") as? String)?.trim()?.takeIf { it.isNotEmpty() } ?: return this
    return copy(nextPrompt = prompt.copy(text = words), sequence = maxOf(sequence, event.sequence))
}

/** A refresh may replace the local run key with the stored row ID. Never revive a retired runtime. */
internal fun ChatSnapshot.keepPromptFrom(previous: ChatSnapshot?): ChatSnapshot {
    val prompt = previous?.nextPrompt ?: return this
    if (running || !prompt.current(previous) || !prompt.owns(this)) return this
    val old = previous.latestReply() ?: return this
    val now = latestReply() ?: return this
    if (prompt.after?.matches(now) != true) {
        // Without two stored IDs, allow the same words only when the preceding request hasn't moved.
        if (old.rowId != null && now.rowId != null || old.text.isEmpty() || now.text != old.text ||
            previous.rows.lastOrNull { it.role == "user" }?.key != rows.lastOrNull { it.role == "user" }?.key) return this
    }
    return copy(nextPrompt = prompt.copy(after = now.anchor(thread)))
}

internal fun ChatSnapshot.offeredPrompt(prefs: JSONObject, draft: Draft): PromptSuggestion? {
    val prompt = nextPrompt ?: return null
    if (prefs.opt(SUGGEST_NEXT_MESSAGE) != true || prompt.text == null || thread.archived ||
        thread.explicitlyRestricted || running || held || queue.isNotEmpty() || questions.isNotEmpty() ||
        activeAdmission.isNotEmpty() || providerWait != null || !draft.empty || draft.uncertain ||
        draft.recording != null || draft.voice || draft.seed.isNotEmpty() || !prompt.current(this)) return null
    return prompt
}

internal fun HqModel.composerPrompt(): PromptSuggestion? {
    val state = chat ?: return null
    val offer = state.offeredPrompt(prefs, draft()) ?: return null
    val gateway = api as? HermesGateway ?: return null
    val ref = selected ?: return null
    if (engine != Engine.HERMES || readOnly || gateway.readOnly || !offer.scope.matches(gateway) ||
        !currentGateway(gateway) || !focused || nav.page != "conversation" || ref.key != state.thread.key ||
        ref.archived || ref.explicitlyRestricted || bot?.let { it.primaryChat == ref.sid && it.primaryRestricted } == true ||
        switching || changing || credentialsForm || pendingExit != null || share != null ||
        composing || keyboard.help || keyboard.newWith || memoFor == ref.key ||
        activeMemo != null || pendingPicker != null || activeQuestion != null || loading[ref.key] == true ||
        sending[ref.key] == true || ref.key in transfers || unconfirmed.values.any { it.thread.key == ref.key }) return null
    return offer
}
