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
    private fun mailbox(lifetime: AndroidQrLifetime = AndroidQrLifetime.Untimed,
        bounds: SelectedScanTransportBounds = SelectedScanTransportBounds.SPEND) =
        SelectedScanMailbox(key, 1, 3, lifetime, closure, bounds)

    @Test fun lostHintsAndReadsRetainExactLatestStateWithoutRenewingLifetime() {
        val box = mailbox(AndroidQrLifetime.Timed(1000))
        box.progress(key, 2, 3, AndroidQrLifetime.Timed(900))
        val first = box.read(key, 100)
        assertEquals(setOf("version", "id", "handle", "status", "revision", "phase", "consumed", "progress", "lifetime"), first.keys)
        assertEquals(mapOf("uniqueFragments" to 2, "expectedFragments" to 3), first["progress"])
        assertEquals(mapOf("kind" to "timed", "remainingMs" to 800), first["lifetime"])
        val revision = first["revision"]
        box.progress(key, 2, 3, AndroidQrLifetime.Timed(950))
        assertEquals(revision, box.read(key, 200)["revision"])
        assertEquals(mapOf("kind" to "timed", "remainingMs" to 700), box.read(key, 200)["lifetime"])
        assertEquals(setOf("version", "id", "handle", "revision"), box.hint(key).keys)
    }

    @Test fun readyRequiresCaptureClosureAndConsumeDoesNotDiscardTheTerminal() {
        val box = mailbox()
        try { box.ready(key, 3, 3, AndroidQrLifetime.Untimed); fail("Open capture published ready") }
        catch (_: VaultFailure) { }
        closure.closedAndDrained = true
        val readyBox = mailbox()
        readyBox.ready(key, 3, 3, AndroidQrLifetime.Untimed)
        val revision = readyBox.read(key, 1)["revision"] as Int
        assertEquals("consumed", readyBox.consume(key, revision, 0)["status"])
        assertEquals("consumed", readyBox.consume(key, revision, 0)["status"])
        assertEquals(true, readyBox.read(key, 2)["consumed"])
        assertEquals("scanReady", readyBox.read(key, 2)["phase"])
        readyBox.progress(key, 3, 3, AndroidQrLifetime.Untimed)
        assertEquals(revision, readyBox.read(key, 2)["revision"])
    }

    @Test fun stageFirstFailureSupersedesUnconsumedReadyAndKeepsItsFirstCause() {
        closure.closedAndDrained = true
        val box = mailbox()
        box.ready(key, 3, 3, AndroidQrLifetime.Untimed)
        val old = box.read(key, 0)["revision"] as Int
        box.failure(key, "error", VaultFailureCode.NETWORK_MISMATCH)
        assertEquals("changed", box.consume(key, old, 0)["status"])
        val failure = box.read(key, 1)
        assertEquals(setOf("version", "id", "handle", "status", "revision", "phase", "consumed", "code"), failure.keys)
        assertEquals("network_mismatch", failure["code"])
        box.failure(key, "revoked", VaultFailureCode.CANCELLED)
        assertTrue(box.hasContractFault)
        assertEquals("network_mismatch", box.read(key, 2)["code"])
        box.progress(key, 3, 3, AndroidQrLifetime.Untimed)
        assertEquals(failure["revision"], box.read(key, 2)["revision"])
    }

    @Test fun staleConsumeEchoesRequestedRevisionAfterCodecDeliveryWithoutChangingLatestState() {
        val box = mailbox()
        val requested = box.read(key, 0)["revision"] as Int
        box.progress(key, 2, 3, AndroidQrLifetime.Untimed)
        val updated = box.read(key, 0)
        assertEquals(requested + 1, updated["revision"])
        assertEquals(false, updated["consumed"])
        fun assertStaleReplyPreserves(snapshot: Map<String, Any?>) {
            val encoded = StandardMessageCodec.INSTANCE.encodeMessage(box.consume(key, requested, 0))!!
            encoded.flip()
            val delivered = StandardMessageCodec.INSTANCE.decodeMessage(encoded)
            // Dart matches the requested revision even when status is changed.
            assertEquals(mapOf("version" to 1, "id" to key.id, "handle" to key.handle,
                "revision" to requested, "status" to "changed"), delivered)
            assertEquals(snapshot, box.read(key, 0))
        }
        assertStaleReplyPreserves(updated)
        closure.closedAndDrained = true
        box.ready(key, 3, 3, AndroidQrLifetime.Untimed)
        val readyRevision = box.read(key, 0)["revision"] as Int
        box.consume(key, readyRevision, 0)
        val consumed = box.read(key, 0)
        assertEquals(true, consumed["consumed"])
        assertStaleReplyPreserves(consumed)
    }

    @Test fun oldBindingAndImpossibleSnapshotsCannotAffectTheCurrentStage() {
        val box = mailbox()
        for (wrong in listOf(key.copy(rootGeneration = 2), key.copy(captureGeneration = 9),
            key.copy(consumerEpoch = 9), key.copy(handle = "3".repeat(64)))) {
            try { box.progress(wrong, 2, 3, AndroidQrLifetime.Untimed); fail("Wrong binding accepted") }
            catch (_: VaultFailure) { }
        }
        assertEquals(mapOf("uniqueFragments" to 1, "expectedFragments" to 3), box.read(key, 0)["progress"])
        try { box.progress(key, -1, 3, AndroidQrLifetime.Untimed); fail("Malformed progress") }
        catch (_: VaultFailure) { }
        try { mailbox().progress(key, 2, 3, AndroidQrLifetime.Timed(100)); fail("Untimed changed policy") }
        catch (_: VaultFailure) { }
    }

    @Test fun consumptionCannotRetireTheMailboxBeforeActualHiddenRelease() {
        val box = mailbox()
        closure.closedAndDrained = true
        box.ready(key, 3, 3, AndroidQrLifetime.Untimed)
        box.consume(key, box.read(key, 0)["revision"] as Int, 0)
        try { box.retire(key); fail("Hidden debt was discarded") }
        catch (_: VaultFailure) { }
        assertEquals("scanReady", box.read(key, 0)["phase"])
        closure.presentationReleased = true
        box.retire(key)
        assertEquals(mapOf("version" to 1, "id" to key.id, "handle" to key.handle, "status" to "retired"), box.read(key, 0))
    }

    @Test fun actualDeadlineTighteningChangesRevisionButReadTimePassageDoesNot() {
        val box = mailbox(AndroidQrLifetime.Timed(1000))
        val first = box.read(key, 10)["revision"] as Int
        box.progress(key, 1, 3, AndroidQrLifetime.Timed(900))
        assertTrue((box.read(key, 20)["revision"] as Int) > first)
        assertEquals("changed", box.consume(key, first, 0)["status"])
        closure.closedAndDrained = true
        box.ready(key, 3, 3, AndroidQrLifetime.Timed(900))
        val ready = box.read(key, 30)["revision"] as Int
        box.ready(key, 3, 3, AndroidQrLifetime.Timed(800))
        assertEquals("changed", box.consume(key, ready, 0)["status"])
        val current = box.read(key, 40)["revision"]
        assertEquals(current, box.read(key, 50)["revision"])
    }

    @Test fun actualExpiryReconcilesConsumedReadyWithoutInventingRemainingLifetime() {
        closure.closedAndDrained = true
        val box = mailbox(AndroidQrLifetime.Timed(100))
        box.ready(key, 3, 3, AndroidQrLifetime.Timed(100))
        val revision = box.read(key, 10)["revision"] as Int
        box.consume(key, revision, 20)
        assertEquals(true, box.read(key, 99)["consumed"])
        assertEquals("changed", box.consume(key, revision, 100)["status"])
        val expired = box.read(key, 101)
        assertEquals("error", expired["phase"])
        assertEquals("expired", expired["code"])
        assertEquals(false, expired["consumed"])
        assertFalse(expired.containsKey("lifetime"))
        assertFalse(expired.containsKey("progress"))
        assertFalse(closure.presentationReleased)
        assertEquals(expired["revision"], box.read(key, 10000)["revision"])
    }

    @Test fun earlierFailureOutlivesDeadlineAndUntimedNeverExpires() {
        val box = mailbox(AndroidQrLifetime.Timed(100))
        box.failure(key, "error", VaultFailureCode.NETWORK_MISMATCH)
        val revision = box.read(key, 10)["revision"]
        assertEquals("network_mismatch", box.read(key, 10000)["code"])
        assertEquals(revision, box.read(key, 10000)["revision"])
        val untimed = mailbox()
        assertEquals("scanning", untimed.read(key, Long.MAX_VALUE)["phase"])
    }

    @Test fun mailboxUsesTheNativeOwnerTransportBounds() {
        mailbox().progress(key, 256, 128, AndroidQrLifetime.Untimed)
        mailbox(bounds = SelectedScanTransportBounds.ROUND)
            .progress(key, 512, 180, AndroidQrLifetime.Untimed)
        for ((bounds, unique, expected) in listOf(
            Triple(SelectedScanTransportBounds.SPEND, 257, 128),
            Triple(SelectedScanTransportBounds.SPEND, 256, 129),
            Triple(SelectedScanTransportBounds.ROUND, 513, 180),
            Triple(SelectedScanTransportBounds.ROUND, 512, 181),
        )) {
            try { mailbox(bounds = bounds).progress(key, unique, expected, AndroidQrLifetime.Untimed); fail("Bound widened") }
            catch (_: VaultFailure) { }
        }
    }

}
