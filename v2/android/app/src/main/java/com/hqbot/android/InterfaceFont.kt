@file:OptIn(androidx.compose.ui.text.ExperimentalTextApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.hqbot.android

import android.graphics.Typeface
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalFontFamilyResolver
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.*
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import org.json.JSONObject

internal const val INTERFACE_FONT = "interfaceFont"

// Keep the mobile IDs for shared faces. Offer Android's own families in place
// of named Apple system fonts that aren't distributed with the app.
internal enum class InterfaceFont(val id: String, val label: String) {
    Default("standard", "Default"), Nous("nous", "Nous"), System("system", "System"), Mono("mono", "Monospaced"),
    Barlow("barlowCondensed", "Barlow Condensed"), Bebas("bebasNeue", "Bebas Neue"),
    Casual("casual", "Casual"), Condensed("condensed", "Condensed"), Cursive("cursive", "Cursive"),
    Manrope("manrope", "Manrope"), Outfit("outfit", "Outfit"), Serif("serif", "Serif"),
    Sora("sora", "Sora"), Space("spaceGrotesk", "Space Grotesk");

    fun resolved(skin: String, desktop: Boolean): InterfaceFont = when {
        this != Default -> this
        skin == "cyberpunk" -> Mono
        desktop && skin == "portal" -> Nous
        else -> System
    }

    val family: FontFamily by lazy {
        when (this) {
            Default, System -> FontFamily.Default
            Mono -> FontFamily.Monospace
            Serif -> FontFamily.Serif
            Cursive -> FontFamily.Cursive
            Casual -> FontFamily(Typeface.create("casual", Typeface.NORMAL))
            Condensed -> FontFamily(Typeface.create("sans-serif-condensed", Typeface.NORMAL))
            Nous -> variableFamily(R.font.mona_sans)
            Barlow -> FontFamily(
                Font(R.font.barlow_condensed_regular), Font(R.font.barlow_condensed_medium, FontWeight.Medium),
                Font(R.font.barlow_condensed_semibold, FontWeight.SemiBold), Font(R.font.barlow_condensed_bold, FontWeight.Bold)
            )
            Bebas -> FontFamily(Font(R.font.bebas_neue))
            Manrope -> variableFamily(R.font.manrope)
            Outfit -> variableFamily(R.font.outfit)
            Sora -> variableFamily(R.font.sora)
            Space -> variableFamily(R.font.space_grotesk)
        }
    }
}

private fun variableFamily(resource: Int) = FontFamily(listOf(
    FontWeight.Normal, FontWeight.Medium, FontWeight.SemiBold, FontWeight.Bold,
).map { Font(resource, it, variationSettings = FontVariation.Settings(FontVariation.weight(it.weight))) })

internal fun JSONObject.interfaceFont() =
    InterfaceFont.entries.firstOrNull { it.id == text(INTERFACE_FONT) } ?: InterfaceFont.Default

// Material components and plain Text inherit the same mobile type scale. An
// explicit monospace style on code, technical output or keys still wins.
internal fun InterfaceFont.typography(): Typography {
    val mobile = Typography()
    val title = if (this == InterfaceFont.Nous) variableFamily(R.font.oswald) else family
    return mobile.copy(
        displayLarge = mobile.displayLarge.copy(fontFamily = title),
        displayMedium = mobile.displayMedium.copy(fontFamily = title),
        displaySmall = mobile.displaySmall.copy(fontFamily = title),
        headlineLarge = mobile.headlineLarge.copy(fontFamily = title),
        headlineMedium = mobile.headlineMedium.copy(fontFamily = title),
        headlineSmall = mobile.headlineSmall.copy(fontFamily = title),
        titleLarge = mobile.titleLarge.copy(fontFamily = title),
        titleMedium = mobile.titleMedium.copy(fontFamily = family, fontSize = 17.sp, letterSpacing = 0.sp),
        titleSmall = mobile.titleSmall.copy(fontFamily = family, fontSize = 15.sp, letterSpacing = 0.sp),
        bodyLarge = mobile.bodyLarge.copy(fontFamily = family, fontSize = 17.sp, lineHeight = 22.sp, letterSpacing = 0.sp),
        bodyMedium = mobile.bodyMedium.copy(fontFamily = family, fontSize = 15.sp, lineHeight = 20.sp, letterSpacing = 0.sp),
        bodySmall = mobile.bodySmall.copy(fontFamily = family, fontSize = 13.sp, lineHeight = 18.sp, letterSpacing = 0.sp),
        labelLarge = mobile.labelLarge.copy(fontFamily = family, fontSize = 15.sp, letterSpacing = 0.sp),
        labelMedium = mobile.labelMedium.copy(fontFamily = family, fontSize = 13.sp, letterSpacing = 0.sp),
        labelSmall = mobile.labelSmall.copy(fontFamily = family, letterSpacing = 0.sp),
    )
}

@Composable
internal fun bodyTypeface(): Typeface {
    val body = MaterialTheme.typography.bodyLarge
    return LocalFontFamilyResolver.current.resolve(body.fontFamily, body.fontWeight ?: FontWeight.Normal).value as Typeface
}

@Composable
internal fun InterfaceFontPicker(m: HqModel) {
    val owner = m.account?.key
    var show by remember(owner) { mutableStateOf(false) }
    val current = m.prefs.interfaceFont()
    SettingAnchor(m, "appearance", INTERFACE_FONT) {
        LinkRow("Interface Font", detail = current.label, onClick = { show = true })
    }
    if (!show) return
    val skin = m.prefs.activeSkin(m.engine).id
    val desktop = m.prefs.optBoolean(DESKTOP_LOOK)
    WorkspaceSheet({ show = false }) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("Interface Font", Modifier.weight(1f), style = MaterialTheme.typography.titleLarge)
            ActionIcon("Close", Icons.Rounded.Close) { show = false }
        }
        LazyColumn(Modifier.fillMaxWidth().testTag("font.options").selectableGroup(), contentPadding = PaddingValues(bottom = 12.dp)) {
            items(InterfaceFont.entries, key = { it.id }) { font ->
                val active = current == font
                Row(Modifier.fillMaxWidth().testTag("font." + font.id)
                    .selectable(active, role = Role.RadioButton) {
                        show = false
                        if (m.account?.key == owner && !m.switching && m.nav.page == "appearance")
                            m.set(INTERFACE_FONT, font.id.takeUnless { font == InterfaceFont.Default })
                    }.heightIn(min = 50.dp).padding(horizontal = 20.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    Text(font.label, Modifier.weight(1f), fontFamily = font.resolved(skin, desktop).family)
                    if (active) Icon(Icons.Rounded.Check, null, tint = accent)
                }
            }
        }
    }
}
