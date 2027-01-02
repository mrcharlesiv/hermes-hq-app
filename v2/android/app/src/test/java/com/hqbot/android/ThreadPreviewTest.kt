package com.hqbot.android

import org.junit.Assert.*
import org.junit.Test

class ThreadPreviewTest {
    @Test fun formattingMarkersLeaveOnlyTheirWords() {
        assertEquals("Open Friday at noon.", threadPreview("**Open Friday** at *noon*."))
        assertEquals("Plan Hang the prints Label them", threadPreview("# Plan\n\n- Hang the ~~prints~~\n- Label __them__"))
        assertEquals("See the guide", threadPreview("See [the guide](https://example.com/guide)"))
        assertEquals("One line then another", threadPreview("One line\nthen  \nanother"))
        assertEquals("", threadPreview(" \n "))
    }

    @Test fun literalMarkersAndCodeStayAsWritten() {
        assertEquals("Cut 2 * 3 * 4 panels", threadPreview("Cut 2 * 3 * 4 panels"))
        assertEquals("Keep *these* stars", threadPreview("Keep \\*these\\* stars"))
        assertEquals("Run a ** b for file_name_here", threadPreview("Run `a ** b` for file_name_here"))
        assertEquals("val x = a * b", threadPreview("```kotlin\nval x = a * b\n```"))
    }

    @Test fun theLimitCountsWhatIsShownAndNeverSplitsAnEmoji() {
        assertEquals("Open Fri", threadPreview("**Open Friday**", 8))
        assertEquals("🎨🎨", threadPreview("**🎨🎨🎨**", 2))
    }
}
