package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class SetupFlowOwnerTest {
    @Test fun setupRetainsParentAcrossRevealAndKeepsItsRootUntilCleanup() {
        for (failPhase in listOf(false, true)) {
            val gate = AndroidVaultStorageGate(); val root = gate.reserveOwner(); val child = root.acquireUse()
            val work = TestPrivateWork(); val effects = PrivateWorkEffects { work }
            lateinit var flow: SetupFlowOwner
            var cancelled: VaultFailureCode? = null; var actions = 0; var faults = 0
            val registration = effects.bind(RustPrivateWork.SETUP, root, { it() }, { faults++ }) {
                flow.cancel(if (it == PrivateWorkRetirement.UNKNOWN) VaultFailureCode.STORAGE else VaultFailureCode.RECOVERY_INTERRUPTED)
            }!!
            flow = SetupFlowOwner(registration, id, "Biometrics", AndroidVaultBiometrics.Availability.NO_HARDWARE,
                { _, _ -> }, { cancelled = it }, backupAction = { actions++ })
            assertTrue(flow.reportCurrentPhase())
            flow.continueFlow(request(flow)) {}
            flow.publishPublic(SetupBackupPhase.INTRODUCTION)
            assertEquals(PrivateWorkPhase.RETAINED, work.phases[registration.ticket])
            work.failPhase = failPhase
            flow.continueFlow(SetupFlowRequest(id, flow.generation, 3, action = "revealWords")) {}
            assertEquals(if (failPhase) 0 else 1, actions)
            if (failPhase) assertEquals(VaultFailureCode.STORAGE, cancelled)
            else assertEquals(PrivateWorkPhase.RETAINED, work.phases[registration.ticket])
            root.close()
            assertEquals(setOf(registration.ticket), work.pending)
            child.close()
            assertTrue(work.pending.isEmpty())
            assertEquals(if (failPhase) 1 else 0, faults)
            flow.finish(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
        }
    }

    @Test fun suspendedWordsResumeOnceAtFreshRevisionWithoutEndingParent() {
        lateinit var flow: SetupFlowOwner
        var cancels = 0
        val actions = mutableListOf<String>()
        flow = SetupFlowOwner(testSetupPrivateWork(), id, "Biometrics", AndroidVaultBiometrics.Availability.NO_HARDWARE,
            { _, _ -> }, { cancels++ }, backupAction = { action ->
                actions += action
                flow.publishPublic(SetupBackupPhase.WORDS_READY)
            })
        flow.continueFlow(request(flow)) {}
        flow.publishPublic(SetupBackupPhase.INTRODUCTION)
        flow.continueFlow(SetupFlowRequest(id, flow.generation, 3, action = "revealWords")) {}
        val revision = flow.snapshot()["revision"] as Long
        var terminal: Map<String, Any>? = null
        flow.awaitTermination(SetupFlowRequest(id, flow.generation)) { terminal = it }
        flow.suspendDisplay()
        val old = WordDisplayRequest(id, flow.generation, revision)
        assertEquals(WordDisplayFailure.INACTIVE, flow.displayFailure(old))
        for (foreign in listOf(old.copy(id = "b".repeat(64)), old.copy(generation = flow.generation + 1),
            old.copy(revision = revision - 1), old.copy(round = 1))) {
            assertEquals(WordDisplayFailure.STALE_READ, flow.displayFailure(foreign))
        }
        var resumed: Map<String, Any>? = null
        val resume = SetupFlowRequest(id, flow.generation, revision, action = "resumeDisplay")
        flow.continueFlow(resume) { resumed = it }
        assertEquals("wordsReady", resumed!!["phase"])
        assertTrue((resumed!!["revision"] as Long) > revision)
        assertFalse(flow.displaySuspended)
        assertEquals(WordDisplayFailure.STALE_READ, flow.displayFailure(old))
        assertNull(terminal)
        assertEquals(0, cancels)
        refused(VaultFailureCode.CANCELLED) { flow.continueFlow(resume) {} }
        assertEquals(listOf("revealWords", "resumeDisplay"), actions)
    }

    @Test fun interruptedParentCannotResumeSuspendedDisplay() {
        val flow = owner()
        flow.continueFlow(request(flow)) {}
        flow.publishPublic(SetupBackupPhase.INTRODUCTION)
        flow.continueFlow(SetupFlowRequest(id, flow.generation, 3, action = "revealWords")) {}
        flow.publishPublic(SetupBackupPhase.WORDS_READY)
        val revision = flow.snapshot()["revision"] as Long
        flow.suspendDisplay()
        flow.cancel(VaultFailureCode.RECOVERY_INTERRUPTED)
        refused(VaultFailureCode.CANCELLED) {
            flow.continueFlow(SetupFlowRequest(id, flow.generation, revision, action = "resumeDisplay")) {}
        }
    }

    @Test fun onlyDeliberateCancellationMayRenewAnAddition() {
        for (reason in listOf(VaultFailureCode.CANCELLED, VaultFailureCode.INACTIVE,
            VaultFailureCode.EXPIRED, VaultFailureCode.RECOVERY_INTERRUPTED, VaultFailureCode.STORAGE)) {
            val flow = owner()
            assertFalse(flow.cancellationAllowsAdditionRetry)
            flow.cancel(reason)
            assertEquals(reason == VaultFailureCode.CANCELLED, flow.cancellationAllowsAdditionRetry)
            flow.cancel(VaultFailureCode.CANCELLED)
            assertEquals(reason == VaultFailureCode.CANCELLED, flow.cancellationAllowsAdditionRetry)
        }
        val interrupted = owner()
        interrupted.cancel(VaultFailureCode.CANCELLED)
        interrupted.cancel(VaultFailureCode.INACTIVE)
        assertFalse(interrupted.cancellationAllowsAdditionRetry)
    }

    @Test fun confirmRewindKeepsParentAndChoicesWithIncreasingRevisionAndNoNewStart() {
        var starts = 0
        var resumes = 0
        val owner = SetupFlowOwner(testSetupPrivateWork(), id, "Biometrics", AndroidVaultBiometrics.Availability.NO_HARDWARE,
            { _, _ -> starts++ }, {}, resumeCredential = { resumes++ })
        val replies = mutableListOf<Map<String, Any>>()
        owner.continueFlow(request(owner), replies::add)
        owner.rewindCredential()
        val rewind = replies.single()
        assertEquals(setOf("version", "id", "generation", "revision", "status"), rewind.keys)
        assertEquals("rewound", rewind["status"])
        assertEquals(3L, rewind["revision"])
        val next = SetupFlowRequest(id, owner.generation, 3, method = WalletCredentialMethod.PIN)
        refused(VaultFailureCode.CANCELLED) { owner.continueFlow(next.copy(method = WalletCredentialMethod.PASSWORD)) {} }
        refused(VaultFailureCode.CANCELLED) { owner.continueFlow(next.copy(revision = 2)) {} }
        owner.continueFlow(next, replies::add)
        assertEquals(1, starts)
        assertEquals(1, resumes)
        assertEquals(4L, owner.snapshot()["revision"])
        owner.credentialAccepted()
        refused(VaultFailureCode.CANCELLED) { owner.rewindCredential() }
        owner.finish(Result.success(Unit))
        assertEquals("completed", replies.last()["phase"])
    }

    @Test fun setBackReturnsChoiceOnlyAfterNativeDrainAndPreservesTheParentForNewChoices() {
        val methods = mutableListOf<WalletCredentialMethod>()
        val owner = SetupFlowOwner(testSetupPrivateWork(), id, "Biometrics", AndroidVaultBiometrics.Availability.NO_HARDWARE,
            { method, _ -> methods += method }, {})
        val replies = mutableListOf<Map<String, Any>>()
        owner.continueFlow(request(owner), replies::add)
        assertTrue(replies.isEmpty())
        owner.returnToSetupChoice()
        assertEquals("lockChoice", replies.single()["phase"])
        assertEquals(3L, replies.single()["revision"])
        assertEquals(owner.generation, replies.single()["generation"])
        assertFalse(owner.isTerminal)
        owner.continueFlow(SetupFlowRequest(id, owner.generation, 3, method = WalletCredentialMethod.PASSWORD), replies::add)
        assertEquals(listOf(WalletCredentialMethod.PIN, WalletCredentialMethod.PASSWORD), methods)
        assertEquals(4L, owner.snapshot()["revision"])
        owner.finish(Result.failure(VaultFailure(VaultFailureCode.RECOVERY_INTERRUPTED)))
        assertEquals("vault_recovery_interrupted", replies.last()["code"])
    }

    @Test fun setBackReportsTheLastAdmittedMethodAndBiometricChoice() {
        val owner = owner()
        assertEquals("pin", owner.snapshot()["method"])
        assertEquals(false, owner.snapshot()["useBiometrics"])
        val replies = mutableListOf<Map<String, Any>>()
        owner.continueFlow(SetupFlowRequest(id, owner.generation, 1,
            method = WalletCredentialMethod.PASSWORD, useBiometrics = true), replies::add)
        owner.returnToSetupChoice()
        val choice = replies.single()
        assertEquals("lockChoice", choice["phase"])
        assertEquals("password", choice["method"])
        assertEquals(true, choice["useBiometrics"])
        assertEquals(choice, owner.snapshot())
        owner.continueFlow(SetupFlowRequest(id, owner.generation, 3,
            method = WalletCredentialMethod.PIN, useBiometrics = false), replies::add)
        owner.returnToSetupChoice()
        assertEquals("pin", replies.last()["method"])
        assertEquals(false, replies.last()["useBiometrics"])
    }

    @Test fun restorePublishesOnlyInputAndRetainsExactTerminationOwnership() {
        val owner = SetupFlowOwner(testSetupPrivateWork(), "ab".repeat(32), "Biometrics", AndroidVaultBiometrics.Availability.NO_HARDWARE,
            { _, _ -> }, {}, mode = AndroidRecoverySession.Mode.RESTORE)
        val lock = request(owner)
        var completion: Map<String, Any>? = null
        owner.continueFlow(lock) { completion = it }
        for (phase in SetupBackupPhase.entries.filter { it != SetupBackupPhase.RESTORE_INPUT })
            refused(VaultFailureCode.INVALID_INPUT) { owner.publishPublic(phase) }
        assertNull(completion)
        assertEquals("nativeFlow", owner.snapshot()["phase"])
        var terminal: Map<String, Any>? = null
        owner.awaitTermination(SetupFlowRequest(id, owner.generation)) { terminal = it }
        owner.publishPublic(SetupBackupPhase.RESTORE_INPUT)
        assertEquals("restoreInput", completion!!["phase"])
        assertEquals(owner.generation, completion!!["generation"])
        assertEquals(3L, completion!!["revision"])
        assertNull(terminal)
        refused(VaultFailureCode.INVALID_INPUT) {
            owner.continueFlow(SetupFlowRequest(id, owner.generation, 3, action = "save")) {}
        }
        owner.finish(Result.success(Unit))
        assertEquals("restoreInput", completion!!["phase"])
        assertEquals("completed", terminal!!["phase"])
        assertEquals(owner.generation, terminal!!["generation"])
        assertNull(owner.savingRevision)
    }

    @Test fun createCannotPublishRestoreInput() {
        val owner = owner()
        owner.continueFlow(request(owner)) {}
        refused(VaultFailureCode.INVALID_INPUT) { owner.publishPublic(SetupBackupPhase.RESTORE_INPUT) }
        assertEquals("nativeFlow", owner.snapshot()["phase"])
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

    @Test fun backupActionsRequireExactPhaseAndPreserveMonotonicOwnerWithoutFrameReplies() {
        val actions = mutableListOf<String>()
        val owner = SetupFlowOwner(testSetupPrivateWork(), id, "Fingerprint", AndroidVaultBiometrics.Availability.AVAILABLE,
            { _, _ -> }, {}, backupAction = actions::add)
        val replies = mutableListOf<Map<String, Any>>()
        owner.continueFlow(request(owner), replies::add)
        owner.publishPublic(SetupBackupPhase.INTRODUCTION)
        owner.awaitTermination(SetupFlowRequest(id, owner.generation)) {}
        assertEquals(setOf("version", "id", "generation", "revision", "phase"), replies.single().keys)
        fun action(revision: Long, value: String) = SetupFlowRequest(id, owner.generation, revision, action = value)
        refused(VaultFailureCode.INVALID_INPUT) { owner.continueFlow(action(3, "save")) {} }
        owner.continueFlow(action(3, "revealWords"), replies::add)
        refused(VaultFailureCode.CANCELLED) { owner.continueFlow(action(3, "revealWords")) {} }
        val installations = mutableListOf<Long>()
        owner.publishPublic(SetupBackupPhase.WORDS_READY, beforeReply = {
            assertEquals(1, replies.size)
            installations += it["revision"] as Long
        })
        refused(VaultFailureCode.INVALID_INPUT) { owner.continueFlow(action(5, "save")) {} }
        refused(VaultFailureCode.CANCELLED) { owner.continueFlow(action(5, "beginQuiz")) {} }
        fun release(revision: Long) {
            val display = WordDisplayRequest(id, owner.generation, revision)
            owner.protectQuizBeforeWordsRelease(display)
            owner.wordsReleased(display)
        }
        release(5)
        owner.continueFlow(action(5, "beginQuiz"), replies::add)
        assertEquals("nativeFlow", owner.snapshot()["phase"])
        assertEquals(2, replies.size)
        owner.publishPublic(SetupBackupPhase.EXHAUSTED)
        owner.continueFlow(action(7, "showWordsAgain"), replies::add)
        owner.publishPublic(SetupBackupPhase.WORDS_READY, beforeReply = { installations += it["revision"] as Long })
        refused(VaultFailureCode.CANCELLED) { owner.continueFlow(action(5, "beginQuiz")) {} }
        release(9)
        owner.continueFlow(action(9, "beginQuiz"), replies::add)
        owner.publishPublic(SetupBackupPhase.CONFIRMED)
        owner.continueFlow(action(11, "save"), replies::add)
        refused(VaultFailureCode.BUSY) { owner.continueFlow(action(11, "save")) {} }
        owner.publishPublic(SetupBackupPhase.SAVING)
        assertEquals(listOf("revealWords", "beginQuiz", "showWordsAgain", "beginQuiz", "save"), actions)
        assertEquals(listOf(5L, 9L), installations)
        assertEquals(listOf(3L, 5L, 7L, 9L, 11L, 12L), replies.map { it["revision"] })
        assertTrue(replies.all { it["generation"] == owner.generation })
        assertEquals(setOf("version", "id", "generation", "revision", "phase"), owner.snapshot().keys)
    }

    @Test fun wordOwnerInstallationFailureKeepsThePendingCallerUntilNativeCleanupSettles() {
        val owner = SetupFlowOwner(testSetupPrivateWork(), id, "Biometrics", AndroidVaultBiometrics.Availability.NO_HARDWARE,
            { _, _ -> }, {})
        owner.continueFlow(request(owner)) {}
        owner.publishPublic(SetupBackupPhase.INTRODUCTION)
        var reply: Map<String, Any>? = null
        owner.continueFlow(SetupFlowRequest(id, owner.generation, 3, action = "revealWords")) { reply = it }
        refused(VaultFailureCode.UNAVAILABLE) {
            owner.publishPublic(SetupBackupPhase.WORDS_READY, beforeReply = {
                throw VaultFailure(VaultFailureCode.UNAVAILABLE)
            })
        }
        assertNull(reply)
        owner.cancel(VaultFailureCode.CANCELLED)
        assertNull(reply)
        owner.finish(Result.failure(VaultFailure(VaultFailureCode.UNAVAILABLE)))
        assertEquals("failed", reply!!["phase"])
        assertEquals("vault_unavailable", reply!!["code"])
    }

    @Test fun savingWaitIsSingleFlightAndCompletionFencesTheOldRequest() {
        val owner = SetupFlowOwner(testSetupPrivateWork(), id, "Biometrics", AndroidVaultBiometrics.Availability.NO_HARDWARE,
            { _, _ -> }, {}, mode = AndroidRecoverySession.Mode.CREATE)
        owner.continueFlow(request(owner)) {}
        owner.publishPublic(SetupBackupPhase.SAVING)
        val saving = SetupFlowRequest(id, owner.generation, 3)
        refused(VaultFailureCode.CANCELLED) { owner.awaitCompletion(saving.copy(revision = 4)) {} }
        var terminal: Map<String, Any>? = null
        owner.awaitCompletion(saving) { terminal = it }
        refused(VaultFailureCode.BUSY) { owner.awaitCompletion(saving) {} }
        owner.finish(Result.success(Unit))
        assertEquals("completed", terminal!!["phase"])
        refused(VaultFailureCode.CANCELLED) { owner.continueFlow(saving) {} }
        val successor = owner()
        refused(VaultFailureCode.CANCELLED) { successor.continueFlow(saving) {} }
    }

    @Test fun savingRetainsWorkAndActualCancelCompletionConvergesWithoutFrameReplies() {
        var cancels = 0
        val owner = owner(cancel = { cancels++ })
        owner.continueFlow(request(owner)) {}
        owner.publishPublic(SetupBackupPhase.SAVING)
        assertEquals(0, cancels)
        assertEquals("saving", owner.snapshot()["phase"])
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
            if (backup) {
                owner.continueFlow(request(owner)) {}
                owner.publishPublic(SetupBackupPhase.INTRODUCTION)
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

    @Test fun quizAnswerKeepsPublicRevisionUntilAnAdvanceAndRetainsProtectionBetweenReads() {
        val owner = owner()
        owner.continueFlow(request(owner)) {}
        owner.publishPublic(SetupBackupPhase.WORDS_READY)
        val words = WordDisplayRequest(id, owner.generation, 3)
        owner.awaitTermination(SetupFlowRequest(id, owner.generation)) {}
        assertEquals(WordDisplayFailure.INVALID_REQUEST, owner.displayFailure(words.copy(round = 1)))
        refused(VaultFailureCode.CANCELLED) {
            owner.continueFlow(SetupFlowRequest(id, owner.generation, 3, action = "beginQuiz")) {}
        }
        owner.protectQuizBeforeWordsRelease(words)
        assertTrue(owner.quizProtected)
        owner.wordsReleased(words)
        owner.continueFlow(SetupFlowRequest(id, owner.generation, 3, action = "beginQuiz")) {}
        owner.publishPublic(SetupBackupPhase.QUIZ_READY, round = 1, triesLeft = 3)
        val first = WordDisplayRequest(id, owner.generation, 5, 1)
        assertEquals(WordDisplayFailure.INVALID_REQUEST, owner.displayFailure(first.copy(round = null)))
        owner.reserveQuizAnswer(first)
        assertTrue(owner.quizReadAnswered)
        assertEquals(5L, owner.snapshot()["revision"])
        assertTrue(runCatching { owner.reserveQuizAnswer(first) }.isFailure)
        assertTrue(owner.quizProtected)
        owner.beginQuizAdvance(first)
        owner.publishPublic(SetupBackupPhase.QUIZ_READY, round = 2, triesLeft = 3)
        owner.endQuizAdvance()
        assertEquals(6L, owner.snapshot()["revision"])
        assertEquals(2, owner.snapshot()["round"])
        assertFalse(owner.quizReadAnswered)
        assertTrue(owner.quizProtected)
        assertEquals(setOf("version", "id", "generation", "revision", "phase", "round", "triesLeft"), owner.snapshot().keys)
        assertEquals(WordDisplayFailure.STALE_READ, owner.displayFailure(first))
        owner.beginQuizAdvance(first.copy(revision = 6, round = 2))
        owner.publishPublic(SetupBackupPhase.CONFIRMED)
        owner.endQuizAdvance()
        assertFalse(owner.quizProtected)
        assertEquals("backupConfirmed", owner.snapshot()["phase"])
    }

    @Test fun nativeSpecificQuizCauseSurvivesUncertainCleanupUntilTheParentActuallyEnds() {
        for ((cause, code) in listOf(WordDisplayEnd.CAPTURE to "vault_screen_capture_active",
            WordDisplayEnd.EXPOSURE to "vault_recovery_screenshot_exposure", WordDisplayEnd.EXPIRED to "vault_expired")) {
            var cancels = 0
            val owner = owner(cancel = { cancels++ })
            owner.continueFlow(request(owner)) {}
            owner.publishPublic(SetupBackupPhase.WORDS_READY)
            val observed = mutableListOf<Map<String, Any>>()
            owner.awaitTermination(SetupFlowRequest(id, owner.generation), observed::add)
            owner.protectQuizBeforeWordsRelease(WordDisplayRequest(id, owner.generation, 3))
            owner.recordQuizCleanup(cause, true)
            owner.cancel(VaultFailureCode.RECOVERY_INTERRUPTED)
            assertEquals(1, cancels)
            assertTrue(observed.isEmpty())
            owner.recordQuizCleanup(WordDisplayEnd.INTERRUPTED, false)
            owner.finish(Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
            assertEquals(code, observed.single()["code"])
            assertEquals(cause.wire, observed.single()["quizEnd"])
            assertEquals("uncertain", observed.single()["cleanup"])
            assertFalse(owner.quizProtected)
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
        start: (WalletCredentialMethod, Boolean) -> Unit = { _, _ -> },
        cancel: (VaultFailureCode) -> Unit = {},
    ) = SetupFlowOwner(testSetupPrivateWork(), id, "Fingerprint", available, start, cancel)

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

    @Test fun nativeEntryUsesExactParentRevisionAndRunsOnlyOnceWithoutFrameReplies() {
        var starts = 0
        val owner = owner(start = { _, _ -> starts++ })
        val request = request(owner)
        owner.continueFlow(request) {}
        assertEquals(1, starts)
        assertEquals("nativeFlow", owner.snapshot()["phase"])
        assertEquals(2L, owner.snapshot()["revision"])
        assertEquals(setOf("version", "id", "generation", "revision", "phase"), owner.snapshot().keys)
        refused(VaultFailureCode.CANCELLED) { owner.continueFlow(request) {} }
        assertEquals(1, starts)
    }

    @Test fun unavailableBiometricsCannotBeAdmittedAndChoicesAreImmutable() {
        for (availability in AndroidVaultBiometrics.Availability.entries.filter {
            it != AndroidVaultBiometrics.Availability.AVAILABLE }) {
            var starts = 0
            val owner = owner(availability, start = { _, _ -> starts++ })
            refused(VaultFailureCode.UNAVAILABLE) { owner.continueFlow(request(owner, biometrics = true)) {} }
            assertEquals(0, starts)
            owner.continueFlow(request(owner)) {}
            assertEquals(1, starts)
        }
    }

    @Test fun staleGenerationOrRevisionCannotStartSuccessor() {
        val first = owner()
        first.finish(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
        var starts = 0
        val next = owner(start = { _, _ -> starts++ })
        assertTrue(next.generation > first.generation)
        refused(VaultFailureCode.CANCELLED) { next.continueFlow(request(next, 2)) {} }
        refused(VaultFailureCode.CANCELLED) { next.continueFlow(request(first)) {} }
        assertEquals(0, starts)
    }

    @Test fun cancellationConcealsOnceAndWaitersJoinTheActualCompletedResult() {
        var cancels = 0
        val owner = owner(cancel = { cancels++ })
        val delivered = mutableListOf<Map<String, Any>>()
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

    @Test fun publicCancelRevokesAdmissionAndDoesNotClaimCleanupUntilFinished() {
        var cancels = 0
        val owner = owner(cancel = { cancels++ })
        var reply: Map<String, Any>? = null
        owner.cancel(VaultFailureCode.EXPIRED) { reply = it }
        assertNull(reply)
        assertEquals(1, cancels)
        refused(VaultFailureCode.CANCELLED) { owner.continueFlow(request(owner)) {} }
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
