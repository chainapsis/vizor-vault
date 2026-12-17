package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

/**
 * Cleanup that outlives its notice deadline: the owner stays installed and
 * keeps refusing new requests, reports one non-terminal delay and settles only
 * on the real native result. Late completion recovers without a fault.
 */
class SigningRoundCleanupDeadlineTest {
    private val notice = SigningCleanupWatch.SIGNING_CLEANUP_NOTICE_MILLIS

    private class Fixture {
        val scheduler = RoundScheduler()
        val native = RoundNativeFake()
        val protected = RoundProtectedFake(native)
        val events = mutableListOf<Map<String, Any?>>()
        var foreground = true
        val adapter = AndroidSigningRoundAdapter(
            scheduler, native, protected, { foreground }, { true }, {}, events::add, native::decode,
        )
        val id = "ab".repeat(32)
        val nextId = "cd".repeat(32)

        fun capture(): String {
            val alias = adapter.start(id).getOrThrow().handle
            assertTrue(adapter.scanFrame(alias, byteArrayOf(1)).getOrThrow().complete)
            assertTrue(adapter.cameraStopped(alias))
            return alias
        }

        val gate = AndroidVaultStorageGate()
        val owner = gate.reserveOwner()

        fun response(): Map<String, Any?> {
            val alias = capture()
            var review: Result<Map<String, Any?>>? = null
            adapter.acknowledgeHidden(id, alias) { review = it }
            scheduler.drain()
            val ready = review!!.getOrThrow()
            var response: Result<Map<String, Any?>>? = null
            adapter.finish(id, ready["reviewId"] as String, ready["binding"] as String) { response = it }
            scheduler.drain()
            val reply = response!!.getOrThrow()
            assertEquals("response", reply["phase"])
            return reply
        }

        /** Starts review preparation and withholds its native worker. */
        fun heldPreparation(ownerCurrent: () -> Boolean = { true }): () -> Unit {
            val alias = capture()
            adapter.acknowledgeHidden(id, alias, ownerCurrent) {}
            return scheduler.workers.removeFirst()
        }

        fun delayed() = events.filter { it["phase"] == "cleanupDelayed" }
        fun revoked() = events.filter { it["phase"] == "revoked" }

        /** Advances in poll-sized steps so each 20ms native recheck runs. */
        fun elapse(milliseconds: Long) {
            var left = milliseconds
            while (left > 0) {
                val step = minOf(20L, left)
                scheduler.advance(step)
                scheduler.timers.removeAll { it.closed }
                left -= step
            }
        }

        fun assertStillBlocking(closed: Result<Boolean>?) {
            assertNull("Cleanup must not be reported before native settles", closed)
            assertTrue(adapter.hasOwner)
            assertTrue(adapter.cleanupOverdue)
            assertFalse("The notice alone is not a cleanup fault", adapter.hasCleanupFault)
            assertEquals(VaultFailureCode.BUSY, (adapter.start(nextId).exceptionOrNull() as VaultFailure).code)
            assertTrue("A retired response stays hidden", adapter.redisplay(id).isFailure)
            assertTrue(revoked().isEmpty())
        }

        fun assertRecovered(closed: Result<Boolean>?) {
            assertTrue(closed!!.getOrThrow())
            assertFalse(adapter.hasOwner)
            assertFalse(adapter.cleanupOverdue)
            assertFalse(adapter.hasCleanupFault)
            assertEquals(1, revoked().size)
            assertTrue(adapter.start(nextId).isSuccess)
            adapter.terminate(nextId) {}
            scheduler.drain()
        }
    }

