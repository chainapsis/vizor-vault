package com.keplr.vizor.vault

import android.app.Activity
import android.os.Looper
import android.view.View
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.LooperMode
import java.time.Duration

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [30, 35])
@LooperMode(LooperMode.Mode.PAUSED)
class LaunchDrawHoldTest {
    private fun check(block: (View, LaunchDrawHold, () -> Unit) -> Unit) {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val view = View(controller.get())
        controller.get().setContentView(view)
        var released = false
        val hold = LaunchDrawHold(view) { released }
        try { block(view, hold) { released = true } }
        finally { hold.close(); controller.pause().stop().destroy() }
    }

    @Test fun onlyFirstDrawWaitsForReleaseAndLaterDrawsRemainFree() = check { view, _, release ->
        assertTrue(view.viewTreeObserver.dispatchOnPreDraw())
        release()
        assertFalse(view.viewTreeObserver.dispatchOnPreDraw())
        assertFalse(view.viewTreeObserver.dispatchOnPreDraw())
    }

    @Test fun timeoutEndsTheHoldWithoutARelease() = check { view, _, _ ->
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(2999))
        assertTrue(view.viewTreeObserver.dispatchOnPreDraw())
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(1))
        assertFalse(view.viewTreeObserver.dispatchOnPreDraw())
    }

    @Test fun lifecycleOrGuidanceCloseIsImmediateAndIdempotent() = check { view, hold, _ ->
        assertTrue(view.viewTreeObserver.dispatchOnPreDraw())
        hold.close()
        hold.close()
        assertFalse(view.viewTreeObserver.dispatchOnPreDraw())
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(2))
        assertFalse(view.viewTreeObserver.dispatchOnPreDraw())
    }
}
