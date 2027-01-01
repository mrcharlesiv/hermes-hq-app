package com.hqbot.android.compare

import java.math.BigDecimal

internal data class GroceryGroup(val name: String, val indices: List<Int>, val subtotal: BigDecimal?)

// The seller may quote one unit or the whole line. Never guess a missing price
// or use a calculated subtotal as the amount to authorize.
internal fun OrderSummary.withLineAmounts(total: BigDecimal): OrderSummary {
    if (lines.any { it.amount == null }) return this
    val merchandise = total - charges.sumOf { it.amount }
    if (lines.sumOf { requireNotNull(it.amount) }.compareTo(merchandise) == 0) return this
    if (isGrocery) {
        val extended = lines.map { it.copy(amount = requireNotNull(it.amount) * it.quantity.toBigDecimal()) }
        if (extended.sumOf { requireNotNull(it.amount) }.compareTo(merchandise) == 0) return copy(lines = extended)
    }
    return copy(inconsistent = true)
}

internal fun OrderSummary.groceryGroups(): List<GroceryGroup> {
    val groups = lines.indices.groupBy { lines[it].group }
    return groups.map { (name, indices) ->
        val prices = indices.mapNotNull { lines[it].amount }
        GroceryGroup(
            if (name.isEmpty() && groups.size > 1) "Other items" else name,
            indices,
            if (prices.size == indices.size) prices.sumOf { it } else null,
        )
    }
}

internal val OrderLine.maximumQuantity get() = maxOf(99, quantity)

// Key by original position even when the groups are interleaved. Removing the
// last remaining item belongs to the separate cancellation review.
internal fun OrderSummary.adjust(
    changes: Map<Int, Int>, index: Int, next: Int,
): Map<Int, Int> {
    val line = lines.getOrNull(index) ?: return changes
    if (next !in 0..line.maximumQuantity) return changes
    val updated = if (next == line.quantity) changes - index else changes + (index to next)
    return if (updated.values.count { it == 0 } == lines.size) changes else updated
}

internal const val CHANGE_LEAD = "Don't place this order yet."

internal fun OrderSummary.changeMessage(id: String, quantities: Map<Int, Int>): String? {
    if (!isGrocery || unavailable || inconsistent || quantities.isEmpty() || quantities.size > lines.size ||
        quantities.values.count { it == 0 } == lines.size) return null
    val changes = quantities.toSortedMap().map { (index, next) ->
        val line = lines.getOrNull(index) ?: return null
        if (next == line.quantity || next !in 0..line.maximumQuantity || !messageField(line.title) ||
            line.detail.isNotEmpty() && !messageField(line.detail)) return null
        val duplicate = lines.indices.any {
            it != index && lines[it].title == line.title && lines[it].detail == line.detail
        }
        val position = if (duplicate) "Item ${index + 1} — " else ""
        val name = position + line.title + if (line.detail.isEmpty()) "" else " (${line.detail})"
        if (next == 0) "- Remove $name" else "- $name: $next instead of ${line.quantity}"
    }
    return "[Hermes HQ order $id: cancel]\n$CHANGE_LEAD Nothing should be charged. Cancel any pending payment request for it. " +
        "Make these changes in the same cart, then show me a new order_card with the new total and wait for my approval:\n" +
        changes.joinToString("\n")
}
