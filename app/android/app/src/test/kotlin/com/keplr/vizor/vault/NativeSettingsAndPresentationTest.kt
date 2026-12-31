package com.keplr.vizor.vault

import android.hardware.biometrics.BiometricPrompt
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Scripted tests using exact Rust-shaped replies (fixed 40/32-byte snapshots,
 * retry_delay_ms, RELEASE_PENDING, revisions, and outcomes). Covers:
 * enable, disable (including S9 removalPromptFailure), wrong PIN, prompt cancel,
 * Lock and background in each phase (including late enable bind retirement),
 * two settings changes in a row, rename twice, rename then background (CHANGED),
 * appearance apply==1/0, and retirement result mapping.
 */
class NativeSettingsAndPresentationTest {
    @Test fun recoveryOwnerFaultsSurviveMissingTicketsAndLateCleanReceipts() {
        for ((storage, uncertain, absent) in listOf(
            Triple(PassphraseAccountOutcome.STORAGE, PassphraseAccountOutcome.CLEANUP_UNCERTAIN, PassphraseAccountOutcome.ABSENT),
            Triple(AdditionOutcome.STORAGE, AdditionOutcome.CLEANUP_UNCERTAIN, AdditionOutcome.ABSENT),
        )) {
            var latched = 0
            fun owner() = RustOwnerRelay<Unit>(storage, uncertain, { latched++ }, {})
            val ack = owner()
            ack.apply(LifecycleResult.lost)
            ack.observeReceipt(1, 0, absent, absent)
            assertEquals(storage, ack.terminal(absent))
            assertEquals(1, latched)
            for (outcome in listOf(storage, uncertain, null, 0)) {
                val snapshot = owner()
                snapshot.observeReceipt(1, 0, outcome, absent)
                assertTrue(snapshot.storageFault)
            }
            val clean = owner()
            clean.observeReceipt(1, 0, absent, absent)
            assertFalse(clean.storageFault)
        }
    }

