package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class WalletEntryPresentationTest {
    private fun reply(epoch: Any? = 7L, surface: Any? = "home", version: Any? = 1): Map<String, Any?> =
        mapOf("version" to version, "epoch" to epoch, "surface" to surface)

    @Test fun eitherCompletionOrderRequiresConcealmentAndNativeOpenedForHome() {
        for (ackFirst in listOf(true, false)) {
            val gate = WalletEntryPresentationGate(7)
            if (ackFirst) gate.rendered(reply()) else gate.completed(true)
            assertFalse(gate.ready())
            gate.concealed()
            assertFalse(gate.ready())
            if (ackFirst) gate.completed(true) else gate.rendered(reply())
            assertTrue(gate.ready())
            gate.completed(false)
            gate.rendered(reply())
            assertTrue(gate.ready())
        }
    }

    @Test fun homeCannotAdoptFailureButTheActualFailureFrameCanReleaseIt() {
        val gate = WalletEntryPresentationGate(7)
        gate.concealed()
        gate.rendered(reply())
        gate.completed(false)
        assertFalse(gate.ready())
        gate.rendered(reply(surface = "entryFailure"))
        assertTrue(gate.ready())
        assertFalse(gate.wantsHome())
    }

    @Test fun postOpenFlutterFailureReleasesPresentationWithoutHomeAuthority() {
        val gate = WalletEntryPresentationGate(7)
        gate.concealed()
        gate.completed(true)
        gate.rendered(reply(surface = "entryFailure"))
        assertTrue(gate.ready())
        assertFalse(gate.wantsHome())
    }

    @Test fun malformedLoadingNullAndStaleRepliesNeverUncover() {
        val invalid = listOf(null, true, emptyMap<String, Any>(),
            reply(version = true), reply(version = 1L), reply(version = 1.0), reply(version = 2),
            reply(epoch = true), reply(epoch = 7.0), reply(epoch = 0), reply(epoch = -1L),
            reply(epoch = Long.MAX_VALUE), reply(epoch = 6L), reply(epoch = 8L),
            reply(surface = null), reply(surface = "loading"), reply(surface = "opened"), reply(surface = true),
            reply() + ("extra" to true))
        for (value in invalid) {
            val gate = WalletEntryPresentationGate(7)
            gate.concealed()
            gate.completed(true)
            gate.rendered(value)
            assertFalse("Invalid reply: $value", gate.ready())
        }
        val gate = WalletEntryPresentationGate(7)
        gate.concealed(); gate.completed(true); gate.rendered(reply(epoch = 7))
        assertTrue(gate.ready())
    }

    @Test fun lostAckNeverHoldsNativeCompletionAndRetiredLeaseCannotBeRevived() {
        val gate = WalletEntryPresentationGate(7)
        gate.concealed()
        gate.completed(true)
        assertFalse(gate.ready())
        gate.retire()
        gate.rendered(reply())
        gate.completed(true)
        assertFalse(gate.ready())
        val successor = WalletEntryPresentationGate(8)
        successor.concealed(); successor.completed(true); successor.rendered(reply())
        assertFalse(successor.ready())
        successor.rendered(reply(epoch = 8L))
        assertTrue(successor.ready())
    }

    @Test fun entryEpochsArePositiveAndIndependentOfRetirementReplies() {
        val first = nextWalletEntryPresentationEpoch()
        val retired = nextWalletSelectionRetiredEvent()
        val second = nextWalletEntryPresentationEpoch()
        assertTrue(first > 0)
        assertTrue(second > first)
        val gate = WalletEntryPresentationGate(second)
        gate.concealed(); gate.completed(true)
        gate.rendered(retired + ("rendered" to true))
        assertFalse(gate.ready())
    }
}
