package com.keplr.vizor.vault

import android.os.Looper
import android.os.SystemClock
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.LooperMode
import java.time.Duration
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
@LooperMode(LooperMode.Mode.PAUSED)
class SystemVaultSchedulerTest {
    @Test fun closingOneTimeoutLeavesTheOtherAtItsOriginalDeadline() {
        val scheduler = SystemVaultScheduler()
        val main = shadowOf(Looper.getMainLooper())
        val events = mutableListOf<String>()
        val cancelled = scheduler.timeout(10) { events.add("cancelled") }
        scheduler.timeout(10) { events.add("due") }
        cancelled.close()
        main.idleFor(Duration.ofMillis(9))
        assertTrue(events.isEmpty())
        main.idleFor(Duration.ofMillis(1))
        assertEquals(listOf("due"), events)
        assertEquals(SystemClock.elapsedRealtime(), scheduler.now())
    }

    @Test fun instancesShareOneWorkerAndPostBackToMain() {
        val first = SystemVaultScheduler()
        val second = SystemVaultScheduler()
        val worker = CompletableFuture<Thread>()
        val next = CompletableFuture<Thread>()
        var delivered = false
        first.worker {
            first.main {
                first.requireMain()
                delivered = true
            }
            worker.complete(Thread.currentThread())
        }
        second.worker { next.complete(Thread.currentThread()) }
        val thread = worker.get(5, TimeUnit.SECONDS)
        assertNotSame(Looper.getMainLooper().thread, thread)
        assertSame(thread, next.get(5, TimeUnit.SECONDS))
        assertFalse(delivered)
        shadowOf(Looper.getMainLooper()).idle()
        assertTrue(delivered)
    }
}
