package com.hqbot.android.compare

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.ExpandLess
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material.icons.outlined.Remove
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.dp

private fun itemCount(count: Int) = if (count == 1) "1 item" else "$count items"

@Composable
internal fun Backup(line: OrderLine) {
    if (line.backup.isNotEmpty()) Secondary("Backup: ${line.backup}")
}

@Composable
internal fun OrderLines(
    card: ComparisonCard,
    order: OrderSummary,
    quote: Quote,
    content: @Composable (Int, OrderLine) -> Unit,
) {
    if (!order.isGrocery) {
        order.lines.forEachIndexed { index, line -> content(index, line) }
        return
    }
    Secondary(itemCount(order.lines.size))
    val groups = remember(order) { order.groceryGroups() }
    groups.forEachIndexed { position, group ->
        var open by rememberSaveable(card.key, position) { mutableStateOf(position == 0) }
        HorizontalDivider()
        if (group.name.isNotEmpty()) {
            Row(
                Modifier.fillMaxWidth().heightIn(min = 48.dp).testTag("orders.group.$position")
                    .semantics { stateDescription = if (open) "Expanded" else "Collapsed" }
                    .clickable(role = Role.Button) { open = !open },
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(Modifier.weight(1f)) {
                    Text(joined(group.name, group.subtotal?.let { quote.price(it) }.orEmpty()),
                        style = MaterialTheme.typography.titleSmall)
                    Secondary(itemCount(group.indices.size))
                }
                Icon(if (open) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore, null)
            }
        }
        if (group.name.isEmpty() || open) {
            for (index in group.indices) key(index) { content(index, order.lines[index]) }
        }
    }
}

@Composable
internal fun ChangeItems(session: ComparisonSession, card: ComparisonCard, item: Choice) {
    val sender = LocalComparisonSender.current
    if (!session.canAct || session.demo != (sender == null)) return
    val order = (item.kind as Kind.Order).summary
    var editing by remember(session, card, sender) { mutableStateOf(false) }
    OutlinedButton({ editing = true }, Modifier.fillMaxWidth().heightIn(min = 48.dp).testTag("orders.change")) {
        Text(Ask.CHANGE.label)
    }
    if (!editing) return

    val groups = remember(order) { order.groceryGroups() }
    var changes by remember { mutableStateOf(emptyMap<Int, Int>()) }
    var review by remember { mutableStateOf<DirectReview?>(null) }
    var refused by remember { mutableStateOf(false) }
    val remaining = order.lines.size - changes.values.count { it == 0 }
    ComparisonOverlay(Ask.CHANGE.label, close = { editing = false }) {
        LazyColumn(Modifier.weight(1f).fillMaxWidth().testTag("cart.items"),
            contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            item { Heading(item.title) }
            for (group in groups) {
                if (group.name.isNotEmpty()) item { Heading(group.name) }
                items(group.indices, key = { it }) { index ->
                    val line = order.lines[index]
                    val count = changes[index] ?: line.quantity
                    QuantityRow(index, line, count, remaining) { next ->
                        changes = order.adjust(changes, index, next)
                        refused = false
                    }
                    HorizontalDivider()
                }
            }
            item { Secondary("To remove every item, close this list and review cancellation.") }
        }
        Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
            if (refused) Secondary("Couldn’t review these changes. Ask for a fresh cart. Nothing was sent.", announce = true)
            else Secondary("Your Bot will get a new total from the store.")
            Button(
                enabled = changes.isNotEmpty() && review == null,
                modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp).testTag("cart.review"),
                onClick = {
                    val now = System.currentTimeMillis()
                    val proposal = session.read().propose(card, item.id, Ask.CHANGE, now, quantities = changes)
                    review = proposal?.action()?.let { DirectReview(proposal, it, sender, session, now) }
                    refused = review == null
                },
            ) { Text("Review cart changes") }
        }
    }
    review?.let { ConfirmComparison(it, dismiss = { review = null }, submitted = { editing = false }) }
}

@Composable
private fun QuantityRow(index: Int, line: OrderLine, count: Int, remaining: Int, adjust: (Int) -> Unit) {
    Column(Modifier.fillMaxWidth().testTag("cart.quantity.$index")) {
        Text(line.title, style = MaterialTheme.typography.titleSmall)
        Secondary(line.detail)
        Backup(line)
        line.options.forEach { Secondary("${it.label} · ${it.text}") }
        if (count != line.quantity) Secondary(if (count == 0) "Will be removed" else "Was ${line.quantity}")
        Row(verticalAlignment = Alignment.CenterVertically) {
            IconButton(
                { adjust(count - 1) }, enabled = count > 1 || count == 1 && remaining > 1,
                modifier = Modifier.testTag("cart.less.$index"),
            ) {
                Icon(Icons.Outlined.Remove, if (count == 1) "Remove ${line.title}" else "One less ${line.title}")
            }
            Text(count.toString(), Modifier.semantics {
                contentDescription = "Quantity of ${line.title}: $count"
                liveRegion = LiveRegionMode.Polite
            })
            IconButton(
                { adjust(count + 1) }, enabled = count < line.maximumQuantity,
                modifier = Modifier.testTag("cart.more.$index"),
            ) { Icon(Icons.Outlined.Add, "One more ${line.title}") }
        }
    }
}
