@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.hqbot.android

import android.content.ClipboardManager
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.roundToInt

private class AddAction(val title: String, val icon: ImageVector, val run: () -> Unit)

// Android's photo picker owns recent photos and the selection confirmation.
// Only inspect clipboard metadata until the user chooses Paste Image.
@Composable
private fun offersImagePaste(): Boolean {
    val clipboard = LocalContext.current.getSystemService(ClipboardManager::class.java) ?: return false
    val focused = LocalWindowInfo.current.isWindowFocused
    var image by remember { mutableStateOf(false) }
    DisposableEffect(clipboard, focused) {
        fun refresh() {
            image = focused && runCatching { clipboard.primaryClipDescription?.hasMimeType("image/*") == true }
                .getOrDefault(false)
        }
        val listener = ClipboardManager.OnPrimaryClipChangedListener { refresh() }
        if (focused) clipboard.addPrimaryClipChangedListener(listener)
        refresh()
        onDispose { if (focused) clipboard.removePrimaryClipChangedListener(listener) }
    }
    return image
}

@Composable
internal fun ComposerAddSheet(
    m: HqModel, bot: Bot, draft: Draft, canModels: Boolean,
    actions: AttachmentActions, onTalk: (() -> Unit)?, choose: (String) -> Unit, close: () -> Unit,
) {
    val full = draft.files.size >= CHAT_FILE_COUNT
    val camera = AddAction("Camera", Icons.Rounded.PhotoCamera, actions.camera)
    val files = AddAction("Attach file", Icons.Rounded.AttachFile, actions.files)
    val link = AddAction("Add link", Icons.Rounded.Link) { choose("attach-link") }
    val commands = AddAction("Commands", Icons.Rounded.Terminal) { choose("commands") }
    val memo = AddAction("Voice memo", Icons.Rounded.Mic) { choose("voice") }
    val talk = onTalk?.let { AddAction("Talk with " + bot.name, Icons.Rounded.Call, it) }
    val tiles = listOf(camera, files, link, commands)
    val additional = buildList {
        if (!full) add(memo)
        if (talk != null) add(talk)
        add(AddAction("Dictate", Icons.Rounded.KeyboardVoice, actions.dictate))
        add(AddAction("Personal tools", Icons.Rounded.PersonOutline) { choose("personal-tools") })
        if (!draft.uncertain) add(AddAction("Send While Replying", Icons.Rounded.Send) { choose("send-mode") })
        add(AddAction("Prompt library", Icons.Rounded.Bookmarks) { choose("prompts") })
        if (draft.text.isNotBlank()) add(AddAction("Save as prompt", Icons.Rounded.BookmarkAdd) { choose("save-prompt") })
        add(AddAction("Favorites", Icons.Rounded.StarOutline) { m.navigate("quick-actions") })
        add(AddAction("Saved messages", Icons.Rounded.BookmarkBorder) { choose("favorites") })
        if (m.api?.profile == bot.key) add(AddAction("Personal page", Icons.Rounded.Dashboard) { m.openPersonalPage() })
        add(AddAction("New Chat", Icons.Rounded.Edit) { m.newChat(bot) })
    }
    val owner = m.account?.key
    val chat = m.selected?.key
    var handled by remember { mutableStateOf(false) }
    fun perform(action: () -> Unit) {
        if (handled) return
        handled = true
        close()
        if (owner != null && chat != null && owner == m.account?.key && chat == m.selected?.key &&
            m.inForeground && !m.switching && m.nav.page == "conversation" && m.pendingPicker == null) action()
    }
    WorkspaceSheet(close, rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        val edge = BorderStroke(.7.dp, MaterialTheme.colorScheme.outlineVariant)
        val tile = MaterialTheme.colorScheme.surface
        val height = LocalConfiguration.current.screenHeightDp.dp
        Column(Modifier.fillMaxWidth().heightIn(max = minOf(620.dp, height * .72f))
            .testTag("composer.add").verticalScroll(rememberScrollState())
            .padding(start = 16.dp, end = 16.dp, bottom = 20.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                PlateButton { ActionIcon("Close", Icons.Rounded.Close, close) }
                Text("Add", Modifier.weight(1f).semantics { heading() }, textAlign = TextAlign.Center,
                    fontWeight = FontWeight.SemiBold)
                TextButton({ perform(actions.photos) }, enabled = !full) { Text("Photos") }
            }
            if (full) Text("Up to $CHAT_FILE_COUNT items per message", color = muted, style = MaterialTheme.typography.bodyMedium)
            BoxWithConstraints(Modifier.fillMaxWidth()) {
                val columns = when {
                    maxWidth.value / LocalDensity.current.fontScale < 210 -> 1
                    maxWidth.value / LocalDensity.current.fontScale < 345 -> 2
                    else -> 4
                }
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    for (line in tiles.chunked(columns)) {
                        Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            for (item in line) {
                                val enabled = !full || item != camera && item != files
                                val (word, tint) = when (item) {
                                    files -> "Files" to Color(0xff248a3d)
                                    link -> "Link" to Color(0xff007fa3)
                                    commands -> "Commands" to Color(0xffc76000)
                                    else -> item.title to accent
                                }
                                Surface(onClick = { perform(item.run) }, enabled = enabled, color = tile,
                                    shape = RoundedCornerShape(24.dp), border = edge, modifier = Modifier.weight(1f)
                                        .heightIn(min = 86.dp).fillMaxHeight().semantics { contentDescription = item.title }) {
                                    Column(Modifier.padding(horizontal = 4.dp, vertical = 12.dp),
                                        verticalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterVertically),
                                        horizontalAlignment = Alignment.CenterHorizontally) {
                                        Icon(item.icon, null, Modifier.size(26.dp),
                                            tint = if (!enabled) muted else if (m.prefs.optBoolean("contrast")) ink else tint)
                                        Text(word, color = if (enabled) ink else muted, fontSize = 13.sp,
                                            lineHeight = 17.sp, textAlign = TextAlign.Center, fontWeight = FontWeight.Medium)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            if (!full && !draft.uncertain && offersImagePaste()) {
                AddRow(AddAction("Paste Image", Icons.Rounded.ContentPaste, actions.pasteImage), ::perform)
            }
            if (canModels) ModelPicker(m, inline = false, onBrowse = { perform { choose("model") } }, close = close)
            Surface(shape = RoundedCornerShape(24.dp), border = edge, color = tile) {
                Column {
                    additional.forEachIndexed { index, item ->
                        if (index > 0) HorizontalDivider(Modifier.padding(start = 52.dp), color = MaterialTheme.colorScheme.outlineVariant)
                        AddRow(item, ::perform)
                    }
                }
            }
        }
    }
}

@Composable
private fun AddRow(item: AddAction, perform: (() -> Unit) -> Unit) {
    Row(Modifier.fillMaxWidth().clickable(role = Role.Button) { perform(item.run) }
        .heightIn(min = 50.dp).padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
        Icon(item.icon, null, Modifier.size(22.dp), tint = accent)
        Text(item.title, Modifier.weight(1f))
    }
}

@Composable
internal fun ComposerModelCard(
    bot: Bot, choice: ModelChoice, stops: List<String>, swipe: ThinkingSwipe?, online: Boolean, saving: Boolean, issue: String,
    enabled: Boolean, browse: () -> Unit, commit: (String) -> Unit,
) {
    val provider = choice.provider.ifBlank { bot.provider }
    val current = DefaultEffort.read(choice.reasoning)?.wire ?: choice.reasoning
    var preview by remember(choice, stops, enabled) { mutableStateOf<Float?>(null) }
    val showSlider = stops.size > 1 && current in stops
    val position = if (showSlider) (stops.indexOf(current) + (swipe?.offset ?: 0)).coerceIn(stops.indices) else 0
    val level = if (showSlider) stops[preview?.roundToInt() ?: position] else current
    if (swipe != null) {
        SideEffect { swipe.visibleLevel = level.takeIf { showSlider && enabled } }
        LaunchedEffect(swipe, swipe.requested) {
            val next = swipe.requested ?: return@LaunchedEffect
            swipe.requested = null
            if (showSlider && enabled && next in stops && next != current) commit(next)
        }
    }
    val effort = if (showSlider || choice.reasoning.isNotBlank()) DefaultEffort.read(level)?.title ?: level else null
    Surface(shape = RoundedCornerShape(24.dp), border = BorderStroke(.7.dp, MaterialTheme.colorScheme.outlineVariant),
        color = MaterialTheme.colorScheme.surface) {
        Column {
            Column(Modifier.fillMaxWidth().testTag("composer.add.model")
                .clickable(enabled = !saving, role = Role.Button, onClick = browse)
                .padding(horizontal = 14.dp, vertical = 12.dp)) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Face(bot, 32.dp)
                    Text(modelTitle(choice.model, provider), Modifier.weight(1f), fontWeight = FontWeight.SemiBold)
                    Row(Modifier.background(accent.copy(alpha = .1f), CircleShape).padding(horizontal = 12.dp, vertical = 8.dp),
                        horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Rounded.Search, "Model & thinking", Modifier.size(16.dp), tint = accent)
                        if (LocalDensity.current.fontScale <= 1.3f)
                            Text("All Models", color = accent, style = MaterialTheme.typography.labelMedium)
                    }
                }
                val summary = listOfNotNull(provider.takeIf(String::isNotBlank)?.let { providerTitle(it) },
                    effort, "Offline".takeUnless { online }).joinToString(" · ")
                if (summary.isNotEmpty()) Text(summary, Modifier.padding(top = 6.dp),
                    color = muted, style = MaterialTheme.typography.bodyMedium)
            }
            if (showSlider) {
                HorizontalDivider(Modifier.padding(horizontal = 14.dp), color = MaterialTheme.colorScheme.outlineVariant)
                Slider(value = preview ?: position.toFloat(), onValueChange = { preview = it },
                    enabled = online && enabled, steps = stops.size - 2, valueRange = 0f..stops.lastIndex.toFloat(),
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 4.dp)
                        .testTag("composer.add.effort").semantics {
                            contentDescription = "Thinking effort"
                            stateDescription = effort.orEmpty()
                        },
                    onValueChangeFinished = {
                        val next = preview?.let { stops.getOrNull(it.roundToInt()) }
                        preview = null
                        if (enabled && next != null && next != current) commit(next)
                    })
            }
            if (issue.isNotBlank()) Text(issue, Modifier.padding(14.dp), color = MaterialTheme.colorScheme.error)
        }
    }
}