    @Test fun closingAResponseWaitsPastTheDeadlineAndRecoversOnlyWhenRustSettles() {
        for (late in listOf(false, true)) {
            val f = Fixture()
            f.response()
            f.native.terminalStatus = 4 // Rust keeps reporting Pending.
            var closed: Result<Boolean>? = null
            f.adapter.terminate(f.id) { closed = it }
            f.elapse(notice - 20)
            assertNull(closed)
            assertTrue("No notice inside the protected-action budget", f.delayed().isEmpty())
            assertFalse(f.adapter.cleanupOverdue)

            f.elapse(40)
            assertEquals(listOf(SigningCleanupWatch.delayedEvent(f.id)), f.delayed())
            f.assertStillBlocking(closed)

            // A caller that joins after the deadline is told immediately.
            var joined: Result<Boolean>? = null
            f.adapter.terminate(f.id) { joined = it }
            f.scheduler.drain()
            assertEquals(2, f.delayed().size)
            assertNull(joined)

            if (!late) {
                f.elapse(10 * notice)
                assertEquals("The deadline reports once", 2, f.delayed().size)
                f.assertStillBlocking(closed)
                assertNull(joined)
                continue
            }
            f.native.terminalStatus = 0
            f.elapse(40)
            f.assertRecovered(closed)
            assertTrue(joined!!.getOrThrow())
            f.elapse(2 * notice)
            assertEquals("A settled cleanup leaves no stale notice", 2, f.delayed().size)
        }
    }

    @Test fun cleanupThatSettlesInsideTheBudgetNeverReportsADelay() {
        val f = Fixture()
        f.response()
        f.native.terminalStatus = 4
        var closed: Result<Boolean>? = null
        f.adapter.terminate(f.id) { closed = it }
        f.elapse(notice / 2)
        f.native.terminalStatus = 0
        f.elapse(40)
        f.assertRecovered(closed)
        f.elapse(2 * notice)
        assertTrue(f.delayed().isEmpty())
    }

    @Test fun cancellingAScanWhoseIntakeStaysPendingReportsTheDelay() {
        for (late in listOf(false, true)) {
            val f = Fixture()
            val alias = f.adapter.start(f.id).getOrThrow().handle
            f.native.cancellationStatus = 4
            var cancelled: Result<SigningScanCancelOutcome>? = null
            f.adapter.cancelScan(f.id, alias) { cancelled = it }
            f.elapse(notice + 20)
            assertEquals(1, f.delayed().size)
            assertNull(cancelled)
            assertTrue(f.adapter.hasOwner)
            assertTrue(f.adapter.cleanupOverdue)
            assertFalse(f.adapter.hasCleanupFault)
            assertEquals(VaultFailureCode.BUSY, (f.adapter.start(f.nextId).exceptionOrNull() as VaultFailure).code)
            if (!late) {
                f.elapse(10 * notice)
                assertNull(cancelled)
                assertTrue(f.adapter.hasOwner)
                assertEquals(1, f.delayed().size)
                continue
            }
            f.native.cancellationStatus = 0
            f.elapse(40)
            assertEquals(SigningScanCancelStatus.REVOKED, cancelled!!.getOrThrow().status)
            assertFalse(f.adapter.hasOwner)
            assertFalse(f.adapter.cleanupOverdue)
            assertFalse(f.adapter.hasCleanupFault)
        }
    }

    @Test fun backgroundBehindAPreparationWorkerReportsTheDelayUntilTheWorkerReturns() {
        for (late in listOf(false, true)) {
            val f = Fixture()
            val worker = f.heldPreparation()
            // Actual background retires the owner; Flutter's terminal close joins it.
            f.foreground = false
            f.adapter.interrupt()
            var closed: Result<Boolean>? = null
            f.adapter.terminate(f.id) { closed = it }
            // The user returns while the retired owner is still draining.
            f.foreground = true
            f.elapse(notice + 20)
            assertEquals(1, f.delayed().size)
            f.assertStillBlocking(closed)
            if (!late) {
                f.elapse(10 * notice)
                f.assertStillBlocking(closed)
                assertEquals(1, f.delayed().size)
                continue
            }
            worker()
            f.elapse(40)
            f.assertRecovered(closed)
        }
    }

