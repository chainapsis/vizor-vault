package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class SetupFlowOwnerTest {
    @Test fun restoreNeverPublishesPublicBackupOrSavingAndKeepsItsOriginalContinuation() {
        val owner = SetupFlowOwner("ab".repeat(32), "Biometrics", AndroidVaultBiometrics.Availability.NO_HARDWARE,
            { true }, { _, _ -> }, {}, mode = AndroidRecoverySession.Mode.RESTORE)
        val lock = request(owner)
        owner.acknowledge(lock)
        var completion: Map<String, Any>? = null
        owner.continueFlow(lock) { completion = it }
        for (phase in SetupBackupPhase.entries)
            refused(VaultFailureCode.INVALID_INPUT) { owner.publishPublic(phase) }
        assertNull(completion)
        assertEquals("nativeFlow", owner.snapshot()["phase"])
        owner.finish(Result.success(Unit))
        assertEquals("completed", completion!!["phase"])
        assertNull(owner.savingRevision)
    }

    @Test fun backupCommandsHaveExactActionAndWaitShapes() {
        val fields = mapOf("version" to 1, "id" to "ab".repeat(32), "generation" to 1L, "revision" to 3L,
            "action" to "revealWords")
        assertEquals("revealWords", SetupFlowRequest.parse("continueSetupFlow", fields)?.action)
        for (bad in listOf(fields + ("method" to "pin"), fields + ("useBiometrics" to false),
            fields + ("action" to "nativeFlow"), fields + ("revision" to true), fields - "action"))
            assertNull(SetupFlowRequest.parse("continueSetupFlow", bad))
        val wait = fields - "action"
        assertNotNull(SetupFlowRequest.parse("awaitSetupCompletion", wait))
        assertNull(SetupFlowRequest.parse("awaitSetupCompletion", fields))
        assertNull(SetupFlowRequest.parse("awaitSetupCompletion", wait + ("revision" to 3.0)))
    }

    @Test fun backupActionsRequireExactAckedPhaseAndPreserveMonotonicOwner() {
        val actions = mutableListOf<String>()
        val owner = SetupFlowOwner(id, "Fingerprint", AndroidVaultBiometrics.Availability.AVAILABLE,
            { true }, { _, _ -> }, {}, backupAction = actions::add)
        val replies = mutableListOf<Map<String, Any>>()
        owner.acknowledge(request(owner))
        owner.continueFlow(request(owner), replies::add)
        owner.publishPublic(SetupBackupPhase.INTRODUCTION, true)
        assertEquals("later", replies.single()["biometricNotice"])
        fun action(revision: Long, value: String) = SetupFlowRequest(id, owner.generation, revision, action = value)
        refused(VaultFailureCode.BUSY) { owner.continueFlow(action(3, "revealWords")) {} }
        owner.acknowledge(action(3, "revealWords"))
        refused(VaultFailureCode.INVALID_INPUT) { owner.continueFlow(action(3, "save")) {} }
        owner.continueFlow(action(3, "revealWords"), replies::add)
        refused(VaultFailureCode.CANCELLED) { owner.continueFlow(action(3, "revealWords")) {} }
        owner.publishPublic(SetupBackupPhase.EXHAUSTED)
        owner.acknowledge(action(5, "showWordsAgain"))
        owner.continueFlow(action(5, "showWordsAgain"), replies::add)
        owner.publishPublic(SetupBackupPhase.CONFIRMED)
        owner.acknowledge(action(7, "save"))
        owner.continueFlow(action(7, "save"), replies::add)
        refused(VaultFailureCode.BUSY) { owner.continueFlow(action(7, "save")) {} }
        owner.publishPublic(SetupBackupPhase.SAVING)
        assertEquals(listOf("revealWords", "showWordsAgain", "save"), actions)
        assertEquals(listOf(3L, 5L, 7L, 8L), replies.map { it["revision"] })
        assertTrue(replies.all { it["generation"] == owner.generation })
        assertEquals(setOf("version", "id", "generation", "revision", "phase"), owner.snapshot().keys)
    }

    @Test fun savingWaitIsSingleFlightAndCompletionBeforeAckFencesTheOldFrame() {
        var hides = 0
        val owner = SetupFlowOwner(id, "Biometrics", AndroidVaultBiometrics.Availability.NO_HARDWARE,
            { hides++; true }, { _, _ -> }, {}, mode = AndroidRecoverySession.Mode.CREATE)
        owner.acknowledge(request(owner))
        owner.continueFlow(request(owner)) {}
        owner.publishPublic(SetupBackupPhase.SAVING)
        val saving = SetupFlowRequest(id, owner.generation, 3)
        refused(VaultFailureCode.CANCELLED) { owner.awaitCompletion(saving.copy(revision = 4)) {} }
        var terminal: Map<String, Any>? = null
        owner.awaitCompletion(saving) { terminal = it }
        refused(VaultFailureCode.BUSY) { owner.awaitCompletion(saving) {} }
        owner.finish(Result.success(Unit))
        assertEquals("completed", terminal!!["phase"])
        refused(VaultFailureCode.CANCELLED) { owner.acknowledge(saving) }
        assertEquals(1, hides)
        val successor = owner()
        refused(VaultFailureCode.CANCELLED) { successor.acknowledge(saving) }
    }

    @Test fun lostSavingAckRetainsWorkAndActualCancelCompletionConverges() {
        var cancels = 0
        val owner = owner(cancel = { cancels++ })
        owner.acknowledge(request(owner))
        owner.continueFlow(request(owner)) {}
        owner.publishPublic(SetupBackupPhase.SAVING)
        owner.revokeSavingFrame()
        assertEquals(0, cancels)
        assertEquals("saving", owner.snapshot()["phase"])
        refused(VaultFailureCode.EXPIRED) { owner.acknowledge(SetupFlowRequest(id, owner.generation, 3)) }
        val replies = mutableListOf<Map<String, Any>>()
        owner.awaitCompletion(SetupFlowRequest(id, owner.generation, 3), replies::add)
        owner.cancel(VaultFailureCode.CANCELLED, replies::add)
        assertEquals(1, cancels)
        owner.finish(Result.success(Unit))
        assertEquals(2, replies.size)
        assertTrue(replies.all { it["phase"] == "completed" })
    }

    @Test fun idlePublicTerminationObservesExactDrainWithoutAnAction() {
        for (backup in listOf(false, true)) {
            var cancels = 0
            val owner = owner(cancel = { cancels++ })
            owner.acknowledge(request(owner))
            if (backup) {
                owner.continueFlow(request(owner)) {}
                owner.publishPublic(SetupBackupPhase.INTRODUCTION)
                owner.acknowledge(request(owner, 3))
            }
            val observed = mutableListOf<Map<String, Any>>()
            val watch = SetupFlowRequest(id, owner.generation)
            refused(VaultFailureCode.CANCELLED) { owner.awaitTermination(watch.copy(generation = owner.generation + 1)) {} }
            owner.awaitTermination(watch, observed::add)
            refused(VaultFailureCode.BUSY) { owner.awaitTermination(watch) {} }
            owner.cancel(VaultFailureCode.RECOVERY_INTERRUPTED)
            assertEquals(1, cancels)
            assertTrue(observed.isEmpty())
            owner.finish(Result.failure(VaultFailure(VaultFailureCode.RECOVERY_INTERRUPTED)))
            owner.finish(Result.success(Unit))
            assertEquals(1, observed.size)
            assertEquals(id, observed.single()["id"])
            assertEquals(owner.generation, observed.single()["generation"])
            assertEquals(if (backup) 4L else 2L, observed.single()["revision"])
            assertEquals("vault_recovery_interrupted", observed.single()["code"])
            var replay: Map<String, Any>? = null
            owner.awaitTermination(watch) { replay = it }
            assertEquals(observed.single(), replay)
        }
    }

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
        assertEquals(1L, SetupFlowRequest.parse("awaitSetupTermination", read)?.generation)
        assertNull(SetupFlowRequest.parse("awaitSetupTermination", read + ("revision" to 1L)))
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