    @Test fun retirementLaunchNeverEncodesAnAbsentSuccess() {
        var status: Any? = null
        var failure: String? = null
        val result = object : io.flutter.plugin.common.MethodChannel.Result {
            override fun success(result: Any?) { status = (result as Map<*, *>)["status"] }
            override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) { failure = errorCode }
            override fun notImplemented() = error("unexpected")
        }
        result.retirementLaunchFailure("id", VaultFailureCode.BUSY)
        assertEquals("vault_busy", failure)
        assertEquals(null, status)
        result.retirementLaunchFailure("id", VaultFailureCode.RETIREMENT_REFUSED)
        assertEquals("refused", status)
    }

    private class FakeEffects : NativeCredentialEffects {
        var clockMs = 1_000_000L
        var currentFacts = AdmissionFact.FOREGROUND or AdmissionFact.DEVICE_SAFE
        val pendingMain = ArrayDeque<() -> Unit>()
        val pendingWorkers = ArrayDeque<() -> Unit>()
        val scheduled = ArrayDeque<Pair<Long, () -> Unit>>()
        var wakeCount = 0
        var retireCalls = 0
        var lastPolicyWrite: ByteArray? = null
        var nextPolicyRead = byteArrayOf(0, SettingsPolicy.CREDENTIAL.toByte())
        var nextRoot = ByteArray(103) { 0x11 }
        var nextBiometric: Int = SettingsBiometric.SUCCESS
        var biometricCallback: ((Int) -> Unit)? = null
        var delayBiometric = false

        override fun now(): Long = clockMs
        override fun facts(): Int = currentFacts
        override fun clock(): ByteArray = ByteArray(24) { 1 }
        override fun main(block: () -> Unit) { pendingMain.addLast(block) }
        override fun schedule(delayMs: Long, block: () -> Unit): AutoCloseable {
            val item = delayMs to block
            scheduled.addLast(item)
            return AutoCloseable { scheduled.remove(item) }
        }
        override fun wake() { wakeCount++ }
        override fun worker(block: () -> Unit) { pendingWorkers.addLast(block) }
        var onApply: (LifecycleResult) -> Unit = {}
        override fun apply(result: LifecycleResult) { onApply(result) }
        override fun ensureStorage(): Boolean = true
        override fun releaseGrant(token: ByteArray): Boolean = true
        override fun readRoot(profile: AndroidVaultProfile?): ByteArray = nextRoot.copyOf()
        override fun readPolicy(identity: ByteArray): ByteArray = nextPolicyRead.copyOf()
        override fun selectedSession(): ByteArray = ByteArray(8) { 2 }
        override fun presentBiometric(completed: (Int) -> Unit): AutoCloseable? {
            if (delayBiometric) {
                biometricCallback = completed
                return AutoCloseable { biometricCallback = null }
            }
            completed(nextBiometric)
            return null
        }
        override fun retireBiometric(): Boolean {
            retireCalls++
            return true
        }
        override fun ensureSecurityLog(): Boolean = true
        override fun removeEnrollment(identity: ByteArray): Boolean = true

        fun drain() {
            var guard = 0
            while ((pendingWorkers.isNotEmpty() || pendingMain.isNotEmpty()) && guard++ < 100) {
                while (pendingWorkers.isNotEmpty()) pendingWorkers.removeFirst().invoke()
                while (pendingMain.isNotEmpty()) pendingMain.removeFirst().invoke()
            }
        }

        fun fireNextTimer() {
            val (delay, task) = scheduled.removeFirst()
            clockMs += delay
            task()
            drain()
        }
    }

    private class FakeSettingsBackend : NativeSettingsBackend {
        val snaps = ArrayDeque<NativeSettingsSnapshot>()
        val actionsAcked = mutableListOf<Int>()
        val workReported = mutableListOf<Pair<Int, Int>>()
        var lastBiometricOutcome = -1
        var probeLengths = mutableListOf<Int>()
        var cancelReasons = mutableListOf<Int>()
        var stepCalls = 0
        var lastPrompt = NativeSettingsPrompt(CredentialMethod.PIN, SettingsFeedback.NONE, 0L)
        var currentWork = NativeSlotWork(VaultStatusCode.OK, SettingsWork.POLICY_READ, 1, ByteArray(17) { 1 })
        var lastSnap = NativeSettingsSnapshot(0, 0, 0, 0, 0, 0, 0, 0L)
        var tokenBytes = ByteArray(32) { 0x55 }

        fun enqueue(vararg list: NativeSettingsSnapshot) {
            snaps.addAll(list)
        }

        private fun ok(wakeMs: Long = 119_000L) = LifecycleResult(status = VaultStatusCode.OK, wakeMs = wakeMs)

        override fun begin(ticket: Long, operation: Int, target: Int, session: ByteArray, nowMs: Long, facts: Int, clock: ByteArray): LifecycleResult = ok()
        override fun snapshot(ticket: Long): NativeSettingsSnapshot {
            if (snaps.isNotEmpty()) lastSnap = snaps.removeFirst()
            return lastSnap
        }
        override fun prompt(ticket: Long): NativeSettingsPrompt = lastPrompt
        var workQueue = ArrayDeque<NativeSlotWork>()
        override fun work(ticket: Long): NativeSlotWork =
            if (workQueue.isNotEmpty()) workQueue.removeFirst() else currentWork
        override fun token(ticket: Long): ByteArray = tokenBytes.copyOf()
        var submitted: ByteArray? = null
        override fun submit(ticket: Long, token: ByteArray, nowMs: Long): LifecycleResult {
            assertTrue(token.contentEquals(tokenBytes))
            submitted = token
            return ok()
        }
        override fun probe(ticket: Long, credential: ByteBuffer, credentialLength: Int, nowMs: Long): LifecycleResult {
            probeLengths.add(credentialLength)
            return ok()
        }
        override fun workDone(ticket: Long, work: Int, status: Int, revision: Int, bytes: ByteArray, nowMs: Long): LifecycleResult {
            workReported.add(work to status)
            return ok()
        }
        override fun biometricDone(ticket: Long, revision: Int, outcome: Int, nowMs: Long): LifecycleResult {
            lastBiometricOutcome = outcome
            return ok()
        }
        override fun step(ticket: Long, nowMs: Long): LifecycleResult {
            stepCalls++
            return ok()
        }
        override fun cancel(ticket: Long, reason: Int, nowMs: Long): LifecycleResult {
            cancelReasons.add(reason)
            return ok()
        }
        override fun ackAction(ticket: Long, revision: Int, nowMs: Long): LifecycleResult {
            actionsAcked.add(revision)
            return ok()
        }
    }

    private class FakePresentationBackend : NativePresentationWriteBackend {
        val snaps = ArrayDeque<NativePresentationWriteSnapshot>()
        val acks = mutableListOf<Int>()
        var stepCalls = 0
        var cancelReasons = mutableListOf<Int>()
        var lastSnap = NativePresentationWriteSnapshot(0, 0, 0, 0, 0, 0L)
        var currentWork = NativeSlotWork(VaultStatusCode.OK, PresentationWriteWork.ROOT_READ, 1, ByteArray(17) { 1 })

        fun enqueue(vararg list: NativePresentationWriteSnapshot) {
            snaps.addAll(list)
        }

        private fun ok(wakeMs: Long = 119_000L) = LifecycleResult(status = VaultStatusCode.OK, wakeMs = wakeMs)

        var beginResult = ok()
        override fun begin(ticket: Long, session: ByteArray, name: ByteArray, avatar: Int, nowMs: Long, facts: Int, clock: ByteArray): LifecycleResult = beginResult
        override fun snapshot(ticket: Long): NativePresentationWriteSnapshot {
            if (snaps.isNotEmpty()) lastSnap = snaps.removeFirst()
            return lastSnap
        }
        override fun work(ticket: Long): NativeSlotWork = currentWork
        override fun workDone(ticket: Long, work: Int, status: Int, revision: Int, bytes: ByteArray, nowMs: Long): LifecycleResult = ok()
        override fun step(ticket: Long, nowMs: Long): LifecycleResult {
            stepCalls++
            return ok()
        }
        override fun cancel(ticket: Long, reason: Int, nowMs: Long): LifecycleResult {
            cancelReasons.add(reason)
            return ok()
        }
        override fun ackAction(ticket: Long, revision: Int, nowMs: Long): LifecycleResult {
            acks.add(revision)
            return ok()
        }
    }

    private fun opId(tag: Int): String = "%064x".format(tag)

    private fun fakeWork(ticket: Long): PrivateWorkEffects = PrivateWorkEffects {
        object : PrivateWork {
            override val faulted: Boolean = false
            override fun begin(): Long? = ticket
            override fun phase(ticket: Long, phase: PrivateWorkPhase): Boolean = true
            override fun retirement(ticket: Long): PrivateWorkRetirement = PrivateWorkRetirement.LIVE
            override fun retained(ticket: Long, facts: Int): Boolean = true
            override fun end(ticket: Long) = Unit
            override fun fault() = Unit
        }
    }

    private inner class SettingsChannel : MethodChannel.Result, NativeSettingsEffects {
        val effects = FakeEffects()
        val backend = FakeSettingsBackend()
        val starts = mutableListOf<Map<*, *>>()
        val events = mutableListOf<Pair<String, String>>()
        var onRevoked: (String) -> Unit = {}
        val registry = CredentialOperationRegistry(
            fakeWork(17), { true }, {}, { id, reason -> events += id to reason; onRevoked(id) },
            {}, { error("unexpected privacy request") }, effects,
        )

        fun start(id: String, prompt: Boolean = true) {
            val admission = CredentialOperationAdmission(id, registry, this)
            val op = admission.admitSettings { work, native, current, settled, reply, finished ->
                NativeSettingsOperation(
                    work, id, reply, current, { true }, {}, finished, {}, settled, native, this, backend,
                ) { outcome ->
                    when (outcome) {
                        SettingsOutcome.COMPLETED -> admission.success(mapOf("version" to 1, "status" to "configured"))
                        SettingsOutcome.CANCELLED -> admission.success(mapOf("version" to 1, "status" to "cancelled"))
                        SettingsOutcome.EXPIRED -> admission.error("vault_expired", null, null)
                        else -> error("unexpected settings outcome")
                    }
                }
            }
            if (prompt) backend.enqueue(NativeSettingsSnapshot(17, SettingsOperation.POLICY,
                SettingsAction.CREDENTIAL_PROMPT, 0, 1, SettingsOutcome.NONE))
            else terminal(SettingsOutcome.EXPIRED)
            op.start(SettingsOperation.POLICY, SettingsPolicy.THEN_BIOMETRICS, ByteArray(8) { 2 })
        }

        fun terminal(outcome: Int) = backend.enqueue(NativeSettingsSnapshot(17, SettingsOperation.POLICY, 0, 0, 2, outcome))

        fun command(command: CredentialOperationCommand): CredentialOperationStep {
            val replies = mutableListOf<CredentialOperationReply>()
            registry.receive(command) { replies += it }
            effects.drain()
            return (replies.single() as CredentialOperationReply.Step).step
        }

        fun revoke(id: String) = command(CredentialOperationCommand.Revoke(id))
        override fun success(result: Any?) { starts += result as Map<*, *> }
        override fun error(code: String, message: String?, details: Any?) = error(code)
        override fun notImplemented() = error("unexpected method")
        override fun writePolicy(identity: ByteArray, target: Int) = error("unexpected write")
        override fun bindBiometric(identity: ByteArray) = error("unexpected bind")
        override fun retireBiometric(identity: ByteArray) = error("unexpected retirement")
        override fun presentSettingsBiometric(operation: Int, identity: ByteArray, completed: (Int) -> Unit) =
            error("unexpected biometric prompt")
    }

    @Test fun idleSettingsExpiryNotifiesOnceAndReplaysAfterSlotCleanup() {
        val f = SettingsChannel()
        val id = opId(1)
        f.start(id)
        f.terminal(SettingsOutcome.EXPIRED)
        repeat(2) { f.registry.slotChanged(DirtyOwner.SETTINGS) }
        assertFalse(f.registry.hasPrivateWork)
        assertEquals("needCredential", f.starts.single()["next"])
        assertEquals(listOf(id to "expired"), f.events)
        repeat(2) { assertEquals(CredentialOperationFailure.EXPIRED, (f.revoke(id) as CredentialOperationStep.Failed).code) }
        assertTrue(f.backend.cancelReasons.isEmpty())
    }

    @Test fun idleSettingsCancellationCanBeQueriedImmediatelyFromTheEvent() {
        val f = SettingsChannel()
        val id = opId(1)
        f.onRevoked = { assertEquals("cancelled", (f.revoke(it) as CredentialOperationStep.Done).outcome) }
        f.start(id)
        f.terminal(SettingsOutcome.CANCELLED)
        f.registry.slotChanged(DirtyOwner.SETTINGS)
        assertEquals(listOf(id to "user"), f.events)
        assertTrue(f.backend.cancelReasons.isEmpty())
    }

    @Test fun settingsExpiryBeforePromptOrDuringSubmitRepliesWithoutRevocation() {
        val id = opId(1)
        val initial = SettingsChannel()
        initial.start(id, prompt = false)
        assertEquals("expired", initial.starts.single()["code"])
        assertTrue(initial.events.isEmpty())

        val f = SettingsChannel()
        f.start(id)
        f.terminal(SettingsOutcome.EXPIRED)
        val reply = f.command(CredentialOperationCommand.Submit(id, f.backend.tokenBytes.copyOf(),
            WalletCredentialMethod.PIN, ByteArray(6) { 49 }, null, false))
        assertEquals(CredentialOperationFailure.EXPIRED, (reply as CredentialOperationStep.Failed).code)
        assertEquals(1, f.starts.size)
        assertTrue(f.events.isEmpty())
    }

    @Test fun settingsCancelAndCompletionDoNotNotify() {
        val id = opId(1)
        val cancel = SettingsChannel()
        cancel.start(id)
        cancel.terminal(SettingsOutcome.CANCELLED)
        assertEquals("cancelled", (cancel.revoke(id) as CredentialOperationStep.Done).outcome)
        assertEquals(listOf(SettingsReason.USER), cancel.backend.cancelReasons)
        assertEquals(1, cancel.starts.size)
        assertTrue(cancel.events.isEmpty())

        val complete = SettingsChannel()
        complete.start(id)
        complete.terminal(SettingsOutcome.COMPLETED)
        complete.registry.slotChanged(DirtyOwner.SETTINGS)
        assertEquals("completed", (complete.revoke(id) as CredentialOperationStep.Done).outcome)
        assertEquals(1, complete.starts.size)
        assertTrue(complete.events.isEmpty())
    }

    @Test fun settingsReceiptsAreBoundedAndClearedOnDetach() {
        val f = SettingsChannel()
        for (i in 1..9) f.start(opId(i), prompt = false)
        fun query(i: Int) = (f.revoke(opId(i)) as CredentialOperationStep.Failed).code
        assertEquals(CredentialOperationFailure.STALE_OPERATION, query(1))
        assertEquals(CredentialOperationFailure.EXPIRED, query(2))
        assertEquals(CredentialOperationFailure.EXPIRED, query(9))
        f.registry.engineDetached()
        assertEquals(CredentialOperationFailure.STALE_OPERATION, query(9))
    }

    @Test
    fun settingsEnableRunsPolicyReadBiometricBindPolicyWriteAndCompletes() {
        val effects = FakeEffects()
        val backend = FakeSettingsBackend()
        val policyWrites = mutableListOf<Int>()
        var bindCalls = 0
        var terminal: Int? = null
        val settingsEffects = object : NativeSettingsEffects {
            override fun writePolicy(identity: ByteArray, target: Int): Boolean {
                policyWrites.add(target)
                return true
            }
            override fun bindBiometric(identity: ByteArray): Int {
                bindCalls++
                return SettingsWorkResult.OK
            }
            override fun retireBiometric(identity: ByteArray): Boolean = effects.retireBiometric()
            override fun presentSettingsBiometric(operation: Int, identity: ByteArray, completed: (Int) -> Unit): AutoCloseable? {
                completed(SettingsBiometric.SUCCESS)
                return null
            }
        }
        backend.workQueue.addAll(listOf(
            NativeSlotWork(VaultStatusCode.OK, SettingsWork.POLICY_READ, 1, ByteArray(17) { 1 }),
            NativeSlotWork(VaultStatusCode.OK, SettingsWork.BIOMETRIC_BIND, 3, ByteArray(17) { 1 }),
        ))
        backend.enqueue(
            NativeSettingsSnapshot(10, SettingsOperation.ENABLE, SettingsAction.POLICY_READ, 0, 1, SettingsOutcome.NONE, 0, 0L),
            NativeSettingsSnapshot(10, SettingsOperation.ENABLE, SettingsAction.BIOMETRIC_PROMPT, 0, 2, SettingsOutcome.NONE, 0, 0L),
            NativeSettingsSnapshot(10, SettingsOperation.ENABLE, SettingsAction.BIOMETRIC_BIND, 0, 3, SettingsOutcome.NONE, 0, 0L),
            NativeSettingsSnapshot(10, SettingsOperation.ENABLE, 0, 0, 4, SettingsOutcome.COMPLETED, 0, 0L),
        )
        val op = NativeSettingsOperation(
            workEffects = fakeWork(10),
            operationId = opId(1),
            initialReply = {},
            current = { true },
            safe = { true },
            protect = {},
            settingsFinished = { _, _ -> },
            cancelParent = {},
            settled = {},
            effects = effects,
            settingsEffects = settingsEffects,
            backend = backend,
            onTerminal = { terminal = it },
        )
        op.start(SettingsOperation.ENABLE, 0, ByteArray(8) { 2 })
        effects.drain()
        assertEquals(1, bindCalls)
        assertEquals(SettingsOutcome.COMPLETED, terminal)
        assertTrue(backend.actionsAcked.contains(4))
    }

    @Test fun policyRetryWaitsForFocusAndPresentsTheLiveRevisionOnce() {
        val effects = FakeEffects()
        val backend = FakeSettingsBackend()
        var focused = true
        var prompts = 0
        var terminal: Int? = null
        val steps = mutableListOf<CredentialOperationStep>()
        val settings = object : NativeSettingsEffects {
            override fun writePolicy(identity: ByteArray, target: Int) = error("unexpected write")
            override fun bindBiometric(identity: ByteArray) = error("unexpected bind")
            override fun retireBiometric(identity: ByteArray) = error("unexpected retirement")
            override fun presentSettingsBiometric(operation: Int, identity: ByteArray, completed: (Int) -> Unit): AutoCloseable? {
                assertTrue(focused)
                prompts++
                return effects.presentBiometric(completed)
            }
        }
        fun snap(action: Int, revision: Int, outcome: Int = SettingsOutcome.NONE) =
            NativeSettingsSnapshot(17, SettingsOperation.POLICY, action, 0, revision, outcome)
        backend.lastPrompt = NativeSettingsPrompt(CredentialMethod.PIN, CredentialFeedback.BIOMETRIC_CANCELLED, 0L)
        backend.enqueue(snap(SettingsAction.CREDENTIAL_PROMPT, 1))
        val op = NativeSettingsOperation(
            workEffects = fakeWork(17), operationId = opId(17), initialReply = { steps.add(it) },
            current = { true }, safe = { focused }, protect = {}, settingsFinished = { _, _ -> },
            cancelParent = {}, settled = {}, effects = effects, settingsEffects = settings,
            backend = backend, onTerminal = { terminal = it },
        )
        op.start(SettingsOperation.POLICY, SettingsPolicy.THEN_BIOMETRICS, ByteArray(8) { 2 })
        val need = steps.single() as CredentialOperationStep.Need
        assertEquals("biometricCancelled", need.feedback)
        val token = need.fields()["token"] as ByteArray
        backend.enqueue(snap(SettingsAction.BIOMETRIC_PROMPT, 2))
        focused = false
        op.retryBiometric(token) { steps.add(it) }
        token.fill(0)
        op.resume()
        effects.drain()
        assertEquals(0, prompts)
        assertTrue(backend.cancelReasons.isEmpty())
        assertEquals(listOf(1), backend.actionsAcked)
        assertEquals(1, steps.size)

        effects.delayBiometric = true
        focused = true
        repeat(2) { op.resume() }
        assertEquals(1, prompts)
        backend.enqueue(snap(0, 3, SettingsOutcome.COMPLETED))
        checkNotNull(effects.biometricCallback)(SettingsBiometric.SUCCESS)
        effects.drain()
        assertEquals(SettingsOutcome.COMPLETED, terminal)
        assertEquals(2, steps.size)
        assertEquals("completed", (steps.last() as CredentialOperationStep.Done).outcome)
        assertTrue(backend.probeLengths.isEmpty() && backend.cancelReasons.isEmpty())
    }

    @Test fun disableFallsBackToPinAfterUnfocusedBiometricLockout() {
        val effects = FakeEffects()
        val backend = FakeSettingsBackend()
        var focused = true
        var finishPrompt: ((Int) -> Unit)? = null
        val steps = mutableListOf<CredentialOperationStep>()
        val settings = object : NativeSettingsEffects {
            override fun writePolicy(identity: ByteArray, target: Int) = true
            override fun bindBiometric(identity: ByteArray) = SettingsWorkResult.OK
            override fun retireBiometric(identity: ByteArray) = true
            override fun presentSettingsBiometric(operation: Int, identity: ByteArray, completed: (Int) -> Unit): AutoCloseable {
                finishPrompt = completed
                return AutoCloseable {}
            }
        }
        fun snap(action: Int, revision: Int, outcome: Int = SettingsOutcome.NONE) =
            NativeSettingsSnapshot(17, SettingsOperation.DISABLE, action, 0, revision, outcome, 0, 0L)
        backend.enqueue(snap(SettingsAction.BIOMETRIC_PROMPT, 1), snap(SettingsAction.CREDENTIAL_PROMPT, 2))
        val op = NativeSettingsOperation(
            workEffects = fakeWork(17), operationId = opId(17), initialReply = { steps.add(it) },
            current = { true }, safe = { focused }, protect = {}, settingsFinished = { _, _ -> },
            cancelParent = {}, settled = {}, effects = effects, settingsEffects = settings,
            backend = backend, onTerminal = { assertEquals(SettingsOutcome.COMPLETED, it) },
        )
        op.start(SettingsOperation.DISABLE, 0, ByteArray(8) { 2 })
        effects.drain()
        focused = false
        checkNotNull(finishPrompt)(SettingsBiometric.LOCKOUT)
        effects.drain()
        assertEquals(SettingsBiometric.LOCKOUT, backend.lastBiometricOutcome)
        assertTrue(steps.isEmpty() && backend.cancelReasons.isEmpty() && backend.actionsAcked.isEmpty())
        focused = true
        op.resume()
        effects.drain()
        val need = steps.single() as CredentialOperationStep.Need
        assertEquals(listOf(2), backend.actionsAcked)
        backend.enqueue(snap(SettingsAction.PROBE, 3), snap(0, 4, SettingsOutcome.COMPLETED))
        op.submit(CredentialOperationCommand.Submit(opId(17), need.fields()["token"] as ByteArray,
            WalletCredentialMethod.PIN, ByteArray(6) { 49 }, null, false)) { steps.add(it) }
        effects.drain()
        assertEquals(listOf(6), backend.probeLengths)
        assertEquals("completed", (steps.last() as CredentialOperationStep.Done).outcome)
    }

    @Test
    fun settingsDisableMapsTimeoutAndUnableToProcessToNonFallbackCancelled() {
        assertEquals(
            SettingsBiometric.CANCELLED,
            AndroidVaultBiometrics.settingsRemovalOutcome(BiometricPrompt.BIOMETRIC_ERROR_TIMEOUT),
        )
        assertEquals(
            SettingsBiometric.CANCELLED,
            AndroidVaultBiometrics.settingsRemovalOutcome(BiometricPrompt.BIOMETRIC_ERROR_UNABLE_TO_PROCESS),
        )
        assertEquals(
            SettingsBiometric.UNAVAILABLE,
            AndroidVaultBiometrics.settingsRemovalOutcome(BiometricPrompt.BIOMETRIC_ERROR_HW_UNAVAILABLE),
        )
        assertEquals(
            SettingsBiometric.LOCKOUT,
            AndroidVaultBiometrics.settingsRemovalOutcome(BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT),
        )
    }

    @Test
    fun releasePendingOutcomeDoesNotFinishUntilClearedAndRetryDelayHolds() {
        val effects = FakeEffects()
        val backend = FakeSettingsBackend()
        var terminal: Int? = null
        val settingsEffects = object : NativeSettingsEffects {
            override fun writePolicy(identity: ByteArray, target: Int): Boolean = true
            override fun bindBiometric(identity: ByteArray): Int = SettingsWorkResult.OK
            override fun retireBiometric(identity: ByteArray): Boolean = true
            override fun presentSettingsBiometric(operation: Int, identity: ByteArray, completed: (Int) -> Unit): AutoCloseable? = null
        }
        backend.enqueue(
            NativeSettingsSnapshot(
                11, SettingsOperation.POLICY, 0, SettingsPolicy.THEN_BIOMETRICS,
                1, SettingsOutcome.CANCELLED, SettingsFlag.RELEASE_PENDING, 10L,
            ),
            NativeSettingsSnapshot(
                11, SettingsOperation.POLICY, 0, SettingsPolicy.THEN_BIOMETRICS,
                2, SettingsOutcome.CLEANUP_UNCERTAIN, 0, 0L,
            ),
        )
        val op = NativeSettingsOperation(
            workEffects = fakeWork(11),
            operationId = opId(2),
            initialReply = {},
            current = { true },
            safe = { true },
            protect = {},
            settingsFinished = { _, _ -> },
            cancelParent = {},
            settled = {},
            effects = effects,
            settingsEffects = settingsEffects,
            backend = backend,
            onTerminal = { terminal = it },
        )
        op.start(SettingsOperation.POLICY, SettingsPolicy.THEN_BIOMETRICS, ByteArray(8) { 2 })
        effects.drain()
        assertEquals(null, terminal)
        assertEquals(1, effects.scheduled.size)
        effects.fireNextTimer()
        op.nativeChanged()
        effects.drain()
        assertEquals(SettingsOutcome.CLEANUP_UNCERTAIN, terminal)
    }

    @Test
    fun lateEnableBindAfterLockTurnsIntoBiometricRetireBeforeCancel() {
        val effects = FakeEffects()
        val backend = FakeSettingsBackend()
        var retired = 0
        var terminal: Int? = null
        val settingsEffects = object : NativeSettingsEffects {
            override fun writePolicy(identity: ByteArray, target: Int): Boolean = true
            override fun bindBiometric(identity: ByteArray): Int = SettingsWorkResult.OK
            override fun retireBiometric(identity: ByteArray): Boolean {
                retired++
                return true
            }
            override fun presentSettingsBiometric(operation: Int, identity: ByteArray, completed: (Int) -> Unit): AutoCloseable? = null
        }
        backend.workQueue.addAll(listOf(
            NativeSlotWork(VaultStatusCode.OK, SettingsWork.BIOMETRIC_BIND, 1, ByteArray(17) { 1 }),
            NativeSlotWork(VaultStatusCode.OK, SettingsWork.BIOMETRIC_RETIRE, 2, ByteArray(17) { 1 }),
        ))
        backend.enqueue(
            NativeSettingsSnapshot(12, SettingsOperation.ENABLE, SettingsAction.BIOMETRIC_BIND, 0, 1, SettingsOutcome.NONE, 0, 0L),
            NativeSettingsSnapshot(12, SettingsOperation.ENABLE, SettingsAction.RETIRE_ENROLLMENT, 0, 2, SettingsOutcome.NONE, 0, 0L),
            NativeSettingsSnapshot(12, SettingsOperation.ENABLE, 0, 0, 3, SettingsOutcome.CANCELLED, 0, 0L),
        )
        val op = NativeSettingsOperation(
            workEffects = fakeWork(12),
            operationId = opId(3),
            initialReply = {},
            current = { true },
            safe = { true },
            protect = {},
            settingsFinished = { _, _ -> },
            cancelParent = {},
            settled = {},
            effects = effects,
            settingsEffects = settingsEffects,
            backend = backend,
            onTerminal = { terminal = it },
        )
        op.start(SettingsOperation.ENABLE, 0, ByteArray(8) { 2 })
        op.retire("lock")
        effects.drain()
        assertEquals(1, retired)
        assertEquals(SettingsOutcome.CANCELLED, terminal)
    }

    @Test
    fun stepCommitThenAckRunsImmediatelyEvenWithLongWakeMs() {
        val effects = FakeEffects()
        val backend = FakePresentationBackend()
        var terminal: Int? = null
        backend.enqueue(
            NativePresentationWriteSnapshot(20, PresentationWriteAction.STEP, 1, PresentationWriteOutcome.NONE, 0, 0L),
            NativePresentationWriteSnapshot(20, PresentationWriteAction.STEP, 2, PresentationWriteOutcome.NONE, 0, 0L),
            NativePresentationWriteSnapshot(20, 0, 3, PresentationWriteOutcome.COMPLETED, 0, 0L),
        )
        val op = NativePresentationWriteOperation(
            workEffects = fakeWork(20),
            effects = effects,
            backend = backend,
            onTerminal = { terminal = it },
        )
        op.start(ByteArray(8) { 2 }, "Alice".toByteArray(), 1)
        effects.drain()
        assertEquals(2, backend.stepCalls)
        assertEquals(0, effects.scheduled.size)
        assertEquals(PresentationWriteOutcome.COMPLETED, terminal)
    }

    @Test
    fun renameThenBackgroundWithChangedOutcomeIsDurableSuccessForUser() {
        val effects = FakeEffects()
        val backend = FakePresentationBackend()
        var terminal: Int? = null
        backend.enqueue(
            NativePresentationWriteSnapshot(21, PresentationWriteAction.STEP, 1, PresentationWriteOutcome.NONE, 0, 0L),
            NativePresentationWriteSnapshot(21, 0, 2, PresentationWriteOutcome.CHANGED, 0, 0L),
        )
        val op = NativePresentationWriteOperation(
            workEffects = fakeWork(21),
            effects = effects,
            backend = backend,
            onTerminal = { terminal = it },
        )
        op.start(ByteArray(8) { 2 }, "Bob".toByteArray(), 2)
        op.cancel(PresentationWriteReason.BACKGROUND)
        effects.drain()
        assertEquals(PresentationWriteOutcome.CHANGED, terminal)
        assertFalse(presentationWriteIsFailure(terminal!!))
    }

    @Test
    fun retirementMappingMapsDurableDeleteAndUncertainCleanly() {
        assertEquals("removed", retirementOutcomeName(RetirementOutcome.REMOVED))
        assertEquals("cancelled", retirementOutcomeName(RetirementOutcome.CANCELLED))
        assertEquals("absent", retirementOutcomeName(RetirementOutcome.ABSENT))
        assertTrue(retirementOutcomeIsError(RetirementOutcome.CLEANUP_UNCERTAIN))
        assertFalse(retirementOutcomeIsError(RetirementOutcome.REMOVED))
    }

    @Test
    fun wrongPinKeepsProbeBufferDuringRepeatAndClearsOnRetryPrompt() {
        val effects = FakeEffects()
        val backend = FakeSettingsBackend()
        val steps = mutableListOf<CredentialOperationStep>()
        var terminal: Int? = null
        val settingsEffects = object : NativeSettingsEffects {
            override fun writePolicy(identity: ByteArray, target: Int): Boolean = true
            override fun bindBiometric(identity: ByteArray): Int = SettingsWorkResult.OK
            override fun retireBiometric(identity: ByteArray): Boolean = true
            override fun presentSettingsBiometric(operation: Int, identity: ByteArray, completed: (Int) -> Unit): AutoCloseable? = null
        }
        backend.lastPrompt = NativeSettingsPrompt(CredentialMethod.PIN, SettingsFeedback.NONE, 0L)
        backend.workQueue.addAll(listOf(
            NativeSlotWork(VaultStatusCode.OK, SettingsWork.ROOT_READ, 2, ByteArray(0)),
        ))
        backend.enqueue(
            NativeSettingsSnapshot(13, SettingsOperation.POLICY, SettingsAction.CREDENTIAL_PROMPT, SettingsPolicy.THEN_BIOMETRICS, 1, SettingsOutcome.NONE, 0, 0L),
            NativeSettingsSnapshot(13, SettingsOperation.POLICY, SettingsAction.CREDENTIAL_PROMPT, SettingsPolicy.THEN_BIOMETRICS, 1, SettingsOutcome.NONE, 0, 0L),
            NativeSettingsSnapshot(13, SettingsOperation.POLICY, SettingsAction.ROOT_READ, SettingsPolicy.THEN_BIOMETRICS, 2, SettingsOutcome.NONE, 0, 0L),
            NativeSettingsSnapshot(13, SettingsOperation.POLICY, SettingsAction.PROBE, SettingsPolicy.THEN_BIOMETRICS, 3, SettingsOutcome.NONE, 0, 0L),
            // Repeated PROBE (same action, next rev) keeps credential buffer alive.
            NativeSettingsSnapshot(13, SettingsOperation.POLICY, SettingsAction.PROBE, SettingsPolicy.THEN_BIOMETRICS, 4, SettingsOutcome.NONE, 0, 0L),
            // After leaving PROBE to retry CREDENTIAL_PROMPT, buffer is wiped.
            NativeSettingsSnapshot(13, SettingsOperation.POLICY, SettingsAction.CREDENTIAL_PROMPT, SettingsPolicy.THEN_BIOMETRICS, 5, SettingsOutcome.NONE, 0, 0L),
            NativeSettingsSnapshot(13, SettingsOperation.POLICY, 0, SettingsPolicy.THEN_BIOMETRICS, 6, SettingsOutcome.CANCELLED, 0, 0L),
        )
        var focused = false
        val op = NativeSettingsOperation(
            workEffects = fakeWork(13),
            operationId = opId(4),
            initialReply = { steps.add(it) },
            current = { true },
            safe = { focused },
            protect = {},
            settingsFinished = { _, _ -> },
            cancelParent = {},
            settled = {},
            effects = effects,
            settingsEffects = settingsEffects,
            backend = backend,
            onTerminal = { terminal = it },
        )
        op.start(SettingsOperation.POLICY, SettingsPolicy.THEN_BIOMETRICS, ByteArray(8) { 2 })
        effects.drain()
        assertTrue(steps.isEmpty())
        assertTrue(backend.cancelReasons.isEmpty())
        focused = true
        op.resume()
        effects.drain()
        assertEquals(1, steps.size)
        val need = steps.removeAt(0) as CredentialOperationStep.Need
        val tok = need.fields()["token"] as ByteArray
        backend.lastPrompt = NativeSettingsPrompt(CredentialMethod.PIN, SettingsFeedback.MISMATCH, 0L)
        op.submit(CredentialOperationCommand.Submit(opId(4), tok, WalletCredentialMethod.PIN, "123456".toByteArray(), null, false)) {
            steps.add(it)
        }
        effects.drain()
        assertTrue(checkNotNull(backend.submitted).all { it == 0.toByte() })
        assertEquals(listOf(6, 6), backend.probeLengths)
        val retry = steps.last() as CredentialOperationStep.Need
        assertEquals("mismatch", retry.feedback)
        op.revoke { steps.add(it) }
        effects.drain()
        assertEquals(SettingsOutcome.CANCELLED, terminal)
        assertEquals("cancelled", (steps.last() as CredentialOperationStep.Done).outcome)
    }

    @Test
    fun twoSettingsChangesAndTwoRenamesInARowBothComplete() {
        val effects = FakeEffects()
        val settingsBackend = FakeSettingsBackend()
        val settingsEffects = object : NativeSettingsEffects {
            override fun writePolicy(identity: ByteArray, target: Int): Boolean = true
            override fun bindBiometric(identity: ByteArray): Int = SettingsWorkResult.OK
            override fun retireBiometric(identity: ByteArray): Boolean = true
            override fun presentSettingsBiometric(operation: Int, identity: ByteArray, completed: (Int) -> Unit): AutoCloseable? {
                completed(SettingsBiometric.CANCELLED)
                return null
            }
        }
        val outcomes = mutableListOf<Int>()
        for (i in 0..1) {
            val t = 30L + i
            settingsBackend.enqueue(
                NativeSettingsSnapshot(t, SettingsOperation.ENABLE, SettingsAction.BIOMETRIC_PROMPT, 0, 1, SettingsOutcome.NONE, 0, 0L),
                NativeSettingsSnapshot(t, SettingsOperation.ENABLE, 0, 0, 2, SettingsOutcome.CANCELLED, 0, 0L),
            )
            val op = NativeSettingsOperation(
                workEffects = fakeWork(t),
                operationId = opId(10 + i),
                initialReply = {},
                current = { true },
                safe = { true },
                protect = {},
                settingsFinished = { _, _ -> },
                cancelParent = {},
                settled = {},
                effects = effects,
                settingsEffects = settingsEffects,
                backend = settingsBackend,
                onTerminal = { outcomes.add(it) },
            )
            op.start(SettingsOperation.ENABLE, 0, ByteArray(8) { 2 })
            effects.drain()
        }
        assertEquals(listOf(SettingsOutcome.CANCELLED, SettingsOutcome.CANCELLED), outcomes)

        val presBackend = FakePresentationBackend()
        val presOutcomes = mutableListOf<Int>()
        for (i in 0..1) {
            val t = 40L + i
            presBackend.enqueue(
                NativePresentationWriteSnapshot(t, PresentationWriteAction.STEP, 1, PresentationWriteOutcome.NONE, 0, 0L),
                NativePresentationWriteSnapshot(t, 0, 2, PresentationWriteOutcome.COMPLETED, 0, 0L),
            )
            val op = NativePresentationWriteOperation(
                workEffects = fakeWork(t),
                effects = effects,
                backend = presBackend,
                onTerminal = { presOutcomes.add(it) },
            )
            op.start(ByteArray(8) { 2 }, "Name$i".toByteArray(), i)
            effects.drain()
        }
        assertEquals(listOf(PresentationWriteOutcome.COMPLETED, PresentationWriteOutcome.COMPLETED), presOutcomes)
        assertEquals(2, presBackend.stepCalls)
    }

    @Test
    fun unfocusedPromptCancelsOnlyWhenOperationIsNoLongerCurrent() {
        var current = true
        val effects = FakeEffects()
        val backend = FakeSettingsBackend()
        var terminal: Int? = null
        val settingsEffects = object : NativeSettingsEffects {
            override fun writePolicy(identity: ByteArray, target: Int): Boolean = true
            override fun bindBiometric(identity: ByteArray): Int = SettingsWorkResult.OK
            override fun retireBiometric(identity: ByteArray): Boolean = true
            override fun presentSettingsBiometric(operation: Int, identity: ByteArray, completed: (Int) -> Unit): AutoCloseable? = null
        }
        backend.enqueue(
            NativeSettingsSnapshot(14, SettingsOperation.ENABLE, SettingsAction.BIOMETRIC_PROMPT, 0, 1, SettingsOutcome.NONE, 0, 0L),
        )
        val op = NativeSettingsOperation(
            workEffects = fakeWork(14),
            operationId = opId(20),
            initialReply = {},
            current = { current },
            safe = { false },
            protect = {},
            settingsFinished = { _, _ -> },
            cancelParent = {},
            settled = {},
            effects = effects,
            settingsEffects = settingsEffects,
            backend = backend,
            onTerminal = { terminal = it },
        )
        op.start(SettingsOperation.ENABLE, 0, ByteArray(8) { 2 })
        effects.drain()
        assertTrue(backend.cancelReasons.isEmpty())
        assertEquals(null, terminal)
        current = false
        op.resume()
        backend.enqueue(
            NativeSettingsSnapshot(14, SettingsOperation.ENABLE, 0, 0, 2, SettingsOutcome.CANCELLED, 0, 0L),
        )
        effects.drain()
        assertEquals(listOf(SettingsReason.BACKGROUND), backend.cancelReasons)
        assertEquals(SettingsOutcome.CANCELLED, terminal)
    }

    @Test
    fun credentialChangedDuringTerminalAckReReadsSnapshotBeforeFinishing() {
        val effects = FakeEffects()
        val backend = FakePresentationBackend()
        var terminal: Int? = null
        var snapshotReads = 0
        val op = NativePresentationWriteOperation(
            workEffects = fakeWork(15),
            effects = effects,
            backend = object : NativePresentationWriteBackend by backend {
                override fun snapshot(ticket: Long): NativePresentationWriteSnapshot {
                    snapshotReads++
                    return backend.snapshot(ticket)
                }
                override fun ackAction(ticket: Long, revision: Int, nowMs: Long): LifecycleResult =
                    LifecycleResult(dirtyOwners = DirtyOwner.SETTINGS, status = VaultStatusCode.OK)
            },
            onTerminal = { terminal = it },
        )
        effects.onApply = { result ->
            if ((result.dirtyOwners and DirtyOwner.SETTINGS) != 0) op.nativeChanged()
        }
        backend.enqueue(
            NativePresentationWriteSnapshot(15, 0, 1, PresentationWriteOutcome.CANCELLED, 0, 0L),
            NativePresentationWriteSnapshot(15, 0, 2, PresentationWriteOutcome.CLEANUP_UNCERTAIN, 0, 0L),
        )
        op.start(ByteArray(8) { 2 }, "Name".toByteArray(), 0)
        effects.drain()
        assertEquals(2, snapshotReads)
        assertEquals(PresentationWriteOutcome.CLEANUP_UNCERTAIN, terminal)
    }

    @Test fun genuineInvalidPresentationRequestIsNotStorage() {
        val backend = FakePresentationBackend()
        backend.beginResult = LifecycleResult(status = VaultStatusCode.INVALID_INPUT, reply = PresentationWriteOutcome.INVALID_REQUEST)
        var terminal: Int? = null
        val op = NativePresentationWriteOperation(workEffects = fakeWork(15), effects = FakeEffects(),
            backend = backend, onTerminal = { terminal = it })
        op.start(ByteArray(8), ByteArray(0), 0)
        assertEquals(PresentationWriteOutcome.INVALID_REQUEST, terminal)
    }

    @Test fun refusedBeginDoesNotReadAnotherTicketOrReportStorage() {
        val backend = FakePresentationBackend()
        backend.beginResult = LifecycleResult(reply = PresentationWriteOutcome.BUSY)
        var terminal: Int? = null
        val op = NativePresentationWriteOperation(workEffects = fakeWork(15), effects = FakeEffects(),
            backend = backend, onTerminal = { terminal = it })
        op.start(ByteArray(8), ByteArray(0), 0)
        assertEquals(PresentationWriteOutcome.BUSY, terminal)
    }
}
