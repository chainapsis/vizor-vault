package com.keplr.vizor.vault

import java.nio.ByteBuffer

internal data class NativeCredentialSnapshot(
    val ticket: Long,
    val action: Int,
    val revision: Int,
    val outcome: Int,
    val retryDelayMs: Long = 0L,
    val flags: Int = 0,
) {
    val releasePending: Boolean get() = flags and FLAG_RELEASE_PENDING != 0

    companion object {
        const val FLAG_RELEASE_PENDING = 1
        fun decode(packet: ByteArray?): NativeCredentialSnapshot {
            val b = CredentialSnapshotPacket.decode(packet) ?: throw IllegalStateException("credential snapshot")
            return NativeCredentialSnapshot(
                ticket = b.ticket,
                action = b.action,
                revision = b.revision,
                outcome = b.outcome,
                retryDelayMs = b.retryDelayMs,
                flags = b.flags,
            )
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
            val b = CredentialPromptPacket.decode(packet) ?: throw IllegalStateException("credential prompt")
            return NativeCredentialPrompt(
                purpose = b.purpose,
                method = b.method,
                feedback = b.feedback,
                delayMs = b.delayMs,
            )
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
            val source = packet.packetReader()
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
            val source = packet.packetReader()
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
            val source = packet.packetReader()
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
    fun schedule(delayMs: Long, block: () -> Unit): AutoCloseable
    fun wake()
    fun worker(block: () -> Unit)
    fun apply(result: LifecycleResult)
    fun blockStorage() = Unit
    fun ensureStorage(): Boolean
    fun releaseGrant(token: ByteArray): Boolean
    fun readRoot(profile: AndroidVaultProfile?): ByteArray
    fun readPolicy(identity: ByteArray): ByteArray
    fun selectedSession(): ByteArray
    fun showBiometric(operation: String): AutoCloseable = AutoCloseable {}
    fun clearBiometricIdentity() = Unit
    fun presentBiometric(completed: (Int) -> Unit): AutoCloseable?
    fun retireBiometric(): Boolean
    fun ensureSecurityLog(): Boolean
    fun removeEnrollment(identity: ByteArray): Boolean
}

internal enum class NativeCredentialGrantUse { NONE, RELEASE, USE, KEEP }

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

internal fun revocationReasonName(reason: Int?): String = when (reason) {
    CredentialReason.BACKGROUND -> "background"
    CredentialReason.LOCK -> "lock"
    CredentialReason.EXPIRED -> "expired"
    CredentialReason.SELECTION_REPLACED -> "selectionReplaced"
    CredentialReason.DETACHED -> "detached"
    CredentialReason.CAPTURE -> "capture"
    else -> "user"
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
    private val sharedWork: PrivateWorkRegistration? = null,
) : NativeCredentialFlow {
    private var pending: ((CredentialOperationStep) -> Unit)? = initialReply
    private var cancellationReply: ((CredentialOperationStep) -> Unit)? = null
    private var terminal: CredentialOperationStep? = null
    private var ownedValue: Map<String, Any?>? = null
    private var disposed = false
    private var retiring = false
    private var revocationNotified = false
    private var request: NativeCredentialRequest? = null
    private var started = false
    private var issuedToken: ByteArray? = null
    private val relay = RustOwnerRelay<SlotSnapshot>(
        CredentialOutcome.STORAGE, CredentialOutcome.CLEANUP_UNCERTAIN,
        { cleanupFailed = true; effects.blockStorage() }, effects::apply,
    )
    private var terminalScheduled = false
    private var terminalDelivered = false
    private var unlockSucceeded = false
    internal var unlockResume = 0L
        private set
    private var pendingUnlockInspection: ((Boolean) -> Unit)? = null
    internal val awaitingUnlockInspection: Boolean
        get() = unlockSucceeded && hasPrivateWork && !retiring && !cleanupFailed
    private var deferredTerminal: CredentialOperationStep? = null
    private var cancelInFlight = false
    private var cancelHint: Int? = null
    override var explicitUserRevoke: Boolean = false
        private set
    internal var systemRevoked: Boolean = false
        private set
    internal var retireReason: String? = null
        private set
    internal var removalRefused: Boolean = false
        private set
    private var biometricPrompt: AutoCloseable? = null
    private var heldSuccess: Int? = null
    private var biometricRevision: Int? = null
    private var reportingBiometric: Int? = null
    private var nativeBiometricRetired = false
    private var cleanupFailed = false
    private var completedFact = false
    private val candidate = DirectSecretBuffer()
    private val credential = DirectSecretBuffer()

    private val work: PrivateWorkRegistration = sharedWork ?: (
        workEffects.begin(PrivateWorkCode.CREDENTIAL) { reason ->
            retire(credentialRevocation(reason))
        } ?: throw VaultFailure(VaultFailureCode.BUSY)
    )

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
        val result = try {
            if (session.isEmpty() && value.kind in setOf(CredentialKind.SIGNING_APPROVAL,
                    CredentialKind.ACCOUNT_REVEAL,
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
        if (result.status == VaultStatusCode.INVALID_INPUT && result.reply == CredentialOutcome.INVALID_REQUEST) {
            effects.apply(result)
            deliverTerminal(value, CredentialOutcome.INVALID_REQUEST, null)
            return
        }
        if (result.status != VaultStatusCode.OK) {
            started = false
            relay.apply(result)
            deliverTerminal(value, CredentialOutcome.STORAGE, null)
            return
        }
        if (result.reply != CredentialOutcome.NONE) {
            relay.observe(result.reply)
            deliverTerminal(value, relay.terminal(result.reply), null)
            return
        }
        applyAndDispatch(result)
    }

    private fun applyAndDispatch(result: LifecycleResult) {
        relay.apply(result)
        dispatch()
    }

    fun retryBiometric(token: ByteArray, reply: (CredentialOperationStep) -> Unit) {
        if (disposed || retiring || terminalDelivered || pending != null || !current() ||
            issuedToken?.contentEquals(token) != true ||
            runCatching { biometricRetryFeedback(backend.prompt(ticket).feedback) }.getOrNull() == null) {
            reply(failed(CredentialOperationFailure.STALE_OPERATION)); return
        }
        pending = reply
        issuedToken?.fill(0); issuedToken = null
        // Consume only the retry token. presentBiometric waits for focus on the live revision.
        val result = try { backend.submit(ticket, token, effects.now()) }
        catch (_: Exception) { LifecycleResult.lost }
        if (result.status != VaultStatusCode.OK || result.reply != CredentialOutcome.NONE) {
            relay.apply(result)
            failFlow()
        } else applyAndDispatch(result)
    }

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
            if (biometricRetryFeedback(prompt.feedback) != null) {
                denyWithoutComparison(reply); return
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
                    (active.kind == CredentialKind.SETUP || active.kind == CredentialKind.CHANGE) &&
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
                    active.kind == CredentialKind.CHANGE &&
                        command.method == WalletCredentialMethod.PASSWORD &&
                        purpose == CredentialPurpose.SET -> {
                        val confirmation = command.confirmation
                            ?: throw VaultFailure(VaultFailureCode.INVALID_INPUT)
                        if (!confirmation.contentEquals(command.primary)) {
                            denyWithoutComparison(reply); return
                        }
                        credential.put(command.primary)
                        candidate.clear()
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
            val result = try {
                backend.submit(ticket, command.token, effects.now())
            } catch (_: Exception) {
                LifecycleResult.lost
            }
            if (result.status == VaultStatusCode.INVALID_INPUT && result.reply == CredentialOutcome.INVALID_REQUEST) {
                credential.clear(); candidate.clear()
                pending = null
                effects.apply(result)
                reply(failed(CredentialOperationFailure.INVALID_REQUEST))
                return
            }
            if (result.status != VaultStatusCode.OK) {
                relay.apply(result)
                failFlow()
                return
            }
            val snap = try { backend.snapshot(ticket) } catch (_: Exception) { null }
            if (snap == null || snap.ticket != ticket) {
                failFlow()
                return
            }
            if (snap.outcome == CredentialOutcome.NONE && snap.action == 0 &&
                result.reply != CredentialOutcome.NONE) {
                if (pending === reply) pending = null
                reply(failed(credentialFailureForReply(result.reply)))
                relay.apply(result)
                credential.clear(); candidate.clear()
                return
            }
            if (snap.outcome == CredentialOutcome.NONE && snap.action == CredentialAction.PROMPT &&
                !((active.kind == CredentialKind.SETUP || active.kind == CredentialKind.CHANGE) &&
                    prompt.purpose == CredentialPurpose.SET &&
                    command.method == WalletCredentialMethod.PIN)) {
                credential.clear(); candidate.clear()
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

    fun changeBack(reply: (CredentialOperationStep) -> Unit) {
        if (disposed || retiring || terminalDelivered || pending != null || relay.workerBusy ||
            request?.kind != CredentialKind.CHANGE || !current() || !safe() ||
            runCatching { backend.prompt(ticket).purpose }.getOrNull() != CredentialPurpose.CONFIRM) {
            reply(failed(CredentialOperationFailure.STALE_OPERATION)); return
        }
        pending = reply
        credential.clear(); candidate.clear()
        issuedToken?.fill(0); issuedToken = null
        val result = try { backend.promptDone(ticket, CredentialPromptDone.BACK, effects.now()) }
            catch (_: Exception) { LifecycleResult.lost }
        relay.apply(result)
        if (result.ownerReply(CredentialOutcome.STORAGE) != CredentialOutcome.NONE) failFlow() else dispatch()
    }

    override fun revoke(reply: (CredentialOperationStep) -> Unit) {
        terminal?.let { reply(it); return }
        if (disposed) { reply(failed(CredentialOperationFailure.STALE_OPERATION)); return }
        if (cancellationReply != null) { reply(failed(CredentialOperationFailure.BUSY)); return }
        cancellationReply = reply
        if (pendingUnlockInspection != null) {
            resolveUnlockInspection(false)
            return
        }
        if (!retiring && !terminalDelivered) explicitUserRevoke = true
        val active = request
        if (active == null) {
            finish(failed(CredentialOperationFailure.STALE_OPERATION)); return
        }
        if (active.kind == CredentialKind.SETUP &&
            active.onRewind != null &&
            runCatching { backend.prompt(ticket).purpose }.getOrNull() == CredentialPurpose.CONFIRM) {
            rewindSetupChild(active); return
        }
        if (!relay.workerBusy) { credential.clear(); candidate.clear() }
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
            relay.apply(cancelled)
            relay.acknowledge(snap.revision) { backend.ackAction(ticket, it, effects.now()) }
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
        if (!relay.workerBusy) { credential.clear(); candidate.clear() }
        try { protect() } finally {
            revocationNotified = true
            try { revoked(operation, reason) } finally {
                if (pendingUnlockInspection != null) {
                    resolveUnlockInspection(false)
                } else if (interruptCredential) {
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
        if (disposed || retiring || terminal != null) return
        if (awaitingUnlockInspection && safe()) unlockResume++
        if (pendingUnlockInspection != null) {
            if (safe()) resolveUnlockInspection(awaitingUnlockInspection)
        } else dispatch()
    }

    // The PIN has already been consumed. Wait for a safe foreground before
    // checking the original admission and storage tickets, never replay the PIN.
    internal fun finishUnlockInspection(deliver: (Boolean) -> Unit) {
        if (!awaitingUnlockInspection || cancellationReply != null) deliver(false)
        else if (safe()) deliver(true)
        else pendingUnlockInspection = deliver
    }

    private fun resolveUnlockInspection(active: Boolean) {
        val deliver = pendingUnlockInspection ?: return
        pendingUnlockInspection = null
        deliver(active)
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
        heldSuccess = null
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

    private fun dispatch(): Unit = relay.driveSlot(
        ticket, effects,
        active = { !disposed && started && !relay.workerBusy && !terminalScheduled && !terminalDelivered },
        snapshot = {
            try {
                val s = backend.snapshot(ticket)
                SlotSnapshot(s.ticket, s.action, s.revision, s.outcome, s.releasePending, s.retryDelayMs)
            } catch (_: Exception) { failFlow(); null }
        },
        missing = {
            val active = request
            if (active != null) deliverTerminal(active, CredentialOutcome.STORAGE, null)
            else finish(failed(CredentialOperationFailure.UNAVAILABLE))
        },
        waitForRetry = { it.action != 0 && it.outcome == CredentialOutcome.NONE && it.retryDelayMs > 0 },
        wake = { if (!disposed) { effects.wake(); nativeChanged() } },
        ack = { backend.ackAction(ticket, it, effects.now()) },
        finish = ::scheduleTerminal,
    ) { snap ->
        when (snap.action) {
            CredentialAction.PROMPT -> issuePrompt(snap.revision)
            CredentialAction.BIOMETRIC -> presentBiometric(snap.revision)
            CredentialAction.PROBE -> runProbe()
            CredentialAction.ROOT_READ, CredentialAction.POLICY_READ,
            CredentialAction.RETIRE_BIOMETRIC, CredentialAction.STEP,
            CredentialAction.REMOVE_ENROLLMENT -> runWork(snap.action, snap.revision)
            CredentialAction.CANCEL -> startCancel(cancelHint ?: CredentialReason.EXPIRED)
            else -> failFlow()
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
            failFlow(); return
        }
        val purpose = when (prompt.purpose) {
            CredentialPurpose.UNLOCK -> "unlock"
            CredentialPurpose.CURRENT -> "current"
            CredentialPurpose.SET -> "set"
            CredentialPurpose.CONFIRM -> "confirm"
            CredentialPurpose.DELETE -> "delete"
            CredentialPurpose.AUTHORIZE -> "authorize"
            else -> { failFlow(); return }
        }
        val method = when (prompt.method) {
            CredentialMethod.PIN -> WalletCredentialMethod.PIN
            CredentialMethod.PASSWORD -> WalletCredentialMethod.PASSWORD
            else -> { failFlow(); return }
        }
        val feedback = when (prompt.feedback) {
            CredentialFeedback.NONE -> "none"
            CredentialFeedback.MISMATCH -> "mismatch"
            CredentialFeedback.CONFIRMATION_MISMATCH -> "confirmationMismatch"
            CredentialFeedback.DUPLICATE -> "duplicate"
            else -> biometricRetryFeedback(prompt.feedback) ?: run { failFlow(); return }
        }
        if (prompt.delayMs !in 0L..3_600_000L) {
            failFlow(); return
        }
        val token = try { backend.token(ticket) } catch (_: Exception) {
            failFlow(); return
        }
        issuedToken?.fill(0)
        issuedToken = token
        val step = CredentialOperationStep.Need(operation, purpose, method, prompt.delayMs, token, feedback)
        pending = null
        try {
            reply(step)
        } catch (_: Exception) {
            issuedToken?.fill(0); issuedToken = null
            failFlow(); return
        }
        val ack = try { backend.ackAction(ticket, revision, effects.now()) }
        catch (_: Exception) { LifecycleResult.lost }
        relay.apply(ack)
    }

    private fun presentBiometric(revision: Int) {
        if (!safe() || !current()) return
        // A system prompt can complete before the window regains focus.
        // Resume only the same live Rust action, never an old grant or payload.
        if (heldSuccess == revision) {
            heldSuccess = null
            biometricCompleted(revision, CredentialBiometric.SUCCESS)
            return
        }
        if (biometricPrompt != null || biometricRevision == revision || reportingBiometric == revision) return
        credential.clear(); candidate.clear()
        biometricRevision = revision
        val backdrop = effects.showBiometric(operation)
        val prompt = try {
            val signal = effects.presentBiometric { outcome ->
                backdrop.close()
                biometricCompleted(revision, outcome)
            }
            AutoCloseable { backdrop.close(); signal?.close() }
        } catch (_: Exception) {
            backdrop.close()
            biometricCompleted(revision, CredentialBiometric.STORAGE)
            return
        }
        if (biometricRevision == revision && !terminalDelivered)
            biometricPrompt = prompt
        else runCatching { prompt.close() }
    }

    private fun biometricCompleted(revision: Int, outcome: Int) {
        if (disposed || terminalDelivered) return
        if (biometricRevision != revision || heldSuccess == revision) return
        if (outcome == CredentialBiometric.SUCCESS && !safe() &&
            !retiring && cancelHint == null && request?.kind in setOf(
                CredentialKind.ACCOUNT_REVEAL, CredentialKind.NETWORK_SWITCH, CredentialKind.UNLOCK,
            )) {
            heldSuccess = revision
            biometricPrompt = null
            return
        }
        // Keep the revision claimed until Rust has consumed this result.
        reportingBiometric = revision
        biometricRevision = null
        biometricPrompt = null
        if (!submitWorker {
            val result = try {
                backend.biometricDone(ticket, revision, outcome, effects.now())
            } catch (_: Exception) { LifecycleResult.lost }
            effects.main {
                if (reportingBiometric == revision) reportingBiometric = null
                if (!disposed && !terminalDelivered) applyAndDispatch(result)
            }
        }) refusedDispatch()
    }

    private fun runProbe() = relay.runWorker(effects, ::refusedDispatch, {
        backend.probe(
            ticket, credential.buffer, credential.length,
            candidate.buffer, candidate.length, effects.now(),
        )
    }) { result ->
        val snap = try { backend.snapshot(ticket) } catch (_: Exception) { null }
        if (snap == null || snap.ticket != ticket || snap.outcome != CredentialOutcome.NONE ||
            snap.action != CredentialAction.PROBE) {
            credential.clear(); candidate.clear()
        }
        applyAndDispatch(result)
    }

    private fun runWork(action: Int, revision: Int) = relay.runWorker(effects, ::refusedDispatch, {
        backend.work(ticket).use { work ->
            val workBytes = work.bytes
            fun matches(kind: Int) = work.status == VaultStatusCode.OK &&
                work.work == kind && work.revision == revision
            fun read(load: () -> ByteArray) = try {
                relay.withErasedBytes(load()) {
                    backend.workDone(ticket, work.work, CredentialWorkResult.OK, revision, it, effects.now())
                }
            } catch (_: Exception) { failedWork(work.work, revision) }
            fun readRoot(load: () -> ByteArray) = try {
                relay.withErasedBytes(load()) {
                    backend.workDone(ticket, work.work, CredentialWorkResult.OK, revision, it, effects.now())
                }
            } catch (failure: Exception) {
                val status = when ((failure as? VaultFailure)?.code) {
                    VaultFailureCode.CUSTODY_CORRUPT, VaultFailureCode.CORRUPT ->
                        CredentialWorkResult.UNREADABLE
                    VaultFailureCode.CUSTODY_MISSING, VaultFailureCode.MISSING ->
                        CredentialWorkResult.LOST
                    else -> CredentialWorkResult.FAILED
                }
                failedWork(work.work, revision, status)
            }
            fun report(ok: Boolean) = backend.workDone(
                ticket, work.work, if (ok) CredentialWorkResult.OK else CredentialWorkResult.FAILED,
                revision, ByteArray(0), effects.now(),
            )
            when (action) {
                CredentialAction.ROOT_READ ->
                    if (matches(CredentialWork.ROOT_READ)) readRoot { effects.readRoot(request?.rootProfile) }
                    else failedWork(work.work, revision)
                CredentialAction.POLICY_READ ->
                    if (matches(CredentialWork.POLICY_READ) && workBytes.size == 17) read { effects.readPolicy(workBytes) }
                    else failedWork(work.work, revision)
                CredentialAction.RETIRE_BIOMETRIC ->
                    if (matches(CredentialWork.BIOMETRIC_RETIRE)) report(runCatching { effects.retireBiometric() }.getOrDefault(false))
                    else failedWork(work.work, revision)
                CredentialAction.REMOVE_ENROLLMENT ->
                    if (matches(CredentialWork.ENROLLMENT_REMOVE) && workBytes.size == 17)
                        report(runCatching { effects.removeEnrollment(workBytes) }.getOrDefault(false))
                    else failedWork(work.work, revision)
                CredentialAction.STEP -> {
                    if (!effects.ensureStorage()) {
                        backend.cancel(ticket, CredentialReason.USER, effects.now())
                    } else if (request?.kind == CredentialKind.DELETE && !effects.ensureSecurityLog()) {
                        removalRefused = true
                        backend.cancel(ticket, CredentialReason.USER, effects.now())
                    } else backend.step(ticket, effects.now())
                }
                else -> failedWork(work.work, revision)
            }
        }
    }, ::applyAndDispatch)

    private fun failedWork(work: Int, revision: Int, status: Int = CredentialWorkResult.FAILED): LifecycleResult = try {
        backend.workDone(
            ticket, work, status, revision, ByteArray(0), effects.now(),
        )
    } catch (_: Exception) { LifecycleResult.lost }

    private fun failFlow() {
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
            if (active.grantUse != NativeCredentialGrantUse.KEEP) try {
                val (status, token) = backend.takeGrant(ticket, effects.now())
                if (status == VaultStatusCode.OK && token != null) {
                    when (active.grantUse) {
                        NativeCredentialGrantUse.USE -> grant = token
                        NativeCredentialGrantUse.RELEASE, NativeCredentialGrantUse.NONE -> {
                            val released = runCatching { effects.releaseGrant(token) }.getOrDefault(false)
                            token.fill(0)
                            if (!released && credentialCompleted(outcome)) releaseFailed = true
                        }
                        NativeCredentialGrantUse.KEEP -> token.fill(0)
                    }
                }
            } catch (_: Exception) {
                if (credentialCompleted(outcome)) releaseFailed = true
            }
            val effectiveOutcome = if (active.grantUse == NativeCredentialGrantUse.USE &&
                credentialCompleted(outcome) && grant == null) {
                if (cancelHint == CredentialReason.EXPIRED || retireReason == "expired")
                    CredentialOutcome.EXPIRED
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
        effects.clearBiometricIdentity()
        cleanupFailed = cleanupFailed || outcome == CredentialOutcome.CLEANUP_UNCERTAIN
        nativeBiometricRetired = credentialBiometricRetired(outcome)
        issuedToken?.fill(0); issuedToken = null
        credential.clear(); candidate.clear()
        runCatching { biometricPrompt?.close() }
        biometricPrompt = null
        try {
            unlockSucceeded = active.kind == CredentialKind.UNLOCK &&
                active.purpose == CredentialPurpose.UNLOCK && credentialCompleted(outcome)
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
        val result = ownedCredentialDone(
            operation, outcome, selectionSession,
            biometricEnrollmentRetired || outcome == "completed" && nativeBiometricRetired,
            value,
        )
        ownedValue = result.owned
        completedFact = outcome == "completed"
        deferOrFinish(result.step)
    }

    fun settledFailure(code: CredentialOperationFailure) {
        if (disposed || terminal != null) return
        deferOrFinish(failed(code))
    }

    private fun deferOrFinish(result: CredentialOperationStep) {
        if (!terminalDelivered && request != null) {
            deferredTerminal = result
            if (!cancelInFlight && !terminalScheduled) startCancel(CredentialReason.USER)
            return
        }
        finish(result)
    }

    private fun finish(result: CredentialOperationStep) {
        pendingUnlockInspection = null
        deferredTerminal = null
        relay.clearRetry()
        if (!relay.workerBusy) { credential.clear(); candidate.clear() }
        terminal = result
        val cleanupConfirmed = !cleanupFailed &&
            (terminal as? CredentialOperationStep.Failed)?.code != CredentialOperationFailure.CLEANUP_UNCERTAIN
        val ended = if (sharedWork == null) work.end(confirmed = cleanupConfirmed) else {
            if (!cleanupConfirmed) { work.fault(); false } else true
        }
        if (!ended) {
            CredentialOperationProtocol.erase(ownedValue)
            ownedValue = null
            terminal = failed(CredentialOperationFailure.CLEANUP_UNCERTAIN)
        } else if (!cleanupConfirmed) {
            work.fault()
        }
        val delivered = checkNotNull(terminal)
        val observers = listOfNotNull(pending, cancellationReply)
        pending = null; cancellationReply = null
        val isCompleted = delivered is CredentialOperationStep.Done && delivered.outcome == "completed"
        if (observers.isEmpty() && !revocationNotified && !isCompleted) {
            revocationNotified = true
            val reason = when {
                (delivered as? CredentialOperationStep.Failed)?.code == CredentialOperationFailure.EXPIRED ||
                    cancelHint == CredentialReason.EXPIRED || retireReason == "expired" -> "expired"
                retireReason != null -> retireReason!!
                else -> revocationReasonName(cancelHint)
            }
            runCatching { revoked(operation, reason) }
        }
        observers.forEach { observer -> runCatching { observer(delivered) } }
        settled(this)
    }

    override fun close() {
        check(terminal != null) { "Native credential operation has not settled" }
        relay.clearRetry()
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

}
