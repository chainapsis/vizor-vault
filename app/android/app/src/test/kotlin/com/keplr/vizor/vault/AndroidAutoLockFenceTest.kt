package com.keplr.vizor.vault

import android.app.Activity
import android.os.Looper
import android.view.View
import android.view.WindowManager
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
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

    @Test fun lifecycleLockReturnsWhileAnotherRustStepOwnsTheSessionMonitor() {
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        val returned = CountDownLatch(1)
        val driver = TestSessionDriver().apply {
            lockStep = {
                entered.countDown()
                check(release.await(5, TimeUnit.SECONDS)) { "Held Rust step was not released" }
                true
            }
        }
        val selection = driver.selection()
        val lease = checkNotNull(selection.begin())
        val queue = Queue()
        val owner = AndroidAutoLockOwner({ 0 }, { true }, queue, selection::lifecycleLockRequested) {
            event, _, _, _, _ -> AutoLockDecision(event == AutoLockEvent.LOCK_NOW, false)
        }
        val activity = Any()
        owner.attach(activity) { }
        owner.start(activity)
        val worker = Thread({ selection.step(lease) }, "held-rust-step")
        val lifecycle = Thread({ owner.lockImmediately(); returned.countDown() }, "lifecycle-lock")
        try {
            worker.start()
            assertTrue("Rust step did not reach its deterministic hold", entered.await(2, TimeUnit.SECONDS))
            lifecycle.start()
            val returnedDuringHold = returned.await(250, TimeUnit.MILLISECONDS)
            assertTrue("Lifecycle Lock waited on the held Rust step's monitor: ${lifecycle.state}", returnedDuringHold)
            assertEquals("Lifecycle returned only after the held step was released", 1L, release.count)
        } finally {
            release.countDown()
            worker.join(2_000)
            lifecycle.join(2_000)
            assertFalse("Rust worker did not settle", worker.isAlive)
            assertFalse("Lifecycle caller did not settle", lifecycle.isAlive)
        }
    }

    @Test fun aRefusedExplicitClaimLeavesNoRetryIntentBehind() {
        val selection = SessionSelection(SessionTransitionDriver { command, _, _ ->
            SessionTransitionResult(if (command == SessionCommand.LOCK_CLAIM) 4 else 0,
                SessionCommand.LOCK_PENDING or SessionCommand.LOCK_IN_FLIGHT)
        }, { 0L }, {}, { true })
        assertNull(selection.beginExplicit())
        assertFalse("A refused explicit Lock must not acquire retry policy",
            selection.requiresExplicitLockRetry())
    }

    @Test fun aUserLockClaimedOnANewFenceKeepsItsRetryPolicyFromTheOlderLifecycleRequest() {
        val driver = TestSessionDriver()
        val selection = driver.selection()
        // Rust fenced for lifecycle. The user claims it before that request settles.
        driver.call(SessionCommand.LOCK_FENCE, 0, 0)
        val explicit = checkNotNull(selection.beginExplicit())
        selection.lifecycleLockRequested()
        assertTrue(selection.requiresExplicitLockRetry())
        driver.clock = { 120_000 }
        assertEquals(5, selection.step(explicit).status)
        selection.lifecycleLockRequested()
        assertTrue("An older lifecycle request cleared a failed user Lock's deliberate retry",
            selection.requiresExplicitLockRetry())
    }

    @Test fun anUndeliveredLockKeepsTheRealPrivacyPlateAndNativeAdmissionClosed() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        activity.setContentView(View(activity))
        val privacy = AppPrivacyCover(activity, { true }, { true }, driver = TestPrivacyDriver(AppPrivacyState.OPEN))
        val engine = Any()
        val events = mutableListOf<AppPrivacyTuple>()
        privacy.bind(engine, events::add)
        privacy.attach(engine) { }
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals("released", privacy.ready(engine, events.last()).fields()["status"])
        assertFalse(privacy.held)
        val previous = events.last()
        val queue = Queue()
        lateinit var owner: AndroidAutoLockOwner
        val selection = SessionSelection(TestSessionDriver(), { 0L }, {}, { owner.checkBeforeAdmission() })
        owner = testAutoLockOwner(queue, selection) { it == AutoLockEvent.BACKGROUND }
        owner.attach(activity) { fail("The Lock is still queued") }
        owner.start(activity)
        try {
            // This is the production onStop ordering: protect first, then report stop.
            privacy.protectForOsTransition()
            owner.stop(activity)
            assertEquals(1, queue.main.size)
            assertTrue(selection.isDraining())
            owner.start(activity)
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

    @Test fun theLastHostCannotLeaveAQueuedFenceWithoutADrainExecutor() {
        val queue = Queue()
        val selection = TestSessionDriver().selection()
        val owner = testAutoLockOwner(queue, selection, selection::drainWithoutHost) { it == AutoLockEvent.LOCK_NOW }
        val host = Any()
        owner.attach(host) { fail("Destroyed Activity received a Lock") }
        owner.start(host)
        owner.lockImmediately()
        assertTrue(owner.detach(host))
        assertTrue(queue.workers.isEmpty())
        assertTrue(selection.isDraining())
        queue.runMain()
        while (queue.workers.isNotEmpty()) queue.workers.remove().invoke()
        assertFalse(selection.isDraining())
        assertFalse(owner.checkBeforeAdmission())
    }

    @Test fun lastHostCleanupPreservesAFailedExplicitLocksDeliberateRetry() {
        val queue = Queue()
        val driver = TestSessionDriver()
        val selection = driver.selection()
        val explicit = checkNotNull(selection.beginExplicit())
        driver.clock = { 120_000 }
        assertEquals(5, selection.step(explicit).status)
        val owner = testAutoLockOwner(queue, selection, selection::drainWithoutHost) { it == AutoLockEvent.LOCK_NOW }
        val host = Any()
        owner.attach(host) { fail("Destroyed Activity received a Lock") }
        owner.start(host)
        owner.detach(host)
        queue.runMain()
        assertEquals(1, queue.workers.size)
        queue.workers.remove().invoke()
        assertTrue(selection.isDraining())
        assertTrue(selection.requiresExplicitLockRetry())
        assertEquals(0, selection.state().flags and SessionCommand.LOCK_IN_FLIGHT)
    }
}
