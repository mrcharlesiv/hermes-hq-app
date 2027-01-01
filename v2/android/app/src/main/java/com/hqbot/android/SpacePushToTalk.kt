package com.hqbot.android

import android.hardware.input.InputManager
import android.view.InputDevice
import android.view.KeyEvent
import androidx.activity.compose.LocalActivity
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.platform.LocalView
import androidx.lifecycle.Lifecycle
import com.hqbot.android.calls.OngoingVoice
import com.hqbot.android.memorecorder.MemoHold
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** One physical key owns at most one gesture on the original composer. All callbacks run on Main. */
internal class SpacePushToTalk(
    private val scope: CoroutineScope,
    private val ready: (MemoHold?) -> Boolean,
    private val permitted: () -> Boolean,
    private val start: () -> MemoHold,
    private val openRecorder: () -> Unit,
) {
    private class Press(val device: Int, val downTime: Long) {
        var timer by mutableStateOf<Job?>(null)
        var hold by mutableStateOf<MemoHold?>(null)
        var needsRecord = false
    }

    private var press by mutableStateOf<Press?>(null)
    val down get() = press != null
    val active get() = press?.let { it.timer == null } == true

    // Give the pointer priority until Space has actually claimed the mic.
    fun touchDown(): Boolean {
        if (active) return false
        cancel()
        return true
    }

    fun dispatch(event: KeyEvent) = key(
        event.action, event.keyCode, event.deviceId, event.downTime, event.repeatCount,
        event.flags, event.source, event.hasNoModifiers(), event.isCanceled
    )

    fun key(
        action: Int, code: Int, device: Int, downTime: Long, repeat: Int,
        flags: Int, source: Int, plain: Boolean, canceled: Boolean,
    ): Boolean {
        val current = press
        if (code != KeyEvent.KEYCODE_SPACE) {
            if (current != null && action == KeyEvent.ACTION_DOWN) {
                val escape = code == KeyEvent.KEYCODE_ESCAPE && current.timer == null
                if (escape || current.timer != null) cancel()
                return escape
            }
            return false
        }
        val hardware = device >= 0 &&
            source and InputDevice.SOURCE_KEYBOARD == InputDevice.SOURCE_KEYBOARD &&
            flags and (KeyEvent.FLAG_SOFT_KEYBOARD or KeyEvent.FLAG_VIRTUAL_HARD_KEY or KeyEvent.FLAG_FALLBACK) == 0
        if (current != null) {
            if (device != current.device || downTime < current.downTime) return false
            when {
                canceled || !hardware -> cancel()
                action == KeyEvent.ACTION_DOWN && repeat > 0 -> return true
                // A later press with a missing release can only interrupt the earlier take.
                downTime != current.downTime -> cancel()
                action == KeyEvent.ACTION_UP -> {
                    press = null
                    current.timer?.cancel()
                    val hold = current.hold
                    if (hold != null) hold.finish(interrupted = !ready(hold))
                    else if (current.needsRecord && ready(null)) openRecorder()
                }
                action != KeyEvent.ACTION_DOWN -> return false
            }
            return true
        }
        if (action != KeyEvent.ACTION_DOWN || canceled || repeat != 0 || !plain || !hardware || !ready(null)) return false

        val next = Press(device, downTime)
        press = next
        val allowed = permitted()
        next.timer = scope.launch(start = CoroutineStart.UNDISPATCHED) {
            delay(300)
            if (press !== next) return@launch
            next.timer = null
            if (!ready(null)) press = null
            else if (!allowed || !permitted()) {
                // Wait for lift before showing a focusable Record button. No repeat or late
                // permission result may start recording or trigger the permission prompt.
                next.needsRecord = true
            } else next.hold = start()
        }
        return true
    }

    val unavailable get() = press?.let { !ready(it.hold) } == true

    fun cancelIfUnavailable() {
        if (unavailable) cancel()
    }

    fun disconnected(device: Int) {
        if (press?.device == device) cancel()
    }

    fun cancel() {
        val current = press ?: return
        press = null
        current.timer?.cancel()
        current.hold?.finish(interrupted = true)
    }
}

internal fun HqModel.spaceVoiceAvailable(gateway: MobileGateway?): Boolean {
    val selected = this.selected ?: return false
    val chat = this.chat ?: return false
    val bot = this.bot ?: return false
    if (!focused || credentialsForm || gateway == null || api !== gateway || gateway.readOnly ||
        !currentGateway(gateway) || gateway.profile != selected.profile || chat.thread.key != selected.key ||
        !chat.thread.supportsVoice(bot) || selected.key in deletingKeys) return false
    if (origin != null && (!origin.includes(selected) || origin.bot(bots, prefs) == null)) return false
    if (chat.held || chat.queue.isNotEmpty() || chat.questions.isNotEmpty() || composing || chatMenuVisible ||
        keyboard.help || keyboard.newWith || keyboard.focus != null || shortcutChoice != null) return false
    return memoFor == null && realtimeTurn == null && OngoingVoice.active == null
}

@Composable
internal fun rememberSpacePushToTalk(
    model: HqModel, ready: (MemoHold?) -> Boolean, permitted: () -> Boolean,
    start: () -> MemoHold, openRecorder: () -> Unit,
): SpacePushToTalk? {
    val activity = LocalActivity.current as? MainActivity ?: return null
    val view = LocalView.current
    val scope = rememberCoroutineScope()
    val available by rememberUpdatedState(ready)
    val permission by rememberUpdatedState(permitted)
    val begin by rememberUpdatedState(start)
    val manual by rememberUpdatedState(openRecorder)
    val space = remember(activity, view, model, model.api, model.account?.key, model.selected?.key) {
        SpacePushToTalk(scope, ready = { hold ->
            // Native text fields, controls and WebViews have their own focused View.
            val focus = activity.currentFocus
            activity.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) &&
                view.isAttachedToWindow && view.isShown && view.hasWindowFocus() &&
                (hold != null || !activity.controlFocused && (focus == null || focus === view)) &&
                available(hold)
        }, permitted = { permission() }, start = { begin() }, openRecorder = { manual() })
    }
    DisposableEffect(space) {
        activity.spacePushToTalk = space
        val inputs = activity.getSystemService(InputManager::class.java)
        val listener = object : InputManager.InputDeviceListener {
            override fun onInputDeviceAdded(deviceId: Int) = Unit
            override fun onInputDeviceChanged(deviceId: Int) = Unit
            override fun onInputDeviceRemoved(deviceId: Int) = space.disconnected(deviceId)
        }
        inputs?.registerInputDeviceListener(listener, null)
        onDispose {
            if (activity.spacePushToTalk === space) activity.spacePushToTalk = null
            inputs?.unregisterInputDeviceListener(listener)
            space.cancel()
        }
    }
    LaunchedEffect(space) {
        snapshotFlow { space.unavailable }.collect { if (it) space.cancelIfUnavailable() }
    }
    return space
}
