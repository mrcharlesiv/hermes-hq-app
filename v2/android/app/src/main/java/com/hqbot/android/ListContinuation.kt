package com.hqbot.android

import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue

/** TextRange and String both count UTF-16 offsets, including for reversed selections. */
private val listMarker = Regex("""^([ \t]*)(?:([-*+•])|([0-9]{1,9})([.)]))[ \t]+(\[[ xX]\][ \t]+)?""")

internal fun TextFieldValue.composerNewline(): TextFieldValue {
    if (composition != null) return this
    val start = selection.min
    val end = selection.max
    val lineStart = text.lastIndexOf('\n', start - 1) + 1
    val lineEnd = text.indexOf('\n', end).let { if (it < 0) text.length else it }
    fun replace(from: Int, to: Int, insert: String) =
        TextFieldValue(text.replaceRange(from, to, insert), TextRange(from + insert.length))

    val match = listMarker.find(text.substring(lineStart, lineEnd))
    if (match == null || start < lineStart + match.value.length) return replace(start, end, "\n")
    val markerEnd = lineStart + match.value.length
    if (text.substring(markerEnd, start).isBlank() && text.substring(end, lineEnd).isBlank())
        return replace(lineStart, lineEnd, "")

    val (indent, bullet, number, delimiter, check) = match.destructured
    val next = bullet.ifEmpty { (number.toInt() + 1).toString() + delimiter }
    return replace(start, end, "\n$indent$next " + if (check.isEmpty()) "" else "[ ] ")
}

/** Only a single line break replacing the current selection. Leave paste, corrections and IME text alone. */
internal fun TextFieldValue.composerEdit(next: TextFieldValue): TextFieldValue {
    val start = selection.min
    if (composition != null || next.composition != null || next.text == text ||
        next.selection != TextRange(start + 1) ||
        next.text.length != text.length - selection.length + 1 || next.text[start] != '\n' ||
        !next.text.regionMatches(0, text, 0, start) ||
        !next.text.regionMatches(start + 1, text, selection.max, text.length - selection.max)) return next
    return composerNewline()
}
