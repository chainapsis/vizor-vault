package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class SetupFlowOwnerTest {
    private val id = "ab".repeat(32)
    private fun request(owner: SetupFlowOwner, revision: Long = 1, biometrics: Boolean = false) =
        SetupFlowRequest(id, owner.generation, revision, method = WalletCredentialMethod.PIN, useBiometrics = biometrics)
    private fun refused(code: VaultFailureCode, block: () -> Unit) {
        try { block(); fail("Expected refusal") } catch (failure: VaultFailure) { assertEquals(code, failure.code) }
    }
    private fun owner(
        available: AndroidVaultBiometrics.Availability = AndroidVaultBiometrics.Availability.AVAILABLE,
        ack: () -> Boolean = { true },
        start: (WalletCredentialMethod, Boolean) -> Unit = { _, _ -> },
        cancel: (VaultFailureCode) -> Unit = {},
    ) = SetupFlowOwner(id, "Fingerprint", available, ack, start, cancel)

    @Test fun requestsRejectUnknownKeysWrongIntegersAndMalformedCorrelation() {
        val begin = mapOf("version" to 1, "id" to id, "mode" to "create", "profile" to "android-tee")
        assertNotNull(SetupFlowRequest.parse("beginSetupFlow", begin))
        for (bad in listOf(begin + ("secret" to byteArrayOf()), begin + ("version" to true),
            begin + ("version" to 1.0), begin + ("id" to id.uppercase()), begin + ("id" to id.drop(1)),
            begin + ("mode" to "unknown"), begin + ("profile" to "unknown")))
            assertNull(SetupFlowRequest.parse("beginSetupFlow", bad))
        val read = mapOf("version" to 1, "id" to id, "generation" to 1L)
        assertEquals(1L, SetupFlowRequest.parse("readSetupFlow", read)?.generation)
        assertEquals(1L, SetupFlowRequest.parse("readSetupFlow", read + ("generation" to 1))?.generation)
        for (bad in listOf(0L, -1L, 1.0, true, "1"))
            assertNull(SetupFlowRequest.parse("readSetupFlow", read + ("generation" to bad)))
        assertEquals(setOf("version", "id", "generation", "phase"),
            SetupFlowRequest.absent(SetupFlowRequest(id, 1)).keys)
    }

    @Test fun nativeEntryRequiresExactAcknowledgedFrameAndRunsOnlyOnce() {
        var starts = 0
        var frameHidden = false
        val owner = owner(ack = { frameHidden }, start = { _, _ -> starts++ })
        val request = request(owner)
        refused(VaultFailureCode.BUSY) { owner.continueFlow(request) {} }
        refused(VaultFailureCode.BUSY) { owner.acknowledge(request) }
        frameHidden = true
        assertEquals(owner.acknowledge(request), owner.acknowledge(request))
        owner.continueFlow(request) {}
        assertEquals(1, starts)
        assertEquals("nativeFlow", owner.snapshot()["phase"])
        assertEquals(2L, owner.snapshot()["revision"])
        assertEquals(setOf("version", "id", "generation", "revision", "phase"), owner.snapshot().keys)
        refused(VaultFailureCode.CANCELLED) { owner.acknowledge(request) }
        refused(VaultFailureCode.CANCELLED) { owner.continueFlow(request) {} }
        assertEquals(1, starts)
    }

    @Test fun unavailableBiometricsCannotBeAdmittedAndChoicesAreImmutable() {
        for (availability in AndroidVaultBiometrics.Availability.entries.filter {
            it != AndroidVaultBiometrics.Availability.AVAILABLE }) {
            var starts = 0
            val owner = owner(availability, start = { _, _ -> starts++ })
            owner.acknowledge(request(owner))
            refused(VaultFailureCode.UNAVAILABLE) { owner.continueFlow(request(owner, biometrics = true)) {} }
            assertEquals(0, starts)
            owner.continueFlow(request(owner)) {}
            assertEquals(1, starts)
        }
    }

    @Test fun staleGenerationOrRevisionCannotAcknowledgeOrStartSuccessor() {
        val first = owner()
        first.finish(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
        var acks = 0
        var starts = 0
        val next = owner(ack = { acks++; true }, start = { _, _ -> starts++ })
        assertTrue(next.generation > first.generation)
        refused(VaultFailureCode.CANCELLED) { next.acknowledge(request(first)) }
        refused(VaultFailureCode.CANCELLED) { next.acknowledge(request(next, 2)) }
        refused(VaultFailureCode.CANCELLED) { next.continueFlow(request(first)) {} }
        assertEquals(0, acks)
        assertEquals(0, starts)
    }

    @Test fun cancellationConcealsOnceAndWaitersJoinTheActualCompletedResult() {
        var cancels = 0
        val owner = owner(cancel = { cancels++ })
        val delivered = mutableListOf<Map<String, Any>>()
        owner.acknowledge(request(owner))
        owner.continueFlow(request(owner), delivered::add)
        owner.cancel(VaultFailureCode.CANCELLED, delivered::add)
        owner.cancel(VaultFailureCode.CANCELLED, delivered::add)
        assertEquals(1, cancels)
        assertTrue(delivered.isEmpty())
        var receipt: Map<String, Any>? = null
        owner.finish(Result.success(Unit)) { receipt = it }
        assertEquals(3, delivered.size)
        assertTrue(delivered.all { it == receipt && it["phase"] == "completed" && it["revision"] == 3L })
        owner.cancel(VaultFailureCode.CANCELLED, delivered::add)
        assertEquals(4, delivered.size)
        assertEquals(1, cancels)
    }

    @Test fun publicCancelRevokesBeforeFrameAckAndDoesNotClaimCleanupUntilFinished() {
        var cancels = 0
        val owner = owner(cancel = { cancels++ })
        var reply: Map<String, Any>? = null
        owner.cancel(VaultFailureCode.EXPIRED) { reply = it }
        assertNull(reply)
        assertEquals(1, cancels)
        refused(VaultFailureCode.CANCELLED) { owner.acknowledge(request(owner)) }
        owner.finish(Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
        assertEquals("failed", reply!!["phase"])
        assertEquals("vault_storage", reply!!["code"])
        assertEquals(2L, reply!!["revision"])
    }

    @Test fun terminalSnapshotsUseOnlyFixedFailuresAndExposeNoDiagnostics() {
        for ((failure, phase) in listOf(VaultFailureCode.CANCELLED to "cancelled",
            VaultFailureCode.BACKUP_EXHAUSTED to "cancelledAfterBackupExhaustion",
            VaultFailureCode.RECOVERY_INTERRUPTED to "failed")) {
            val owner = owner()
            val terminal = owner.finish(Result.failure(VaultFailure(failure)))
            assertEquals(phase, terminal["phase"])
            assertEquals(if (phase == "failed") 6 else 5, terminal.size)
        }
        assertEquals("vault_native", owner().finish(Result.failure(Exception("private diagnostic")))["code"])
    }
}
