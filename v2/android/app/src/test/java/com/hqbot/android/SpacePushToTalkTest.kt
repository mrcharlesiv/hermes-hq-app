package com.hqbot.android

import android.view.InputDevice
import android.view.KeyCharacterMap
import android.view.KeyEvent as K
import com.hqbot.android.memorecorder.MemoHold
import com.hqbot.android.memorecorder.MemoNotice
import com.hqbot.android.memorecorder.MemoPhase
import com.hqbot.android.memorecorder.MemoRelease
import com.hqbot.android.memorecorder.MemoSession as Recorder
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.*
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class SpacePushToTalkTest {
    private class Gesture(scope: CoroutineScope, attach: Boolean = true) {
        var ready = true
        var permission = true
        var starts = 0
        var manual = 0
        var offers = 0
        var hold: MemoHold? = null
        val session = Recorder(demo = true, current = { true }, foreground = { true },
            permitted = { error("Demo never checks the device") }, now = { 0L },
            stopAudio = {}, onClose = {}, audioAvailable = { true })
        val keys = SpacePushToTalk(scope, ready = { ready && it === hold }, permitted = { permission },
            start = {
                starts++
                val target = MemoRelease("Otto", { true }) { _, _ -> error("No network in this test") }
                MemoHold(target, keyboard = true).also {
                    hold = it
                    if (attach) {
                        it.attach(session) { _, _ -> offers++ }
                        it.showedRecipient()
                    }
                }
            }, openRecorder = { manual++ })

        fun key(
            action: Int = K.ACTION_DOWN, code: Int = K.KEYCODE_SPACE, device: Int = 5, time: Long = 100,
            repeat: Int = 0, flags: Int = 0, source: Int = InputDevice.SOURCE_KEYBOARD,
            plain: Boolean = true, canceled: Boolean = false,
        ) = keys.key(action, code, device, time, repeat, flags, source, plain, canceled)
    }

    @Test fun onlyAnInitialBareHardwareSpaceCanArmTheTimer() = runTest {
        val g = Gesture(this)
        assertFalse(g.key(code = K.KEYCODE_A))
        assertFalse(g.key(plain = false))
        assertFalse(g.key(device = KeyCharacterMap.VIRTUAL_KEYBOARD))
        assertFalse(g.key(source = InputDevice.SOURCE_GAMEPAD))
        assertFalse(g.key(flags = K.FLAG_SOFT_KEYBOARD))
        assertFalse(g.key(flags = K.FLAG_VIRTUAL_HARD_KEY))
        assertFalse(g.key(flags = K.FLAG_FALLBACK))
        assertFalse(g.key(repeat = 1))
        assertFalse(g.key(canceled = true))
        assertFalse(g.key(K.ACTION_UP))
        g.ready = false
        assertFalse(g.key())
        advanceTimeBy(500)
        assertFalse(g.keys.down)
        assertEquals(0, g.starts)
    }

    @Test fun repeatsCannotRestartTheTimerAndOnlyTheOwningReleaseCanFinish() = runTest {
        val g = Gesture(this)
        assertTrue(g.key())
        advanceTimeBy(220)
        assertTrue(g.key(repeat = 1))
        advanceTimeBy(79)
        assertEquals(0, g.starts)
        advanceTimeBy(1)
        runCurrent()
        assertTrue(g.key(repeat = 2))
        assertTrue(g.key(repeat = 3, time = 102))
        assertFalse(g.keys.touchDown())
        assertFalse(g.key(K.ACTION_UP, device = 6))
        assertFalse(g.key(K.ACTION_UP, time = 90))
        assertFalse(g.key(K.ACTION_UP, code = K.KEYCODE_A))
        assertEquals(MemoPhase.Holding, g.session.state.phase)
        assertEquals(1, g.starts)
        assertTrue(g.key(K.ACTION_UP, plain = false))
        assertFalse(g.key(K.ACTION_UP))
        assertEquals(1, g.offers)
        assertTrue(g.session.state.canReview)
    }

    @Test fun tapTypingLostEligibilityAndDisconnectNeverStartLater() = runTest {
        for (reason in listOf("tap", "typing", "cancel", "escape", "focus", "covered", "removed", "pause", "touch")) {
            val g = Gesture(this)
            assertTrue(g.key())
            advanceTimeBy(200)
            when (reason) {
                "tap" -> assertTrue(g.key(K.ACTION_UP))
                "touch" -> assertTrue(g.keys.touchDown())
                "typing" -> assertFalse(g.key(code = K.KEYCODE_A))
                "cancel" -> assertTrue(g.key(K.ACTION_UP, canceled = true))
                "escape" -> assertFalse(g.key(code = K.KEYCODE_ESCAPE))
                "focus" -> g.ready = false
                "covered" -> { g.ready = false; g.keys.cancelIfUnavailable(); g.ready = true }
                "removed" -> g.keys.disconnected(5)
                "pause" -> g.keys.cancel()
            }
            advanceTimeBy(400)
            g.ready = true
            assertFalse(reason, g.keys.down)
            assertFalse(reason, g.key(repeat = 1))
            assertEquals(reason, 0, g.starts + g.manual)
        }
    }

    @Test fun cancellationStopsTheTakeWithoutOfferingItEvenWithSendOnRelease() = runTest {
        for (reason in listOf("escape", "cancel", "pause", "removed", "covered", "stale up", "ambiguous")) {
            val g = Gesture(this)
            assertTrue(g.key())
            advanceTimeBy(301)
            g.keys.disconnected(4)
            assertTrue(g.session.state.held)
            when (reason) {
                "escape" -> assertTrue(g.key(code = K.KEYCODE_ESCAPE))
                "cancel" -> assertTrue(g.key(K.ACTION_UP, canceled = true))
                "pause" -> g.keys.cancel()
                "removed" -> g.keys.disconnected(5)
                "covered" -> { g.ready = false; g.keys.cancelIfUnavailable() }
                "ambiguous" -> assertTrue(g.key(K.ACTION_UP, time = 101))
                "stale up" -> { g.ready = false; assertTrue(g.key(K.ACTION_UP)) }
            }
            assertFalse(reason, g.key(K.ACTION_UP))
            assertFalse(reason, g.session.state.streaming)
            assertEquals(reason, MemoNotice.Interrupted, g.session.state.notice)
            assertEquals(reason, 0, g.offers)
        }
    }

    @Test fun aPermissionChangeCannotUpgradeThePressOrActivateTheRecordButton() = runTest {
        for (allowedAtDown in listOf(false, true)) {
            val g = Gesture(this)
            g.permission = allowedAtDown
            assertTrue(g.key())
            g.permission = !allowedAtDown
            advanceTimeBy(301)
            assertTrue(g.key(repeat = 1))
            assertEquals(0, g.manual)
            g.permission = true
            assertTrue(g.key(K.ACTION_UP))
            assertFalse(g.key(K.ACTION_UP))
            assertEquals(0, g.starts)
            assertEquals(1, g.manual)
        }
        val g = Gesture(this)
        g.permission = false
        assertTrue(g.key())
        advanceTimeBy(301)
        g.keys.cancel()
        assertFalse(g.key(K.ACTION_UP))
        assertEquals(0, g.manual)
    }

    @Test fun releasingBeforeTheRecorderMountsCannotStartAudioLater() = runTest {
        val g = Gesture(this, attach = false)
        assertTrue(g.key())
        advanceTimeBy(301)
        assertTrue(g.key(K.ACTION_UP))
        requireNotNull(g.hold).attach(g.session)
        assertEquals(MemoPhase.Closed, g.session.state.phase)
        assertEquals(0, g.offers)
    }
}
