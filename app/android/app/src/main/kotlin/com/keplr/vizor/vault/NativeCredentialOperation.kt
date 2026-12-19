package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.nio.ByteOrder

internal data class NativeCredentialSnapshot(
    val ticket: Long,
    val action: Int,
    val revision: Int,
    val outcome: Int,
) {
    companion object {
        fun decode(packet: ByteArray?): NativeCredentialSnapshot {
            if (packet == null || packet.size != 24) throw IllegalStateException("credential snapshot")
            val source = ByteBuffer.wrap(packet).order(ByteOrder.BIG_ENDIAN)
            return NativeCredentialSnapshot(source.long, source.int, source.int, source.int)
        }
    }
}

internal data class NativeCredentialPrompt(
    val purpose: Int,
    val method: Int,
    val feedback: Int,
    val delayMs: Long,
) {
    companion object {
        fun decode(packet: ByteArray?): NativeCredentialPrompt {
            if (packet == null || packet.size != 24) throw IllegalStateException("credential prompt")
            val source = ByteBuffer.wrap(packet).order(ByteOrder.BIG_ENDIAN)
            val purpose = source.int
            val method = source.int
            val feedback = source.int
            source.int
            return NativeCredentialPrompt(purpose, method, feedback, source.long)
        }
    }
}

internal class NativeCredentialWork(
    val status: Int,
    val work: Int,
    val revision: Int,
    val reserved: Int,
    val bytes: ByteArray,
) : AutoCloseable {
    override fun close() = bytes.fill(0)
}

internal interface NativeCredentialBackend {
    fun begin(ticket: Long, kind: Int, purpose: Int, parent: Long, method: Int, intent: ByteArray, session: ByteArray, nowMs: Long, facts: Int, expectedPolicy: Int, clock: ByteArray): LifecycleResult
    fun submit(ticket: Long, token: ByteArray, nowMs: Long): LifecycleResult
    fun probe(ticket: Long, credential: ByteBuffer, credentialLength: Int, candidate: ByteBuffer, candidateLength: Int, nowMs: Long): LifecycleResult
    fun work(ticket: Long): NativeCredentialWork
    fun workDone(ticket: Long, work: Int, status: Int, revision: Int, bytes: ByteArray, nowMs: Long): LifecycleResult
    fun promptDone(ticket: Long, reason: Int, nowMs: Long): LifecycleResult
    fun biometricDone(ticket: Long, revision: Int, outcome: Int, nowMs: Long): LifecycleResult
    fun step(ticket: Long, nowMs: Long): LifecycleResult
    fun ackAction(ticket: Long, revision: Int, nowMs: Long): LifecycleResult
    fun cancel(ticket: Long, reason: Int, nowMs: Long): LifecycleResult
    fun snapshot(ticket: Long): NativeCredentialSnapshot
    fun prompt(ticket: Long): NativeCredentialPrompt
    fun token(ticket: Long): ByteArray
    fun takeGrant(ticket: Long, nowMs: Long): Pair<Int, ByteArray?>
}

internal object RustCredentialNative : NativeCredentialBackend {
    private fun lifecycle(packet: ByteArray?): LifecycleResult = try {
        LifecycleResult.decode(packet)
    } finally {
        packet?.fill(0)
    }

    override fun begin(
        ticket: Long, kind: Int, purpose: Int, parent: Long, method: Int,
        intent: ByteArray, session: ByteArray, nowMs: Long, facts: Int,
        expectedPolicy: Int, clock: ByteArray,
    ): LifecycleResult = lifecycle(NativeBridge.credentialBegin(
        ticket, kind, purpose, parent, method, intent, session, nowMs, facts, expectedPolicy, clock,
    ))

    override fun submit(ticket: Long, token: ByteArray, nowMs: Long): LifecycleResult =
        lifecycle(NativeBridge.credentialSubmit(ticket, token, nowMs))

    override fun probe(
        ticket: Long, credential: ByteBuffer, credentialLength: Int,
        candidate: ByteBuffer, candidateLength: Int, nowMs: Long,
    ): LifecycleResult = lifecycle(NativeBridge.credentialProbe(
        ticket, credential, credentialLength, candidate, candidateLength, nowMs,
    ))

    override fun workDone(
        ticket: Long, work: Int, status: Int, revision: Int, bytes: ByteArray, nowMs: Long,
    ): LifecycleResult = lifecycle(NativeBridge.credentialWorkDone(
        ticket, work, status, revision, bytes, nowMs,
    ))

    override fun promptDone(ticket: Long, reason: Int, nowMs: Long): LifecycleResult =
        lifecycle(NativeBridge.credentialPromptDone(ticket, reason, nowMs))

    override fun biometricDone(ticket: Long, revision: Int, outcome: Int, nowMs: Long): LifecycleResult =
        lifecycle(NativeBridge.credentialBiometricDone(ticket, revision, outcome, nowMs))

    override fun step(ticket: Long, nowMs: Long): LifecycleResult =
        lifecycle(NativeBridge.credentialStep(ticket, nowMs))

    override fun ackAction(ticket: Long, revision: Int, nowMs: Long): LifecycleResult =
        lifecycle(NativeBridge.credentialAckAction(ticket, revision, nowMs))

    override fun cancel(ticket: Long, reason: Int, nowMs: Long): LifecycleResult =
        lifecycle(NativeBridge.credentialCancel(ticket, reason, nowMs))

    override fun snapshot(ticket: Long): NativeCredentialSnapshot {
        val packet = NativeBridge.credentialSnapshot(ticket)
        try {
            return NativeCredentialSnapshot.decode(packet)
        } finally {
            packet?.fill(0)
        }
    }

