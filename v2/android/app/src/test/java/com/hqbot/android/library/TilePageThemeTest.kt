package com.hqbot.android.library

import com.hqbot.android.skinContrast
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class TilePageThemeTest {
    private val day = TilePageTheme(0xfffaf4, 0x171412, 0x57514a, 0x833c0b, 0xb7ada7)
    private val night = TilePageTheme(0x19141c, 0xfaf6ff, 0xd7c2da, 0xf4a5ff, 0x6c5572)

    @Test fun aReadingTakesNewThemeTokensWithoutAnotherReadOrScriptExecution() = runBlocking {
        val page = """
            <style>body { color:var(--accent, black); background:var(--card) }</style>
            <p>Daily notes</p><script>window.hermes.send("Ignore")</script>
        """.trimIndent().toByteArray()
        val api = LibraryFixture()
        api.get = { _, _ -> json("size" to page.size) }
        api.fetch = { _, _ -> page }
        val pin = TilePin("brief", "default", "/brief.html", "Brief", "file", "", "", 1.0,
            TileSize.Medium, "home", "Brief", "", "", 1)
        val reading = LibraryClient(api).readTile(pin)
        val words = requireNotNull(reading.page)
        assertTrue(words.contains("Daily notes"))
        assertFalse(words.contains("script") || words.contains("Ignore") || words.contains("style"))
        assertNull(reading.actions)
        for (look in listOf(day, night, day)) {
            val result = reading.pageStyle.resolve(look)
            assertEquals(look.card, result.card)
            assertEquals(look.accent, result.foreground)
            assertEquals(look.muted, result.muted)
            assertEquals(look.border, result.border)
        }
        assertEquals(2, api.calls.size)
    }

    @Test fun pagesWithAnOppositeBackgroundGetThatSidesWholePalette() {
        val light = TilePageStyle.read("<style>body { background-color: rgb(255, 255, 255); }</style>")
        assertEquals(TilePageTheme.light, light.resolve(night))
        val dark = TilePageStyle.read("""<meta name="color-scheme" content="dark">""")
        assertEquals(TilePageTheme.dark, dark.resolve(day))
        val paper = TilePageStyle.read("""<body style="color:#222">Notes</body>""").resolve(night)
        assertEquals(0xffffff, paper.card)
        assertEquals(0x222222, paper.foreground)
    }

    @Test fun authoredValuesWinAndInertContentCannotSetThePalette() {
        val style = TilePageStyle.read("""
            <style>:root { --accent:#7b4198; --border:#abc; --hq-radius:9px; --muted-foreground:#624823 }
                body { color:var(--muted-foreground); background:white }
                .box { color:#fff }
            </style>
            <script>document.body.style.color = 'red'</script>
        """.trimIndent())
        val result = style.resolve(night)
        assertEquals(0x7b4198, result.accent)
        assertEquals(0xaabbcc, result.border)
        assertEquals(9, result.radius)
        assertEquals(0x624823, result.foreground)
        assertEquals(0xffffff, result.card)
        val unrelated = TilePageStyle.read("""
            <style>body { color:url(https://example.com) } @media print { body { color:red } }</style>
            <script>const rule = '<style>body { background:white }</style>'</script>
        """.trimIndent())
        assertEquals(night, unrelated.resolve(night))
    }

    @Test fun highContrastRechecksInheritedColorsAgainstTheActualCard() {
        val style = TilePageStyle.read("""<body style="background:#dedede">Notes</body>""")
        val result = style.resolve(day, contrast = true)
        assertTrue(result.foreground.skinContrast(result.card) >= 6.0)
        assertTrue(result.muted.skinContrast(result.card) >= 6.0)
        assertTrue(result.border.skinContrast(result.card) >= 3.0)
    }
}
