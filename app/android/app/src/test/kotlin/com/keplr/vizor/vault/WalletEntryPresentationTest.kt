package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class WalletEntryPresentationTest {
    private fun frame(gate: WalletEntryPresentationGate, surface: WalletPublicSurface = WalletPublicSurface.HOME) =
        WalletPublicFrame(gate.epoch, { true }, { gate.rendered(it.wire) }, surface)
    private fun reply(frame: WalletPublicFrame, surface: Any? = frame.surface.wire): Map<String, Any?> =
        frame.fields() + mapOf("surface" to surface, "rendered" to true)

    @Test fun eitherCompletionOrderRequiresConcealmentAndNativeOpenedForHome() {
        for (ackFirst in listOf(true, false)) {
            val gate = WalletEntryPresentationGate(7)
            val frame = frame(gate)
            if (ackFirst) assertTrue(frame.rendered(reply(frame))) else gate.completed(true)
            assertFalse(gate.ready())
            gate.concealed()
            assertFalse(gate.ready())
            if (ackFirst) gate.completed(true) else assertTrue(frame.rendered(reply(frame)))
            assertTrue(gate.ready())
            gate.completed(false)
            assertTrue(gate.ready())
        }
    }

    @Test fun homeCannotAdoptFailureButAnActualFailureFrameCanReleaseIt() {
        val gate = WalletEntryPresentationGate(7)
        gate.concealed(); gate.completed(false)
        val frame = frame(gate)
        assertTrue(frame.rendered(reply(frame)))
        assertFalse(gate.ready())
        assertTrue(frame.replace(WalletPublicSurface.ENTRY_FAILURE))
        assertTrue(frame.rendered(reply(frame)))
        assertTrue(gate.ready())
        assertFalse(gate.wantsHome())
    }

    @Test fun exactHomeToFailureDowngradeNeverGrantsHomeAndCannotBeReversed() {
        val gate = WalletEntryPresentationGate(7)
        gate.concealed(); gate.completed(true)
        val home = frame(gate)
        assertTrue(home.rendered(reply(home, "entryFailure")))
        assertTrue(gate.ready())
        assertFalse(gate.wantsHome())
        for (requested in listOf(WalletPublicSurface.WAITING, WalletPublicSurface.ENTRY_FAILURE, WalletPublicSurface.LOCK_FAILURE)) {
            val frame = frame(WalletEntryPresentationGate(8), requested)
            assertFalse(frame.rendered(reply(frame, "home")))
            if (requested != WalletPublicSurface.ENTRY_FAILURE)
                assertFalse(frame.rendered(reply(frame, "entryFailure")))
        }
    }

    @Test fun malformedAndStaleV2RepliesNeverUncoverAndV1HasNoCompatibilityDecoder() {
        val gate = WalletEntryPresentationGate(7)
        gate.concealed(); gate.completed(true)
        val frame = frame(gate)
        val valid = reply(frame)
        val invalid = listOf(null, true, emptyMap<String, Any>(),
            valid + ("version" to true), valid + ("version" to 2L), valid + ("version" to 2.0), valid + ("version" to 1),
            valid + ("epoch" to true), valid + ("epoch" to 7.0), valid + ("epoch" to 0), valid + ("epoch" to -1L),
            valid + ("epoch" to Long.MAX_VALUE), valid + ("epoch" to 6L), valid + ("epoch" to 8L),
            valid + ("revision" to true), valid + ("revision" to 0), valid + ("revision" to 2L),
            valid + ("surface" to null), valid + ("surface" to "loading"), valid + ("surface" to "opened"),
            valid + ("rendered" to 1), valid + ("extra" to true),
            mapOf("version" to 1, "epoch" to 7L, "surface" to "home"))
        for (value in invalid) {
            assertFalse(frame.rendered(value))
            assertFalse(gate.ready())
        }
        assertTrue(frame.rendered(valid + mapOf("epoch" to 7, "revision" to 1)))
        assertTrue(gate.ready())
    }

    @Test fun welcomeHasNoAliasesAndCannotReleaseAnotherPublicSurface() {
        for (other in WalletPublicSurface.entries.filter { it != WalletPublicSurface.WELCOME }) {
            var accepted = 0
            val welcome = WalletPublicFrame(7, { true }, { accepted++ }, WalletPublicSurface.WELCOME)
            assertFalse(welcome.rendered(reply(welcome, other.wire)))
            val reverse = WalletPublicFrame(8, { true }, { accepted++ }, other)
            assertFalse(reverse.rendered(reply(reverse, "welcome")))
            assertEquals(0, accepted)
            assertTrue(welcome.rendered(reply(welcome)))
            assertEquals(1, accepted)
        }
    }

    @Test fun exactReadinessNackIsDistinctFromMalformedAndCannotAcceptStaleRevisions() {
        val frame = frame(WalletEntryPresentationGate(7))
        assertEquals(false, frame.renderedReply(reply(frame) + ("rendered" to false)))
        assertNull(frame.renderedReply(reply(frame) + ("extra" to true)))
        val stale = reply(frame)
        assertTrue(frame.replace(WalletPublicSurface.HOME))
        assertFalse(frame.rendered(stale))
        assertTrue(frame.rendered(reply(frame)))
        assertFalse(frame.rendered(reply(frame)))
    }

    @Test fun lostAckNeverHoldsNativeCompletionAndRetiredLeaseCannotBeRevived() {
        val gate = WalletEntryPresentationGate(7)
        gate.concealed(); gate.completed(true)
        val frame = frame(gate)
        assertFalse(gate.ready())
        gate.retire(); frame.retire()
        assertFalse(frame.rendered(reply(frame)))
        assertFalse(gate.ready())
        val successor = WalletEntryPresentationGate(8)
        successor.concealed(); successor.completed(true)
        val next = frame(successor)
        assertFalse(next.rendered(reply(frame)))
        assertFalse(successor.ready())
        assertTrue(next.rendered(reply(next)))
        assertTrue(successor.ready())
    }

    @Test fun entryEpochsArePositiveAndIndependentOfRetirementReplies() {
        val first = nextWalletEntryPresentationEpoch()
        val retired = nextWalletSelectionRetiredEvent()
        val second = nextWalletEntryPresentationEpoch()
        assertTrue(first > 0 && second > first)
        val gate = WalletEntryPresentationGate(second)
        gate.concealed(); gate.completed(true)
        assertFalse(frame(gate).rendered(retired + ("rendered" to true)))
        assertFalse(gate.ready())
    }
}
