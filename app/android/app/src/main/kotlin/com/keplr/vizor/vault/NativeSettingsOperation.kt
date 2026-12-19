package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.nio.ByteOrder

internal data class NativeSettingsSnapshot(
    val ticket: Long,
    val operation: Int,
    val action: Int,
    val target: Int,
    val revision: Int,
    val outcome: Int,
    val flags: Int = 0,
    val retryDelayMs: Long = 0L,
) {
    val releasePending: Boolean get() = flags and SettingsFlag.RELEASE_PENDING != 0

    companion object {
        fun decode(packet: ByteArray?): NativeSettingsSnapshot {
            if (packet == null || packet.size != 40) throw IllegalStateException("settings snapshot")
            val b = ByteBuffer.wrap(packet).order(ByteOrder.BIG_ENDIAN)
            return NativeSettingsSnapshot(b.long, b.int, b.int, b.int, b.int, b.int, b.int, b.long)
        }
    }
}

internal data class NativeSettingsPrompt(
    val method: Int,
    val feedback: Int,
    val delayMs: Long,
) {
    companion object {
        fun decode(packet: ByteArray?): NativeSettingsPrompt {
            if (packet == null || packet.size != 24) throw IllegalStateException("settings prompt")
            val b = ByteBuffer.wrap(packet).order(ByteOrder.BIG_ENDIAN)
            val method = b.int
            val feedback = b.int
            b.int; b.int
            return NativeSettingsPrompt(method, feedback, b.long)
        }
    }
}

internal class NativeSettingsWork(
    val status: Int,
    val work: Int,
    val revision: Int,
    val bytes: ByteArray,
) : AutoCloseable {
    override fun close() = bytes.fill(0)
}

internal interface NativeSettingsBackend {
    fun begin(ticket: Long, operation: Int, target: Int, session: ByteArray, nowMs: Long, facts: Int, clock: ByteArray): LifecycleResult
    fun snapshot(ticket: Long): NativeSettingsSnapshot
    fun prompt(ticket: Long): NativeSettingsPrompt
    fun work(ticket: Long): NativeSettingsWork
    fun token(ticket: Long): ByteArray
    fun submit(ticket: Long, token: ByteArray, nowMs: Long): LifecycleResult
    fun probe(ticket: Long, credential: ByteBuffer, credentialLength: Int, nowMs: Long): LifecycleResult
    fun workDone(ticket: Long, work: Int, status: Int, revision: Int, bytes: ByteArray, nowMs: Long): LifecycleResult
    fun biometricDone(ticket: Long, revision: Int, outcome: Int, nowMs: Long): LifecycleResult
    fun step(ticket: Long, nowMs: Long): LifecycleResult
    fun cancel(ticket: Long, reason: Int, nowMs: Long): LifecycleResult
    fun ackAction(ticket: Long, revision: Int, nowMs: Long): LifecycleResult
}

internal object RustSettingsNative : NativeSettingsBackend {
    private fun lifecycle(packet: ByteArray?): LifecycleResult = try {
        LifecycleResult.decode(packet)
    } finally { packet?.fill(0) }

