package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicInteger

internal sealed interface WalletPinAuthorizationDetail {
    data object Phrase : WalletPinAuthorizationDetail
    data object Sign : WalletPinAuthorizationDetail
    data object Account : WalletPinAuthorizationDetail
    data object Network : WalletPinAuthorizationDetail
}

/** Test-only fake Rust backend for UI/transport tests of the S6a relay. */
internal class NativeCredentialTestDriver(val operation: String = "7".repeat(64)) {
    val steps = mutableListOf<CredentialOperationStep>()
    var current = true
    var cancelParent: () -> Unit = {}
    var protect: () -> Unit = {}
    val revocations = mutableListOf<String>()
    var revokedHook: (String) -> Unit = {}
    var pending = false
        private set
    var onNeed: ((CredentialOperationStep.Need) -> Unit)? = null
    var biometricRequired: ((kind: Int, purpose: Int) -> Boolean)? = null
    var biometricHandler: ((completed: (Int) -> Unit) -> AutoCloseable?)? = null
    var currentKind: Int = 0
    var currentPurpose: Int = 0
    var expectedPolicy: Int = 0
    var stagedCommit: Boolean = false
    var workerDispatch: (() -> Unit) -> Unit = { it() }
    var mainDispatch: (() -> Unit) -> Unit = { it() }
    private var awaitingBiometric = false
    private var method: WalletCredentialMethod? = null
    private var snap = NativeCredentialSnapshot(0, 0, 0, 0)
    private var prompt = NativeCredentialPrompt(CredentialPurpose.SET, CredentialMethod.PIN, 0, 0)
    private val nonce = AtomicInteger(1)
    private var grant: ByteArray? = null
    private var phase = 0
    internal val backend: NativeCredentialBackend = object : NativeCredentialBackend {
        override fun begin(ticket: Long, kind: Int, purpose: Int, parent: Long, method: Int,
            intent: ByteArray, session: ByteArray, nowMs: Long, facts: Int, expectedPolicyArg: Int,
            clock: ByteArray): LifecycleResult {
            snap = NativeCredentialSnapshot(ticket, CredentialAction.PROMPT, 1, CredentialOutcome.NONE)
            prompt = NativeCredentialPrompt(purpose, CredentialPromptMethod.of(method), 0, 0)
            currentKind = kind; currentPurpose = purpose; expectedPolicy = expectedPolicyArg
            phase = if (purpose == CredentialPurpose.CONFIRM) 1 else 0
            awaitingBiometric = false
            return LifecycleResult(effects = LifecycleEffect.CREDENTIAL_CHANGED, wakeMs = 120_000)
        }
        override fun submit(ticket: Long, token: ByteArray, nowMs: Long): LifecycleResult {
            if (snap.ticket != ticket || token.size != 32 || token.all { it == 0.toByte() })
                return LifecycleResult(reply = CredentialOutcome.STALE_OPERATION)
            var active = true
            if (currentKind == CredentialKind.SETUP && phase == 0) {
                phase = 1
                prompt = NativeCredentialPrompt(CredentialPurpose.CONFIRM, prompt.method, 0, 0)
                snap = NativeCredentialSnapshot(ticket, CredentialAction.PROMPT, snap.revision + 1, CredentialOutcome.NONE)
            } else if (biometricRequired?.invoke(currentKind, currentPurpose) == true) {
                awaitingBiometric = true
                phase = 1
                snap = NativeCredentialSnapshot(ticket, CredentialAction.BIOMETRIC, snap.revision + 1, CredentialOutcome.NONE)
            } else if (stagedCommit) {
                phase = 1
                snap = NativeCredentialSnapshot(ticket, CredentialAction.PROBE, snap.revision + 1, CredentialOutcome.NONE)
            } else {
                active = false
                phase = 2
                snap = NativeCredentialSnapshot(ticket, 0, snap.revision + 1, CredentialOutcome.COMPLETED)
            }
            return LifecycleResult(effects = LifecycleEffect.CREDENTIAL_CHANGED,
                wakeMs = if (active) 120_000 else 0)
        }
        override fun probe(ticket: Long, credential: ByteBuffer, credentialLength: Int,
            candidate: ByteBuffer, candidateLength: Int, nowMs: Long): LifecycleResult {
            if (!stagedCommit || snap.ticket != ticket || snap.action != CredentialAction.PROBE)
                return LifecycleResult(reply = CredentialOutcome.INVALID_REQUEST)
            phase = 2
            snap = NativeCredentialSnapshot(ticket, CredentialAction.STEP, snap.revision + 1, CredentialOutcome.NONE)
            return LifecycleResult(effects = LifecycleEffect.CREDENTIAL_CHANGED, wakeMs = 120_000)
        }
        override fun work(ticket: Long) = NativeCredentialWork(0, 0, 0, 0, ByteArray(0))
        override fun workDone(ticket: Long, work: Int, status: Int, revision: Int,
            bytes: ByteArray, nowMs: Long): LifecycleResult = LifecycleResult(reply = CredentialOutcome.INVALID_REQUEST)
        override fun promptDone(ticket: Long, reason: Int, nowMs: Long): LifecycleResult = cancel(ticket, CredentialReason.USER, nowMs)
        override fun biometricDone(ticket: Long, revision: Int, outcome: Int, nowMs: Long): LifecycleResult {
            if (!awaitingBiometric || snap.ticket != ticket || snap.revision != revision)
                return LifecycleResult(reply = CredentialOutcome.STALE_OPERATION)
            awaitingBiometric = false
            phase = 2
            snap = NativeCredentialSnapshot(ticket, 0, snap.revision + 1,
                if (outcome == CredentialBiometric.SUCCESS) CredentialOutcome.COMPLETED
                else when (outcome) {
                    CredentialBiometric.STORAGE, CredentialBiometric.NOT_CONFIGURED -> CredentialOutcome.STORAGE
                    CredentialBiometric.UNAVAILABLE, CredentialBiometric.LOCKED_OUT -> CredentialOutcome.UNAVAILABLE
                    CredentialBiometric.INVALIDATED -> CredentialOutcome.UNAVAILABLE_RETIRED
                    else -> CredentialOutcome.CANCELLED
                })
            return LifecycleResult(effects = LifecycleEffect.CREDENTIAL_CHANGED)
        }
        override fun step(ticket: Long, nowMs: Long): LifecycleResult {
            if (!stagedCommit || snap.ticket != ticket || snap.action != CredentialAction.STEP)
                return LifecycleResult(reply = CredentialOutcome.INVALID_REQUEST)
            snap = NativeCredentialSnapshot(ticket, 0, snap.revision + 1, CredentialOutcome.COMPLETED)
            return LifecycleResult(effects = LifecycleEffect.CREDENTIAL_CHANGED)
        }
        override fun ackAction(ticket: Long, revision: Int, nowMs: Long): LifecycleResult {
            if (snap.ticket == ticket && snap.revision == revision)
                snap = snap.copy(action = 0)
            return LifecycleResult()
        }
        override fun cancel(ticket: Long, reason: Int, nowMs: Long): LifecycleResult {
            if (snap.ticket != ticket) return LifecycleResult()
            if (snap.outcome != CredentialOutcome.NONE) return LifecycleResult()
            snap = snap.copy(action = 0, revision = snap.revision + 1,
                outcome = if (reason == CredentialReason.EXPIRED) CredentialOutcome.EXPIRED
                else CredentialOutcome.CANCELLED)
            return LifecycleResult(effects = LifecycleEffect.CREDENTIAL_CHANGED)
        }
        override fun snapshot(ticket: Long): NativeCredentialSnapshot = snap
        override fun prompt(ticket: Long): NativeCredentialPrompt = prompt
        override fun token(ticket: Long): ByteArray = ByteArray(32) { nonce.getAndIncrement().toByte() }
        override fun takeGrant(ticket: Long, nowMs: Long): Pair<Int, ByteArray?> {
            if (snap.ticket != ticket || snap.outcome == CredentialOutcome.NONE) return 2 to null
            val value = grant ?: ByteArray(32) { 7 }.also { grant = it }
            if (snap.outcome !in setOf(CredentialOutcome.COMPLETED, CredentialOutcome.COMPLETED_CHANGED,
                    CredentialOutcome.COMPLETED_RETIRED, CredentialOutcome.COMPLETED_CHANGED_RETIRED))
                return 2 to null
            grant = null
            return 0 to value.copyOf()
        }
    }
    private object CredentialPromptMethod {
        fun of(value: Int) = when (value) {
            CredentialMethod.PASSWORD -> CredentialMethod.PASSWORD
            else -> CredentialMethod.PIN
        }
    }
    internal val effects: NativeCredentialEffects = object : NativeCredentialEffects {
        override fun now() = 1_000L
        override fun facts() = AdmissionFact.FOREGROUND or AdmissionFact.DEVICE_SAFE
        override fun clock() = ByteArray(24) { 1 }
        override fun main(block: () -> Unit) = mainDispatch(block)
        override fun schedule(delayMs: Long, block: () -> Unit): AutoCloseable = AutoCloseable { }
        override fun wake() = Unit
        override fun worker(block: () -> Unit) = workerDispatch(block)
        override fun apply(result: LifecycleResult) = Unit
        override fun ensureStorage() = true
        override fun releaseGrant(token: ByteArray): Boolean { token.fill(0); return true }
        override fun readRoot(profile: AndroidVaultProfile?): ByteArray = ByteArray(64) { 1 }
        override fun readPolicy(identity: ByteArray): ByteArray = byteArrayOf(0, 1)
        override fun selectedSession(): ByteArray = ByteArray(8) { 1 }
        override fun presentBiometric(completed: (Int) -> Unit): AutoCloseable? {
            val handler = biometricHandler
            if (handler != null) return handler(completed)
            completed(CredentialBiometric.SUCCESS); return null
        }
        override fun retireBiometric() = true
        override fun ensureSecurityLog() = true
        override fun removeEnrollment(identity: ByteArray) = true
    }
    val owner: NativeCredentialOperation by lazy {
        NativeCredentialOperation(
            PrivateWorkEffects { TestPrivateWork() }, operation, ::receive, { current }, { true },
            { protect() }, { _, reason -> revocations += reason; revokedHook(reason) }, { cancelParent() }, {},
            effects, backend)
    }
    val challenge get() = steps.last { it is CredentialOperationStep.Need } as CredentialOperationStep.Need
    val fields get() = challenge.fields()

