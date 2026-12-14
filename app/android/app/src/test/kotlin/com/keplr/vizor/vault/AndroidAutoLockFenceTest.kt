package com.keplr.vizor.vault

import android.app.Activity
import android.os.Looper
import android.view.View
import android.view.WindowManager
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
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
        val owner = AndroidAutoLockOwner({ 0 }, { true }, queue, selection::prepareFence) {
            event, _, _, _, _ -> AutoLockDecision(event == AutoLockEvent.LOCK_NOW)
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

    @Test fun aNewExplicitLockSurvivesAnOlderDeferredFenceCompletion() {
        val fenceEntered = CountDownLatch(1)
        val releaseFence = CountDownLatch(1)
        val lifecycleReturned = CountDownLatch(1)
        val explicitReturned = CountDownLatch(1)
        val claimed = AtomicBoolean(false)
        val newer = AtomicReference<SessionSelection.Lease?>()
        val driver = SessionTransitionDriver { command, _, _ ->
            when (command) {
                SessionCommand.LOCK_FENCE -> {
                    fenceEntered.countDown()
                    check(releaseFence.await(5, TimeUnit.SECONDS)) { "Deferred fence was not released" }
                    SessionTransitionResult(0, SessionCommand.LOCK_PENDING)
                }
                SessionCommand.LOCK_CLAIM -> {
                    check(claimed.compareAndSet(false, true))
                    SessionTransitionResult(0, SessionCommand.LOCK_PENDING or SessionCommand.LOCK_IN_FLIGHT, 1)
                }
                else -> SessionTransitionResult(0, if (claimed.get())
                    SessionCommand.LOCK_PENDING or SessionCommand.LOCK_IN_FLIGHT else 0)
            }
        }
        val selection = SessionSelection(driver, { 0L }, {}, { true })
        val queue = Queue()
        val owner = AndroidAutoLockOwner({ 0 }, { true }, queue, selection::prepareFence) {
            event, _, _, _, _ -> AutoLockDecision(event == AutoLockEvent.LOCK_NOW)
        }
        val activity = Any()
        owner.attach(activity) { }
        owner.start(activity)
        val lifecycle = Thread({ owner.lockImmediately(); lifecycleReturned.countDown() }, "deferred-lifecycle-lock")
        val worker = Thread({ queue.workers.remove().invoke() }, "deferred-fence-worker")
        val explicit = Thread({ newer.set(selection.beginExplicit()); explicitReturned.countDown() }, "new-explicit-lock")
        try {
            lifecycle.start()
            assertTrue("Lifecycle caller waited for deferred fencing", lifecycleReturned.await(250, TimeUnit.MILLISECONDS))
            assertEquals(1, queue.workers.size)
            worker.start()
            assertTrue(fenceEntered.await(2, TimeUnit.SECONDS))
            explicit.start()
            assertTrue("An explicit claim waited behind the deferred fence monitor",
                explicitReturned.await(250, TimeUnit.MILLISECONDS))
            assertNotNull(newer.get())
            releaseFence.countDown()
            worker.join(2_000)
            assertTrue("Older fence completion cleared the newer explicit Lock's retry policy",
                selection.requiresExplicitLockRetry())
            queue.runMain()
            assertTrue("Older lifecycle delivery cleared the newer explicit Lock's retry policy",
                selection.requiresExplicitLockRetry())
        } finally {
            releaseFence.countDown()
            lifecycle.join(2_000)
            worker.join(2_000)
            explicit.join(2_000)
            assertFalse(lifecycle.isAlive || worker.isAlive || explicit.isAlive)
        }
    }

    @Test fun deferredFencingKeepsTheRealPrivacyPlateAndNativeAdmissionClosed() {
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
        val fenceEntered = CountDownLatch(1)
        val releaseFence = CountDownLatch(1)
        val lifecycleReturned = CountDownLatch(1)
        val queue = Queue()
        lateinit var owner: AndroidAutoLockOwner
        val selection = SessionSelection(TestSessionDriver(), { 0L }, {}, { owner.checkBeforeAdmission() })
        owner = AndroidAutoLockOwner({ 0 }, { true }, queue, {
            val fence = selection.prepareFence()
            val work: () -> Unit = {
                fenceEntered.countDown()
                check(releaseFence.await(5, TimeUnit.SECONDS)) { "Deferred fence was not released" }
                fence()
            }
            work
        }) { event, _, _, _, _ -> AutoLockDecision(event == AutoLockEvent.BACKGROUND) }
        owner.attach(activity) { }
        owner.start(activity)
        // This is the production onStop ordering: protect first, then report stop.
        privacy.protectForOsTransition()
        val lifecycle = Thread({ owner.stop(activity); lifecycleReturned.countDown() }, "covered-lifecycle-stop")
        val worker = Thread({ queue.workers.remove().invoke() }, "covered-fence-worker")
        try {
            lifecycle.start()
            assertTrue("Lifecycle stop waited for its deferred fence", lifecycleReturned.await(250, TimeUnit.MILLISECONDS))
            assertEquals(1, queue.workers.size)
            worker.start()
            assertTrue(fenceEntered.await(2, TimeUnit.SECONDS))
            owner.start(activity)
            assertFalse("Returning foreground must not admit work before the queued fence finishes",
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
            releaseFence.countDown()
            lifecycle.join(2_000)
            worker.join(2_000)
            assertFalse(lifecycle.isAlive || worker.isAlive)
            privacy.destroy()
            controller.pause().stop().destroy()
        }
    }

    @Test fun theLastHostCannotLeaveAQueuedFenceWithoutADrainExecutor() {
        val queue = Queue()
        val selection = TestSessionDriver().selection()
        val owner = AndroidAutoLockOwner({ 0 }, { true }, queue,
            selection::prepareFence, selection::drainWithoutHost) {
            event, _, _, _, _ -> AutoLockDecision(event == AutoLockEvent.LOCK_NOW)
        }
        val host = Any()
        owner.attach(host) { fail("Destroyed Activity received a Lock") }
        owner.start(host)
        owner.lockImmediately()
        assertTrue(owner.detach(host))
        assertEquals(1, queue.workers.size)
        queue.workers.remove().invoke()
        assertTrue(selection.isDraining())
        queue.runMain()
        assertEquals(1, queue.workers.size)
        queue.workers.remove().invoke()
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
        val owner = AndroidAutoLockOwner({ 0 }, { true }, queue,
            selection::prepareFence, selection::drainWithoutHost) {
            event, _, _, _, _ -> AutoLockDecision(event == AutoLockEvent.LOCK_NOW)
        }
        val host = Any()
        owner.attach(host) { fail("Destroyed Activity received a Lock") }
        owner.start(host)
        owner.detach(host)
        queue.workers.remove().invoke()
        queue.runMain()
        queue.workers.remove().invoke()
        assertTrue(selection.isDraining())
        assertTrue(selection.requiresExplicitLockRetry())
        assertEquals(0, selection.state().flags and SessionCommand.LOCK_IN_FLIGHT)
    }
}
