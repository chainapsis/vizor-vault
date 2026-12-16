package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import javax.crypto.Cipher

/**
 * Runs protected operations from reservation through worker delivery and cleanup.
 * The coordinator supplies the request entry points on this same instance. All
 * state stays on the original scheduler, including pending cleanup and cancellation.
 */
internal sealed class VaultOperationLifecycle(
    protected val store: (AndroidVaultStorageGate.Owner) -> VaultProtectedStore,
    protected val admission: AndroidRustAdmission,
    protected val scheduler: VaultScheduler,
    protected val sessions: VaultNativeSessions,
    protected val owner: () -> AndroidVaultStorageGate.Owner,
    protected val onCustodyAdmission: () -> Unit,
    protected val nativeAccess: VaultNativeAccess,
    protected val walletAuthorizationCancel: (ByteArray) -> Boolean,
    private val passcodePresenter: WalletPasscodePresenter,
    private val biometricPresenter: WalletBiometricPresenter,
    protected val credentialOwner: (AndroidVaultStorageGate.Owner) -> CredentialOperationOwner?,
) : SharedSpendProtectedAccess {
    protected enum class Phase {
        INPUT,
        PREPARING,
        READY_TO_AUTHENTICATE,
        AUTHENTICATING,
        AUTH_RETRY_READY,
        WORDS_AUTHORIZED,
        RUNNING,
        RESPONDED,
        RENDERING,
        DISPLAY_READY,
        FINISHED,
    }
    protected sealed interface Intent {
        class Create(
            val profile: AndroidVaultProfile,
            var passcode: ByteArray,
            val draft: ByteArray,
            val answers: ByteArray,
            val restored: Boolean,
            viewing: AndroidViewingInstallOwner,
            val passcodeRetry: (VaultFailureCode, () -> Boolean) -> Unit,
            val setupAuthorization: ByteArray?,
            val setupBiometric: AndroidVaultBiometrics.PendingEnrollment?,
        ) : Intent {
            private var pendingViewing: AndroidViewingInstallOwner? = viewing

            fun copyViewingToken() = checkNotNull(pendingViewing).copyToken()
            fun cancelViewing() = pendingViewing?.cancel() ?: true

            // Successful setup erases the inputs before publishing the viewing context.
            fun takeViewingForCommit() = checkNotNull(pendingViewing).also { pendingViewing = null }
        }
        class Presentation(val name:ByteArray,val avatar:Int,val session:ByteArray):Intent
        class Wallet(
            val kind: Int,
            val passcode: ByteArray,
            val authorization: ByteArray,
            val concealExpired: () -> Unit,
            val biometricPresented: ((Boolean) -> Unit) -> Unit,
            val biometricEnrollmentRetired: () -> Unit,
            val biometricRemoval: WalletCredentialBinding? = null,
        ) : Intent
        class NetworkEntry(val token: ByteArray) : Intent
        class NetworkAuthorization(val token: ByteArray) : Intent
        class AccountExport(
            val id: String,
            val kind: AndroidAccountExportKind,
            val token: ByteArray,
            val admissionTicket: Long,
        ) : Intent
        class RoundSign(
            val id: String, val lease: ByteArray, val requestRetire: ByteArray,
            val terminal: ByteArray,
        ) : Intent {
            val published = AtomicBoolean(false)
        }
        class PhraseReveal(val id: String, val handle: ByteArray, val conceal: (VaultFailure) -> Unit,
            val whenDisplaySafe: (() -> Unit) -> Unit) : Intent
        /** No Rust session: the purpose-6 read grant is bound to [operation], the reveal id. */
        class PqReveal(val kind: AndroidPqReveal, val operation: ByteArray, val admissionTicket: Long) : Intent
        class PassphraseOpen(
            val id: String,
            val token: ByteArray,
        ) : Intent
        fun erase() {
            when (this) {
                is Create -> {
                    passcode.fill(0); draft.fill(0); answers.fill(0); setupAuthorization?.fill(0)
                    try {
                        setupBiometric?.close()
                    } finally {
                        check(cancelViewing())
                    }
                }
                is Wallet -> {passcode.fill(0);authorization.fill(0);biometricRemoval?.close()}
                is Presentation -> { name.fill(0); session.fill(0) }
                is NetworkEntry -> token.fill(0)
                is NetworkAuthorization -> token.fill(0)
                is RoundSign -> { lease.fill(0); requestRetire.fill(0); terminal.fill(0) }
                is PhraseReveal -> handle.fill(0)
                is AccountExport -> token.fill(0)
                is PqReveal -> operation.fill(0)
                is PassphraseOpen -> token.fill(0)
            }
        }
    }
    protected class Reservation(val ticket: AndroidVaultLifetime.Ticket,
        val owner: AndroidVaultStorageGate.Owner, val use: AndroidVaultStorageGate.Use,
        val credential: CredentialOperationOwner? = null)
    protected class UntimedCustody(
        val owner: AndroidVaultStorageGate.Owner, val use: AndroidVaultStorageGate.Use,
    )
    protected enum class PassphrasePhase { EDITING, OPENING, CLOSING, CLOSED }
    protected class PassphraseOwner(
        val intent: Intent.PassphraseOpen,
        var custody: UntimedCustody?,
        var completion: ((Result<ByteArray?>) -> Unit)?,
    ) {
        var phase = PassphrasePhase.EDITING
        var prepared: AutoCloseable? = null
    }
    protected class PhraseDisplay(
        val intent: Intent.PhraseReveal, val packet: ByteArray, val custody: UntimedCustody,
    )
    // An OS worker and its delivery callbacks; transition policy lives in Rust.
    private class CloseWork(val ticket: Long) {
        var scheduled = false
        val callbacks = mutableListOf<(Result<Boolean>) -> Unit>()
    }
    protected class Operation(
        val reservation: Reservation, val intent: Intent,
        var completion: ((Result<ByteArray?>) -> Unit)?,
        val passphrase: PassphraseOwner? = null,
        val signingAuthorization: WalletSigningAuthorization? = null,
    ) {
        val ticket get() = reservation.ticket
        var phase = Phase.PREPARING
        var timer: AutoCloseable? = null
        var prompt: AutoCloseable? = null
        var credentialPresentation: WalletCredentialHandle? = null
        var biometricPrompt: AutoCloseable? = null
        // The native display borrows this exact array. Discard/inactivity also
        // erases bytes already delivered to its completion callback.
        var response: ByteArray? = null
        val prepared = AtomicReference<AutoCloseable?>()
        val credentialAttempt = AtomicReference<VaultCredentialAttempt?>()
        val walletAuthorization = AtomicReference<ByteArray?>()
    }

    protected val lifetime = AndroidVaultLifetime { scheduler.now() }
    protected var operation: Operation? = null
    protected var passphraseOwner: PassphraseOwner? = null
    protected var retiringPassphrase: PassphraseOwner? = null
        private set
    protected var phraseDisplay: PhraseDisplay? = null
        private set
    protected var pendingReviewScan: ByteArray? = null
    private var keylessWork = false
    private var keylessGeneration = 0L
    private var closeWork: CloseWork? = null
    @Volatile protected var cleanupFault = false
    @Volatile protected var cleanupsPending = 0
    protected val cleanupWaiters = mutableListOf<(Result<Unit>) -> Unit>()
    // Rejected cleanup cannot prove that a worker's borrowed resources drained.
    // Retain them behind a process fault; never erase their input concurrently.
    private val unverifiedCleanup = mutableListOf<Any>()
    val hasCleanupFault: Boolean get() = cleanupFault || sessionState().faulted
    val isBusy: Boolean get() = passphraseOwner != null || phraseDisplay != null ||
        lifetime.hasPending() || cleanupsPending != 0 || keylessWork ||
        closeWork != null || sessionState().closePending || pendingReviewScan != null

    fun resume() { scheduler.requireMain(); lifetime.resume() }
    fun pause() {
        scheduler.requireMain()
        lifetime.pause()
        cancelKeyless()
        cancel()
    }

    fun stop() {
        scheduler.requireMain()
        lifetime.background()
        retireForInactivity()
    }

    internal fun retireForInactivity() {
        scheduler.requireMain()
        requestContextClose(null)
        cancelKeyless()
        cancel()
    }

    private fun sessionCommand(command: Int, ticket: Long = 0): SessionTransitionResult =
        runCatching { sessions.sessionTransition(command, scheduler.now(), ticket) }
            .getOrElse {
                cleanupFault = true
                runCatching { sessions.sessionTransition(SessionCommand.CLEANUP_FAILED, scheduler.now(), ticket) }
                SessionTransitionResult.unavailable()
            }

    protected fun sessionState() = sessionCommand(SessionCommand.STATE)

    protected fun requestContextClose(completion: ((Result<Boolean>) -> Unit)?) {
        closeWork?.let { work ->
            completion?.let(work.callbacks::add)
            return
        }
        val result = sessionCommand(SessionCommand.CLOSE_REQUEST)
        if (result.status != 0 || result.ticket <= 0) {
            completion?.invoke(Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
            return
        }
        val work = closeWork?.takeIf { it.ticket == result.ticket }
            ?: CloseWork(result.ticket).also { closeWork = it }
        completion?.let(work.callbacks::add)
    }

    private fun driveContextClose(work: CloseWork) {
        if (closeWork !== work || work.scheduled) return
        work.scheduled = true
        fun finish(terminal: SessionTransitionResult) {
            if (closeWork !== work) return
            // Recheck a successful receipt after the queue hop. A stale caller
            // must never invalidate the successor's viewing context.
            val receipt = if (terminal.status == 0) sessionCommand(SessionCommand.CLOSE_STEP, work.ticket) else terminal
            val result = when (receipt.status) {
                0 -> Result.success(receipt.changed)
                15 -> Result.failure(VaultFailure(VaultFailureCode.UNAVAILABLE))
                else -> {
                    // A standalone close has no later Lock to retire the hidden owner.
                    cleanupFault = true
                    sessionCommand(SessionCommand.CLEANUP_FAILED, work.ticket)
                    runCatching { admission.transition { nativeAccess.viewingInvalidate() } }
                    val code = if (terminal.status == 5) VaultFailureCode.EXPIRED else VaultFailureCode.STORAGE
                    Result.failure(VaultFailure(code))
                }
            }
            closeWork = null
            try { work.callbacks.forEach { callback -> runCatching { callback(result) } } }
            finally { notifyCleanupWaiters() }
        }
        if (hasCleanupFault) {
            finish(SessionTransitionResult.unavailable())
            return
        }
        try {
            scheduler.worker {
                val terminal = runCatching {
                    var step: SessionTransitionResult
                    do {
                        step = sessionCommand(SessionCommand.CLOSE_STEP, work.ticket)
                        if (step.status == 4) Thread.sleep(10)
                    } while (step.status == 4)
                    step
                }.getOrElse { SessionTransitionResult.unavailable() }
                scheduler.main { finish(terminal) }
            }
        } catch (_: Exception) {
            finish(SessionTransitionResult.unavailable())
        }
    }

    final override fun cancel(completion: ((Result<Unit>) -> Unit)?) {
        scheduler.requireMain()
        completion?.let(cleanupWaiters::add)
        if (keylessWork || pendingReviewScan != null) cancelKeyless()
        val current = operation
        when {
            current != null -> retire(current, VaultFailure(VaultFailureCode.CANCELLED))
            passphraseOwner != null -> closePassphraseInput(checkNotNull(passphraseOwner),
                VaultFailure(VaultFailureCode.CANCELLED))
            phraseDisplay != null -> retirePhraseDisplay(checkNotNull(phraseDisplay))
            else -> notifyCleanupWaiters()
        }
    }

    fun discardResponse(completion: (Result<Unit>) -> Unit) {
        scheduler.requireMain()
        val current = operation?.takeIf { it.phase == Phase.RESPONDED || it.phase == Phase.DISPLAY_READY }
        if (current == null) {
            completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
        } else retire(current, null, completion)
    }

    protected fun deliverPassphrase(parent: PassphraseOwner, result: Result<ByteArray?>) {
        parent.phase = PassphrasePhase.CLOSED
        if (retiringPassphrase === parent) retiringPassphrase = null
        val callback = parent.completion
        parent.completion = null
        callback?.invoke(result)
    }

    protected fun closeUntimedCustody(custody: UntimedCustody) {
        if (hasCleanupFault) custody.use.block()
        custody.use.close()
    }

    protected fun closePassphraseInput(parent: PassphraseOwner, failure: VaultFailure) {
        if (passphraseOwner !== parent) return
        operation?.takeIf { it.passphrase === parent }?.let { retire(it, failure); return }
        cleanupsPending++
        passphraseOwner = null
        retiringPassphrase = parent
        parent.phase = PassphrasePhase.CLOSING
        val custody = checkNotNull(parent.custody)
        parent.custody = null
        val prepared = parent.prepared
        parent.prepared = null
        fun finished() {
            cleanupsPending--
            try { deliverPassphrase(parent, Result.failure(if (hasCleanupFault)
                VaultFailure(VaultFailureCode.STORAGE) else failure)) }
            finally { notifyCleanupWaiters() }
        }
        try {
            scheduler.worker {
                if (runCatching {
                    prepared?.close()
                    val status = admission.transition { sessions.cancelPassphrase(parent.intent.token) }
                    check(status in setOf(0, 5, 6, 15))
                }.isFailure) cleanupFault = true
                parent.intent.erase()
                closeUntimedCustody(custody)
                scheduler.main { finished() }
            }
        } catch (_: Exception) {
            retainUnverified(parent, custody.owner)
            prepared?.let(unverifiedCleanup::add)
            closeUntimedCustody(custody)
            finished()
        }
    }

    private fun creationPasscodeRetry(current:Operation, failure:VaultFailure) {
        val intent=current.intent as? Intent.Create?:return
        if(operation!==current || current.phase!=Phase.RUNNING)return
        current.phase=Phase.AUTH_RETRY_READY
        val prepared=current.prepared.getAndSet(null)
        scheduler.worker {
            val closed=runCatching{prepared?.close()}
            scheduler.main {
                if(operation!==current)return@main
                if(closed.isFailure){retire(current,VaultFailure(VaultFailureCode.STORAGE));return@main}
                intent.passcode.fill(0)
                val retry=retry@{
                    scheduler.requireMain()
                    if(operation!==current || current.phase!=Phase.AUTH_RETRY_READY || intent.passcode.all{it==0.toByte()})return@retry false
                    activeFailure(current.ticket)?.let{retire(current,it);return@retry false}
                    current.phase=Phase.PREPARING
                    prepare(current);true
                }
                // The draft is still in Rust. No confirmed material was returned.
                try{intent.passcodeRetry(failure.code,retry)}catch(error:Exception){retire(current,stableFailure(error))}
            }
        }
    }

    private fun creationStorageRetry(current: Operation, failure: VaultFailure) {
        val intent = current.intent as? Intent.Create ?: return
        if (operation !== current || current.phase != Phase.RUNNING) return
        current.phase = Phase.AUTH_RETRY_READY
        val prepared = current.prepared.getAndSet(null)
        scheduler.worker {
            val closed = runCatching { prepared?.close() }
            scheduler.main {
                if (operation !== current) return@main
                if (closed.isFailure) {
                    retire(current, VaultFailure(VaultFailureCode.STORAGE))
                    return@main
                }
                val retry = retry@{
                    scheduler.requireMain()
                    if (operation !== current || current.phase != Phase.AUTH_RETRY_READY) {
                        return@retry false
                    }
                    activeFailure(current.ticket)?.let {
                        retire(current, it)
                        return@retry false
                    }
                    current.phase = Phase.PREPARING
                    prepare(current)
                    true
                }
                try {
                    intent.passcodeRetry(failure.code, retry)
                } catch (error: Exception) {
                    retire(current, stableFailure(error))
                }
            }
        }
    }

    private fun publishPhraseDisplay(current: Operation, packet: ByteArray) {
        if (operation !== current) { packet.fill(0); return }
        current.response = packet
        val prepared = current.prepared.getAndSet(null)
        cleanupsPending++
        try {
            scheduler.worker {
                val cleanup = runCatching { prepared?.close() }
                scheduler.main {
                    cleanupsPending--
                    if (cleanup.isFailure) cleanupFault = true
                    if (operation !== current) {
                        packet.fill(0)
                        notifyCleanupWaiters()
                        return@main
                    }
                    val failure = if (hasCleanupFault) VaultFailure(VaultFailureCode.STORAGE)
                        else activeFailure(current.ticket)
                    if (failure != null) { retire(current, failure); notifyCleanupWaiters(); return@main }
                    val intent = current.intent as Intent.PhraseReveal
                    val display = PhraseDisplay(intent, packet,
                        UntimedCustody(current.reservation.owner, current.reservation.use))
                    // Move the same handle, packet and use after the protected read drains.
                    phraseDisplay = display
                    operation = null
                    lifetime.cancel(current.ticket)
                    current.phase = Phase.FINISHED
                    current.timer?.close()
                    current.response = null
                    val callback = current.completion
                    current.completion = null
                    if (phraseDisplay === display &&
                        runCatching { callback?.invoke(Result.success(packet)) }.isFailure) {
                        retirePhraseDisplay(display)
                    }
                    notifyCleanupWaiters()
                }
            }
        } catch (_: Exception) {
            cleanupsPending--
            retainUnverified(current, current.reservation.owner)
            prepared?.let(unverifiedCleanup::add)
            retire(current, VaultFailure(VaultFailureCode.STORAGE))
            notifyCleanupWaiters()
        }
    }

    protected fun retirePhraseDisplay(display: PhraseDisplay) {
        if (phraseDisplay !== display) return
        cleanupsPending++
        phraseDisplay = null
        if (runCatching { display.intent.conceal(VaultFailure(VaultFailureCode.CANCELLED)) }.isFailure) cleanupFault = true
        display.packet.fill(0)
        fun finished() { cleanupsPending--; notifyCleanupWaiters() }
        try {
            scheduler.worker {
                if (runCatching {
                    admission.transition { check(sessions.cancelHandle(display.intent.handle) in setOf(0, 2, 5)) }
                }.isFailure) cleanupFault = true
                display.intent.erase()
                closeUntimedCustody(display.custody)
                scheduler.main { finished() }
            }
        } catch (_: Exception) {
            retainUnverified(display, display.custody.owner)
            closeUntimedCustody(display.custody)
            finished()
        }
    }

    protected fun renderAccount(completion: (Result<ByteArray?>) -> Unit) {
        scheduler.requireMain()
        val current = operation
        if (current == null || current.intent !is Intent.AccountExport ||
            current.phase != Phase.RESPONDED || current.response == null) {
            completion(Result.failure(VaultFailure(VaultFailureCode.BUSY)))
            return
        }
        current.completion = completion
        activeFailure(current.ticket)?.let { retire(current, it); return }
        val raw = current.response!!
        current.response = null
        current.phase = Phase.RENDERING
        try {
            scheduler.worker {
                val result = try {
                    runCatching {
                        lifetime.requireActive(current.ticket)
                        val intent = current.intent as Intent.AccountExport
                        if (!admission.isCurrent(intent.admissionTicket)) throw VaultFailure(VaultFailureCode.CANCELLED)
                        when (intent.kind) {
                            AndroidAccountExportKind.ACCOUNT ->
                                consumeNativeAccountDisplayPacket(sessions.renderAccount(raw))
                            AndroidAccountExportKind.RECEIVE_ADDRESS ->
                                AccountReveal.validateOwnedDisplay(raw.copyOf(), "receiveAddress")
                            AndroidAccountExportKind.PQ_RECEIVE_ADDRESS ->
                                AccountReveal.validateOwnedDisplay(raw.copyOf(), "pqReceiveAddress")
                        }
                    }
                } finally { raw.fill(0) }
                scheduler.main {
                    if (operation !== current || current.phase != Phase.RENDERING) {
                        result.getOrNull()?.fill(0)
                        return@main
                    }
                    val intent = current.intent as Intent.AccountExport
                    val failure = activeFailure(current.ticket)
                        ?: if (!admission.isCurrent(intent.admissionTicket)) VaultFailure(VaultFailureCode.CANCELLED)
                        else result.exceptionOrNull()?.let(::stableFailure)
                    if (failure != null) {
                        result.getOrNull()?.fill(0)
                        retire(current, failure)
                        return@main
                    }
                    current.phase = Phase.DISPLAY_READY
                    current.response = result.getOrThrow()
                    val callback = current.completion
                    current.completion = null
                    if (runCatching { callback?.invoke(result) }.isFailure) {
                        retire(current, VaultFailure(VaultFailureCode.NATIVE))
                    }
                }
            }
        } catch (failure: Exception) {
            raw.fill(0)
            retire(current, stableFailure(failure))
        }
    }

    private fun beginKeylessReviewScan(
        begin: () -> ByteArray,
        completion: (Result<NativeLease?>) -> Unit,
    ) {
        if (hasCleanupFault || isBusy) {
            completion(Result.failure(VaultFailure(if (hasCleanupFault) VaultFailureCode.STORAGE else VaultFailureCode.BUSY)))
            return
        }
        val result = runCatching {
            admission.transition {
                onCustodyAdmission()
                consumeNativeLeasePacket(begin())
            }
        }
        val begun = result.getOrNull()
        if (begun == null) {
            if (result.exceptionOrNull() !is VaultBeginRejection) cleanupFault = true
            completion(Result.failure(result.exceptionOrNull()?.let(::keylessFailure)
                ?.takeUnless { hasCleanupFault } ?: VaultFailure(
                    if (hasCleanupFault) VaultFailureCode.STORAGE else VaultFailureCode.NATIVE,
                )))
            return
        }
        pendingReviewScan = begun.lease.copyOf()
        completion(Result.success(begun))
    }

    protected fun startKeyless(
        deadline: Long,
        maximumBudgetMs: Long,
        body: () -> ByteArray,
        cleanup: () -> Unit,
        completion: (Result<ByteArray>) -> Unit,
    ) {
        val now = scheduler.now()
        if (hasCleanupFault || isBusy || deadline <= now || deadline - now > maximumBudgetMs) {
            cleanup()
            completion(Result.failure(VaultFailure(when {
                hasCleanupFault -> VaultFailureCode.STORAGE
                isBusy -> VaultFailureCode.BUSY
                else -> VaultFailureCode.EXPIRED
            })))
            return
        }
        keylessWork = true
        val generation = ++keylessGeneration
        try { scheduler.worker {
            val result = runCatching(body)
            cleanup()
            scheduler.main {
                if (generation != keylessGeneration) {
                    result.getOrNull()?.fill(0)
                    keylessWork = false
                    try { completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED))) }
                    finally { notifyCleanupWaiters() }
                    return@main
                }
                keylessWork = false
                try {
                    completion(if (result.isFailure) {
                        Result.failure(keylessFailure(result.exceptionOrNull()!!))
                    } else if (scheduler.now() >= deadline) {
                        result.getOrNull()?.fill(0)
                        Result.failure(VaultFailure(VaultFailureCode.EXPIRED))
                    } else Result.success(result.getOrThrow()))
                } finally { notifyCleanupWaiters() }
            }
        } } catch (_: Exception) {
            cleanup()
            keylessWork = false
            try { completion(Result.failure(VaultFailure(VaultFailureCode.STORAGE))) }
            finally { notifyCleanupWaiters() }
        }
    }

    private fun cancelKeyless() {
        keylessGeneration++
        pendingReviewScan?.let { handle ->
            if (runCatching { nativeAccess.cancelHandle(handle) }.getOrNull() !in setOf(0, 2, 5)) {
                cleanupFault = true
            }
            handle.fill(0)
        }
        pendingReviewScan = null
    }

    private fun keylessFailure(failure: Throwable): VaultFailure = when (failure) {
        is VaultBeginRejection -> VaultFailure(failure.code)
        else -> stableFailure(failure)
    }

    protected fun start(
        intent: Intent, completion: (Result<ByteArray?>) -> Unit,
        reserved: Reservation? = null,
        deadline: Long = scheduler.now() + 120_000,
    ): Boolean {
        if (hasCleanupFault || cleanupsPending != 0 || keylessWork || passphraseOwner != null ||
            phraseDisplay != null || sessionState().closePending) {
            reserved?.let { lifetime.cancel(it.ticket) }
            if (reserved != null && !releaseNative(intent)) cleanupFault = true
            reserved?.let(::closeReservation)
            eraseIntent(intent, reserved?.owner)
            completion(Result.failure(VaultFailure(if (hasCleanupFault) VaultFailureCode.STORAGE else VaultFailureCode.BUSY)))
            return false
        }
        var pending: Reservation? = null
        val reservation = try { reserved ?: admission.transition {
            reserve(deadline).also { pending = it; onCustodyAdmission() }
        } }
            catch (failure: Exception) {
                pending?.let {
                    lifetime.cancel(it.ticket)
                    if (!releaseNative(intent)) cleanupFault = true
                    closeReservation(it)
                }
                eraseIntent(intent, pending?.owner)
                completion(Result.failure(if (hasCleanupFault) VaultFailure(VaultFailureCode.STORAGE) else stableFailure(failure)))
                return false
            }
        val ticket = reservation.ticket
        val signingAuthorization = try {
            if (intent is Intent.RoundSign || intent is Intent.PqReveal ||
                intent is Intent.NetworkAuthorization ||
                intent is Intent.AccountExport && intent.kind == AndroidAccountExportKind.ACCOUNT)
                biometricPresenter.captureSigningAuthorization() else null
        } catch (failure: Exception) {
            lifetime.cancel(ticket)
            if (!releaseNative(intent)) cleanupFault = true
            closeReservation(reservation)
            eraseIntent(intent, reservation.owner)
            completion(Result.failure(stableFailure(failure)))
            return false
        }
        val current = Operation(reservation, intent, completion, signingAuthorization = signingAuthorization)
        operation = current
        current.timer = scheduler.timeout(maxOf(0, ticket.deadline - scheduler.now())) {
            expire(current)
        }
        if (intent is Intent.AccountExport && intent.kind != AndroidAccountExportKind.ACCOUNT)
            runAccountDisclosure(current) else prepare(current)
        return true
    }

    protected fun expire(current: Operation) {
        if (operation !== current) return
        val protectedAction = current.intent !is Intent.AccountExport
        retire(current, VaultFailure(VaultFailureCode.EXPIRED))
        // Revoke first. Conceal on main even if the exact worker and its
        // custody cleanup cannot drain yet; never release that custody early.
        (current.intent as? Intent.Wallet)?.let { intent ->
            if (runCatching(intent.concealExpired).isFailure) cleanupFault = true
        }
        if (protectedAction) retireForInactivity()
    }

    private fun runAccountDisclosure(current: Operation) {
        val intent = current.intent as Intent.AccountExport
        current.phase = Phase.RUNNING
        try {
            scheduler.worker {
                val authorization = current.prepared.getAndSet(null)
                var packet: ByteArray? = null
                val result = runCatching {
                    try {
                        lifetime.requireActive(current.ticket)
                        if (hasCleanupFault) throw VaultFailure(VaultFailureCode.STORAGE)
                        if (!admission.isCurrent(intent.admissionTicket)) throw VaultFailure(VaultFailureCode.CANCELLED)
                        val maximumBytes = if (intent.kind == AndroidAccountExportKind.ACCOUNT) 1536 else 96 * 1024
                        val output = consumeNativeProductPacket(sessions.finishAccountExport(intent.token), maximumBytes)
                        packet = output
                        if (!admission.isCurrent(intent.admissionTicket)) {
                            output.fill(0); throw VaultFailure(VaultFailureCode.CANCELLED)
                        }
                        output
                    } finally {
                        if (runCatching { authorization?.close() }.isFailure) {
                            packet?.fill(0)
                            cleanupFault = true
                            throw VaultFailure(VaultFailureCode.STORAGE)
                        }
                    }
                }
                scheduler.main {
                    if (operation !== current) { result.getOrNull()?.fill(0); return@main }
                    val failure = activeFailure(current.ticket)
                        ?: if (!admission.isCurrent(intent.admissionTicket)) VaultFailure(VaultFailureCode.CANCELLED)
                        else result.exceptionOrNull()?.let(::stableFailure)
                    if (failure != null) {
                        result.getOrNull()?.fill(0); retire(current, failure); return@main
                    }
                    current.phase = Phase.RESPONDED
                    current.response = result.getOrThrow()
                    val callback = current.completion
                    current.completion = null
                    if (runCatching { callback?.invoke(result) }.isFailure)
                        retire(current, VaultFailure(VaultFailureCode.NATIVE))
                }
            }
        } catch (failure: Exception) { retire(current, stableFailure(failure)) }
    }

    protected fun prepare(current: Operation) {
        val ticket = current.ticket
        val intent = current.intent
        val reservation = current.reservation
        scheduler.worker {
            val result = runCatching {
                lifetime.requireActive(ticket)
                if (hasCleanupFault) throw VaultFailure(VaultFailureCode.STORAGE)
                val store = store(reservation.owner)
                val prepared = when (intent) {
                    is Intent.Create -> intent.setupAuthorization?.let(store::prepareAuthorizedCreation)
                        ?: store.prepareCreation(intent.profile, intent.passcode)
                    is Intent.Presentation -> store.preparePresentation(intent.name,intent.avatar,intent.session)
                    is Intent.Wallet -> store.prepareWalletAction(intent.kind,intent.passcode,intent.authorization)
                    is Intent.NetworkEntry -> store.prepareNetworkEntry(intent.token)
                    is Intent.NetworkAuthorization -> store.prepareNetworkSwitchAuthorization(intent.token)
                    is Intent.RoundSign -> store.prepareRoundSigning(intent.lease, intent.terminal,
                        beforeFinish = {
                            lifetime.requireActive(ticket)
                            reservation.credential?.beginRoundFinish()
                        },
                        onPublished = { intent.published.set(true) })
                    is Intent.AccountExport -> store.prepareAccountDisclosureAuthorization(intent.token)
                    is Intent.PqReveal -> when (intent.kind) {
                        AndroidPqReveal.ACCOUNT_QR -> store.preparePqAccountQr(intent.operation)
                    }
                    is Intent.PhraseReveal -> store.preparePhraseReveal(intent.handle)
                    is Intent.PassphraseOpen -> store.preparePassphraseOpen(intent.token)
                }
                current.prepared.set(prepared)
                if (intent is Intent.Create && intent.setupBiometric != null) {
                    (prepared as? VaultProtectedCreation)?.attachSetupBiometric(intent.setupBiometric)
                        ?: throw VaultFailure(VaultFailureCode.NATIVE)
                }
                if (!lifetime.isCurrent(ticket)) {
                    if (runCatching { current.prepared.getAndSet(null)?.close() }.isFailure) cleanupFault = true
                    throw VaultFailure(VaultFailureCode.CANCELLED)
                }
                Unit
            }
            scheduler.main {
                if (operation !== current) { current.prepared.getAndSet(null)?.let { closeLater(it, current.reservation.owner) }; return@main }
                val failure = result.exceptionOrNull()
                if (failure != null) { retire(current, stableFailure(failure)); return@main }
                activeFailure(ticket)?.let { retire(current, it); return@main }
                current.phase = Phase.READY_TO_AUTHENTICATE
                authenticate(current)
            }
        }
    }

    private fun authenticate(current: Operation) {
        if (current.intent is Intent.RoundSign || current.intent is Intent.PhraseReveal ||
            current.intent is Intent.AccountExport || current.intent is Intent.PqReveal ||
            current.intent is Intent.NetworkAuthorization) {
            requestSelectedPasscode(current)
            return
        }
        current.phase = Phase.RUNNING
        runAuthenticated(current, null)
    }

    private fun requestSelectedPasscode(current: Operation) {
        val prepared = current.prepared.get() as? VaultSelectedAuthorization
            ?: run { retire(current, VaultFailure(VaultFailureCode.NATIVE)); return }
        current.phase = Phase.AUTHENTICATING
        try {
            val authorizationDetail = when (current.intent) {
                is Intent.PhraseReveal -> WalletPinAuthorizationDetail.Phrase
                is Intent.RoundSign -> WalletPinAuthorizationDetail.Sign
                is Intent.AccountExport -> WalletPinAuthorizationDetail.Account
                is Intent.PqReveal -> when (current.intent.kind) {
                    // The account QR, with or without keys, asks as the account QR does.
                    AndroidPqReveal.ACCOUNT_QR -> WalletPinAuthorizationDetail.Account
                }
                is Intent.NetworkAuthorization -> WalletPinAuthorizationDetail.Network
                else -> throw VaultFailure(VaultFailureCode.NATIVE)
            }
            current.prompt = passcodePresenter.present(authorizationDetail,
                WalletPasscodePresentationOwner(current.ticket.deadline, current.reservation.credential,
                    cancel = { done ->
                        if (operation === current) {
                            val preserveFrozenReview = current.intent is Intent.RoundSign &&
                                current.phase == Phase.AUTHENTICATING &&
                                current.reservation.credential?.isExplicitRevoke == true &&
                                current.reservation.owner.isCurrent && activeFailure(current.ticket) == null
                            retire(current, VaultFailure(VaultFailureCode.CANCELLED), done,
                                preserveNative = preserveFrozenReview)
                        }
                        else if (cleanupsPending != 0) cleanupWaiters += done
                        else done(cleanupResult())
                    }) {
                    operation === current && current.phase == Phase.AUTHENTICATING &&
                        activeFailure(current.ticket) == null && current.reservation.owner.isCurrent
                }, { passcode, reply ->
                scheduler.requireMain()
                if (operation !== current || current.phase != Phase.AUTHENTICATING) {
                    passcode.fill(0)
                    reply(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
                    return@present
                }
                activeFailure(current.ticket)?.let {
                    passcode.fill(0)
                    reply(Result.failure(it))
                    return@present
                }
                val owned = passcode.copyOf()
                passcode.fill(0)
                scheduler.worker {
                    val result = runCatching {
                        prepared.prepareWithCredential(owned, lifetime, current.ticket)
                    }
                    owned.fill(0)
                    scheduler.main {
                        if (operation !== current || current.phase != Phase.AUTHENTICATING) {
                            result.getOrNull()?.let { closeLater(it, current.reservation.owner) }
                            reply(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
                            return@main
                        }
                        val stable = result.exceptionOrNull()?.let(::stableFailure)
                        if (stable != null) {
                            reply(Result.failure(stable))
                        } else {
                            val attempt = result.getOrThrow()
                            current.credentialAttempt.set(attempt)
                            val binding = attempt.binding
                            val authorization = current.signingAuthorization
                            if (authorization != null && !authorization.matches(binding)) {
                                reply(Result.failure(VaultFailure(VaultFailureCode.BINDING_MISMATCH)))
                                return@main
                            }
                            val needsBiometric = if (authorization != null)
                                authorization.policy == WalletSigningPolicy.CREDENTIAL_THEN_BIOMETRICS
                            else binding != null && biometricPresenter.isConfigured(binding)
                            if (!needsBiometric) {
                                commitSelectedCredential(current, attempt, reply)
                            } else {
                                if (binding == null) {
                                    reply(Result.failure(VaultFailure(VaultFailureCode.BINDING_MISMATCH)))
                                    return@main
                                }
                                beginSelectedBiometric(current, binding) { outcome ->
                                        scheduler.requireMain()
                                        if (operation !== current || current.phase != Phase.AUTHENTICATING) return@beginSelectedBiometric
                                        current.biometricPrompt = null
                                        if (outcome == AndroidVaultBiometrics.Outcome.STORAGE)
                                            latchBiometricStorage(current)
                                        val failure = when {
                                            authorization != null && outcome == AndroidVaultBiometrics.Outcome.NOT_CONFIGURED ->
                                                VaultFailure(VaultFailureCode.STORAGE)
                                            authorization != null && outcome == AndroidVaultBiometrics.Outcome.INVALIDATED ->
                                                VaultFailure(biometricPresenter.policyChangedFailureCode)
                                            else -> biometricOutcomeFailure(outcome)
                                        }
                                        if (failure == null) commitSelectedCredential(current, attempt, reply)
                                        else reply(Result.failure(failure))
                                }
                            }
                        }
                    }
                }
            }, { completed ->
                scheduler.requireMain()
                if (operation !== current || current.phase != Phase.AUTHENTICATING) {
                    current.response?.fill(0)
                    current.response = null
                    return@present
                }
                current.prompt = null
                val failure = completed.exceptionOrNull()
                if (failure != null) {
                    val stable = stableFailure(failure)
                    val signingIntent = current.intent is Intent.RoundSign
                    val preserveFrozenReview = stable.code == VaultFailureCode.CANCELLED &&
                        activeFailure(current.ticket) == null && signingIntent
                    retire(current, stable, preserveNative = preserveFrozenReview)
                } else {
                    if (current.intent is Intent.PhraseReveal) {
                        current.response?.fill(0)
                        current.response = null
                        if (prepared !is VaultWordRead) {
                            retire(current, VaultFailure(VaultFailureCode.NATIVE)); return@present
                        }
                        current.phase = Phase.WORDS_AUTHORIZED
                        try { current.intent.whenDisplaySafe publish@{
                            scheduler.requireMain()
                            if (operation !== current || current.phase != Phase.WORDS_AUTHORIZED) return@publish
                            activeFailure(current.ticket)?.let { retire(current, it); return@publish }
                            val callback = current.completion
                            current.completion = null
                            current.reservation.credential?.completed("completed", value = mapOf(
                                "version" to 1, "id" to current.intent.id, "status" to "readAuthorized"))
                            if (runCatching { callback?.invoke(Result.success(null)) }.isFailure)
                                retire(current, VaultFailure(VaultFailureCode.NATIVE))
                        } } catch (error: Exception) { retire(current, stableFailure(error)) }
                        return@present
                    }
                    val response = current.response
                    current.response = null
                    current.phase = Phase.RUNNING
                    if (current.intent is Intent.AccountExport) {
                        response?.fill(0)
                        runAccountDisclosure(current)
                    } else handleRunResult(current, prepared as? VaultProtectedRead, Result.success(response))
                }
            }).also { current.credentialPresentation = it }
        } catch (failure: Exception) {
            retire(current, stableFailure(failure))
        }
    }

    private fun commitSelectedCredential(
        current: Operation,
        attempt: VaultCredentialAttempt,
        reply: (Result<ByteArray?>) -> Unit,
    ) {
        scheduler.worker {
            val result = runCatching { attempt.commit(lifetime, current.ticket) }
            current.credentialAttempt.compareAndSet(attempt, null)
            scheduler.main {
                if (operation !== current || current.phase != Phase.AUTHENTICATING) {
                    result.getOrNull()?.fill(0)
                    reply(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
                    return@main
                }
                val stable = result.exceptionOrNull()?.let(::stableFailure)
                if (stable != null) reply(Result.failure(stable))
                else {
                    current.response?.fill(0)
                    current.response = result.getOrNull()
                    reply(Result.success(null))
                }
            }
        }
    }

    private fun beginSelectedBiometric(
        current: Operation,
        binding: WalletCredentialBinding,
        completed: (AndroidVaultBiometrics.Outcome) -> Unit,
    ) {
        val presentation = current.credentialPresentation
            ?: run { retire(current, VaultFailure(VaultFailureCode.UNAVAILABLE)); return }
        presentation.prepareBiometrics { hidden ->
            scheduler.requireMain()
            if (operation !== current || current.phase != Phase.AUTHENTICATING) return@prepareBiometrics
            val failure = activeFailure(current.ticket)
                ?: if (!hidden) VaultFailure(VaultFailureCode.UNAVAILABLE) else null
            if (failure != null) { retire(current, failure); return@prepareBiometrics }
            current.biometricPrompt = try { biometricPresenter.present(binding, completed) }
            catch (error: Exception) { retire(current, stableFailure(error)); null }
        }
    }

    private fun runAuthenticated(current: Operation, cipher: Cipher?) {
        val credentialAction = current.prepared.get() as? VaultCredentialAction
        if (credentialAction != null) {
            prepareCredentialAction(current, credentialAction, cipher)
            return
        }
        // Cancellation, background and expiry can invalidate the ticket while
        // derivation/signing runs. Neither a late seed nor result is published.
        val ownedPrepared = current.prepared.get()
        scheduler.worker {
            val result: Result<ByteArray?> = runCatching {
                when (val prepared = ownedPrepared) {
                    is VaultProtectedCreation -> {
                        val intent = current.intent as Intent.Create
                        if (intent.restored) prepared.completeRestoreAndPersist(cipher, intent.draft,
                            lifetime, current.ticket, if(prepared.commitsViewing)null else intent.copyViewingToken())
                        else prepared.confirmAndPersist(cipher, intent.draft, intent.answers,
                            lifetime, current.ticket, if(prepared.commitsViewing)null else intent.copyViewingToken())
                    }
                    is VaultSelectedRead -> throw VaultFailure(VaultFailureCode.INVALID_INPUT)
                    is VaultProtectedRead -> prepared.finish(cipher, lifetime, current.ticket)
                    else -> throw VaultFailure(VaultFailureCode.CANCELLED)
                }
            }
            captureWalletAuthorization(current, result.getOrNull())
            scheduler.main {
                handleRunResult(current, ownedPrepared, result)
            }
        }
    }

    private fun prepareCredentialAction(
        current: Operation,
        action: VaultCredentialAction,
        cipher: Cipher?,
    ) {
        current.phase = Phase.RUNNING
        scheduler.worker {
            val result = runCatching {
                action.prepareFirstFactor(cipher, lifetime, current.ticket)
            }
            scheduler.main {
                if (operation !== current) {
                    result.getOrNull()?.let { closeLater(it, current.reservation.owner) }
                    return@main
                }
                result.getOrNull()?.let(current.credentialAttempt::set)
                val failure = activeFailure(current.ticket)
                    ?: result.exceptionOrNull()?.let(::stableFailure)
                if (failure != null) { retire(current, failure); return@main }
                val attempt = result.getOrThrow()
                val binding = attempt.binding
                val removal = (current.intent as? Intent.Wallet)?.biometricRemoval
                if (removal != null) {
                    if (binding == null || binding.method != removal.method ||
                        !binding.walletId.contentEquals(removal.walletId)) {
                        retire(current, VaultFailure(VaultFailureCode.CANCELLED))
                    } else commitCredentialAction(current, attempt)
                    return@main
                }
                if (binding == null || !biometricPresenter.isConfigured(binding)) {
                    commitCredentialAction(current, attempt)
                    return@main
                }
                current.phase = Phase.AUTHENTICATING
                val intent = current.intent as? Intent.Wallet
                    ?: run { retire(current, VaultFailure(VaultFailureCode.NATIVE)); return@main }
                intent.biometricPresented biometricReady@{ hidden ->
                    scheduler.requireMain()
                    if (operation !== current || current.phase != Phase.AUTHENTICATING) return@biometricReady
                    val inactive = activeFailure(current.ticket)
                        ?: if (!hidden) VaultFailure(VaultFailureCode.UNAVAILABLE) else null
                    if (inactive != null) { retire(current, inactive); return@biometricReady }
                    current.prompt = try {
                        biometricPresenter.present(binding) { outcome ->
                        scheduler.requireMain()
                        if (operation !== current || current.phase != Phase.AUTHENTICATING) return@present
                        current.prompt = null
                        if (outcome == AndroidVaultBiometrics.Outcome.STORAGE)
                            latchBiometricStorage(current)
                        val failure = if (intent.kind == 1 && outcome == AndroidVaultBiometrics.Outcome.LOCKED_OUT)
                            VaultFailure(VaultFailureCode.BIOMETRICS_LOCKED_OUT)
                        else biometricOutcomeFailure(outcome)
                        if (outcome == AndroidVaultBiometrics.Outcome.INVALIDATED && intent.kind == 1)
                            intent.biometricEnrollmentRetired()
                        if (failure == null) commitCredentialAction(current, attempt)
                        else retire(current, failure)
                        }
                    } catch (failure: Exception) {
                        retire(current, stableFailure(failure)); null
                    }
                }
            }
        }
    }

    private fun commitCredentialAction(current: Operation, attempt: VaultCredentialAttempt) {
        if (operation !== current) return
        current.phase = Phase.RUNNING
        scheduler.worker {
            val result = runCatching { attempt.commit(lifetime, current.ticket) }
            current.credentialAttempt.compareAndSet(attempt, null)
            captureWalletAuthorization(current, result.getOrNull())
            scheduler.main { handleRunResult(current, current.prepared.get(), result) }
        }
    }

    private fun latchBiometricStorage(current: Operation) {
        cleanupFault = true
        current.reservation.use.block()
        current.reservation.owner.block()
    }

    protected fun handleRunResult(
        current: Operation,
        ownedPrepared: AutoCloseable?,
        result: Result<ByteArray?>,
    ) {
                if (operation !== current) { result.getOrNull()?.fill(0); return }
                val inactive = activeFailure(current.ticket)
                if (inactive != null) {
                    result.getOrNull()?.fill(0)
                    retire(current, inactive); return
                }
                val failure = result.exceptionOrNull()
                if (failure != null) {
                    val stable=stableFailure(failure)
                    if (current.intent is Intent.Create && current.intent.setupAuthorization == null &&
                        ownedPrepared is VaultProtectedCreation && stable.code == VaultFailureCode.STORAGE && ownedPrepared.retryableFailure &&
                        !ownedPrepared.durableMutation
                    ) creationStorageRetry(current, stable)
                    else if(current.intent is Intent.Create && current.intent.setupAuthorization == null && stable.code in setOf(VaultFailureCode.PASSCODE_UNAVAILABLE,VaultFailureCode.PASSCODE_DELAYED) &&
                        ownedPrepared is VaultProtectedCreation && !ownedPrepared.durableMutation)creationPasscodeRetry(current,stable)
                    else retire(current,stable)
                    return
                }
                if (current.intent is Intent.PassphraseOpen) {
                    result.getOrNull()?.fill(0)
                    finishPassphraseOpen(current)
                    return
                }
                if(current.intent is Intent.Wallet || current.intent is Intent.Presentation){ complete(current,result);return }
                if (current.intent is Intent.NetworkEntry || current.intent is Intent.NetworkAuthorization) {
                    result.getOrNull()?.fill(0)
                    complete(current, result.map { null })
                    return
                }
                if (current.intent is Intent.RoundSign) {
                    // The round owner retains the response. Release only the
                    // exact protected read before handing its descriptor back.
                    complete(current, result)
                    return
                }
                // Like the account reveal, any Rust transition after admission
                // refuses the derived display.
                if (current.intent is Intent.PqReveal &&
                    !admission.isCurrent(current.intent.admissionTicket)) {
                    result.getOrNull()?.fill(0)
                    retire(current, VaultFailure(VaultFailureCode.CANCELLED))
                    return
                }
                // A shared-spend review has copied all public review data out
                // of the protected read. Release this Android custody before
                // the final, freshly authenticated signing read. The Rust
                // request handle remains owned by AndroidSharedSpendCoordinator.
                if(current.intent is Intent.Create && ownedPrepared is VaultProtectedCreation && ownedPrepared.commitsViewing){
                    result.getOrNull()?.fill(0)
                    if(!current.intent.cancelViewing() || nativeAccess.viewingStatus()!=0){
                        nativeAccess.viewingInvalidate();retire(current,VaultFailure(VaultFailureCode.STORAGE));return
                    }
                    complete(current,Result.success(null));return
                }
                if (current.intent is Intent.Create) {
                    val token = result.getOrNull() ?: run {
                        retire(current, VaultFailure(VaultFailureCode.STORAGE)); return
                    }
                    token.fill(0)
                    completeViewingInstall(current)
                } else if (current.intent is Intent.PhraseReveal && result.getOrNull() != null) {
                    publishPhraseDisplay(current, result.getOrThrow()!!)
                } else if (result.getOrNull() != null) {
                    current.phase = Phase.RESPONDED
                    current.response = result.getOrNull()
                    current.prepared.getAndSet(null)?.let { closeLater(it, current.reservation.owner) }
                    if (hasCleanupFault) { retire(current, VaultFailure(VaultFailureCode.STORAGE)); return }
                    val callback = current.completion
                    current.completion = null
                    callback?.invoke(result)
                } else {
                    complete(current, result)
                }
    }

    private fun finishPassphraseOpen(current: Operation) {
        val intent = current.intent as? Intent.PassphraseOpen ?: return
        val prepared = current.prepared.getAndSet(null)
        cleanupsPending++
        try {
            scheduler.worker {
                val cleanup = runCatching { prepared?.close() }
                scheduler.main {
                    cleanupsPending--
                    if (operation !== current) {
                        if (cleanup.isFailure) cleanupFault = true
                        notifyCleanupWaiters()
                        return@main
                    }
                    if (cleanup.isFailure) {
                        cleanupFault = true
                        retire(current, VaultFailure(VaultFailureCode.STORAGE))
                        notifyCleanupWaiters()
                        return@main
                    }
                    activeFailure(current.ticket)?.let {
                        retire(current, it)
                        notifyCleanupWaiters()
                        return@main
                    }
                    val status = try { admission.transition { sessions.commitPassphrase(intent.token) } }
                    catch (_: Exception) { -1 }
                    if (status != 0) {
                        val failure = when (status) {
                            1 -> VaultFailureCode.INVALID_INPUT
                            3 -> VaultFailureCode.BINDING_MISMATCH
                            8 -> VaultFailureCode.SIGNING_FAILED
                            9 -> VaultFailureCode.STORAGE
                            11 -> VaultFailureCode.NETWORK_MISMATCH
                            13 -> VaultFailureCode.RESOURCE_LIMIT
                            19 -> VaultFailureCode.UNSUPPORTED_ADDRESS
                            27 -> VaultFailureCode.EXTERNAL_SAPLING_RECIPIENT
                            28 -> VaultFailureCode.ORCHARD_INFLOW
                            29 -> VaultFailureCode.SAPLING_NEW_FUNDS
                            20 -> VaultFailureCode.CONSENSUS_BRANCH_EXPIRY
                            31 -> VaultFailureCode.EXPIRY_OUT_OF_RANGE
                            21 -> VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED
                            22 -> VaultFailureCode.UNSUPPORTED_REQUEST
                            23 -> VaultFailureCode.UNSUPPORTED_VERSION
                            4 -> VaultFailureCode.BUSY
                            5 -> VaultFailureCode.EXPIRED
                            7, 14, 15 -> VaultFailureCode.UNAVAILABLE
                            else -> VaultFailureCode.NATIVE
                        }
                        retire(current, VaultFailure(failure))
                        notifyCleanupWaiters()
                        return@main
                    }
                    current.passphrase?.let { parent ->
                        check(passphraseOwner === parent)
                        passphraseOwner = null
                    }
                    operation = null
                    lifetime.cancel(current.ticket)
                    current.phase = Phase.FINISHED
                    current.timer?.close()
                    current.prompt?.close()
                    current.prompt = null
                    val callback = current.completion
                    current.completion = null
                    eraseIntent(current.intent, current.reservation.owner)
                    closeReservation(current.reservation)
                    callback?.invoke(Result.success(null))
                    notifyCleanupWaiters()
                }
            }
        } catch (_: Exception) {
            cleanupsPending--
            retainUnverified(current, current.reservation.owner)
            prepared?.let(unverifiedCleanup::add)
            retire(current, VaultFailure(VaultFailureCode.STORAGE))
            notifyCleanupWaiters()
        }
    }

    private fun completeViewingInstall(current: Operation) {
        operation = null
        lifetime.cancel(current.ticket)
        current.phase = Phase.FINISHED
        current.timer?.close()
        val prepared = current.prepared.getAndSet(null)
        val callback = current.completion
        current.completion = null
        val viewing = (current.intent as? Intent.Create)?.takeViewingForCommit()
            ?: error("Viewing completion requires a viewing owner")
        cleanupsPending++
        try {
            scheduler.worker {
                var closed = true
                if (runCatching { prepared?.close() }.isFailure) closed = false
                if (!eraseIntent(current.intent, current.reservation.owner)) closed = false
                closeReservation(current.reservation)
                val committed = closed && admission.transition { viewing.commit() }
                if (!committed) {
                    viewing.cancel()
                    cleanupFault = true
                }
                scheduler.main {
                    cleanupsPending--
                    callback?.invoke(if (committed) Result.success(null)
                        else Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
                    notifyCleanupWaiters()
                }
            }
        } catch (_: Exception) {
            retainUnverified(current, current.reservation.owner)
            prepared?.let(unverifiedCleanup::add)
            eraseIntent(current.intent, current.reservation.owner)
            closeReservation(current.reservation)
            if (!runCatching { viewing.cancel() }.getOrDefault(false)) cleanupFault = true
            cleanupFault = true
            cleanupsPending--
            callback?.invoke(Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
            notifyCleanupWaiters()
        }
    }

    private fun complete(current: Operation, result: Result<ByteArray?>) {
        operation = null
        lifetime.cancel(current.ticket)
        current.phase = Phase.FINISHED
        current.timer?.close()
        val prepared = current.prepared.getAndSet(null)
        val credentialAttempt = current.credentialAttempt.getAndSet(null)
        val callback = current.completion
        current.completion = null
        // A completed creation may be followed immediately by inventory. Keep
        // custody busy until its exact prepared resources have left the worker.
        cleanupsPending++
        fun finished() {
            cleanupsPending--
            val authorization = current.walletAuthorization.getAndSet(null)
            try {
                callback?.invoke(if (hasCleanupFault) Result.failure(VaultFailure(VaultFailureCode.STORAGE)) else result)
            } finally {
                authorization?.fill(0)
                notifyCleanupWaiters()
            }
        }
        try {
            scheduler.worker {
                current.signingAuthorization?.close()
                if (runCatching { credentialAttempt?.close() }.isFailure) cleanupFault = true
                if (runCatching { prepared?.close() }.isFailure) cleanupFault = true
                eraseIntent(current.intent, current.reservation.owner)
                closeReservation(current.reservation)
                scheduler.main { finished() }
            }
        } catch (_: Exception) {
            retainUnverified(current, current.reservation.owner)
            credentialAttempt?.let(unverifiedCleanup::add)
            prepared?.let(unverifiedCleanup::add)
            closeReservation(current.reservation)
            finished()
        }
    }

    protected fun retire(
        current: Operation, failure: VaultFailure?, cleanupCompletion: ((Result<Unit>) -> Unit)? = null,
        preserveNative: Boolean = false,
    ) {
        if (operation !== current) return
        cleanupsPending++
        // Serialize revocation with every native file commit before reading its mutation flag.
        lifetime.cancel(current.ticket)
        val uncertainCreation=(current.prepared.get() as? VaultProtectedCreation)?.durableMutation==true || (current.prepared.get() as? VaultProtectedRead)?.durableMutation==true
        val terminalFailure = if (uncertainCreation) VaultFailure(VaultFailureCode.STORAGE) else failure
        current.passphrase?.let { parent ->
            if (passphraseOwner === parent) {
                parent.phase = PassphrasePhase.CLOSING
                passphraseOwner = null
                retiringPassphrase = parent
            }
        }
        operation = null
        current.phase = Phase.FINISHED
        current.timer?.close()
        runCatching { current.prompt?.close() }
        current.prompt = null
        runCatching { current.biometricPrompt?.close() }
        current.biometricPrompt = null
        if (uncertainCreation || failure != null &&
            (failure.invalidatesViewing || protectedCustodyFault(current.intent, failure.code))) {
            val invalidated = runCatching { admission.transition { nativeAccess.viewingInvalidate() == 0 } }
                .getOrDefault(false)
            if (!invalidated) cleanupFault = true
        }
        (current.intent as? Intent.PhraseReveal)?.let { intent ->
            if (runCatching { intent.conceal(failure ?: VaultFailure(VaultFailureCode.CANCELLED)) }.isFailure) cleanupFault = true
        }
        current.response?.fill(0)
        current.response = null
        val reason = when (failure?.code) {
            VaultFailureCode.DENIED -> 2
            VaultFailureCode.UNAVAILABLE -> 3
            else -> 1
        }
        val released = if (preserveNative || current.intent is Intent.PassphraseOpen || current.intent is Intent.RoundSign) true
        else releaseNative(current.intent, reason)
        if (!released) cleanupFault = true
        // The serial worker owns any already-running derivation and its answers.
        // Queue erasure after that worker, never race zeroization with JNI.
        val prepared = current.prepared.getAndSet(null)
        val credentialAttempt = current.credentialAttempt.getAndSet(null)
        val callback = current.completion
        current.completion = null
        try { scheduler.worker {
            var cleaned = true
            current.signingAuthorization?.close()
            if (runCatching { credentialAttempt?.close() }.isFailure) cleaned = false
            if (runCatching { prepared?.close() }.isFailure) cleaned = false
            current.walletAuthorization.getAndSet(null)?.let { authorization ->
                try {
                    if (runCatching { walletAuthorizationCancel(authorization) }.getOrDefault(false).not())
                        cleaned = false
                } finally { authorization.fill(0) }
            }
            if (!preserveNative && current.intent is Intent.RoundSign && !releaseNative(current.intent, reason))
                cleaned = false
            val passphrase = current.intent as? Intent.PassphraseOpen
            if (passphrase != null && runCatching {
                    admission.transition { sessions.cancelPassphrase(passphrase.token) }
                }.getOrNull() !in setOf(0, 5, 6, 15)) cleaned = false
            if (!eraseIntent(current.intent, current.reservation.owner)) cleaned = false
            if (!cleaned) cleanupFault = true
            closeReservation(current.reservation)
            scheduler.main {
                cleanupsPending--
                // Cancellation cannot report a harmless close once a document may have changed.
                if(uncertainCreation)cleanupFault=true
                val cleanup = cleanupResult()
                cleanupCompletion?.invoke(cleanup)
                notifyCleanupWaiters()
                if (failure != null) callback?.invoke(Result.failure(
                    if (cleanup.isFailure) VaultFailure(VaultFailureCode.STORAGE, failure.diagnostic)
                    else checkNotNull(terminalFailure),
                ))
            }
        } } catch (_: Exception) {
            retainUnverified(current, current.reservation.owner)
            credentialAttempt?.let(unverifiedCleanup::add)
            prepared?.let(unverifiedCleanup::add)
            closeReservation(current.reservation)
            cleanupsPending--
            runCatching { cleanupCompletion?.invoke(cleanupResult()) }
            notifyCleanupWaiters()
            runCatching { callback?.invoke(Result.failure(VaultFailure(VaultFailureCode.STORAGE, failure?.diagnostic))) }
        }
    }

    private fun captureWalletAuthorization(current: Operation, packet: ByteArray?) {
        val intent = current.intent as? Intent.Wallet ?: return
        if (intent.kind != 3 || packet == null || packet.size != 44) return
        val source = ByteBuffer.wrap(packet)
        if (source.int != 0) return
        source.long
        val authorization = ByteArray(32).also(source::get)
        if (authorization.all { it == 0.toByte() } ||
            !current.walletAuthorization.compareAndSet(null, authorization)
        ) {
            authorization.fill(0)
        }
    }

    private fun releaseNative(intent: Intent, reason: Int = 1): Boolean = admission.transition {
        // Review adoption can still be running on the serial worker. Its Read
        // retains the handle and cancels it after derivation drains in retire.
        if (intent is Intent.AccountExport) {
            return@transition runCatching {
                sessions.cancelAccountExport(intent.token) in setOf(0, 5, 6)
            }.getOrDefault(false)
        }
        if (intent is Intent.NetworkEntry || intent is Intent.NetworkAuthorization) return@transition true
        // No Rust session exists. Its read releases the read's token once the reveal is
        // done, which withdraws a reveal grant that was never used.
        if (intent is Intent.PqReveal) return@transition true
        if (intent is Intent.PhraseReveal) {
            return@transition runCatching { sessions.cancelHandle(intent.handle) in setOf(0, 2, 5) }.getOrDefault(false)
        }
        if (intent is Intent.PassphraseOpen) {
            return@transition false
        }
        if (intent is Intent.RoundSign) {
            return@transition runCatching {
                if (intent.published.get()) nativeAccess.roundTerminate(intent.terminal) in setOf(0, 2, 5)
                else nativeAccess.roundConceal(intent.requestRetire) in setOf(0, 2, 5)
            }.getOrDefault(false)
        }
        // Expired means the native owner has already removed its state. Other
        // nonzero statuses are not proof of cleanup, including a consumed draft.
        val released = runCatching {
            val status = when (intent) {
                is Intent.RoundSign -> error("Round signing uses exact cleanup")
                is Intent.PhraseReveal -> error("Phrase viewing uses exact cleanup")
                is Intent.Create -> {
                    val draft = sessions.abortDraft(intent.draft)
                    if (!intent.cancelViewing()) return@transition false
                    draft
                }
                is Intent.Wallet, is Intent.Presentation -> 0
                is Intent.NetworkEntry -> error("Network entry uses exact cleanup")
                is Intent.NetworkAuthorization -> error("Network authorization uses exact cleanup")
                is Intent.AccountExport -> error("Account exports use exact cleanup")
                is Intent.PqReveal -> error("A Quantum-Safe reveal has no native session")
                is Intent.PassphraseOpen -> error("Passphrase opening uses exact cleanup")
            }
            status == 0 || status == 5
        }.getOrDefault(false)
        released || runCatching { sessions.reset() }.getOrDefault(false)
    }

    private fun protectedCustodyFault(intent: Intent, code: VaultFailureCode): Boolean {
        val freshRead = intent is Intent.RoundSign || intent is Intent.PhraseReveal ||
            intent is Intent.PassphraseOpen || intent is Intent.PqReveal
        return freshRead && code in setOf(
            VaultFailureCode.CUSTODY_MISSING,
            VaultFailureCode.CUSTODY_CORRUPT,
            VaultFailureCode.NETWORK_MISMATCH,
        )
    }

    private fun closeLater(prepared: AutoCloseable, owner: AndroidVaultStorageGate.Owner) {
        cleanupsPending++
        try { scheduler.worker {
            if (runCatching { prepared.close() }.isFailure) cleanupFault = true
            scheduler.main { cleanupsPending--; notifyCleanupWaiters() }
        } } catch (_: Exception) {
            retainUnverified(prepared, owner)
            cleanupsPending--
            notifyCleanupWaiters()
        }
    }

    private fun retainUnverified(resource: Any, owner: AndroidVaultStorageGate.Owner) {
        cleanupFault = true
        owner.block()
        unverifiedCleanup.add(resource)
    }

    protected fun closeRejectedSetupBiometric(
        enrollment: AndroidVaultBiometrics.PendingEnrollment?,
    ): Boolean = try {
        enrollment?.close()
        true
    } catch (_: Exception) {
        cleanupFault = true
        false
    }

    private fun eraseIntent(intent: Intent, owner: AndroidVaultStorageGate.Owner?): Boolean = try {
        intent.erase()
        true
    } catch (_: Exception) {
        cleanupFault = true
        owner?.block()
        false
    }

    protected fun cleanupResult(): Result<Unit> = if (hasCleanupFault) {
        Result.failure(VaultFailure(VaultFailureCode.STORAGE))
    } else Result.success(Unit)

    protected fun reserve(deadline: Long): Reservation {
        val exactOwner = owner()
        val use = exactOwner.acquireUse()
        var ticket: AndroidVaultLifetime.Ticket? = null
        try {
            ticket = lifetime.reserve(deadline)
            return Reservation(ticket, exactOwner, use, credentialOwner(exactOwner))
        } catch (failure: Throwable) {
            ticket?.let { lifetime.cancel(it) }
            use.close()
            throw failure
        }
    }

    protected fun closeReservation(reservation: Reservation) {
        if (hasCleanupFault) reservation.use.block()
        reservation.use.close()
    }

    protected fun notifyCleanupWaiters() {
        if (cleanupsPending != 0 || keylessWork) return
        closeWork?.let { work ->
            if (!work.scheduled) scheduler.main { driveContextClose(work) }
            return
        }
        if (sessionState().closePending) return
        if (cleanupWaiters.isEmpty()) return
        val callbacks = cleanupWaiters.toList()
        cleanupWaiters.clear()
        val result = cleanupResult()
        callbacks.forEach { runCatching { it(result) } }
    }

    private fun cipher(current: Operation): Cipher? = when (val prepared = current.prepared.get()) {
        is VaultProtectedCreation -> prepared.cipher
        is VaultProtectedRead -> prepared.cipher
        else -> null
    }

    protected fun stableFailure(failure: Throwable): VaultFailure =
        if(failure is VaultFailure) failure else VaultFailure(AndroidVaultStore.failureCode(failure as? Exception ?: Exception()))

    protected fun activeFailure(ticket: AndroidVaultLifetime.Ticket): VaultFailure? =
        runCatching { lifetime.requireActive(ticket) }.exceptionOrNull()?.let(::stableFailure)
}
