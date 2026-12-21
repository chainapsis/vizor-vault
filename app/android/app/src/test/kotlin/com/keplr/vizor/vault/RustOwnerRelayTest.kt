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

    @Test fun failedStatusPrecedesAbsentAndCancelledAcrossBeginFamilies() {
        for (storage in listOf(SettingsOutcome.STORAGE, PresentationWriteOutcome.STORAGE,
                SetupOutcome.STORAGE, AdditionOutcome.STORAGE, PassphraseAccountOutcome.STORAGE)) {
            assertEquals(storage, LifecycleResult.lost.ownerReply(storage))
            val result = LifecycleResult(status = VaultStatusCode.INVALID_INPUT, reply = 3)
            assertEquals(storage, result.ownerReply(storage))
            assertEquals(3, LifecycleResult(reply = 3).ownerReply(storage))
        }
    }

    @Test fun failedAckOverridesSuccessEvenWhenTheReceiptIsLost() {
        for (throws in listOf(false, true)) {
            var faults = 0
            val relay = RustOwnerRelay<Int>(11, 12, { faults++ }, {})
            relay.acknowledge(4) {
                if (throws) error("lost ack")
                LifecycleResult(status = VaultStatusCode.INVALID_INPUT, reply = 3)
            }
            relay.observe(1)
            assertEquals(11, relay.terminal(1))
            assertEquals(1, faults)
        }
    }

    @Test fun staleOrLostSetupSnapshotGrantsNoDisplay() {
        val snap = NativeSetupSnapshot(1, SetupPhase.WORDS_READY, 0, 1, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        assertNull(readSetupSnapshot(1) { error("lost") })
        assertNull(readSetupSnapshot(1) { snap.copy(ticket = 0, outcome = SetupOutcome.STORAGE) })
        assertNull(readSetupSnapshot(1) { snap.copy(ticket = 2) })
        assertSame(snap, readSetupSnapshot(1) { snap })
    }

    @Test fun focusLossCoversExactlyOnceEvenIfAlreadyInactive() {
        val window = WindowActivity()
        var covers = 0
        window.resume {}
        window.focus(true, {}, {})
        repeat(2) { n ->
            window.focus(false, {}, { covers++ }, { covers++ })
            assertEquals(n + 1, covers)
        }
    }
}
