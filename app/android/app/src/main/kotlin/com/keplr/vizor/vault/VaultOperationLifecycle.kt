package com.keplr.vizor.vault

import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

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
    protected var keylessWork = false
        private set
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
                VaultStatusCode.VIEWING_STALE -> Result.failure(VaultFailure(VaultFailureCode.UNAVAILABLE))
                else -> {
                    // A standalone close has no later Lock to retire the hidden owner.
                    cleanupFault = true
                    sessionCommand(SessionCommand.CLEANUP_FAILED, work.ticket)
                    runCatching { admission.transition { nativeAccess.viewingInvalidate() } }
                    val code = if (terminal.status == VaultStatusCode.EXPIRED) VaultFailureCode.EXPIRED else VaultFailureCode.STORAGE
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
                        if (step.status == VaultStatusCode.PENDING) Thread.sleep(10)
                    } while (step.status == VaultStatusCode.PENDING)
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
                    check(status in passphraseCancelStatuses)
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

    protected fun installPhraseDisplay(display: PhraseDisplay) {
        phraseDisplay = display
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
                    admission.transition { check(sessions.cancelHandle(display.intent.handle) in releasedStatuses) }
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
            if (runCatching { nativeAccess.cancelHandle(handle) }.getOrNull() !in releasedStatuses) {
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
        val approvalExpired = current.intent is Intent.RoundSign && failure?.code == VaultFailureCode.EXPIRED
        if (approvalExpired) current.reservation.credential?.retire("expired", interruptCredential = false)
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
            // The signing adapter rolls back its exact lease after this worker drains.
            if (!preserveNative && !approvalExpired && current.intent is Intent.RoundSign && !releaseNative(current.intent, reason))
                cleaned = false
            val passphrase = current.intent as? Intent.PassphraseOpen
            if (passphrase != null && runCatching {
                    admission.transition { sessions.cancelPassphrase(passphrase.token) }
                }.getOrNull() !in passphraseCancelStatuses) cleaned = false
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

    protected fun releaseNative(intent: Intent, reason: Int = 1): Boolean = admission.transition {
        // Review adoption can still be running on the serial worker. Its Read
        // retains the handle and cancels it after derivation drains in retire.
        if (intent is Intent.AccountExport) {
            return@transition runCatching {
                sessions.cancelAccountExport(intent.token) in exportCancelStatuses
            }.getOrDefault(false)
        }
        if (intent is Intent.NetworkEntry || intent is Intent.NetworkAuthorization) return@transition true
        // No Rust session exists. Its read releases the read's token once the reveal is
        // done, which withdraws a reveal grant that was never used.
        if (intent is Intent.PqReveal) return@transition true
        if (intent is Intent.PhraseReveal) {
            return@transition runCatching { sessions.cancelHandle(intent.handle) in releasedStatuses }.getOrDefault(false)
        }
        if (intent is Intent.PassphraseOpen) {
            return@transition false
        }
        if (intent is Intent.RoundSign) {
            return@transition runCatching {
                if (intent.published.get()) nativeAccess.roundTerminate(intent.terminal) in releasedStatuses
                else nativeAccess.roundConceal(intent.requestRetire) in releasedStatuses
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
            status in draftReleasedStatuses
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

    protected fun retainCleanupCompanion(resource: Any) {
        unverifiedCleanup.add(resource)
    }

    protected fun retainUnverified(resource: Any, owner: AndroidVaultStorageGate.Owner) {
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

    protected fun eraseIntent(intent: Intent, owner: AndroidVaultStorageGate.Owner?): Boolean = try {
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

    protected fun stableFailure(failure: Throwable): VaultFailure =
        if(failure is VaultFailure) failure else VaultFailure(AndroidVaultStore.failureCode(failure as? Exception ?: Exception()))

    protected fun activeFailure(ticket: AndroidVaultLifetime.Ticket): VaultFailure? =
        runCatching { lifetime.requireActive(ticket) }.exceptionOrNull()?.let(::stableFailure)
}
