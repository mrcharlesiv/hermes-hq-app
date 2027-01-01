@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)

package com.hqbot.android

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Group
import androidx.compose.material.icons.rounded.Snooze
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.hqbot.android.claw.ClawZone
import com.hqbot.android.claw.clawService

@Composable
private fun UnreadDot() {
    Box(Modifier.size(8.dp).background(accent, CircleShape).semantics { contentDescription = "Unread" })
}

@Composable
internal fun ClawSessionHeading(group: ClawSessionGroup, toggle: () -> Unit) {
    val count = group.rows.size.takeUnless { group.section == ClawSessionSection.AUTOMATIONS }
    if (!group.folded || group.section.icon.isEmpty()) {
        SessionHeading(group.title, count, group.folded, toggle)
        return
    }
    val latest = group.newest ?: return
    val time = timeLabel(latest.updated)
    val large = LocalDensity.current.fontScale >= 1.5f
    Row(Modifier.fillMaxWidth().testTag("sessions.group." + group.title)
        .semantics { heading(); stateDescription = "Collapsed" }
        .clickable(role = Role.Button, onClickLabel = "Expand", onClick = toggle)
        .heightIn(min = 66.dp).padding(horizontal = 20.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Box(Modifier.size(37.dp).background(well, RoundedCornerShape(10.dp)), contentAlignment = Alignment.Center) {
            when (group.section) {
                ClawSessionSection.GROUPS -> Icon(Icons.Rounded.Group, null, tint = muted)
                ClawSessionSection.SNOOZED -> Icon(Icons.Rounded.Snooze, null, tint = muted)
                else -> HqIcon(group.section.icon, 21.dp, tint = muted)
            }
        }
        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                Text(group.title, Modifier.weight(1f, fill = false), fontWeight = FontWeight.Medium,
                    fontSize = 16.sp, maxLines = if (large) 2 else 1, overflow = TextOverflow.Ellipsis)
                if (count != null) Text(count.toString(), color = muted, fontSize = 14.sp)
                Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, null, Modifier.size(20.dp), tint = muted)
                if (group.rows.any { it.unread }) UnreadDot()
            }
            val detail = latest.clawTitle(latest.title, main = false)
            Text(if (large && time.isNotEmpty()) "$time · $detail" else detail, color = muted, fontSize = 14.sp,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (!large && time.isNotEmpty()) Text(time, color = muted, fontSize = 12.sp)
    }
}

@Composable
internal fun ClawMainCard(
    bot: Bot, preview: String, time: String, state: String, unread: Boolean, focus: Modifier,
    open: () -> Unit, menu: () -> Unit,
) {
    val large = LocalDensity.current.fontScale >= 1.5f
    Row(Modifier.padding(horizontal = 14.dp, vertical = 6.dp).fillMaxWidth().testTag("sessions.main")
        .clip(RoundedCornerShape(20.dp)).background(well).then(focus)
        .combinedClickable(role = Role.Button, onClick = open, onLongClick = menu)
        .padding(14.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        if (!large) ActivityFace(bot, state == "Working", 46.dp)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(bot.name + " · Main chat", Modifier.weight(1f), fontWeight = FontWeight.SemiBold,
                    fontSize = 17.sp, maxLines = if (large) 2 else 1, overflow = TextOverflow.Ellipsis)
                if (unread) UnreadDot()
                if (!large && time.isNotEmpty()) Text(time, color = muted, fontSize = 12.sp)
            }
            if (state.isNotEmpty()) Text(state, color = accent, fontWeight = FontWeight.Medium, fontSize = 14.sp)
            Text(preview.ifBlank { "Say hello to " + bot.name + "." }, color = muted, fontSize = 15.sp,
                maxLines = if (LocalRowSpacing.current == RowSpacing.Compact) 2 else 3, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
internal fun ClawPortrait(thread: ThreadRef, bot: Bot, showOwner: Boolean) {
    val service = if (thread.sid != bot.primaryChat && thread.savedInfo.clawZone in listOf(ClawZone.MESSAGES, ClawZone.GROUPS))
        clawService(thread.savedInfo.source) else null
    if (service == null) {
        Face(bot, 37.dp, Modifier.semantics { contentDescription = bot.name })
        return
    }
    val colors = MaterialTheme.colorScheme
    val letters = when (service) {
        "Telegram" -> "TG"
        "WhatsApp" -> "WH"
        else -> service.take(2).uppercase()
    }
    Box(Modifier.size(37.dp).background(colors.secondaryContainer, RoundedCornerShape(10.dp)),
        contentAlignment = Alignment.Center) {
        Text(letters, Modifier.clearAndSetSemantics { }, color = colors.onSecondaryContainer,
            style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.Bold, maxLines = 1)
        if (showOwner) Face(bot, 18.dp, Modifier.align(Alignment.BottomEnd).offset(4.dp, 3.dp)
            .semantics { contentDescription = bot.name })
    }
}