    override fun begin(ticket: Long, operation: Int, target: Int, session: ByteArray, nowMs: Long, facts: Int, clock: ByteArray) =
        lifecycle(NativeBridge.settingsBegin(ticket, operation, target, session, nowMs, facts, clock))
    override fun snapshot(ticket: Long): NativeSettingsSnapshot {
        val p = NativeBridge.settingsSnapshot(ticket)
        return try { NativeSettingsSnapshot.decode(p) } finally { p?.fill(0) }
    }
    override fun prompt(ticket: Long): NativeSettingsPrompt {
        val p = NativeBridge.settingsPrompt(ticket)
        return try { NativeSettingsPrompt.decode(p) } finally { p?.fill(0) }
    }
    override fun work(ticket: Long): NativeSettingsWork {
        val p = NativeBridge.settingsWork(ticket) ?: throw VaultFailure(VaultFailureCode.NATIVE)
        try {
            if (p.size < 20) throw VaultFailure(VaultFailureCode.NATIVE)
            val b = ByteBuffer.wrap(p).order(ByteOrder.BIG_ENDIAN)
            val status = b.int; val work = b.int; val rev = b.int; b.int
            val len = b.int
            if (len < 0 || len != b.remaining() || len > 128) throw VaultFailure(VaultFailureCode.NATIVE)
            return NativeSettingsWork(status, work, rev, ByteArray(len).also(b::get))
        } finally { p.fill(0) }
    }
    override fun token(ticket: Long): ByteArray {
        val p = NativeBridge.settingsToken(ticket) ?: throw VaultFailure(VaultFailureCode.NATIVE)
        try {
            if (p.size != 36) throw VaultFailure(VaultFailureCode.NATIVE)
            val b = ByteBuffer.wrap(p).order(ByteOrder.BIG_ENDIAN)
            if (b.int != VaultStatusCode.OK) throw VaultFailure(VaultFailureCode.NATIVE)
            val tok = ByteArray(32).also(b::get)
            if (tok.all { it == 0.toByte() }) { tok.fill(0); throw VaultFailure(VaultFailureCode.NATIVE) }
            return tok
        } finally { p.fill(0) }
    }
    override fun submit(ticket: Long, token: ByteArray, nowMs: Long) =
        lifecycle(NativeBridge.settingsSubmit(ticket, token, nowMs))
    override fun probe(ticket: Long, credential: ByteBuffer, credentialLength: Int, nowMs: Long) =
        lifecycle(NativeBridge.settingsProbe(ticket, credential, credentialLength, nowMs))
    override fun workDone(ticket: Long, work: Int, status: Int, revision: Int, bytes: ByteArray, nowMs: Long) =
        lifecycle(NativeBridge.settingsWorkDone(ticket, work, status, revision, bytes, nowMs))
    override fun biometricDone(ticket: Long, revision: Int, outcome: Int, nowMs: Long) =
        lifecycle(NativeBridge.settingsBiometricDone(ticket, revision, outcome, nowMs))
    override fun step(ticket: Long, nowMs: Long) =
        lifecycle(NativeBridge.settingsStep(ticket, nowMs))
    override fun cancel(ticket: Long, reason: Int, nowMs: Long) =
        lifecycle(NativeBridge.settingsCancel(ticket, reason, nowMs))
    override fun ackAction(ticket: Long, revision: Int, nowMs: Long) =
        lifecycle(NativeBridge.settingsAckAction(ticket, revision, nowMs))
}

internal interface NativeSettingsEffects {
    fun writePolicy(identity: ByteArray, target: Int): Boolean
    /** Returns SettingsWorkResult (OK, FAILED, UNCERTAIN). */
    fun bindBiometric(identity: ByteArray): Int
    fun retireBiometric(identity: ByteArray): Boolean
    fun presentSettingsBiometric(operation: Int, identity: ByteArray, completed: (Int) -> Unit): AutoCloseable?
}

/** Thin relay for Rust `vault_settings_*`. Reuses S6a's `NativeCredentialEffects`
 * and `PrivateWorkEffects`; holds no second deadline, no fallback table and no
 * policy decision. `retryDelayMs` alone decides waits; `RELEASE_PENDING` holds
 * outcome delivery until clear. */
