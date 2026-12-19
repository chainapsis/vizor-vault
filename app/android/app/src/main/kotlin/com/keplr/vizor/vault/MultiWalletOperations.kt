package com.keplr.vizor.vault

import android.content.Context
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicBoolean
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec

internal data class WalletCommit(val outcome: Int, val waitMs: Long, val result: Int?) {
    val changed: Boolean get() = result == WalletSettlementResult.COMMITTED_CHANGED
    /** Anything other than an explicit unchanged byte may have replaced the document. */
    val riskedWrite: Boolean get() = result != WalletSettlementResult.UNCHANGED
    fun failure(): VaultFailure =
        if (outcome != 0) walletRefusal(outcome, waitMs) else VaultFailure(VaultFailureCode.STORAGE)
    fun requireSuccess() {
        if (outcome != 0 || (result != WalletSettlementResult.UNCHANGED &&
                result != WalletSettlementResult.COMMITTED_CHANGED)) throw failure()
    }
}

/**
 * Existing-wallet reads and credential actions on the same storage owner as creation.
 * Only the shared root and mutation steps are available to the concrete store.
 */
internal sealed class MultiWalletOperations(
    private val context: Context,
    protected val owner: AndroidVaultStorageGate.Owner,
    protected val keys: MultiWalletRootKeys,
    private val native: VaultNativeAccess,
    protected val wallet: WalletNativeClient,
    protected val clock: () -> ByteArray,
    private val ensureStorage: () -> Boolean,
    private val selectionAdmission: SessionSelection,
    private val retireBiometricEnrollment: (WalletCredentialBinding) -> Unit,
    private val clearedFailures: (Int) -> Unit,
) : VaultProtectedStore {
    protected fun acquireUse(): AndroidVaultStorageGate.Use {
        if (!ensureStorage()) throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        return selectionAdmission.admit({ owner.acquireUse() }, { it.close() })
    }

    protected fun observeCustody(): Pair<Int, Int> = WalletCustody.observe(wallet, keys)
    protected fun hasCustodyUncertainty(): Boolean = WalletCustody.uncertain(wallet, keys)

    private fun validateRoot(root: ByteArray) {
        wallet.call(8, *WalletPackets.validateRoot(root, clock())).use { reply ->
            if (reply.outcome != 0) throw walletRefusal(reply)
        }
    }

    protected fun commitStaged(token: ByteArray, lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket): WalletCommit {
        lifetime.requireActive(ticket)
        if (!owner.isCurrent) throw VaultFailure(VaultFailureCode.CANCELLED)
        return wallet.call(33, *WalletPackets.commit(token)).use { reply ->
            WalletCommit(
                reply.outcome, reply.waitMs,
                if (reply.extra.size == 1) reply.extra[0].toInt() and 255 else null,
            )
        }
    }

    protected fun readRootRecord(): ByteArray = wallet.call(36, *WalletPackets.readRootRecord()).use { reply ->
        if (reply.outcome != 0 || reply.extra.size != VaultLimits.WALLET_ROOT_RECORD_BYTES) {
            throw walletRefusal(reply)
        }
        reply.extra.copyOf()
    }

    protected fun selectedSession(): ByteArray = wallet.call(15, *WalletPackets.session()).use { reply ->
        if (reply.outcome != 0 || reply.extra.size != 8 ||
            reply.extra.all { it == 0.toByte() }) throw walletRefusal(reply)
        reply.extra.copyOf()
    }

    private fun requireKey(profile: AndroidVaultProfile): VaultWrappingKey {
        val key = keys.load(AndroidVaultStorageForm.bound(profile, VaultNetwork.MAINNET))
        if (!WalletRootKeyAdmission.accepts(profile, key.observation)) throw VaultFailure(
            VaultFailureCode.UNAVAILABLE
        )
        return key
    }

    protected fun prepareRootRead(bytes: ByteArray? = null): Pair<Cipher, WalletRootEnvelope> {
        val owned = bytes ?: readRootRecord()
        val envelope = try {
            WalletRootEnvelope.parse(owned)
        } finally {
            owned.fill(0)
        }
        try {
            return rootCipher(envelope) to envelope
        } catch (failure: Exception) {
            envelope.close()
            throw failure
        }
    }

    private fun rootCipher(envelope: WalletRootEnvelope): Cipher {
        val key = requireKey(envelope.profile)
        return Cipher.getInstance("AES/GCM/NoPadding")
            .apply { init(Cipher.DECRYPT_MODE, key.key, GCMParameterSpec(128, envelope.iv)) }
    }

    protected fun rootAfterKeyAccess(
        @Suppress("UNUSED_PARAMETER") authenticated: Cipher?,
        cipher: Cipher,
        envelope: WalletRootEnvelope
    ): ByteArray {
        cipher.updateAAD(WalletRootEnvelope.aad(envelope.profile))
        val root = try {
            cipher.doFinal(envelope.ciphertext)
        } catch (failure: Exception) {
            throw VaultFailure(protectedCustodyFailureCode(failure))
        }
        var transferred = false
        try {
            if (root.size != 64) throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
            validateRoot(root)
            transferred = true
            return root
        } finally {
            if (!transferred) root.fill(0)
        }
    }

    protected fun reconcileAuthenticated(root: ByteArray) = validateRoot(root)

    protected fun cancelPreparedMutation(token: ByteArray): Boolean =
        wallet.cancelChange(token) == WalletSettlementResult.UNCHANGED

    // Transfer the original reply to the attempt only after settlement. Until
    // then this scope owns it, including while cancellation can still throw.
    private fun settleCredential(
        prepared: WalletReply,
        @Suppress("UNUSED_PARAMETER") checkpoint: Any?,
        originalDocument: ByteArray,
        lifetime: AndroidVaultLifetime,
        ticket: AndroidVaultLifetime.Ticket,
        attempt: (Unit, WalletCredentialBinding?) -> VaultCredentialAttempt,
    ): VaultCredentialAttempt {
        var transferred = false
        var binding: WalletCredentialBinding? = null
        try {
            if (prepared.outcome != 7) throw walletRefusal(prepared)
            val settled = try {
                lifetime.commit(ticket) { Unit }
            } catch (failure: Exception) {
                if (!cancelPreparedMutation(prepared.token))
                    throw VaultFailure(VaultFailureCode.STORAGE)
                throw failure
            }
            binding = WalletCredentialBinding.parse(prepared.extra)
            prepared.extra.fill(0)
            return attempt(settled, binding).also { transferred = true }
        } finally {
            if (!transferred) {
                prepared.close()
                binding?.close()
            }
        }
    }

    protected fun acknowledge(
        handle: ByteArray,
        lifetime: AndroidVaultLifetime,
        ticket: AndroidVaultLifetime.Ticket
    ): WalletReply {
        while (true) {
            lifetime.requireActive(ticket)
            val empty = ByteArray(0)
            val reply = wallet.call(4, *WalletPackets.acknowledge(handle))
            if (reply.outcome == 0 && reply.extra.size == 1) {
                var transferred = false
                try {
                    clearedFailures(reply.extra[0].toInt() and 255)
                    reply.extra.fill(0)
                    return WalletReply(reply.outcome, reply.waitMs, reply.token, reply.counter, reply.document, ByteArray(0))
                        .also { transferred = true }
                } finally {
                    if (!transferred) reply.close()
                }
            }
            if (reply.outcome != 7) return reply
            reply.close()
            Thread.sleep(10)
        }
    }

    private fun readOperation(body: (ByteArray) -> ByteArray): VaultProtectedRead {
        val use = acquireUse()
        try {
            val (cipher, envelope) = prepareRootRead()
            return object : VaultProtectedRead {
                override val cipher = cipher
                private val closed = AtomicBoolean(false)
                override fun finish(
                    authenticated: Cipher?,
                    lifetime: AndroidVaultLifetime,
                    ticket: AndroidVaultLifetime.Ticket
                ): ByteArray {
                    if (!closed.compareAndSet(
                            false,
                            true
                        )
                    ) throw VaultFailure(VaultFailureCode.CANCELLED)
                    lifetime.requireActive(ticket)
                    val root = rootAfterKeyAccess(authenticated, cipher, envelope)
                    try {
                        if (!owner.isCurrent || !lifetime.isActive(ticket))
                            throw VaultFailure(VaultFailureCode.CANCELLED)
                        return bodyWithLifetime(root, lifetime, ticket, body)
                    } finally {
                        root.fill(0)
                    }
                }

                override fun close() {
                    closed.set(true)
                    envelope.close()
                    use.close()
                }
            }
        } catch (failure: Exception) {
            use.close()
            throw failure
        }
    }

    private fun bodyWithLifetime(
        root: ByteArray,
        lifetime: AndroidVaultLifetime,
        ticket: AndroidVaultLifetime.Ticket,
        body: (ByteArray) -> ByteArray
    ): ByteArray {
        lifetime.requireActive(ticket)
        val result = body(root)
        if (!owner.isCurrent || !lifetime.isActive(ticket)) {
            result.fill(0)
            lifetime.requireActive(ticket)
            throw VaultFailure(VaultFailureCode.CANCELLED)
        }
        return result
    }

    private fun selectedRead(
        readIntent: ByteArray = ByteArray(0),
        body: (ByteArray) -> ByteArray
    ): VaultProtectedRead =
        readOperation { root ->
            wallet.call(5, *WalletPackets.selectedRead(root, readIntent)).use { selected ->
                if (selected.outcome != 0 || selected.extra.size != 80) throw walletRefusal(selected)
                if (native.validate(selected.extra) != 0) throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
                body(selected.extra)
            }
        }

    private fun selectedAuthorizedRead(
        purpose: Byte,
        operation: ByteArray,
        begin: (() -> ByteArray)? = null,
        verificationOnly: Boolean = false,
        deferWords: Boolean = false,
        body: (ByteArray, ByteArray?) -> ByteArray,
    ): VaultWordRead {
        if ((!verificationOnly && purpose !in setOf(1.toByte(), 2.toByte(), 3.toByte(), 4.toByte(), 6.toByte())) ||
            (verificationOnly && purpose !in setOf(8.toByte(), 9.toByte())) || operation.size != 32 ||
            operation.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        val use = acquireUse()
        var ownedIntent: ByteArray? = null
        var ownedSession: ByteArray? = null
        try {
            val intent = (if (verificationOnly) operation.copyOf() else byteArrayOf(purpose) + operation)
                .also { ownedIntent = it }
            val session = selectedSession().also { ownedSession = it }
            val (cipher, envelope) = prepareRootRead()
            return object : VaultWordRead {
                override val cipher = cipher
                private val closed = AtomicBoolean(false)
                private val running = AtomicBoolean(false)
                private val wordGrant = java.util.concurrent.atomic.AtomicReference<ByteArray?>()

                override fun acceptGrant(
                    grant: ByteArray,
                    lifetime: AndroidVaultLifetime,
                    ticket: AndroidVaultLifetime.Ticket,
                ): ByteArray {
                    var mustRelease = grant.size == 32 && grant.any { it != 0.toByte() }
                    try {
                        if (closed.get() || !running.compareAndSet(false, true))
                            throw VaultFailure(VaultFailureCode.CANCELLED)
                        var ownedRoot: ByteArray? = null
                        try {
                            lifetime.requireActive(ticket)
                            if (verificationOnly) return ByteArray(0)
                            if (grant.size != 32 || grant.all { it == 0.toByte() })
                                throw VaultFailure(VaultFailureCode.INVALID_INPUT)
                            if (deferWords) {
                                val copy = grant.copyOf()
                                if (!wordGrant.compareAndSet(null, copy)) {
                                    copy.fill(0)
                                    throw VaultFailure(VaultFailureCode.CANCELLED)
                                }
                                mustRelease = false
                                return ByteArray(0)
                            }
                            val openedRoot = rootAfterKeyAccess(null, rootCipher(envelope), envelope)
                            ownedRoot = openedRoot
                            lifetime.requireActive(ticket)
                            val reply = wallet.call(
                                5, *WalletPackets.authorizedRead(openedRoot, intent, grant),
                            )
                            if (purpose != AndroidPqReveal.ACCOUNT_QR.purpose) mustRelease = false
                            return reply.use { selected ->
                                if (selected.outcome != 0 || selected.extra.size != 80) throw walletRefusal(selected)
                                if (native.validate(selected.extra) != 0) throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
                                lifetime.requireActive(ticket)
                                body(selected.extra, null)
                            }.also { closed.set(true) }
                        } finally {
                            ownedRoot?.fill(0)
                            running.set(false)
                        }
                    } finally {
                        if (mustRelease) {
                            runCatching { wallet.release(grant) }
                            grant.fill(0)
                        }
                    }
                }

                override fun releaseGrant(grant: ByteArray): Boolean = wallet.release(grant)

                override fun consumeWords(lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket): ByteArray {
                    if (!deferWords || closed.get() || !running.compareAndSet(false, true))
                        throw VaultFailure(VaultFailureCode.CANCELLED)
                    var grant: ByteArray? = null
                    var root: ByteArray? = null
                    try {
                        grant = wordGrant.getAndSet(null) ?: throw VaultFailure(VaultFailureCode.CANCELLED)
                        lifetime.requireActive(ticket)
                        val current = selectedSession()
                        try { if (!session.contentEquals(current)) throw VaultFailure(VaultFailureCode.CANCELLED) }
                        finally { current.fill(0) }
                        root = rootAfterKeyAccess(null, rootCipher(envelope), envelope)
                        lifetime.requireActive(ticket)
                        return wallet.call(
                            5, *WalletPackets.authorizedRead(root, intent, checkNotNull(grant)),
                        ).use { selected ->
                            grant?.fill(0); grant = null
                            if (selected.outcome != 0 || selected.extra.size != 80) throw walletRefusal(selected)
                            if (native.validate(selected.extra) != 0) throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
                            lifetime.requireActive(ticket)
                            body(selected.extra, null)
                        }
                    } finally {
                        root?.fill(0)
                        val unused = grant
                        if (unused != null) try {
                            if (!wallet.release(unused)) throw VaultFailure(VaultFailureCode.STORAGE)
                        } finally { unused.fill(0) }
                        running.set(false)
                    }
                }

                override fun finish(
                    authenticated: Cipher?,
                    lifetime: AndroidVaultLifetime,
                    ticket: AndroidVaultLifetime.Ticket,
                ): ByteArray = throw VaultFailure(VaultFailureCode.INVALID_INPUT)

                override fun finishWithPasscode(
                    passcode: ByteArray,
                    lifetime: AndroidVaultLifetime,
                    ticket: AndroidVaultLifetime.Ticket,
                ): ByteArray = prepareWithCredential(passcode, lifetime, ticket).use {
                    it.commit(lifetime, ticket)
                }

                final override fun prepareWithCredential(
                    credential: ByteArray,
                    lifetime: AndroidVaultLifetime,
                    ticket: AndroidVaultLifetime.Ticket,
                ): VaultCredentialAttempt {
                    if (walletCredentialMethod(credential) == null) {
                        throw VaultFailure(VaultFailureCode.INVALID_INPUT)
                    }
                    if (closed.get() || !running.compareAndSet(false, true)) {
                        throw VaultFailure(VaultFailureCode.CANCELLED)
                    }
                    val ownedCredential = credential.copyOf()
                    var ownedRoot: ByteArray? = null
                    var transferred = false
                    try {
                        val openedRoot = rootAfterKeyAccess(null, rootCipher(envelope), envelope)
                        ownedRoot = openedRoot
                        lifetime.requireActive(ticket)
                        val currentSession = selectedSession()
                        try {
                            if (!currentSession.contentEquals(session)) {
                                throw VaultFailure(VaultFailureCode.CANCELLED)
                            }
                        } finally { currentSession.fill(0) }
                        reconcileAuthenticated(openedRoot)
                        val empty = ByteArray(0)
                        val reserved = wallet.call(
                            2, *WalletPackets.reserveRead(
                                openedRoot, intent, clock(), session,
                                if (verificationOnly) purpose else 7,
                            ),
                        )
                        reserved.use {
                            if (reserved.outcome != 0) throw walletRefusal(reserved)
                            lifetime.requireActive(ticket)
                            val prepared = wallet.call(
                                3, *WalletPackets.probe(openedRoot, ownedCredential, clock(), reserved.token),
                            )
                            return settleCredential(prepared, Unit, empty, lifetime, ticket) {
                                settledCheckpoint, preparedBinding ->
                                object : VaultCredentialAttempt {
                                    private val terminal = AtomicBoolean(false)
                                    override val binding = preparedBinding

                                    override fun commit(
                                        lifetime: AndroidVaultLifetime,
                                        ticket: AndroidVaultLifetime.Ticket,
                                    ): ByteArray {
                                        if (!terminal.compareAndSet(false, true)) {
                                            throw VaultFailure(VaultFailureCode.CANCELLED)
                                        }
                                        var grant: ByteArray? = null
                                        var begun: ByteArray? = null
                                        var acknowledged = false
                                        var settled: WalletCommit? = null
                                        try {
                                            val commit = commitStaged(prepared.token, lifetime, ticket)
                                            settled = commit
                                            if (commit.riskedWrite) closed.set(false)
                                            commit.requireSuccess()
                                            val authorized = acknowledge(prepared.token, lifetime, ticket)
                                            authorized.use {
                                                if (authorized.outcome != 0) throw walletRefusal(authorized)
                                                acknowledged = true
                                                if (binding == null) rejectMissingCredentialIdentity()
                                                if (verificationOnly) {
                                                    if (authorized.token.any { it != 0.toByte() } || authorized.extra.isNotEmpty() ||
                                                        authorized.counter.isNotEmpty() || authorized.document.isNotEmpty())
                                                        throw VaultFailure(VaultFailureCode.NATIVE)
                                                    lifetime.requireActive(ticket)
                                                    closed.set(true)
                                                    return ByteArray(0)
                                                }
                                                grant = authorized.token.copyOf()
                                            }
                                            lifetime.requireActive(ticket)
                                            if (deferWords) {
                                                check(wordGrant.compareAndSet(null, checkNotNull(grant)))
                                                grant = null
                                                return ByteArray(0)
                                            }
                                            begun = begin?.invoke()
                                            lifetime.requireActive(ticket)
                                            return wallet.call(
                                                5, *WalletPackets.authorizedRead(openedRoot, intent, checkNotNull(grant)),
                                            ).use { selected ->
                                                // A Quantum-Safe reveal keeps the read's token until it is
                                                // done: releasing it below withdraws a reveal that never ran.
                                                if (purpose != AndroidPqReveal.ACCOUNT_QR.purpose) {
                                                    grant?.fill(0); grant = null
                                                }
                                                if (selected.outcome != 0 || selected.extra.size != 80) {
                                                    throw walletRefusal(selected)
                                                }
                                                if (native.validate(selected.extra) != 0) {
                                                    throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
                                                }
                                                body(selected.extra, begun).also { closed.set(true) }
                                            }
                                        } catch (failure: Exception) {
                                            if (!acknowledged) {
                                                if (settled?.riskedWrite == true) {
                                                    wallet.lock()
                                                    throw VaultFailure(VaultFailureCode.STORAGE)
                                                }
                                                if (!cancelPreparedMutation(prepared.token)) {
                                                    throw VaultFailure(VaultFailureCode.STORAGE)
                                                }
                                            }
                                            throw failure
                                        } finally {
                                            grant?.let { value -> runCatching { wallet.release(value) }; value.fill(0) }
                                            cleanup()
                                        }
                                    }

                                    override fun close() {
                                        if (!terminal.compareAndSet(false, true)) return
                                        try {
                                            if (!cancelPreparedMutation(prepared.token))
                                                throw VaultFailure(VaultFailureCode.STORAGE)
                                        } finally {
                                            cleanup()
                                        }
                                    }

                                    private fun cleanup() {
                                        prepared.close()
                                        binding?.close()
                                        openedRoot.fill(0)
                                        running.set(false)
                                    }
                                }
                            }.also { transferred = true }
                        }
                    } finally {
                        ownedCredential.fill(0)
                        if (!transferred) {
                            ownedRoot?.fill(0)
                            running.set(false)
                        }
                    }
                }

                override fun close() {
                    closed.set(true)
                    val unused = wordGrant.getAndSet(null)
                    try {
                        if (unused != null && !wallet.release(unused)) throw VaultFailure(VaultFailureCode.STORAGE)
                    } finally {
                        unused?.fill(0); intent.fill(0); session.fill(0); envelope.close(); use.close()
                    }
                }
            }
        } catch (failure: Exception) {
            ownedIntent?.fill(0)
            ownedSession?.fill(0)
            use.close()
            throw failure
        }
    }

    final override fun prepareAccountDisclosureAuthorization(lease: ByteArray): VaultSelectedAuthorization =
        selectedAuthorizedRead(8, lease, verificationOnly = true) { _, _ ->
            throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        }

    final override fun prepareNetworkSwitchAuthorization(token: ByteArray): VaultSelectedAuthorization =
        selectedAuthorizedRead(9, token, verificationOnly = true) { _, _ ->
            throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        }

    final override fun preparePhraseReveal(handle: ByteArray) =
        selectedAuthorizedRead(4, handle, deferWords = true) { payload, _ ->
            val packet = native.revealPhrase(handle, payload)
            var transferred = false
            try {
                if (packet.size != 52) throw VaultFailure(VaultFailureCode.NATIVE)
                AndroidPhraseWords.validate(packet)
                // The word-display packet builder borrows this exact
                // status-prefixed packet from the coordinator until its
                // existing close/retirement path.
                transferred = true
                packet
            } finally {
                if (!transferred) packet.fill(0)
            }
        }

    final override fun prepareRoundSigning(
        lease: ByteArray,
        beforeFinish: () -> Unit,
    ) = selectedAuthorizedRead(3, lease) { payload, _ ->
        direct(payload) {
            beforeFinish()
            val packet = native.roundFinish(lease, it)
            try {
                val status = if (packet.size >= 4) ByteBuffer.wrap(packet).int else null
                // A request refusal keeps its cause, which the round reports to Flutter.
                // At finish, 3 can mean a changed authorized identity; 11 means a
                // network mismatch. Both end viewing after this fresh protected read.
                if (status in vaultRequestRefusalStatuses) {
                    throw nativeStatusFailure(checkNotNull(status), invalidatesViewing = status in roundInvalidatingRefusals)
                }
            } catch (failure: Exception) {
                packet.fill(0)
                throw failure
            }
            roundFinishPayload(packet)
        }
    }

    // Purpose 6: the same, for the account QR with Quantum-Safe keys.
    final override fun preparePqAccountQr(operation: ByteArray): VaultSelectedAuthorization =
        selectedAuthorizedRead(AndroidPqReveal.ACCOUNT_QR.purpose, operation) { payload, _ ->
            direct(payload) { AccountReveal.consumeDisplay(native.pqAccountQr(it), ::pqDisplayFailure) }
        }

    final override fun prepareNetworkEntry(token: ByteArray) =
        selectedRead(readIntent = token) {
            val status = native.networkPrepare(token, it)
            if (status != 0) throw VaultFailure(networkEntryFailure(status))
            ByteArray(0)
        }

    final override fun preparePassphraseOpen(token: ByteArray) = selectedRead(readIntent = token) { payload ->
        direct(payload) {
            val status = native.passphrasePrepare(token, it)
            if (status != 0) throw VaultFailure(passphrasePrepareFailure(status))
            ByteArray(0)
        }
    }

    final override fun preparePresentation(name: ByteArray, avatar: Int, session: ByteArray): VaultProtectedRead {
        if (name.size > 128 || session.size != 8) throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        val use = acquireUse()

        val bytes = name.copyOf()
        val expectedSession = session.copyOf()
        try {
            val observedSession = selectedSession()
            try {
                if (!observedSession.contentEquals(expectedSession)) throw VaultFailure(VaultFailureCode.CANCELLED)
            } finally { observedSession.fill(0) }
            val (cipher, envelope) = prepareRootRead()
            return object : VaultProtectedRead {
                override val cipher = cipher
                private val changed = AtomicBoolean(false)
                override val durableMutation get() = changed.get()
                private val consumed = AtomicBoolean(false)
                override fun finish(
                    authenticated: Cipher?,
                    lifetime: AndroidVaultLifetime,
                    ticket: AndroidVaultLifetime.Ticket
                ): ByteArray {
                    if (!consumed.compareAndSet(
                            false,
                            true
                        )
                    ) throw VaultFailure(VaultFailureCode.CANCELLED)
                    lifetime.requireActive(ticket)

                    val root = rootAfterKeyAccess(authenticated, cipher, envelope)
                    try {
                        val before = selectedSession()
                        try {
                            if (!before.contentEquals(expectedSession)) throw VaultFailure(VaultFailureCode.CANCELLED)
                        } finally { before.fill(0) }
                        reconcileAuthenticated(root)
                        wallet.call(
                            12, *WalletPackets.presentation(root, bytes, clock(), expectedSession, avatar),
                        ).use { prepared ->
                            if (prepared.outcome != 7) throw walletRefusal(prepared)
                            var acknowledged = false
                            try {
                                lifetime.requireActive(ticket)
                                val currentSession = selectedSession()
                                try { if (!currentSession.contentEquals(expectedSession)) throw VaultFailure(VaultFailureCode.CANCELLED) }
                                finally { currentSession.fill(0) }
                                val settled = commitStaged(prepared.token, lifetime, ticket)
                                changed.set(settled.riskedWrite)
                                settled.requireSuccess()
                                acknowledge(prepared.token, lifetime, ticket)
                                    .use { if (it.outcome != 0) throw walletRefusal(it) }
                                acknowledged = true
                                return ByteArray(0)
                            } finally {
                                if (!acknowledged && changed.get()) {
                                    runCatching { wallet.release(prepared.token) }
                                } else if (!wallet.release(prepared.token)) {
                                    throw VaultFailure(VaultFailureCode.STORAGE)
                                }
                            }
                        }
                    } catch (error: Exception) {
                        if (changed.get() || hasCustodyUncertainty()) {
                            wallet.lock()
                            throw VaultFailure(VaultFailureCode.STORAGE)
                        }
                        throw error
                    } finally {
                        root.fill(0)
                        bytes.fill(0)
                        expectedSession.fill(0)
                    }
                }

                override fun close() {
                    bytes.fill(0)
                    expectedSession.fill(0)
                    envelope.close()
                    use.close()
                }
            }
        } catch (error: Exception) {
            bytes.fill(0)
            expectedSession.fill(0)
            use.close()
            throw error
        }
    }

    /** Native ROOT_READ effect for the Rust credential owner. Profile is non-null only for fresh setup. */
    internal fun credentialRoot(profile: AndroidVaultProfile?): ByteArray {
        if (!ensureStorage()) throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        val use = acquireUse()
        try {
            if (profile == null) {
                val (cipher, envelope) = prepareRootRead()
                try { return rootAfterKeyAccess(null, cipher, envelope) }
                finally { envelope.close() }
            }
            var (state, _) = observeCustody()
            if (state == WalletOrphanCode.INTERRUPTED_SETUP) {
                requirePendingSetupKey(keys)
                keys.deleteFixed()
                keys.requireAbsent()
                state = WalletOrphanCode.ABSENT
            }
            return when (state) {
                WalletOrphanCode.ROOT_ONLY, WalletOrphanCode.BOTH -> {
                    val (cipher, envelope) = prepareRootRead(readRootRecord())
                    try {
                        val root = rootAfterKeyAccess(null, cipher, envelope)
                        try {
                            val (_, flags) = observeCustody()
                            if ((flags and WalletObserveFlag.DOCUMENT) == 0) {
                                wallet.call(1, *WalletPackets.finishRoot(root)).use { reply ->
                                    if (reply.outcome != 0) throw walletRefusal(reply)
                                }
                            }
                            root.copyOf()
                        } finally { root.fill(0) }
                    } finally { envelope.close() }
                }
                WalletOrphanCode.ABSENT, WalletOrphanCode.PREPARE_ONLY -> {
                    keys.requireAbsent()
                    val generated = wallet.call(
                        0, *WalletPackets.generate(WalletRootFact.ABSENT.toByte()),
                    )
                    try {
                        if (generated.outcome != 0 || generated.extra.size != 64)
                            throw walletRefusal(generated)
                        val key = keys.generate(profile)
                        if (!WalletRootKeyAdmission.accepts(profile, key.observation)) {
                            keys.deleteCreated(key)
                            throw VaultFailure(VaultFailureCode.UNAVAILABLE)
                        }
                        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                            .apply { init(Cipher.ENCRYPT_MODE, key.key) }
                        val root = generated.extra
                        cipher.updateAAD(WalletRootEnvelope.aad(profile))
                        val encrypted = cipher.doFinal(root)
                        try {
                            WalletRootEnvelope(profile, cipher.iv.copyOf(), encrypted.copyOf()).use { wrapped ->
                                val record = wrapped.encode()
                                try {
                                    val storeId = root.copyOfRange(16, 32)
                                    try {
                                        wallet.call(35, *WalletPackets.rootRecord(record, storeId)).use { reply ->
                                            if (reply.outcome != 0) throw walletRefusal(reply)
                                        }
                                    } finally { storeId.fill(0) }
                                } finally { record.fill(0) }
                            }
                            wallet.call(1, *WalletPackets.finishRoot(root)).use { reply ->
                                if (reply.outcome != 0) throw walletRefusal(reply)
                            }
                            root.copyOf()
                        } finally { encrypted.fill(0) }
                    } finally { generated.close() }
                }
                WalletOrphanCode.CORRUPT -> throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
                WalletOrphanCode.CUSTODY_MISSING, WalletOrphanCode.DOCUMENT_ONLY ->
                    throw VaultFailure(VaultFailureCode.CUSTODY_MISSING)
                else -> throw VaultFailure(VaultFailureCode.UNAVAILABLE)
            }
        } finally {
            use.close()
        }
    }

    final override fun prepareWalletAction(
        kind: Int,
        passcode: ByteArray,
        authorization: ByteArray
    ): VaultProtectedRead {
        if (kind !in setOf(
                1,
                3,
                4,
                5
            ) || walletCredentialMethod(passcode) == null
        ) throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        // The action wrapper supplies its active ticket; this method is wired below as a
        // separate read operation rather than routing root bytes into a signing primitive.
        return actionRead(kind, passcode, authorization)
    }

    private fun actionRead(
        kind: Int,
        pin: ByteArray,
        authorization: ByteArray
    ): VaultProtectedRead {
        val use = acquireUse()

        val digits = pin.copyOf()

        val auth = authorization.copyOf()
        try {
            val (cipher, envelope) = prepareRootRead()
            return object : VaultCredentialAction {
                override val cipher = cipher

                private val consumed = AtomicBoolean(false)
                private val changed = AtomicBoolean(false)
                override val durableMutation get() = changed.get()
                override fun finish(
                    authenticated: Cipher?,
                    lifetime: AndroidVaultLifetime,
                    ticket: AndroidVaultLifetime.Ticket
                ): ByteArray = prepareFirstFactor(authenticated, lifetime, ticket).use {
                    it.commit(lifetime, ticket)
                }

                final override fun prepareFirstFactor(
                    authenticated: Cipher?,
                    lifetime: AndroidVaultLifetime,
                    ticket: AndroidVaultLifetime.Ticket,
                ): VaultCredentialAttempt {
                    if (!consumed.compareAndSet(
                            false,
                            true
                        )
                    ) throw VaultFailure(VaultFailureCode.CANCELLED)
                    var root: ByteArray? = null
                    try {
                        lifetime.requireActive(ticket)
                        root = rootAfterKeyAccess(authenticated, cipher, envelope)
                        return prepareCredentialAction(root, kind, digits, auth, lifetime, ticket) {
                            changed.set(true)
                        }
                    } finally {
                        root?.fill(0)
                        digits.fill(0)
                        auth.fill(0)
                    }
                }

                override fun close() {
                    digits.fill(0)
                    auth.fill(0)
                    envelope.close()
                    use.close()
                }
            }
        } catch (failure: Exception) {
            digits.fill(0)
            auth.fill(0)
            use.close()
            throw failure
        }
    }

    private fun prepareCredentialAction(
        root: ByteArray,
        kind: Int,
        credential: ByteArray,
        authorization: ByteArray,
        lifetime: AndroidVaultLifetime,
        ticket: AndroidVaultLifetime.Ticket,
        afterDocumentCommit: () -> Unit,
    ): VaultCredentialAttempt {
        lifetime.requireActive(ticket)
        reconcileAuthenticated(root)
        val empty = ByteArray(0)
        val reserved = wallet.call(
            2, *WalletPackets.reserveAction(root, clock(), authorization, byteArrayOf(kind.toByte())),
        )
        reserved.use {
            if (reserved.outcome != 0) throw walletRefusal(reserved)
            lifetime.requireActive(ticket)
            val prepared = wallet.call(
                3, *WalletPackets.probe(root, credential, clock(), reserved.token),
            )
            return settleCredential(prepared, Unit, empty, lifetime, ticket) {
                _, parsedBinding ->
                object : VaultCredentialAttempt {
                    private val terminal = AtomicBoolean(false)
                    override val binding = parsedBinding

                    override fun commit(
                        lifetime: AndroidVaultLifetime,
                        ticket: AndroidVaultLifetime.Ticket,
                    ): ByteArray {
                        if (!terminal.compareAndSet(false, true)) throw VaultFailure(VaultFailureCode.CANCELLED)
                        var documentChanged = false
                        var missingIdentity = false
                        var logRetirementStarted = false
                        try {
                            if (kind == 5 && parsedBinding != null) {
                                lifetime.requireActive(ticket)
                                logRetirementStarted = true
                                WalletSecurityLog.forApp(context).retire(parsedBinding.walletId)
                            }
                            val settled = commitStaged(prepared.token, lifetime, ticket)
                            documentChanged = settled.riskedWrite
                            if (documentChanged) afterDocumentCommit()
                            if (kind == 5 && settled.changed) {
                                retireBiometricEnrollment(parsedBinding ?: throw VaultFailure(VaultFailureCode.BINDING_MISMATCH))
                            }
                            settled.requireSuccess()
                            val result = acknowledge(prepared.token, lifetime, ticket)
                            result.use {
                                if (documentChanged && result.outcome != 0) throw VaultFailure(VaultFailureCode.STORAGE)
                                if (result.outcome == 0 && kind != 4 && parsedBinding == null) {
                                    missingIdentity = true
                                    throw VaultFailure(VaultFailureCode.STORAGE)
                                }
                                val output = ByteBuffer.allocate(44).putInt(result.outcome).putLong(result.waitMs)
                                    .put(result.token).array()
                                return output
                            }
                        } catch (error: Exception) {
                            if (missingIdentity) rejectMissingCredentialIdentity()
                            if (documentChanged) {
                                wallet.lock()
                                throw VaultFailure(VaultFailureCode.STORAGE)
                            }
                            val uncertain = hasCustodyUncertainty()
                            val unchanged = cancelPreparedMutation(prepared.token)
                            if (unchanged && logRetirementStarted && !uncertain) {
                                WalletSecurityLog.forApp(context).releaseRetirement(checkNotNull(parsedBinding).walletId)
                            }
                            if (unchanged && !uncertain) throw error
                            if (uncertain || hasCustodyUncertainty()) wallet.lock()
                            throw VaultFailure(VaultFailureCode.STORAGE)
                        } finally {
                            cleanup()
                        }
                    }

                    override fun close() {
                        if (!terminal.compareAndSet(false, true)) return
                        try {
                            if (!cancelPreparedMutation(prepared.token))
                                throw VaultFailure(VaultFailureCode.STORAGE)
                        } finally {
                            cleanup()
                        }
                    }

                    private fun cleanup() {
                        prepared.close()
                        parsedBinding?.close()
                    }
                }
            }
        }
    }

    private fun rejectMissingCredentialIdentity(): Nothing {
        owner.block()
        try { wallet.lockUntilSettled() }
        catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
        throw VaultFailure(VaultFailureCode.STORAGE)
    }

    private fun <T> direct(payload: ByteArray, body: (ByteBuffer) -> T): T {
        val buffer = ByteBuffer.allocateDirect(payload.size)
        return try {
            buffer.put(payload).flip()
            body(buffer)
        } finally {
            buffer.clear()
            repeat(buffer.capacity()) { buffer.put(0) }
            buffer.clear()
        }
    }

    private fun roundFinishPayload(packet: ByteArray): ByteArray = try {
        if (packet.size < 4 || packet.size > 70 * 1024) throw VaultFailure(VaultFailureCode.NATIVE)
        val status = ByteBuffer.wrap(packet).int
        if (status != 0) throw VaultFailure(roundFinishFailure(status))
        packet.copyOfRange(4, packet.size)
    } finally {
        packet.fill(0)
    }
}
