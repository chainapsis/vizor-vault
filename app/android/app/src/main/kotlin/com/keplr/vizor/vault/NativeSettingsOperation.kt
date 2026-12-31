package com.keplr.vizor.vault

import java.nio.ByteBuffer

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
    fun toSlot() = SlotSnapshot(ticket, action, revision, outcome, releasePending, retryDelayMs)

    companion object {
        fun decode(packet: ByteArray?): NativeSettingsSnapshot {
            val b = SettingsSnapshotPacket.decode(packet) ?: throw IllegalStateException("settings snapshot")
            return NativeSettingsSnapshot(
                ticket = b.ticket,
                operation = b.operation,
                action = b.action,
                target = b.target,
                revision = b.revision,
                outcome = b.outcome,
                flags = b.flags,
                retryDelayMs = b.retryDelayMs,
            )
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
            val b = SettingsPromptPacket.decode(packet) ?: throw IllegalStateException("settings prompt")
            return NativeSettingsPrompt(
                method = b.method,
                feedback = b.feedback,
                delayMs = b.delayMs,
            )
        }
    }
}

internal interface NativeSettingsBackend {
    fun begin(ticket: Long, operation: Int, target: Int, session: ByteArray, nowMs: Long, facts: Int, clock: ByteArray): LifecycleResult
    fun snapshot(ticket: Long): NativeSettingsSnapshot
    fun prompt(ticket: Long): NativeSettingsPrompt
    fun work(ticket: Long): NativeSlotWork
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
    override fun begin(ticket: Long, operation: Int, target: Int, session: ByteArray, nowMs: Long, facts: Int, clock: ByteArray) =
        decodeSlotLifecycle(NativeBridge.settingsBegin(ticket, operation, target, session, nowMs, facts, clock))
    override fun snapshot(ticket: Long): NativeSettingsSnapshot {
        val p = NativeBridge.settingsSnapshot(ticket)
        return try { NativeSettingsSnapshot.decode(p) } finally { p?.fill(0) }
    }
    override fun prompt(ticket: Long): NativeSettingsPrompt {
        val p = NativeBridge.settingsPrompt(ticket)
        return try { NativeSettingsPrompt.decode(p) } finally { p?.fill(0) }
    }
    override fun work(ticket: Long): NativeSlotWork = NativeSlotWork.decode(NativeBridge.settingsWork(ticket))
    override fun token(ticket: Long): ByteArray {
        val p = NativeBridge.settingsToken(ticket) ?: throw VaultFailure(VaultFailureCode.NATIVE)
        try {
            if (p.size != 36) throw VaultFailure(VaultFailureCode.NATIVE)
            val b = p.packetReader()
            if (b.int != VaultStatusCode.OK) throw VaultFailure(VaultFailureCode.NATIVE)
            val tok = ByteArray(32).also(b::get)
            if (tok.all { it == 0.toByte() }) { tok.fill(0); throw VaultFailure(VaultFailureCode.NATIVE) }
            return tok
        } finally { p.fill(0) }
    }
    override fun submit(ticket: Long, token: ByteArray, nowMs: Long) =
        decodeSlotLifecycle(NativeBridge.settingsSubmit(ticket, token, nowMs))
    override fun probe(ticket: Long, credential: ByteBuffer, credentialLength: Int, nowMs: Long) =
        decodeSlotLifecycle(NativeBridge.settingsProbe(ticket, credential, credentialLength, nowMs))
    override fun workDone(ticket: Long, work: Int, status: Int, revision: Int, bytes: ByteArray, nowMs: Long) =
        decodeSlotLifecycle(NativeBridge.settingsWorkDone(ticket, work, status, revision, bytes, nowMs))
    override fun biometricDone(ticket: Long, revision: Int, outcome: Int, nowMs: Long) =
        decodeSlotLifecycle(NativeBridge.settingsBiometricDone(ticket, revision, outcome, nowMs))
    override fun step(ticket: Long, nowMs: Long) =
        decodeSlotLifecycle(NativeBridge.settingsStep(ticket, nowMs))
    override fun cancel(ticket: Long, reason: Int, nowMs: Long) =
        decodeSlotLifecycle(NativeBridge.settingsCancel(ticket, reason, nowMs))
    override fun ackAction(ticket: Long, revision: Int, nowMs: Long) =
        decodeSlotLifecycle(NativeBridge.settingsAckAction(ticket, revision, nowMs))
}

