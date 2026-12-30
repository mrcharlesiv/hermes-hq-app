package com.hqbot.android.library

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.hqbot.android.LocalSheetLook
import com.hqbot.android.blendSkin
import com.hqbot.android.livetiles.parseTileDocument
import com.hqbot.android.paintColor
import com.hqbot.android.readableOn
import com.hqbot.android.skinRgb

/** Android displays an inert native reading. Only plain colors and HQ color references survive
 * the read, never stylesheet text, URLs or scripts. Resolve them again in each drawing's theme. */
internal data class TilePageTheme(
    val card: Int, val foreground: Int, val muted: Int, val accent: Int, val border: Int, val radius: Int = 16
) {
    fun color(name: String) = when (name) {
        "--card" -> card
        "--foreground" -> foreground
        "--muted-foreground" -> muted
        "--accent" -> accent
        "--border" -> border
        else -> null
    }

    companion object {
        // Standard colors for a page that paints the opposite background (phone-tile-theme).
        val light = TilePageTheme(0xffffff, 0x1c1c1c, 0x626262, 0x1476dd, 0xffffff.blendSkin(0x1c1c1c, 0x22 / 255.0))
        val dark = TilePageTheme(0x202020, 0xf5f5f5, 0xa6a6a6, 0x419dff, 0x202020.blendSkin(0xf5f5f5, 0x17 / 255.0))
    }
}

private fun Int.shade() = (.299 * (this shr 16 and 255) + .587 * (this shr 8 and 255) + .114 * (this and 255)) / 255

private val hex = Regex("#(?:[0-9a-f]{3}|[0-9a-f]{6})")
private val rgb = Regex("""rgb\(\s*(\d{1,3})[,\s]+(\d{1,3})[,\s]+(\d{1,3})\s*\)""")
private val variable = Regex("""var\(\s*(--[a-z-]+)\s*(?:,[^()]*)?\)""")

private fun literal(value: String): Int? = when {
    value == "white" -> 0xffffff
    value == "black" -> 0
    hex.matches(value) -> value.drop(1).let { digits ->
        (if (digits.length == 3) digits.map { "$it$it" }.joinToString("") else digits).toInt(16)
    }
    else -> rgb.matchEntire(value)?.groupValues?.drop(1)?.map { it.toInt() }
        ?.takeIf { channels -> channels.all { it <= 255 } }?.fold(0) { acc, channel -> acc * 256 + channel }
}

