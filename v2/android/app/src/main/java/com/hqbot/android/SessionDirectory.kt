package com.hqbot.android

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.hqbot.android.claw.ClawZone
import com.hqbot.android.claw.clawService
import com.hqbot.android.projects.ProjectChat

/** Sessions owns the directory search for both segments. A project's own detail has a separate query. */
internal class SessionDirectory(
    val query: String, val profile: String, val filter: String,
    val clear: () -> Unit, val open: () -> Unit,
    val bar: @Composable (() -> Unit) -> Unit,
) {
    fun matches(chat: ProjectChat): Boolean {
        if (profile.isNotEmpty() && chat.profile != profile) return false
        return when (filter) {
            "Working" -> chat.working
            "Unread" -> chat.unread
            "Needs You" -> chat.needsInput
            "Pinned" -> chat.pinned
            "Archived" -> chat.archived
            else -> true
        }
    }
}

internal val LocalSessionDirectory = compositionLocalOf<SessionDirectory?> { null }

@Composable
internal fun SessionFilterStrip(bot: String, filter: String, clear: () -> Unit) {
    val labels = listOfNotNull(bot.takeIf { it.isNotEmpty() }, filter.takeUnless { it == "All" })
    if (labels.isEmpty()) return
    InputChip(selected = true, onClick = clear,
        modifier = Modifier.padding(horizontal = 18.dp).testTag("sessions.filter-strip"),
        label = { Text(labels.joinToString(" · "), maxLines = 1, overflow = TextOverflow.Ellipsis) },
        trailingIcon = { Icon(Icons.Rounded.Close, "Clear filters", Modifier.size(18.dp)) })
}

