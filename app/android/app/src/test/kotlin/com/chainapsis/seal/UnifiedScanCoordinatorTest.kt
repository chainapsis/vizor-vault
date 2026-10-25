package com.chainapsis.seal

import java.nio.ByteBuffer
import org.junit.Assert.*
import org.junit.Test

private class UnifiedScheduler : VaultScheduler {
    var clock = 10L
    private val timers = mutableListOf<Triple<Long, BooleanArray, () -> Unit>>()
    override fun now() = clock
    override fun requireMain() = Unit
    override fun worker(body: () -> Unit) = body()
    override fun main(body: () -> Unit) = body()
    override fun timeout(milliseconds: Long, body: () -> Unit): AutoCloseable {
        val closed = booleanArrayOf(false)
        timers += Triple(clock + milliseconds, closed, body)
        return AutoCloseable { closed[0] = true }
    }
    fun advance(ms: Long) {
        clock += ms
        timers.filter { !it.second[0] && it.first <= clock }.toList().forEach { it.second[0] = true; it.third() }
    }
}

class UnifiedScanCoordinatorTest {
    private class Fixture(val timed: Boolean = false, var ready: Boolean = false) {
        val id = "1".repeat(64)
        val alias = "2".repeat(64)
        val selectedAlias = "3".repeat(64)
        val scheduler = UnifiedScheduler()
        val gate = AndroidVaultStorageGate()
        val root = gate.reserveOwner()
        val events = mutableListOf<Map<String, Any?>>()
        val admission = CameraAdmission(1, 2, alias, 0, CameraPurpose.UNIFIED)
        var foreground = true
        var stopReply: ((Result<UnifiedCaptureStop>) -> Unit)? = null
        var stops = 0; var retired = 0; var releases = 0; var registered = 0
        var nativeCancelled = 0; var adopted = 0; var targetCancelled = 0; var targetHidden = 0
        var targetOwned = false
        var nativeAfterAdopt: (() -> Unit)? = null
        var input: ByteArray? = null
        var nullAdoption = false
        var validAddress = false
        val classifications = mutableListOf<ByteArray>()
        var imagePresent = false
        var copyAllowed = true
        var imageClearAllowed = true
        var snapshotBeforeStop = false
        var associated = false
        var selectedKind = ""
        val native = object : UnifiedScanNative {
            override fun begin(): ByteArray = lease(1)
            override fun classifyAddress(address: ByteArray) = if (classifications.isNotEmpty())
                classifications.removeAt(0) else if (validAddress)
                addressClassification() else addressClassification(category = 4)
            override fun selectedNetwork() = 2
            override fun adoptAddress(neutral: ByteArray, address: ByteArray): ByteArray? {
                adopted++; input = address; nativeAfterAdopt?.invoke()
                return if (nullAdoption) null else lease(2)
            }
            override fun adoptRound(neutral: ByteArray, fragment: ByteArray): ByteArray? {
                adopted++; input = fragment; nativeAfterAdopt?.invoke()
                return if (nullAdoption) null else ByteBuffer.allocate(56).putInt(if (ready) 0 else 4)
                    .put(ByteArray(32) { 2 }).putInt(1).putInt(if (ready) 1 else 2)
                    .putInt(if (timed) 1 else 2).putInt(if (timed) 100 else 0).putInt(if (ready) 3 else 1).array()
            }
            override fun cancel(neutral: ByteArray): Int { nativeCancelled++; return 0 }
        }
        val target = object : UnifiedScanTarget {
            private fun adopt(id: String, stop: UnifiedStoppedTransfer, life: AndroidQrLifetime, request: Boolean): Result<Map<String, Any?>> {
                stop.claim(selectedAlias); targetOwned = true
                return Result.success(mapOf("version" to 1, "id" to id, "handle" to selectedAlias,
                    "lifetime" to life.channelValue(scheduler.now())) + if (request)
                    mapOf("phase" to "scanning", "stagedFinalCandidate" to false) else emptyMap())
            }
            override fun address(id: String, lease: AndroidQrLifetimeLease, address: ByteArray,
                stop: UnifiedStoppedTransfer, network: Int) = adopt(id, stop, lease.lifetime, false)
            override fun request(id: String, round: UnifiedRoundAdoption, stop: UnifiedStoppedTransfer, activate: Boolean) = adopt(id, stop, round.lifetime, true)
            override fun current(id: String, selection: String, handle: String) = targetOwned && handle == selectedAlias
            override fun cancel(id: String, selection: String, completion: (Result<Unit>) -> Unit) {
                targetCancelled++; targetOwned = false; completion(Result.success(Unit))
            }
            override fun hidden(id: String, selection: String, completion: (Result<Unit>) -> Unit) {
                targetHidden++; completion(Result.success(Unit))
            }
        }
        val coordinator = AndroidUnifiedScanCoordinator(scheduler, native, target, { foreground },
            { registered++; true }, { _, reply -> stops++; stopReply = reply }, { retired++; true },
            { _, kind -> selectedKind = kind }, events::add, {}, { _, verified ->
                releases++; if (verified) root.close() else root.abandon()
            }, { alias },
            preparePresentation = { snapshotBeforeStop = stops == 0; if (copyAllowed) imagePresent = true; copyAllowed },
            associatePresentation = { _, actual, selected, needsCamera ->
                associated = actual == admission && selected == selectedAlias && imagePresent
                associated
            },
            clearPresentation = { if (imageClearAllowed) imagePresent = false; imageClearAllowed },
            presentationAbsent = { !imagePresent })
        fun lease(token: Byte): ByteArray = ByteBuffer.allocate(44).putInt(0).put(ByteArray(32) { token })
            .putInt(if (timed) 1 else 2).putInt(if (timed) 100 else 0).array()
        fun start() = coordinator.start(id).getOrThrow()
        fun command(method: String = "acknowledgeUnifiedScanHidden") = UnifiedScanCommand(method, id, alias, 1)
        fun freeze(text: String = "ur:bytes/public") = coordinator.frame(admission, text.encodeToByteArray())
        fun stopped(evidence: CameraStopEvidence = CameraStopEvidence.CLOSED) {
            checkNotNull(stopReply).invoke(Result.success(UnifiedCaptureStop(alias, admission, evidence)))
        }
        fun hidden() = coordinator.hidden(command()).getOrThrow()
        fun cancel(): Result<Map<String, Any?>>? {
            var reply: Result<Map<String, Any?>>? = null
            coordinator.cancel(command("cancelUnifiedScan")) { reply = it }
            return reply
        }
        fun cancelledHidden(): Result<Map<String, Any?>>? {
            var reply: Result<Map<String, Any?>>? = null
            coordinator.cancelledHidden(command("acknowledgeUnifiedScanCancelledHidden")) { reply = it }
            return reply
        }
    }

