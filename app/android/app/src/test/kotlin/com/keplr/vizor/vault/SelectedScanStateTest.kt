package com.keplr.vizor.vault

import io.flutter.plugin.common.StandardMessageCodec
import org.junit.Assert.*
import org.junit.Test

class SelectedScanStateTest {
    private val key = SelectedScanBinding(1, "1".repeat(64), "2".repeat(64), 3, 4, 5, 6,
        CameraPurpose.SHARED_SPEND, SelectedScanTransportBounds.SPEND)
    private class Closure : ScanCaptureCloseState {
        override var closedAndDrained = false
        override var presentationReleased = false
    }
    private val closure = Closure()
    private fun mailbox(bounds: SelectedScanTransportBounds = SelectedScanTransportBounds.SPEND, expected: Int = 3) =
        SelectedScanMailbox(key, 1, expected, closure, bounds)

    @Test fun lostHintsAndReadsRetainExactLatestStateWithoutChangingRevision() {
        val box = mailbox()
        box.progress(key, 2, 3)
        val first = box.read(key)
        assertEquals(setOf("version", "id", "handle", "status", "revision", "phase", "consumed", "progress"), first.keys)
        assertEquals(mapOf("uniqueFragments" to 2, "expectedFragments" to 3), first["progress"])

        val revision = first["revision"]
        box.progress(key, 2, 3)
        assertEquals(revision, box.read(key)["revision"])

        assertEquals(setOf("version", "id", "handle", "revision"), box.hint(key).keys)
    }

    @Test fun readyRequiresCaptureClosureAndConsumeDoesNotDiscardTheTerminal() {
        val box = mailbox()
        try { box.ready(key, 3, 3); fail("Open capture published ready") }
        catch (_: VaultFailure) { }
        closure.closedAndDrained = true
        val readyBox = mailbox()
        readyBox.ready(key, 3, 3)
        val revision = readyBox.read(key)["revision"] as Int
        assertEquals("consumed", readyBox.consume(key, revision)["status"])
        assertEquals("consumed", readyBox.consume(key, revision)["status"])
        assertEquals(true, readyBox.read(key)["consumed"])
        assertEquals("scanReady", readyBox.read(key)["phase"])
        readyBox.progress(key, 3, 3)
        assertEquals(revision, readyBox.read(key)["revision"])
    }

    @Test fun stageFirstFailureSupersedesUnconsumedReadyAndKeepsItsFirstCause() {
        closure.closedAndDrained = true
        val box = mailbox()
        box.ready(key, 3, 3)
        val old = box.read(key)["revision"] as Int
        box.failure(key, "error", VaultFailureCode.NETWORK_MISMATCH)
        assertEquals("changed", box.consume(key, old)["status"])
        val failure = box.read(key)
        assertEquals(setOf("version", "id", "handle", "status", "revision", "phase", "consumed", "code"), failure.keys)
        assertEquals("network_mismatch", failure["code"])
        box.failure(key, "revoked", VaultFailureCode.CANCELLED)
        assertTrue(box.hasContractFault)
        assertEquals("network_mismatch", box.read(key)["code"])
        box.progress(key, 3, 3)
        assertEquals(failure["revision"], box.read(key)["revision"])
    }

    @Test fun staleConsumeEchoesRequestedRevisionAfterCodecDeliveryWithoutChangingLatestState() {
        val box = mailbox()
        val requested = box.read(key)["revision"] as Int
        box.progress(key, 2, 3)
        val updated = box.read(key)
        assertEquals(requested + 1, updated["revision"])
        assertEquals(false, updated["consumed"])
        fun assertStaleReplyPreserves(snapshot: Map<String, Any?>) {
            val encoded = StandardMessageCodec.INSTANCE.encodeMessage(box.consume(key, requested))!!
            encoded.flip()
            val delivered = StandardMessageCodec.INSTANCE.decodeMessage(encoded)
            // Dart matches the requested revision even when status is changed.
            assertEquals(mapOf("version" to 1, "id" to key.id, "handle" to key.handle,
                "revision" to requested, "status" to "changed"), delivered)
            assertEquals(snapshot, box.read(key))
        }
        assertStaleReplyPreserves(updated)
        closure.closedAndDrained = true
        box.ready(key, 3, 3)
        val readyRevision = box.read(key)["revision"] as Int
        box.consume(key, readyRevision)
        val consumed = box.read(key)
        assertEquals(true, consumed["consumed"])
        assertStaleReplyPreserves(consumed)
    }

    @Test fun oldBindingAndImpossibleSnapshotsCannotAffectTheCurrentStage() {
        val box = mailbox()
        for (wrong in listOf(key.copy(rootGeneration = 2), key.copy(captureGeneration = 9),
            key.copy(consumerEpoch = 9), key.copy(handle = "3".repeat(64)))) {
            try { box.progress(wrong, 2, 3); fail("Wrong binding accepted") }
            catch (_: VaultFailure) { }
        }
        assertEquals(mapOf("uniqueFragments" to 1, "expectedFragments" to 3), box.read(key)["progress"])
        try { box.progress(key, -1, 3); fail("Malformed progress") }
        catch (_: VaultFailure) { }
    }

