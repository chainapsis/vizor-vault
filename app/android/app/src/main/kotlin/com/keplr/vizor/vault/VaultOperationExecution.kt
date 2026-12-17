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
    credentialOwner: (AndroidVaultStorageGate.Owner) -> CredentialOperationOwner?,
) : VaultOperationLifecycle(
    store, admission, scheduler, sessions, owner, onCustodyAdmission,
    nativeAccess, walletAuthorizationCancel, credentialOwner,
) {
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
        if (protectedAction && current.intent !is Intent.RoundSign) retireForInactivity()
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
                            val expired = current.intent is Intent.RoundSign &&
                                current.reservation.credential?.approvalExpired == true
                            retire(current, VaultFailure(if (expired) VaultFailureCode.EXPIRED
                                else VaultFailureCode.CANCELLED), done, preserveNative = preserveFrozenReview)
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
