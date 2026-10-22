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
    private var authenticationBusy: ((Boolean) -> Unit)?,
    private var authenticate: (((QrAutoCloseCredentialResult) -> Unit) -> AutoCloseable)?,
) {
    private enum class Phase { NEW, PREFLIGHT, CONFIRMING, AUTHENTICATING, DISPATCHING, CLOSING, CLOSED }
    private class Permit {
        private enum class State { PENDING, AUTHORIZED, COMMITTED, REVOKED }
        private var state = State.PENDING
        @Synchronized fun authorize(): Boolean {
            if (state != State.PENDING) return false
            state = State.AUTHORIZED; return true
        }
        @Synchronized fun consume(): Boolean {
            if (state != State.AUTHORIZED) return false
            state = State.COMMITTED; return true
        }
        @Synchronized fun revoke() {
            if (state != State.COMMITTED) state = State.REVOKED
        }
    }
    private var permit: Permit? = null
    private var prompt: AutoCloseable? = null
    private var authenticationTimeout: AutoCloseable? = null
    private var authenticationResult: QrAutoCloseCredentialResult? = null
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
        val authenticate = authenticate ?: run { finish(storageFailure()); return }
        if (prepared == null || reservation == null) { finish(storageFailure()); return }
        val attempt = Permit()
        permit = attempt; phase = Phase.AUTHENTICATING; authenticationResult = null
        if (runCatching { authenticationBusy?.invoke(true) }.isFailure) { closePrepared(storageFailure()); return }
        if (phase != Phase.AUTHENTICATING || permit !== attempt) return
        authenticationTimeout = scheduler.timeout(120_000) {
            credentialResult(attempt, QrAutoCloseCredentialResult.UNAVAILABLE)
        }
        try {
            val cancellation = authenticate { result -> scheduler.main { credentialResult(attempt, result) } }
            if (phase == Phase.AUTHENTICATING && permit === attempt && authenticationResult == null) prompt = cancellation
            else cancellation.close()
        } catch (_: Exception) { credentialResult(attempt, QrAutoCloseCredentialResult.UNAVAILABLE) }
    }

    private fun credentialResult(attempt: Permit, result: QrAutoCloseCredentialResult) {
        scheduler.requireMain()
        if (phase != Phase.AUTHENTICATING || permit !== attempt || authenticationResult != null) return
        authenticationResult = result
        val cancellation = prompt; prompt = null
        val timeout = authenticationTimeout; authenticationTimeout = null
        if (runCatching { timeout?.close(); cancellation?.close() }.isFailure) {
            attempt.revoke(); closePrepared(storageFailure()); return
        }
        resume()
    }

    fun resume() {
        scheduler.requireMain()
        if (phase != Phase.AUTHENTICATING || foreground?.invoke() != true) return
        val result = authenticationResult ?: return
        if (isPresentationCurrent?.invoke() != true) { cancel {}; return }
        val attempt = permit ?: run { finish(storageFailure()); return }
        if (result != QrAutoCloseCredentialResult.SUCCEEDED) {
            attempt.revoke(); permit = null; authenticationResult = null; phase = Phase.CONFIRMING
            authenticationBusy?.invoke(false); return
        }
        if (!attempt.authorize()) { cancel {}; return }
        val owned = prepared ?: run { finish(storageFailure()); return }
        val removalReservation = reservation ?: run { finish(storageFailure()); return }
        phase = Phase.DISPATCHING
        if (runCatching { disable?.invoke() }.isFailure) { closePrepared(storageFailure()); return }
        try { scheduler.worker {
            val outcome = runCatching {
                try {
                    removalReservation.requireUncommitted()
                    if (attempt.consume()) {
                        removal.perform(removalReservation, owned)
                        VaultRetirementOutcome.REMOVED
                    } else VaultRetirementOutcome.CANCELLED
                } finally { owned.close() }
            }
            scheduler.main {
                if (outcome.isSuccess) prepared = null
                finish(if (outcome.isSuccess) outcome else storageFailure())
            }
        } } catch (_: Exception) { finish(storageFailure()) }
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
            Phase.AUTHENTICATING -> {
                permit?.revoke()
                val cancellation = prompt; prompt = null
                val timeout = authenticationTimeout; authenticationTimeout = null
                phase = Phase.CLOSING
                if (runCatching { timeout?.close(); cancellation?.close() }.isFailure) closePrepared(storageFailure())
                else closePrepared(Result.success(VaultRetirementOutcome.CANCELLED))
            }
            Phase.DISPATCHING -> permit?.revoke()
            Phase.CLOSING -> Unit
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
            authenticate = null; authenticationBusy = null; permit = null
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
