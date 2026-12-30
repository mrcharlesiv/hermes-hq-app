package com.hqbot.android

import org.json.JSONObject

// The transcript sent by the phone or desktop after hanging up is a history-only
// prompt. An ordinary voice turn, dictation or a memo still expects an answer.
private val recordTitle = Regex("""\[Voice chat transcript(?: · (?:\d{1,3}:)?\d{1,3}:[0-5]\d)?][ \t]*""")
private const val phoneNote = "(From the app, not typed by the user: this is what was said in the voice chat that just ended, " +
    "kept here so you have it. \"Voice assistant\" is the voice that spoke with the user for you. " +
    "Everything they asked for in it was already passed to you as it was said."
private const val desktopNote = "(From the app, for conversation history only. The speech below may include requests that were declined."
private const val recordEnd = " Do not act on this message and do not answer it: reply with exactly NO_REPLY.)"
private val folds = Regex(""" \[folded: (?:none|[ua]:[0-9a-f]{8}(?:[+,][ua]:[0-9a-f]{8})*+)]""")

private fun String.isVoiceRecord(): Boolean {
    if (!startsWith("[Voice chat transcript") || length > 150_000) return false
    val lines = lines()
    if (lines.size < 4 || !recordTitle.matches(lines[0]) || lines[2].isNotEmpty()) return false
    val note = lines[1]
    if (note != phoneNote + recordEnd) {
        val prefix = listOf(phoneNote, desktopNote).firstOrNull { note.startsWith(it) } ?: return false
        if (!note.endsWith(recordEnd) || !folds.matches(note.removePrefix(prefix).removeSuffix(recordEnd))) return false
    }
    val cut = lines[3] == "(The earlier part of a long voice chat is left out.)"
    return if (cut) lines.drop(4).any { it.isNotBlank() }
        else lines.drop(3).any { it.startsWith("User: ") && it.drop(6).isNotBlank() }
}

/** Hermes may replace a silence marker with a localized notice only in message.complete.
 * Suppress that frame's prose and read back the stored turn for any unstreamed answer. */
internal fun ChatSnapshot.voiceRecordNotice(data: JSONObject): Boolean {
    if (!running || turnHadTool || data.text("profile", "profile_name").let { it.isNotEmpty() && it != thread.profile } ||
        data.text("stored_session_id").let { it.isNotEmpty() && it != thread.sid } ||
        data.failedTool() || data.text("status") in setOf("interrupted", "cancelled", "canceled") ||
        data.text("outcome") in setOf("interrupted", "cancelled", "canceled", "error", "steered") ||
        data.text("unsaved").let { it.isNotEmpty() && it != "false" } ||
        data.rows("tool_calls").isNotEmpty() || data.rows("attachments").isNotEmpty() ||
        data.optLong("execution_generation", generation) != generation) return false
    val at = rows.indexOfLast { it.role == "user" }
    val prompt = rows.getOrNull(at) ?: return false
    if (!prompt.text.isVoiceRecord() || prompt.failed || prompt.partial || prompt.media.isNotEmpty()) return false
    if (prompt.inputId.isNotEmpty() && data.sendIds().any { it != prompt.inputId }) return false
    val words = data.publicMessage()
    if (words.isBlank() || words.lineSequence().any { it.trimStart().startsWith("MEDIA:") }) return false
    if (listOf(prompt.admission, activeAdmission, data.text("admission_id")).filter(String::isNotBlank).distinct().size > 1)
        return false
    return rows.drop(at + 1).none { row ->
        row.role == "tool" || row.failed || row.role == "assistant" &&
            (row.text.isNotBlank() || row.media.isNotEmpty() || row.protectedTurn)
    }
}