    @Test fun unknownInputDoesNotStopOrSelectAndAnnouncesOnlyOnce() {
        val f = Fixture(); f.start()
        repeat(3) { assertFalse(f.freeze("zcash:unsupported")) }
        assertEquals(1, f.events.size)
        assertEquals("unsupported", f.events.single()["phase"])
        assertEquals(mapOf("code" to "unsupported_qr", "detectedNetwork" to null), f.events.single()["result"])
        assertEquals(0, f.stops); assertEquals(0, f.adopted)
        assertTrue(f.coordinator.allowsCamera(f.alias))
    }

    @Test fun guidanceReplacesOnlyDifferentConsecutiveKeysAndKeepsNetworkCause() {
        val f = Fixture(); f.start()
        assertFalse(f.freeze("unrelated"))
        f.classifications += addressClassification(category = 3)
        assertFalse(f.freeze(" malformed "))
        f.classifications += addressClassification(category = 2, network = 1)
        assertFalse(f.freeze("a".repeat(513)))
        f.classifications += addressClassification(category = 2, network = 2)
        assertFalse(f.freeze("b".repeat(513)))
        f.classifications += addressClassification(category = 2, network = 2)
        assertFalse(f.freeze("c".repeat(513)))
        assertEquals(
            listOf("unsupported_qr", "address_malformed", "address_too_long_wrong_network", "address_too_long"),
            f.events.map { (it["result"] as Map<*, *>)["code"] },
        )
        assertEquals(listOf(null, null, "mainnet", "testnet"),
            f.events.map { (it["result"] as Map<*, *>)["detectedNetwork"] })
    }

    @Test fun classifierCategoryMustMatchTheCandidateLength() {
        val short = Fixture(); short.start()
        short.classifications += addressClassification(category = 2)
        assertTrue(short.freeze("too short"))
        assertTrue(short.coordinator.hasCleanupFault)

        val long = Fixture(); long.start()
        long.classifications += addressClassification(category = 1)
        assertTrue(long.freeze("a".repeat(513)))
        assertTrue(long.coordinator.hasCleanupFault)
    }

