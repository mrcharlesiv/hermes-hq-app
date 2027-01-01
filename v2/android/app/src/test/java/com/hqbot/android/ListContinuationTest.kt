package com.hqbot.android

import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import org.junit.Assert.*
import org.junit.Test

class ListContinuationTest {
    private fun field(text: String, from: Int = text.length, to: Int = from) = TextFieldValue(text, TextRange(from, to))

    @Test fun bulletsIndentNumbersAndChecklistCarryForward() {
        for (bullet in "-*+•") {
            assertEquals(field("$bullet milk\n$bullet "), field("$bullet milk").composerNewline())
        }
        assertEquals(field("Intro\n  9) One\n  10) "), field("Intro\n  9) One").composerNewline())
        assertEquals(field("\t* [X] done\n\t* [ ] "), field("\t* [X] done").composerNewline())
        assertEquals(field("3. [ ] plan\n4. [ ] "), field("3. [ ] plan").composerNewline())
        assertEquals(field("999999999. a\n1000000000. "), field("999999999. a").composerNewline())
    }

    @Test fun blankItemRemovesTheWholeMarkerOnly() {
        for (marker in listOf("- ", "  - ", "2. ", "• [x] ", "\t+ [ ]  ")) {
            assertEquals(field("First\n"), field("First\n$marker").composerNewline())
        }
        assertEquals(field(""), field("  - text", 4, 8).composerNewline())
        assertEquals(field("First\n\nLast", 6), field("First\n- \nLast", 8).composerNewline())
    }

    @Test fun splitAndReversedSelectionsCountUtf16Units() {
        assertEquals(field("- 🚀\n- 🚀", 7), field("- 🚀🚀", 4).composerNewline())
        assertEquals(field("- milk\n- eggs", 9), field("- milkeggs", 6).composerNewline())
        assertEquals(field("- milk\n- eggs", 9), field("- milk and eggs", 11, 6).composerNewline())
        assertEquals(field("1. a\n2. b\n3. c", 13), field("1. a\n2. bc", 9).composerNewline())
    }

    @Test fun ordinaryLinesAndCaretsInsideMarkersKeepOrdinaryNewlines() {
        for (line in listOf("", "Notes", "-milk", "1.5 litres", "1234567890. ten", "a + b")) {
            assertEquals(field("$line\n"), field(line).composerNewline())
        }
        assertEquals(field("-\n milk", 2), field("- milk", 1).composerNewline())
        assertEquals(field("a\nd", 2), field("abcd", 1, 3).composerNewline())
    }

    @Test fun onlyASingleNewlineAtTheCurrentSelectionIsExpanded() {
        val start = field("- one")
        assertEquals(field("- one\n- "), start.composerEdit(field("- one\n")))
        assertEquals(field("- a\n- d", 6), field("- abcd", 3, 5).composerEdit(field("- a\nd", 4)))
        val paste = field("- one\n- two\n")
        assertSame(paste, start.composerEdit(paste))
        val correction = field("- new\n")
        assertSame(correction, start.composerEdit(correction))
        val selectBreak = field("- one\nmore", 5, 6)
        val moveCaret = selectBreak.copy(selection = TextRange(6))
        assertSame(moveCaret, selectBreak.composerEdit(moveCaret))
        val composed = start.copy(composition = TextRange(2, 5))
        assertSame(composed, composed.composerNewline())
        val committed = field("- one\n")
        assertSame(committed, composed.composerEdit(committed))
        val pending = committed.copy(composition = TextRange(2, 6))
        assertSame(pending, start.composerEdit(pending))
    }
}
