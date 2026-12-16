package com.keplr.vizor.vault

import android.app.Activity
import java.nio.ByteBuffer

/** An action budget is independent of the retained QR presentation owner. */
internal const val PROTECTED_ACTION_MILLIS = 120_000L
internal fun protectedActionDeadline(now: Long, budgetMs: Long = PROTECTED_ACTION_MILLIS): Long? =
    if (now < 0 || budgetMs !in 1..PROTECTED_ACTION_MILLIS || now > Long.MAX_VALUE - budgetMs) null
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
        return try { native.viewingInstallCancel(token) in setOf(0, 2, 5, 15) }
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
    walletAuthorizationCancel: (ByteArray) -> Boolean = WalletNative::cancel,
    passcodePresenter: WalletPasscodePresenter = MissingWalletPasscodePresenter,
    biometricPresenter: WalletBiometricPresenter = MissingWalletBiometricPresenter,
    credentialOwner: (AndroidVaultStorageGate.Owner) -> CredentialOperationOwner? = { null },
) : VaultOperationLifecycle(
    store, admission, scheduler, sessions, owner, onCustodyAdmission,
    nativeAccess, walletAuthorizationCancel, passcodePresenter, biometricPresenter, credentialOwner,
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

    override fun finishRound(
        id: String, lease: ByteArray, requestRetire: ByteArray, terminal: ByteArray, deadline: Long,
        completion: (Result<ByteArray>) -> Unit,
    ) {
        scheduler.requireMain()
        if (!id.matches(Regex("^[0-9a-f]{64}$")) ||
            lease.size != 32 || lease.all { it == 0.toByte() } ||
            requestRetire.size != 32 || requestRetire.all { it == 0.toByte() } ||
            terminal.size != 32 || terminal.all { it == 0.toByte() }) {
            completion(Result.failure(VaultFailure(VaultFailureCode.NATIVE))); return
        }
        start(Intent.RoundSign(id, lease.copyOf(), requestRetire.copyOf(), terminal.copyOf()), { result ->
            completion(result.mapCatching { it ?: throw VaultFailure(VaultFailureCode.NATIVE) })
        }, deadline = deadline)
    }

    fun verifyAddress(handle: ByteArray, address: ByteArray, expectedNetwork: Int, deadline: Long, completion: (Result<ByteArray?>) -> Unit) {
        scheduler.requireMain()
        val now = scheduler.now()
        val failure = when {
            hasCleanupFault -> VaultFailureCode.STORAGE
            isBusy -> VaultFailureCode.BUSY
            deadline <= now || deadline - now > 120_000 -> VaultFailureCode.EXPIRED
            handle.size != 32 || handle.all { it == 0.toByte() } || address.size !in 1..512 || expectedNetwork !in 1..2 -> VaultFailureCode.NATIVE
            else -> null
        }
        if (failure != null) { completion(Result.failure(VaultFailure(failure))); return }
        val ownedHandle = handle.copyOf()
        val ownedAddress = address.copyOf()
        startKeyless(deadline, 120_000, {
            val packet = nativeAccess.verifyAddress(ownedHandle, ownedAddress)
            VaultAddressVerification.validate(packet, ownedAddress, expectedNetwork)
            packet
        }, { ownedHandle.fill(0); ownedAddress.fill(0) }, completion)
    }

    // Called only after the native camera/review owner retains this exact
    // handle. Protected-read cleanup must not reset the adopted Rust scan.
    fun transferReviewScan(handle: ByteArray, completion: (Result<Unit>) -> Unit) {
        scheduler.requireMain()
        val pending = pendingReviewScan
        if (pending != null && pending.contentEquals(handle)) {
            pending.fill(0)
            pendingReviewScan = null
            completion(Result.success(Unit))
            return
        }
        completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
    }

    fun checkRecoveryPIN(
        profile: AndroidVaultProfile,
        digits: ByteArray,
        completion: (Result<ByteArray>) -> Unit,
    ): () -> Unit {
        scheduler.requireMain()
        val pin = digits.copyOf()
        digits.fill(0)
        val reservation = try { reserve(scheduler.now() + 120_000) }
        catch (failure: Exception) {
            pin.fill(0)
            completion(Result.failure(stableFailure(failure)))
            return {}
        }
        cleanupsPending++
        try {
            scheduler.worker {
                var authorization: ByteArray? = null
                val result = runCatching {
                    lifetime.requireActive(reservation.ticket)
                    store(reservation.owner).prepareCreation(profile, pin).use {
                        authorization = it.authorizeSetupPIN(lifetime, reservation.ticket)
                    }
                    lifetime.requireActive(reservation.ticket)
                    checkNotNull(authorization).also { value ->
                        if (value.size != 32 || value.all { it == 0.toByte() }) {
                            throw VaultFailure(VaultFailureCode.STORAGE)
                        }
                    }
                }
                pin.fill(0)
                if (result.isFailure) {
                    authorization?.let {
                        try { if (!walletAuthorizationCancel(it)) cleanupFault = true }
                        catch (_: Exception) { cleanupFault = true }
                        finally { it.fill(0) }
                    }
                }
                scheduler.main {
                    val current = lifetime.isActive(reservation.ticket) && reservation.owner.isCurrent
                    lifetime.cancel(reservation.ticket)
                    closeReservation(reservation)
                    cleanupsPending--
                    if (!current && result.isSuccess) {
                        releaseRecoveryPIN(result.getOrThrow()) { cleanup ->
                            completion(Result.failure(cleanup.exceptionOrNull()
                                ?: VaultFailure(VaultFailureCode.CANCELLED)))
                        }
                    } else completion(result.fold({ Result.success(it) }, { Result.failure(stableFailure(it)) }))
                    notifyCleanupWaiters()
                }
            }
        } catch (failure: Exception) {
            pin.fill(0)
            lifetime.cancel(reservation.ticket)
            closeReservation(reservation)
            cleanupsPending--
            completion(Result.failure(stableFailure(failure)))
            notifyCleanupWaiters()
        }
        return { lifetime.cancel(reservation.ticket) }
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
        profile: AndroidVaultProfile, passcode:ByteArray, token: ByteArray, answers: ByteArray, deadline: Long,
        passcodeRetry: (VaultFailureCode, () -> Boolean) -> Unit,
        setupAuthorization: ByteArray? = null,
        setupBiometric: AndroidVaultBiometrics.PendingEnrollment? = null,
        completion: (Result<ByteArray?>) -> Unit,
    ): Boolean {
        scheduler.requireMain()
        if ((setupAuthorization == null && walletCredentialMethod(passcode) == null) || token.size != 32 || answers.isNotEmpty()) {
            val clean = closeRejectedSetupBiometric(setupBiometric)
            completion(Result.failure(VaultFailure(if (clean) VaultFailureCode.CORRUPT else VaultFailureCode.STORAGE)))
            return false
        }
        if (deadline <= scheduler.now() || deadline - scheduler.now() > 300_000) {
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
            profile, passcode.copyOf(), token.copyOf(), answers.copyOf(), false,
            viewing, passcodeRetry, setupAuthorization?.copyOf(), setupBiometric,
        )
        return start(intent, completion, deadline = deadline)
    }

    fun completeRestoredDraft(
        profile: AndroidVaultProfile, passcode:ByteArray, token: ByteArray,
        deadline: Long,
        passcodeRetry: (VaultFailureCode, () -> Boolean) -> Unit,
        setupAuthorization: ByteArray? = null,
        setupBiometric: AndroidVaultBiometrics.PendingEnrollment? = null,
        completion: (Result<ByteArray?>) -> Unit,
    ): Boolean {
        scheduler.requireMain()
        if ((setupAuthorization == null && walletCredentialMethod(passcode) == null) || token.size != 32) {
            val clean = closeRejectedSetupBiometric(setupBiometric)
            completion(Result.failure(VaultFailure(if (clean) VaultFailureCode.CORRUPT else VaultFailureCode.STORAGE)))
            return false
        }
        if (deadline <= scheduler.now() || deadline - scheduler.now() > 300_000) {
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
            profile, passcode.copyOf(), token.copyOf(), ByteArray(0), true,
            viewing, passcodeRetry, setupAuthorization?.copyOf(), setupBiometric,
        ),
            completion, deadline = deadline)
    }

    fun writeWalletPresentation(
        name: ByteArray,
        avatar: Int,
        session: ByteArray,
        completion: (Result<ByteArray?>) -> Unit,
    ):Boolean {
        scheduler.requireMain()
        if(name.size>128||avatar !in 0..15||session.size!=8){completion(Result.failure(VaultFailure(VaultFailureCode.INVALID_INPUT)));return false}
        return start(Intent.Presentation(name.copyOf(),avatar,session.copyOf()),completion)
    }
    fun walletAction(
        kind: Int,
        passcode: ByteArray,
        authorization: ByteArray = ByteArray(0),
        concealExpired: () -> Unit = {},
        deadline: Long? = null,
        biometricPresented: ((Boolean) -> Unit) -> Unit = { ready -> ready(false) },
        biometricEnrollmentRetired: () -> Unit = {},
        completion: (Result<ByteArray?>) -> Unit,
    ): Boolean {
        return startWalletAction(kind, passcode, authorization, concealExpired, deadline,
            biometricPresented, null, biometricEnrollmentRetired, completion)
    }

    /** Only an unavailable enrolled factor permits this selected-vault removal fallback. */
    fun authorizeBiometricRemovalFallback(
        binding: WalletCredentialBinding,
        unavailable: AndroidVaultBiometrics.Outcome,
        passcode: ByteArray,
        deadline: Long,
        completion: (Result<ByteArray?>) -> Unit,
    ): Boolean {
        scheduler.requireMain()
        if (!allowsBiometricRemovalFallback(unavailable)) {
            completion(Result.failure(VaultFailure(VaultFailureCode.INVALID_INPUT)))
            return false
        }
        return startWalletAction(3, passcode, ByteArray(0), {}, deadline, { ready -> ready(false) }, binding, {}, completion)
    }

    private fun startWalletAction(
        kind: Int, passcode: ByteArray, authorization: ByteArray, concealExpired: () -> Unit,
        deadline: Long?, biometricPresented: ((Boolean) -> Unit) -> Unit, biometricRemoval: WalletCredentialBinding?,
        biometricEnrollmentRetired: () -> Unit,
        completion: (Result<ByteArray?>) -> Unit,
    ): Boolean {
        scheduler.requireMain()
        if(kind !in setOf(1,3,4,5) || walletCredentialMethod(passcode)==null || kind == 4 && deadline == null){
            completion(Result.failure(VaultFailure(VaultFailureCode.INVALID_INPUT)));return false
        }
        val now = scheduler.now()
        if (deadline != null && (deadline <= now || deadline - now > 120_000)) {
            completion(Result.failure(VaultFailure(
                if (deadline <= now) VaultFailureCode.EXPIRED else VaultFailureCode.INVALID_INPUT
            )))
            return false
        }
        return start(
            Intent.Wallet(kind,passcode.copyOf(),authorization.copyOf(),concealExpired,biometricPresented,biometricEnrollmentRetired,
                biometricRemoval?.let { WalletCredentialBinding(it.method, it.walletId.copyOf()) }),
            completion,
            deadline = deadline ?: now + 120_000,
        )
    }

    fun viewingInventoryFailure(): VaultFailureCode? =
        if (nativeAccess.viewingStatus() == 0) null else VaultFailureCode.UNAVAILABLE

    private fun beginViewingInstall(): AndroidViewingInstallOwner {
        val token = consumeNativeBeginPacket(nativeAccess.viewingInstallBegin())
        return AndroidViewingInstallOwner(token, nativeAccess)
    }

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

    companion object {
        fun forActivity(
            activity: Activity, admission: AndroidRustAdmission,
            owner: () -> AndroidVaultStorageGate.Owner, onCustodyAdmission: () -> Unit,
        ): AndroidVaultCoordinator =
            AndroidVaultCoordinator({ AndroidMultiWalletStore(activity.applicationContext, it) }, admission,
                SystemVaultScheduler(), ActivityVaultNativeSessions(activity),
                owner, onCustodyAdmission,
                passcodePresenter = AndroidWalletPasscodePresenter(),
                biometricPresenter = AndroidWalletBiometricPresenter(activity),
                credentialOwner = { (activity as? MainActivity)?.credentialForNativeOwner(it) })
    }
}
