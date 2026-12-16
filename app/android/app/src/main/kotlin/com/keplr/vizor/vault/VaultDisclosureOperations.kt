package com.keplr.vizor.vault

import java.nio.ByteBuffer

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
    walletAuthorizationCancel: (ByteArray) -> Boolean,
    passcodePresenter: WalletPasscodePresenter,
    biometricPresenter: WalletBiometricPresenter,
    credentialOwner: (AndroidVaultStorageGate.Owner) -> CredentialOperationOwner?,
) : VaultOperationExecution(
    store, admission, scheduler, sessions, owner, onCustodyAdmission,
    nativeAccess, walletAuthorizationCancel, passcodePresenter, biometricPresenter, credentialOwner,
) {
    fun exportAccount(
        id: String,
        kind: AndroidAccountExportKind = AndroidAccountExportKind.ACCOUNT,
        completion: (Result<ByteArray?>) -> Unit,
    ) {
        beginAccountExport(id, kind, { result ->
            val failure = result.exceptionOrNull()
            if (failure != null) completion(Result.failure(failure))
            else {
                renderAccount(completion)
            }
        })
    }

    private fun beginAccountExport(
        id: String,
        kind: AndroidAccountExportKind,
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
                        sessions.cancelAccountExport(begun.lease) in setOf(0, 5, 6)
                    }.getOrDefault(false)
                    begun.close()
                    throw failure
                }
                reservation = currentReservation
                onCustodyAdmission()
                lifetime.requireActive(currentReservation.ticket)
                Intent.AccountExport(kind = kind, id = id,
                    token = begun.lease,
                    admissionTicket = admission.ticket())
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
     * The Quantum-Safe receive address: the account reveal's owner and id, with a
     * viewing-only export of the address prepared during viewing installation.
     */
    fun revealPqReceiveAddress(
        id: String,
        completion: (Result<ByteArray?>) -> Unit,
    ) = exportAccount(id, AndroidAccountExportKind.PQ_RECEIVE_ADDRESS, completion)

    /**
     * The account QR with Quantum storage keys: the account reveal's owner, id and
     * credential policy, but a fresh purpose-6 protected read instead of the verification-only
     * account export. Nothing is stored.
     */
    fun revealPqAccountQr(
        id: String,
        completion: (Result<ByteArray?>) -> Unit,
    ) = revealPq(AndroidPqReveal.ACCOUNT_QR, id, completion)

    private fun revealPq(
        kind: AndroidPqReveal,
        id: String,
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
                Intent.PqReveal(kind, operationBytes.copyOf(), admission.ticket())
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
            deadline <= now || deadline - now > 120_000 -> VaultFailureCode.EXPIRED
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
        if (deadline <= now || deadline - now > 120_000) {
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
            1 -> completion(Result.success(AndroidPassphraseSubmitResult.INVALID_INPUT))
            13 -> completion(Result.success(AndroidPassphraseSubmitResult.RESOURCE_LIMIT))
            16 -> completion(Result.success(AndroidPassphraseSubmitResult.MISMATCH))
            4 -> completion(Result.failure(VaultFailure(VaultFailureCode.BUSY)))
            else -> {
                val failure = VaultFailure(when (status) {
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
                    1 -> VaultFailureCode.INVALID_INPUT
                    3 -> VaultFailureCode.BINDING_MISMATCH
                    8 -> VaultFailureCode.SIGNING_FAILED
                    9 -> VaultFailureCode.STORAGE
                    5 -> VaultFailureCode.EXPIRED
                    7, 14, 15 -> VaultFailureCode.UNAVAILABLE
                    else -> VaultFailureCode.NATIVE
                })
                completion(Result.failure(failure))
                closePassphraseInput(parent, failure)
            }
        }
    }

    private fun passphraseAttempt(parent: PassphraseOwner): Operation {
        check(passphraseOwner === parent && operation == null)
        val custody = checkNotNull(parent.custody)
        val ticket = lifetime.reserve(scheduler.now() + 120_000)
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
