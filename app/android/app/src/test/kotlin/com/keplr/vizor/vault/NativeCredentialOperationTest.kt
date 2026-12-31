package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.util.ArrayDeque
import org.junit.Assert.*
import org.junit.Test

/** Pure relay tests for the Rust credential operation owner; no Android Looper is involved. */
class NativeCredentialOperationTest {
    private class RelayScheduler {
        val workers = ArrayDeque<() -> Unit>()
        val mains = ArrayDeque<() -> Unit>()
        fun worker(block: () -> Unit) { workers.addLast(block) }
        fun main(block: () -> Unit) { mains.addLast(block) }
        fun drain() {
            var rounds = 0
            while (workers.isNotEmpty() || mains.isNotEmpty()) {
                check(rounds++ < 2_000) { "credential relay did not settle" }
                if (workers.isNotEmpty()) workers.removeFirst()()
                while (mains.isNotEmpty()) mains.removeFirst()()
            }
        }
    }

    private class RelayEffects(private val scheduler: RelayScheduler) : NativeCredentialEffects {
        var rejectWorker = false
        var scheduledDelay: Long? = null
        var scheduledBlock: (() -> Unit)? = null
        var wakeCalls = 0
        var onWake: (() -> Unit)? = null
        var now = 1_000L
        var facts = AdmissionFact.FOREGROUND or AdmissionFact.DEVICE_SAFE
        var clock = ByteArray(24) { 1 }
        val applied = mutableListOf<LifecycleResult>()
        var ensureStorageResult = true
        var releaseGrantResult = true
        val releasedGrants = mutableListOf<ByteArray>()
        var readRootCalls = 0
        var readRootFailure: Exception? = null
        val rootProfiles = mutableListOf<AndroidVaultProfile?>()
        val rootSource = ByteArray(64) { 1 }
        var lastRoot: ByteArray? = null
        var readPolicyCalls = 0
        val policyIdentities = mutableListOf<ByteArray>()
        val policySource = byteArrayOf(0, 1)
        var lastPolicy: ByteArray? = null
        var selectedSessionCalls = 0
        var nextBiometric: Int? = null
        var biometricCallback: ((Int) -> Unit)? = null
        var biometricPrompts = 0
        var biometricClosed = 0
        var retireBiometricCalls = 0
        var retireBiometricResult = true
        var ensureSecurityLogCalls = 0
        var ensureSecurityLogResult = true
        val retiredLogIdentities = mutableListOf<ByteArray>()
        var removeEnrollmentCalls = 0
        var removeEnrollmentResult = true
        val removedEnrollmentIdentities = mutableListOf<ByteArray>()

        override fun now() = now
        override fun facts() = facts
        override fun clock() = clock
        override fun main(block: () -> Unit) = scheduler.main(block)
        override fun schedule(delayMs: Long, block: () -> Unit): AutoCloseable {
            scheduledDelay = delayMs
            scheduledBlock = block
            return AutoCloseable {
                if (scheduledBlock === block) { scheduledBlock = null; scheduledDelay = null }
            }
        }
        override fun wake() {
            wakeCalls++
            onWake?.invoke()
        }
        override fun worker(block: () -> Unit) {
            if (rejectWorker) throw java.util.concurrent.RejectedExecutionException()
            scheduler.worker(block)
        }
        override fun apply(result: LifecycleResult) { applied += result }
        override fun ensureStorage() = ensureStorageResult
        override fun releaseGrant(token: ByteArray): Boolean {
            releasedGrants += token.copyOf()
            return releaseGrantResult
        }
        override fun readRoot(profile: AndroidVaultProfile?): ByteArray {
            readRootCalls++
            rootProfiles += profile
            readRootFailure?.let { throw it }
            return rootSource.copyOf().also { lastRoot = it }
        }
        override fun readPolicy(identity: ByteArray): ByteArray {
            readPolicyCalls++
            policyIdentities += identity.copyOf()
            return policySource.copyOf().also { lastPolicy = it }
        }
        override fun selectedSession(): ByteArray {
            selectedSessionCalls++
            return ByteArray(8) { 9 }
        }
        override fun presentBiometric(completed: (Int) -> Unit): AutoCloseable? {
            biometricPrompts++
            biometricCallback = completed
            nextBiometric?.let { nextBiometric = null; completed(it) }
            return AutoCloseable { biometricClosed++ }
        }
        override fun retireBiometric(): Boolean {
            retireBiometricCalls++
            return retireBiometricResult
        }
        override fun ensureSecurityLog(): Boolean {
            ensureSecurityLogCalls++
            return ensureSecurityLogResult
        }
        override fun removeEnrollment(identity: ByteArray): Boolean {
            removeEnrollmentCalls++
            removedEnrollmentIdentities += identity.copyOf()
            return removeEnrollmentResult
        }
    }

    private class RelayBackend : NativeCredentialBackend {
        var snap = NativeCredentialSnapshot(362, 0, 58, 47)
        var prompt = NativeCredentialPrompt(CredentialPurpose.UNLOCK, CredentialMethod.PIN, CredentialFeedback.NONE, 0)
        var beginAction = CredentialAction.PROMPT
        var beginRevision = 1
        var beginOutcome = CredentialOutcome.NONE
        var beginWakeMs = 120_000L
        var beginBehavior: ((Long, Int, Int, Int) -> LifecycleResult)? = null
        var submitBehavior: ((Long, ByteArray, Long) -> LifecycleResult)? = null
        var probeBehavior: ((Long, Int, Int, Long) -> LifecycleResult)? = null
        var workBehavior: ((Long) -> NativeCredentialWork)? = null
        var workDoneBehavior: ((Long, Int, Int, Int, ByteArray, Long) -> LifecycleResult)? = null
        var promptDoneBehavior: ((Long, Int, Long) -> LifecycleResult)? = null
        var biometricDoneBehavior: ((Long, Int, Int, Long) -> LifecycleResult)? = null
        var stepBehavior: ((Long, Long) -> LifecycleResult)? = null
        var cancelBehavior: ((Long, Int, Long) -> LifecycleResult)? = null

        var beginCalls = 0
        val beginTickets = mutableListOf<Long>()
        val beginKinds = mutableListOf<Int>()
        val beginPurposes = mutableListOf<Int>()
        val beginParents = mutableListOf<Long>()
        val beginIntents = mutableListOf<ByteArray>()
        val beginSessions = mutableListOf<ByteArray>()
        val beginExpectedPolicies = mutableListOf<Int>()
        val beginFacts = mutableListOf<Int>()
        val beginClocks = mutableListOf<ByteArray>()
        var submitCalls = 0
        val submittedTokens = mutableListOf<Boolean>()
        var probeCalls = 0
        val probeLengths = mutableListOf<Pair<Int, Int>>()
        var workCalls = 0
        var workDoneCalls = 0
        val workDoneRecords = mutableListOf<Triple<Int, Int, Int>>()
        val workDoneByteCopies = mutableListOf<ByteArray>()
        val promptDoneReasons = mutableListOf<Int>()
        val biometricDoneRecords = mutableListOf<Pair<Int, Int>>()
        var stepCalls = 0
        val cancelReasons = mutableListOf<Int>()
        val ackRevisions = mutableListOf<Int>()
        var tokenCalls = 0
        var snapshotCalls = 0
        var promptCalls = 0
        var takeGrantCalls = 0
        var grant: ByteArray? = null
        var grantRefused = false

        override fun begin(
            ticket: Long, kind: Int, purpose: Int, parent: Long, method: Int,
            intent: ByteArray, session: ByteArray, nowMs: Long, facts: Int,
            expectedPolicy: Int, clock: ByteArray,
        ): LifecycleResult {
            beginCalls++
            beginTickets += ticket; beginKinds += kind; beginPurposes += purpose; beginParents += parent
            beginIntents += intent.copyOf(); beginSessions += session.copyOf()
            beginExpectedPolicies += expectedPolicy; beginFacts += facts; beginClocks += clock.copyOf()
            snap = NativeCredentialSnapshot(ticket, beginAction, beginRevision, beginOutcome)
            beginBehavior?.let { return it(ticket, kind, purpose, method) }
            return LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL, wakeMs = beginWakeMs)
        }

