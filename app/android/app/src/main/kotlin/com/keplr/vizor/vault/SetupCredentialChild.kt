package com.keplr.vizor.vault
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import java.nio.ByteBuffer
import java.util.concurrent.Executors
internal object AndroidSetupWork { private val worker = Executors.newSingleThreadExecutor()
    fun execute(block: () -> Unit) { worker.execute(block) } }
internal interface SetupCredentialEffects { fun now(): Long
    fun facts(): Int
    fun clock(): ByteArray
    fun worker(block: () -> Unit)
    fun main(block: () -> Unit)
    fun apply(result: LifecycleResult): LifecycleResult
    fun readRoot(profile: AndroidVaultProfile?): ByteArray
    fun schedule(delayMs: Long, block: () -> Unit): AutoCloseable
    fun wake() }
private class SetupSecretBuffer { val buffer: ByteBuffer = ByteBuffer.allocateDirect(64)
    var length = 0
        private set
    fun put(bytes: ByteArray) { if (bytes.size > buffer.capacity()) throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        buffer.clear(); buffer.put(bytes); buffer.flip(); length = bytes.size }
    fun clear() { buffer.clear(); while (buffer.hasRemaining()) buffer.put(0); buffer.clear(); length = 0 } }
internal class SetupCredentialChild( workEffects: PrivateWorkEffects, override val operation: String, initialReply: (CredentialOperationStep) -> Unit, private val current: () -> Boolean, private val safe: () -> Boolean, private val protect: () -> Unit, private val revoked: (String, String) -> Unit, private val cancelParent: () -> Unit, private val settled: (SetupCredentialChild) -> Unit = {}, private val effects: SetupCredentialEffects, private val backend: CredentialChildBackend = RustCredentialChildBackend { it }, ) : CredentialOperationSession { private val work = workEffects.begin(PrivateWorkCode.CREDENTIAL) { reason -> retire(when (reason) { PrivateWorkRetirement.LOCK -> "lock"
            PrivateWorkRetirement.BACKGROUND, PrivateWorkRetirement.INACTIVE -> "background" else -> "selectionReplaced"
        })
    } ?: throw VaultFailure(VaultFailureCode.BUSY)
    val ticket: Long get() = work.ticket
    private var pending: ((CredentialOperationStep) -> Unit)? = initialReply
    private var cancellationReply: ((CredentialOperationStep) -> Unit)? = null
    private var terminal: CredentialOperationStep? = null
    private var ownedValue: Map<String, Any?>? = null
    private var disposed = false
    private var retiring = false
    private var revocationNotified = false
    private var started = false
    private var requestParent = 0L
    private var requestMethod = WalletCredentialMethod.PIN
    private var requestProfile: AndroidVaultProfile? = null
    private var onRewind: (() -> Unit)? = null
    private var onTerminal: (() -> Unit)? = null
    private var dispatching = false
    private var workerBusy = false
    private var terminalNotified = false
    private var terminalAcked = false
    private var cleanupFailed = false
    private var completedFact = false
    private var cancelInFlight = false
    private var cancelHint: Int? = null
    private var beginFailed = false
    private var rewinding = false
    private var retryTimer: AutoCloseable? = null
    private var retryWait = 0L
    private var workEnded = false
    private val candidate = SetupSecretBuffer()
    private val credential = SetupSecretBuffer()
    override val hasPrivateWork: Boolean get() = terminal == null && !disposed
    override val completedSuccessfully: Boolean get() = completedFact
    val explicitUserRevoke: Boolean get() = retiring && cancelHint == null
    private fun apply(result: LifecycleResult): LifecycleResult = effects.apply(result)
    fun start(parent: Long, method: WalletCredentialMethod, profile: AndroidVaultProfile?, rewind: () -> Unit, terminal: () -> Unit) { check(!started && !disposed && this.terminal == null)
        onRewind = rewind; onTerminal = terminal
        beginOnly(parent, method, profile)
        dispatch() }
    fun beginOnly(parent: Long, method: WalletCredentialMethod, profile: AndroidVaultProfile?) { check(!started && !disposed && terminal == null)
        requestParent = parent; requestMethod = method; requestProfile = profile
        started = true
        val wasDispatching = dispatching
        dispatching = true
        try { val result = try { backend.begin(ticket, CredentialKind.SETUP, CredentialPurpose.SET, parent, if (method == WalletCredentialMethod.PIN) CredentialMethod.PIN else CredentialMethod.PASSWORD, ByteArray(0), ByteArray(0), effects.now(), effects.facts(), 0, effects.clock())
                } catch (_: Exception) { LifecycleResult.lost }
            apply(result)
            if (result.status != VaultStatusCode.OK || result.reply != CredentialOutcome.NONE) { beginFailed = true }
        } finally { dispatching = wasDispatching } }
    fun attach(rewind: () -> Unit, terminal: () -> Unit) { onRewind = rewind; onTerminal = terminal }
    fun cancelForFailure() { if (disposed || terminal != null) return
        startCancel(CredentialReason.USER) }
    fun nativeChanged() { dispatch() }
    private fun clearRetry() { runCatching { retryTimer?.close() }; retryTimer = null; retryWait = 0L }
    private fun scheduleRetry(delayMs: Long) { if (retryTimer != null && retryWait == delayMs) return
        clearRetry(); retryWait = delayMs
        try { retryTimer = effects.schedule(delayMs) { retryTimer = null; retryWait = 99
                if (!disposed && terminal == null) { effects.wake(); dispatch() } }
        } catch (_: Exception) { clearRetry() } }
    override fun submit(command: CredentialOperationCommand.Submit, reply: (CredentialOperationStep) -> Unit) {
        val wasDispatching = dispatching
        dispatching = true
        try { if (disposed || command.operation != operation || retiring || terminal != null || !current()) { reply(failed(CredentialOperationFailure.STALE_OPERATION)); return }
            if (pending != null) { reply(failed(CredentialOperationFailure.BUSY)); return }
            if (!started) { reply(failed(CredentialOperationFailure.STALE_OPERATION)); return }
            val prompt = try { backend.prompt(ticket) } catch (_: Exception) { reply(failed(CredentialOperationFailure.STALE_OPERATION)); return }
            val purpose = prompt.purpose
            val expectedCommit = purpose == CredentialPurpose.SET || purpose == CredentialPurpose.CONFIRM
            if (command.commit != expectedCommit) { deny(command, reply); return }
            val method = if (command.method == WalletCredentialMethod.PIN) CredentialMethod.PIN else CredentialMethod.PASSWORD
            if (method != prompt.method || command.method != requestMethod) { deny(command, reply); return }
            if (!safe()) { pending = reply
                val result = try { backend.cancel(ticket, CredentialReason.LOCK, effects.now()) } catch (_: Exception) { LifecycleResult.lost }
                apply(result); clearSecrets(); return }
            val result = try { backend.submit(ticket, command.token, effects.now()) } catch (_: Exception) { LifecycleResult.lost }
            val outcome = result.credentialOutcomeOrStorage()
            if (outcome != CredentialOutcome.NONE) {
                clearSecrets()
                apply(result)
                reply(failed(credentialOperationFailure(outcome)))
                if (outcome != CredentialOutcome.STALE_OPERATION && outcome != CredentialOutcome.INVALID_REQUEST)
                    startCancel(CredentialReason.USER)
                return
            }
            try { when { requestMethod == WalletCredentialMethod.PIN && purpose == CredentialPurpose.SET -> { if (command.confirmation != null) throw VaultFailure(VaultFailureCode.INVALID_INPUT)
                        candidate.put(command.primary); credential.clear() }
                    requestMethod == WalletCredentialMethod.PIN && purpose == CredentialPurpose.CONFIRM -> { if (command.confirmation != null) throw VaultFailure(VaultFailureCode.INVALID_INPUT)
                        credential.put(command.primary) }
                    requestMethod == WalletCredentialMethod.PASSWORD && purpose == CredentialPurpose.SET -> { val confirmation = command.confirmation ?: throw VaultFailure(VaultFailureCode.INVALID_INPUT)
                        credential.put(command.primary); candidate.put(confirmation)
                    } else -> throw VaultFailure(VaultFailureCode.INVALID_INPUT) }
            } catch (_: Exception) { clearSecrets(); reply(failed(CredentialOperationFailure.INVALID_REQUEST)); apply(result)
                startCancel(CredentialReason.USER); return }
            pending = reply
            apply(result)
        } finally { command.token.fill(0); command.primary.fill(0); command.confirmation?.fill(0)
            dispatching = wasDispatching
            if (!wasDispatching) dispatch() } }
    private fun deny(command: CredentialOperationCommand.Submit, reply: (CredentialOperationStep) -> Unit) { command.token.fill(0); command.primary.fill(0); command.confirmation?.fill(0)
        clearSecrets(); reply(failed(CredentialOperationFailure.DENIED))
        startCancel(CredentialReason.USER) }
    private fun credentialOperationFailure(reply: Int): CredentialOperationFailure = when (reply) { CredentialOutcome.EXPIRED -> CredentialOperationFailure.EXPIRED
        CredentialOutcome.BUSY -> CredentialOperationFailure.BUSY
        CredentialOutcome.INACTIVE -> CredentialOperationFailure.INACTIVE
        CredentialOutcome.DENIED, CredentialOutcome.CONSUMED -> CredentialOperationFailure.DENIED
        CredentialOutcome.INVALID_REQUEST, CredentialOutcome.INVALID_LEASE -> CredentialOperationFailure.INVALID_REQUEST
        CredentialOutcome.CLEANUP_UNCERTAIN, CredentialOutcome.STORAGE -> CredentialOperationFailure.CLEANUP_UNCERTAIN
        CredentialOutcome.CUSTODY_MISSING -> CredentialOperationFailure.CUSTODY_MISSING
        CredentialOutcome.CUSTODY_CORRUPT -> CredentialOperationFailure.CUSTODY_CORRUPT else -> CredentialOperationFailure.UNAVAILABLE }
    private fun failed(code: CredentialOperationFailure) = CredentialOperationStep.Failed(operation, code)
    override fun revoke(reply: (CredentialOperationStep) -> Unit) { terminal?.let { reply(it); return }
        if (disposed) { reply(failed(CredentialOperationFailure.STALE_OPERATION)); return }
        if (cancellationReply != null) { reply(failed(CredentialOperationFailure.BUSY)); return }
        cancellationReply = reply
        if (!started) { finish(failed(CredentialOperationFailure.STALE_OPERATION)); return }
        val prompt = runCatching { backend.prompt(ticket) }.getOrNull()
        if (requestMethod == WalletCredentialMethod.PIN && prompt?.purpose == CredentialPurpose.CONFIRM) { rewindAtConfirm(); return }
        clearSecrets()
        startCancel(CredentialReason.USER) }
    private fun rewindAtConfirm() { if (rewinding || terminal != null || disposed) return
        rewinding = true; clearRetry(); clearSecrets()
        try { val back = try { backend.promptDone(ticket, CredentialPromptDone.BACK, effects.now()) } catch (_: Exception) { LifecycleResult.lost }
            apply(back)
            val cancelled = try { backend.cancel(ticket, CredentialReason.USER, effects.now()) } catch (_: Exception) { LifecycleResult.lost }
            apply(cancelled)
            endWork(confirmed = true)
            onRewind?.invoke()
        } catch (_: Exception) { rewinding = false
            finish(failed(CredentialOperationFailure.CLEANUP_UNCERTAIN)) } }
    private fun endWork(confirmed: Boolean): Boolean { if (workEnded) return true
        workEnded = true
        return work.end(confirmed = confirmed) }
    override fun retire(reason: String, interruptCredential: Boolean) { require(reason in CredentialOperationProtocol.revocationReasons)
        if (disposed || terminal != null) return
        if (retiring) return
        retiring = true
        clearSecrets()
        try { protect() } finally { revocationNotified = true
            try { revoked(operation, reason) } finally { if (interruptCredential && started) { when (reason) { "lock" -> cancelHint = CredentialReason.LOCK
                        "background", "detached" -> cancelHint = CredentialReason.BACKGROUND
                        "expired" -> cancelHint = CredentialReason.EXPIRED
                        "capture" -> cancelHint = CredentialReason.CAPTURE
                        "selectionReplaced" -> cancelHint = CredentialReason.SELECTION_REPLACED }
                    startCancel(cancelHint!!)
                } else if (!started) cancelParent() } } }
    override fun resume() { if (!disposed && !retiring && terminal == null) dispatch() }
    private fun startCancel(reason: Int) { if (cancelInFlight || disposed || terminal != null) return
        cancelInFlight = true; cancelHint = reason
        try { effects.worker { val result = try { backend.cancel(ticket, reason, effects.now()) } catch (_: Exception) { LifecycleResult.lost }
                effects.main { cancelInFlight = false
                    apply(result)
                    dispatch() } }
        } catch (_: Exception) { cancelInFlight = false
            finish(failed(CredentialOperationFailure.CLEANUP_UNCERTAIN)) } }
    private fun dispatch() { if (disposed || terminal != null || terminalNotified) return
        if (dispatching || workerBusy || rewinding || !started) return
        if (cancelInFlight && terminal == null) return
        dispatching = true
        try { if (beginFailed) { beginFailed = false
                onTerminal?.invoke()
                return }
            val snap = try { backend.snapshot(ticket) } catch (_: Exception) { startCancel(CredentialReason.USER); return }
            if (snap.ticket != ticket) { finish(failed(CredentialOperationFailure.CLEANUP_UNCERTAIN)); return }
            if (snap.action != 0 && snap.outcome == CredentialOutcome.NONE) { if (snap.retryDelayMs > 0) { scheduleRetry(snap.retryDelayMs); return }
                clearRetry()
                when (snap.action) { CredentialAction.PROMPT -> issuePrompt(snap.revision)
                    CredentialAction.ROOT_READ, CredentialAction.STEP -> runWork(snap.action, snap.revision)
                    CredentialAction.PROBE -> runProbe(snap.revision)
                    CredentialAction.CANCEL -> { val reason = cancelHint ?: CredentialReason.USER
                        clearSecrets(); startCancel(reason)
                    } else -> { startCancel(CredentialReason.USER) } }
                return }
            clearRetry()
            if (snap.action == 0 && snap.outcome != CredentialOutcome.NONE) { if (snap.flags and CredentialFlag.RELEASE_PENDING != 0) { scheduleRetry(snap.retryDelayMs.coerceAtLeast(1)); return }
                if (!terminalAcked) { terminalAcked = true
                    val ack = try { backend.ackAction(ticket, snap.revision, effects.now()) } catch (_: Exception) { LifecycleResult.lost }
                    apply(ack) }
                cleanupFailed = cleanupFailed || snap.outcome == CredentialOutcome.CLEANUP_UNCERTAIN
                clearSecrets(); clearRetry()
                if (!terminalNotified) { terminalNotified = true
                    onTerminal?.invoke() } }
        } finally { dispatching = false } }
    private fun issuePrompt(revision: Int) { if (!safe() || !current()) return
        val reply = pending
        if (reply == null) { retire("detached"); return }
        val prompt = try { backend.prompt(ticket) } catch (_: Exception) { startCancel(CredentialReason.USER); return }
        val purpose = when (prompt.purpose) { CredentialPurpose.SET -> "set"
            CredentialPurpose.CONFIRM -> "confirm" else -> { startCancel(CredentialReason.USER); return } }
        val method = when (prompt.method) { CredentialMethod.PIN -> WalletCredentialMethod.PIN
            CredentialMethod.PASSWORD -> WalletCredentialMethod.PASSWORD else -> { startCancel(CredentialReason.USER); return } }
        val feedback = when (prompt.feedback) { CredentialFeedback.NONE -> "none"
            CredentialFeedback.MISMATCH -> "mismatch"
            CredentialFeedback.CONFIRMATION_MISMATCH -> "confirmationMismatch"
            CredentialFeedback.DUPLICATE -> "duplicate"
            CredentialFeedback.BIOMETRIC_CANCELLED -> "biometricCancelled"
            CredentialFeedback.BIOMETRICS_UNAVAILABLE -> "biometricsUnavailable"
            CredentialFeedback.BIOMETRICS_LOCKED_OUT -> "biometricsLockedOut" else -> { startCancel(CredentialReason.USER); return } }
        if (prompt.delayMs !in 0L..3_600_000L) { startCancel(CredentialReason.USER); return }
        val token = try { backend.token(ticket) } catch (_: Exception) { startCancel(CredentialReason.USER); return }
        if (token.first != VaultStatusCode.OK || token.second.size != 32) { startCancel(CredentialReason.USER); return }
        val step = CredentialOperationStep.Need(operation, purpose, method, prompt.delayMs, token.second, feedback)
        pending = null
        try { reply(step) } catch (_: Exception) { startCancel(CredentialReason.USER); return
        } finally { token.second.fill(0) }
        val ack = try { backend.ackAction(ticket, revision, effects.now()) } catch (_: Exception) { LifecycleResult.lost }
        apply(ack) }
    private fun runWork(action: Int, revision: Int) { workerBusy = true
        try { effects.worker { var result: LifecycleResult? = null
                try { result = when (action) { CredentialAction.ROOT_READ -> { val work = backend.work(ticket)
                            work.use { if (work.status == VaultStatusCode.OK && work.revision == revision && work.work == CredentialWork.ROOT_READ) { var bytes = ByteArray(0)
                                    var status = CredentialWorkResult.FAILED
                                    try { bytes = effects.readRoot(requestProfile)
                                        status = CredentialWorkResult.OK
                                    } catch (_: Exception) { bytes.fill(0) }
                                    try { backend.workDone(ticket, CredentialWork.ROOT_READ, status, revision, bytes, effects.now())
                                    } finally { bytes.fill(0) }
                                } else { backend.workDone(ticket, CredentialWork.ROOT_READ, CredentialWorkResult.FAILED, revision, ByteArray(0), effects.now()) } } }
                        CredentialAction.STEP -> backend.step(ticket, effects.now()) else -> LifecycleResult.lost }
                } catch (_: Exception) { result = LifecycleResult.lost }
                val finished = result ?: LifecycleResult.lost
                effects.main { workerBusy = false
                    apply(finished)
                    dirtyDispatch() } }
        } catch (_: Exception) { workerBusy = false
            finish(failed(CredentialOperationFailure.CLEANUP_UNCERTAIN)) } }
    private fun dirtyDispatch() { dispatch() }
    private fun runProbe(revision: Int) { workerBusy = true
        try { effects.worker { val result = try { backend.probe(ticket, credential.buffer, credential.length, candidate.buffer, candidate.length, effects.now())
                } catch (_: Exception) { LifecycleResult.lost }
                credential.clear(); candidate.clear()
                effects.main { workerBusy = false
                    apply(result)
                    dirtyDispatch() } }
        } catch (_: Exception) { workerBusy = false
            credential.clear(); candidate.clear()
            finish(failed(CredentialOperationFailure.CLEANUP_UNCERTAIN)) } }
    override fun completed(outcome: String, selectionSession: String?, biometricEnrollmentRetired: Boolean, value: Map<String, Any?>?) { if (disposed || terminal != null) return
        val owned = value?.let(::copyValue)
        val step = try { CredentialOperationStep.Done(operation, outcome, selectionSession, biometricEnrollmentRetired, owned)
        } catch (error: Exception) { CredentialOperationProtocol.erase(owned); throw error }
        ownedValue = owned
        completedFact = outcome == "completed"
        finish(step) }
    override fun settledFailure(code: CredentialOperationFailure) { if (!disposed && terminal == null) finish(failed(code)) }
    private fun finish(result: CredentialOperationStep) { clearRetry(); clearSecrets()
        terminal = result
        val cleanupConfirmed = !cleanupFailed && (terminal as? CredentialOperationStep.Failed)?.code != CredentialOperationFailure.CLEANUP_UNCERTAIN
        if (!endWork(confirmed = cleanupConfirmed)) { CredentialOperationProtocol.erase(ownedValue); ownedValue = null
            terminal = failed(CredentialOperationFailure.CLEANUP_UNCERTAIN)
        } else if (!cleanupConfirmed && !workEnded) work.fault()
        val delivered = checkNotNull(terminal)
        val observers = listOfNotNull(pending, cancellationReply)
        pending = null; cancellationReply = null
        val isCompleted = delivered is CredentialOperationStep.Done && delivered.outcome == "completed"
        if (observers.isEmpty() && !revocationNotified && !isCompleted) {
            revocationNotified = true
            val reason = when {
                (delivered as? CredentialOperationStep.Failed)?.code == CredentialOperationFailure.EXPIRED ||
                    cancelHint == CredentialReason.EXPIRED -> "expired"
                else -> revocationReasonName(cancelHint)
            }
            runCatching { revoked(operation, reason) }
        }
        observers.forEach { observer -> runCatching { observer(delivered) } }
        settled(this) }
    private fun clearSecrets() { credential.clear(); candidate.clear() }
    override fun close() { check(terminal != null) { "Setup credential child has not settled" }
        clearRetry(); clearSecrets(); disposed = true
        CredentialOperationProtocol.erase(ownedValue); ownedValue = null
        terminal = null; pending = null; cancellationReply = null }
    private fun copyValue(value: Map<String, Any?>): Map<String, Any?> = value.mapValues { (_, item) -> copyItem(item) }
    private fun copyItem(item: Any?): Any? = when (item) { is ByteArray -> item.copyOf()
        is Map<*, *> -> item.entries.associate { (key, value) -> checkNotNull(key as? String) to copyItem(value) }
        is List<*> -> item.map(::copyItem) else -> item } }