    fun choose(method: WalletCredentialMethod) { check(!pending); this.method = method }

    fun submit(primary: ByteArray? = null): CredentialOperationFailure? {
        val need = challenge
        val selected = method ?: need.method
        val input = primary ?: if (selected == WalletCredentialMethod.PIN)
            byteArrayOf(49, 50, 51, 52, 53, 54) else "PublicFixture1!".toByteArray()
        var refusal: CredentialOperationFailure? = null
        pending = true
        owner.submit(CredentialOperationCommand.Submit(operation, fields["token"] as ByteArray,
            selected, input, if (selected == WalletCredentialMethod.PASSWORD && need.purpose in setOf("set", "confirm")) input.copyOf() else null,
            need.purpose in setOf("set", "confirm"))) {
            if (it is CredentialOperationStep.Failed) refusal = it.code else receive(it)
        }
        return refusal
    }

    private fun receive(step: CredentialOperationStep) {
        pending = false
        steps += step
        if (step is CredentialOperationStep.Need) {
            method = null
            onNeed?.invoke(step)
        }
    }

    fun fail(code: VaultFailureCode, cancelledByUser: Boolean = false) {
        if (code == VaultFailureCode.CANCELLED && cancelledByUser) {
            owner.revoke {}
            return
        }
        val request = owner.currentRequest() ?: return
        val outcome = when (code) {
            VaultFailureCode.CANCELLED -> CredentialOutcome.CANCELLED
            VaultFailureCode.EXPIRED -> CredentialOutcome.EXPIRED
            VaultFailureCode.DENIED -> CredentialOutcome.DENIED
            VaultFailureCode.BUSY -> CredentialOutcome.BUSY
            VaultFailureCode.STORAGE -> CredentialOutcome.STORAGE
            else -> CredentialOutcome.UNAVAILABLE
        }
        request.onTerminal(outcome, null)
    }

    fun complete(outcome: Result<Unit>) {
        val code = (outcome.exceptionOrNull() as? VaultFailure)?.code
        val owner = owner as NativeCredentialOperation
        if (outcome.isSuccess) owner.completed("completed")
        else if (code == VaultFailureCode.CANCELLED) owner.completed("cancelled")
        else owner.settledFailure(if (code == VaultFailureCode.EXPIRED)
            CredentialOperationFailure.EXPIRED else CredentialOperationFailure.UNAVAILABLE)
    }
}