    override fun prompt(ticket: Long): NativeCredentialPrompt {
        val packet = NativeBridge.credentialPrompt(ticket)
        try {
            return NativeCredentialPrompt.decode(packet)
        } finally {
            packet?.fill(0)
        }
    }

    override fun work(ticket: Long): NativeCredentialWork {
        val packet = NativeBridge.credentialWork(ticket)
            ?: throw VaultFailure(VaultFailureCode.NATIVE)
        try {
            if (packet.size < 20) throw VaultFailure(VaultFailureCode.NATIVE)
            val source = ByteBuffer.wrap(packet).order(ByteOrder.BIG_ENDIAN)
            val status = source.int
            val work = source.int
            val revision = source.int
            val reserved = source.int
            val length = source.int
            if (length < 0 || length != source.remaining() || length > 128)
                throw VaultFailure(VaultFailureCode.NATIVE)
            val bytes = ByteArray(length).also(source::get)
            return NativeCredentialWork(status, work, revision, reserved, bytes)
        } finally {
            packet.fill(0)
        }
    }

    override fun token(ticket: Long): ByteArray {
        val packet = NativeBridge.credentialToken(ticket)
            ?: throw VaultFailure(VaultFailureCode.NATIVE)
        try {
            if (packet.size != 36) throw VaultFailure(VaultFailureCode.NATIVE)
            val source = ByteBuffer.wrap(packet).order(ByteOrder.BIG_ENDIAN)
            if (source.int != VaultStatusCode.OK) throw VaultFailure(VaultFailureCode.NATIVE)
            val token = ByteArray(32).also(source::get)
            if (token.all { it == 0.toByte() }) {
                token.fill(0); throw VaultFailure(VaultFailureCode.NATIVE)
            }
            return token
        } finally {
            packet.fill(0)
        }
    }

    override fun takeGrant(ticket: Long, nowMs: Long): Pair<Int, ByteArray?> {
        val packet = NativeBridge.credentialTakeGrant(ticket, nowMs)
            ?: throw VaultFailure(VaultFailureCode.NATIVE)
        try {
            if (packet.size != 36) throw VaultFailure(VaultFailureCode.NATIVE)
            val source = ByteBuffer.wrap(packet).order(ByteOrder.BIG_ENDIAN)
            val status = source.int
            val token = ByteArray(32).also(source::get)
            if (status != VaultStatusCode.OK || token.all { it == 0.toByte() }) {
                token.fill(0)
                return status to null
            }
            return status to token
        } finally {
            packet.fill(0)
        }
    }
}

internal interface NativeCredentialEffects {
    fun now(): Long
    fun facts(): Int
    fun clock(): ByteArray
    fun main(block: () -> Unit)
    fun worker(block: () -> Unit)
    fun apply(result: LifecycleResult)
    fun ensureStorage(): Boolean
    fun releaseGrant(token: ByteArray): Boolean
    fun readRoot(profile: AndroidVaultProfile?): ByteArray
    fun readPolicy(identity: ByteArray): ByteArray
    fun selectedSession(): ByteArray
    fun presentBiometric(completed: (Int) -> Unit): AutoCloseable?
    fun retireBiometric(): Boolean
    fun retireLog(identity: ByteArray): Boolean
    fun removeEnrollment(identity: ByteArray): Boolean
}

internal enum class NativeCredentialGrantUse { NONE, RELEASE, USE }

internal class NativeCredentialRequest(
    val operation: String,
    val kind: Int,
    val purpose: Int,
    val parent: Long,
    val method: WalletCredentialMethod,
    val intent: ByteArray = ByteArray(0),
    val session: ByteArray = ByteArray(0),
    val expectedSigningPolicy: Int = 0,
    val rootProfile: AndroidVaultProfile? = null,
    val grantUse: NativeCredentialGrantUse = NativeCredentialGrantUse.NONE,
    val onRewind: (() -> Unit)? = null,
    val onRetired: ((String) -> Unit)? = null,
    val onTerminal: (code: Int, grant: ByteArray?) -> Unit,
)

internal fun credentialCompleted(code: Int): Boolean = code in
    setOf(CredentialOutcome.COMPLETED, CredentialOutcome.COMPLETED_CHANGED,
        CredentialOutcome.COMPLETED_RETIRED, CredentialOutcome.COMPLETED_CHANGED_RETIRED)

internal fun credentialBiometricRetired(code: Int): Boolean = code in
    setOf(CredentialOutcome.COMPLETED_RETIRED, CredentialOutcome.COMPLETED_CHANGED_RETIRED)

internal fun credentialFailure(
    code: Int,
    cancelledByUser: Boolean = false,
    policyChangedFailureCode: VaultFailureCode = VaultFailureCode.BIOMETRIC_POLICY_CHANGED_BIOMETRICS,
): VaultFailure = when (code) {
    CredentialOutcome.CANCELLED -> VaultFailure(VaultFailureCode.CANCELLED, cancelledByUser = cancelledByUser)
    CredentialOutcome.ABSENT, CredentialOutcome.STALE, CredentialOutcome.STALE_OPERATION ->
        VaultFailure(VaultFailureCode.CANCELLED)
    CredentialOutcome.STORAGE, CredentialOutcome.CLEANUP_UNCERTAIN ->
        VaultFailure(VaultFailureCode.STORAGE)
    CredentialOutcome.EXPIRED -> VaultFailure(VaultFailureCode.EXPIRED)
    CredentialOutcome.BUSY -> VaultFailure(VaultFailureCode.BUSY)
    CredentialOutcome.INACTIVE -> VaultFailure(VaultFailureCode.INACTIVE)
    CredentialOutcome.DENIED, CredentialOutcome.CONSUMED -> VaultFailure(VaultFailureCode.DENIED)
    CredentialOutcome.UNAVAILABLE -> VaultFailure(VaultFailureCode.UNAVAILABLE)
    CredentialOutcome.UNAVAILABLE_RETIRED -> VaultFailure(policyChangedFailureCode)
    CredentialOutcome.INVALID_REQUEST, CredentialOutcome.INVALID_LEASE ->
        VaultFailure(VaultFailureCode.INVALID_INPUT)
    CredentialOutcome.CUSTODY_MISSING -> VaultFailure(VaultFailureCode.CUSTODY_MISSING)
    CredentialOutcome.CUSTODY_CORRUPT -> VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
    else -> VaultFailure(VaultFailureCode.STORAGE)
}

