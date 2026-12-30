package com.hqbot.android.quota

import java.text.NumberFormat
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Locale
import kotlin.math.roundToInt

internal const val MINUTE = 60_000L
internal const val SUPPLEMENT_LIFETIME = 15 * MINUTE

internal enum class UsageDirection(val word: String, val title: String, val panelTitle: String, val sortTitle: String) {
    Left("left", "Show Left", "Usage remaining", "Lowest first"),
    Used("used", "Show Used", "Allowance used", "Most used first");

    fun fill(left: Double): Double {
        val remaining = if (left.isNaN()) 0.0 else left.coerceIn(0.0, 1.0)
        return if (this == Used) 1.0 - remaining else remaining
    }

    companion object {
        fun read(value: Any?) = if (value == Used.word) Used else Left
    }
}

/** Outer to inner, in the 38-unit artwork before the toolbar's scale is applied. */
internal object UsageRingLayout {
    data class Metrics(val radii: List<Float>, val lineWidth: Float, val logoSize: Float)

    private val layouts = listOf(
        Metrics(listOf(15.75f), 2.1f, 16f),
        Metrics(listOf(15.75f, 11.5f), 2.1f, 13f),
        Metrics(listOf(16f, 12.6f, 9.2f), 1.85f, 10.5f),
    )
    val maxRings get() = layouts.size
    fun metrics(count: Int) = layouts[count.coerceIn(1, maxRings) - 1]
}

internal enum class Level { Normal, Warning, Low }

internal data class MeterStyle(
    val precision: Int = 0,
    val warnUsed: Double = 75.0,
    val dangerUsed: Double = 90.0,
) {
    fun level(left: Double): Level {
        val used = (1.0 - left) * 100
        return when {
            used >= dangerUsed - 0.0001 -> Level.Low
            used >= warnUsed - 0.0001 -> Level.Warning
            else -> Level.Normal
        }
    }
}

/** A fraction *remaining*, regardless of whether the source reported used_percent or left_fraction. */
internal data class Gauge(
    val title: String,
    val left: Double,
    val resetsAt: Long? = null,
    val modelOnly: Boolean = false,
    val style: MeterStyle = MeterStyle(),
    val expiresAt: Long? = null,
) {
    val label get() = if (modelOnly) "$title · Model limit" else title
    val level get() = style.level(left)
    val remaining get() = figure(UsageDirection.Left)
    fun figure(direction: UsageDirection) = percentage(left, style.precision, direction)
    fun text(direction: UsageDirection) = figure(direction) + " " + direction.word

    fun live(now: Long) = (resetsAt == null || resetsAt > now) && (expiresAt == null || expiresAt > now)
}

internal data class ModelShare(val model: String, val percent: Double) {
    fun formatted(locale: Locale = Locale.getDefault()): String =
        NumberFormat.getPercentInstance(locale).apply { maximumFractionDigits = 2 }.format(percent / 100)
}

internal data class QuotaBlock(
    val id: String,
    val brand: String,
    val name: String,
    val current: Boolean,
    val gauges: List<Gauge>,
    val notes: List<String> = emptyList(),
    val shares: List<ModelShare> = emptyList(),
) {
    // Only fall back to model caps if there is no account allowance at all.
    private val plan get() = gauges.filterNot { it.modelOnly }.ifEmpty { gauges }
    val lowest get() = plan.minOfOrNull { it.left } ?: Double.POSITIVE_INFINITY

    /** Preserve plan order for ties. Paint the last retained window on the outside. */
    fun rings(limit: Int = UsageRingLayout.maxRings): List<Gauge> {
        val candidates = plan
        val count = limit.coerceIn(0, UsageRingLayout.maxRings)
        if (candidates.size <= count) return candidates.reversed()
        return candidates.indices.sortedBy { candidates[it].left }.take(count).sortedDescending().map(candidates::get)
    }

    fun summary(
        now: Long? = null,
        use24Hour: Boolean? = null,
        direction: UsageDirection = UsageDirection.Left,
    ): String = buildList {
        add(name)
        gauges.forEach { gauge ->
            val reset = if (now != null && gauge.resetsAt != null) {
                " · Resets " + quotaClock(gauge.resetsAt, now, use24Hour = use24Hour)
            } else ""
            add("${gauge.label} ${gauge.text(direction)}$reset")
        }
        addAll(notes)
    }.joinToString(", ")
}

internal data class QuotaMark(val block: QuotaBlock?, val overflow: Int = 0)

