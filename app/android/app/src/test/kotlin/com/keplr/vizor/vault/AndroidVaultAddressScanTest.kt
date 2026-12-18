package com.keplr.vizor.vault

import java.nio.ByteBuffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class AndroidVaultAddressScanTest {
    private val id = "cd".repeat(32)
    private class Fixture {
        val scheduler = RoundScheduler()
        val work = TestPrivateWork()
        val flow = TestAddressFlow(work)
        val gate = AndroidVaultStorageGate()
        lateinit var root: AndroidVaultStorageGate.Owner
        var registers = true
        var clearThrows = false
        val effects = mutableListOf<String>()
        val results = mutableListOf<Result<Map<String, Any>>>()
        val scans = AndroidVaultAddressScan(scheduler, flow, { true }, { effects += "register"; registers },
            { effects += "clear"; if (clearThrows) error("Synthetic clear failure") }, { effects += "revoke" },
            { effects += "cover" }, work, { root }).also { flow.scans = it }
        fun reserve(kind: Int = PrivateWorkCode.ADDRESS_SCAN) {
            root = gate.reserveOwner()
            checkNotNull(PrivateWorkEffects { work }.bind(kind, root, { it() }, {}, {}))
        }
    }
    private fun code(result: Result<*>?) = (result!!.exceptionOrNull() as VaultFailure).code
    private fun started(f: Fixture): String {
        f.reserve()
        var handle = ""
        f.scans.start(id) { handle = it.getOrThrow().handle }
        return handle
    }
    private fun candidate(f: Fixture): String {
        val handle = started(f)
        assertFalse(f.scans.acceptCandidate(handle, "zcash:invalid") { error("Invalid input cannot complete camera") })
        assertTrue(f.scans.allowsCamera(handle))
        assertTrue(f.scans.acceptCandidate(handle, syntheticReceiveAddress().decodeToString()) { f.effects += "stop"; true })
        assertFalse(f.scans.allowsCamera(handle))
        var early: Result<Map<String, Any>>? = null
        f.scans.verify(id) { early = it }
        assertEquals(VaultFailureCode.BUSY, code(early))
        assertTrue(f.scans.cameraStopped(handle))
        return handle
    }

    @Test fun aliasStaysBoundUntilHiddenCleanupAndCannotReachItsReplacement() {
        val f = Fixture()
        val handle = started(f)
        assertTrue(handle.matches(Regex("[0-9a-f]{64}")))
        f.scans.cancelHandle("ee".repeat(32))
        assertTrue(f.scans.allowsCamera(handle))
        f.scans.cancelHandle(handle)
        assertTrue(f.scans.ownsHandle(handle)); assertFalse(f.scans.owns(id, handle))
        assertEquals(listOf("register", "cover", "revoke", "clear"), f.effects)
        var hidden: Result<Boolean>? = null
        f.scans.acknowledgeHidden(id) { hidden = it }
        assertEquals(true, hidden!!.getOrThrow())
        assertFalse(f.scans.hasOwner)
        f.root.close()
        val next = started(f)
        assertNotEquals(handle, next)
        f.scans.cancelHandle(handle)
        assertTrue(f.scans.allowsCamera(next))
    }

    @Test fun eachOwnershipResultReachesItsOneCallerAndIsErasedOnCancel() {
        for ((verdict, expected) in listOf(1 to "ownedReceive", 2 to "ownedChange", 4 to "foreign")) {
            val f = Fixture()
            f.flow.packet = addressVerificationPacket(verdict = verdict, orchardState = if (verdict == 4) 3 else verdict)
            val handle = candidate(f)
            var wrong: Result<Map<String, Any>>? = null
            f.scans.verify("ee".repeat(32)) { wrong = it }
            assertEquals(VaultFailureCode.CANCELLED, code(wrong))
            f.scans.verify(id) { f.results.add(it) }
            var duplicate: Result<Map<String, Any>>? = null
            f.scans.verify(id) { duplicate = it }
            assertEquals(VaultFailureCode.BUSY, code(duplicate))
            f.scheduler.drain()
            val result = f.results.single().getOrThrow()
            assertEquals(setOf("handle", "accountIndex", "verdict", "addressKind", "activeNetwork",
                "detectedNetwork", "receiverMask", "orchardState", "saplingState", "transparentState", "unsupportedMask",
                "searchLimit", "address"), result.keys)
            assertEquals(handle, result["handle"]); assertEquals(expected, result["verdict"])
            assertEquals(syntheticReceiveAddress().decodeToString(), result["address"])
            assertEquals(1, f.flow.verifications)
            var early: Result<Boolean>? = null
            f.scans.acknowledgeHidden(id) { early = it }
            assertEquals(VaultFailureCode.BUSY, code(early))
            f.effects.clear()
            assertTrue(f.scans.cancel(id, userCancelled = true))
            assertEquals("A deliberate cancel omits the cover", listOf("revoke", "clear"), f.effects)
            f.scans.acknowledgeHidden(id) { assertEquals(true, it.getOrThrow()) }
            assertFalse(f.scans.hasOwner)
        }
    }

    @Test fun cancellationWaitsForTheWorkerAndKeepsItsRoot() {
        val f = Fixture(); candidate(f)
        var drained: Result<Unit>? = null; var hidden: Result<Boolean>? = null
        f.scans.verify(id) { f.results.add(it) }
        f.flow.duringVerify = { f.root.close(); assertFalse("The worker still uses the root", f.work.pending.isEmpty()) }
        f.scans.cancelAndDrain(id, userCancelled = true) { drained = it }
        f.scans.acknowledgeHidden(id) { hidden = it }
        assertNull(drained); assertNull(hidden); assertTrue(f.results.isEmpty())
        f.scheduler.drain()
        assertEquals(VaultFailureCode.CANCELLED, code(f.results.single()))
        assertTrue(drained!!.isSuccess); assertEquals(true, hidden!!.getOrThrow())
        assertFalse(f.scans.hasOwner); assertTrue(f.work.pending.isEmpty()); assertFalse(f.work.faulted)
    }

    @Test fun adoptedCheckBindsAFreshAliasAndRefusalEndsOnlyTheRustFlow() {
        val f = Fixture(); f.reserve(PrivateWorkCode.UNIFIED_SCAN); f.flow.adopt()
        val capture = CameraAdmission(1, 2, "cc".repeat(32), 0, CameraPurpose.UNIFIED)
        val adopted = f.scans.adoptCandidate(id, UnifiedCaptureStop(capture.handle, capture).transfer(capture)).getOrThrow()
        assertNotEquals(capture.handle, adopted.handle)
        assertFalse(f.scans.allowsCamera(adopted.handle)); assertTrue(f.scans.owns(id, adopted.handle))
        f.scans.verify(id) { f.results.add(it) }; f.scheduler.drain()
        assertTrue(f.results.single().isSuccess)
        assertTrue(f.scans.adoptCandidate(id, UnifiedCaptureStop(capture.handle, capture).transfer(capture)).isFailure)
        assertEquals(LifecycleEvent.FLOW_END, f.flow.events.last { it.first != LifecycleEvent.EFFECTS_DONE }.first)
    }

    @Test fun failedCameraEffectsAreReportedAndNeverFault() {
        val refused = Fixture().also { it.registers = false; it.reserve() }
        var outcome: Result<AndroidVaultAddressScan.Adoption>? = null
        refused.scans.start(id) { outcome = it }
        assertEquals(VaultFailureCode.NATIVE, code(outcome))
        assertTrue("Its cleanup still needs the hidden receipt", refused.scans.hasOwner)
        val f = Fixture(); val handle = started(f)
        assertFalse(f.scans.acceptCandidate(handle, syntheticReceiveAddress().decodeToString()) { false })
        assertFalse(f.scans.allowsCamera(handle)); assertFalse(f.scans.cameraStopped(handle))
        assertFalse(f.work.faulted)
    }

    @Test fun refusedStartLeavesNoOwner() {
        for ((status, expected) in listOf(4 to VaultFailureCode.BUSY, 9 to VaultFailureCode.STORAGE)) {
            val f = Fixture(); f.reserve(); f.flow.startStatus = status
            var outcome: Result<AndroidVaultAddressScan.Adoption>? = null
            f.scans.start(id) { outcome = it }
            assertEquals(expected, code(outcome)); assertFalse(f.scans.hasOwner); assertTrue(f.effects.isEmpty())
        }
    }

    @Test fun unconfirmedCameraCleanupReportsAFault() {
        val f = Fixture(); started(f); f.clearThrows = true
        f.scans.cancel(id, userCancelled = true)
        assertTrue(f.scans.hasCleanupFault)
        var hidden: Result<Boolean>? = null
        f.scans.acknowledgeHidden(id) { hidden = it }
        assertEquals(VaultFailureCode.STORAGE, code(hidden))
    }

    @Test fun registrationEndFailureReachesTheExactHiddenCleanupReceipt() {
        val f = Fixture(); started(f)
        f.work.failEnd = true
        assertTrue(f.scans.cancel(id, userCancelled = true))
        f.root.close()
        var hidden: Result<Boolean>? = null
        f.scans.acknowledgeHidden(id) { hidden = it }
        assertEquals(VaultFailureCode.STORAGE, (hidden!!.exceptionOrNull() as? VaultFailure)?.code)
        assertTrue(f.scans.hasCleanupFault)
        assertTrue(f.work.pending.isEmpty())
    }

    @Test fun unreadableResultsFaultAndTypedRefusalsDoNot() {
        val valid = addressVerificationPacket()
        val malformed = listOf(null, valid.copyOf().also { it[48] = 0x20 }, valid.copyOf().also { it[559] = 1 },
            valid.copyOf().also { ByteBuffer.wrap(it).putInt(4, 11) }, valid.copyOf(559),
            ByteBuffer.allocate(560).putInt(5).putInt(1).array())
        val typed = listOf(14, 15).map { ByteBuffer.allocate(560).putInt(it).array() }
        for (packet in malformed + typed) {
            val f = Fixture(); f.flow.packet = packet; candidate(f)
            f.scans.verify(id) { f.results.add(it) }; f.scheduler.drain()
            val faulted = packet !in typed
            assertEquals(if (faulted) VaultFailureCode.STORAGE else VaultFailureCode.UNAVAILABLE, code(f.results.single()))
            assertEquals(faulted, f.scans.hasCleanupFault)
        }
    }

    @Test fun lostLifecycleResultReadsAsAStorageRefusal() {
        assertEquals(VaultStatusCode.INTERNAL, LifecycleResult.decode(null).status)
        val packet = ByteBuffer.allocate(32).putInt(4).putInt(LifecycleEffect.FLOW_RETIRE).array()
        val decoded = LifecycleResult.decode(packet)
        assertEquals(4, decoded.status); assertEquals(LifecycleEffect.FLOW_RETIRE, decoded.effects)
    }

    @Test fun transparentOnlyPacketsPreserveScopeAndSupport() {
        val address = "tutest1synthetic".encodeToByteArray()
        for (mask in listOf(2, 8)) for (network in listOf(1, 2)) {
            assertEquals(mask, VaultAddressClassification.parse(
                addressClassification(network = network, mask = mask), address.size).receiverMask)
            val wrong = network != 2
            VaultAddressVerification.parse(addressVerificationPacket(
                address = address, detectedNetwork = network, receiverMask = mask,
                verdict = if (wrong) 9 else if (mask == 2) 1 else 8,
                orchardState = 0, unsupportedMask = mask and 8,
                transparentState = if (mask == 8) 0 else if (wrong) 5 else 1,
                searchLimit = if (mask == 2 && !wrong) 256 else 0)).close()
        }
        for (mask in listOf(0, 10, 11, 32)) assertThrows(VaultFailure::class.java) {
            VaultAddressClassification.parse(addressClassification(mask = mask), address.size)
        }
    }

    @Test fun saplingOwnershipIsCarriedWithoutUnsupportedFallback() {
        val address = "ztestsapling1synthetic".encodeToByteArray()
        for ((state, verdict) in listOf(1 to 1, 2 to 2, 3 to 4)) {
            val result = VaultAddressVerification.parse(addressVerificationPacket(address = address, verdict = verdict,
                kind = 5, receiverMask = 4, orchardState = 0, saplingState = state))
            val presentation = result.presentation("11".repeat(32))
            val expected = listOf("ownedReceive", "ownedChange", "foreign")[state - 1]
            assertEquals(expected, presentation["verdict"]); assertEquals(expected, presentation["saplingState"])
            assertEquals(0, presentation["unsupportedMask"])
            result.close()
        }
    }
}