    @Test fun consumptionCannotRetireTheMailboxBeforeActualHiddenRelease() {
        val box = mailbox()
        closure.closedAndDrained = true
        box.ready(key, 3, 3)
        box.consume(key, box.read(key)["revision"] as Int)
        try { box.retire(key); fail("Hidden debt was discarded") }
        catch (_: VaultFailure) { }
        assertEquals("scanReady", box.read(key)["phase"])
        closure.presentationReleased = true
        box.retire(key)
        assertEquals(mapOf("version" to 1, "id" to key.id, "handle" to key.handle, "status" to "retired"), box.read(key))
    }



    @Test fun consumedReadyKeepsItsExactRevisionUntilExplicitRetirement() {
        closure.closedAndDrained = true
        val box = mailbox()
        box.ready(key, 3, 3)
        val revision = box.read(key)["revision"] as Int
        box.consume(key, revision)
        assertEquals(true, box.read(key)["consumed"])
        assertEquals("scanReady", box.read(key)["phase"])
        assertEquals(revision, box.read(key)["revision"])
        assertFalse(closure.presentationReleased)
    }

    @Test fun earlierFailureRemainsStableAndDoesNotRetireAnotherMailbox() {
        val box = mailbox()
        box.failure(key, "error", VaultFailureCode.NETWORK_MISMATCH)
        val revision = box.read(key)["revision"]
        assertEquals("network_mismatch", box.read(key)["code"])
        assertEquals(revision, box.read(key)["revision"])
        val untimed = mailbox()
        assertEquals("scanning", untimed.read(key)["phase"])
    }

    @Test fun onlyUnifiedRefusalsCanStartANumericFailure() {
        for (status in listOf(12L, 17L, 18L, 32L, 33L, 36L)) {
            val box = mailbox()
            assertThrows(VaultFailure::class.java) { box.failure(key, "error", VaultFailureCode.NATIVE, status) }
            assertTrue(box.hasContractFault)
            assertFalse(box.read(key).containsKey("nativeStatus"))
        }
    }

    @Test fun numericFailureSurvivesCodecAndKeepsTheFirstTerminalCause() {
        val box = mailbox()
        assertTrue(box.failureIfPending(key, "error", VaultFailureCode.NATIVE, 21L))
        val first = box.read(key)
        assertFalse(first.containsKey("code"))
        val encoded = StandardMessageCodec.INSTANCE.encodeMessage(first)!!
        encoded.flip()
        assertEquals(first, StandardMessageCodec.INSTANCE.decodeMessage(encoded))
        assertEquals(21L, first["nativeStatus"])
        assertFalse(box.failureIfPending(key, "error", VaultFailureCode.NATIVE, 21L))
        assertFalse(box.hasContractFault)
        assertFalse(box.failureIfPending(key, "error", VaultFailureCode.NATIVE, 32L))
        assertFalse(box.hasContractFault)
        assertFalse(box.failure(key, "error", VaultFailureCode.NATIVE, 32L))
        assertTrue(box.hasContractFault)
        assertEquals(first, box.read(key))
        box.consume(key, first["revision"] as Int)
        assertEquals(21L, box.read(key)["nativeStatus"])
        assertEquals(first["revision"], box.read(key)["revision"])
    }

    @Test fun selectedCountersMustBePositiveFromAdoptionThroughReady() {
        closure.closedAndDrained = true
        for (bounds in SelectedScanTransportBounds.entries) {
            assertThrows(VaultFailure::class.java) { SelectedScanMailbox(key, 0, 0, closure, bounds) }
            val box = mailbox(bounds)
            val before = box.read(key)
            assertThrows(VaultFailure::class.java) { box.ready(key, 0, 0) }
            assertTrue(box.hasContractFault)
            assertEquals(before, box.read(key))
            val single = mailbox(bounds, expected = 1)
            assertTrue(single.ready(key, 1, 1))
        }
    }

    @Test fun progressAndReadyPreserveSourceCountAndMonotonicUniqueCount() {
        closure.closedAndDrained = true
        for (bounds in SelectedScanTransportBounds.entries) {
            for ((unique, expected) in listOf(3 to 2, 3 to 4, 1 to 3)) {
                for (ready in listOf(false, true)) {
                    val box = mailbox(bounds)
                    assertTrue(box.progress(key, 2, 3))
                    val before = box.read(key)
                    assertThrows(VaultFailure::class.java) {
                        if (ready) box.ready(key, unique, expected) else box.progress(key, unique, expected)
                    }
                    assertTrue(box.hasContractFault)
                    assertEquals(before, box.read(key))
                }
            }
            val repaired = mailbox(bounds)
            assertTrue(repaired.progress(key, 4, 3))
            assertTrue(repaired.ready(key, 5, 3))
            assertFalse(repaired.ready(key, 5, 3))
        }
    }

    @Test fun mailboxUsesTheNativeOwnerTransportBounds() {
        mailbox(expected = 128).progress(key, 256, 128)
        mailbox(bounds = SelectedScanTransportBounds.ROUND, expected = 180)
            .progress(key, 512, 180)
        for ((bounds, unique, expected) in listOf(
            Triple(SelectedScanTransportBounds.SPEND, 257, 128),
            Triple(SelectedScanTransportBounds.SPEND, 256, 129),
            Triple(SelectedScanTransportBounds.ROUND, 513, 180),
            Triple(SelectedScanTransportBounds.ROUND, 512, 257),
        )) {
            try { mailbox(bounds, expected).progress(key, unique, expected); fail("Bound widened") }
            catch (_: VaultFailure) { }
        }
    }

}