    @Test fun accountSwitchBehindAPreparationWorkerReportsTheDelayUntilTheWorkerReturns() {
        for (late in listOf(false, true)) {
            val f = Fixture()
            var ownerCurrent = true
            val worker = f.heldPreparation { ownerCurrent }
            // The selected account changes; Flutter's terminal close queues behind the worker.
            ownerCurrent = false
            var closed: Result<Boolean>? = null
            f.adapter.terminate(f.id) { closed = it }
            f.elapse(notice + 20)
            assertEquals(1, f.delayed().size)
            f.assertStillBlocking(closed)
            if (!late) {
                f.elapse(10 * notice)
                f.assertStillBlocking(closed)
                continue
            }
            worker()
            f.elapse(40)
            f.assertRecovered(closed)
            assertEquals(0, f.native.approvals)
        }
    }

    @Test fun hidingAResponseBehindAFrameWorkerReportsTheDelay() {
        for (late in listOf(false, true)) {
            val f = Fixture()
            val display = f.response()["displayId"] as String
            var frame: Result<RoundResponseFrame>? = null
            f.adapter.frame(f.id, display, 0, f.owner.acquireUse(), { f.owner.isCurrent }) { frame = it }
            // The native frame call has not returned.
            val worker = f.scheduler.workers.removeFirst()
            var hidden: Boolean? = null
            f.adapter.conceal(f.id, display) { hidden = it }
            f.elapse(notice - 20)
            assertTrue(f.delayed().isEmpty())
            f.elapse(40)
            assertEquals(listOf(SigningCleanupWatch.delayedEvent(f.id)), f.delayed())
            assertNull(hidden)
            assertTrue(f.adapter.hasOwner)
            assertTrue(f.adapter.cleanupOverdue)
            assertFalse(f.adapter.hasCleanupFault)
            assertEquals(VaultFailureCode.BUSY, (f.adapter.redisplay(f.id).exceptionOrNull() as VaultFailure).code)
            assertEquals(VaultFailureCode.BUSY, (f.adapter.start(f.nextId).exceptionOrNull() as VaultFailure).code)
            if (!late) {
                f.elapse(10 * notice)
                assertNull(hidden)
                assertEquals(1, f.delayed().size)
                continue
            }
            worker()
            f.elapse(40)
            assertEquals(true, hidden)
            frame?.getOrNull()?.close()
            assertFalse(f.adapter.cleanupOverdue)
            assertFalse(f.adapter.hasCleanupFault)
            f.elapse(2 * notice)
            assertEquals("A settled hide leaves no stale notice", 1, f.delayed().size)

            // The terminal close after Done gets its own full budget.
            f.native.terminalStatus = 4
            var closed: Result<Boolean>? = null
            f.adapter.terminate(f.id) { closed = it }
            f.elapse(notice - 20)
            assertEquals(1, f.delayed().size)
            f.native.terminalStatus = 0
            f.elapse(40)
            f.assertRecovered(closed)
        }
    }

    @Test fun aRetainedOwnerGetsAFreshBudgetForItsNextCleanup() {
        val f = Fixture()
        f.response()
        val alias = f.adapter.start(f.id).getOrThrow().handle
        f.native.cancellationStatus = 4
        var cancelled: Result<SigningScanCancelOutcome>? = null
        f.adapter.cancelScan(f.id, alias) { cancelled = it }
        f.elapse(notice - 1_000)
        f.native.cancellationStatus = 0
        f.elapse(40)
        assertTrue(cancelled!!.getOrThrow().retained)
        assertTrue("The response owner is retained", f.adapter.hasOwner)

        f.native.terminalStatus = 4
        var closed: Result<Boolean>? = null
        f.adapter.terminate(f.id) { closed = it }
        f.elapse(notice - 20)
        assertTrue("The earlier cleanup's deadline does not carry over", f.delayed().isEmpty())
        f.elapse(40)
        assertEquals(1, f.delayed().size)
        assertNull(closed)
    }
}
