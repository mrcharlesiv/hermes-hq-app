package com.hqbot.android

import org.junit.Assert.*
import org.junit.Test

class InterfaceFontTest {
    @Test fun aNamedFontOpensOneLocalControlOnBothGateways() {
        for (engine in Engine.entries) {
            val pages = Directory.shown(engine, obj())
            for (term in InterfaceFont.entries.map { it.label } + listOf("typeface", "typography", "Mona Sans", "Oswald")) {
                val hit = searchControls(term, pages, engine).single { it.key == INTERFACE_FONT }
                assertEquals("appearance", hit.page)
                assertEquals(listOf("more", "settings", "appearance"), Directory.path(Directory[hit.page]!!))
            }
        }
        assertTrue(SharedDoc.entries.none { INTERFACE_FONT in it.localKeys })
    }

    @Test fun fontsRespectTheThemeAndExplicitSystemChoiceWithoutChangingScale() {
        assertEquals(InterfaceFont.Mono, InterfaceFont.Default.resolved("cyberpunk", false))
        assertEquals(InterfaceFont.Nous, InterfaceFont.Default.resolved("portal", true))
        assertEquals(InterfaceFont.System, InterfaceFont.Default.resolved("portal", false))
        assertEquals(InterfaceFont.System, InterfaceFont.System.resolved("cyberpunk", false))
        for (font in InterfaceFont.entries) {
            val prefs = obj(INTERFACE_FONT to font.id, "scale" to 1.25, SKIN to "paper", "theme" to "light", "markdown" to false)
            val restored = restorePreferences(exportPreferences(prefs))
            assertEquals(font, restored.interfaceFont())
            assertEquals(1.25, restored.getDouble("scale"), .001)
            assertEquals("paper", restored.activeSkin(Engine.DEMO).id)
            assertEquals(InterfaceFont.Default, restored.resetAppearance().interfaceFont())
            assertFalse(restored.resetAppearance().getBoolean("markdown"))
        }
        val invalid = obj(INTERFACE_FONT to "not-a-font")
        assertEquals(InterfaceFont.Default, invalid.interfaceFont())
        assertThrows(IllegalArgumentException::class.java) { restorePreferences(exportPreferences(invalid)) }
    }

    @Test fun dimmingPreservesTheStrongerAccessibilityPreferences() {
        assertTrue(SheetLook().opacity < SheetLook(contrast = true).opacity)
        assertEquals(.94f, SheetLook(solid = true, contrast = true).opacity, .001f)
    }
}