internal class TilePageStyle private constructor(
    private val colors: Map<String, Int> = emptyMap(),
    private val references: Map<String, String> = emptyMap(),
    private val dark: Boolean? = null,
    private val radius: Int? = null
) {
    fun resolve(app: TilePageTheme, contrast: Boolean = false): TilePageTheme {
        fun authored(name: String): Int? = colors[name] ?: references[name]?.let(colors::get)
        val background = authored("background") ?: authored("--card")
        val ink = authored("color") ?: authored("--foreground")
        val appDark = app.card.shade() < .5
        // Dark text written for paper needs white even in a dark app.
        val paper = appDark && ink != null && ink.shade() < .36
        val side = background?.let { it.shade() < .5 } ?: dark ?: (appDark && !paper)
        val base = when {
            side == appDark -> app
            side -> TilePageTheme.dark
            else -> TilePageTheme.light
        }
        fun value(name: String) = authored(name) ?: references[name]?.let(base::color)
        val card = value("background") ?: value("--card") ?: base.card
        val ratio = if (contrast) 6.0 else 4.5
        val palette = TilePageTheme(
            card,
            value("--foreground") ?: base.foreground.readableOn(card, ratio),
            value("--muted-foreground") ?: base.muted.readableOn(card, ratio),
            value("--accent") ?: base.accent.readableOn(card, 3.0),
            value("--border") ?: if (contrast) base.border.readableOn(card, 3.0) else base.border,
            radius ?: app.radius
        )
        val text = colors["color"] ?: references["color"]?.let(palette::color) ?: return palette
        return palette.copy(foreground = text)
    }

    companion object {
        val plain = TilePageStyle()

        /** Only document-level declarations apply to Android's text reading. Keep parsing bounded
         * and skip nested rules rather than applying a conditional color in both appearances. */
        fun read(html: String): TilePageStyle {
            if (!html.contains("style", ignoreCase = true) && !html.contains("color-scheme", ignoreCase = true)) return plain
            val doc = try { parseTileDocument(html) } catch (_: Exception) { return plain }
            val colors = mutableMapOf<String, Int>()
            val refs = mutableMapOf<String, String>()
            var radius: Int? = null
            fun scheme(value: String) = when (value.trim().lowercase()) {
                "light", "only light" -> false
                "dark", "only dark" -> true
                else -> null
            }
            var dark = scheme(doc.selectFirst("meta[name=color-scheme]")?.attr("content").orEmpty())
            fun declarations(text: String) {
                for (rule in text.splitToSequence(';')) {
                    if (rule.length > 256 || ':' !in rule) continue
                    val name = rule.substringBefore(':').trim().lowercase().let { if (it == "background-color") "background" else it }
                    val value = rule.substringAfter(':').trim().lowercase().removeSuffix("!important").trim()
                    when (name) {
                        "color-scheme" -> dark = scheme(value)
                        "--hq-radius" -> radius = value.removeSuffix("px").toIntOrNull()?.coerceIn(0, 32)
                        "color", "background", "--card", "--foreground", "--muted-foreground", "--accent", "--border" -> {
                            val ref = variable.matchEntire(value)?.groupValues?.get(1)
                            val color = literal(value)
                            if (color != null) {
                                refs.remove(name)
                                colors[name] = color
                            } else if (ref != null && TilePageTheme.light.color(ref) != null) {
                                colors.remove(name)
                                refs[name] = ref
                            }
                        }
                    }
                }
            }
            var budget = 64_000
            for (style in doc.select("style")) {
                val css = style.data().take(budget)
                budget -= css.length
                var depth = 0
                var from = 0
                var root = false
                for ((index, c) in css.withIndex()) {
                    if (c == '{' && depth++ == 0) {
                        root = css.substring(from, index).split(',').any {
                            it.trim().lowercase() in setOf(":root", "body", "html", "*")
                        }
                        from = index + 1
                    } else if (c == '}' && depth > 0 && --depth == 0) {
                        if (root) declarations(css.substring(from, index))
                        from = index + 1
                    }
                }
                if (budget == 0) break
            }
            declarations(doc.selectFirst("html")?.attr("style").orEmpty().take(4096))
            declarations(doc.body().attr("style").take(4096))
            return TilePageStyle(colors, refs, dark, radius)
        }
    }
}

@Composable
internal fun TileReading.pageTheme(): TilePageTheme {
    val colors = MaterialTheme.colorScheme
    val app = TilePageTheme(colors.surfaceContainerLow.skinRgb, colors.onSurface.skinRgb,
        colors.onSurfaceVariant.skinRgb, colors.primary.skinRgb, colors.outlineVariant.skinRgb)
    return pageStyle.resolve(app, LocalSheetLook.current.contrast)
}

@Composable
internal fun TilePagePanel(theme: TilePageTheme, modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    Surface(modifier.fillMaxWidth(), color = theme.card.paintColor, contentColor = theme.foreground.paintColor,
        shape = RoundedCornerShape(theme.radius.dp), border = BorderStroke(1.dp, theme.border.paintColor)) {
        Column(Modifier.padding(10.dp), verticalArrangement = Arrangement.spacedBy(4.dp), content = content)
    }
}

@Composable
internal fun TilePageExcerpt(pin: TilePin, reading: TileReading, text: AnnotatedString, lines: Int, snapshot: Boolean = false) {
    val theme = reading.pageTheme()
    TilePagePanel(theme, if (snapshot) Modifier.fillMaxSize() else Modifier) {
        Text(pin.name, style = if (snapshot) MaterialTheme.typography.titleLarge else MaterialTheme.typography.titleSmall,
            color = theme.foreground.paintColor, maxLines = 2, overflow = TextOverflow.Ellipsis)
        if (text.isBlank()) Text("Static page", color = theme.muted.paintColor, style = MaterialTheme.typography.bodySmall)
        else Text(text, maxLines = lines, overflow = TextOverflow.Ellipsis, color = theme.foreground.paintColor,
            style = if (snapshot) MaterialTheme.typography.bodyLarge else MaterialTheme.typography.bodySmall)
    }
}
