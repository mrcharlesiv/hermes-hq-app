package com.hqbot.android

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import com.hqbot.android.compare.CardSupport
import com.hqbot.android.compare.Support
import com.hqbot.android.compare.checkCardSupport

/** Available before the first order, including when the add-on still limits
 * carts to twenty items. Leaving this chat retires the entire check. */
@Composable
internal fun shoppingCardCheck(m: HqModel, ref: ThreadRef): (() -> Unit)? {
    val gateway = m.api as? HermesGateway ?: return null
    val epoch = m.workEpoch
    fun active() = m.api === gateway && m.workEpoch == epoch && m.currentGateway(gateway) &&
        gateway.profile == ref.profile && gateway.authority && m.selected?.let {
            it.key == ref.key && !it.protected && !it.archived && !it.hidden
        } == true && m.focused && m.nav.page == "conversation" && !m.credentialsForm && !m.switching &&
        !m.changing && !m.readOnly && !gateway.readOnly
    if (!active()) return null
    var open by remember(gateway, epoch, ref.key) { mutableStateOf(false) }
    if (open) {
        var attempt by remember { mutableIntStateOf(0) }
        var repair by remember { mutableStateOf(false) }
        var busy by remember { mutableStateOf(true) }
        var report by remember { mutableStateOf<CardSupport?>(null) }
        LaunchedEffect(attempt) {
            report = checkCardSupport(gateway, repair) { open && active() }
            busy = false
        }
        val support = report
        val retry = support == null
        val needed = support != null && (support.shopping == Support.UNCONFIRMED ||
            support.longOrders == Support.UNCONFIRMED && support.shopping != Support.OFF)
        AlertDialog(
            onDismissRequest = { open = false },
            title = { Text("Shopping cards") },
            text = {
                Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    when {
                        busy -> Text("Checking card support…")
                        support == null -> Text("Couldn’t check this gateway. Check the connection and try again.")
                        else -> {
                            Text("Products and orders · ${support.shopping.words}")
                            Text("Orders over 20 items · ${support.longOrders.words}")
                            if (needed) Text("Use Fix cards to tell this gateway which shopping cards Android can show. " +
                                "This won’t place an order or send a message.")
                            if (support.shopping == Support.OFF) Text("Cards switched off on this gateway stay off.")
                            if (support.longOrders == Support.UNKNOWN) Text("An updated HQ add-on may be needed for larger carts.")
                        }
                    }
                }
            },
            confirmButton = {
                if (!busy && (retry || needed)) Button({
                    if (!busy && active()) {
                        busy = true
                        repair = needed
                        attempt++
                    }
                }, Modifier.testTag("orders.repair")) { Text(if (retry) "Check again" else "Fix cards") }
            },
            dismissButton = { TextButton({ open = false }) { Text("Close") } },
        )
    }
    return { if (active()) open = true }
}
