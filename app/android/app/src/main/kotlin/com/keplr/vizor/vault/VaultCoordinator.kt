package com.keplr.vizor.vault
import android.app.Activity
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicReference
import javax.crypto.Cipher
/** An action budget is independent of the retained QR presentation owner. */
internal fun protectedActionDeadline(now: Long, budgetMs: Long = VaultLimits.PROTECTED_ACTION_MS): Long? =
    if (now < 0 || budgetMs !in 1..VaultLimits.PROTECTED_ACTION_MS || now > Long.MAX_VALUE - budgetMs) null
    else now + budgetMs
internal class AndroidViewingInstallOwner(
    token: ByteArray,
    private val native: VaultNativeAccess,
) {
    private var owned: ByteArray? = token.copyOf()
    init { token.fill(0) }
    @Synchronized fun copyToken(): ByteArray = owned?.copyOf()
        ?: throw VaultFailure(VaultFailureCode.CANCELLED)
    @Synchronized fun commit(): Boolean {
        val token = owned ?: return false
        owned = null
        return try {
            if (native.viewingInstallCommit(token) == 0) true
            else {
                native.viewingInstallCancel(token)
                false
            }
        } finally { token.fill(0) }
    }
    @Synchronized fun cancel(): Boolean {
        val token = owned ?: return true
        owned = null
        return try { native.viewingInstallCancel(token) in installCancelStatuses }
        finally { token.fill(0) }
    }
}
/// Native product UI owns this coordinator. Flutter can never supply a secret,
/// passcode-verification result, or initialized custody Cipher through a channel.
internal class AndroidVaultCoordinator(
    store: (AndroidVaultStorageGate.Owner) -> VaultProtectedStore,
    admission: AndroidRustAdmission,
    scheduler: VaultScheduler,
    sessions: VaultNativeSessions,
    owner: () -> AndroidVaultStorageGate.Owner,
    onCustodyAdmission: () -> Unit,
    nativeAccess: VaultNativeAccess = DirectVaultNativeAccess,
    private val walletAuthorizationCancel: (ByteArray) -> Boolean = WalletNative::release,
    biometricPresenter: WalletBiometricPresenter = MissingWalletBiometricPresenter,
    credentialOwner: (AndroidVaultStorageGate.Owner) -> CredentialOperationHandle? = { null },
) : VaultDisclosureOperations(
    store, admission, scheduler, sessions, owner, onCustodyAdmission,
    nativeAccess, biometricPresenter, credentialOwner,
) {
    fun prepareNetworkEntry(token: ByteArray, completion: (Result<Unit>) -> Unit) {
        scheduler.requireMain()
        if (token.size != 32 || token.all { it == 0.toByte() }) {
            completion(Result.failure(VaultFailure(VaultFailureCode.NATIVE))); return
        }
        start(Intent.NetworkEntry(token.copyOf()), { completion(it.map { Unit }) })
    }
    fun authorizeNetworkSwitch(token: ByteArray, deadline: Long, completion: (Result<Unit>) -> Unit) {
        scheduler.requireMain()
        if (token.size != 32 || token.all { it == 0.toByte() }) {
            completion(Result.failure(VaultFailure(VaultFailureCode.NATIVE))); return
        }
        start(Intent.NetworkAuthorization(token.copyOf()), { completion(it.map { Unit }) }, deadline = deadline)
    }
    fun finishRound(id: String, lease: ByteArray, completion: (Result<ByteArray>) -> Unit) {
        scheduler.requireMain()
        if (!id.matches(Regex("^[0-9a-f]{64}$")) ||
            lease.size != 32 || lease.all { it == 0.toByte() }) {
            completion(Result.failure(VaultFailure(VaultFailureCode.NATIVE))); return
        }
        start(Intent.RoundSign(lease.copyOf()), { result ->
            completion(result.mapCatching { it ?: throw VaultFailure(VaultFailureCode.NATIVE) })
        }, deadline = AndroidVaultLifetime.NO_DEADLINE)
        sessions.lifecycleWake()
    }
    /** Rust closed the approval window or the round. Only the credential work ends here. */
    fun endApproval(code: VaultFailureCode) {
        scheduler.requireMain()
        operation?.takeIf { it.intent is Intent.RoundSign }?.let { retire(it, VaultFailure(code)) }
    }
    fun releaseRecoveryPIN(authorization: ByteArray, completion: (Result<Unit>) -> Unit) {
        scheduler.requireMain()
        val exactOwner = runCatching(owner).getOrNull()
        cleanupsPending++
        fun finish() {
            cleanupsPending--
            completion(cleanupResult())
            notifyCleanupWaiters()
        }
        try {
            scheduler.worker {
                try { if (!walletAuthorizationCancel(authorization)) cleanupFault = true }
                catch (_: Exception) { cleanupFault = true }
                finally { authorization.fill(0) }
                if (hasCleanupFault) exactOwner?.block()
                scheduler.main(::finish)
            }
        } catch (_: Exception) {
            authorization.fill(0)
            cleanupFault = true
            exactOwner?.block()
            finish()
        }
    }
    fun createConfirmedDraft(
        profile: AndroidVaultProfile, token: ByteArray, answers: ByteArray, deadline: Long,
        setupAuthorization: ByteArray,
        setupBiometric: AndroidVaultBiometrics.PendingEnrollment? = null,
        completion: (Result<ByteArray?>) -> Unit,
    ): Boolean {
        scheduler.requireMain()
        if (token.size != 32 || answers.isNotEmpty()) {
            val clean = closeRejectedSetupBiometric(setupBiometric)
            completion(Result.failure(VaultFailure(if (clean) VaultFailureCode.CORRUPT else VaultFailureCode.STORAGE)))
            return false
        }
        if (deadline <= scheduler.now() || deadline - scheduler.now() > VaultLimits.SETUP_DRAFT_MS) {
            val clean = closeRejectedSetupBiometric(setupBiometric)
            completion(Result.failure(VaultFailure(if (clean) VaultFailureCode.EXPIRED else VaultFailureCode.STORAGE)))
            return false
        }
        val viewing = try { beginViewingInstall() }
        catch (failure: Exception) {
            val clean = closeRejectedSetupBiometric(setupBiometric)
            completion(Result.failure(if (clean) stableFailure(failure)
                else VaultFailure(VaultFailureCode.STORAGE)))
            return false
        }
        val intent = Intent.Create(
            profile, token.copyOf(), answers.copyOf(), false,
            viewing, setupAuthorization.copyOf(), setupBiometric,
        )
        return start(intent, completion, deadline = deadline)
    }
    fun completeRestoredDraft(
        profile: AndroidVaultProfile, token: ByteArray,
        deadline: Long,
        setupAuthorization: ByteArray,
        setupBiometric: AndroidVaultBiometrics.PendingEnrollment? = null,
        completion: (Result<ByteArray?>) -> Unit,
    ): Boolean {
        scheduler.requireMain()
        if (token.size != 32) {
            val clean = closeRejectedSetupBiometric(setupBiometric)
            completion(Result.failure(VaultFailure(if (clean) VaultFailureCode.CORRUPT else VaultFailureCode.STORAGE)))
            return false
        }
        if (deadline <= scheduler.now() || deadline - scheduler.now() > VaultLimits.SETUP_DRAFT_MS) {
            val clean = closeRejectedSetupBiometric(setupBiometric)
            completion(Result.failure(VaultFailure(if (clean) VaultFailureCode.EXPIRED else VaultFailureCode.STORAGE)))
            return false
        }
        val viewing = try { beginViewingInstall() }
        catch (failure: Exception) {
            val clean = closeRejectedSetupBiometric(setupBiometric)
            completion(Result.failure(if (clean) stableFailure(failure)
                else VaultFailure(VaultFailureCode.STORAGE)))
            return false
        }
        return start(Intent.Create(
            profile, token.copyOf(), ByteArray(0), true,
            viewing, setupAuthorization.copyOf(), setupBiometric,
        ),
            completion, deadline = deadline)
    }
    fun viewingInventoryFailure(): VaultFailureCode? =
        if (nativeAccess.viewingStatus() == 0) null else VaultFailureCode.UNAVAILABLE
    private fun beginViewingInstall(): AndroidViewingInstallOwner {
        val token = consumeNativeBeginPacket(nativeAccess.viewingInstallBegin())
        return AndroidViewingInstallOwner(token, nativeAccess)
    }
    companion object {
        fun forActivity(
            activity: Activity, admission: AndroidRustAdmission,
            owner: () -> AndroidVaultStorageGate.Owner, onCustodyAdmission: () -> Unit,
        ): AndroidVaultCoordinator =
            AndroidVaultCoordinator({
                AndroidMultiWalletStore(
                    activity.applicationContext, it,
                    onClearedFailures = { activity.runOnUiThread { (activity as? MainActivity)?.flushSecurityLogPending() } },
                )
            }, admission,
                SystemVaultScheduler(), ActivityVaultNativeSessions(activity),
                owner, onCustodyAdmission,
                biometricPresenter = AndroidWalletBiometricPresenter(activity),
                credentialOwner = { (activity as? MainActivity)?.credentialForNativeOwner(it) })
    }
}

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
        class Create(
            val profile: AndroidVaultProfile,
            val draft: ByteArray,
            val answers: ByteArray,
            val restored: Boolean,
            viewing: AndroidViewingInstallOwner,
            val setupAuthorization: ByteArray,
            val setupBiometric: AndroidVaultBiometrics.PendingEnrollment?,
        ) : Intent {
            private var pendingViewing: AndroidViewingInstallOwner? = viewing
            fun copyViewingToken() = checkNotNull(pendingViewing).copyToken()
            fun cancelViewing() = pendingViewing?.cancel() ?: true
            // Successful setup erases the inputs before publishing the viewing context.
            fun takeViewingForCommit() = checkNotNull(pendingViewing).also { pendingViewing = null }
        }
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
        class PassphraseOpen(
            val id: String,
            val token: ByteArray,
        ) : Intent
        fun erase() {
            when (this) {
                is Create -> {
                    draft.fill(0); answers.fill(0); setupAuthorization.fill(0)
                    try {
                        setupBiometric?.close()
                    } finally {
                        check(cancelViewing())
                    }
                }
                is NetworkEntry -> token.fill(0)
                is NetworkAuthorization -> token.fill(0)
                is RoundSign -> lease.fill(0)
                is PhraseReveal -> handle.fill(0)
                is AccountExport -> token.fill(0)
                is PqReveal -> operation.fill(0)
                is PassphraseOpen -> token.fill(0)
            }
        }
    }
    protected class Reservation(val ticket: AndroidVaultLifetime.Ticket,
        val owner: AndroidVaultStorageGate.Owner, val use: AndroidVaultStorageGate.Use,
        val credential: CredentialOperationHandle? = null)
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
        // The native display borrows this exact array. Discard/inactivity also
        // erases bytes already delivered to its completion callback.
        var response: ByteArray? = null
        val prepared = AtomicReference<AutoCloseable?>()
    }
    protected val lifetime = AndroidVaultLifetime { scheduler.now() }
    protected var operation: Operation? = null
    protected var passphraseOwner: PassphraseOwner? = null
    protected var retiringPassphrase: PassphraseOwner? = null
        private set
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
    val isBusy: Boolean get() = passphraseOwner != null || phraseDisplay != null ||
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
        val released = if (current.intent is Intent.PassphraseOpen) true
        else releaseNative(current.intent, reason)
        if (!released) cleanupFault = true
        // The serial worker owns any already-running derivation and its answers.
        // Queue erasure after that worker, never race zeroization with JNI.
        val prepared = current.prepared.getAndSet(null)
        val callback = current.completion
        current.completion = null
        try { scheduler.worker {
            var cleaned = true
            // The running commit is ahead of this worker task, so its durable flag is now final.
            val settledMutation = uncertainCreation ||
                (prepared as? VaultProtectedCreation)?.durableMutation == true ||
                (prepared as? VaultProtectedRead)?.durableMutation == true
            current.signingAuthorization?.close()
            if (runCatching { prepared?.close() }.isFailure) cleaned = false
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
    protected fun releaseNative(intent: Intent, reason: Int = 1): Boolean = admission.transition {
        // Review adoption can still be running on the serial worker. Its Read
        // retains the handle and cancels it after derivation drains in retire.
        if (intent is Intent.AccountExport) {
            return@transition runCatching {
                sessions.cancelAccountExport(intent.token) in exportCancelStatuses
            }.getOrDefault(false)
        }
        if (intent is Intent.NetworkEntry || intent is Intent.NetworkAuthorization) return@transition true
        // Rust settles the round's lease once this credential work reports its end.
        if (intent is Intent.RoundSign) return@transition true
        // No Rust session exists. Its read releases the read's token once the reveal is
        // done, which withdraws a reveal grant that was never used.
        if (intent is Intent.PqReveal) return@transition true
        if (intent is Intent.PhraseReveal) {
            return@transition runCatching { sessions.cancelHandle(intent.handle) in releasedStatuses }.getOrDefault(false)
        }
        if (intent is Intent.PassphraseOpen) {
            return@transition false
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

/**
 * Executes protected requests on the coordinator's existing lifetime and queues.
 * Reservation, retirement and cleanup stay with VaultOperationLifecycle.
 */
internal sealed class VaultOperationExecution(
    store: (AndroidVaultStorageGate.Owner) -> VaultProtectedStore,
    admission: AndroidRustAdmission,
    scheduler: VaultScheduler,
    sessions: VaultNativeSessions,
    owner: () -> AndroidVaultStorageGate.Owner,
    onCustodyAdmission: () -> Unit,
    nativeAccess: VaultNativeAccess,
    private val biometricPresenter: WalletBiometricPresenter,
    credentialOwner: (AndroidVaultStorageGate.Owner) -> CredentialOperationHandle?,
) : VaultOperationLifecycle(
    store, admission, scheduler, sessions, owner, onCustodyAdmission,
    nativeAccess, credentialOwner,
) {
    protected fun start(
        intent: Intent, completion: (Result<ByteArray?>) -> Unit,
        reserved: Reservation? = null,
        deadline: Long = scheduler.now() + VaultLimits.PROTECTED_ACTION_MS,
    ): Boolean {
        if (hasCleanupFault || cleanupsPending != 0 || passphraseOwner != null ||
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
                intent is Intent.NetworkAuthorization || intent is Intent.AccountExport ||
                intent is Intent.PhraseReveal)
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
        if (ticket.deadline != AndroidVaultLifetime.NO_DEADLINE) current.timer = scheduler.timeout(maxOf(0, ticket.deadline - scheduler.now())) {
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
        if (protectedAction) {
            requestContextClose(null)
            cancel()
        }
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
                        if (intent.kind == AndroidAccountExportKind.ACCOUNT) intent.onAuthorized()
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
                    is Intent.Create -> store.prepareAuthorizedCreation(intent.setupAuthorization)
                    is Intent.NetworkEntry -> store.prepareNetworkEntry(intent.token)
                    is Intent.NetworkAuthorization -> store.prepareNetworkSwitchAuthorization(intent.token)
                    is Intent.RoundSign -> store.prepareRoundSigning(intent.lease)
                    is Intent.AccountExport -> store.prepareAccountDisclosureAuthorization(intent.token)
                    is Intent.PqReveal -> when (intent.kind) {
                        AndroidPqReveal.ACCOUNT_QR -> store.preparePqAccountQr(intent.operation, intent.onAuthorized)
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
        val owner = current.reservation.credential as? NativeCredentialOperation
            ?: run { retire(current, VaultFailure(VaultFailureCode.UNAVAILABLE)); return }
        val signingPolicy = current.signingAuthorization?.policy?.wire?.toInt()
            ?: run { retire(current, VaultFailure(VaultFailureCode.UNAVAILABLE)); return }
        current.phase = Phase.AUTHENTICATING
        val kind: Int
        val intent: ByteArray
        val grantUse: NativeCredentialGrantUse
        val parent: Long
        val rustRead = prepared.usesRustAuthorizedRead
        when (val intentValue = current.intent) {
            is Intent.PhraseReveal -> {
                kind = CredentialKind.PHRASE_VIEW
                intent = byteArrayOf(4) + intentValue.handle
                grantUse = if (rustRead) NativeCredentialGrantUse.KEEP else NativeCredentialGrantUse.USE
                parent = 0
            }
            is Intent.RoundSign -> {
                kind = CredentialKind.SIGNING_APPROVAL
                intent = byteArrayOf(3) + intentValue.lease
                grantUse = if (rustRead) NativeCredentialGrantUse.KEEP else NativeCredentialGrantUse.USE
                parent = current.reservation.owner.privateWork?.ticket ?: 0
            }
            is Intent.AccountExport -> {
                kind = CredentialKind.ACCOUNT_REVEAL
                intent = intentValue.token.copyOf()
                grantUse = NativeCredentialGrantUse.NONE
                parent = 0
            }
            is Intent.PqReveal -> {
                kind = CredentialKind.ACCOUNT_REVEAL
                intent = byteArrayOf(6) + intentValue.operation
                grantUse = if (rustRead) NativeCredentialGrantUse.KEEP else NativeCredentialGrantUse.USE
                parent = 0
            }
            is Intent.NetworkAuthorization -> {
                kind = CredentialKind.NETWORK_SWITCH
                intent = intentValue.token.copyOf()
                grantUse = NativeCredentialGrantUse.NONE
                parent = 0
            }
            else -> { retire(current, VaultFailure(VaultFailureCode.NATIVE)); return }
        }
        val request = NativeCredentialRequest(
            operation = owner.operation, kind = kind, purpose = CredentialPurpose.AUTHORIZE,
            parent = parent,
            method = current.signingAuthorization?.binding?.method ?: WalletCredentialMethod.PIN,
            intent = intent, expectedSigningPolicy = signingPolicy, grantUse = grantUse,
            onRetired = { reason ->
                if (operation === current) {
                    val failure = if (reason == "expired") VaultFailure(VaultFailureCode.EXPIRED)
                    else VaultFailure(VaultFailureCode.INACTIVE)
                    retire(current, failure, credentialReason = reason)
                }
            },
            onTerminal = { code, grant ->
                if (!credentialCompleted(code)) {
                    releaseUnusedGrant(prepared, grant)
                    val failure = nativeWalletActionFailure(
                        owner, code, biometricPresenter.policyChangedFailureCode)
                    retire(current, failure)
                    return@NativeCredentialRequest
                }
                if (grantUse == NativeCredentialGrantUse.USE && grant == null) {
                    retire(current, VaultFailure(if (owner.retireReason == "expired")
                        VaultFailureCode.EXPIRED else VaultFailureCode.CANCELLED))
                    return@NativeCredentialRequest
                }
                val phrase = current.intent is Intent.PhraseReveal
                try {
                    scheduler.worker {
                        val result = runCatching {
                            if (grantUse == NativeCredentialGrantUse.KEEP)
                                prepared.acceptAuthorizedRead(owner.ticket, lifetime, current.ticket)
                            else prepared.acceptGrant(
                                grant ?: ByteArray(0), lifetime, current.ticket,
                            )
                        }.also { runCatching { grant?.fill(0) } }
                        scheduler.main {
                            current.prompt?.close()
                            current.prompt = null
                            val failure = result.exceptionOrNull()
                            if (failure != null) {
                                retire(current, stableFailure(failure)); return@main
                            }
                            if (operation !== current || current.phase != Phase.AUTHENTICATING) {
                                result.getOrNull()?.fill(0); return@main
                            }
                            if (phrase) {
                                current.response?.fill(0)
                                current.response = null
                                if (prepared !is VaultWordRead) {
                                    retire(current, VaultFailure(VaultFailureCode.NATIVE)); return@main
                                }
                                current.phase = Phase.WORDS_AUTHORIZED
                                try {
                                    current.intent.whenDisplaySafe publish@{
                                        scheduler.requireMain()
                                        if (operation !== current || current.phase != Phase.WORDS_AUTHORIZED)
                                            return@publish
                                        activeFailure(current.ticket)?.let { retire(current, it); return@publish }
                                        val callback = current.completion
                                        current.completion = null
                                        (current.reservation.credential as? NativeCredentialOperation)?.completed(
                                            "completed", value = mapOf(
                                                "version" to 1, "id" to current.intent.id,
                                                "status" to "readAuthorized",
                                            ),
                                        )
                                        if (runCatching { callback?.invoke(Result.success(null)) }.isFailure)
                                            retire(current, VaultFailure(VaultFailureCode.NATIVE))
                                    }
                                } catch (error: Exception) {
                                    retire(current, stableFailure(error))
                                }
                            } else {
                                val response = result.getOrNull()
                                current.response = response
                                current.phase = Phase.RUNNING
                                if (current.intent is Intent.AccountExport) {
                                    response?.fill(0)
                                    current.response = null
                                    runAccountDisclosure(current)
                                } else {
                                    handleRunResult(current, prepared, Result.success(response))
                                }
                            }
                        }
                    }
                } catch (failure: Exception) {
                    releaseUnusedGrant(prepared, grant)
                    retire(current, stableFailure(failure))
                }
            },
        )
        try {
            owner.start(request)
        } catch (failure: Exception) {
            retire(current, stableFailure(failure))
        } finally {
            intent.fill(0)
        }
    }
    private fun releaseUnusedGrant(prepared: VaultSelectedAuthorization, grant: ByteArray?) {
        if (grant == null) return
        try {
            if (grant.any { it != 0.toByte() }) {
                if (!runCatching { prepared.releaseGrant(grant) }.getOrDefault(false)) cleanupFault = true
            }
        } finally { grant.fill(0) }
    }
    private fun runAuthenticated(current: Operation, cipher: Cipher?) {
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
            scheduler.main {
                handleRunResult(current, ownedPrepared, result)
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
                    installPhraseDisplay(display)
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
            prepared?.let(::retainCleanupCompanion)
            retire(current, VaultFailure(VaultFailureCode.STORAGE))
            notifyCleanupWaiters()
        }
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
                    retire(current, stableFailure(failure))
                    return
                }
                if (current.intent is Intent.PassphraseOpen) {
                    result.getOrNull()?.fill(0)
                    finishPassphraseOpen(current)
                    return
                }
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
                        val failure = vaultPassphraseCommitFailure(status)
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
            prepared?.let(::retainCleanupCompanion)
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
            prepared?.let(::retainCleanupCompanion)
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
        val callback = current.completion
        current.completion = null
        // A completed creation may be followed immediately by inventory. Keep
        // custody busy until its exact prepared resources have left the worker.
        cleanupsPending++
        fun finished() {
            cleanupsPending--
            if (callback == null || hasCleanupFault) {
                result.getOrNull()?.fill(0)
                callback?.invoke(Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
            } else callback(result)
            notifyCleanupWaiters()
        }
        try {
            scheduler.worker {
                current.signingAuthorization?.close()
                if (runCatching { prepared?.close() }.isFailure) cleanupFault = true
                eraseIntent(current.intent, current.reservation.owner)
                closeReservation(current.reservation)
                scheduler.main { finished() }
            }
        } catch (_: Exception) {
            retainUnverified(current, current.reservation.owner)
            prepared?.let(::retainCleanupCompanion)
            closeReservation(current.reservation)
            finished()
        }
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
    private fun cipher(current: Operation): Cipher? = when (val prepared = current.prepared.get()) {
        is VaultProtectedCreation -> prepared.cipher
        is VaultProtectedRead -> prepared.cipher
        else -> null
    }
}

/**
 * Account exports, recovery phrase display and hidden wallet access share the
 * coordinator's operation slot, custody reservations and cleanup waiters.
 */
internal sealed class VaultDisclosureOperations(
    store: (AndroidVaultStorageGate.Owner) -> VaultProtectedStore,
    admission: AndroidRustAdmission,
    scheduler: VaultScheduler,
    sessions: VaultNativeSessions,
    owner: () -> AndroidVaultStorageGate.Owner,
    onCustodyAdmission: () -> Unit,
    nativeAccess: VaultNativeAccess,
    biometricPresenter: WalletBiometricPresenter,
    credentialOwner: (AndroidVaultStorageGate.Owner) -> CredentialOperationHandle?,
) : VaultOperationExecution(
    store, admission, scheduler, sessions, owner, onCustodyAdmission,
    nativeAccess, biometricPresenter, credentialOwner,
) {
    fun exportAccount(
        id: String,
        kind: AndroidAccountExportKind = AndroidAccountExportKind.ACCOUNT,
        onAuthorized: () -> Unit = {},
        roundTripRaw: (ByteArray) -> ByteArray = { it.copyOf() },
        completion: (Result<ByteArray?>) -> Unit,
    ) {
        beginAccountExport(id, kind, onAuthorized) { result ->
            val failure = result.exceptionOrNull()
            if (failure != null) completion(Result.failure(failure))
            else renderAccount(completion, roundTripRaw)
        }
    }
    private fun beginAccountExport(
        id: String,
        kind: AndroidAccountExportKind,
        onAuthorized: () -> Unit,
        completion: (Result<ByteArray?>) -> Unit,
    ) {
        scheduler.requireMain()
        val failure = when {
            hasCleanupFault -> VaultFailureCode.STORAGE
            isBusy -> VaultFailureCode.BUSY
            else -> null
        }
        if (failure != null) {
            completion(Result.failure(VaultFailure(failure)))
            return
        }
        val intentBytes = try { decodeAccountExportIntent(id) }
        catch (failure: VaultFailure) { completion(Result.failure(failure)); return }
        var reservation: Reservation? = null
        var beginAttempted = false
        var begunLeaseReleased = false
        val intent = try {
            admission.transition {
                beginAttempted = true
                val begun = consumeNativeLeasePacket(
                    sessions.beginAccountExport(kind.nativeValue, intentBytes),
                )
                val actionDeadline = protectedActionDeadline(scheduler.now())
                    ?: throw VaultFailure(VaultFailureCode.EXPIRED)
                val currentReservation = try {
                    reserve(actionDeadline)
                } catch (failure: Throwable) {
                    begunLeaseReleased = runCatching {
                        sessions.cancelAccountExport(begun.lease) in exportCancelStatuses
                    }.getOrDefault(false)
                    begun.close()
                    throw failure
                }
                reservation = currentReservation
                onCustodyAdmission()
                lifetime.requireActive(currentReservation.ticket)
                Intent.AccountExport(kind = kind, id = id,
                    token = begun.lease,
                    admissionTicket = admission.ticket(),
                    onAuthorized = onAuthorized)
            }
        } catch (error: Exception) {
            // A known rejection grants no token. An ambiguous JNI result cannot
            // justify resetting another selected-context export owner.
            if (beginAttempted && error !is VaultBeginRejection && !begunLeaseReleased) {
                cleanupFault = true
            }
            reservation?.let { lifetime.cancel(it.ticket); closeReservation(it) }
            completion(Result.failure(when {
                hasCleanupFault -> VaultFailure(VaultFailureCode.STORAGE)
                error is VaultBeginRejection -> VaultFailure(error.code)
                else -> stableFailure(error)
            }))
            return
        } finally { intentBytes.fill(0) }
        start(intent, completion, reservation)
    }
    /**
     * The account QR with Quantum-Safe keys: the account reveal's owner, id and
     * credential policy, but a fresh purpose-6 protected read instead of the verification-only
     * account export. Nothing is stored.
     */
    fun revealPqAccountQr(
        id: String,
        onAuthorized: () -> Unit = {},
        completion: (Result<ByteArray?>) -> Unit,
    ) = revealPq(AndroidPqReveal.ACCOUNT_QR, id, onAuthorized, completion)
    private fun revealPq(
        kind: AndroidPqReveal,
        id: String,
        onAuthorized: () -> Unit,
        completion: (Result<ByteArray?>) -> Unit,
    ) {
        scheduler.requireMain()
        val failure = when {
            cleanupFault -> VaultFailureCode.STORAGE
            isBusy -> VaultFailureCode.BUSY
            else -> null
        }
        if (failure != null) {
            completion(Result.failure(VaultFailure(failure)))
            return
        }
        val operationBytes = try { decodeAccountExportIntent(id) }
        catch (failure: VaultFailure) { completion(Result.failure(failure)); return }
        if (operationBytes.all { it == 0.toByte() }) {
            completion(Result.failure(VaultFailure(VaultFailureCode.INVALID_INPUT)))
            return
        }
        var reservation: Reservation? = null
        val intent = try {
            admission.transition {
                val actionDeadline = protectedActionDeadline(scheduler.now())
                    ?: throw VaultFailure(VaultFailureCode.EXPIRED)
                val currentReservation = reserve(actionDeadline)
                reservation = currentReservation
                onCustodyAdmission()
                lifetime.requireActive(currentReservation.ticket)
                Intent.PqReveal(kind, operationBytes.copyOf(), admission.ticket(), onAuthorized)
            }
        } catch (error: Exception) {
            reservation?.let { lifetime.cancel(it.ticket); closeReservation(it) }
            completion(Result.failure(stableFailure(error)))
            return
        } finally { operationBytes.fill(0) }
        start(intent, completion, reservation)
    }
    fun revealPhrase(id: String, deadline: Long, conceal: (VaultFailure) -> Unit,
        whenDisplaySafe: (() -> Unit) -> Unit,
        completion: (Result<ByteArray?>) -> Unit) {
        scheduler.requireMain()
        val now = scheduler.now()
        val failure = when {
            hasCleanupFault -> VaultFailureCode.STORAGE
            isBusy -> VaultFailureCode.BUSY
            id.length != 64 || id.any { it !in '0'..'9' && it !in 'a'..'f' } -> VaultFailureCode.NATIVE
            deadline <= now || deadline - now > VaultLimits.PROTECTED_ACTION_MS -> VaultFailureCode.EXPIRED
            else -> null
        }
        if (failure != null) { completion(Result.failure(VaultFailure(failure))); return }
        var reservation: Reservation? = null
        var beginAttempted = false
        val intent = try {
            admission.transition {
                reservation = reserve(deadline)
                onCustodyAdmission()
                lifetime.requireActive(reservation!!.ticket)
                beginAttempted = true
                val handle = sessions.beginPhrase()
                if (handle.size != 32 || handle.all { it == 0.toByte() }) {
                    handle.fill(0)
                    throw VaultFailure(VaultFailureCode.STORAGE)
                }
                Intent.PhraseReveal(id, handle, conceal, whenDisplaySafe)
            }
        } catch (error: Exception) {
            if (beginAttempted && error !is VaultBeginRejection) cleanupFault = true
            reservation?.let { lifetime.cancel(it.ticket); closeReservation(it) }
            completion(Result.failure(when {
                hasCleanupFault -> VaultFailure(VaultFailureCode.STORAGE)
                error is VaultBeginRejection -> VaultFailure(error.code)
                else -> stableFailure(error)
            }))
            return
        }
        start(intent, completion, reservation)
    }
    fun closePhrase(id: String, completion: (Result<Unit>) -> Unit) {
        scheduler.requireMain()
        val current = operation
        if (current != null && (current.intent as? Intent.PhraseReveal)?.id == id) {
            retire(current, VaultFailure(VaultFailureCode.CANCELLED), completion)
        } else if (phraseDisplay?.intent?.id == id) {
            cleanupWaiters.add(completion)
            retirePhraseDisplay(checkNotNull(phraseDisplay))
        } else if (cleanupsPending != 0 || sessionState().closePending) {
            cleanupWaiters.add(completion)
        } else completion(cleanupResult())
    }
    fun consumePhrase(id: String, completion: (Result<ByteArray?>) -> Unit) {
        scheduler.requireMain()
        val current = operation
        if (current == null || (current.intent as? Intent.PhraseReveal)?.id != id ||
            current.phase != Phase.WORDS_AUTHORIZED) {
            completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED))); return
        }
        activeFailure(current.ticket)?.let { failure ->
            retire(current, failure); completion(Result.failure(failure)); return
        }
        val prepared = current.prepared.get() as? VaultWordRead
            ?: run { completion(Result.failure(VaultFailure(VaultFailureCode.NATIVE))); return }
        current.phase = Phase.RUNNING
        current.completion = completion
        scheduler.worker {
            val result = runCatching { prepared.consumeWords(lifetime, current.ticket) }
            scheduler.main { handleRunResult(current, prepared, result) }
        }
    }
    fun walletContext(): WalletContext? = runCatching { WalletContext.consume(sessions.passphraseStatus()) }.getOrNull()
    fun passphraseContextKind(): AndroidPassphraseContextKind = walletContext()?.kind ?: AndroidPassphraseContextKind.UNAVAILABLE
    fun closePassphraseContext(deadline: Long, completion: (Result<Boolean>) -> Unit) {
        scheduler.requireMain()
        val now = scheduler.now()
        if (deadline <= now || deadline - now > VaultLimits.PROTECTED_ACTION_MS) {
            completion(Result.failure(VaultFailure(VaultFailureCode.EXPIRED)))
            return
        }
        requestContextClose(completion)
        notifyCleanupWaiters()
    }
    fun beginPassphrase(
        id: String,
        completion: (Result<ByteArray?>) -> Unit,
    ): Boolean {
        scheduler.requireMain()
        val failure = when {
            hasCleanupFault -> VaultFailureCode.STORAGE
            isBusy -> VaultFailureCode.BUSY
            id.length != 64 || id.any { it !in '0'..'9' && it !in 'a'..'f' } -> VaultFailureCode.NATIVE
            else -> null
        }
        if (failure != null) { completion(Result.failure(VaultFailure(failure))); return false }
        var custody: UntimedCustody? = null
        var beginAttempted = false
        try {
            val parent = admission.transition {
                lifetime.requireForeground()
                val root = owner()
                custody = UntimedCustody(root, root.acquireUse())
                onCustodyAdmission()
                beginAttempted = true
                val intent = Intent.PassphraseOpen(id, sessions.beginPassphrase())
                PassphraseOwner(intent, custody, completion)
            }
            passphraseOwner = parent
            return true
        } catch (error: Exception) {
            if (beginAttempted && error !is VaultBeginRejection) cleanupFault = true
            custody?.let(::closeUntimedCustody)
            completion(Result.failure(when {
                hasCleanupFault -> VaultFailure(VaultFailureCode.STORAGE)
                error is VaultBeginRejection -> VaultFailure(error.code)
                else -> stableFailure(error)
            }))
            return false
        }
    }
    fun submitPassphrase(
        id: String, first: ByteBuffer, firstLength: Int,
        confirmation: ByteBuffer, confirmationLength: Int,
        completion: (Result<AndroidPassphraseSubmitResult>) -> Unit,
    ) {
        scheduler.requireMain()
        val parent = passphraseOwner
        if (parent == null || parent.intent.id != id || parent.phase != PassphrasePhase.EDITING ||
            !first.isDirect || !confirmation.isDirect || firstLength !in 0..first.capacity() ||
            confirmationLength !in 0..confirmation.capacity()) {
            completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED))); return
        }
        var submitAttempted = false
        val status = try {
            lifetime.requireForeground()
            admission.transition {
                submitAttempted = true
                sessions.submitPassphrase(parent.intent.token, first, firstLength, confirmation, confirmationLength)
            }
        } catch (failure: Exception) {
            if (submitAttempted) cleanupFault = true
            val stable = if (submitAttempted) VaultFailure(VaultFailureCode.STORAGE) else stableFailure(failure)
            completion(Result.failure(stable))
            closePassphraseInput(parent, stable)
            return
        }
        when (status) {
            0 -> {
                val current = try { passphraseAttempt(parent) }
                catch (failure: Exception) {
                    val stable = stableFailure(failure)
                    completion(Result.failure(stable))
                    closePassphraseInput(parent, stable)
                    return
                }
                completion(Result.success(AndroidPassphraseSubmitResult.ACCEPTED))
                if (operation === current && passphraseOwner === parent) prepare(current)
            }
            VaultStatusCode.INVALID_INPUT -> completion(Result.success(AndroidPassphraseSubmitResult.INVALID_INPUT))
            VaultStatusCode.RESOURCE_LIMIT -> completion(Result.success(AndroidPassphraseSubmitResult.RESOURCE_LIMIT))
            VaultStatusCode.PASSPHRASE_MISMATCH -> completion(Result.success(AndroidPassphraseSubmitResult.MISMATCH))
            VaultStatusCode.PENDING -> completion(Result.failure(VaultFailure(vaultPassphraseSubmitFailure(status))))
            else -> {
                val failure = VaultFailure(vaultPassphraseSubmitFailure(status))
                completion(Result.failure(failure))
                closePassphraseInput(parent, failure)
            }
        }
    }
    private fun passphraseAttempt(parent: PassphraseOwner): Operation {
        check(passphraseOwner === parent && operation == null)
        val custody = checkNotNull(parent.custody)
        val ticket = lifetime.reserve(scheduler.now() + VaultLimits.PROTECTED_ACTION_MS)
        val current = Operation(Reservation(ticket, custody.owner, custody.use, credentialOwner(custody.owner)), parent.intent,
            { deliverPassphrase(parent, it) }, parent)
        // A single counted use moves between the untimed parent and exact attempt.
        parent.custody = null
        parent.phase = PassphrasePhase.OPENING
        current.prepared.set(parent.prepared)
        parent.prepared = null
        operation = current
        try {
            current.timer = scheduler.timeout(maxOf(0, ticket.deadline - scheduler.now())) {
                if (operation === current && passphraseOwner === parent) {
                    expire(current)
                }
            }
        } catch (failure: Exception) {
            retire(current, stableFailure(failure))
            throw failure
        }
        return current
    }
    fun cancelPassphrase(id: String, completion: (Result<Unit>) -> Unit) {
        scheduler.requireMain()
        val parent = passphraseOwner
        if (parent?.intent?.id != id) {
            if (sessionState().closePending ||
                (retiringPassphrase?.intent?.id == id && cleanupsPending != 0)) cleanupWaiters.add(completion)
            else completion(cleanupResult())
            return
        }
        cleanupWaiters.add(completion)
        closePassphraseInput(parent, VaultFailure(VaultFailureCode.CANCELLED))
    }
}
