package com.hqbot.android

import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import kotlin.math.abs
import kotlin.math.roundToInt

internal const val THINKING_SWIPE = "quickThinkingSwipe"
internal const val THINKING_SWIPE_TITLE = "Quick Swipe to Thinking"

// The gesture belongs to one chat and one model. Only commit a level the user
// actually saw. If the catalog is still loading on release, leave the card open.
internal class ThinkingSwipe {
    var shown by mutableStateOf(false)
    var offset by mutableIntStateOf(0)
    var visibleLevel: String? = null
    var requested by mutableStateOf<String?>(null)

    fun close() {
        shown = false
        offset = 0
        visibleLevel = null
        requested = null
    }
}

@Composable
internal fun Modifier.thinkingPull(swipe: ThinkingSwipe?): Modifier {
    if (swipe == null) return this
    val direction = LocalLayoutDirection.current
    return pointerInput(swipe, direction) {
        val pull = 14.dp.toPx()
        val step = 52.dp.toPx() * if (direction == LayoutDirection.Rtl) -1 else 1
        awaitEachGesture {
            val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
            val start = down.position
            var began: Long? = null
            var origin = 0f
            var finished = false
            try {
                while (true) {
                    val event = awaitPointerEvent(PointerEventPass.Initial)
                    val change = event.changes.singleOrNull() ?: break
                    if (change.id != down.id || change.isConsumed) break
                    val dx = change.position.x - start.x
                    val up = start.y - change.position.y
                    if (began == null) {
                        if (!change.pressed || change.uptimeMillis - down.uptimeMillis >= viewConfiguration.longPressTimeoutMillis ||
                            up < -viewConfiguration.touchSlop || abs(dx) > maxOf(viewConfiguration.touchSlop, up)) break
                        if (up < pull) continue
                        began = change.uptimeMillis
                        origin = dx
                        swipe.shown = true
                    }
                    change.consume()
                    if (up < pull / 2) break
                    if (!change.pressed) {
                        val level = swipe.visibleLevel
                        if (level != null && swipe.offset != 0) swipe.requested = level
                        else if (level != null && change.uptimeMillis - began >= 350) swipe.close()
                        swipe.offset = 0
                        finished = true
                        break
                    }
                    swipe.offset = ((dx - origin) / step).roundToInt()
                }
            } finally {
                if (began != null && !finished) swipe.close()
            }
        }
    }
}
