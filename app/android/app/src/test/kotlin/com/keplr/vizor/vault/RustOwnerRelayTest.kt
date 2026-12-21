package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

internal class RustOwnerRelayTest {
    @Test fun dirtyDuringAckRefreshesWithoutReplayingTheSameRetirement() {
        val revisions = mutableListOf<Int>()
        var reads = 0
        lateinit var relay: RustOwnerRelay<Int>
        fun sync() {
            relay.drain({ true }, { ++reads }) { index ->
                relay.acknowledge(if (index == 1) 4 else 5, index == 1) {
                    revisions += it
                    LifecycleResult()
                }
            }
        }
        relay = RustOwnerRelay(11, 12, { fail() }, { sync() })
        sync()
        assertEquals(2, reads)
        assertEquals(listOf(4), revisions)
    }

    @Test fun throwingWorkDoneStillErasesTheBorrowedBuffer() {
        val bytes = ByteArray(32) { 1 }
        val relay = RustOwnerRelay<Int>(1, 2, {}, {})
        assertThrows(IllegalStateException::class.java) {
            relay.withErasedBytes(bytes) { error("work_done failed") }
        }
        assertArrayEquals(ByteArray(32), bytes)
    }

    @Test fun faultWinsOverReentrantCancellationAndIsLatchedBeforeDelivery() {
        for (outcome in listOf(ProtectedOutcome.STORAGE, ProtectedOutcome.CLEANUP_UNCERTAIN)) {
            var faults = 0
            val relay = RustOwnerRelay<Int>(ProtectedOutcome.STORAGE, ProtectedOutcome.CLEANUP_UNCERTAIN,
                { faults++ }, { assertEquals(1, faults) })
            relay.acknowledge(7) { LifecycleResult(reply = outcome) }
            relay.apply(LifecycleResult(reply = ProtectedOutcome.CANCELLED))
            assertTrue(relay.storageFault)
            assertEquals(outcome, relay.terminal(ProtectedOutcome.CANCELLED))
            assertEquals(1, faults)
        }
    }
}