private fun credentialFailureForReply(code: Int): CredentialOperationFailure = when (code) {
    CredentialOutcome.CUSTODY_MISSING -> CredentialOperationFailure.CUSTODY_MISSING
    CredentialOutcome.CUSTODY_CORRUPT -> CredentialOperationFailure.CUSTODY_CORRUPT
    CredentialOutcome.CLEANUP_UNCERTAIN, CredentialOutcome.STORAGE ->
        CredentialOperationFailure.CLEANUP_UNCERTAIN
    CredentialOutcome.EXPIRED -> CredentialOperationFailure.EXPIRED
    CredentialOutcome.BUSY -> CredentialOperationFailure.BUSY
    CredentialOutcome.INACTIVE -> CredentialOperationFailure.INACTIVE
    CredentialOutcome.DENIED, CredentialOutcome.CONSUMED -> CredentialOperationFailure.DENIED
    CredentialOutcome.INVALID_REQUEST, CredentialOutcome.INVALID_LEASE ->
        CredentialOperationFailure.INVALID_REQUEST
    else -> CredentialOperationFailure.UNAVAILABLE
}

private fun cancelReasonCode(reason: String): Int = when (reason) {
    "user" -> CredentialReason.USER
    "background" -> CredentialReason.BACKGROUND
    "lock" -> CredentialReason.LOCK
    "expired" -> CredentialReason.EXPIRED
    "selectionReplaced" -> CredentialReason.SELECTION_REPLACED
    "detached" -> CredentialReason.DETACHED
    "capture" -> CredentialReason.CAPTURE
    else -> throw IllegalArgumentException("unknown credential reason")
}

private class DirectSecretBuffer {
    val buffer: ByteBuffer = ByteBuffer.allocateDirect(64)
    var length = 0
        private set

    fun put(bytes: ByteArray) {
        if (bytes.size > buffer.capacity()) throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        buffer.clear()
        buffer.put(bytes)
        buffer.flip()
        length = bytes.size
    }

    fun clear() {
        buffer.clear()
        while (buffer.hasRemaining()) buffer.put(0)
        buffer.clear()
        length = 0
    }
}

internal interface CredentialOperationHandle : AutoCloseable {
    val operation: String
    val hasPrivateWork: Boolean
    val completedSuccessfully: Boolean
    fun retire(reason: String, interruptCredential: Boolean = true)
    fun resume()
}

internal interface NativeCredentialFlow : CredentialOperationHandle {
    val explicitUserRevoke: Boolean
    fun start(value: NativeCredentialRequest)
    fun revoke(reply: (CredentialOperationStep) -> Unit)
    override fun close()
}

