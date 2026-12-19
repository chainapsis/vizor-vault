package com.keplr.vizor.vault

import java.nio.ByteBuffer
import javax.crypto.Cipher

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
    walletAuthorizationCancel: (ByteArray) -> Boolean,
    private val passcodePresenter: WalletPasscodePresenter,
    private val biometricPresenter: WalletBiometricPresenter,
    credentialOwner: (AndroidVaultStorageGate.Owner) -> CredentialOperationHandle?,
) : VaultOperationLifecycle(
    store, admission, scheduler, sessions, owner, onCustodyAdmission,
    nativeAccess, walletAuthorizationCancel, credentialOwner,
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
        // Revoke first. Conceal on main even if the exact worker and its
        // custody cleanup cannot drain yet; never release that custody early.
        (current.intent as? Intent.Wallet)?.let { intent ->
            if (runCatching(intent.concealExpired).isFailure) cleanupFault = true
        }
        if (protectedAction) {
            requestContextClose(null)
            cancelKeyless()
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
                    is Intent.RoundSign -> store.prepareRoundSigning(intent.lease)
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
        val owner = current.reservation.credential as? NativeCredentialOperation
            ?: run { retire(current, VaultFailure(VaultFailureCode.UNAVAILABLE)); return }
        val signingPolicy = current.signingAuthorization?.policy?.wire?.toInt()
            ?: run { retire(current, VaultFailure(VaultFailureCode.UNAVAILABLE)); return }
        current.phase = Phase.AUTHENTICATING
        val kind: Int
        val intent: ByteArray
        val grantUse: NativeCredentialGrantUse
        val parent: Long
        when (val intentValue = current.intent) {
            is Intent.PhraseReveal -> {
                kind = CredentialKind.PHRASE_VIEW
                intent = byteArrayOf(4) + intentValue.handle
                grantUse = NativeCredentialGrantUse.USE
                parent = 0
            }
            is Intent.RoundSign -> {
                kind = CredentialKind.SIGNING_APPROVAL
                intent = byteArrayOf(3) + intentValue.lease
                grantUse = NativeCredentialGrantUse.USE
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
                grantUse = NativeCredentialGrantUse.USE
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
                    val failure = if (code == CredentialOutcome.CANCELLED && owner.systemRevoked)
                        VaultFailure(VaultFailureCode.INACTIVE)
                    else credentialFailure(code, owner.explicitUserRevoke,
                        biometricPresenter.policyChangedFailureCode)
                    retire(current, failure)
                    return@NativeCredentialRequest
                }
                if (grantUse == NativeCredentialGrantUse.USE && grant == null) {
                    retire(current, VaultFailure(if (scheduler.now() >= current.ticket.deadline)
                        VaultFailureCode.EXPIRED else VaultFailureCode.CANCELLED))
                    return@NativeCredentialRequest
                }
                val phrase = current.intent is Intent.PhraseReveal
                try {
                    scheduler.worker {
                        val result = runCatching {
                            prepared.acceptGrant(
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
                if (callback == null || hasCleanupFault) {
                    result.getOrNull()?.fill(0)
                    callback?.invoke(Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
                } else callback(result)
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
            credentialAttempt?.let(::retainCleanupCompanion)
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
