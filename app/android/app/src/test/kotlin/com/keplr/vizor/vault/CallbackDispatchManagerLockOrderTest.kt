package com.keplr.vizor.vault

import java.lang.ref.Reference
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.ThreadFactory
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import org.junit.Assert.*
import org.junit.Test

/** Actual JDK executor locks, with its idle interrupt held until explicit cleanup. */
class CallbackDispatchManagerLockOrderTest {
    private class ControlledIdleThread(task: Runnable, val onInterrupt: () -> Unit) :
        Thread(task, "camera-lock-order-regression") {
        private val released = AtomicBoolean()
        init { isDaemon = true }
        override fun interrupt() {
            onInterrupt()
            if (released.get()) super.interrupt()
        }
        fun releaseIdleWorker() { released.set(true); super.interrupt() }
    }

    private fun field(manager: CallbackDispatchManager, name: String): Any =
        CallbackDispatchManager::class.java.getDeclaredField(name)
            .apply { isAccessible = true }.get(manager)

    private fun eventually(condition: () -> Boolean) {
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
        while (!condition() && System.nanoTime() < deadline) Thread.yield()
        assertTrue("Bounded callback-worker condition did not complete", condition())
    }

    @Test fun idleShutdownNeverEntersTheExecutorWhileHoldingTheManagerGate() {
        lateinit var manager: CallbackDispatchManager
        lateinit var thread: ControlledIdleThread
        val gateAtInterrupt = CopyOnWriteArrayList<Boolean>()
        manager = CallbackDispatchManager(Executor { it.run() }, ThreadFactory { task ->
            ControlledIdleThread(task) {
                gateAtInterrupt.add(Thread.holdsLock(field(manager, "gate")))
            }.also { thread = it }
        })
        val lease = manager.acquire()!!
        val executed = CountDownLatch(1)
        assertTrue(lease.dispatch { executed.countDown() })
        assertTrue(executed.await(5, TimeUnit.SECONDS))
        eventually { thread.state == Thread.State.WAITING &&
            thread.stackTrace.any { it.className == ThreadPoolExecutor::class.java.name && it.methodName == "getTask" } }
        try {
            // Observe but defer the idle interrupt: old code fails by assertion,
            // never by depending on an occasional deadlock or test timeout.
            lease.retire()
            assertTrue(gateAtInterrupt.isNotEmpty())
            assertTrue("shutdown took the executor lock under manager gate", gateAtInterrupt.none { it })
            assertTrue(manager.hasWorker)
        } finally {
            thread.releaseIdleWorker()
            thread.join(5000)
        }
        eventually { !manager.hasWorker }
        assertFalse(thread.isAlive)
    }

    @Test fun successorNotificationWaitsForActualExecutorTerminationAndLeavesTheGate() {
        lateinit var manager: CallbackDispatchManager
        lateinit var thread: ControlledIdleThread
        lateinit var pool: ThreadPoolExecutor
        val notifications = CopyOnWriteArrayList<Pair<Boolean, Boolean>>()
        val notified = CountDownLatch(1)
        manager = CallbackDispatchManager(Executor { task ->
            notifications.add(pool.isTerminated to Thread.holdsLock(field(manager, "gate")))
            task.run()
        }, ThreadFactory { task -> ControlledIdleThread(task) {}.also { thread = it } })
        val lease = manager.acquire()!!
        pool = field(manager, "delegate") as ThreadPoolExecutor
        val executed = CountDownLatch(1)
        val waiter = CaptureWorkerWaiter { notified.countDown() }
        assertTrue(lease.dispatch { executed.countDown() })
        assertTrue(executed.await(5, TimeUnit.SECONDS))
        eventually { thread.state == Thread.State.WAITING && thread.stackTrace.any { it.methodName == "getTask" } }
        try {
            lease.retire()
            assertNull(manager.acquire(waiter))
            assertTrue(manager.hasWorker)
            assertTrue(notifications.isEmpty())
        } finally {
            thread.releaseIdleWorker()
            thread.join(5000)
        }
        assertTrue(notified.await(5, TimeUnit.SECONDS))
        Reference.reachabilityFence(waiter)
        assertEquals(listOf(true to false), notifications)
        assertFalse(manager.hasWorker)
        val successor = manager.acquire()!!
        assertFalse(lease.dispatch {})
        successor.retire()
        eventually { !manager.hasWorker }
        assertEquals(2, manager.workerCreations)
    }

    @Test fun abruptWorkerExitDoesNotReleaseTheStillActiveDelegate() {
        val failed = CountDownLatch(1)
        val completed = CountDownLatch(1)
        val manager = CallbackDispatchManager(Executor { it.run() }, ThreadFactory { task ->
            Thread(task, "camera-abrupt-exit-regression").apply {
                isDaemon = true
                uncaughtExceptionHandler = Thread.UncaughtExceptionHandler { _, _ -> failed.countDown() }
            }
        })
        val lease = manager.acquire()!!
        assertTrue(lease.dispatch { throw IllegalStateException("expected callback failure") })
        assertTrue(failed.await(5, TimeUnit.SECONDS))
        assertTrue(manager.hasWorker)
        assertNull(manager.acquire())
        assertTrue(lease.dispatch { completed.countDown() })
        assertTrue(completed.await(5, TimeUnit.SECONDS))
        lease.retire()
        eventually { !manager.hasWorker }
        assertEquals(1, manager.workerCreations)
    }

    @Test fun unusedLeaseRetirementReleasesThePoolWithoutCreatingAThread() {
        var created = 0
        val manager = CallbackDispatchManager(Executor { it.run() }, ThreadFactory { task ->
            created++; Thread(task)
        })
        repeat(2) {
            val lease = manager.acquire()!!
            lease.retire()
            assertFalse(manager.hasWorker)
        }
        assertEquals(0, created)
    }
}
