package com.hqbot.android

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.hqbot.android.clawcron.CronJob
import com.hqbot.android.clawcron.CronLink
import com.hqbot.android.clawcron.CronOwner
import com.hqbot.android.clawcron.CronReader
import com.hqbot.android.clawcron.CronRead
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import java.time.Instant
import java.time.format.DateTimeFormatter

internal data class ClawNextJob(val title: String, val at: Long)

internal fun upcomingJobs(jobs: List<CronJob>, now: Long): List<ClawNextJob> = jobs.mapNotNull { job ->
    val at = job.activity.next ?: return@mapNotNull null
    if (job.enabled && !job.completed && at > now) ClawNextJob(job.title, at) else null
}.sortedBy { it.at }.take(3)

// Cache only display words and times on this agent's gateway. Reopening a fold mustn't start another read.
internal class ClawSessionJobs {
    private var epoch: Long? = null
    private var readAt = 0L
    private var next: List<ClawNextJob>? = null

    suspend fun read(api: ClawGateway, socket: Long, current: () -> Boolean): List<ClawNextJob>? {
        if (!current()) return null
        val now = timeNow()
        if (epoch == socket && now - readAt in 0L until 60_000L) return next?.filter { it.at > now }
        val grants = listOf(CronRead.Agents, CronRead.Jobs).map { it.method }.filterTo(mutableSetOf(), api::can)
        val owner = CronOwner(api.accountId, api.profile, api.profiles.toSet(), true, false, grants)
        val link = CronLink(owner, current, { read, params ->
            check(current() && owner.allows(read) && api.can(read.method))
            api.rpc(read.method, params)
        }, { error("Sessions only reads upcoming jobs") })
        val result = try {
            upcomingJobs(CronReader(link).directory().jobs, timeNow())
        } catch (_: TimeoutCancellationException) {
            null
        } catch (cancel: CancellationException) {
            throw cancel
        } catch (_: Exception) {
            null
        }
        if (!current()) return null
        epoch = socket
        readAt = now
        next = result
        return result
    }
}

@Composable
internal fun ClawSessionFoot(m: HqModel, api: ClawGateway, hasMessages: Boolean, newChat: () -> Unit) {
    val socket = api.connectionEpoch ?: return
    val generation = m.workEpoch
    fun current() = m.api === api && m.workEpoch == generation && api.connectionEpoch == socket &&
        m.currentGateway(api) && !m.switching && !m.credentialsForm && m.inForeground
    if (!current()) return
    val routes = m.pages.map { it.id }.toSet()
    val jobsRoute = checkNotNull(ClawSessionPlace.AUTOMATE.route)
    val canRead = jobsRoute in routes && api.can("cron.list")
    var upcoming by remember(api, socket, generation, canRead) { mutableStateOf<List<ClawNextJob>?>(null) }
    LaunchedEffect(api, socket, generation, canRead) {
        if (!canRead) return@LaunchedEffect
        fun allowed() = current() && api.can("cron.list") && m.pages.any { it.id == jobsRoute }
        while (isActive && allowed()) {
            upcoming = api.sessionJobs.read(api, socket, ::allowed)
            delay(60_000L)
        }
    }
    val jobs = upcoming.orEmpty()
    val places = clawSessionPlaces(m.canStartChat(), hasMessages, upcoming == null || jobs.isNotEmpty(),
        api::can, routes::contains)
    fun open(place: ClawSessionPlace) {
        if (!current() || !api.can(place.method)) return
        if (place.route == null) {
            if (m.canStartChat()) newChat()
        } else m.navigate(place.route)
    }
    Column(Modifier.fillMaxWidth().testTag("sessions.foot")) {
        if (jobs.isNotEmpty()) {
            Section("Coming up")
            val clock = LocalListClock.current
            val formatter = DateTimeFormatter.ofPattern(if (clock.use24Hour) "EEE, MMM d · HH:mm" else "EEE, MMM d · h:mm a",
                clock.locale).withZone(clock.zone)
            jobs.forEach { job ->
                LinkRow(job.title, "jobs", formatter.format(Instant.ofEpochMilli(job.at)),
                    onClick = { open(ClawSessionPlace.AUTOMATE) })
            }
        }
        if (places.isNotEmpty()) {
            Section("Start something")
            val columns = if (LocalDensity.current.fontScale >= 1.5f) 1 else 2
            places.chunked(columns).forEach { pair ->
                Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min).padding(horizontal = 14.dp, vertical = 5.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    pair.forEach { place ->
                        Column(Modifier.weight(1f).fillMaxHeight().clip(RoundedCornerShape(16.dp)).background(well)
                            .testTag("sessions.place." + place.name.lowercase())
                            .clickable(role = Role.Button) { open(place) }.padding(13.dp),
                            verticalArrangement = Arrangement.spacedBy(4.dp)) {
                            HqIcon(place.icon, 22.dp, tint = accent)
                            Text(place.title, fontWeight = FontWeight.Medium, fontSize = 15.sp)
                            Text(place.note, color = muted, fontSize = 13.sp)
                        }
                    }
                }
            }
        }
    }
}