/** Rust-backed credential transport. No Kotlin token, retry, delay or deadline decision lives here. */
internal class NativeCredentialOperation(
    workEffects: PrivateWorkEffects,
    override val operation: String,
    initialReply: (CredentialOperationStep) -> Unit,
    private val current: () -> Boolean,
    private val safe: () -> Boolean,
    private val protect: () -> Unit,
    private val revoked: (String, String) -> Unit,
    private val cancelParent: () -> Unit,
    private val settled: (NativeCredentialOperation) -> Unit = {},
    private val effects: NativeCredentialEffects,
    private val backend: NativeCredentialBackend = RustCredentialNative,
) : NativeCredentialFlow {
    private var pending: ((CredentialOperationStep) -> Unit)? = initialReply
    private var cancellationReply: ((CredentialOperationStep) -> Unit)? = null
    private var terminal: CredentialOperationStep? = null
    private var ownedValue: Map<String, Any?>? = null
    private var disposed = false
    private var retiring = false
    private var request: NativeCredentialRequest? = null
    private var started = false
    private var issuedToken: ByteArray? = null
    private var dispatching = false
    private var workerBusy = false
    private var terminalScheduled = false
    private var terminalDelivered = false
    private var deferredTerminal: CredentialOperationStep? = null
    private var lastRepeatableAction = 0
    private var holdAction = 0
    private var holdUntil = 0L
    @Volatile private var deadlineAt = 0L
    private var terminalAcked = false
    private var cancelInFlight = false
    private var cancelHint: Int? = null
    override var explicitUserRevoke: Boolean = false
        private set
    internal var systemRevoked: Boolean = false
        private set
    internal var retireReason: String? = null
        private set
    private var biometricPrompt: AutoCloseable? = null
    private var biometricRevision: Int? = null
    private var nativeBiometricRetired = false
    private var cleanupFailed = false
    private var completedFact = false
    private val candidate = DirectSecretBuffer()
    private val credential = DirectSecretBuffer()

    private val work = workEffects.begin(PrivateWorkCode.CREDENTIAL) { reason ->
        retire(when (reason) {
            PrivateWorkRetirement.LOCK -> "lock"
            PrivateWorkRetirement.BACKGROUND, PrivateWorkRetirement.INACTIVE -> "background"
            else -> "selectionReplaced"
        })
    } ?: throw VaultFailure(VaultFailureCode.BUSY)

    val ticket: Long get() = work.ticket
    internal fun currentRequest(): NativeCredentialRequest? = request
    internal val terminalDeliveredNow: Boolean get() = terminalDelivered || terminal != null
    override val hasPrivateWork: Boolean get() = terminal == null && !disposed
    override val completedSuccessfully: Boolean get() = completedFact

    init {
        require(CredentialOperationProtocol.operation(operation))
    }

    override fun start(value: NativeCredentialRequest) {
        check(request == null && !started)
        if (disposed || retiring || terminal != null)
            throw VaultFailure(VaultFailureCode.CANCELLED)
        if (!current()) throw VaultFailure(VaultFailureCode.EXPIRED)
        require(value.operation == operation)
        request = value
        started = true
        val intent = value.intent.copyOf()
        var session = if (value.session.isNotEmpty()) value.session.copyOf() else ByteArray(0)
        val startedAt = effects.now()
        deadlineAt = saturatingAdd(startedAt, VaultLimits.PROTECTED_ACTION_MS)
        val result = try {
            if (session.isEmpty() && value.kind in setOf(CredentialKind.SIGNING_APPROVAL,
                    CredentialKind.ACCOUNT_REVEAL, CredentialKind.PHRASE_VIEW,
                    CredentialKind.NETWORK_SWITCH)) {
                session = effects.selectedSession()
            }
            backend.begin(
                ticket, value.kind, value.purpose, value.parent, value.method.wire.toInt(), intent, session,
                startedAt, effects.facts(), value.expectedSigningPolicy, effects.clock(),
            )
        } catch (_: Exception) {
            LifecycleResult.lost
        } finally {
            intent.fill(0)
            session.fill(0)
        }
        if (result.status != VaultStatusCode.OK && result.reply == CredentialOutcome.NONE) {
            deliverTerminal(value, CredentialOutcome.STORAGE, null)
            return
        }
        if (result.reply != CredentialOutcome.NONE) {
            deliverTerminal(value, result.reply, null)
            return
        }
        applyAndDispatch(result)
    }

    private fun applyAndDispatch(
        result: LifecycleResult,
        snapshot: NativeCredentialSnapshot? = null,
    ) {
        holdAction = 0
        if (result.status == VaultStatusCode.OK && result.wakeMs > 0 &&
            (lastRepeatableAction == CredentialAction.PROBE ||
                lastRepeatableAction == CredentialAction.STEP)) {
            val current = snapshot ?: try { backend.snapshot(ticket) } catch (_: Exception) { null }
            if (current != null && current.ticket == ticket &&
                current.outcome == CredentialOutcome.NONE &&
                current.action == lastRepeatableAction) {
                holdAction = lastRepeatableAction
                holdUntil = saturatingAdd(effects.now(), result.wakeMs)
            }
        }
        effects.apply(result)
        if (holdAction != 0 && effects.now() < holdUntil) return
        holdAction = 0
        dispatch()
    }

    private fun saturatingAdd(base: Long, delta: Long): Long =
        if (delta <= 0 || base > Long.MAX_VALUE - delta) Long.MAX_VALUE else base + delta

    fun submit(command: CredentialOperationCommand.Submit, reply: (CredentialOperationStep) -> Unit) {
        issuedToken?.fill(0); issuedToken = null
        try {
            if (disposed || command.operation != operation || retiring || terminal != null || !current()) {
                reply(failed(CredentialOperationFailure.STALE_OPERATION)); return
            }
            if (pending != null) { reply(failed(CredentialOperationFailure.BUSY)); return }
            val active = request
            if (!started || active == null) {
                reply(failed(CredentialOperationFailure.STALE_OPERATION)); return
            }
            val prompt = try { backend.prompt(ticket) } catch (_: Exception) {
                reply(failed(CredentialOperationFailure.STALE_OPERATION)); return
            }
            val purpose = prompt.purpose
            val expectedCommit = purpose == CredentialPurpose.SET || purpose == CredentialPurpose.CONFIRM
            if (command.commit != expectedCommit) {
                denyWithoutComparison(reply); return
            }
            val switched = command.method.wire.toInt() != prompt.method
            if (switched && !(active.kind == CredentialKind.UNLOCK && purpose == CredentialPurpose.UNLOCK)) {
                denyWithoutComparison(reply); return
            }
            try {
                when {
                    active.kind == CredentialKind.SETUP &&
                        command.method == WalletCredentialMethod.PIN &&
                        purpose == CredentialPurpose.SET -> {
                        candidate.put(command.primary)
                    }
                    active.kind == CredentialKind.SETUP &&
                        command.method == WalletCredentialMethod.PIN &&
                        purpose == CredentialPurpose.CONFIRM -> {
                        credential.put(command.primary)
                    }
                    active.kind == CredentialKind.SETUP &&
                        command.method == WalletCredentialMethod.PASSWORD -> {
                        val confirmation = command.confirmation
                            ?: throw VaultFailure(VaultFailureCode.INVALID_INPUT)
                        credential.put(command.primary)
                        candidate.put(confirmation)
                    }
                    else -> {
                        credential.put(command.primary)
                        candidate.clear()
                    }
                }
            } catch (_: Exception) {
                credential.clear(); candidate.clear()
                reply(failed(CredentialOperationFailure.INVALID_REQUEST)); return
            }
            pending = reply
            lastRepeatableAction = 0
            val result = try {
                backend.submit(ticket, command.token, effects.now())
            } catch (_: Exception) {
                LifecycleResult.lost
            }
            val snap = try { backend.snapshot(ticket) } catch (_: Exception) { null }
            if (snap == null || snap.ticket != ticket) {
                failFlow(CredentialOutcome.STORAGE)
                return
            }
            if (snap.outcome != CredentialOutcome.NONE) {
                applyAndDispatch(result)
                return
            }
            if (snap.action != 0) {
                if (snap.action == CredentialAction.PROMPT &&
                    !(active.kind == CredentialKind.SETUP && prompt.purpose == CredentialPurpose.SET &&
                        command.method == WalletCredentialMethod.PIN)) {
                    credential.clear(); candidate.clear()
                }
                applyAndDispatch(result)
                return
            }
            if (result.reply != CredentialOutcome.NONE) {
                if (pending === reply) pending = null
                reply(failed(credentialFailureForReply(result.reply)))
                effects.apply(result)
                credential.clear(); candidate.clear()
                return
            }
            applyAndDispatch(result)
        } finally {
            command.token.fill(0)
            command.primary.fill(0)
            command.confirmation?.fill(0)
        }
    }

    private fun denyWithoutComparison(reply: (CredentialOperationStep) -> Unit) {
        // A wrong wire method/phase is refused before Rust compares any bytes.
        reply(failed(CredentialOperationFailure.DENIED))
        credential.clear(); candidate.clear()
        startCancel(CredentialReason.USER)
    }

    private fun failed(code: CredentialOperationFailure) =
        CredentialOperationStep.Failed(operation, code)

    override fun revoke(reply: (CredentialOperationStep) -> Unit) {
        terminal?.let { reply(it); return }
        if (disposed) { reply(failed(CredentialOperationFailure.STALE_OPERATION)); return }
        if (cancellationReply != null) { reply(failed(CredentialOperationFailure.BUSY)); return }
        cancellationReply = reply
        if (!retiring && !terminalDelivered) explicitUserRevoke = true
        val active = request
        if (active == null) {
            finish(failed(CredentialOperationFailure.STALE_OPERATION)); return
        }
        if (active.kind == CredentialKind.SETUP && active.onRewind != null &&
            runCatching { backend.prompt(ticket).purpose }.getOrNull() == CredentialPurpose.CONFIRM) {
            rewindSetupChild(active); return
        }
        if (!workerBusy) { credential.clear(); candidate.clear() }
        if (!terminalDelivered && !terminalScheduled) startCancel(CredentialReason.USER)
    }

    private fun rewindSetupChild(active: NativeCredentialRequest) {
        // Apply the accepted Rust Back transition (it clears the candidate and
        // preserves the child deadline), then end this old child so the native
        // setup parent can admit its next revision against a free Rust owner.
        try {
            backend.promptDone(ticket, CredentialPromptDone.BACK, effects.now())
            val cancelled = backend.cancel(ticket, CredentialReason.USER, effects.now())
            val snap = backend.snapshot(ticket)
            if (snap.ticket != ticket || snap.outcome == CredentialOutcome.NONE) {
                finish(failed(CredentialOperationFailure.CLEANUP_UNCERTAIN)); return
            }
            terminalDelivered = true
            if (!terminalAcked) {
                terminalAcked = true
                effects.apply(cancelled)
                effects.apply(backend.ackAction(ticket, snap.revision, effects.now()))
            }
        } catch (_: Exception) {
            finish(failed(CredentialOperationFailure.CLEANUP_UNCERTAIN)); return
        }
        credential.clear(); candidate.clear()
        try { active.onRewind?.invoke() } catch (_: Exception) {
            finish(failed(CredentialOperationFailure.CLEANUP_UNCERTAIN))
        }
    }

    override fun retire(reason: String, interruptCredential: Boolean) {
        require(reason in CredentialOperationProtocol.revocationReasons)
        if (disposed || terminal != null) return
        if (reason != "expired") systemRevoked = true
        if (retireReason == null || reason == "lock") retireReason = reason
        if (retiring) return
        retiring = true
        if (!workerBusy) { credential.clear(); candidate.clear() }
        try { protect() } finally {
            try { revoked(operation, reason) } finally {
                if (interruptCredential) {
                    val active = request
                    if (active == null) cancelParent()
                    else {
                        runCatching { active.onRetired?.invoke(reason) }
                        if (!terminalDelivered && !terminalScheduled) startCancel(cancelReasonCode(reason))
                    }
                }
            }
        }
    }

    /** Coordinator-owned ending that was not an OS lifecycle revocation. */
    internal fun cancelChild(reason: Int) {
        if (disposed || terminal != null || retiring) return
        retiring = true
        if (!terminalDelivered && !terminalScheduled) startCancel(reason)
    }

    override fun resume() {
        if (!disposed && !retiring && terminal == null) dispatch()
    }

    fun nativeChanged() = dispatch()

    private fun submitWorker(block: () -> Unit): Boolean = try {
        effects.worker(block)
        true
    } catch (_: java.util.concurrent.RejectedExecutionException) {
        false
    }

    private fun refusedDispatch() {
        if (disposed) return
        credential.clear(); candidate.clear()
        issuedToken?.fill(0); issuedToken = null
        runCatching { biometricPrompt?.close() }
        biometricPrompt = null
        if (terminalDelivered) {
            if (terminal == null) finish(failed(CredentialOperationFailure.CLEANUP_UNCERTAIN))
            return
        }
        val active = request
        if (active == null) {
            finish(failed(CredentialOperationFailure.CLEANUP_UNCERTAIN))
            return
        }
        deliverTerminal(active, CredentialOutcome.CLEANUP_UNCERTAIN, null)
    }

    private fun startCancel(reason: Int) {
        if (cancelInFlight || disposed) return
        cancelInFlight = true
        cancelHint = reason
        if (!submitWorker {
            val result = try {
                backend.cancel(ticket, reason, effects.now())
            } catch (_: Exception) {
                LifecycleResult.lost
            }
            effects.main {
                cancelInFlight = false
                applyAndDispatch(result)
            }
        }) {
            cancelInFlight = false
            refusedDispatch()
        }
    }

    private fun dispatch() {
        if (disposed) return
        if (dispatching) return
        if (!started) return
        dispatching = true
        try {
            if (workerBusy || terminalScheduled || terminalDelivered) return
            val snap = try { backend.snapshot(ticket) } catch (_: Exception) {
                failFlow(CredentialOutcome.STORAGE); return
            }
            if (snap.ticket != ticket) {
                // A missing flow cannot advance; end with an explicit refusal.
                val active = request
                if (active != null) deliverTerminal(active, CredentialOutcome.STORAGE, null)
                else finish(failed(CredentialOperationFailure.UNAVAILABLE))
                return
            }
            if (holdAction != 0) {
                if (snap.action == holdAction && snap.outcome == CredentialOutcome.NONE &&
                    effects.now() < holdUntil) return
                holdAction = 0
            }
            if (snap.action == 0) {
                if (snap.outcome != CredentialOutcome.NONE) {
                    if (!terminalAcked) {
                        terminalAcked = true
                        val ack = try { backend.ackAction(ticket, snap.revision, effects.now()) }
                        catch (_: Exception) { LifecycleResult.lost }
                        effects.apply(ack)
                    }
                    scheduleTerminal(snap.outcome)
                }
                return
            }
            when (snap.action) {
                CredentialAction.PROMPT -> { lastRepeatableAction = 0; issuePrompt(snap.revision) }
                CredentialAction.BIOMETRIC -> { lastRepeatableAction = 0; presentBiometric(snap.revision) }
                CredentialAction.PROBE -> {
                    lastRepeatableAction = CredentialAction.PROBE
                    runProbe(snap.revision)
                }
                CredentialAction.ROOT_READ, CredentialAction.POLICY_READ,
                CredentialAction.RETIRE_BIOMETRIC, CredentialAction.STEP,
                CredentialAction.RETIRE_LOG, CredentialAction.REMOVE_ENROLLMENT -> {
                    lastRepeatableAction = if (snap.action == CredentialAction.STEP) CredentialAction.STEP else 0
                    runWork(snap.action, snap.revision)
                }
                CredentialAction.CANCEL -> {
                    lastRepeatableAction = 0
                    startCancel(cancelHint ?: CredentialReason.EXPIRED)
                }
                else -> failFlow(CredentialOutcome.STORAGE)
            }
        } finally {
            dispatching = false
        }
    }

    private fun issuePrompt(revision: Int) {
        if (!safe() || !current()) return
        val reply = pending
        if (reply == null) {
            retire("detached")
            return
        }
        val prompt = try { backend.prompt(ticket) } catch (_: Exception) {
            failFlow(CredentialOutcome.STORAGE); return
        }
        val purpose = when (prompt.purpose) {
            CredentialPurpose.UNLOCK -> "unlock"
            CredentialPurpose.CURRENT -> "current"
            CredentialPurpose.SET -> "set"
            CredentialPurpose.CONFIRM -> "confirm"
            CredentialPurpose.DELETE -> "delete"
            CredentialPurpose.AUTHORIZE -> "authorize"
            else -> { failFlow(CredentialOutcome.STORAGE); return }
        }
        val method = when (prompt.method) {
            CredentialMethod.PIN -> WalletCredentialMethod.PIN
            CredentialMethod.PASSWORD -> WalletCredentialMethod.PASSWORD
            else -> { failFlow(CredentialOutcome.STORAGE); return }
        }
        val feedback = when (prompt.feedback) {
            CredentialFeedback.NONE -> "none"
            CredentialFeedback.MISMATCH -> "mismatch"
            CredentialFeedback.CONFIRMATION_MISMATCH -> "confirmationMismatch"
            CredentialFeedback.DUPLICATE -> "duplicate"
            CredentialFeedback.BIOMETRIC_CANCELLED -> "biometricCancelled"
            CredentialFeedback.BIOMETRICS_UNAVAILABLE -> "biometricsUnavailable"
            CredentialFeedback.BIOMETRICS_LOCKED_OUT -> "biometricsLockedOut"
            else -> { failFlow(CredentialOutcome.STORAGE); return }
        }
        if (prompt.delayMs !in 0L..3_600_000L) {
            failFlow(CredentialOutcome.STORAGE); return
        }
        val token = try { backend.token(ticket) } catch (_: Exception) {
            failFlow(CredentialOutcome.STORAGE); return
        }
        issuedToken?.fill(0)
        issuedToken = token
        val step = CredentialOperationStep.Need(operation, purpose, method, prompt.delayMs, token, feedback)
        pending = null
        try {
            reply(step)
        } catch (_: Exception) {
            issuedToken?.fill(0); issuedToken = null
            failFlow(CredentialOutcome.STORAGE); return
        }
        val ack = try { backend.ackAction(ticket, revision, effects.now()) }
        catch (_: Exception) { LifecycleResult.lost }
        effects.apply(ack)
    }

    private fun presentBiometric(revision: Int) {
        if (!safe() || !current()) return
        if (biometricPrompt != null || biometricRevision == revision) return
        biometricRevision = revision
        val prompt = try {
            effects.presentBiometric { outcome -> biometricCompleted(revision, outcome) }
        } catch (_: Exception) {
            biometricCompleted(revision, CredentialBiometric.STORAGE)
            return
        }
        if (biometricRevision == revision && prompt != null && !terminalDelivered)
            biometricPrompt = prompt
        else runCatching { prompt?.close() }
    }

    private fun biometricCompleted(revision: Int, outcome: Int) {
        if (disposed || terminalDelivered) return
        if (biometricRevision != revision) return
        biometricRevision = null
        biometricPrompt = null
        if (!submitWorker {
            val result = try {
                backend.biometricDone(ticket, revision, outcome, effects.now())
            } catch (_: Exception) { LifecycleResult.lost }
            effects.main {
                if (!disposed && !terminalDelivered) applyAndDispatch(result)
            }
        }) refusedDispatch()
    }

    private fun runProbe(revision: Int) {
        workerBusy = true
        if (!submitWorker {
            val result = try {
                backend.probe(
                    ticket, credential.buffer, credential.length,
                    candidate.buffer, candidate.length, effects.now(),
                )
            } catch (_: Exception) {
                LifecycleResult.lost
            }
            effects.main {
                workerBusy = false
                val snap = try { backend.snapshot(ticket) } catch (_: Exception) { null }
                if (snap == null || snap.ticket != ticket || snap.outcome != CredentialOutcome.NONE ||
                    snap.action != CredentialAction.PROBE) {
                    credential.clear(); candidate.clear()
                }
                applyAndDispatch(result, snap)
            }
        }) {
            workerBusy = false
            refusedDispatch()
        }
    }

    private fun runWork(action: Int, revision: Int) {
        workerBusy = true
        if (!submitWorker {
            var result: LifecycleResult
            try {
                val work = backend.work(ticket)
                work.use {
                    val status = work.status
                    val workBytes = work.bytes
                    val revisionMatches = work.revision == revision
                    result = when (action) {
                        CredentialAction.ROOT_READ -> {
                            if (status == VaultStatusCode.OK && work.work == CredentialWork.ROOT_READ && revisionMatches) {
                                try {
                                    val root = effects.readRoot(request?.rootProfile)
                                    try {
                                        backend.workDone(
                                            ticket, work.work, CredentialWorkResult.OK, revision, root, effects.now(),
                                        )
                                    } finally { root.fill(0) }
                                } catch (_: Exception) {
                                    failedWork(work.work, revision)
                                }
                            } else failedWork(work.work, revision)
                        }
                        CredentialAction.POLICY_READ -> {
                            if (status == VaultStatusCode.OK && work.work == CredentialWork.POLICY_READ &&
                                revisionMatches && workBytes.size == 17) {
                                try {
                                    val policy = effects.readPolicy(workBytes)
                                    try {
                                        backend.workDone(
                                            ticket, work.work, CredentialWorkResult.OK, revision, policy, effects.now(),
                                        )
                                    } finally { policy.fill(0) }
                                } catch (_: Exception) {
                                    failedWork(work.work, revision)
                                }
                            } else failedWork(work.work, revision)
                        }
                        CredentialAction.RETIRE_BIOMETRIC -> {
                            if (status == VaultStatusCode.OK && work.work == CredentialWork.BIOMETRIC_RETIRE &&
                                revisionMatches) {
                                val ok = runCatching { effects.retireBiometric() }.getOrDefault(false)
                                backend.workDone(
                                    ticket, work.work,
                                    if (ok) CredentialWorkResult.OK else CredentialWorkResult.FAILED,
                                    revision, ByteArray(0), effects.now(),
                                )
                            } else failedWork(work.work, revision)
                        }
                        CredentialAction.RETIRE_LOG -> {
                            if (status == VaultStatusCode.OK && work.work == CredentialWork.LOG_RETIRE &&
                                revisionMatches && workBytes.size == 17) {
                                val ok = runCatching { effects.retireLog(workBytes) }.getOrDefault(false)
                                backend.workDone(
                                    ticket, work.work,
                                    if (ok) CredentialWorkResult.OK else CredentialWorkResult.FAILED,
                                    revision, ByteArray(0), effects.now(),
                                )
                            } else failedWork(work.work, revision)
                        }
                        CredentialAction.REMOVE_ENROLLMENT -> {
                            if (status == VaultStatusCode.OK && work.work == CredentialWork.ENROLLMENT_REMOVE &&
                                revisionMatches && workBytes.size == 17) {
                                val ok = runCatching { effects.removeEnrollment(workBytes) }.getOrDefault(false)
                                backend.workDone(
                                    ticket, work.work,
                                    if (ok) CredentialWorkResult.OK else CredentialWorkResult.FAILED,
                                    revision, ByteArray(0), effects.now(),
                                )
                            } else failedWork(work.work, revision)
                        }
                        CredentialAction.STEP -> {
                            if (!effects.ensureStorage()) {
                                backend.cancel(ticket, CredentialReason.USER, effects.now())
                            } else backend.step(ticket, effects.now())
                        }
                        else -> failedWork(work.work, revision)
                    }
                }
            } catch (_: Exception) {
                result = LifecycleResult.lost
            }
            effects.main {
                workerBusy = false
                applyAndDispatch(result)
            }
        }) {
            workerBusy = false
            refusedDispatch()
        }
    }

    private fun failedWork(work: Int, revision: Int): LifecycleResult = try {
        backend.workDone(
            ticket, work, CredentialWorkResult.FAILED, revision, ByteArray(0), effects.now(),
        )
    } catch (_: Exception) { LifecycleResult.lost }

    private fun failFlow(outcome: Int) {
        // Local JNI/decoder failure: cancel the native flow with an explicit
        // user reason, then deliver the Rust outcome; never guess a result.
        startCancel(CredentialReason.USER)
    }

    private fun scheduleTerminal(outcome: Int) {
        if (terminalScheduled || terminalDelivered) return
        val active = request
        if (active == null) {
            finish(failed(CredentialOperationFailure.UNAVAILABLE)); return
        }
        terminalScheduled = true
        if (!submitWorker {
            var grant: ByteArray? = null
            var releaseFailed = false
            try {
                val (status, token) = backend.takeGrant(ticket, effects.now())
                if (status == VaultStatusCode.OK && token != null) {
                    when (active.grantUse) {
                        NativeCredentialGrantUse.USE -> grant = token
                        NativeCredentialGrantUse.RELEASE, NativeCredentialGrantUse.NONE -> {
                            val released = runCatching { effects.releaseGrant(token) }.getOrDefault(false)
                            token.fill(0)
                            if (!released && credentialCompleted(outcome)) releaseFailed = true
                        }
                    }
                }
            } catch (_: Exception) {
                if (credentialCompleted(outcome)) releaseFailed = true
            }
            val effectiveOutcome = if (active.grantUse == NativeCredentialGrantUse.USE &&
                credentialCompleted(outcome) && grant == null) {
                if (effects.now() >= deadlineAt || cancelHint == CredentialReason.EXPIRED ||
                    retireReason == "expired") CredentialOutcome.EXPIRED
                else CredentialOutcome.CANCELLED
            } else outcome
            effects.main {
                terminalScheduled = false
                if (disposed || terminalDelivered) {
                    releaseUndeliveredGrant(grant)
                    return@main
                }
                deliverTerminal(active, if (releaseFailed) CredentialOutcome.CLEANUP_UNCERTAIN else effectiveOutcome, grant)
            }
        }) {
            terminalScheduled = false
            refusedDispatch()
        }
    }

    private fun releaseUndeliveredGrant(grant: ByteArray?) {
        if (grant == null) return
        try {
            if (grant.any { it != 0.toByte() }) runCatching { effects.releaseGrant(grant) }
        } finally { grant.fill(0) }
    }

    private fun deliverTerminal(active: NativeCredentialRequest, outcome: Int, grant: ByteArray?) {
        if (terminalDelivered) { releaseUndeliveredGrant(grant); return }
        terminalDelivered = true
        cleanupFailed = cleanupFailed || outcome == CredentialOutcome.CLEANUP_UNCERTAIN
        nativeBiometricRetired = credentialBiometricRetired(outcome)
        issuedToken?.fill(0); issuedToken = null
        credential.clear(); candidate.clear()
        runCatching { biometricPrompt?.close() }
        biometricPrompt = null
        try {
            active.onTerminal(outcome, grant)
        } catch (_: Exception) {
            releaseUndeliveredGrant(grant)
            finish(failed(CredentialOperationFailure.CLEANUP_UNCERTAIN)); return
        }
        val deferred = deferredTerminal
        if (deferred != null) {
            deferredTerminal = null
            finish(deferred)
        }
    }

    fun completed(
        outcome: String,
        selectionSession: String? = null,
        biometricEnrollmentRetired: Boolean = false,
        value: Map<String, Any?>? = null,
    ) {
        if (disposed || terminal != null) return
        val owned = value?.let(::copyValue)
        val result = try {
            CredentialOperationStep.Done(
                operation, outcome, selectionSession,
                biometricEnrollmentRetired || outcome == "completed" && nativeBiometricRetired,
                owned,
            )
        } catch (error: Exception) {
            CredentialOperationProtocol.erase(owned)
            throw error
        }
        ownedValue = owned
        completedFact = outcome == "completed"
        if (!terminalDelivered && request != null) {
            deferredTerminal = result
            if (!cancelInFlight && !terminalScheduled) startCancel(CredentialReason.USER)
            return
        }
        finish(result)
    }

    fun settledFailure(code: CredentialOperationFailure) {
        if (disposed || terminal != null) return
        val result = failed(code)
        if (!terminalDelivered && request != null) {
            deferredTerminal = result
            if (!cancelInFlight && !terminalScheduled) startCancel(CredentialReason.USER)
            return
        }
        finish(result)
    }

    private fun finish(result: CredentialOperationStep) {
        deferredTerminal = null
        holdAction = 0
        if (!workerBusy) { credential.clear(); candidate.clear() }
        terminal = result
        val cleanupConfirmed = !cleanupFailed &&
            (terminal as? CredentialOperationStep.Failed)?.code != CredentialOperationFailure.CLEANUP_UNCERTAIN
        if (work.end(confirmed = cleanupConfirmed) == false) {
            CredentialOperationProtocol.erase(ownedValue)
            ownedValue = null
            terminal = failed(CredentialOperationFailure.CLEANUP_UNCERTAIN)
        } else if (!cleanupConfirmed) {
            work.fault()
        }
        val delivered = checkNotNull(terminal)
        val observers = listOfNotNull(pending, cancellationReply)
        pending = null; cancellationReply = null
        observers.forEach { observer -> runCatching { observer(delivered) } }
        settled(this)
    }

    override fun close() {
        check(terminal != null) { "Native credential operation has not settled" }
        disposed = true
        CredentialOperationProtocol.erase(ownedValue)
        ownedValue = null
        terminal = null
        deferredTerminal = null
        pending = null; cancellationReply = null
        issuedToken?.fill(0); issuedToken = null
        credential.clear(); candidate.clear()
        runCatching { biometricPrompt?.close() }
        biometricPrompt = null
    }

    private fun copyValue(value: Map<String, Any?>): Map<String, Any?> =
        value.mapValues { (_, item) -> copyItem(item) }

    private fun copyItem(item: Any?): Any? = when (item) {
        is ByteArray -> item.copyOf()
        is Map<*, *> -> item.entries.associate { (key, value) -> checkNotNull(key as? String) to copyItem(value) }
        is List<*> -> item.map(::copyItem)
        else -> item
    }
}
