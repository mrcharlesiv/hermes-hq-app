package com.hqbot.android.work

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.hqbot.android.FieldCursors
import org.json.JSONObject

/** An open card editor, held by WorkDrafts for one account and Bot. It stays with the version it began from,
 * so the normal save check still finds a change made on another device. */
internal class CardEdit(val board: String, val initial: CardForm, val capture: CardCapture?, val original: JSONObject?) {
    val cursors = FieldCursors()
    var draft by mutableStateOf(initial)
    var base by mutableStateOf(original)
    var conflict by mutableStateOf<JSONObject?>(null)
    /** True while a save has no answer. If the page closes then, the card may already be on the board. */
    var unconfirmed = false
    val dirty get() = draft != (base?.let { CardForm.read(it) } ?: initial)
    override fun toString() = "Card edit"
}
