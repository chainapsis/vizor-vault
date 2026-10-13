package com.chainapsis.seal

internal enum class VaultRetirementOutcome { REMOVED, CANCELLED }
internal enum class VaultRetirementStatus { REMOVED, CANCELLED, ABSENT }

/// A single native destructive intent. Main-thread transitions choose cancel or
/// commit; only the serial worker may open, use or close the held file identity.
internal class AndroidVaultRetirementFlow(
    val id: String,
    private val gate: AndroidVaultStorageGate,
    private val removal: AndroidVaultRemoval,
    private val scheduler: VaultScheduler,
    private var foreground: (() -> Boolean)?,
    private var isPresentationCurrent: (() -> Boolean)?,
    private var resetIdle: (() -> Boolean)?,
    private var present: ((() -> Unit, () -> Unit) -> Unit)?,
    private var disable: (() -> Unit)?,
    private var dismiss: (((Result<Unit>) -> Unit) -> Unit)?,
) {
    private enum class Phase { NEW, PREFLIGHT, CONFIRMING, COMMITTED, CLOSING, CLOSED }
    private var phase = Phase.NEW
    private var reservation: AndroidVaultStorageGate.Removal? = null
    private var prepared: AndroidVaultRemoval.Prepared? = null
    private var cancellation = false
    private var finishing = false
    private var terminal: Result<VaultRetirementOutcome>? = null
    private var launchReply: ((Result<VaultRetirementOutcome>) -> Unit)? = null
    private val waiters = mutableListOf<(Result<VaultRetirementOutcome>) -> Unit>()
    val isClosed get() = phase == Phase.CLOSED
    val hasTerminal get() = terminal != null

    fun start(completion: (Result<VaultRetirementOutcome>) -> Unit) {
        scheduler.requireMain()
        check(phase == Phase.NEW)
        launchReply = completion
        reservation = try { gate.reserveRemoval() }
            catch (failure: Exception) { finish(Result.failure(failure)); return }
        phase = Phase.PREFLIGHT
        try { scheduler.worker {
            val opened = runCatching {
                if (resetIdle?.invoke() != true) throw VaultFailure(VaultFailureCode.STORAGE)
                removal.prepare(reservation!!)
            }
            scheduler.main {
                prepared = opened.getOrNull()
                if (opened.isFailure) { finish(storageFailure()); return@main }
                if (cancellation || foreground?.invoke() != true) {
                    closePrepared(Result.success(VaultRetirementOutcome.CANCELLED)); return@main
                }
                phase = Phase.CONFIRMING
                if (runCatching { present?.invoke(::confirm) { cancel {} } }.isFailure) closePrepared(storageFailure())
            }
        } } catch (_: Exception) { finish(storageFailure()) }
    }

    fun confirm() {
        scheduler.requireMain()
        if (phase != Phase.CONFIRMING) return
        if (foreground?.invoke() != true || isPresentationCurrent?.invoke() != true) { cancel {}; return }
        // This transition precedes callbacks, enqueue and lifecycle reentrancy.
        phase = Phase.COMMITTED
        if (runCatching { disable?.invoke() }.isFailure) { closePrepared(storageFailure()); return }
        val owned = prepared ?: run { finish(storageFailure()); return }
        try { scheduler.worker {
            val result = runCatching {
                try { removal.perform(reservation!!, owned) }
                finally { owned.close() }
                VaultRetirementOutcome.REMOVED
            }
            scheduler.main {
                if (result.isSuccess) prepared = null
                finish(if (result.isSuccess) result else storageFailure())
            }
        } } catch (_: Exception) {
            // No main-thread close: an unverified dispatch retains the held
            // object behind a process fault until restart.
            finish(storageFailure())
        }
    }

    fun cancel(completion: (Result<VaultRetirementOutcome>) -> Unit) {
        scheduler.requireMain()
        terminal?.let { runCatching { completion(it) }; return }
        if (waiters.size >= 64) {
            completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return
        }
        waiters.add(completion)
        when (phase) {
            Phase.PREFLIGHT -> cancellation = true
            Phase.CONFIRMING -> closePrepared(Result.success(VaultRetirementOutcome.CANCELLED))
            Phase.COMMITTED, Phase.CLOSING -> Unit
            Phase.NEW -> finish(storageFailure())
            Phase.CLOSED -> error("A closed attempt requires its immutable receipt")
        }
    }

    fun replay(completion: (Result<VaultRetirementOutcome>) -> Unit) {
        scheduler.requireMain()
        runCatching { completion(terminal ?: Result.failure(VaultFailure(VaultFailureCode.BUSY))) }
    }

    private fun closePrepared(outcome: Result<VaultRetirementOutcome>) {
        phase = Phase.CLOSING
        val terminalOutcome = if (runCatching { disable?.invoke() }.isFailure) storageFailure() else outcome
        val owned = prepared
        try { scheduler.worker {
            val closed = runCatching { owned?.close() }
            scheduler.main {
                if (closed.isSuccess) prepared = null
                finish(if (closed.isSuccess) terminalOutcome else storageFailure())
            }
        } } catch (_: Exception) { finish(storageFailure()) }
    }

    private fun finish(outcome: Result<VaultRetirementOutcome>) {
        if (finishing || isClosed) return
        finishing = true
        phase = Phase.CLOSING
        if (outcome.isFailure && (outcome.exceptionOrNull() as? VaultFailure)?.code == VaultFailureCode.STORAGE) reservation?.block()
        var dismissed = false
        fun closed(cleanup: Result<Unit>) {
            if (dismissed) return
            dismissed = true
            val result = if (cleanup.isSuccess) outcome else storageFailure()
            if (cleanup.isFailure) reservation?.block()
            terminal = result
            val launch = launchReply
            launchReply = null
            val callbacks = waiters.toList()
            waiters.clear()
            // The process cache retains only this receipt and any unverified
            // native file resource, never an old Activity or Flutter engine.
            foreground = null; isPresentationCurrent = null; resetIdle = null; present = null; disable = null; dismiss = null
            try {
                runCatching { launch?.invoke(result) }
                callbacks.forEach { runCatching { it(result) } }
            } finally { reservation?.close(); reservation = null; phase = Phase.CLOSED }
        }
        try { dismiss?.invoke(::closed) ?: closed(Result.success(Unit)) }
        catch (_: Throwable) { closed(Result.failure(VaultFailure(VaultFailureCode.STORAGE))) }
    }

    private fun storageFailure(): Result<VaultRetirementOutcome> = Result.failure(VaultFailure(VaultFailureCode.STORAGE))
}

/// Process-owned terminal replay survives Activity recreation. A cached receipt
/// is never consumed by cancellation, and stale ids cannot affect replacements.
internal class AndroidVaultRetirementRegistry {
    private var current: AndroidVaultRetirementFlow? = null
    fun launch(id: String, create: () -> AndroidVaultRetirementFlow,
        completion: (Result<VaultRetirementOutcome>) -> Unit) {
        val old = current
        if (old?.id == id && old.hasTerminal) { old.replay(completion); return }
        if (old != null && !old.isClosed) { runCatching { completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))) }; return }
        val flow = create()
        check(flow.id == id)
        current = flow
        flow.start(completion)
    }
    fun cancel(id: String, completion: (Result<VaultRetirementStatus>) -> Unit) {
        val owner = current?.takeIf { it.id == id }
        if (owner == null) runCatching { completion(Result.success(VaultRetirementStatus.ABSENT)) }
        else owner.cancel { result -> completion(result.map {
            if (it == VaultRetirementOutcome.REMOVED) VaultRetirementStatus.REMOVED else VaultRetirementStatus.CANCELLED
        }) }
    }
    companion object { val process = AndroidVaultRetirementRegistry() }
}
