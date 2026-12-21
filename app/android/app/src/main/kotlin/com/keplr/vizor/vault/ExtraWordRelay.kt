package com.keplr.vizor.vault
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import com.keplr.vizor.vault.MainActivity.NativeScope
import java.nio.ByteBuffer
internal class ExtraWordRelay( private val activity: MainActivity, private val host: AndroidSetupSession.Host, val id: String, private val scope: NativeScope, private val backend: ExtraWordOwnerBackend = RustExtraWordOwnerBackend { it }, ) { val ticket: Long = checkNotNull(scope.owner.privateWork?.ticket?.takeIf { it != 0L }) { "extra-word work registration" }
    val hasWork: Boolean get() = !retired
    private val main = Handler(Looper.getMainLooper())
    private var pendingBegin: ((Map<String, Any?>) -> Unit)? = null
    private var pendingSubmit: ((Map<String, Any?>) -> Unit)? = null
    private var openWaiter: ((Map<String, Any?>) -> Unit)? = null
    private var cancelWaiter: ((Map<String, Any?>) -> Unit)? = null
    private var closeWaiter: ((Result<Boolean>, Int) -> Unit)? = null
    private var lastInputHandled = -1
    private var lastCancelEffectsRevision = -1
    private var lastTerminalRevision = -1
    private var workerBusy = false
    private var dispatching = false
    private var dirty = false
    private var mutating = 0
    private var pendingProcess = false
    private var retireInFlight = false
    private var retired = false
    private var closeEventRequested = false
    private var terminalPhase = 0
    private var terminalOutcome = 0
    private var terminalCleanup = 0
    private var store: AndroidMultiWalletStore? = null
    private val faults = RustOwnerRelay<Unit>(
        ExtraWordOutcome.STORAGE, ExtraWordOutcome.CLEANUP_UNCERTAIN, { host.custodyMarkFault() }, {},
    )
    private val failedBridge get() = faults.storageFault
    private fun apply(result: LifecycleResult): LifecycleResult {
        faults.observe(result.reply, result.status)
        return host.applyNativeResult(result)
    }
    private fun <T> deferred(block: () -> T): T { mutating++
        try { return block()
        } finally { mutating--
            if (mutating == 0 && pendingProcess) { pendingProcess = false
                process() } } }
    private fun refresh(): NativeExtraWordSnapshot? { val next = try { backend.snapshot(ticket) } catch (_: Exception) { null }
        faults.observeReceipt(ticket, next?.ticket, next?.outcome, ExtraWordOutcome.ABSENT)
        return next }
    private fun failureMap(outcome: Int): Map<String, Any?> = mapOf( "version" to 1, "id" to id, "status" to "failed", "code" to extraWordFailureCode(outcome), )
    private fun extraWordFailureCode(outcome: Int): String = when (outcome) { ExtraWordOutcome.BUSY -> "vault_busy"
        ExtraWordOutcome.INACTIVE -> "vault_inactive"
        ExtraWordOutcome.CANCELLED -> "vault_cancelled"
        ExtraWordOutcome.EXPIRED -> "vault_expired"
        ExtraWordOutcome.DENIED -> "vault_denied"
        ExtraWordOutcome.UNAVAILABLE -> "vault_unavailable"
        ExtraWordOutcome.STORAGE, ExtraWordOutcome.CLEANUP_UNCERTAIN, ExtraWordOutcome.STALE, ExtraWordOutcome.INVALID_REQUEST, ExtraWordOutcome.ABSENT -> "vault_storage"
        ExtraWordOutcome.CLOSED -> "vault_cancelled" else -> "vault_storage" }
    fun begin(reply: (Map<String, Any?>) -> Unit) { if (retired || pendingBegin != null) { reply(failureMap(ExtraWordOutcome.BUSY)); return }
        pendingBegin = reply
        deferred { val result = try { backend.begin(ticket, SystemClock.elapsedRealtime(), host.setupFacts())
            } catch (_: Exception) { LifecycleResult.lost }
            apply(result)
            if (result.status != VaultStatusCode.OK || result.reply != ExtraWordOutcome.NONE) { val outcome = result.ownerReply(ExtraWordOutcome.STORAGE)
                val waiter = pendingBegin
                pendingBegin = null
                refuseBegin(outcome, waiter) } }
        if (!retired) process() }
    private fun refuseBegin(outcome: Int, reply: ((Map<String, Any?>) -> Unit)?) { retired = true
        pendingProcess = false
        if (host.extraWordInput === this) host.extraWordInput = null
        val clean = !failedBridge && outcome != ExtraWordOutcome.STORAGE && outcome != ExtraWordOutcome.CLEANUP_UNCERTAIN
        host.finishScope(scope, clean) { reply?.invoke(failureMap(outcome)) } }
    fun onNativeChanged() { if (mutating > 0) pendingProcess = true else process() }
    fun submit(fields: Map<*, *>, reply: (Map<String, Any?>) -> Unit) { val token = fields["token"] as? ByteArray
        val primary = fields["primary"] as? ByteArray
        val confirmation = fields["confirmation"] as? ByteArray
        if (token == null || token.size != 32 || primary == null || confirmation == null || primary.size > VaultLimits.PASSPHRASE_BYTES || confirmation.size > VaultLimits.PASSPHRASE_BYTES) { reply(failureMap(ExtraWordOutcome.INVALID_REQUEST)); return }
        if (retired) { reply(failureMap(ExtraWordOutcome.CANCELLED)); return }
        if (pendingSubmit != null || pendingBegin != null) { reply(failureMap(ExtraWordOutcome.BUSY)); return }
        pendingSubmit = reply
        val first = ByteBuffer.allocateDirect(maxOf(1, primary.size))
        val second = ByteBuffer.allocateDirect(maxOf(1, confirmation.size))
        var accepted: Map<String, Any?>? = null
        var failedOutcome: Int? = null
        deferred { try { first.put(primary).flip(); second.put(confirmation).flip()
                val result = try { backend.submit(ticket, token, first, primary.size, second, confirmation.size, SystemClock.elapsedRealtime(), host.setupFacts())
                } catch (_: Exception) { LifecycleResult.lost }
                apply(result)
                val snap = refresh()
                val outcome = if (failedBridge) ExtraWordOutcome.STORAGE else result.ownerReply(ExtraWordOutcome.STORAGE)
                if (outcome != ExtraWordOutcome.NONE) { failedOutcome = outcome
                    pendingSubmit = null
                    reply(failureMap(outcome))
                } else if (snap?.phase == ExtraWordPhase.PREPARING) { pendingSubmit = null
                    reply(mapOf("version" to 1, "id" to id, "status" to "accepted"))
                } else if (snap != null && snap.phase == ExtraWordPhase.RETRY_CLEANUP) { } else if (snap != null && isTerminalPhase(snap.phase)) { pendingSubmit = null
                    reply(failureMap(snap.outcome))
                } else { pendingSubmit = null
                    reply(failureMap(result.reply)) }
            } catch (_: Exception) { pendingSubmit = null
                reply(failureMap(ExtraWordOutcome.STORAGE))
            } finally { for (buffer in listOf(first, second)) { buffer.clear(); while (buffer.hasRemaining()) buffer.put(0); buffer.clear() }
                token.fill(0); primary.fill(0); confirmation.fill(0) } }
        if (!retired) process() }
    fun awaitOpened(reply: (Map<String, Any?>) -> Unit) { if (retired) { reply(terminalOpenedMap()); return }
        if (openWaiter != null) { reply(failureMap(ExtraWordOutcome.BUSY)); return }
        openWaiter = reply
        refresh()
        process() }
    fun cancelInput(reply: (Map<String, Any?>) -> Unit) { if (retired) { reply(cancelTerminalMap()); return }
        if (cancelWaiter != null) { reply(failureMap(ExtraWordOutcome.BUSY)); return }
        cancelWaiter = reply
        deferred { val snap = refresh()
            if (snap != null && snap.ticket == ticket && !isTerminalPhase(snap.phase) && snap.phase != ExtraWordPhase.CLOSING_CONTEXT) { val result = try { backend.cancel(ticket, SystemClock.elapsedRealtime())
                } catch (_: Exception) { LifecycleResult.lost }
                apply(result) } }
        process() }
    fun closeWallet(completion: (Result<Boolean>, Int) -> Unit) { if (retired) { val outcome = terminalOutcome
            when (outcome) { ExtraWordOutcome.CLOSED -> completion(Result.success(true), LifecycleReply.CLOSED)
                ExtraWordOutcome.ABSENT -> completion(Result.success(false), LifecycleReply.NOT_OPEN)
                ExtraWordOutcome.CANCELLED -> completion(Result.success(false), LifecycleReply.NOT_OPEN) else -> completion(Result.failure(VaultFailure(VaultFailureCode.STORAGE)), LifecycleReply.STORAGE) }
            return }
        if (closeWaiter != null) { completion(Result.failure(VaultFailure(VaultFailureCode.BUSY)), LifecycleReply.BUSY); return }
        closeWaiter = completion
        deferred { val result = try { backend.close(ticket, SystemClock.elapsedRealtime())
            } catch (_: Exception) { LifecycleResult.lost }
            apply(result)
            if (result.status != VaultStatusCode.OK) { closeWaiter = null
                val waiter = completion
                host.finishScope(scope, false) { waiter(Result.failure(VaultFailure(VaultFailureCode.STORAGE)), LifecycleReply.STORAGE) }
                return@deferred }
            if (result.reply == ExtraWordOutcome.BUSY) { closeWaiter = null
                val waiter = completion
                waiter(Result.failure(VaultFailure(VaultFailureCode.BUSY)), LifecycleReply.BUSY)
                return@deferred }
            val snap = refresh()
            if (snap != null && snap.closeTicket != 0L) ensureCloseEvent(snap.closeTicket) }
        if (!retired) process() }
    fun onLifecycleEnd() { if (!retired) process() }
    fun onLifecycleInterrupt() { requestCancel() }
    fun onScopeRetired(reason: PrivateWorkRetirement) { if (reason == PrivateWorkRetirement.UNKNOWN) host.custodyMarkFault()
        if (!retired) process() }
    private fun requestCancel() { if (retired) return
        deferred { val snap = refresh()
            if (snap != null && snap.ticket == ticket && !isTerminalPhase(snap.phase)) { val result = try { backend.cancel(ticket, SystemClock.elapsedRealtime())
                } catch (_: Exception) { LifecycleResult.lost }
                apply(result) } }
        process() }
    private fun ensureCloseEvent(closeTicket: Long) { if (closeEventRequested) return
        closeEventRequested = true
        host.requestCloseHidden { reply -> mainPost { if (!retired) { if (reply == LifecycleReply.STORAGE) host.custodyMarkFault()
                    process() } } } }
    private fun mainPost(block: () -> Unit) { if (Looper.myLooper() == Looper.getMainLooper()) block() else main.post(block) }
    private fun process() { if (retired) return
        if (mutating > 0) { pendingProcess = true; return }
        if (dispatching) { dirty = true; return }
        dispatching = true
        try { var rounds = 0
            while (rounds++ < 64) { val snap = refresh()
                if (snap == null || snap.ticket != ticket || (failedBridge && !isTerminalPhase(snap.phase))) { if (!retireInFlight) { retireInFlight = true; handleAbsent() }
                    break }
                when (snap.action) { ExtraWordAction.INPUT -> { if (snap.revision != lastInputHandled) deliverInput(snap)
                        break }
                    ExtraWordAction.PREPARE -> { if (workerBusy || snap.retryDelayMs > 0) break
                        launchPrepare(snap); break }
                    ExtraWordAction.COMMIT -> { if (workerBusy || snap.retryDelayMs > 0) break
                        launchCommit(snap); break }
                    ExtraWordAction.CANCEL -> { if (lastCancelEffectsRevision == snap.revision) break
                        lastCancelEffectsRevision = snap.revision
                        val clean = !host.custodyFault
                        val result = apply(backend.effectsDone(ticket, snap.revision, if (clean) 0 else AdmissionFact.CLEANUP_FAULT, SystemClock.elapsedRealtime()))
                        if (result.reply == ExtraWordOutcome.STALE) lastCancelEffectsRevision = -1
                        refresh() }
                    ExtraWordAction.CLOSE_CONTEXT -> { if (snap.closeTicket != 0L) ensureCloseEvent(snap.closeTicket)
                        break }
                    ExtraWordAction.RETIRE -> { if (!retireInFlight) { retireInFlight = true; handleRetire(snap) }
                        break
                    } else -> { if (isTerminalPhase(snap.phase) && !retireInFlight) { retireInFlight = true; handleRetire(snap) }
                        break } } }
        } finally { dispatching = false
            if (dirty && !retired && !retireInFlight) { dirty = false; mainPost { if (!retired) process() } } } }
    private fun isTerminalPhase(phase: Int) = phase in setOf( ExtraWordPhase.OPENED, ExtraWordPhase.CANCELLED, ExtraWordPhase.CLOSED, ExtraWordPhase.FAILED)
    private fun deliverInput(snap: NativeExtraWordSnapshot) { lastInputHandled = snap.revision
        val token = try { backend.token(ticket) } catch (_: Exception) { faults.observe(ExtraWordOutcome.STORAGE); dirty = true; return }
        if (token.first == VaultStatusCode.PENDING) { token.second.fill(0); return }
        if (token.first == VaultStatusCode.INTERNAL) {
            token.second.fill(0); faults.observe(ExtraWordOutcome.STORAGE); dirty = true; return
        }
        if (token.first != VaultStatusCode.OK || token.second.size != 32) { token.second.fill(0); failPending(ExtraWordOutcome.UNAVAILABLE); return }
        val feedback = when (snap.feedback) { ExtraWordFeedback.NONE -> "none"
            ExtraWordFeedback.MISMATCH -> "mismatch"
            ExtraWordFeedback.INVALID -> "invalid"
            ExtraWordFeedback.LIMIT -> "limit" else -> "none" }
        try {
            apply(runCatching { backend.ack(ticket, snap.revision, SystemClock.elapsedRealtime()) }
                .getOrDefault(LifecycleResult.lost))
            if (failedBridge) { dirty = true; return }
            val reply = pendingSubmit ?: pendingBegin
            pendingBegin = null; pendingSubmit = null
            reply?.invoke(mapOf("version" to 1, "id" to id, "status" to "input",
                "token" to token.second.copyOf(), "feedback" to feedback))
        } finally { token.second.fill(0) }
    }
    private fun launchPrepare(snap: NativeExtraWordSnapshot) { workerBusy = true
        val revision = snap.revision
        AndroidSetupWork.execute { var result: LifecycleResult? = null
            var root: ByteArray? = null
            var payload: ByteArray? = null
            var direct: ByteBuffer? = null
            try { val preparedRoot = store().credentialRoot(null)
                root = preparedRoot
                val selected = backend.selectedPayload(ticket, preparedRoot)
                if (selected.first != VaultStatusCode.OK || selected.second.size != 80) { result = backend.fail(ticket, revision, if (selected.first == VaultStatusCode.UNAVAILABLE || selected.first == VaultStatusCode.VIEWING_UNAVAILABLE) ExtraWordOutcome.UNAVAILABLE else ExtraWordOutcome.STORAGE, SystemClock.elapsedRealtime())
                } else { payload = selected.second
                    direct = ByteBuffer.allocateDirect(80)
                    direct.put(payload).flip()
                    result = backend.prepare(ticket, revision, direct, 80, SystemClock.elapsedRealtime()) }
            } catch (error: Exception) { val outcome = when ((error as? VaultFailure)?.code) { VaultFailureCode.DENIED -> ExtraWordOutcome.DENIED
                    VaultFailureCode.UNAVAILABLE, VaultFailureCode.CUSTODY_MISSING, VaultFailureCode.CUSTODY_CORRUPT -> ExtraWordOutcome.UNAVAILABLE
                    VaultFailureCode.CANCELLED -> ExtraWordOutcome.CANCELLED else -> ExtraWordOutcome.STORAGE }
                result = runCatching { backend.fail(ticket, revision, outcome, SystemClock.elapsedRealtime())
                }.getOrNull()
            } finally { root?.fill(0); payload?.fill(0)
                direct?.let { buffer -> buffer.clear(); while (buffer.hasRemaining()) buffer.put(0); buffer.clear() } }
            val finished = result ?: LifecycleResult.lost
            mainPost { workerBusy = false
                if (!retired) { deferred { apply(finished) }
                    process() } } } }
    private fun launchCommit(snap: NativeExtraWordSnapshot) { workerBusy = true
        val revision = snap.revision
        AndroidSetupWork.execute { val result = try { backend.commit(ticket, revision, SystemClock.elapsedRealtime())
            } catch (_: Exception) { LifecycleResult.lost }
            mainPost { workerBusy = false
                if (!retired) { deferred { apply(result) }
                    process() } } } }
    private fun handleRetire(snap: NativeExtraWordSnapshot) { terminalPhase = snap.phase
        terminalOutcome = snap.outcome
        terminalCleanup = snap.cleanup()
        val clean = !host.custodyFault && (snap.flags and ExtraWordFlag.CLEANUP_UNCERTAIN) == 0 && snap.outcome != ExtraWordOutcome.CLEANUP_UNCERTAIN
        val facts = host.setupFacts() or (if (clean) 0 else AdmissionFact.CLEANUP_FAULT)
        val done = try { backend.effectsDone(ticket, snap.revision, facts, SystemClock.elapsedRealtime())
        } catch (_: Exception) { LifecycleResult.lost }
        apply(done)
        val captured = refresh() ?: snap
        val verified = clean && !failedBridge && done.status == VaultStatusCode.OK && done.reply != ExtraWordOutcome.CLEANUP_UNCERTAIN && done.reply != ExtraWordOutcome.STORAGE && done.reply != ExtraWordOutcome.STALE
        host.finishScope(scope, verified) { finalizeRetire(verified, captured) } }
    private fun handleAbsent() { terminalPhase = ExtraWordPhase.FAILED
        terminalOutcome = ExtraWordOutcome.ABSENT
        terminalCleanup = 1
        host.finishScope(scope, !failedBridge) { finalizeRetire(!failedBridge, NativeExtraWordSnapshot(ticket, terminalPhase, 0, 0, terminalOutcome, ExtraWordFeedback.NONE, 0, 0, 0)) } }
    private fun NativeExtraWordSnapshot.cleanup(): Int = if ((flags and ExtraWordFlag.CLEANUP_UNCERTAIN) != 0) 2 else 1
    private fun finalizeRetire(clean: Boolean, snap: NativeExtraWordSnapshot) { if (retired) return
        retired = true
        if (!clean) { terminalPhase = ExtraWordPhase.FAILED; terminalCleanup = 2; terminalOutcome = ExtraWordOutcome.CLEANUP_UNCERTAIN }
        if (terminalPhase == 0) terminalPhase = snap.phase
        if (terminalOutcome == ExtraWordOutcome.NONE && !clean) terminalOutcome = ExtraWordOutcome.CLEANUP_UNCERTAIN
        if (terminalCleanup == 0) terminalCleanup = snap.cleanup()
        host.wakeLifecycle()
        if (host.extraWordInput === this) host.extraWordInput = null
        host.idlePreferences.endSecret(this)
        val terminal = TerminalInfo(terminalOutcome)
        pendingBegin?.let { waiter -> pendingBegin = null
            waiter(failureMap(if (terminalOutcome == ExtraWordOutcome.NONE) ExtraWordOutcome.CANCELLED else terminalOutcome)) }
        pendingSubmit?.let { waiter -> pendingSubmit = null
            waiter(if (clean && terminalOutcome in setOf(ExtraWordOutcome.CANCELLED, ExtraWordOutcome.CLOSED, ExtraWordOutcome.ABSENT, ExtraWordOutcome.INACTIVE)) failureMap(terminalOutcome) else failureMap( if (terminalOutcome == ExtraWordOutcome.NONE) ExtraWordOutcome.CANCELLED else terminalOutcome)) }
        openWaiter?.let { waiter -> openWaiter = null; waiter(terminal.openedMap()) }
        cancelWaiter?.let { waiter -> cancelWaiter = null; waiter(cancelTerminalMap()) }
        closeWaiter?.let { waiter -> closeWaiter = null
            when { !clean || terminalOutcome == ExtraWordOutcome.CLEANUP_UNCERTAIN -> waiter(Result.failure(VaultFailure(VaultFailureCode.STORAGE)), LifecycleReply.STORAGE)
                terminalOutcome == ExtraWordOutcome.CLOSED -> waiter(Result.success(true), LifecycleReply.CLOSED)
                terminalOutcome in setOf(ExtraWordOutcome.ABSENT, ExtraWordOutcome.CANCELLED) -> waiter(Result.success(false), LifecycleReply.NOT_OPEN) else -> waiter(Result.failure(VaultFailure(VaultFailureCode.STORAGE)), LifecycleReply.STORAGE) } } }
    private fun terminalOpenedMap(outcome: Int = terminalOutcome): Map<String, Any?> = when (outcome) { ExtraWordOutcome.OPENED -> mapOf("version" to 1, "id" to id, "status" to "opened")
        ExtraWordOutcome.CANCELLED -> mapOf("version" to 1, "id" to id, "status" to "cancelled") else -> failureMap(if (outcome == ExtraWordOutcome.NONE) ExtraWordOutcome.CANCELLED else outcome) }
    private fun cancelTerminalMap(): Map<String, Any?> = when { terminalCleanup == 2 || terminalOutcome !in setOf(ExtraWordOutcome.CLOSED, ExtraWordOutcome.ABSENT, ExtraWordOutcome.CANCELLED, ExtraWordOutcome.OPENED) -> failureMap(if (terminalOutcome == ExtraWordOutcome.NONE) ExtraWordOutcome.CLEANUP_UNCERTAIN else terminalOutcome)
        terminalOutcome == ExtraWordOutcome.ABSENT -> mapOf("version" to 1, "id" to id, "status" to "absent") else -> mapOf("version" to 1, "id" to id, "status" to "closed") }
    private inner class TerminalInfo(val outcome: Int) { fun openedMap(): Map<String, Any?> = terminalOpenedMap(outcome) }
    private fun failPending(outcome: Int) { val reply = pendingSubmit ?: pendingBegin
        pendingBegin = null; pendingSubmit = null
        reply?.invoke(failureMap(outcome)) }
    private fun store(): AndroidMultiWalletStore { store?.let { return it }
        val created = activity.createSetupStore(scope.owner)
        store = created
        return created }
    companion object { fun failure(id: String, error: Throwable): Map<String, Any?> { val code = AndroidVaultStore.failureCode(error as? Exception ?: VaultFailure(VaultFailureCode.STORAGE))
            return mapOf("version" to 1, "id" to id, "status" to "failed", "code" to when (code) { VaultFailureCode.BUSY -> "vault_busy"
                VaultFailureCode.INACTIVE -> "vault_inactive"
                VaultFailureCode.CANCELLED -> "vault_cancelled"
                VaultFailureCode.EXPIRED -> "vault_expired"
                VaultFailureCode.DENIED -> "vault_denied"
                VaultFailureCode.UNAVAILABLE -> "vault_unavailable" else -> "vault_storage"
            }) } } }
