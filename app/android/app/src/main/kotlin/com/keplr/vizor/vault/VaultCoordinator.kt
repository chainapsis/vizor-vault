package com.keplr.vizor.vault
import android.app.Activity
import javax.crypto.Cipher
/** An action budget is independent of the retained QR presentation owner. */
internal fun protectedActionDeadline(now: Long, budgetMs: Long = VaultLimits.PROTECTED_ACTION_MS): Long? =
    if (now < 0 || budgetMs !in 1..VaultLimits.PROTECTED_ACTION_MS || now > Long.MAX_VALUE - budgetMs) null
    else now + budgetMs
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
    fun viewingInventoryFailure(): VaultFailureCode? =
        if (nativeAccess.viewingStatus() == 0) null else VaultFailureCode.UNAVAILABLE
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

}
