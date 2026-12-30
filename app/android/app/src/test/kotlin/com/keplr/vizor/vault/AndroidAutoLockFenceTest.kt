package com.keplr.vizor.vault

import android.app.Activity
import android.os.Looper
import android.view.View
import android.view.WindowManager
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.atomic.AtomicBoolean
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.LooperMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
@LooperMode(LooperMode.Mode.PAUSED)
class AndroidAutoLockFenceTest {
    private class Queue : VaultScheduler {
        val workers = ConcurrentLinkedQueue<() -> Unit>()
        val main = ConcurrentLinkedQueue<() -> Unit>()
        override fun now() = 0L
        override fun requireMain() = Unit
        override fun worker(body: () -> Unit) { workers.add(body) }
        override fun main(body: () -> Unit) { main.add(body) }
        override fun timeout(milliseconds: Long, body: () -> Unit) = AutoCloseable { }
        fun runMain() { while (main.isNotEmpty()) main.remove().invoke() }
    }

    private class Host(val effects: MutableList<Int> = mutableListOf()) : AndroidLifecycleDriver.Host {
        override fun lifecycleFacts() = AdmissionFact.FOREGROUND
        override fun lifecycleEffect(effect: Int) { effects += effect }
    }

    @Test fun anUndrainedLockKeepsTheRealPrivacyPlateAndNativeAdmissionClosed() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        activity.setContentView(View(activity))
        val privacy = AppPrivacyCover(activity, { true }, { true }, driver = TestPrivacyDriver(AppPrivacyState.OPEN),
            readInitialInventory = { it(PrivacyInventory.OCCUPIED) })
        val engine = Any()
        val events = mutableListOf<AppPrivacyTuple>()
        privacy.bind(engine, events::add)
        privacy.attach(engine) { }
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals("released", privacy.ready(engine, events.last()).fields()["status"])
        assertFalse(privacy.held)
        val previous = events.last()
        val queue = Queue()
        val driver = TestSessionDriver().apply { expires = { it == LifecycleEvent.BACKGROUND } }
        val owner = testLifecycleDriver(queue) { driver }
        val selection = SessionSelection(driver) { owner.checkBeforeAdmission() }
        val host = Host()
        owner.attach(host)
        owner.start(host)
        try {
            // This is the production onStop ordering: protect first, then report stop.
            privacy.protectForOsTransition()
            host.effects.clear()
            owner.stop(host)
            assertEquals(1, queue.workers.size)
            assertEquals(listOf(LifecycleEffect.COVER, LifecycleEffect.RETIRE, LifecycleEffect.STOP,
                LifecycleEffect.PUBLISH), host.effects)
            assertTrue(selection.isDraining())
            owner.start(host)
            assertFalse("Returning foreground must not admit work before the queued Lock runs",
                owner.checkBeforeAdmission())
            val touched = AtomicBoolean(false)
            val refused = assertThrows(VaultFailure::class.java) {
                selection.admit({ touched.set(true) }, {})
            }
            assertEquals(VaultFailureCode.INACTIVE, refused.code)
            assertFalse(touched.get())
            assertTrue(privacy.held)
            assertTrue(activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0)
            assertEquals("stale", privacy.ready(engine, previous).fields()["status"])
            assertTrue(privacy.held)
        } finally {
            privacy.destroy()
            controller.pause().stop().destroy()
        }
    }

    @Test fun aLockDrainsAfterItsLastHostIsGone() {
        val queue = Queue()
        val driver = TestSessionDriver()
        val owner = testLifecycleDriver(queue) { driver }
        val host = Host()
        owner.attach(host)
        owner.start(host)
        owner.detach(host)
        host.effects.clear()
        assertTrue(driver.selection().isDraining())
        while (queue.workers.isNotEmpty()) queue.workers.remove().invoke()
        queue.runMain()
        assertFalse(driver.selection().isDraining())
        assertFalse(owner.checkBeforeAdmission())
        assertTrue("A destroyed host runs no effect", host.effects.isEmpty())
    }
}