    @Test fun physicalStopAndRenderedHiddenAreIndependentAndReplayOccursOnce() {
        val f = Fixture(); val begun = f.start()
        assertEquals(setOf("version", "id", "handle", "generation", "phase", "lifetime"), begun.keys)
        assertTrue(f.freeze()); assertTrue(f.events.isEmpty()); assertEquals(0, f.adopted)
        assertTrue(f.coordinator.hidden(f.command()).isFailure)
        f.stopped(); assertEquals("candidate", f.events.single()["phase"])
        assertEquals(0, f.adopted)
        val reply = f.hidden()
        assertEquals("request", reply["selection"]); assertEquals("scanning", reply["requestState"])
        assertEquals(setOf("version", "id", "handle", "generation", "selection", "session", "requestState", "progress"), reply.keys)
        assertEquals(1, f.adopted); assertEquals(1, f.retired)
        assertTrue(f.input!!.all { it == 0.toByte() })
        assertTrue(f.coordinator.hidden(f.command()).isFailure); assertEquals(1, f.adopted)
        assertTrue(f.root.isCurrent); assertNull(f.gate.observationTicket())
    }

    @Test fun readyRequestAndAddressReuseStoppedCaptureWithoutOpeningAnotherCamera() {
        for (address in listOf(false, true)) {
            val f = Fixture(ready = true); f.validAddress = address; f.start()
            f.freeze(if (address) "u1public" else "ur:bytes/public"); f.stopped()
            val reply = f.hidden()
            assertEquals(if (address) "address" else "request", reply["selection"])
            assertEquals(if (address) null else "scanReady", reply["requestState"])
            assertEquals(1, f.registered)
            assertEquals(1, f.adopted)
            assertTrue(f.root.isCurrent)
        }
    }

    @Test fun cancelJoinsOneDrainAndRetainsRootUntilCancelledHidden() {
        val f = Fixture(); f.start(); f.freeze()
        var replies = 0
        repeat(2) { f.coordinator.cancel(f.command("cancelUnifiedScan")) { assertTrue(it.isSuccess); replies++ } }
        assertEquals(1, f.stops); assertEquals(0, replies); assertEquals(0, f.nativeCancelled)
        f.stopped()
        assertEquals(2, replies); assertEquals(1, f.nativeCancelled)
        assertTrue(f.root.isCurrent); assertEquals(0, f.releases)
        assertEquals("closed", f.cancelledHidden()!!.getOrThrow()["status"])
        assertEquals(1, f.releases); assertFalse(f.coordinator.hasOwner)
        assertEquals("closed", f.cancelledHidden()!!.getOrThrow()["status"])
        assertEquals(1, f.releases)
    }

    @Test fun lostSelectionReplyRetiresFreshSelectedOwnerThroughOneTargetDrain() {
        val f = Fixture(); f.start(); f.freeze(); f.stopped(); f.hidden()
        assertEquals("revoked", f.cancel()!!.getOrThrow()["status"])
        assertEquals(1, f.targetCancelled); assertEquals(0, f.nativeCancelled)
        assertEquals(0, f.releases); assertTrue(f.root.isCurrent)
        f.cancelledHidden()!!.getOrThrow()
        assertEquals(1, f.targetHidden); assertEquals(1, f.releases)
    }

    @Test fun selectionReceiptKeepsSelectedStorageRootAndStaleNeutralCancelCannotCloseIt() {
        val f = Fixture(); f.start(); f.freeze(); f.stopped(); f.hidden()
        val receipt = f.command("acknowledgeUnifiedScanSelection").copy(selection = "request", selectedHandle = f.selectedAlias)
        assertEquals("adopted", f.coordinator.selection(receipt).getOrThrow()["status"])
        assertFalse(f.coordinator.hasOwner); assertTrue(f.targetOwned); assertTrue(f.root.isCurrent)
        assertEquals("absent", f.cancel()!!.getOrThrow()["status"])
        assertEquals(0, f.targetCancelled); assertEquals(0, f.releases)
    }

    @Test fun offNeverAddsWallClockExpiryAndOnUsesTheOriginalDeadlineThroughStop() {
        val off = Fixture(); off.start(); off.scheduler.advance(120_001)
        assertTrue(off.coordinator.allowsCamera(off.alias)); off.freeze(); off.stopped()
        off.scheduler.advance(120_001)
        assertEquals("scanning", off.hidden()["requestState"])
        val on = Fixture(timed = true); on.start(); on.freeze(); on.scheduler.advance(100)
        on.stopped()
        assertEquals(0, on.adopted); assertEquals(1, on.nativeCancelled)
        assertTrue(on.coordinator.hidden(on.command()).isFailure)
    }

