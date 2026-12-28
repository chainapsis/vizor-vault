package com.keplr.vizor.vault
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import com.keplr.vizor.vault.MainActivity.NativeScope
import io.flutter.plugin.common.MethodChannel
internal class AdditionRelay( private val activity: MainActivity, private val host: AndroidSetupSession.Host, private val scope: NativeScope, private val painted: Boolean, private val completion: (Result<Boolean>) -> Unit, private val backend: AdditionOwnerBackend = RustAdditionOwnerBackend { it }, ) { val ticket: Long = checkNotNull(scope.owner.privateWork?.ticket?.takeIf { it != 0L }) { "addition work registration" }
    private val main = Handler(Looper.getMainLooper())
    private var workerBusy = false
    private var dispatching = false
    private var dirty = false
    private var mutating = 0
    private var pendingProcess = false
    private var retireInFlight = false
    private var retired = false
    private var lastStepRevision = -1
    private var lastAckRevision = -1
    private var retirementPublished = false
    private var completionHandler: MethodChannel.Result? = null
    private var terminalPhase = 0
    private var terminalOutcome = 0
    private var terminalFlags = 0
    private val faults = RustOwnerRelay<Unit>(
        AdditionOutcome.STORAGE, AdditionOutcome.CLEANUP_UNCERTAIN, { host.custodyMarkFault() }, {},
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
    private fun refresh(): NativeAdditionSnapshot? { val next = try { backend.snapshot(ticket) } catch (_: Exception) { null }
        faults.observeReceipt(ticket, next?.ticket, next?.outcome, AdditionOutcome.ABSENT)
        return next }
    private fun acknowledge(snap: NativeAdditionSnapshot) { if (lastAckRevision == snap.revision) return
        lastAckRevision = snap.revision
        apply(runCatching { backend.ack(ticket, snap.revision, SystemClock.elapsedRealtime()) }.getOrDefault(LifecycleResult.lost)) }
    fun begin(reply: MethodChannel.Result) { if (retired) { reply.error("vault_inactive", "Wallet lock is unavailable now.", null); return }
        var failure: Pair<Int, String>? = null
        deferred { val result = try { backend.begin(ticket, if (painted) 1 else 0, SystemClock.elapsedRealtime(), host.setupFacts())
            } catch (_: Exception) { LifecycleResult.lost }
            apply(result)
            if (result.status != VaultStatusCode.OK || result.reply != AdditionOutcome.NONE) { val outcome = result.ownerReply(AdditionOutcome.STORAGE)
                failure = outcome to outcomeCode(outcome)
                finishRefused(reply, outcome)
                return@deferred }
            completionHandler = reply }
        if (failure == null && !retired) process() }
    private fun finishRefused(reply: MethodChannel.Result, outcome: Int) { retired = true
        if (host.additionFlow === this) host.additionFlow = null
        val verified = outcome != AdditionOutcome.STORAGE && outcome != AdditionOutcome.CLEANUP_UNCERTAIN
        val code = outcomeCode(outcome)
        host.finishScope(scope, verified) { reply.error(code, "Wallet lock did not complete.", null) } }
    private fun outcomeCode(outcome: Int): String = when (outcome) { AdditionOutcome.CANCELLED, AdditionOutcome.STALE -> "vault_cancelled"
        AdditionOutcome.BUSY -> "vault_busy"
        AdditionOutcome.INACTIVE -> "vault_inactive"
        AdditionOutcome.STORAGE, AdditionOutcome.CLEANUP_UNCERTAIN, AdditionOutcome.ABSENT, AdditionOutcome.INVALID_REQUEST -> "vault_storage"
        AdditionOutcome.LOCKED, AdditionOutcome.FULL, AdditionOutcome.NONE -> "vault_storage" else -> "vault_storage" }
    private fun outcomeFailure(outcome: Int): VaultFailureCode = when (outcome) { AdditionOutcome.CANCELLED, AdditionOutcome.STALE -> VaultFailureCode.CANCELLED
        AdditionOutcome.BUSY -> VaultFailureCode.BUSY
        AdditionOutcome.INACTIVE -> VaultFailureCode.INACTIVE else -> VaultFailureCode.STORAGE }
    fun onNativeChanged() { if (mutating > 0) pendingProcess = true else process() }
    fun onLifecycleEnd() { if (!retired) process() }
    fun onScopeRetired(reason: PrivateWorkRetirement) { if (reason == PrivateWorkRetirement.UNKNOWN) host.custodyMarkFault()
        if (!retired) process() }
    fun cancel() { if (retired) return
        deferred { val snap = refresh()
            if (snap != null && snap.ticket == ticket && !isTerminalPhase(snap.phase)) { val result = try { backend.cancel(ticket, SystemClock.elapsedRealtime())
                } catch (_: Exception) { LifecycleResult.lost }
                apply(result) } }
        process() }
    private fun process() { if (retired) return
        if (dispatching) { dirty = true; return }
        dispatching = true
        try { var rounds = 0
            while (rounds++ < 64) { val snap = refresh()
                if (snap == null || snap.ticket != ticket || (failedBridge && !isTerminalPhase(snap.phase))) { if (!retireInFlight && !retired) { retireInFlight = true
                        host.finishScope(scope, !failedBridge) { finalizeRetire(!failedBridge, NativeAdditionSnapshot(ticket, AdditionPhase.FAILED, 0, 0, AdditionOutcome.ABSENT, 0, 0)) } }
                    break }
                if (isTerminalPhase(snap.phase)) { acknowledge(snap)
                    if (!retireInFlight) { retireInFlight = true; handleRetire(snap) }
                    break }
                if (!retirementPublished && snap.phase == AdditionPhase.TRANSFERRING) { retirementPublished = true
                    host.publishSessionRetirement(publicFramePainted = painted) }
                if (snap.action == AdditionAction.CHECK_CAPACITY || snap.action == AdditionAction.TRANSFER || snap.action == AdditionAction.LOCK) { acknowledge(snap)
                    if (failedBridge) continue
                    if (workerBusy || snap.retryDelayMs > 0 || snap.revision == lastStepRevision) break
                    lastStepRevision = snap.revision
                    launchStep(snap)
                    break }
                acknowledge(snap)
                break }
        } finally { dispatching = false
            if (dirty && !retired && !retireInFlight) { dirty = false; main.post { if (!retired) process() } } } }
    private fun isTerminalPhase(phase: Int) = phase in setOf(AdditionPhase.LOCKED, AdditionPhase.FULL, AdditionPhase.CANCELLED, AdditionPhase.FAILED)
    private fun launchStep(snap: NativeAdditionSnapshot) { workerBusy = true
        val revision = snap.revision
        AndroidSetupWork.execute { val result = try { backend.step(ticket, revision, SystemClock.elapsedRealtime()) } catch (_: Exception) { LifecycleResult.lost }
            main.post { workerBusy = false
                if (retired) return@post
                deferred { apply(result) }
                process() } } }
    private fun handleRetire(snap: NativeAdditionSnapshot) { terminalPhase = snap.phase
        terminalOutcome = snap.outcome
        terminalFlags = snap.flags
        val clean = (snap.flags and AdditionFlag.CLEANUP_UNCERTAIN) == 0 && snap.outcome != AdditionOutcome.CLEANUP_UNCERTAIN && !host.custodyFault
        val facts = host.setupFacts() or (if (clean) 0 else AdmissionFact.CLEANUP_FAULT)
        val done = try { backend.effectsDone(ticket, snap.revision, facts, SystemClock.elapsedRealtime())
        } catch (_: Exception) { LifecycleResult.lost }
        apply(done)
        val captured = refresh() ?: snap
        val verified = clean && !failedBridge && done.status == VaultStatusCode.OK && done.reply != AdditionOutcome.CLEANUP_UNCERTAIN && done.reply != AdditionOutcome.STORAGE && done.reply != AdditionOutcome.STALE
        host.finishScope(scope, verified) { finalizeRetire(verified, captured) } }
    private fun finalizeRetire(clean: Boolean, snap: NativeAdditionSnapshot) { if (retired) return
        retired = true
        if (terminalPhase == 0) terminalPhase = snap.phase
        if (terminalOutcome == AdditionOutcome.NONE) terminalOutcome = snap.outcome
        if (!clean) { terminalOutcome = AdditionOutcome.CLEANUP_UNCERTAIN
            terminalPhase = AdditionPhase.FAILED }
        val outcome = terminalOutcome
        val reply = completionHandler
        completionHandler = null
        host.wakeLifecycle()
        if (host.additionFlow === this) host.additionFlow = null
        val delivered = host.isForeground
        when (outcome) { AdditionOutcome.LOCKED -> { if (clean && terminalPhase == AdditionPhase.LOCKED) { if (painted && delivered && !host.appPrivacyCover.held)
                        host.appPrivacyCover.observeOperationSettlement(PrivacyInventory.OCCUPIED) else host.appPrivacyCover.observeInventory(PrivacyInventory.OCCUPIED)
                    reply?.success(mapOf("version" to 1, "status" to "locked"))
                    runCatching { completion(Result.success(true)) }
                } else { host.showWalletLockFailureGuidance()
                    val code = outcomeCode(AdditionOutcome.CLEANUP_UNCERTAIN)
                    reply?.error(code, "Custody cleanup was not confirmed.", null)
                    runCatching { completion(Result.failure(VaultFailure(VaultFailureCode.STORAGE))) } } }
            AdditionOutcome.FULL -> { if (clean) host.appPrivacyCover.observeInventory(PrivacyInventory.OCCUPIED) else host.showWalletLockFailureGuidance()
                reply?.success(mapOf("version" to 1, "status" to "full"))
                runCatching { completion(Result.success(false)) }
            } else -> { if (!clean || outcome == AdditionOutcome.CLEANUP_UNCERTAIN) { host.showWalletLockFailureGuidance()
                } else host.appPrivacyCover.observeInventory(PrivacyInventory.OCCUPIED)
                val code = if (!clean || outcome == AdditionOutcome.CLEANUP_UNCERTAIN)
                    "vault_storage" else outcomeCode(outcome)
                val failureCode = if (!clean || outcome == AdditionOutcome.CLEANUP_UNCERTAIN)
                    VaultFailureCode.STORAGE else outcomeFailure(outcome)
                reply?.error(code, if (clean) "Wallet lock did not complete." else "Custody cleanup was not confirmed.", null)
                runCatching { completion(Result.failure(VaultFailure(failureCode))) } } } } }
