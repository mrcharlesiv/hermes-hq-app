package com.hqbot.android

import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.text.input.TextFieldValue
import com.hqbot.android.groups.GroupCreations

/** Keeps each field's cursor beside the form that owns its text. The form can still change its text directly. */
internal class FieldCursors {
    private val fields = mutableStateMapOf<String, TextFieldValue>()

    fun value(name: String, text: String): TextFieldValue {
        val saved = fields[name] ?: TextFieldValue()
        return if (saved.text == text) saved else saved.copy(text = text)
    }

    fun update(name: String, text: String, next: TextFieldValue, change: (String) -> Unit) {
        // More than one edit can arrive before the field is drawn again.
        val before = fields[name]?.text ?: text
        fields[name] = next
        if (next.text != text || next.text != before) change(next.text)
    }
}

@Composable
internal fun KeptTextField(
    cursors: FieldCursors, name: String, text: String, change: (String) -> Unit, modifier: Modifier = Modifier,
    label: String = name, minLines: Int = 1, maxLines: Int = Int.MAX_VALUE, singleLine: Boolean = false,
    enabled: Boolean = true, isError: Boolean = false, shape: Shape = OutlinedTextFieldDefaults.shape,
    keyboard: KeyboardOptions = KeyboardOptions.Default, supportingText: (@Composable () -> Unit)? = null,
) {
    OutlinedTextField(cursors.value(name, text), { cursors.update(name, text, it, change) }, modifier,
        label = { androidx.compose.material3.Text(label) }, minLines = minLines,
        maxLines = if (singleLine) 1 else maxLines, singleLine = singleLine, enabled = enabled, isError = isError,
        shape = shape, keyboardOptions = keyboard, supportingText = supportingText)
}

/** The note as it was when editing began. Saving compares it with the gateway's current copy. */
internal class NoteEdit(val star: Star, val entry: LearningEntry) {
    val cursors = FieldCursors()
    var text by mutableStateOf(entry.content)
    fun owns(api: HqApi) = entry.account == api.accountId && entry.profile == api.profile
    override fun toString() = "Note edit"
}

internal class MessageEdit(val plan: TurnPlan) {
    val cursors = FieldCursors()
    var text by mutableStateOf(plan.prompt.text)
    var review by mutableStateOf(plan.kind != RevisionKind.EDIT)
    override fun toString() = "Message edit"
}

internal enum class BotEditPlace { ROSTER, PROFILES }
internal class BotEdit(val place: BotEditPlace) {
    val cursors = FieldCursors()
    var handle by mutableStateOf("")
    var name by mutableStateOf("")
    var description by mutableStateOf("")
    override fun toString() = "Bot edit"
}

/** Open editors for the active account. The view model holds them in memory so rotation and other activity
 * recreation keep them. Never write this text to saved state, disk, logs or a gateway. Cleared with the account. */
internal class RetainedEdits {
    var note by mutableStateOf<NoteEdit?>(null)
    var bot by mutableStateOf<BotEdit?>(null)
    /** By chat key. */
    val messages = mutableStateMapOf<String, MessageEdit>()
    val groups = GroupCreations()

    fun noteFor(api: HqApi) = note?.takeIf { it.owns(api) }

    /** Bots with unsaved words here. They can't be renamed or deleted until the edit is finished. */
    fun dirtyProfiles() = buildSet {
        note?.takeIf { it.text != it.entry.content }?.let { add(it.entry.profile) }
        messages.values.forEach { if (it.text != it.plan.prompt.text) add(it.plan.chat.thread.profile) }
    }

    fun forgetProfile(profile: String) {
        if (note?.entry?.profile == profile) note = null
        groups.forget(profile)
        messages.entries.filter { it.value.plan.chat.thread.profile == profile }.map { it.key }.forEach(messages::remove)
    }

    fun clear() {
        note = null
        bot = null
        messages.clear()
        groups.clear()
    }
}