        override fun submit(ticket: Long, token: ByteArray, nowMs: Long): LifecycleResult {
            submitCalls++
            submittedTokens += token.any { it != 0.toByte() }
            submitBehavior?.let { return it(ticket, token, nowMs) }
            snap = snap.copy(action = 0, revision = snap.revision + 1, outcome = CredentialOutcome.COMPLETED)
            return LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL, wakeMs = 60_000)
        }

        override fun probe(
            ticket: Long, credential: ByteBuffer, credentialLength: Int,
            candidate: ByteBuffer, candidateLength: Int, nowMs: Long,
        ): LifecycleResult {
            probeCalls++
            probeLengths += credentialLength to candidateLength
            probeBehavior?.let { return it(ticket, credentialLength, candidateLength, nowMs) }
            return LifecycleResult(reply = CredentialOutcome.INVALID_REQUEST)
        }

        override fun work(ticket: Long): NativeCredentialWork {
            workCalls++
            return workBehavior?.invoke(ticket)
                ?: NativeCredentialWork(VaultStatusCode.OK, CredentialWork.NONE, snap.revision, 0, ByteArray(0))
        }

        override fun workDone(
            ticket: Long, work: Int, status: Int, revision: Int, bytes: ByteArray, nowMs: Long,
        ): LifecycleResult {
            workDoneCalls++
            workDoneRecords += Triple(work, status, revision)
            workDoneByteCopies += bytes.copyOf()
            return workDoneBehavior?.invoke(ticket, work, status, revision, bytes, nowMs)
                ?: LifecycleResult(reply = CredentialOutcome.INVALID_REQUEST)
        }

        override fun promptDone(ticket: Long, reason: Int, nowMs: Long): LifecycleResult {
            promptDoneReasons += reason
            return promptDoneBehavior?.invoke(ticket, reason, nowMs)
                ?: LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL, wakeMs = 120_000)
        }

        override fun biometricDone(ticket: Long, revision: Int, outcome: Int, nowMs: Long): LifecycleResult {
            biometricDoneRecords += revision to outcome
            return biometricDoneBehavior?.invoke(ticket, revision, outcome, nowMs)
                ?: LifecycleResult(reply = CredentialOutcome.INVALID_REQUEST)
        }

        override fun step(ticket: Long, nowMs: Long): LifecycleResult {
            stepCalls++
            return stepBehavior?.invoke(ticket, nowMs) ?: LifecycleResult(reply = CredentialOutcome.INVALID_REQUEST)
        }

        override fun ackAction(ticket: Long, revision: Int, nowMs: Long): LifecycleResult {
            ackRevisions += revision
            if (snap.ticket == ticket && snap.revision == revision) snap = snap.copy(action = 0)
            return LifecycleResult(wakeMs = if (snap.outcome == CredentialOutcome.NONE) 120_000 else 0)
        }

        override fun cancel(ticket: Long, reason: Int, nowMs: Long): LifecycleResult {
            cancelReasons += reason
            cancelBehavior?.let { return it(ticket, reason, nowMs) }
            if (snap.ticket != ticket || snap.outcome != CredentialOutcome.NONE) return LifecycleResult()
            snap = snap.copy(action = 0, revision = snap.revision + 1,
                outcome = if (reason == CredentialReason.EXPIRED) CredentialOutcome.EXPIRED
                else CredentialOutcome.CANCELLED)
            return LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
        }

        override fun snapshot(ticket: Long): NativeCredentialSnapshot {
            snapshotCalls++
            return snap
        }

        override fun prompt(ticket: Long): NativeCredentialPrompt {
            promptCalls++
            return prompt
        }

        override fun token(ticket: Long): ByteArray {
            tokenCalls++
            return ByteArray(32) { (it + 1).toByte() }
        }

        override fun takeGrant(ticket: Long, nowMs: Long): Pair<Int, ByteArray?> {
            takeGrantCalls++
            val completed = snap.outcome in setOf(
                CredentialOutcome.COMPLETED, CredentialOutcome.COMPLETED_CHANGED,
                CredentialOutcome.COMPLETED_RETIRED, CredentialOutcome.COMPLETED_CHANGED_RETIRED,
            )
            if (snap.ticket != ticket || !completed || grantRefused) return 2 to null
            val value = grant ?: ByteArray(32) { 7 }.also { grant = it }
            grant = null
            return VaultStatusCode.OK to value.copyOf()
        }
    }

    private class Fixture(val rejectWork: Boolean = false) {
        val scheduler = RelayScheduler()
        val work = TestPrivateWork()
        val workEffects = PrivateWorkEffects { work }
        val effects = RelayEffects(scheduler).also { it.rejectWorker = rejectWork }
        val backend = RelayBackend()
        val replies = mutableListOf<CredentialOperationStep>()
        val terminals = mutableListOf<Int>()
        var protects = 0
        var cancels = 0
        val revocations = mutableListOf<String>()

        fun owner(
            operation: String = "a".repeat(64),
            current: () -> Boolean = { true },
            safe: () -> Boolean = { true },
            settled: (NativeCredentialOperation) -> Unit = {},
        ) = NativeCredentialOperation(
            workEffects, operation, { replies += it }, current, safe, { protects++ },
            { _, reason -> revocations += reason }, { cancels++ }, settled, effects, backend,
        )

        fun start(
            owner: NativeCredentialOperation,
            kind: Int = CredentialKind.UNLOCK,
            purpose: Int = CredentialPurpose.UNLOCK,
            parent: Long = 0,
            method: WalletCredentialMethod = WalletCredentialMethod.PIN,
            intent: ByteArray = ByteArray(0),
            session: ByteArray = ByteArray(0),
            expectedPolicy: Int = 0,
            rootProfile: AndroidVaultProfile? = null,
            grantUse: NativeCredentialGrantUse = NativeCredentialGrantUse.RELEASE,
            onRetired: ((String) -> Unit)? = null,
            onRewind: (() -> Unit)? = null,
            onTerminal: ((Int, ByteArray?) -> Unit)? = null,
        ) {
            val request = NativeCredentialRequest(
                operation = owner.operation, kind = kind, purpose = purpose, parent = parent,
                method = method, intent = intent, session = session,
                expectedSigningPolicy = expectedPolicy, rootProfile = rootProfile, grantUse = grantUse,
                onRewind = onRewind, onRetired = onRetired,
                onTerminal = { code, grant ->
                    terminals += code
                    if (onTerminal != null) onTerminal(code, grant)
                    else {
                        if (credentialCompleted(code)) owner.completed("completed")
                        else owner.settledFailure(CredentialOperationFailure.UNAVAILABLE)
                        grant?.fill(0)
                    }
                },
            )
            owner.start(request)
        }

        fun submit(
            owner: NativeCredentialOperation,
            method: WalletCredentialMethod? = null,
            commit: Boolean = false,
            primary: ByteArray = byteArrayOf(49, 50, 51, 52, 53, 54),
            confirmation: ByteArray? = null,
            reply: (CredentialOperationStep) -> Unit = {},
        ): CredentialOperationFailure? {
            val need = replies.last { it is CredentialOperationStep.Need } as CredentialOperationStep.Need
            val token = need.fields()["token"] as ByteArray
            val input = primary.copyOf()
            val confirm = confirmation?.copyOf()
            var refusal: CredentialOperationFailure? = null
            owner.submit(CredentialOperationCommand.Submit(
                owner.operation, token, method ?: need.method, input, confirm, commit,
            )) { step ->
                if (step is CredentialOperationStep.Failed) refusal = step.code else reply(step)
            }
            assertTrue(token.all { it == 0.toByte() })
            assertTrue(input.all { it == 0.toByte() })
            if (confirm != null) assertTrue(confirm.all { it == 0.toByte() })
            return refusal
        }

        fun drain() = scheduler.drain()
    }

    @Test fun onlyTheSuccessfulUnlockCanInspectWhileItsReplyIsPending() {
        val f = Fixture()
        val registry = CredentialOperationRegistry(
            f.workEffects, { true }, {}, { _, _ -> },
            { it(CredentialOperationReply.Attached) },
            { CredentialOperationReply.Privacy(AppPrivacyReadyStatus.UNSAFE) },
            f.effects, f.backend,
        )
        val owner = registry.admitNative("a".repeat(64), { f.replies += it }, { true }, {})
        f.start(owner, onTerminal = { _, _ -> })
        assertFalse(registry.ownsUnlockInspection(owner))
        assertNull(f.submit(owner))
        f.drain()
        assertEquals(listOf(CredentialOutcome.COMPLETED), f.terminals)
        assertTrue(registry.hasPrivateWork)
        assertTrue(registry.ownsUnlockInspection(owner))
        assertThrows(VaultFailure::class.java) {
            registry.admitNative("b".repeat(64), {}, { true }, {})
        }
        val other = Fixture()
        val foreign = other.owner()
        other.start(foreign, onTerminal = { _, _ -> })
        other.submit(foreign)
        other.drain()
        assertTrue(foreign.awaitingUnlockInspection)
        assertFalse(registry.ownsUnlockInspection(foreign))
        foreign.retire("background")
        assertFalse(foreign.awaitingUnlockInspection)
        foreign.settledFailure(CredentialOperationFailure.INACTIVE)
        owner.completed("completed")
        assertFalse(registry.ownsUnlockInspection(owner))
        assertFalse(registry.hasPrivateWork)
        assertTrue(f.work.pending.isEmpty())
        assertTrue(other.work.pending.isEmpty())
    }

    @Test fun pinCompletedUnderNotificationShadeFinishesOnceOnFirstSafeResume() {
        val f = Fixture()
        var focused = true
        val owner = f.owner(safe = { focused })
        val deliveries = mutableListOf<Boolean>()
        f.start(owner, onTerminal = { _, _ ->
            owner.finishUnlockInspection { active ->
                deliveries += active && focused
                owner.completed(if (active && focused) "completed" else "cancelled")
            }
        })
        focused = false
        assertNull(f.submit(owner))
        f.drain()
        assertEquals(listOf(CredentialOutcome.COMPLETED), f.terminals)
        owner.resume()
        assertTrue(deliveries.isEmpty())
        assertEquals(0L, owner.unlockResume)
        assertTrue(owner.awaitingUnlockInspection)
        focused = true
        owner.resume()
        owner.resume()
        f.drain()
        assertEquals(listOf(true), deliveries)
        assertEquals(1L, owner.unlockResume)
        assertEquals(1, f.backend.submitCalls)
        assertTrue(f.work.pending.isEmpty())
        owner.close()
    }

    @Test fun focusReturningBeforeTheObserverRepliesDoesNotNeedAnotherResume() {
        val f = Fixture()
        var focused = true
        val owner = f.owner(safe = { focused })
        f.start(owner, onTerminal = { _, _ -> })
        assertNull(f.submit(owner))
        f.drain()
        val started = owner.unlockResume
        focused = false
        owner.resume()
        assertEquals(started, owner.unlockResume)
        focused = true
        owner.resume()
        assertNotEquals(started, owner.unlockResume)
        owner.finishUnlockInspection { active ->
            assertTrue(active)
            owner.completed("completed")
        }
        assertTrue(f.work.pending.isEmpty())
        assertEquals(1, f.backend.submitCalls)
        owner.close()
    }

    @Test fun retiredUnlockCannotPublishAParkedInspectionOnResume() {
        for (reason in listOf("background", "lock", "detached", "revoke")) {
            val f = Fixture()
            var focused = true
            val owner = f.owner(safe = { focused })
            val deliveries = mutableListOf<Boolean>()
            f.start(owner, onTerminal = { _, _ -> })
            assertNull(f.submit(owner))
            f.drain()
            focused = false
            owner.finishUnlockInspection { active ->
                deliveries += active
                owner.completed(if (active) "completed" else "cancelled")
            }
            if (reason == "revoke") owner.revoke {} else owner.retire(reason)
            assertTrue(f.work.pending.isEmpty())
            focused = true
            owner.resume()
            assertEquals(listOf(false), deliveries)
            owner.close()
        }
    }

    @Test fun anotherSuccessfulCredentialPurposeCannotEnterUnlockInspection() {
        val f = Fixture()
        f.backend.prompt = NativeCredentialPrompt(
            CredentialPurpose.DELETE, CredentialMethod.PIN, CredentialFeedback.NONE, 0,
        )
        val owner = f.owner()
        f.start(owner, kind = CredentialKind.DELETE, purpose = CredentialPurpose.DELETE,
            onTerminal = { _, _ -> })
        f.submit(owner)
        f.drain()
        assertEquals(listOf(CredentialOutcome.COMPLETED), f.terminals)
        assertFalse(owner.awaitingUnlockInspection)
        owner.completed("completed")
    }

    @Test fun failedGrantCleanupCannotEnterUnlockInspection() {
        val f = Fixture()
        f.effects.releaseGrantResult = false
        val owner = f.owner()
        f.start(owner, onTerminal = { _, _ -> })
        f.submit(owner)
        f.drain()
        assertEquals(listOf(CredentialOutcome.CLEANUP_UNCERTAIN), f.terminals)
        assertFalse(owner.awaitingUnlockInspection)
        owner.settledFailure(CredentialOperationFailure.CLEANUP_UNCERTAIN)
    }

    @Test fun flowCompletesThroughPromptSubmitWorkEndsAndSecondFlowStarts() {
        val f = Fixture()
        val owner = f.owner()
        f.start(owner)
        assertEquals(1, f.replies.size)
        val need = f.replies.single() as CredentialOperationStep.Need
        assertEquals("unlock", need.purpose)
        assertEquals("pin", CredentialOperationProtocol.method(need.method))
        assertEquals(listOf(1), f.backend.ackRevisions)
        assertEquals(owner.ticket, f.work.pending.single())
        val submitReplies = mutableListOf<CredentialOperationStep>()
        assertNull(f.submit(owner) { submitReplies += it })
        f.drain()
        val done = submitReplies.single() as CredentialOperationStep.Done
        assertEquals("completed", done.outcome)
        assertEquals(listOf(CredentialOutcome.COMPLETED), f.terminals)
        assertEquals(1, f.effects.releasedGrants.size)
        assertTrue(f.work.pending.isEmpty())
        assertTrue(directBufferIsZero(owner, "credential"))
        assertTrue(directBufferIsZero(owner, "candidate"))
        assertEquals(0, f.cancels)
        // A second flow in the same process starts on a fresh work ticket.
        val second = f.owner("b".repeat(64))
        f.replies.clear()
        f.start(second)
        assertTrue(f.replies.single() is CredentialOperationStep.Need)
        assertEquals(2, f.backend.beginCalls)
        assertTrue(second.hasPrivateWork)
        owner.close()
    }

    @Test fun everySystemEndingCancelsRustOnceEndsWorkAndAllowsASecondFlow() {
        val reasons = listOf(
            "background" to CredentialReason.BACKGROUND,
            "lock" to CredentialReason.LOCK,
            "capture" to CredentialReason.CAPTURE,
            "selectionReplaced" to CredentialReason.SELECTION_REPLACED,
            "detached" to CredentialReason.DETACHED,
            "expired" to CredentialReason.EXPIRED,
        )
        for ((reason, expectedReason) in reasons) {
            val f = Fixture()
            val owner = f.owner()
            f.start(owner)
            assertEquals(1, f.replies.size)
            owner.retire(reason)
            f.drain()
            assertEquals(listOf(expectedReason), f.backend.cancelReasons)
            assertEquals(1, f.protects)
            assertEquals(listOf(reason), f.revocations)
            assertEquals(
                listOf(if (reason == "expired") CredentialOutcome.EXPIRED else CredentialOutcome.CANCELLED),
                f.terminals,
            )
            assertEquals(reason != "expired", owner.systemRevoked)
            assertEquals(reason, owner.retireReason)
            assertTrue(f.work.pending.isEmpty())
            assertEquals(1, f.backend.takeGrantCalls)
            val acks = f.backend.ackRevisions.toList()
            val cancels = f.backend.cancelReasons.toList()
            owner.nativeChanged()
            owner.resume()
            owner.retire(reason)
            f.drain()
            assertEquals(cancels, f.backend.cancelReasons)
            assertEquals(acks, f.backend.ackRevisions)
            assertEquals(1, f.backend.takeGrantCalls)
            // Every ending is followed by a fresh flow in the same process.
            val second = f.owner("c".repeat(64))
            f.replies.clear()
            f.start(second)
            assertTrue(f.replies.single() is CredentialOperationStep.Need)
            assertEquals(2, f.backend.beginCalls)
            owner.close()
        }
    }

    @Test fun completedBeforeRustTerminalWaitsForCancelBeforeEndingWork() {
        val f = Fixture()
        val owner = f.owner()
        var terminalCalls = 0
        f.start(owner, onTerminal = { code, grant ->
            terminalCalls++
            assertEquals(CredentialOutcome.CANCELLED, code)
            assertNull(grant)
        })
        f.replies.clear()
        owner.completed("completed", value = mapOf("k" to "v"))
        assertEquals(owner.ticket, f.work.pending.single())
        f.drain()
        assertTrue(f.work.pending.isEmpty())
        assertEquals(1, terminalCalls)
        assertEquals(listOf(CredentialReason.USER), f.backend.cancelReasons)
        assertEquals(listOf(CredentialOutcome.CANCELLED), f.terminals)
        owner.nativeChanged()
        f.drain()
        assertEquals(1, f.backend.cancelReasons.size)
        owner.close()
    }

    @Test fun refusedStorageInstallCancelsDeleteAndNeverCallsStep() {
        for (storageAvailable in listOf(false, true)) {
            val f = Fixture()
            f.backend.prompt = NativeCredentialPrompt(
                CredentialPurpose.DELETE, CredentialMethod.PIN, CredentialFeedback.NONE, 0,
            )
            val owner = f.owner()
            f.start(owner, kind = CredentialKind.DELETE, purpose = CredentialPurpose.DELETE)
            f.backend.submitBehavior = { ticket, _, _ ->
                f.backend.snap = NativeCredentialSnapshot(ticket, CredentialAction.STEP, 2, CredentialOutcome.NONE)
                LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
            }
            f.backend.stepBehavior = { ticket, _ ->
                f.backend.snap = NativeCredentialSnapshot(ticket, 0, 3, CredentialOutcome.COMPLETED)
                LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
            }
            f.effects.ensureStorageResult = storageAvailable
            f.submit(owner) {}
            f.drain()
            if (!storageAvailable) {
                assertEquals(0, f.backend.stepCalls)
                assertEquals(listOf(CredentialReason.USER), f.backend.cancelReasons)
                assertEquals(listOf(CredentialOutcome.CANCELLED), f.terminals)
            } else {
                assertEquals(1, f.backend.stepCalls)
                assertTrue(f.backend.cancelReasons.isEmpty())
                assertEquals(listOf(CredentialOutcome.COMPLETED), f.terminals)
            }
            assertTrue(f.work.pending.isEmpty())
            val cancels = f.backend.cancelReasons.toList()
            val steps = f.backend.stepCalls
            owner.nativeChanged()
            f.drain()
            assertEquals(cancels, f.backend.cancelReasons)
            assertEquals(steps, f.backend.stepCalls)
            owner.close()
        }
    }

    @Test fun deleteSecurityLogInstallRefusalCancelsBeforeStep() {
        val f = Fixture()
        val owner = f.owner()
        f.start(owner, kind = CredentialKind.DELETE, purpose = CredentialPurpose.DELETE)
        f.backend.submitBehavior = { ticket, _, _ ->
            f.backend.snap = NativeCredentialSnapshot(ticket, CredentialAction.STEP, 2, CredentialOutcome.NONE)
            LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
        }
        f.effects.ensureSecurityLogResult = false
        f.submit(owner) {}
        f.drain()
        assertEquals(1, f.effects.ensureSecurityLogCalls)
        assertEquals(0, f.backend.stepCalls)
        assertEquals(listOf(CredentialReason.USER), f.backend.cancelReasons)
        assertEquals(listOf(CredentialOutcome.CANCELLED), f.terminals)
        assertTrue(owner.removalRefused)
        assertEquals(VaultFailureCode.RETIREMENT_REFUSED,
            nativeWalletActionFailure(owner, CredentialOutcome.CANCELLED,
                VaultFailureCode.BIOMETRIC_POLICY_CHANGED_BIOMETRICS).code)
        assertTrue(f.work.pending.isEmpty())
        owner.close()
    }

    @Test fun biometricInvalidationRetiresOnlyThroughTheExplicitWorkAction() {
        val f = Fixture()
        f.backend.prompt = NativeCredentialPrompt(
            CredentialPurpose.AUTHORIZE, CredentialMethod.PIN, CredentialFeedback.NONE, 0,
        )
        val owner = f.owner()
        f.start(owner, kind = CredentialKind.ACCOUNT_REVEAL, purpose = CredentialPurpose.AUTHORIZE,
            intent = byteArrayOf(6) + ByteArray(32) { 1 }, session = ByteArray(8) { 1 },
            expectedPolicy = CredentialSigningPolicy.THEN_BIOMETRICS)
        f.backend.submitBehavior = { ticket, _, _ ->
            f.backend.snap = NativeCredentialSnapshot(ticket, CredentialAction.BIOMETRIC, 2, CredentialOutcome.NONE)
            LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
        }
        f.backend.biometricDoneBehavior = { ticket, revision, outcome, _ ->
            assertEquals(CredentialBiometric.INVALIDATED, outcome)
            f.backend.snap = NativeCredentialSnapshot(ticket, CredentialAction.RETIRE_BIOMETRIC, 3, CredentialOutcome.NONE)
            LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
        }
        f.backend.workBehavior = { NativeCredentialWork(
            VaultStatusCode.OK, CredentialWork.BIOMETRIC_RETIRE, 3, 0, ByteArray(0),
        ) }
        f.backend.workDoneBehavior = { ticket, work, status, revision, _, _ ->
            assertEquals(CredentialWork.BIOMETRIC_RETIRE, work)
            assertEquals(CredentialWorkResult.OK, status)
            assertEquals(3, revision)
            f.backend.snap = NativeCredentialSnapshot(
                ticket, 0, 4, CredentialOutcome.UNAVAILABLE_RETIRED,
            )
            LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
        }
        f.submit(owner) {}
        assertEquals(1, f.effects.biometricPrompts)
        assertEquals(0, f.effects.retireBiometricCalls)
        f.effects.biometricCallback!!(CredentialBiometric.INVALIDATED)
        assertEquals(0, f.effects.retireBiometricCalls)
        f.drain()
        assertEquals(1, f.effects.retireBiometricCalls)
        assertEquals(listOf(2 to CredentialBiometric.INVALIDATED), f.backend.biometricDoneRecords)
        assertEquals(listOf(CredentialOutcome.UNAVAILABLE_RETIRED), f.terminals)
        assertEquals(VaultFailureCode.BIOMETRIC_POLICY_CHANGED_BIOMETRICS,
            credentialFailure(CredentialOutcome.UNAVAILABLE_RETIRED).code)
        assertTrue(f.work.pending.isEmpty())
        owner.close()
    }

    @Test fun rootAndPolicyWorkUseExactRevisionAndZeroizeNativeBuffers() {
        val f = Fixture()
        val owner = f.owner()
        f.start(owner)
        f.backend.submitBehavior = { ticket, _, _ ->
            f.backend.snap = NativeCredentialSnapshot(ticket, CredentialAction.ROOT_READ, 2, CredentialOutcome.NONE)
            LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
        }
        val identity = ByteArray(17) { if (it == 0) 1 else 3 }
        f.backend.workBehavior = {
            when (f.backend.snap.action) {
                CredentialAction.ROOT_READ -> NativeCredentialWork(
                    VaultStatusCode.OK, CredentialWork.ROOT_READ, 2, 0, ByteArray(0),
                )
                CredentialAction.POLICY_READ -> NativeCredentialWork(
                    VaultStatusCode.OK, CredentialWork.POLICY_READ, 3, 0, identity.copyOf(),
                )
                else -> NativeCredentialWork(VaultStatusCode.OK, CredentialWork.NONE, f.backend.snap.revision, 0, ByteArray(0))
            }
        }
        f.backend.workDoneBehavior = { ticket, work, status, revision, bytes, _ ->
            if (work == CredentialWork.ROOT_READ) {
                assertEquals(CredentialWorkResult.OK, status)
                assertEquals(2, revision)
                assertEquals(64, bytes.size)
                assertTrue(bytes.all { it == 1.toByte() })
                f.backend.snap = NativeCredentialSnapshot(ticket, CredentialAction.POLICY_READ, 3, CredentialOutcome.NONE)
            } else {
                assertEquals(CredentialWork.POLICY_READ, work)
                assertEquals(CredentialWorkResult.OK, status)
                assertEquals(3, revision)
                assertArrayEquals(byteArrayOf(0, 1), bytes)
                f.backend.snap = NativeCredentialSnapshot(ticket, 0, 4, CredentialOutcome.COMPLETED)
            }
            LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
        }
        f.submit(owner) {}
        f.drain()
        assertEquals(1, f.effects.readRootCalls)
        assertTrue(f.effects.lastRoot!!.all { it == 0.toByte() })
        assertEquals(1, f.effects.readPolicyCalls)
        assertArrayEquals(identity, f.effects.policyIdentities.single())
        assertTrue(f.effects.lastPolicy!!.all { it == 0.toByte() })
        assertEquals(listOf(
            Triple(CredentialWork.ROOT_READ, CredentialWorkResult.OK, 2),
            Triple(CredentialWork.POLICY_READ, CredentialWorkResult.OK, 3),
        ), f.backend.workDoneRecords)
        assertEquals(listOf(CredentialOutcome.COMPLETED), f.terminals)
        assertTrue(f.work.pending.isEmpty())
        owner.close()
    }

    @Test fun staleWorkerRevisionIsRefusedWithoutReadingRoot() {
        val f = Fixture()
        val owner = f.owner()
        f.start(owner)
        f.backend.submitBehavior = { ticket, _, _ ->
            f.backend.snap = NativeCredentialSnapshot(ticket, CredentialAction.ROOT_READ, 2, CredentialOutcome.NONE)
            LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
        }
        f.backend.workBehavior = {
            // Late worker read reported an older revision.
            NativeCredentialWork(VaultStatusCode.OK, CredentialWork.ROOT_READ, 1, 0, ByteArray(0))
        }
        f.backend.workDoneBehavior = { ticket, work, status, revision, _, _ ->
            assertEquals(CredentialWork.ROOT_READ, work)
            assertEquals(CredentialWorkResult.FAILED, status)
            assertEquals(2, revision)
            f.backend.snap = NativeCredentialSnapshot(ticket, 0, 3, CredentialOutcome.STORAGE)
            LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
        }
        f.submit(owner) {}
        f.drain()
        assertEquals(0, f.effects.readRootCalls)
        assertEquals(1, f.backend.workDoneCalls)
        assertEquals(listOf(CredentialOutcome.STORAGE), f.terminals)
        assertTrue(f.work.pending.isEmpty())
        owner.close()
    }

    @Test fun changeConfirmBackKeepsTheTicketAndReissuesSetWithoutCancel() {
        val f = Fixture()
        val owner = f.owner()
        f.backend.prompt = NativeCredentialPrompt(CredentialPurpose.CONFIRM, CredentialMethod.PIN, CredentialFeedback.NONE, 0)
        f.start(owner, kind = CredentialKind.CHANGE, purpose = CredentialPurpose.CURRENT)
        f.backend.promptDoneBehavior = { ticket, reason, _ ->
            assertEquals(owner.ticket, ticket)
            assertEquals(CredentialPromptDone.BACK, reason)
            f.backend.prompt = NativeCredentialPrompt(CredentialPurpose.SET, CredentialMethod.PIN, CredentialFeedback.NONE, 0)
            f.backend.snap = NativeCredentialSnapshot(ticket, CredentialAction.PROMPT, 2, CredentialOutcome.NONE)
            LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
        }
        val steps = mutableListOf<CredentialOperationStep>()
        owner.changeBack { steps.add(it) }
        f.drain()
        assertEquals("set", (steps.single() as CredentialOperationStep.Need).purpose)
        assertTrue(f.backend.cancelReasons.isEmpty())
        assertEquals(1, f.backend.beginCalls)
        assertTrue(f.terminals.isEmpty())
    }

    @Test fun setupConfirmBackRewindsWithoutTerminalAndAdmitsTheSecondChild() {
        val f = Fixture()
        val owner = f.owner("d".repeat(64))
        f.backend.prompt = NativeCredentialPrompt(
            CredentialPurpose.SET, CredentialMethod.PIN, CredentialFeedback.NONE, 0,
        )
        var rewound = 0
        f.start(owner, kind = CredentialKind.SETUP, purpose = CredentialPurpose.SET, parent = 777L,
            rootProfile = AndroidVaultProfile.STRONGBOX, onRewind = {
                rewound++
                assertTrue(directBufferIsZero(owner, "credential"))
                assertTrue(directBufferIsZero(owner, "candidate"))
                owner.completed("cancelled", value = mapOf(
                    "version" to 1, "id" to "f".repeat(64), "status" to "rewound",
                ))
            }, onTerminal = { code, grant ->
                fail("Rewind must not deliver a terminal outcome: $code")
                grant?.fill(0)
            })
        val first = f.replies.single() as CredentialOperationStep.Need
        assertEquals("set", first.purpose)
        f.backend.submitBehavior = { ticket, _, _ ->
            f.backend.prompt = NativeCredentialPrompt(
                CredentialPurpose.CONFIRM, CredentialMethod.PIN, CredentialFeedback.NONE, 0,
            )
            f.backend.snap = NativeCredentialSnapshot(ticket, CredentialAction.PROMPT, 2, CredentialOutcome.NONE)
            LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL, wakeMs = 60_000)
        }
        val confirmReplies = mutableListOf<CredentialOperationStep>()
        assertNull(f.submit(owner, commit = true) { confirmReplies += it })
        val confirm = confirmReplies.single() as CredentialOperationStep.Need
        assertEquals("confirm", confirm.purpose)
        assertFalse(directBufferIsZero(owner, "candidate"))
        val revokeReplies = mutableListOf<CredentialOperationStep>()
        owner.revoke { revokeReplies += it }
        assertEquals(1, rewound)
        assertTrue(directBufferIsZero(owner, "credential"))
        assertTrue(directBufferIsZero(owner, "candidate"))
        assertEquals(listOf(CredentialPromptDone.BACK), f.backend.promptDoneReasons)
        assertEquals(listOf(CredentialReason.USER), f.backend.cancelReasons)
        val done = revokeReplies.single() as CredentialOperationStep.Done
        assertEquals("cancelled", done.outcome)
        val result = done.fields()["result"] as Map<*, *>
        assertEquals("rewound", (result["value"] as Map<*, *>)["status"])
        assertTrue(f.terminals.isEmpty())
        assertTrue(f.work.pending.isEmpty())
        owner.close()
        // The native setup parent starts its next revision as a fresh child.
        val second = f.owner("e".repeat(64))
        f.replies.clear()
        f.backend.prompt = NativeCredentialPrompt(
            CredentialPurpose.SET, CredentialMethod.PIN, CredentialFeedback.NONE, 0,
        )
        f.start(second, kind = CredentialKind.SETUP, purpose = CredentialPurpose.SET, parent = 777L,
            rootProfile = AndroidVaultProfile.STRONGBOX)
        assertTrue(f.replies.single() is CredentialOperationStep.Need)
        assertEquals(2, f.backend.beginCalls)
        assertTrue(second.hasPrivateWork)
    }

    @Test fun grantModesUseAndReleaseAndUnknownGrantOutcomesAreExplicit() {
        // USE completed hands the one grant to the terminal callback without releasing it.
        val use = Fixture()
        val useOwner = use.owner()
        use.start(useOwner, grantUse = NativeCredentialGrantUse.USE, onTerminal = { _, grant ->
            assertNotNull(grant)
            assertArrayEquals(ByteArray(32) { 7 }, grant)
            grant!!.fill(0)
            useOwner.completed("completed")
        })
        use.submit(useOwner) {}
        use.drain()
        assertEquals(listOf(CredentialOutcome.COMPLETED), use.terminals)
        assertTrue(use.effects.releasedGrants.isEmpty())
        assertTrue(use.work.pending.isEmpty())
        useOwner.close()

        // RELEASE completed releases once; a refused release is cleanup uncertain.
        for (released in listOf(true, false)) {
            val f = Fixture()
            f.effects.releaseGrantResult = released
            val owner = f.owner()
            f.start(owner, grantUse = NativeCredentialGrantUse.RELEASE, onTerminal = { code, grant ->
                assertNull(grant)
                assertEquals(if (released) CredentialOutcome.COMPLETED else CredentialOutcome.CLEANUP_UNCERTAIN, code)
                owner.completed(if (released) "completed" else "cancelled")
            })
            f.submit(owner) {}
            f.drain()
            assertEquals(1, f.effects.releasedGrants.size)
            assertArrayEquals(ByteArray(32) { 7 }, f.effects.releasedGrants.single())
            assertEquals(listOf(if (released) CredentialOutcome.COMPLETED else CredentialOutcome.CLEANUP_UNCERTAIN),
                f.terminals)
            assertTrue(f.work.pending.isEmpty())
            owner.close()
        }

        // NONE releases an unexpectedly returned grant and never exposes it.
        val none = Fixture()
        val noneOwner = none.owner()
        none.start(noneOwner, grantUse = NativeCredentialGrantUse.NONE, onTerminal = { code, grant ->
            assertNull(grant)
            assertEquals(CredentialOutcome.COMPLETED, code)
            noneOwner.completed("completed")
        })
        none.submit(noneOwner) {}
        none.drain()
        assertEquals(1, none.effects.releasedGrants.size)
        assertTrue(none.work.pending.isEmpty())
        noneOwner.close()
    }

    @Test fun undeliveredTakenGrantIsReleasedWhenTerminalCallbackFails() {
        val f = Fixture()
        val owner = f.owner()
        var callbackCalls = 0
        f.start(owner, grantUse = NativeCredentialGrantUse.USE, onTerminal = { _, _ ->
            callbackCalls++
            throw IllegalStateException("terminal callback refused")
        })
        f.submit(owner) {}
        f.drain()
        assertEquals(1, callbackCalls)
        assertEquals(1, f.effects.releasedGrants.size)
        assertArrayEquals(ByteArray(32) { 7 }, f.effects.releasedGrants.single())
        assertFalse(owner.hasPrivateWork)
        assertTrue(f.work.pending.isEmpty())
        owner.close()
    }

    @Test fun refusedWorkerDispatchEndsTheFlowWithCleanupAfterPrompt() {
        val f = Fixture()
        val owner = f.owner()
        var terminal = -1
        f.start(owner, onTerminal = { code, grant ->
            terminal = code
            grant?.fill(0)
            owner.settledFailure(CredentialOperationFailure.CLEANUP_UNCERTAIN)
        })
        f.effects.rejectWorker = true
        owner.retire("background")
        assertEquals(CredentialOutcome.CLEANUP_UNCERTAIN, terminal)
        assertFalse(owner.hasPrivateWork)
        assertTrue(f.work.pending.isEmpty())
        assertTrue(f.work.faulted)
        owner.close()
    }

    @Test fun refusedTerminalWorkerDispatchEndsWithCleanup() {
        val f = Fixture()
        val owner = f.owner()
        var terminal = -1
        f.start(owner, onTerminal = { code, grant ->
            terminal = code
            grant?.fill(0)
            owner.settledFailure(CredentialOperationFailure.CLEANUP_UNCERTAIN)
        })
        f.effects.rejectWorker = true
        f.submit(owner) {}
        assertEquals(CredentialOutcome.CLEANUP_UNCERTAIN, terminal)
        assertFalse(owner.hasPrivateWork)
        assertTrue(f.work.pending.isEmpty())
        assertTrue(f.work.faulted)
        owner.close()
    }

    @Test fun lifecycleWakeDispatchesCancelActionOnceAndExpires() {
        val f = Fixture()
        val owner = f.owner()
        f.start(owner)
        val ticket = owner.ticket
        f.backend.snap = NativeCredentialSnapshot(ticket, CredentialAction.CANCEL, 2, CredentialOutcome.NONE)
        owner.nativeChanged()
        f.drain()
        assertEquals(listOf(CredentialReason.EXPIRED), f.backend.cancelReasons)
        assertEquals(listOf(CredentialOutcome.EXPIRED), f.terminals)
        assertTrue(f.work.pending.isEmpty())
        owner.nativeChanged()
        f.drain()
        assertEquals(1, f.backend.cancelReasons.size)
        owner.close()
    }

    @Test fun repeatedProbeKeepsPinBufferAndWaitsForRustWake() {
        val f = Fixture()
        f.effects.now = 5_000L
        val owner = f.owner()
        f.start(owner)
        var probes = 0
        f.backend.submitBehavior = { ticket, _, _ ->
            f.backend.snap = NativeCredentialSnapshot(ticket, CredentialAction.PROBE, 2, CredentialOutcome.NONE)
            LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
        }
        f.backend.probeBehavior = { ticket, _, _, _ ->
            probes++
            if (probes == 1) {
                f.backend.snap = NativeCredentialSnapshot(
                    ticket, CredentialAction.PROBE, 3, CredentialOutcome.NONE, 35,
                )
                LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL, wakeMs = 35)
            } else {
                f.backend.snap = NativeCredentialSnapshot(ticket, 0, 4, CredentialOutcome.COMPLETED)
                LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
            }
        }
        f.submit(owner) {}
        f.drain()
        assertEquals(1, f.backend.probeCalls)
        assertEquals(listOf(6 to 0), f.backend.probeLengths)
        assertEquals(35L, f.effects.scheduledDelay)
        owner.nativeChanged(); f.drain()
        assertEquals(1, f.backend.probeCalls)
        f.effects.now = 5_035L
        f.backend.snap = f.backend.snap.copy(retryDelayMs = 0)
        f.effects.scheduledBlock!!(); f.drain()
        assertEquals(2, f.backend.probeCalls)
        assertEquals(listOf(6 to 0, 6 to 0), f.backend.probeLengths)
        assertEquals(listOf(CredentialOutcome.COMPLETED), f.terminals)
        assertEquals(1, f.effects.wakeCalls)
        assertTrue(f.work.pending.isEmpty())
        owner.close()
    }

    @Test fun repeatedCounterWriteWaitsForRustWakeWithoutTightLoop() {
        val f = Fixture()
        f.effects.now = 5_000L
        val owner = f.owner()
        f.start(owner)
        f.backend.submitBehavior = { ticket, _, _ ->
            f.backend.snap = NativeCredentialSnapshot(ticket, CredentialAction.STEP, 2, CredentialOutcome.NONE)
            LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
        }
        f.backend.stepBehavior = { ticket, _ ->
            if (f.backend.stepCalls == 1) {
                f.backend.snap = NativeCredentialSnapshot(
                    ticket, CredentialAction.STEP, 3, CredentialOutcome.NONE, 10,
                )
                LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL, wakeMs = 10)
            } else {
                f.backend.snap = NativeCredentialSnapshot(ticket, 0, 4, CredentialOutcome.COMPLETED)
                LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
            }
        }
        f.submit(owner) {}
        f.drain()
        assertEquals(1, f.backend.stepCalls)
        assertEquals(10L, f.effects.scheduledDelay)
        owner.nativeChanged(); f.drain()
        assertEquals(1, f.backend.stepCalls)
        f.effects.now = 5_009L
        owner.nativeChanged(); f.drain()
        assertEquals(1, f.backend.stepCalls)
        f.effects.now = 5_010L
        f.backend.snap = f.backend.snap.copy(retryDelayMs = 0)
        f.effects.scheduledBlock!!(); f.drain()
        assertEquals(2, f.backend.stepCalls)
        assertEquals(listOf(CredentialOutcome.COMPLETED), f.terminals)
        assertEquals(1, f.effects.wakeCalls)
        assertTrue(f.work.pending.isEmpty())
        owner.close()
    }

    @Test fun dueAckStepRunsImmediatelyWithDeadlineWake() {
        val f = Fixture()
        f.effects.now = 2_000L
        val owner = f.owner()
        f.start(owner)
        f.backend.submitBehavior = { ticket, _, _ ->
            f.backend.snap = NativeCredentialSnapshot(ticket, CredentialAction.STEP, 2, CredentialOutcome.NONE)
            LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL, wakeMs = 118_000)
        }
        f.backend.stepBehavior = { ticket, _ ->
            if (f.backend.stepCalls == 1) {
                f.backend.snap = NativeCredentialSnapshot(ticket, CredentialAction.STEP, 3, CredentialOutcome.NONE)
                LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL, wakeMs = 118_000)
            } else {
                f.backend.snap = NativeCredentialSnapshot(ticket, 0, 4, CredentialOutcome.COMPLETED)
                LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
            }
        }
        f.submit(owner) {}
        f.drain()
        assertEquals(2, f.backend.stepCalls)
        assertNull(f.effects.scheduledBlock)
        assertEquals(listOf(CredentialOutcome.COMPLETED), f.terminals)
        assertTrue(f.work.pending.isEmpty())
        owner.close()
    }

    @Test fun heldAckRetrySurvivesEngineDetachAndAllowsSecondFlow() {
        val scheduler = RelayScheduler()
        val effects = RelayEffects(scheduler)
        val backend = RelayBackend()
        val workEffects = PrivateWorkEffects { TestPrivateWork() }
        fun registry(): CredentialOperationRegistry = CredentialOperationRegistry(
            workEffects, { true }, {}, { _, _ -> },
            { it(CredentialOperationReply.Attached) },
            { CredentialOperationReply.Privacy(AppPrivacyReadyStatus.UNSAFE) },
            effects, backend,
        )
        val firstRegistry = registry()
        val operation = "a".repeat(64)
        val needs = mutableListOf<CredentialOperationStep>()
        val terminals = mutableListOf<Int>()
        val owner = firstRegistry.admitNative(operation, { needs += it }, { true }, {})
        owner.start(NativeCredentialRequest(
            operation = operation, kind = CredentialKind.UNLOCK, purpose = CredentialPurpose.UNLOCK,
            parent = 0, method = WalletCredentialMethod.PIN, grantUse = NativeCredentialGrantUse.RELEASE,
            onTerminal = { code, grant ->
                grant?.fill(0)
                terminals += code
                if (credentialCompleted(code)) owner.completed("completed")
                else owner.settledFailure(CredentialOperationFailure.UNAVAILABLE)
            },
        ))
        val token = (needs.single() as CredentialOperationStep.Need).fields()["token"] as ByteArray
        backend.submitBehavior = { ticket, _, _ ->
            backend.snap = NativeCredentialSnapshot(ticket, CredentialAction.STEP, 2, CredentialOutcome.NONE)
            LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL, wakeMs = 118_000)
        }
        backend.stepBehavior = { ticket, _ ->
            if (backend.stepCalls == 1) {
                backend.snap = NativeCredentialSnapshot(
                    ticket, CredentialAction.STEP, 3, CredentialOutcome.NONE, 10,
                )
                LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL, wakeMs = 10)
            } else {
                backend.snap = NativeCredentialSnapshot(ticket, 0, 4, CredentialOutcome.COMPLETED)
                LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
            }
        }
        backend.cancelBehavior = { _, _, _ ->
            // ACK in flight keeps the pending STEP action; the wake timer must run it.
            LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL, wakeMs = 10)
        }
        owner.submit(CredentialOperationCommand.Submit(
            operation, token, WalletCredentialMethod.PIN,
            byteArrayOf(49, 50, 51, 52, 53, 54), null, false,
        )) { step -> if (step is CredentialOperationStep.Failed) error(step.code) }
        scheduler.drain()
        assertEquals(1, backend.stepCalls)
        assertEquals(10L, effects.scheduledDelay)
        val held = checkNotNull(effects.scheduledBlock)
        firstRegistry.engineDetached()
        effects.now = 1_010L
        effects.onWake = { backend.snap = backend.snap.copy(retryDelayMs = 0) }
        scheduler.drain()
        assertEquals(1, backend.stepCalls)
        effects.scheduledBlock = null
        effects.scheduledDelay = null
        held()
        scheduler.drain()
        assertEquals(1, effects.wakeCalls)
        assertEquals(2, backend.stepCalls)
        assertEquals(listOf(CredentialOutcome.COMPLETED), terminals)
        assertFalse(firstRegistry.hasPrivateWork)
        assertTrue(effects.scheduledBlock == null)

        val secondRegistry = registry()
        val secondNeeds = mutableListOf<CredentialOperationStep>()
        val second = secondRegistry.admitNative("b".repeat(64), { secondNeeds += it }, { true }, {})
        second.start(NativeCredentialRequest(
            operation = second.operation, kind = CredentialKind.UNLOCK,
            purpose = CredentialPurpose.UNLOCK, parent = 0,
            method = WalletCredentialMethod.PIN, grantUse = NativeCredentialGrantUse.RELEASE,
            onTerminal = { code, grant ->
                grant?.fill(0)
                if (credentialCompleted(code)) second.completed("completed")
                else second.settledFailure(CredentialOperationFailure.UNAVAILABLE)
            },
        ))
        assertTrue(secondNeeds.single() is CredentialOperationStep.Need)
        backend.cancelBehavior = null
        second.retire("detached")
        scheduler.drain()
        assertFalse(secondRegistry.hasPrivateWork)
    }

    @Test fun releasePendingOutcomeIsNotFinalUntilFlagClears() {
        val f = Fixture()
        val owner = f.owner()
        f.backend.beginBehavior = { ticket, _, _, _ ->
            f.backend.snap = NativeCredentialSnapshot(
                ticket, 0, 1, CredentialOutcome.CLEANUP_UNCERTAIN,
                flags = NativeCredentialSnapshot.FLAG_RELEASE_PENDING,
            )
            LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL, wakeMs = 120_000)
        }
        var terminal = -1
        f.start(owner, onTerminal = { code, grant ->
            terminal = code
            grant?.fill(0)
            if (code == CredentialOutcome.CANCELLED) owner.completed("cancelled")
            else owner.settledFailure(CredentialOperationFailure.CLEANUP_UNCERTAIN)
        })
        f.drain()
        assertEquals(-1, terminal)
        assertTrue(owner.hasPrivateWork)
        assertTrue(f.work.pending.isNotEmpty())
        assertFalse(f.work.faulted)
        assertTrue(f.backend.ackRevisions.isEmpty())

        f.backend.snap = NativeCredentialSnapshot(
            owner.ticket, 0, 2, CredentialOutcome.CANCELLED,
            flags = 0,
        )
        owner.nativeChanged()
        f.drain()
        assertEquals(CredentialOutcome.CANCELLED, terminal)
        assertTrue(f.work.pending.isEmpty())
        assertFalse(f.work.faulted)
        assertEquals(listOf(2), f.backend.ackRevisions)
        owner.close()

        val latched = Fixture()
        val latchedOwner = latched.owner()
        latched.backend.beginBehavior = { ticket, _, _, _ ->
            latched.backend.snap = NativeCredentialSnapshot(
                ticket, 0, 1, CredentialOutcome.CLEANUP_UNCERTAIN,
            )
            LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL, wakeMs = 120_000)
        }
        var latchedTerminal = -1
        latched.start(latchedOwner, onTerminal = { code, grant ->
            latchedTerminal = code
            grant?.fill(0)
            latchedOwner.settledFailure(CredentialOperationFailure.CLEANUP_UNCERTAIN)
        })
        latched.drain()
        assertEquals(CredentialOutcome.CLEANUP_UNCERTAIN, latchedTerminal)
        assertTrue(latched.work.pending.isEmpty())
        assertTrue(latched.work.faulted)
        latchedOwner.close()
    }

    @Test fun completedWithoutGrantMapsBackOrDeadlineDuringStep() {
        for (expired in listOf(false, true)) {
            val f = Fixture()
            val owner = f.owner()
            var terminalCode = -1
            f.start(owner, grantUse = NativeCredentialGrantUse.USE, onTerminal = { code, grant ->
                terminalCode = code
                grant?.fill(0)
                owner.settledFailure(if (code == CredentialOutcome.EXPIRED)
                    CredentialOperationFailure.EXPIRED else CredentialOperationFailure.UNAVAILABLE)
            })
            f.backend.grantRefused = true
            f.backend.submitBehavior = { ticket, _, _ ->
                f.backend.snap = NativeCredentialSnapshot(ticket, CredentialAction.STEP, 2, CredentialOutcome.NONE)
                LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
            }
            f.backend.stepBehavior = { ticket, _ ->
                f.backend.snap = NativeCredentialSnapshot(ticket, 0, 3, CredentialOutcome.COMPLETED)
                LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
            }
            f.submit(owner) {}
            if (expired) owner.retire("expired") else owner.revoke {}
            f.drain()
            assertEquals(if (expired) CredentialOutcome.EXPIRED else CredentialOutcome.CANCELLED, terminalCode)
            assertFalse(f.work.faulted)
            assertTrue(f.work.pending.isEmpty())
            owner.close()
        }
    }

    @Test fun missingReplacedSnapshotEndsExplicitlyAndDuplicateTerminalSignalsAreIdle() {
        val f = Fixture()
        val owner = f.owner()
        f.start(owner)
        f.backend.snap = NativeCredentialSnapshot(999, 0, 0, CredentialOutcome.NONE)
        owner.nativeChanged()
        f.drain()
        assertEquals(listOf(CredentialOutcome.STORAGE), f.terminals)
        assertTrue(f.work.pending.isEmpty())
        val acks = f.backend.ackRevisions.toList()
        val grants = f.backend.takeGrantCalls
        owner.nativeChanged()
        owner.resume()
        f.drain()
        assertEquals(acks, f.backend.ackRevisions)
        assertEquals(grants, f.backend.takeGrantCalls)
        // A fresh flow after the refused flow still starts.
        val second = f.owner("9".repeat(64))
        f.replies.clear()
        f.start(second)
        assertTrue(f.replies.single() is CredentialOperationStep.Need)
        owner.close()
    }

    @Test fun revokeAfterTerminalDeliveryWaitsForResultWithoutCancel() {
        val f = Fixture()
        val owner = f.owner()
        f.start(owner, onTerminal = { _, _ -> })
        val submitReplies = mutableListOf<CredentialOperationStep>()
        f.submit(owner) { submitReplies += it }
        f.drain()
        assertEquals(listOf(CredentialOutcome.COMPLETED), f.terminals)
        assertTrue(f.backend.cancelReasons.isEmpty())
        val revokeReplies = mutableListOf<CredentialOperationStep>()
        owner.revoke { revokeReplies += it }
        assertTrue(f.backend.cancelReasons.isEmpty())
        assertFalse(owner.explicitUserRevoke)
        owner.completed("completed")
        assertSame(submitReplies.single(), revokeReplies.single())
        assertTrue(submitReplies.single() is CredentialOperationStep.Done)
        assertTrue(f.work.pending.isEmpty())
        owner.close()
    }

    @Test fun unknownPromptOrUnknownBiometricOutcomeFailsClosed() {
        val badPrompt = Fixture()
        badPrompt.backend.prompt = NativeCredentialPrompt(99, CredentialMethod.PIN, CredentialFeedback.NONE, 0)
        val promptOwner = badPrompt.owner()
        badPrompt.start(promptOwner)
        badPrompt.drain()
        assertTrue(badPrompt.replies.single() is CredentialOperationStep.Failed)
        assertEquals(listOf(CredentialReason.USER), badPrompt.backend.cancelReasons)
        assertEquals(listOf(CredentialOutcome.CANCELLED), badPrompt.terminals)
        assertTrue(badPrompt.work.pending.isEmpty())
        promptOwner.close()

        val badFeedback = Fixture()
        badFeedback.backend.prompt = NativeCredentialPrompt(
            CredentialPurpose.UNLOCK, CredentialMethod.PIN, 99, 0,
        )
        val feedbackOwner = badFeedback.owner("8".repeat(64))
        badFeedback.start(feedbackOwner)
        badFeedback.drain()
        assertEquals(listOf(CredentialReason.USER), badFeedback.backend.cancelReasons)
        assertTrue(badFeedback.replies.single() is CredentialOperationStep.Failed)
        feedbackOwner.close()
    }

    @Test fun promptFeedbackCodesMapToTheirExactWireValues() {
        for ((code, wire) in listOf(
            CredentialFeedback.NONE to "none",
            CredentialFeedback.MISMATCH to "mismatch",
            CredentialFeedback.CONFIRMATION_MISMATCH to "confirmationMismatch",
            CredentialFeedback.DUPLICATE to "duplicate",
            CredentialFeedback.BIOMETRIC_CANCELLED to "biometricCancelled",
            CredentialFeedback.BIOMETRICS_UNAVAILABLE to "biometricsUnavailable",
            CredentialFeedback.BIOMETRICS_LOCKED_OUT to "biometricsLockedOut",
        )) {
            val f = Fixture()
            val owner = f.owner()
            f.backend.prompt = NativeCredentialPrompt(
                CredentialPurpose.UNLOCK, CredentialMethod.PIN, code, 0,
            )
            f.start(owner)
            val need = f.replies.single() as CredentialOperationStep.Need
            assertEquals(wire, need.fields()["feedback"])
            owner.retire("background")
            f.drain()
            owner.close()
        }
    }

    @Test fun completedRetiredOutcomeMarksOnlyOneSuccessfulDoneReceipt() {
        val f = Fixture()
        val owner = f.owner()
        val submitReplies = mutableListOf<CredentialOperationStep>()
        f.start(owner, grantUse = NativeCredentialGrantUse.RELEASE)
        f.backend.submitBehavior = { ticket, _, _ ->
            f.backend.snap = NativeCredentialSnapshot(
                ticket, 0, 2, CredentialOutcome.COMPLETED_CHANGED_RETIRED,
            )
            LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
        }
        assertNull(f.submit(owner) { submitReplies += it })
        f.drain()
        val done = submitReplies.single() as CredentialOperationStep.Done
        val result = done.fields()["result"] as Map<*, *>
        assertEquals("completed", result["outcome"])
        assertEquals(true, result["biometricEnrollmentRetired"])
        owner.close()
    }

    @Test fun unlockMethodSwitchUsesTheSamePromptTokenAndOnlyOnePrompt() {
        val f = Fixture()
        val owner = f.owner()
        f.start(owner, grantUse = NativeCredentialGrantUse.USE)
        assertNull(f.submit(owner, method = WalletCredentialMethod.PASSWORD,
            primary = "PublicFixture1!".toByteArray()))
        f.drain()
        assertEquals(1, f.replies.count { it is CredentialOperationStep.Need })
        assertEquals(listOf(CredentialOutcome.COMPLETED), f.terminals)
        assertTrue(f.effects.releasedGrants.isEmpty())
        assertTrue(f.work.pending.isEmpty())
        owner.close()
    }

    @Test fun wrongCommitOrMethodDeniesWithoutProbeAndWipesDirectBuffers() {
        val commitCase = Fixture()
        val commitOwner = commitCase.owner()
        commitCase.start(commitOwner)
        assertEquals(CredentialOperationFailure.DENIED, commitCase.submit(commitOwner, commit = true))
        commitCase.drain()
        assertEquals(0, commitCase.backend.probeCalls)
        assertEquals(listOf(CredentialReason.USER), commitCase.backend.cancelReasons)
        assertTrue(directBufferIsZero(commitOwner, "credential"))
        assertTrue(directBufferIsZero(commitOwner, "candidate"))
        assertTrue(commitCase.work.pending.isEmpty())
        commitOwner.close()

        val methodCase = Fixture()
        methodCase.backend.prompt = NativeCredentialPrompt(
            CredentialPurpose.AUTHORIZE, CredentialMethod.PIN, CredentialFeedback.NONE, 0,
        )
        val methodOwner = methodCase.owner("b".repeat(64))
        methodCase.start(methodOwner, kind = CredentialKind.ACCOUNT_REVEAL,
            purpose = CredentialPurpose.AUTHORIZE, grantUse = NativeCredentialGrantUse.NONE)
        assertEquals(CredentialOperationFailure.DENIED, methodCase.submit(methodOwner,
            method = WalletCredentialMethod.PASSWORD, primary = "PublicFixture1!".toByteArray()))
        methodCase.drain()
        assertEquals(0, methodCase.backend.probeCalls)
        assertEquals(listOf(CredentialReason.USER), methodCase.backend.cancelReasons)
        assertTrue(directBufferIsZero(methodOwner, "credential"))
        assertTrue(directBufferIsZero(methodOwner, "candidate"))
        assertTrue(methodCase.work.pending.isEmpty())
        methodOwner.close()
    }

    @Test fun successfulSystemPromptWaitsForActiveBeforeAuthorizationOrInspection() {
        for (kind in listOf(CredentialKind.ACCOUNT_REVEAL, CredentialKind.NETWORK_SWITCH, CredentialKind.UNLOCK)) {
            val f = Fixture()
            var safe = true
            val owner = f.owner(current = { safe || kind != CredentialKind.NETWORK_SWITCH }, safe = { safe })
            f.start(owner, kind = kind)
            f.backend.submitBehavior = { ticket, _, _ ->
                f.backend.snap = NativeCredentialSnapshot(ticket, CredentialAction.BIOMETRIC, 2, CredentialOutcome.NONE)
                LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
            }
            f.backend.biometricDoneBehavior = { ticket, _, _, _ ->
                f.backend.snap = NativeCredentialSnapshot(ticket, 0, 3, CredentialOutcome.COMPLETED)
                LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
            }
            f.submit(owner) {}
            safe = false
            f.effects.biometricCallback!!(CredentialBiometric.SUCCESS)
            f.drain()
            assertTrue(f.backend.biometricDoneRecords.isEmpty())
            safe = true
            owner.resume()
            f.drain()
            assertEquals(listOf(2 to CredentialBiometric.SUCCESS), f.backend.biometricDoneRecords)
            assertEquals(1, f.effects.biometricPrompts)
        }
    }

    @Test fun temporarilyInactiveScreenIssuesHeldPromptOnlyAfterResume() {
        val f = Fixture()
        var safe = false
        val owner = f.owner(safe = { safe })
        f.start(owner)
        assertTrue(f.replies.isEmpty())
        assertEquals(0, f.backend.promptCalls)
        assertTrue(f.backend.ackRevisions.isEmpty())
        safe = true
        owner.resume()
        assertEquals(1, f.replies.size)
        assertTrue(f.replies.single() is CredentialOperationStep.Need)
        owner.retire("background")
        f.drain()
        assertTrue(f.work.pending.isEmpty())
        owner.close()
    }

    @Test fun mismatchPromptWipesPinBuffersAndDeliversFreshChallenge() {
        val f = Fixture()
        val owner = f.owner()
        f.start(owner)
        f.backend.submitBehavior = { ticket, _, _ ->
            assertFalse(directBufferIsZero(owner, "credential"))
            f.backend.prompt = NativeCredentialPrompt(
                CredentialPurpose.UNLOCK, CredentialMethod.PIN, CredentialFeedback.MISMATCH, 0,
            )
            f.backend.snap = NativeCredentialSnapshot(ticket, CredentialAction.PROMPT, 2, CredentialOutcome.NONE)
            LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
        }
        val replies = mutableListOf<CredentialOperationStep>()
        assertNull(f.submit(owner) { replies += it })
        f.drain()
        val next = replies.single() as CredentialOperationStep.Need
        assertEquals("mismatch", next.feedback)
        assertTrue(directBufferIsZero(owner, "credential"))
        assertTrue(directBufferIsZero(owner, "candidate"))
        assertTrue(f.terminals.isEmpty())
        owner.retire("background")
        f.drain()
        assertTrue(f.work.pending.isEmpty())
        owner.close()
    }

    @Test fun unlockBiometricRetryReportsThreeDistinctFeedbacksAndReusesProof() {
        val cases = listOf(
            CredentialBiometric.CANCELLED to
                (CredentialFeedback.BIOMETRIC_CANCELLED to "biometricCancelled"),
            CredentialBiometric.UNAVAILABLE to
                (CredentialFeedback.BIOMETRICS_UNAVAILABLE to "biometricsUnavailable"),
            CredentialBiometric.LOCKED_OUT to
                (CredentialFeedback.BIOMETRICS_LOCKED_OUT to "biometricsLockedOut"),
        )
        for ((outcome, expected) in cases) {
            val f = Fixture()
            var focused = true
            val owner = f.owner(safe = { focused })
            f.start(owner)
            f.backend.submitBehavior = { ticket, _, _ ->
                f.backend.snap = NativeCredentialSnapshot(ticket, CredentialAction.BIOMETRIC, 2, CredentialOutcome.NONE)
                LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
            }
            val retries = mutableListOf<CredentialOperationStep>()
            assertNull(f.submit(owner) { retries += it })
            assertEquals(1, f.effects.biometricPrompts)
            f.backend.biometricDoneBehavior = { ticket, _, done, _ ->
                assertEquals(outcome, done)
                f.backend.prompt = NativeCredentialPrompt(
                    CredentialPurpose.UNLOCK, CredentialMethod.PIN, expected.first, 0,
                )
                f.backend.snap = NativeCredentialSnapshot(ticket, CredentialAction.PROMPT, 3, CredentialOutcome.NONE)
                LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
            }
            f.effects.biometricCallback!!(outcome)
            f.drain()
            val retry = retries.single() as CredentialOperationStep.Need
            assertEquals("unlock", retry.purpose)
            assertEquals(WalletCredentialMethod.PIN, retry.method)
            assertEquals(expected.second, retry.feedback)
            f.backend.submitBehavior = { ticket, _, _ ->
                f.backend.snap = NativeCredentialSnapshot(ticket, CredentialAction.BIOMETRIC, 4, CredentialOutcome.NONE)
                LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
            }
            val token = retry.fields()["token"] as ByteArray
            focused = outcome != CredentialBiometric.CANCELLED
            owner.retryBiometric(token) { retries += it }
            if (!focused) {
                f.drain()
                assertEquals(1, f.effects.biometricPrompts)
                assertTrue(f.terminals.isEmpty())
                focused = true
                owner.resume()
            }
            assertEquals(2, f.effects.biometricPrompts)
            assertTrue(directBufferIsZero(owner, "credential"))
            assertTrue(f.terminals.isEmpty())
            owner.retire("background")
            f.drain()
            assertTrue(f.work.pending.isEmpty())
            owner.close()
        }
    }

    @Test fun idlePromptExpirySendsExpiredRevocationEvent() {
        val f = Fixture()
        val owner = f.owner()
        f.start(owner) { code, grant ->
            grant?.fill(0)
            assertEquals(CredentialOutcome.EXPIRED, code)
            owner.settledFailure(CredentialOperationFailure.EXPIRED)
        }
        assertEquals(1, f.replies.size)
        assertTrue(f.replies.single() is CredentialOperationStep.Need)
        assertTrue(f.revocations.isEmpty())

        // Simulate Rust's 300s deadline wake while Flutter is idle on the prompt.
        f.backend.snap = NativeCredentialSnapshot(owner.ticket, CredentialAction.CANCEL, 2, CredentialOutcome.NONE)
        f.backend.cancelBehavior = { ticket, reason, _ ->
            assertEquals(CredentialReason.EXPIRED, reason)
            f.backend.snap = NativeCredentialSnapshot(ticket, 0, 3, CredentialOutcome.EXPIRED)
            LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
        }
        owner.nativeChanged()
        f.drain()

        assertEquals(listOf(CredentialOutcome.EXPIRED), f.terminals)
        assertEquals(listOf("expired"), f.revocations)
        assertTrue(f.work.pending.isEmpty())
        owner.close()
    }

    @Test fun lockAndBackgroundWipeBuffersBeforeCancelCompletes() {
        for ((reason, expected) in listOf(
            "lock" to CredentialReason.LOCK,
            "background" to CredentialReason.BACKGROUND,
        )) {
            val f = Fixture()
            val owner = f.owner()
            f.start(owner)
            f.backend.submitBehavior = { ticket, _, _ ->
                f.backend.snap = NativeCredentialSnapshot(ticket, 0, 2, CredentialOutcome.NONE)
                LifecycleResult()
            }
            assertNull(f.submit(owner) {})
            assertFalse(directBufferIsZero(owner, "credential"))
            owner.retire(reason)
            assertTrue(directBufferIsZero(owner, "credential"))
            assertTrue(directBufferIsZero(owner, "candidate"))
            f.drain()
            assertEquals(listOf(expected), f.backend.cancelReasons)
            assertEquals(listOf(CredentialOutcome.CANCELLED), f.terminals)
            assertTrue(f.work.pending.isEmpty())
            owner.close()
        }
    }

    private fun directBufferIsZero(owner: NativeCredentialOperation, name: String): Boolean {
        val secret = NativeCredentialOperation::class.java.getDeclaredField(name)
            .apply { isAccessible = true }.get(owner)
        val buffer = secret.javaClass.getDeclaredField("buffer")
            .apply { isAccessible = true }.get(secret) as ByteBuffer
        val copy = buffer.duplicate()
        val bytes = ByteArray(copy.remaining()).also(copy::get)
        return bytes.all { it == 0.toByte() }
    }

    @Test fun outcomeMappingIsExhaustiveAndNeverGuessesSuccess() {
        for (code in listOf(
            CredentialOutcome.COMPLETED, CredentialOutcome.COMPLETED_CHANGED,
            CredentialOutcome.COMPLETED_RETIRED, CredentialOutcome.COMPLETED_CHANGED_RETIRED,
        )) assertTrue(credentialCompleted(code))
        assertFalse(credentialCompleted(CredentialOutcome.CANCELLED))
        assertFalse(credentialCompleted(CredentialOutcome.UNAVAILABLE_RETIRED))
        assertTrue(credentialBiometricRetired(CredentialOutcome.COMPLETED_RETIRED))
        assertTrue(credentialBiometricRetired(CredentialOutcome.COMPLETED_CHANGED_RETIRED))
        assertFalse(credentialBiometricRetired(CredentialOutcome.COMPLETED))
        assertEquals(VaultFailureCode.CANCELLED, credentialFailure(CredentialOutcome.CANCELLED).code)
        assertTrue(credentialFailure(CredentialOutcome.CANCELLED, cancelledByUser = true).cancelledByUser)
        assertEquals(VaultFailureCode.CANCELLED, credentialFailure(CredentialOutcome.ABSENT).code)
        assertEquals(VaultFailureCode.STORAGE, credentialFailure(CredentialOutcome.STORAGE).code)
        assertEquals(VaultFailureCode.STORAGE, credentialFailure(CredentialOutcome.CLEANUP_UNCERTAIN).code)
        assertEquals(VaultFailureCode.EXPIRED, credentialFailure(CredentialOutcome.EXPIRED).code)
        assertEquals(VaultFailureCode.BUSY, credentialFailure(CredentialOutcome.BUSY).code)
        assertEquals(VaultFailureCode.INACTIVE, credentialFailure(CredentialOutcome.INACTIVE).code)
        assertEquals(VaultFailureCode.DENIED, credentialFailure(CredentialOutcome.DENIED).code)
        assertEquals(VaultFailureCode.DENIED, credentialFailure(CredentialOutcome.CONSUMED).code)
        assertEquals(VaultFailureCode.UNAVAILABLE, credentialFailure(CredentialOutcome.UNAVAILABLE).code)
        assertEquals(VaultFailureCode.BIOMETRIC_POLICY_CHANGED_BIOMETRICS,
            credentialFailure(CredentialOutcome.UNAVAILABLE_RETIRED).code)
        assertEquals(VaultFailureCode.BIOMETRIC_POLICY_CHANGED_FINGERPRINT,
            credentialFailure(CredentialOutcome.UNAVAILABLE_RETIRED,
                policyChangedFailureCode = VaultFailureCode.BIOMETRIC_POLICY_CHANGED_FINGERPRINT).code)
        assertEquals(VaultFailureCode.INVALID_INPUT, credentialFailure(CredentialOutcome.INVALID_REQUEST).code)
        assertEquals(VaultFailureCode.INVALID_INPUT, credentialFailure(CredentialOutcome.INVALID_LEASE).code)
        assertEquals(VaultFailureCode.CUSTODY_MISSING, credentialFailure(CredentialOutcome.CUSTODY_MISSING).code)
        assertEquals(VaultFailureCode.CUSTODY_CORRUPT, credentialFailure(CredentialOutcome.CUSTODY_CORRUPT).code)
        assertEquals(VaultFailureCode.STORAGE, credentialFailure(CredentialOutcome.NONE).code)
    }

    @Test fun invalidRequestIsNotACustodyFailure() {
        val f = Fixture()
        f.backend.beginBehavior = { _, _, _, _ ->
            LifecycleResult(status = VaultStatusCode.INVALID_INPUT, reply = CredentialOutcome.INVALID_REQUEST)
        }
        f.start(f.owner())
        assertEquals(listOf(CredentialOutcome.INVALID_REQUEST), f.terminals)
    }

    @Test fun failedBeginCannotCompleteRetiredUnlock() {
        for (status in listOf(VaultStatusCode.INTERNAL, VaultStatusCode.INVALID_INPUT)) {
            val f = Fixture()
            f.backend.beginBehavior = { _, _, _, _ -> LifecycleResult(status = status, reply = 3) }
            f.start(f.owner())
            assertEquals(listOf(CredentialOutcome.STORAGE), f.terminals)
            assertEquals(status, f.effects.applied.single().status)
        }
    }

    @Test fun rootReadMapsCustodyCorruptAndMissingToTypedWorkResultsWhileStorageStaysFailed() {
        val cases = listOf(
            Triple(
                VaultFailure(VaultFailureCode.CUSTODY_CORRUPT),
                CredentialWorkResult.UNREADABLE,
                CredentialOutcome.CUSTODY_CORRUPT,
            ),
            Triple(
                VaultFailure(VaultFailureCode.CUSTODY_MISSING),
                CredentialWorkResult.LOST,
                CredentialOutcome.CUSTODY_MISSING,
            ),
            Triple(
                VaultFailure(VaultFailureCode.STORAGE),
                CredentialWorkResult.FAILED,
                CredentialOutcome.STORAGE,
            ),
        )
        for ((failure, expectedWorkStatus, expectedOutcome) in cases) {
            val f = Fixture()
            val owner = f.owner()
            f.effects.readRootFailure = failure
            f.start(owner)
            f.backend.submitBehavior = { ticket, _, _ ->
                f.backend.snap = NativeCredentialSnapshot(
                    ticket, CredentialAction.ROOT_READ, 2, CredentialOutcome.NONE,
                )
                LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
            }
            f.backend.workBehavior = {
                NativeCredentialWork(VaultStatusCode.OK, CredentialWork.ROOT_READ, 2, 0, ByteArray(0))
            }
            f.backend.workDoneBehavior = { ticket, work, status, revision, bytes, _ ->
                assertEquals(CredentialWork.ROOT_READ, work)
                assertEquals(expectedWorkStatus, status)
                assertEquals(2, revision)
                assertEquals(0, bytes.size)
                f.backend.snap = NativeCredentialSnapshot(ticket, 0, 3, expectedOutcome)
                LifecycleResult(dirtyOwners = DirtyOwner.CREDENTIAL)
            }
            f.submit(owner) {}
            f.drain()
            assertEquals(1, f.effects.readRootCalls)
            assertEquals(listOf(expectedOutcome), f.terminals)
            owner.settledFailure(
                when (expectedOutcome) {
                    CredentialOutcome.CUSTODY_CORRUPT -> CredentialOperationFailure.CUSTODY_CORRUPT
                    CredentialOutcome.CUSTODY_MISSING -> CredentialOperationFailure.CUSTODY_MISSING
                    else -> CredentialOperationFailure.CLEANUP_UNCERTAIN
                }
            )
            assertTrue(f.work.pending.isEmpty())
            assertEquals(
                expectedOutcome == CredentialOutcome.STORAGE,
                f.work.faulted,
            )
            owner.close()
        }
    }
}