internal const val MARK_PITCH_DP = 24
internal fun toolbarWidthDp(marks: Int) = 48 + MARK_PITCH_DP * (marks - 1).coerceAtLeast(0)
internal fun toolbarSlots(availableDp: Float) = when {
    availableDp >= toolbarWidthDp(3) -> 3
    availableDp >= toolbarWidthDp(2) -> 2
    else -> 1
}

internal fun toolbarMarks(blocks: List<QuotaBlock>, slots: Int): List<QuotaMark> {
    val count = minOf(blocks.size, slots.coerceIn(1, 3))
    return List(count) { index ->
        if (count > 1 && index == count - 1 && blocks.size > count) QuotaMark(null, blocks.size - index)
        else QuotaMark(blocks[index])
    }
}

internal fun orderedBlocks(blocks: List<QuotaBlock>, lowestFirst: Boolean): List<QuotaBlock> =
    if (lowestFirst) blocks.sortedBy { it.lowest } else blocks.sortedByDescending { it.current }

internal data class NextReset(val name: String, val at: Long)

internal fun nextReset(blocks: List<QuotaBlock>, now: Long): NextReset? =
    blocks.asSequence().flatMap { block ->
        block.gauges.asSequence().mapNotNull { gauge ->
            val at = gauge.resetsAt ?: return@mapNotNull null
            if (gauge.live(now)) NextReset("${block.name} · ${gauge.label}", at) else null
        }
    }.minByOrNull { it.at }

// Keep exact-time disclosures with the same named window through a catalog reorder.
internal fun windowKeys(gauges: List<Gauge>): List<String> {
    val counts = mutableMapOf<String, Int>()
    return gauges.map { gauge ->
        val index = counts[gauge.label] ?: 0
        counts[gauge.label] = index + 1
        "${gauge.label}#$index"
    }
}

internal fun percentage(left: Double, precision: Int, direction: UsageDirection = UsageDirection.Left): String {
    // Round the remaining fraction once so the two readings always add to 100%.
    val scale = if (precision == 1) 1000 else 100
    val remaining = (UsageDirection.Left.fill(left) * scale).roundToInt()
    val shown = if (direction == UsageDirection.Used) scale - remaining else remaining
    if (precision != 1) return "$shown%"
    val fill = direction.fill(left)
    return when {
        fill > 0 && shown == 0 -> "<0.1%"
        fill < 1 && shown == 1000 -> ">99.9%"
        else -> "${shown / 10}.${shown % 10}%"
    }
}

internal fun untilReset(at: Long, now: Long): String {
    if (at <= now) return "soon"
    val total = (at - now + MINUTE - 1) / MINUTE
    val days = total / 1440
    val hours = total % 1440 / 60
    val mins = total % 60
    return when {
        days > 0 -> "in ${days}d" + if (hours > 0) " ${hours}h" else ""
        hours > 0 -> "in ${hours}h" + if (mins > 0) " ${mins}m" else ""
        else -> "in ${mins}m"
    }
}

internal fun quotaClock(
    at: Long,
    now: Long,
    exact: Boolean = false,
    locale: Locale = Locale.getDefault(),
    zone: ZoneId = ZoneId.systemDefault(),
    use24Hour: Boolean? = null,
): String {
    val date = Instant.ofEpochMilli(at).atZone(zone)
    val today = Instant.ofEpochMilli(now).atZone(zone).toLocalDate()
    val time = when (use24Hour) {
        true -> DateTimeFormatter.ofPattern("HH:mm", locale)
        false -> DateTimeFormatter.ofPattern("h:mm a", locale)
        null -> DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT).withLocale(locale)
    }
    return when {
        exact -> DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM).withLocale(locale).format(date) +
            ", " + time.format(date)
        date.toLocalDate() == today -> time.format(date)
        kotlin.math.abs(at - now) < 7 * 1440 * MINUTE ->
            DateTimeFormatter.ofPattern("EEE", locale).format(date) + " " + time.format(date)
        else -> DateTimeFormatter.ofPattern("MMM d", locale).format(date)
    }.replace('\u202f', ' ')
}

internal fun freshness(at: Long?, now: Long, use24Hour: Boolean? = null): String? {
    if (at == null) return null
    val minutes = (now - at) / MINUTE
    return when {
        minutes < 1 -> "Updated just now"
        minutes < 60 -> "Updated $minutes min ago"
        else -> "Updated " + quotaClock(at, now, use24Hour = use24Hour)
    }
}