internal class NativeSettingsOperation(
    private val workEffects: PrivateWorkEffects,
    val operationId: String,
    private val initialReply: (CredentialOperationStep) -> Unit,
    private val current: () -> Boolean,
    private val safe: () -> Boolean,
    private val protect: () -> Unit,
    private val revoked: (String, String) -> Unit,
    private val cancelParent: () -> Unit,
    private val settled: (NativeSettingsOperation) -> Unit,
    private val effects: NativeCredentialEffects,
    private val settingsEffects: NativeSettingsEffects,
    private val backend: NativeSettingsBackend = RustSettingsNative,
    private val onTerminal: (Int) -> Unit,
) {
    private val work = workEffects.begin(PrivateWorkCode.CREDENTIAL) { reason ->
        retire(when (reason) {
            PrivateWorkRetirement.LOCK -> "lock"
            PrivateWorkRetirement.BACKGROUND, PrivateWorkRetirement.INACTIVE -> "background"
            else -> "selectionReplaced"
        })
    } ?: throw VaultFailure(VaultFailureCode.BUSY)
    val ticket: Long get() = work.ticket

    private var started = false
    private var disposed = false
    private var workerBusy = false
    private var dispatching = false
    private var terminalDone = false
    private var terminalConfirmed = true
    private var terminalAcked = false
    private var promptOpen: AutoCloseable? = null
    private var promptRevision = -1
    private var retryTimer: AutoCloseable? = null
    private var retryWaitMs = 0L
    private var pendingCancelReason: Int? = null
    private var issuedToken: ByteArray? = null
    private var pendingStepReply: ((CredentialOperationStep) -> Unit)? = null
    private val credential = ByteBuffer.allocateDirect(64)
    private var credentialLength = 0
    private var lastOperation = 0
    private var lastIdentity: ByteArray? = null

    val hasPrivateWork: Boolean get() = !terminalDone && !disposed

    fun start(operation: Int, target: Int, session: ByteArray) {
        check(!started)
        started = true
        lastOperation = operation
        val res = try {
            backend.begin(ticket, operation, target, session, effects.now(), effects.facts(), effects.clock())
        } catch (_: Exception) {
            LifecycleResult.lost
        } finally { session.fill(0) }
        if (res.status != VaultStatusCode.OK && res.reply == SettingsOutcome.NONE) {
            dispatch()
            return
        }
        effects.apply(res)
        dispatch()
    }

    fun nativeChanged() = dispatch()
    fun resume() { if (!disposed && !terminalDone) dispatch() }

    fun retire(reason: String) {
        if (disposed || terminalDone) return
        clearCredential()
        clearToken()
        runCatching { promptOpen?.close() }; promptOpen = null
        val code = when (reason) {
            "lock" -> SettingsReason.LOCK
            "background" -> SettingsReason.BACKGROUND
            "expired" -> SettingsReason.EXPIRED
            "detached" -> SettingsReason.DETACHED
            "capture" -> SettingsReason.CAPTURE
            else -> SettingsReason.USER
        }
        startCancel(code)
    }

    fun submit(command: CredentialOperationCommand.Submit, reply: (CredentialOperationStep) -> Unit) {
        val tok = issuedToken
        if (disposed || terminalDone || tok == null || !tok.contentEquals(command.token)) {
            command.token.fill(0); command.primary.fill(0); command.confirmation?.fill(0)
            reply(staleStep(operationId)); return
        }
        clearToken()
        command.token.fill(0)
        command.confirmation?.fill(0)
        if (!safe() || !current() || command.primary.size > 64) {
            command.primary.fill(0)
            reply(staleStep(operationId))
            retire("background")
            return
        }
        credential.clear()
        credential.put(command.primary)
        credentialLength = command.primary.size
        command.primary.fill(0)
        pendingStepReply = reply
        val res = try { backend.submit(ticket, tok, effects.now()) }
        catch (_: Exception) { LifecycleResult.lost }
        effects.apply(res)
        dispatch()
    }

    fun revoke(reply: (CredentialOperationStep) -> Unit) {
        pendingStepReply = reply
        retire("user")
    }

    fun close() {
        if (disposed) return
        disposed = true
        clearRetry()
        clearCredential()
        clearToken()
        lastIdentity?.fill(0)
        lastIdentity = null
        runCatching { promptOpen?.close() }; promptOpen = null
        promptRevision = -1
        runCatching { work.end(terminalConfirmed) }
        settled(this)
    }

    private fun clearToken() {
        issuedToken?.fill(0)
        issuedToken = null
    }

    private fun clearCredential() {
        if (credentialLength == 0) return
        credential.clear()
        repeat(64) { credential.put(0) }
        credential.clear()
        credentialLength = 0
    }

    private fun clearRetry() {
        runCatching { retryTimer?.close() }
        retryTimer = null
        retryWaitMs = 0L
    }

    private fun scheduleRetry(delayMs: Long) {
        if (retryTimer != null && retryWaitMs == delayMs) return
        clearRetry()
        retryWaitMs = delayMs
        retryTimer = effects.schedule(delayMs) {
            retryTimer = null
            retryWaitMs = 0L
            if (!disposed) {
                effects.wake()
                dispatch()
            }
        }
    }

    private fun dispatch() {
        if (disposed || dispatching || !started || workerBusy || terminalDone) return
        dispatching = true
        try {
            val snap = try { backend.snapshot(ticket) } catch (_: Exception) {
                startCancel(SettingsReason.USER); return
            }
            if (snap.ticket != ticket) {
                finish(if (snap.outcome != SettingsOutcome.NONE) snap.outcome else SettingsOutcome.STORAGE)
                return
            }
            if (snap.retryDelayMs > 0L) {
                scheduleRetry(snap.retryDelayMs)
                return
            }
            clearRetry()
            if (snap.action == 0) {
                if (snap.outcome != SettingsOutcome.NONE) {
                    if (snap.releasePending) return
                    if (!terminalAcked) {
                        terminalAcked = true
                        val ack = try { backend.ackAction(ticket, snap.revision, effects.now()) }
                        catch (_: Exception) { LifecycleResult.lost }
                        effects.apply(ack)
                    }
                    finish(snap.outcome)
                }
                return
            }
            if (snap.action != SettingsAction.PROBE) clearCredential()
            when (snap.action) {
                SettingsAction.POLICY_READ, SettingsAction.BIOMETRIC_BIND,
                SettingsAction.ROOT_READ, SettingsAction.POLICY_WRITE,
                SettingsAction.RETIRE_ENROLLMENT, SettingsAction.STEP ->
                    runWorkerAction(snap.action, snap.revision, snap.target)
                SettingsAction.BIOMETRIC_PROMPT -> runBiometricPrompt(snap.revision)
                SettingsAction.CREDENTIAL_PROMPT -> issueCredentialPrompt(snap.revision)
                SettingsAction.PROBE -> runProbe(snap.revision)
                SettingsAction.CANCEL -> startCancel(SettingsReason.EXPIRED)
                else -> startCancel(SettingsReason.USER)
            }
        } finally { dispatching = false }
    }

    private fun runWorkerAction(action: Int, revision: Int, target: Int) {
        workerBusy = true
        val ok = runCatching {
            effects.worker {
                val res = try {
                    if (action == SettingsAction.STEP) {
                        backend.step(ticket, effects.now())
                    } else {
                        backend.work(ticket).use { w ->
                            when (w.work) {
                                SettingsWork.POLICY_READ -> {
                                    if (w.bytes.size == 17) {
                                        lastIdentity?.fill(0)
                                        lastIdentity = w.bytes.copyOf()
                                    }
                                    val bytes = runCatching { effects.readPolicy(w.bytes) }.getOrNull()
                                    if (bytes == null) {
                                        backend.workDone(ticket, w.work, SettingsWorkResult.UNREADABLE, revision, ByteArray(0), effects.now())
                                    } else {
                                        try { backend.workDone(ticket, w.work, SettingsWorkResult.OK, revision, bytes, effects.now()) }
                                        finally { bytes.fill(0) }
                                    }
                                }
                                SettingsWork.ROOT_READ -> {
                                    val root = runCatching { effects.readRoot(null) }.getOrNull()
                                    if (root == null) {
                                        backend.workDone(ticket, w.work, SettingsWorkResult.FAILED, revision, ByteArray(0), effects.now())
                                    } else {
                                        try { backend.workDone(ticket, w.work, SettingsWorkResult.OK, revision, root, effects.now()) }
                                        finally { root.fill(0) }
                                    }
                                }
                                SettingsWork.BIOMETRIC_BIND -> {
                                    val status = settingsEffects.bindBiometric(w.bytes)
                                    backend.workDone(ticket, w.work, status, revision, ByteArray(0), effects.now())
                                }
                                SettingsWork.BIOMETRIC_RETIRE -> {
                                    val status = if (settingsEffects.retireBiometric(w.bytes)) SettingsWorkResult.OK else SettingsWorkResult.FAILED
                                    backend.workDone(ticket, w.work, status, revision, ByteArray(0), effects.now())
                                }
                                SettingsWork.POLICY_WRITE -> {
                                    val ok = if (w.bytes.size == 18) {
                                        val identity = w.bytes.copyOfRange(0, 17)
                                        try { settingsEffects.writePolicy(identity, w.bytes[17].toInt()) }
                                        finally { identity.fill(0) }
                                    } else false
                                    val status = if (ok) SettingsWorkResult.OK else SettingsWorkResult.FAILED
                                    backend.workDone(ticket, w.work, status, revision, ByteArray(0), effects.now())
                                }
                                else -> backend.workDone(ticket, w.work, SettingsWorkResult.FAILED, revision, ByteArray(0), effects.now())
                            }
                        }
                    }
                } catch (_: Exception) {
                    LifecycleResult.lost
                }
                effects.main {
                    workerBusy = false
                    val queued = pendingCancelReason.also { pendingCancelReason = null }
                    if (res.status != VaultStatusCode.OK && res.reply == SettingsOutcome.NONE) {
                        // Read snapshot before deciding after a panic STORAGE reply.
                        dispatch()
                    } else {
                        effects.apply(res)
                        if (queued != null && !terminalDone) startCancel(queued) else dispatch()
                    }
                }
            }
        }.isSuccess
        if (!ok) {
            workerBusy = false
            finish(SettingsOutcome.CLEANUP_UNCERTAIN)
        }
    }

    private fun runBiometricPrompt(revision: Int) {
        if (promptRevision == revision && promptOpen != null) return
        if (!safe() || !current()) {
            startCancel(SettingsReason.BACKGROUND)
            return
        }
        val identity = lastIdentity?.copyOf() ?: ByteArray(0)
        promptRevision = revision
        promptOpen = settingsEffects.presentSettingsBiometric(lastOperation, identity) { outcome ->
            effects.main {
                identity.fill(0)
                if (promptRevision == revision) {
                    promptOpen = null
                    promptRevision = -1
                }
                if (disposed || terminalDone) return@main
                val res = try { backend.biometricDone(ticket, revision, outcome, effects.now()) }
                catch (_: Exception) { LifecycleResult.lost }
                effects.apply(res)
                dispatch()
            }
        }
    }

    private fun issueCredentialPrompt(revision: Int) {
        if (!safe() || !current()) {
            startCancel(SettingsReason.BACKGROUND)
            return
        }
        val prompt = try { backend.prompt(ticket) } catch (_: Exception) {
            startCancel(SettingsReason.USER); return
        }
        val tok = try { backend.token(ticket) } catch (_: Exception) {
            startCancel(SettingsReason.USER); return
        }
        clearToken()
        issuedToken = tok
        val method = if (prompt.method == CredentialMethod.PASSWORD) WalletCredentialMethod.PASSWORD
            else WalletCredentialMethod.PIN
        val feedback = when (prompt.feedback) {
            SettingsFeedback.MISMATCH -> "mismatch"
            SettingsFeedback.DUPLICATE -> "duplicate"
            else -> "none"
        }
        val step = CredentialOperationStep.Need(
            operationId, "authorize", method, prompt.delayMs, tok.copyOf(), feedback,
        )
        val ack = try { backend.ackAction(ticket, revision, effects.now()) }
        catch (_: Exception) { LifecycleResult.lost }
        effects.apply(ack)
        val target = pendingStepReply.also { pendingStepReply = null } ?: initialReply
        target(step)
    }

    private fun runProbe(revision: Int) {
        workerBusy = true
        val ok = runCatching {
            effects.worker {
                val res = try {
                    backend.probe(ticket, credential, credentialLength, effects.now())
                } catch (_: Exception) {
                    LifecycleResult.lost
                }
                effects.main {
                    workerBusy = false
                    effects.apply(res)
                    val queued = pendingCancelReason.also { pendingCancelReason = null }
                    if (queued != null && !terminalDone) {
                        clearCredential()
                        startCancel(queued)
                    } else dispatch()
                }
            }
        }.isSuccess
        if (!ok) {
            clearCredential()
            workerBusy = false
            finish(SettingsOutcome.CLEANUP_UNCERTAIN)
        }
    }

    private fun startCancel(reason: Int) {
        if (disposed || terminalDone) return
        if (workerBusy) {
            pendingCancelReason = reason
            return
        }
        workerBusy = true
        val ok = runCatching {
            effects.worker {
                val res = try { backend.cancel(ticket, reason, effects.now()) }
                catch (_: Exception) { LifecycleResult.lost }
                effects.main {
                    workerBusy = false
                    pendingCancelReason = null
                    effects.apply(res)
                    dispatch()
                }
            }
        }.isSuccess
        if (!ok) {
            workerBusy = false
            finish(SettingsOutcome.CLEANUP_UNCERTAIN)
        }
    }

    private fun finish(outcome: Int) {
        if (terminalDone) return
        terminalDone = true
        terminalConfirmed = outcome != SettingsOutcome.CLEANUP_UNCERTAIN && outcome != SettingsOutcome.STORAGE
        clearRetry()
        clearCredential()
        clearToken()
        lastIdentity?.fill(0)
        lastIdentity = null
        runCatching { promptOpen?.close() }; promptOpen = null
        promptRevision = -1
        val step = if (outcome == SettingsOutcome.COMPLETED) {
            CredentialOperationStep.Done(operationId, "completed", null, false, mapOf("version" to 1, "status" to "configured"))
        } else {
            CredentialOperationStep.Failed(operationId, settingsFailure(outcome))
        }
        pendingStepReply?.also { pendingStepReply = null }?.invoke(step)
        onTerminal(outcome)
        close()
    }

    private fun staleStep(id: String) =
        CredentialOperationStep.Failed(id, CredentialOperationFailure.STALE_OPERATION)

    private fun settingsFailure(outcome: Int): CredentialOperationFailure = when (outcome) {
        SettingsOutcome.CANCELLED, SettingsOutcome.ABSENT, SettingsOutcome.STALE,
        SettingsOutcome.STALE_OPERATION -> CredentialOperationFailure.STALE_OPERATION
        SettingsOutcome.BUSY -> CredentialOperationFailure.BUSY
        SettingsOutcome.INACTIVE -> CredentialOperationFailure.INACTIVE
        SettingsOutcome.EXPIRED -> CredentialOperationFailure.EXPIRED
        SettingsOutcome.UNAVAILABLE -> CredentialOperationFailure.UNAVAILABLE
        SettingsOutcome.DENIED -> CredentialOperationFailure.DENIED
        SettingsOutcome.INVALID_REQUEST -> CredentialOperationFailure.INVALID_REQUEST
        else -> CredentialOperationFailure.CLEANUP_UNCERTAIN
    }
}
