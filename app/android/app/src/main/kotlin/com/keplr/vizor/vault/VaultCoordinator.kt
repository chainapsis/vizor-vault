package com.keplr.vizor.vault

import android.app.Activity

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
    walletAuthorizationCancel: (ByteArray) -> Boolean = WalletNative::cancel,
    passcodePresenter: WalletPasscodePresenter = MissingWalletPasscodePresenter,
    biometricPresenter: WalletBiometricPresenter = MissingWalletBiometricPresenter,
    credentialOwner: (AndroidVaultStorageGate.Owner) -> CredentialOperationOwner? = { null },
) : VaultDisclosureOperations(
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
        id: String, lease: ByteArray, requestRetire: ByteArray, terminal: ByteArray,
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
        }, deadline = AndroidVaultLifetime.NO_DEADLINE)
        sessions.lifecycleWake()
    }

    /** Rust closed the approval window. Only its credential work ends here. */
    fun expireApproval() {
        scheduler.requireMain()
        operation?.takeIf { it.intent is Intent.RoundSign }?.let(::expire)
    }

    fun verifyAddress(handle: ByteArray, address: ByteArray, expectedNetwork: Int, deadline: Long, completion: (Result<ByteArray?>) -> Unit) {
        scheduler.requireMain()
        val now = scheduler.now()
        val failure = when {
            hasCleanupFault -> VaultFailureCode.STORAGE
            isBusy -> VaultFailureCode.BUSY
            deadline <= now || deadline - now > VaultLimits.PROTECTED_ACTION_MS -> VaultFailureCode.EXPIRED
            handle.size != 32 || handle.all { it == 0.toByte() } || address.size !in 1..512 || expectedNetwork !in 1..2 -> VaultFailureCode.NATIVE
            else -> null
        }
        if (failure != null) { completion(Result.failure(VaultFailure(failure))); return }
        val ownedHandle = handle.copyOf()
        val ownedAddress = address.copyOf()
        startKeyless(deadline, VaultLimits.PROTECTED_ACTION_MS, {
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
        val reservation = try { reserve(scheduler.now() + VaultLimits.PROTECTED_ACTION_MS) }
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
        if(name.size>128||session.size!=8){completion(Result.failure(VaultFailure(VaultFailureCode.INVALID_INPUT)));return false}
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
        if (deadline != null && (deadline <= now || deadline - now > VaultLimits.PROTECTED_ACTION_MS)) {
            completion(Result.failure(VaultFailure(
                if (deadline <= now) VaultFailureCode.EXPIRED else VaultFailureCode.INVALID_INPUT
            )))
            return false
        }
        return start(
            Intent.Wallet(kind,passcode.copyOf(),authorization.copyOf(),concealExpired,biometricPresented,biometricEnrollmentRetired,
                biometricRemoval?.let { WalletCredentialBinding(it.method, it.walletId.copyOf()) }),
            completion,
            deadline = deadline ?: now + VaultLimits.PROTECTED_ACTION_MS,
        )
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
            AndroidVaultCoordinator({ AndroidMultiWalletStore(activity.applicationContext, it) }, admission,
                SystemVaultScheduler(), ActivityVaultNativeSessions(activity),
                owner, onCustodyAdmission,
                passcodePresenter = AndroidWalletPasscodePresenter(),
                biometricPresenter = AndroidWalletBiometricPresenter(activity),
                credentialOwner = { (activity as? MainActivity)?.credentialForNativeOwner(it) })
    }
}
