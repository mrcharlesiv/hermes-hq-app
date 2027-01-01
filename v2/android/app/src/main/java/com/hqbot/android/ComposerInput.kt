package com.hqbot.android

import android.view.KeyEvent as AndroidKey
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.NorthEast
import androidx.compose.material.icons.rounded.NorthWest
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.key.*
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

private const val USE_SUGGESTION = "Use Suggestion"
private const val DISMISS_SUGGESTION = "Dismiss Suggestion"
private fun String.atEnd() = TextFieldValue(this, TextRange(length))

@Composable internal fun RowScope.ComposerInput(
    m: HqModel, bot: Bot, draft: Draft, locked: Boolean, swipe: ThinkingSwipe?, promptBlocked: () -> Boolean, send: () -> Unit,
) {
    val account = m.account?.key
    val thread = m.selected?.key ?: return
    val window = LocalWindowInfo.current
    val feedback = LocalHapticFeedback.current
    val returnSends = m.prefs.optBoolean("returnSends")
    // Keep selection and composing spans local. An external edit (restore, command, send) replaces both.
    var editing by remember { mutableStateOf(draft.text.atEnd()) }
    val field = if (editing.text == draft.text) editing else draft.text.atEnd()
    if (field !== editing) SideEffect { editing = field }

    fun current() = !locked && m.account?.key == account && m.selected?.key == thread &&
        m.nav.page == "conversation" && !m.switching && m.draft().text == editing.text
    fun change(next: TextFieldValue) {
        if (!current()) return
        if (next.text != editing.text) m.edit(m.draft().editing().copy(text = next.text))
        editing = next
    }

    fun offer() = if (locked || !window.isWindowFocused || promptBlocked()) null else m.composerPrompt()
    val prompt = if (field.composition == null && field.text.isEmpty()) offer() else null
    val words = prompt?.text
    // A key, tap or accessibility callback may be delivered after another frame or a chat switch.
    fun act(take: Boolean): Boolean {
        if (words == null || !current() || editing.composition != null || offer() !== prompt) return false
        if (take) {
            change(words.atEnd())
            if (m.prefs.optBoolean("haptics", true)) feedback.performHapticFeedback(HapticFeedbackType.TextHandleMove)
        } else {
            val chat = m.chat ?: return false
            m.chats[thread] = chat.copy(nextPrompt = null)
        }
        return true
    }

    fun sendFromKeyboard() {
        // Gboard can keep the last word marked for correction after focus returns.
        // An explicit IME Send or Ctrl/Meta+Enter submits the same visible draft as
        // the send button. Plain Enter still belongs to an active composition.
        if (current() && m.inForeground && m.online &&
            m.activeQuestion == null && m.pendingPicker == null && draft == m.draft() && draft.canSend) send()
    }

    val hint = "Message " + bot.name
    val style = MaterialTheme.typography.bodyLarge.copy(fontSize = 17.sp, lineHeight = 23.sp, letterSpacing = 0.sp)
    var multiline by remember { mutableStateOf(false) }
    BasicTextField(field, { change(editing.composerEdit(it)) },
        modifier = Modifier.weight(1f).then(keyboardField(m, KeyIntent.MESSAGE, !locked && m.nav.page == "conversation"))
            .thinkingPull(swipe?.takeIf { !multiline && '\n' !in field.text && field.composition == null && field.selection.collapsed })
            .onPreviewKeyEvent { event ->
                val native = event.nativeKeyEvent
                val shortcut = native.workspaceKey()?.command == KeyIntent.SEND
                if (!current() || editing.composition != null && !shortcut) return@onPreviewKeyEvent false
                val enter = native.keyCode == AndroidKey.KEYCODE_ENTER || native.keyCode == AndroidKey.KEYCODE_NUMPAD_ENTER
                val down = event.type == KeyEventType.KeyDown
                when {
                    words != null && native.hasNoModifiers() &&
                        (event.key == Key.Tab || event.key == Key.DirectionRight || event.key == Key.Escape) -> {
                        if (down && native.repeatCount == 0) act(event.key != Key.Escape)
                        true
                    }
                    shortcut || enter && native.hasNoModifiers() && returnSends -> {
                        if (down && native.repeatCount == 0 && !draft.uncertain) sendFromKeyboard()
                        true
                    }
                    enter && !event.isCtrlPressed && !event.isMetaPressed && (event.isShiftPressed || event.isAltPressed) -> {
                        if (down) change(editing.composerNewline())
                        true
                    }
                    else -> false
                }
            }.testTag("composer").padding(vertical = 13.dp, horizontal = 3.dp)
            .semantics {
                contentDescription = hint
                if (words != null) {
                    stateDescription = "Suggested message: $words"
                    customActions = listOf(
                        CustomAccessibilityAction(USE_SUGGESTION) { act(true) },
                        CustomAccessibilityAction(DISMISS_SUGGESTION) { act(false) },
                    )
                }
            },
        onTextLayout = { multiline = it.lineCount > 1 },
        maxLines = 6, textStyle = style.copy(color = ink), cursorBrush = SolidColor(accent), enabled = !locked,
        keyboardOptions = KeyboardOptions(imeAction = if (returnSends) ImeAction.Send else ImeAction.Default),
        keyboardActions = KeyboardActions(onSend = { sendFromKeyboard() }),
        decorationBox = { input ->
            Box {
                if (field.text.isEmpty()) Text(words ?: hint, Modifier.clearAndSetSemantics {},
                    style = style, color = muted, maxLines = if (words == null) 1 else 3, overflow = TextOverflow.Ellipsis)
                input()
            }
        })
    // A sibling of the focusable field so taking the offer leaves the soft keyboard as it was.
    if (words != null) {
        IconButton({ act(true) }, Modifier.size(48.dp).testTag("composer.suggestion.take").semantics {
            contentDescription = USE_SUGGESTION
            stateDescription = words
        }) {
            val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
            Icon(if (rtl) Icons.Rounded.NorthEast else Icons.Rounded.NorthWest, null, tint = accent)
        }
    }
}