@Composable
internal fun SessionHeading(name: String, count: Int?, collapsed: Boolean, toggle: () -> Unit) {
    Row(Modifier.fillMaxWidth().testTag("sessions.group." + name)
        .semantics { heading(); stateDescription = if (collapsed) "Collapsed" else "Expanded" }
        .clickable(role = Role.Button, onClickLabel = if (collapsed) "Expand" else "Collapse", onClick = toggle)
        .heightIn(min = 48.dp).padding(horizontal = 20.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(name, Modifier.weight(1f, fill = false), color = muted, fontWeight = FontWeight.Medium, fontSize = 16.sp)
        if (count != null) Text(count.toString(), Modifier.padding(start = 7.dp), color = muted, fontSize = 15.sp)
        Icon(if (collapsed) Icons.Rounded.ChevronRight else Icons.Rounded.ExpandMore, null,
            modifier = Modifier.size(21.dp), tint = muted)
    }
}

internal fun ThreadRef.snoozed(now: Long) = !archived && savedInfo.clawZone != null && savedInfo.wakeAt > now

internal fun ThreadRef.clawTitle(title: String, main: Boolean): String {
    if (main) return title
    val service = clawService(savedInfo.source) ?: return title
    return if (title.startsWith("$service · ", ignoreCase = true)) title else "$service · $title"
}

internal fun SavedSessionInfo.codingPlace(): String {
    if (clawZone != ClawZone.CODING) return ""
    val shown = if (branch.codePointCount(0, branch.length) <= 24) branch else
        branch.substring(0, branch.offsetByCodePoints(0, 11)) + "…" + branch.substring(branch.offsetByCodePoints(branch.length, -11))
    return listOf(repo, if (shown.isEmpty()) "" else "⎇ $shown").filter(String::isNotEmpty).joinToString(" ")
}

internal fun ThreadRef.clawMatch(term: String, bot: Bot?): Boolean {
    val main = !fresh && bot?.primaryChat == sid
    val service = if (main) null else clawService(savedInfo.source)
    val words = listOfNotNull(bot?.name, service, if (main) "Main chat" else title, service?.let { savedInfo.source },
        savedInfo.repo, savedInfo.branch).joinToString(" ")
    val terms = term.split(' ', '·').filter(String::isNotBlank)
    return terms.isNotEmpty() && terms.all { words.contains(it, ignoreCase = true) }
}

internal fun ThreadRef.clawState(live: ChatSnapshot?, online: Boolean): String = when {
    needsAnswer(live) -> "Needs You"
    online && working(live?.takeIf { it.runtime.isNotEmpty() }) -> "Working"
    else -> ""
}

internal enum class ClawSessionSection(val label: String, val icon: String = "", val closed: Boolean = false) {
    NEEDS("Needs You"), MAIN(""), PINNED("Pinned"), SIDE("Side chats", "sessions"),
    MESSAGES("Messages", "channels"), GROUPS("Groups", "groups"), CODING("Coding", "terminal", true),
    SNOOZED("Snoozed", "mute", true), AUTOMATIONS("Automation sessions", "jobs", true),
    RESULTS(""),
}

internal data class ClawSessionGroup(val section: ClawSessionSection, val rows: List<ThreadRef>, val folded: Boolean) {
    val hero get() = section == ClawSessionSection.MAIN && rows.size == 1
    val newest get() = rows.maxByOrNull(ThreadRef::updated)
    val title get() = when {
        section != ClawSessionSection.AUTOMATIONS -> section.label
        rows.size == 1 -> "1 automation session"
        else -> "${rows.size} automation sessions"
    }
}

private val automationSources = setOf("cron", "scheduled", "automation", "job")

/** Input is already sorted and scoped to the chosen Bot. A search or status filter reveals every match. */
internal fun clawSessionGroups(
    rows: List<ThreadRef>, bots: List<Bot>, now: Long, flipped: List<String>, results: Boolean,
    needs: (ThreadRef) -> Boolean, pinned: (ThreadRef) -> Boolean,
): List<ClawSessionGroup> {
    if (rows.isEmpty()) return emptyList()
    if (results) return listOf(ClawSessionGroup(ClawSessionSection.RESULTS, rows, false))
    val primary = bots.associate { it.key to it.primaryChat }
    val grouped = rows.groupBy { row ->
        val main = !row.fresh && primary[row.profile] == row.sid
        when {
            !main && row.snoozed(now) -> ClawSessionSection.SNOOZED
            needs(row) -> ClawSessionSection.NEEDS
            main -> ClawSessionSection.MAIN
            row.savedInfo.source in automationSources -> ClawSessionSection.AUTOMATIONS
            pinned(row) -> ClawSessionSection.PINNED
            row.savedInfo.clawZone == ClawZone.CODING -> ClawSessionSection.CODING
            row.savedInfo.clawZone == ClawZone.GROUPS -> ClawSessionSection.GROUPS
            row.savedInfo.clawZone == ClawZone.MESSAGES || clawService(row.savedInfo.source) != null -> ClawSessionSection.MESSAGES
            else -> ClawSessionSection.SIDE
        }
    }
    return ClawSessionSection.entries.mapNotNull { section ->
        val members = grouped[section] ?: return@mapNotNull null
        val folded = section.label.isNotEmpty() && (section.closed != (section.name in flipped))
        ClawSessionGroup(section, members, folded)
    }
}

internal fun List<ClawSessionGroup>.offersShortcuts(bot: String, searching: Boolean, filter: String) =
    isNotEmpty() && bot.isEmpty() && !searching && filter == "All" &&
        sumOf { if (it.folded) 1 else it.rows.size } <= 6

internal enum class ClawSessionPlace(val title: String, val note: String, val icon: String, val route: String?, val method: String) {
    CHAT("New side chat", "Give a topic its own place", "edit", null, "sessions.create"),
    CHANNELS("Connect messages", "Telegram, WhatsApp, Slack", "channels", "openclaw:channels", "channels.status"),
    AUTOMATE("Automate a task", "Run it on a schedule", "jobs", "openclaw:jobs", "cron.list"),
    SKILLS("Skills", "Teach it something new", "skills", "openclaw:skills", "skills.status"),
    MEMORY("Memory", "See what it remembers", "memory", "openclaw:memory", "doctor.memory.status"),
}

internal fun clawSessionPlaces(
    canChat: Boolean, hasMessages: Boolean, hasJobs: Boolean, can: (String) -> Boolean, available: (String) -> Boolean,
): List<ClawSessionPlace> {
    val offered = ClawSessionPlace.entries.filter { place ->
        can(place.method) && (place.route == null || available(place.route)) && when (place) {
            ClawSessionPlace.CHAT -> canChat
            ClawSessionPlace.CHANNELS -> !hasMessages
            ClawSessionPlace.AUTOMATE -> !hasJobs
            else -> true
        }
    }
    return offered.take(if (offered.size >= 4) 4 else 2)
}

/** Recompute the list at the next wake even if a gateway event never arrives. */
@Composable
internal fun sessionTime(rows: List<ThreadRef>): Long {
    val clock = LocalMuteClock.current
    var now by remember(clock) { mutableLongStateOf(clock.now()) }
    val wake = rows.asSequence().filter { it.snoozed(now) }.minOfOrNull { it.savedInfo.wakeAt }
    LaunchedEffect(clock, wake) {
        if (wake != null) {
            clock.await(wake)
            now = clock.now()
        }
    }
    return now
}

internal fun ThreadRef.clawFilter(
    filter: String, now: Long, live: ChatSnapshot?, online: Boolean, pinned: Boolean,
): Boolean {
    if (filter == "Archived") return archived
    if (archived || (filter != "All" && snoozed(now))) return false
    return when (filter) {
        "Unread" -> unread
        "Pinned" -> pinned
        "Working", "Needs You" -> clawState(live, online) == filter
        else -> true
    }
}
