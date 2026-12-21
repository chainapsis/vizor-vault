package com.keplr.vizor.vault
import javax.crypto.Cipher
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
        deadline: Long = protectedActionDeadline(scheduler.now()) ?: Long.MIN_VALUE,
    ): Boolean {
        if (hasCleanupFault || cleanupsPending != 0 ||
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
        // Only OS-only work needs its own watchdog. S6d expires via lifecycle wake.
        if (reservation.owner.privateWork?.protectedDeadline != true &&
            ticket.deadline != AndroidVaultLifetime.NO_DEADLINE) {
            current.timer = scheduler.timeout(maxOf(0, ticket.deadline - scheduler.now())) { expire(current) }
        }
        if (intent is Intent.AccountExport && intent.kind != AndroidAccountExportKind.ACCOUNT)
            runAccountDisclosure(current) else prepare(current)
        return true
    }
    fun protectedFailed(ticket: Long, code: VaultFailureCode) {
        val current = operation?.takeIf { it.reservation.owner.privateWork?.ticket == ticket } ?: return
        if (code == VaultFailureCode.STORAGE) current.reservation.owner.block()
        expire(current, code)
    }
    private fun expire(current: Operation, code: VaultFailureCode = VaultFailureCode.EXPIRED) {
        if (operation !== current) return
        val protectedAction = current.intent !is Intent.AccountExport
        retire(current, VaultFailure(code))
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
                    is Intent.NetworkEntry -> store.prepareNetworkEntry(intent.token)
                    is Intent.NetworkAuthorization -> store.prepareNetworkSwitchAuthorization(intent.token)
                    is Intent.RoundSign -> store.prepareRoundSigning(intent.lease)
                    is Intent.AccountExport -> store.prepareAccountDisclosureAuthorization(intent.token)
                    is Intent.PqReveal -> when (intent.kind) {
                        AndroidPqReveal.ACCOUNT_QR -> store.preparePqAccountQr(intent.operation, intent.onAuthorized)
                    }
                    is Intent.PhraseReveal -> store.preparePhraseReveal(intent.handle)
                }
                current.prepared.set(prepared)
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
                if (current.intent is Intent.PhraseReveal && result.getOrNull() != null) {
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
        is VaultProtectedRead -> prepared.cipher
        else -> null
    }
}
