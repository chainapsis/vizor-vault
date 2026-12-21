package com.keplr.vizor.vault
import java.util.concurrent.atomic.AtomicReference
internal sealed class VaultOperationLifecycle(
    protected val store: (AndroidVaultStorageGate.Owner) -> VaultProtectedStore,
    protected val admission: AndroidRustAdmission,
    protected val scheduler: VaultScheduler,
    protected val sessions: VaultNativeSessions,
    protected val owner: () -> AndroidVaultStorageGate.Owner,
    protected val onCustodyAdmission: () -> Unit,
    protected val nativeAccess: VaultNativeAccess,
    protected val credentialOwner: (AndroidVaultStorageGate.Owner) -> CredentialOperationHandle?,
) {
    protected enum class Phase {
        INPUT,
        PREPARING,
        READY_TO_AUTHENTICATE,
        AUTHENTICATING,
        WORDS_AUTHORIZED,
        RUNNING,
        RESPONDED,
        RENDERING,
        DISPLAY_READY,
        FINISHED,
    }
    protected sealed interface Intent {
        class NetworkEntry(val token: ByteArray) : Intent
        class NetworkAuthorization(val token: ByteArray) : Intent
        class AccountExport(
            val id: String,
            val kind: AndroidAccountExportKind,
            val token: ByteArray,
            val admissionTicket: Long,
            val onAuthorized: () -> Unit = {},
        ) : Intent
        class RoundSign(val lease: ByteArray) : Intent
        class PhraseReveal(val id: String, val handle: ByteArray, val conceal: (VaultFailure) -> Unit,
            val whenDisplaySafe: (() -> Unit) -> Unit) : Intent
        /** No Rust session: the purpose-6 read grant is bound to [operation], the reveal id. */
        class PqReveal(val kind: AndroidPqReveal, val operation: ByteArray, val admissionTicket: Long, val onAuthorized: () -> Unit = {}) : Intent
        fun erase() {
            when (this) {
                is NetworkEntry -> token.fill(0)
                is NetworkAuthorization -> token.fill(0)
                is RoundSign -> lease.fill(0)
                is PhraseReveal -> handle.fill(0)
                is AccountExport -> token.fill(0)
                is PqReveal -> operation.fill(0)
            }
        }
    }
    protected class Reservation(val ticket: AndroidVaultLifetime.Ticket,
        val owner: AndroidVaultStorageGate.Owner, val use: AndroidVaultStorageGate.Use,
        val credential: CredentialOperationHandle? = null)
    protected class UntimedCustody(
        val owner: AndroidVaultStorageGate.Owner, val use: AndroidVaultStorageGate.Use,
    )
    protected class PhraseDisplay(
        val intent: Intent.PhraseReveal, val packet: ByteArray, val custody: UntimedCustody,
    )
    protected class Operation(
        val reservation: Reservation, val intent: Intent,
        var completion: ((Result<ByteArray?>) -> Unit)?,
        val signingAuthorization: WalletSigningAuthorization? = null,
    ) {
        val ticket get() = reservation.ticket
        var phase = Phase.PREPARING
        var timer: AutoCloseable? = null
        var prompt: AutoCloseable? = null
        // The native display borrows this exact array. Discard/inactivity also
        // erases bytes already delivered to its completion callback.
        var response: ByteArray? = null
        val prepared = AtomicReference<AutoCloseable?>()
    }
    protected val lifetime = AndroidVaultLifetime { scheduler.now() }
    protected var operation: Operation? = null
    protected var phraseDisplay: PhraseDisplay? = null
        private set
    // Hidden closes whose answer has not arrived yet.
    private var closeReplies = 0
    @Volatile protected var cleanupFault = false
    @Volatile protected var cleanupsPending = 0
    protected val cleanupWaiters = mutableListOf<(Result<Unit>) -> Unit>()
    // Rejected cleanup cannot prove that a worker's borrowed resources drained.
    // Retain them behind a process fault; never erase their input concurrently.
    private val unverifiedCleanup = mutableListOf<Any>()
    val hasCleanupFault: Boolean get() = cleanupFault || sessionState().faulted
    val isBusy: Boolean get() = phraseDisplay != null ||
        lifetime.hasPending() || cleanupsPending != 0 ||
        closeReplies != 0 || sessionState().closePending
    fun resume() { scheduler.requireMain(); lifetime.resume() }
    fun stop() {
        scheduler.requireMain()
        lifetime.background()
        cancelInternal(null, "background")
    }
    fun lifecycleDrainApplied() {
        scheduler.requireMain()
        notifyCleanupWaiters()
    }
    private fun sessionCommand(command: Int, ticket: Long = 0): SessionTransitionResult =
        runCatching { sessions.sessionTransition(command, ticket) }
            .getOrElse {
                cleanupFault = true
                runCatching { sessions.sessionTransition(SessionCommand.CLEANUP_FAILED, ticket) }
                SessionTransitionResult.unavailable()
            }
    protected fun sessionState() = sessionCommand(SessionCommand.STATE)
    protected fun requestContextClose(completion: ((Result<Boolean>) -> Unit)?) {
        closeReplies++
        sessions.closeHidden { reply ->
            closeReplies--
            val failure = when {
                reply == LifecycleReply.INTERRUPTED -> VaultFailureCode.UNAVAILABLE
                cleanupFault || reply !in setOf(LifecycleReply.CLOSED, LifecycleReply.NOT_OPEN) -> VaultFailureCode.STORAGE
                else -> null
            }
            if (failure == VaultFailureCode.STORAGE) cleanupFault = true
            try { completion?.invoke(failure?.let { Result.failure(VaultFailure(it)) } ?: Result.success(reply == LifecycleReply.CLOSED)) }
            finally { notifyCleanupWaiters() }
        }
    }
    fun cancel(completion: ((Result<Unit>) -> Unit)? = null) = cancelInternal(completion, null)
    fun cancelForLifecycle(credentialReason: String, completion: ((Result<Unit>) -> Unit)? = null) =
        cancelInternal(completion, credentialReason)
    private fun cancelInternal(completion: ((Result<Unit>) -> Unit)?, credentialReason: String?) {
        scheduler.requireMain()
        completion?.let(cleanupWaiters::add)
        val current = operation
        when {
            // Only the user's own cancellation keeps a signing review.
            current != null -> retire(current, VaultFailure(
                if (current.intent is Intent.RoundSign) VaultFailureCode.INACTIVE else VaultFailureCode.CANCELLED),
                credentialReason = credentialReason)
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
    protected fun closeUntimedCustody(custody: UntimedCustody) {
        if (hasCleanupFault) custody.use.block()
        custody.use.close()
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
    protected fun renderAccount(
        completion: (Result<ByteArray?>) -> Unit,
        roundTripRaw: (ByteArray) -> ByteArray = { it.copyOf() },
    ) {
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
                            AndroidAccountExportKind.ACCOUNT -> {
                                val canonical = roundTripRaw(raw)
                                try {
                                    AccountReveal.consumeDisplay(sessions.renderAccount(canonical), ::vaultAccountDisplayFailure)
                                } finally { canonical.fill(0) }
                            }
                            AndroidAccountExportKind.RECEIVE_ADDRESS -> raw.copyOf()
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
    protected fun retire(
        current: Operation, failure: VaultFailure?, cleanupCompletion: ((Result<Unit>) -> Unit)? = null,
        credentialReason: String? = null,
    ) {
        if (operation !== current) return
        cleanupsPending++
        // Serialize revocation with every native file commit before reading its mutation flag.
        lifetime.cancel(current.ticket)
        val uncertainMutation = (current.prepared.get() as? VaultProtectedRead)?.durableMutation == true
        val terminalFailure = if (uncertainMutation) VaultFailure(VaultFailureCode.STORAGE) else failure
        operation = null
        current.phase = Phase.FINISHED
        current.timer?.close()
        if (failure != null) {
            val native = current.reservation.credential as? NativeCredentialOperation
            if (native != null && native.currentRequest() != null) when {
                credentialReason != null -> native.retire(credentialReason)
                failure.code == VaultFailureCode.EXPIRED -> native.retire("expired")
                else -> native.cancelChild(CredentialReason.USER)
            } else if (current.intent is Intent.RoundSign && failure.code == VaultFailureCode.EXPIRED)
                current.reservation.credential?.retire("expired", interruptCredential = false)
        }
        runCatching { current.prompt?.close() }
        current.prompt = null
        if (uncertainMutation || failure != null &&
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
        val released = releaseNative(current.intent)
        if (!released) cleanupFault = true
        // The serial worker owns any already-running derivation and its answers.
        // Queue erasure after that worker, never race zeroization with JNI.
        val prepared = current.prepared.getAndSet(null)
        val callback = current.completion
        current.completion = null
        try { scheduler.worker {
            var cleaned = true
            // The running commit is ahead of this worker task, so its durable flag is now final.
            val settledMutation = uncertainMutation ||
                (prepared as? VaultProtectedRead)?.durableMutation == true
            current.signingAuthorization?.close()
            if (runCatching { prepared?.close() }.isFailure) cleaned = false
            if (!eraseIntent(current.intent, current.reservation.owner)) cleaned = false
            if (!cleaned) cleanupFault = true
            closeReservation(current.reservation)
            scheduler.main {
                cleanupsPending--
                // Cancellation cannot report a harmless close once a document may have changed.
                if(settledMutation)cleanupFault=true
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
            prepared?.let(unverifiedCleanup::add)
            closeReservation(current.reservation)
            cleanupsPending--
            runCatching { cleanupCompletion?.invoke(cleanupResult()) }
            notifyCleanupWaiters()
            runCatching { callback?.invoke(Result.failure(VaultFailure(VaultFailureCode.STORAGE, failure?.diagnostic))) }
        }
    }
    protected fun releaseNative(intent: Intent): Boolean = admission.transition {
        when (intent) {
            is Intent.AccountExport -> runCatching {
                sessions.cancelAccountExport(intent.token) in exportCancelStatuses
            }.getOrDefault(false)
            is Intent.PhraseReveal -> runCatching {
                sessions.cancelHandle(intent.handle) in releasedStatuses
            }.getOrDefault(false)
            // These leases drain with their Rust work or selected grant.
            is Intent.NetworkEntry, is Intent.NetworkAuthorization, is Intent.RoundSign, is Intent.PqReveal -> true
        }
    }
    private fun protectedCustodyFault(intent: Intent, code: VaultFailureCode): Boolean {
        val freshRead = intent is Intent.RoundSign || intent is Intent.PhraseReveal ||
            intent is Intent.PqReveal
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
        if (cleanupsPending != 0) return
        if (closeReplies != 0 || sessionState().closePending) return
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