internal interface NativeSettingsEffects {
    fun writePolicy(identity: ByteArray, target: Int): Boolean
    /** Returns SettingsWorkResult (OK, FAILED, UNCERTAIN). */
    fun bindBiometric(identity: ByteArray): Int
    fun retireBiometric(identity: ByteArray): Boolean
    fun presentSettingsBiometric(operation: Int, identity: ByteArray, completed: (Int) -> Unit): AutoCloseable?
}

/** Thin relay for Rust `vault_settings_*`. */
internal class NativeSettingsOperation(
    workEffects: PrivateWorkEffects,
    val operationId: String,
    private val initialReply: (CredentialOperationStep) -> Unit,
    private val current: () -> Boolean,
    private val safe: () -> Boolean,
    private val protect: () -> Unit,
    private val settingsFinished: (CredentialOperationStep, String?) -> Unit,
    private val cancelParent: () -> Unit,
    private val settled: (NativeSettingsOperation) -> Unit,
    effects: NativeCredentialEffects,
    private val settingsEffects: NativeSettingsEffects,
    private val backend: NativeSettingsBackend = RustSettingsNative,
    private val onTerminal: (Int) -> Unit,
) : NativeSlotOperation(
    workEffects, effects,
    SettingsOutcome.NONE, SettingsOutcome.STORAGE, SettingsOutcome.CLEANUP_UNCERTAIN,
    { @Suppress("UNCHECKED_CAST") settled(it as NativeSettingsOperation) },
) {
    override val slotOperation: String get() = operationId
    private var promptOpen: AutoCloseable? = null
    private var promptRevision = -1
    private var issuedToken: ByteArray? = null
    private var promptSent = false
    private var pendingStepReply: ((CredentialOperationStep) -> Unit)? = null
    private val credential = ByteBuffer.allocateDirect(64)
    private var credentialLength = 0
    private var lastOperation = 0
    private var lastIdentity: ByteArray? = null

    fun start(operation: Int, target: Int, session: ByteArray) {
        check(!started)
        lastOperation = operation
        val res = try {
            backend.begin(ticket, operation, target, session, effects.now(), effects.facts(), effects.clock())
        } catch (_: Exception) { LifecycleResult.lost }
        finally { session.fill(0) }
        handleBegin(res, SettingsOutcome.CANCELLED..SettingsOutcome.DENIED, SettingsOutcome.INVALID_REQUEST)
    }

    override fun retire(reason: String) {
        if (disposed || terminalDone) return
        clearCredential(); clearToken()
        runCatching { promptOpen?.close() }; promptOpen = null; promptRevision = -1
        startCancel(cancelReasonFor(reason))
    }

    fun retryBiometric(token: ByteArray, reply: (CredentialOperationStep) -> Unit) {
        val issued = issuedToken
        if (disposed || terminalDone || issued == null || !issued.contentEquals(token) ||
            lastOperation != SettingsOperation.POLICY || pendingStepReply != null ||
            runCatching { biometricRetryFeedback(backend.prompt(ticket).feedback) }.getOrNull() == null) {
            reply(CredentialOperationStep.Failed(operationId, CredentialOperationFailure.STALE_OPERATION)); return
        }
        pendingStepReply = reply
        clearToken()
        if (!current()) { retire("background"); return }
        // Consume the one-use retry now. Rust holds the prompt until the window is safe.
        val result = try { backend.submit(ticket, token, effects.now()) }
        catch (_: Exception) { LifecycleResult.lost }
        relay.apply(result)
        if (result.status != VaultStatusCode.OK || result.reply != SettingsOutcome.NONE) retire("user")
        else dispatch()
    }

    override fun submit(command: CredentialOperationCommand.Submit, reply: (CredentialOperationStep) -> Unit) {
        val tok = issuedToken
        if (disposed || terminalDone || tok == null || !tok.contentEquals(command.token)) {
            command.token.fill(0); command.primary.fill(0); command.confirmation?.fill(0)
            reply(CredentialOperationStep.Failed(operationId, CredentialOperationFailure.STALE_OPERATION)); return
        }
        command.token.fill(0); command.confirmation?.fill(0)
        if (!safe() || !current() || command.primary.size > 64 ||
            runCatching { biometricRetryFeedback(backend.prompt(ticket).feedback) != null }.getOrDefault(true)) {
            clearToken(); command.primary.fill(0)
            reply(CredentialOperationStep.Failed(operationId, CredentialOperationFailure.STALE_OPERATION))
            retire("background"); return
        }
        credential.clear(); credential.put(command.primary); credentialLength = command.primary.size
        command.primary.fill(0)
        pendingStepReply = reply
        issuedToken = null
        val res = try { backend.submit(ticket, tok, effects.now()) }
        catch (_: Exception) { LifecycleResult.lost }
        finally { tok.fill(0) }
        relay.apply(res); dispatch()
    }

    override fun revoke(reply: (CredentialOperationStep) -> Unit) {
        pendingStepReply = reply; retire("user")
    }

    override fun onCleanup() {
        clearCredential(); clearToken()
        lastIdentity?.fill(0); lastIdentity = null
        runCatching { promptOpen?.close() }; promptOpen = null; promptRevision = -1
    }

    override fun cancelReasonFor(reason: String): Int = when (reason) {
        "lock" -> SettingsReason.LOCK
        "background" -> SettingsReason.BACKGROUND
        "expired" -> SettingsReason.EXPIRED
        "detached" -> SettingsReason.DETACHED
        "capture" -> SettingsReason.CAPTURE
        else -> SettingsReason.USER
    }

    override fun readSnapshot(): SlotSnapshot = backend.snapshot(ticket).toSlot()
    override fun ackTerminal(revision: Int) = backend.ackAction(ticket, revision, effects.now())
    override fun cancelCall(reason: Int) = backend.cancel(ticket, reason, effects.now())
    override fun onFinish(outcome: Int) {
        val step = if (outcome == SettingsOutcome.COMPLETED) {
            CredentialOperationStep.Done(operationId, "completed", null, false, mapOf("version" to 1, "status" to "configured"))
        } else if (outcome == SettingsOutcome.CANCELLED || outcome == SettingsOutcome.ABSENT) {
            CredentialOperationStep.Done(operationId, "cancelled", null, false, null)
        } else {
            CredentialOperationStep.Failed(operationId, settingsFailure(outcome))
        }
        val pending = pendingStepReply.also { pendingStepReply = null }
        val reason = when {
            !promptSent || pending != null || outcome == SettingsOutcome.COMPLETED -> null
            outcome == SettingsOutcome.EXPIRED -> "expired"
            else -> "user"
        }
        settingsFinished(step, reason)
        pending?.invoke(step)
        onTerminal(outcome)
    }

    override fun onSnapshot(snap: SlotSnapshot) {
        if (snap.action != SettingsAction.PROBE && snap.action != SettingsAction.ROOT_READ) clearCredential()
    }

    override fun dispatchAction(snap: SlotSnapshot) {
        when (snap.action) {
            SettingsAction.POLICY_READ, SettingsAction.BIOMETRIC_BIND,
            SettingsAction.ROOT_READ, SettingsAction.POLICY_WRITE,
            SettingsAction.RETIRE_ENROLLMENT, SettingsAction.STEP ->
                runWorkerAction(snap.action, snap.revision)
            SettingsAction.BIOMETRIC_PROMPT -> runBiometricPrompt(snap.revision)
            SettingsAction.CREDENTIAL_PROMPT -> issueCredentialPrompt(snap.revision)
            SettingsAction.PROBE -> runWorker({ backend.probe(ticket, credential, credentialLength, effects.now()) }) { res ->
                relay.apply(res)
                val queued = pendingCancelReason.also { pendingCancelReason = null }
                if (queued != null && !terminalDone) { clearCredential(); startCancel(queued) } else dispatch()
            }
            SettingsAction.CANCEL -> startCancel(SettingsReason.EXPIRED)
            else -> startCancel(SettingsReason.USER)
        }
    }

    private fun runWorkerAction(action: Int, revision: Int) = runWorker({
        if (action == SettingsAction.STEP) backend.step(ticket, effects.now())
        else backend.work(ticket).use { w ->
            when (w.work) {
                SettingsWork.POLICY_READ -> {
                    if (w.bytes.size == 17) { lastIdentity?.fill(0); lastIdentity = w.bytes.copyOf() }
                    val bytes = runCatching { effects.readPolicy(w.bytes) }.getOrNull()
                    if (bytes == null) backend.workDone(ticket, w.work, SettingsWorkResult.UNREADABLE, revision, ByteArray(0), effects.now())
                    else relay.withErasedBytes(bytes) { backend.workDone(ticket, w.work, SettingsWorkResult.OK, revision, it, effects.now()) }
                }
                SettingsWork.ROOT_READ -> {
                    val root = runCatching { effects.readRoot(null) }.getOrNull()
                    if (root == null) backend.workDone(ticket, w.work, SettingsWorkResult.FAILED, revision, ByteArray(0), effects.now())
                    else relay.withErasedBytes(root) { backend.workDone(ticket, w.work, SettingsWorkResult.OK, revision, it, effects.now()) }
                }
                SettingsWork.BIOMETRIC_BIND ->
                    backend.workDone(ticket, w.work, settingsEffects.bindBiometric(w.bytes), revision, ByteArray(0), effects.now())
                SettingsWork.BIOMETRIC_RETIRE ->
                    backend.workDone(ticket, w.work, if (settingsEffects.retireBiometric(w.bytes)) SettingsWorkResult.OK else SettingsWorkResult.FAILED, revision, ByteArray(0), effects.now())
                SettingsWork.POLICY_WRITE -> {
                    val ok = w.bytes.size == 18 && w.bytes.copyOfRange(0, 17).let { id ->
                        try { settingsEffects.writePolicy(id, w.bytes[17].toInt()) } finally { id.fill(0) }
                    }
                    backend.workDone(ticket, w.work, if (ok) SettingsWorkResult.OK else SettingsWorkResult.FAILED, revision, ByteArray(0), effects.now())
                }
                else -> backend.workDone(ticket, w.work, SettingsWorkResult.FAILED, revision, ByteArray(0), effects.now())
            }
        }
    }, ::completeWorker)

    private fun runBiometricPrompt(revision: Int) {
        if (promptRevision == revision) return
        if (!current()) { startCancel(SettingsReason.BACKGROUND); return }
        if (!safe()) return
        val identity = lastIdentity?.copyOf() ?: ByteArray(0)
        promptRevision = revision
        val backdrop = effects.showBiometric(operationId)
        val signal = try {
            settingsEffects.presentSettingsBiometric(lastOperation, identity) { outcome ->
                effects.main {
                    backdrop.close()
                    identity.fill(0)
                    if (disposed || terminalDone || promptRevision != revision) return@main
                    promptOpen = null
                    promptRevision = -1
                    val res = try { backend.biometricDone(ticket, revision, outcome, effects.now()) }
                    catch (_: Exception) { LifecycleResult.lost }
                    relay.apply(res); dispatch()
                }
            }
        } catch (_: Exception) {
            backdrop.close()
            identity.fill(0)
            startCancel(SettingsReason.USER)
            return
        }
        if (promptRevision == revision && !terminalDone) {
            promptOpen = AutoCloseable { backdrop.close(); identity.fill(0); signal?.close() }
        } else runCatching { signal?.close() }
    }

    private fun issueCredentialPrompt(revision: Int) {
        if (!current()) { startCancel(SettingsReason.BACKGROUND); return }
        if (!safe()) return // Keep this revision unacknowledged for resume().
        val prompt = try { backend.prompt(ticket) } catch (_: Exception) { startCancel(SettingsReason.USER); return }
        val tok = try { backend.token(ticket) } catch (_: Exception) { startCancel(SettingsReason.USER); return }
        clearToken(); issuedToken = tok
        val method = if (prompt.method == CredentialMethod.PASSWORD) WalletCredentialMethod.PASSWORD else WalletCredentialMethod.PIN
        val feedback = when (prompt.feedback) {
            SettingsFeedback.MISMATCH -> "mismatch"
            SettingsFeedback.DUPLICATE -> "duplicate"
            else -> biometricRetryFeedback(prompt.feedback) ?: "none"
        }
        val step = CredentialOperationStep.Need(operationId, "authorize", method, prompt.delayMs, tok.copyOf(), feedback)
        val ack = try { backend.ackAction(ticket, revision, effects.now()) } catch (_: Exception) { LifecycleResult.lost }
        relay.apply(ack)
        val reply = pendingStepReply.also { pendingStepReply = null } ?: initialReply
        promptSent = true
        reply(step)
    }

    private fun clearToken() { issuedToken?.fill(0); issuedToken = null }
    private fun clearCredential() {
        if (credentialLength == 0) return
        credential.clear(); repeat(64) { credential.put(0) }; credential.clear(); credentialLength = 0
    }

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