    @Test fun cancelDuringNativeTransferWaitsForTheFreshSelectedOwnerAndErasesAfterCall() {
        val f = Fixture(); f.start(); f.freeze(); f.stopped()
        f.nativeAfterAdopt = {
            assertNull(f.cancel())
            assertTrue(f.input!!.any { it != 0.toByte() })
        }
        assertTrue(f.coordinator.hidden(f.command()).isFailure)
        assertEquals(1, f.targetCancelled); assertEquals(0, f.nativeCancelled)
        assertTrue(f.input!!.all { it == 0.toByte() })
        f.cancelledHidden()!!.getOrThrow()
        assertEquals(1, f.releases)
    }

    @Test fun wrongGenerationAndNullDeliveryCannotReleaseOrResetTheCurrentRoot() {
        val f = Fixture(); f.start()
        var reply: Result<Map<String, Any?>>? = null
        f.coordinator.cancel(f.command().copy(generation = 2)) { reply = it }
        assertEquals("absent", reply!!.getOrThrow()["status"])
        assertTrue(f.coordinator.allowsCamera(f.alias))
        f.freeze(); f.stopped(); f.nullAdoption = true
        assertTrue(f.coordinator.hidden(f.command()).isFailure)
        assertTrue(f.coordinator.hasCleanupFault)
        f.cancelledHidden()
        assertTrue(f.gate.hasCleanupFault)
        assertEquals(0, f.targetCancelled)
    }

    @Test fun noCameraStartedCannotStandInForTheFrozenFramesPhysicalClosedReceipt() {
        val f = Fixture(); f.start(); f.freeze(); f.stopped(CameraStopEvidence.NEVER_STARTED)
        assertFalse(f.events.any { it["phase"] == "candidate" })
        assertEquals(0, f.adopted)
        assertTrue(f.coordinator.hasCleanupFault)
        assertTrue(f.coordinator.hidden(f.command()).isFailure)
    }
    @Test fun snapshotBeforePhysicalStopAndActualNativeCountersSurviveHiddenAdoption() {
        val f = Fixture(); f.start(); f.freeze()
        assertTrue(f.snapshotBeforeStop); assertTrue(f.imagePresent)
        assertEquals(0, f.adopted)
        f.stopped(); val reply = f.hidden()
        assertTrue(f.associated)
        assertEquals(mapOf("uniqueFragments" to 1, "expectedFragments" to 2), reply["progress"])
        val address = Fixture(); address.validAddress = true
        address.start(); address.freeze("uvalid"); address.stopped()
        assertFalse(address.hidden().containsKey("progress"))
    }

    @Test fun nullSnapshotStopsAndCancelsWithoutAdoptionOrCandidate() {
        val f = Fixture(); f.copyAllowed = false; f.start(); f.freeze(); f.stopped()
        assertFalse(f.events.any { it["phase"] == "candidate" })
        assertEquals(0, f.adopted); assertEquals(1, f.nativeCancelled)
        assertEquals("closed", f.cancelledHidden()!!.getOrThrow()["status"])
    }

    @Test fun selectedClosedCannotInferNativeImageAbsenceFromOriginalClosedAndHidden() {
        val f = Fixture(); f.start(); f.freeze(); f.stopped(); f.hidden()
        f.targetOwned = false
        assertFalse(f.coordinator.selectedClosed(f.id, "request", true))
        assertTrue(f.coordinator.hasOwner); assertEquals(0, f.releases)
        f.imagePresent = false
        assertTrue(f.coordinator.selectedClosed(f.id, "request", true))
        assertFalse(f.coordinator.hasOwner); assertEquals(1, f.releases)
    }

    @Test fun terminalHiddenCannotReleaseRootWhileNativeImageDetachIsUnconfirmed() {
        val f = Fixture(); f.start(); f.freeze(); f.imageClearAllowed = false
        f.cancel(); f.stopped()
        assertTrue(f.cancelledHidden()!!.isFailure)
        assertTrue(f.coordinator.hasOwner); assertEquals(0, f.releases)
        assertTrue(f.root.isCurrent); assertTrue(f.coordinator.hasCleanupFault)
    }

}
