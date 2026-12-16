package com.keplr.vizor.vault

import android.content.Context
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicBoolean
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec

/**
 * Existing-wallet reads and credential actions on the same storage owner as creation.
 * Only the shared root and mutation steps are available to the concrete store.
 */
internal sealed class MultiWalletOperations(
    private val context: Context,
    protected val owner: AndroidVaultStorageGate.Owner,
    protected val keys: MultiWalletRootKeys,
    protected val files: AndroidWalletFiles,
    private val native: VaultNativeAccess,
    protected val wallet: WalletNativeClient,
    protected val clock: () -> ByteArray,
    private val selectionAdmission: SessionSelection,
    private val retireBiometricEnrollment: (WalletCredentialBinding) -> Unit,
    private val clearedFailures: (Int) -> Unit,
) : VaultProtectedStore {
    protected fun acquireUse(): AndroidVaultStorageGate.Use =
        selectionAdmission.admit({ owner.acquireUse() }, { it.close() })

    private fun selectedSession(): ByteArray = wallet.call(15).use { reply ->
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

    protected fun prepareRootRead(
        bytes: ByteArray = files.rootRecord() ?: throw VaultFailure(VaultFailureCode.CUSTODY_MISSING),
    ): Pair<Cipher, WalletRootEnvelope> {
        val envelope = try {
            WalletRootEnvelope.parse(bytes)
        } finally {
            bytes.fill(0)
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
        try {
            if (root.size != 64) throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
            wallet.call(8, root).use { reply ->
                if (reply.outcome != 0) {
                    throw walletRefusal(reply)
                }
            }
            return root
        } catch (failure: Exception) {
            root.fill(0)
            throw failure
        }
    }

    protected fun reconcileAuthenticated(root: ByteArray, snapshot: AndroidWalletFiles.Snapshot) {
        files.reconcileAuthenticated(snapshot) { document, counter ->
            wallet.call(
                8,
                root,
                document ?: ByteArray(0),
                counter ?: ByteArray(0),
                ByteArray(0),
                ByteArray(0),
                if (counter == null) ByteArray(0) else clock(),
            ).use { reply -> reply.outcome == 0 }
        }
    }

    protected fun cancelPreparedMutation(
        token: ByteArray, originalDocument: ByteArray, onExactUnchanged: () -> Unit = {},
    ): Boolean {
        val proof = files.preparedMutationCancellationProof(originalDocument)
            ?: return wallet.cancel(token)
        return try {
            val cancelled = wallet.cancel(token, proof) && files.confirmPreparedMutationCancelled(proof)
            if (cancelled) onExactUnchanged()
            cancelled
        } finally { proof.fill(0) }
    }

    protected fun acknowledge(
        handle: ByteArray,
        stored: AndroidWalletFiles.Snapshot,
        lifetime: AndroidVaultLifetime,
        ticket: AndroidVaultLifetime.Ticket
    ): WalletReply {
        while (true) {
            lifetime.requireActive(ticket)
            val reply = wallet.call(
                4,
                ByteArray(0),
                stored.document ?: ByteArray(0),
                stored.counter ?: ByteArray(0),
                ByteArray(0),
                ByteArray(0),
                ByteArray(0),
                handle
            )
            if (reply.outcome == 0 && reply.extra.size == 1) {
                // A successful check reports how many wrong entries it cleared; the
                // callers' reply checks stay unchanged once the byte is taken off.
                clearedFailures(reply.extra[0].toInt() and 255)
                reply.extra.fill(0)
                return WalletReply(reply.outcome, reply.waitMs, reply.token, reply.counter, reply.document, ByteArray(0))
            }
            if (reply.outcome != 7) return reply
            reply.close()
            Thread.sleep(10)
        }
    }

    private fun readOperation(body: (ByteArray) -> ByteArray): VaultProtectedRead {
        val use = acquireUse()
        try {
            val snapshot = files.snapshot()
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
                        if (!owner.isCurrent || !sameDocument(
                                snapshot,
                                files.snapshot()
                            )
                        ) throw VaultFailure(VaultFailureCode.CANCELLED)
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
            val document =
                files.snapshot().document ?: throw VaultFailure(VaultFailureCode.CUSTODY_MISSING)
            wallet.call(5, root, document, ByteArray(0), ByteArray(0), ByteArray(0),
                ByteArray(0), readIntent).use { selected ->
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
                        val snapshot = files.snapshot()
                        return wallet.call(5, root, snapshot.document ?: ByteArray(0), ByteArray(0),
                            ByteArray(0), intent, ByteArray(0), ByteArray(0), checkNotNull(grant)).use { selected ->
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
                            if (!wallet.cancel(unused)) throw VaultFailure(VaultFailureCode.STORAGE)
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
                    val openedRoot = try {
                        rootAfterKeyAccess(null, rootCipher(envelope), envelope)
                    } catch (failure: Exception) {
                        running.set(false)
                        ownedCredential.fill(0)
                        throw failure
                    }
                    try {
                        lifetime.requireActive(ticket)
                        val currentSession = selectedSession()
                        try {
                            if (!currentSession.contentEquals(session)) {
                                throw VaultFailure(VaultFailureCode.CANCELLED)
                            }
                        } finally { currentSession.fill(0) }
                        val initial = files.snapshot()
                        val originalDocument = initial.document
                            ?: throw VaultFailure(VaultFailureCode.CUSTODY_MISSING)
                        reconcileAuthenticated(openedRoot, initial)
                        val reserved = wallet.call(
                            2, openedRoot, originalDocument, initial.counter ?: ByteArray(0),
                            ByteArray(0), intent, clock(), session, byteArrayOf(if (verificationOnly) purpose else 7),
                        )
                        reserved.use {
                            if (reserved.outcome != 0) {
                                if (reserved.counter.isNotEmpty()) lifetime.commit(ticket) {
                                    files.checkpoint(initial, reserved.counter) {
                                        owner.isCurrent && lifetime.isActive(ticket)
                                    }
                                }
                                throw walletRefusal(reserved)
                            }
                            val checkpoint = try {
                                lifetime.commit(ticket) {
                                    if (reserved.counter.isEmpty()) throw VaultFailure(VaultFailureCode.STORAGE)
                                    files.checkpoint(initial, reserved.counter) {
                                        owner.isCurrent && lifetime.isActive(ticket)
                                    }
                                }
                            } catch (failure: Exception) {
                                if (!cancelPreparedMutation(reserved.token, originalDocument))
                                    throw VaultFailure(VaultFailureCode.STORAGE)
                                throw failure
                            }
                            val prepared = wallet.call(
                                3, openedRoot, originalDocument, checkpoint.counter ?: ByteArray(0),
                                ownedCredential, ByteArray(0), clock(), reserved.token,
                            )
                            prepared.use {
                                if (prepared.outcome != 7 || prepared.counter.isEmpty() ||
                                    prepared.document.isEmpty()) throw walletRefusal(prepared)
                                val preparedToken = prepared.token.copyOf()
                                val preparedDocument = prepared.document.copyOf()
                                val preparedCounter = prepared.counter.copyOf()
                                val preparedBinding = WalletCredentialBinding.parse(prepared.extra)
                                val settledCheckpoint = try {
                                    lifetime.commit(ticket) {
                                        files.checkpoint(checkpoint, preparedCounter) {
                                            owner.isCurrent && lifetime.isActive(ticket)
                                        }
                                    }
                                } catch (failure: Exception) {
                                    val cancelled = cancelPreparedMutation(preparedToken, originalDocument)
                                    preparedToken.fill(0); preparedDocument.fill(0); preparedCounter.fill(0)
                                    preparedBinding?.close(); openedRoot.fill(0); ownedCredential.fill(0)
                                    running.set(false)
                                    if (!cancelled) throw VaultFailure(VaultFailureCode.STORAGE)
                                    throw failure
                                }
                                return object : VaultCredentialAttempt {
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
                                        try {
                                            val stored = lifetime.commit(ticket) {
                                                files.commit(settledCheckpoint, preparedDocument, preparedCounter) {
                                                    owner.isCurrent && lifetime.isActive(ticket)
                                                }
                                            }
                                            val authorized = acknowledge(preparedToken, stored, lifetime, ticket)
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
                                            val snapshot = files.snapshot()
                                            return wallet.call(
                                                5, openedRoot, snapshot.document ?: ByteArray(0),
                                                ByteArray(0), ByteArray(0), intent, ByteArray(0),
                                                ByteArray(0), checkNotNull(grant),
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
                                            if (!acknowledged &&
                                                !cancelPreparedMutation(preparedToken, originalDocument)) {
                                                throw VaultFailure(VaultFailureCode.STORAGE)
                                            }
                                            throw failure
                                        } finally {
                                            grant?.let { value -> runCatching { wallet.cancel(value) }; value.fill(0) }
                                            cleanup()
                                        }
                                    }

                                    override fun close() {
                                        if (!terminal.compareAndSet(false, true)) return
                                        val cancelled = cancelPreparedMutation(preparedToken, originalDocument)
                                        cleanup()
                                        if (!cancelled) throw VaultFailure(VaultFailureCode.STORAGE)
                                    }

                                    private fun cleanup() {
                                        preparedToken.fill(0)
                                        preparedDocument.fill(0)
                                        preparedCounter.fill(0)
                                        binding?.close()
                                        openedRoot.fill(0)
                                        ownedCredential.fill(0)
                                        running.set(false)
                                    }
                                }
                            }
                        }
                    } catch (failure: Exception) {
                        openedRoot.fill(0)
                        ownedCredential.fill(0)
                        running.set(false)
                        throw failure
                    }
                }

                override fun close() {
                    closed.set(true)
                    val unused = wordGrant.getAndSet(null)
                    try {
                        if (unused != null && !wallet.cancel(unused)) throw VaultFailure(VaultFailureCode.STORAGE)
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

    private fun authorizeSelected(
        root: ByteArray,
        pin: ByteArray,
        intent: ByteArray,
        session: ByteArray,
        lifetime: AndroidVaultLifetime,
        ticket: AndroidVaultLifetime.Ticket,
    ): WalletReply {
        val initial = files.snapshot()
        reconcileAuthenticated(root, initial)
        wallet.call(
            2,
            root,
            initial.document ?: ByteArray(0),
            initial.counter ?: ByteArray(0),
            ByteArray(0),
            intent,
            clock(),
            session,
            byteArrayOf(7),
        ).use { reserved ->
            if (reserved.outcome != 0) {
                if (reserved.counter.isNotEmpty()) {
                    lifetime.commit(ticket) {
                        files.checkpoint(initial, reserved.counter) {
                            owner.isCurrent && lifetime.isActive(ticket)
                        }
                    }
                }
                throw walletRefusal(reserved)
            }
            var finished = false
            try {
                val checkpoint = lifetime.commit(ticket) {
                    if (reserved.counter.isEmpty()) throw VaultFailure(VaultFailureCode.STORAGE)
                    files.checkpoint(initial, reserved.counter) {
                        owner.isCurrent && lifetime.isActive(ticket)
                    }
                }
                lifetime.requireActive(ticket)
                wallet.call(
                    3,
                    root,
                    checkpoint.document ?: ByteArray(0),
                    checkpoint.counter ?: ByteArray(0),
                    pin,
                    ByteArray(0),
                    clock(),
                    reserved.token,
                ).use { prepared ->
                    if (prepared.outcome != 7) throw walletRefusal(prepared)
                    val stored = lifetime.commit(ticket) {
                        files.commit(checkpoint, prepared.document, prepared.counter) {
                            owner.isCurrent && lifetime.isActive(ticket)
                        }
                    }
                    val result = acknowledge(prepared.token, stored, lifetime, ticket)
                    finished = true
                    if (result.outcome != 0) {
                        val refusal = walletRefusal(result)
                        result.close()
                        throw refusal
                    }
                    return result
                }
            } finally {
                if (!finished && !cancelPreparedMutation(
                        reserved.token,
                        initial.document ?: ByteArray(0),
                    )) throw VaultFailure(VaultFailureCode.STORAGE)
            }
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
                checkStatus(ByteBuffer.wrap(packet).int)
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
        terminal: ByteArray,
        beforeFinish: () -> Unit,
        onPublished: () -> Unit
    ) = selectedAuthorizedRead(3, lease) { payload, _ ->
        direct(payload) {
            beforeFinish()
            val packet =
                native.roundFinish(lease, terminal, it)
            try {
                val status = if (packet.size >= 4) ByteBuffer.wrap(packet).int else null
                if (status == 0) onPublished()
                // A request refusal keeps its cause, which the round reports to Flutter.
                // At finish, 3 can mean a changed authorized identity; 11 means a
                // network mismatch. Both end viewing after this fresh protected read.
                if (status in vaultRequestRefusalStatuses) {
                    throw nativeStatusFailure(checkNotNull(status), invalidatesViewing = status == 3 || status == 11)
                }
            } catch (failure: Exception) {
                packet.fill(0)
                throw failure
            }
            roundFinishPayload(packet)
        }
    }

    // Purpose 6: the same, for the account QR with Quantum storage keys.
    final override fun preparePqAccountQr(operation: ByteArray): VaultSelectedAuthorization =
        selectedAuthorizedRead(AndroidPqReveal.ACCOUNT_QR.purpose, operation) { payload, _ ->
            direct(payload) { AccountReveal.consumePqAccountQr(native.pqAccountQr(it)) }
        }

    final override fun prepareNetworkEntry(token: ByteArray) =
        selectedRead(readIntent = token) {
            checkStatus(native.networkPrepare(token, it))
            ByteArray(0)
        }

    final override fun preparePassphraseOpen(token: ByteArray) = selectedRead(readIntent = token) { payload ->
        direct(payload) {
            checkStatus(
                native.passphrasePrepare(
                    token,
                    it
                )
            )
            ByteArray(0)
        }
    }

    final override fun preparePresentation(name: ByteArray, avatar: Int, session: ByteArray): VaultProtectedRead {
        if (name.size > 128 || avatar !in 0..15 || session.size != 8) throw VaultFailure(VaultFailureCode.INVALID_INPUT)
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
                        val snapshot = files.snapshot()
                        reconcileAuthenticated(root, snapshot)
                        wallet.call(
                            12,
                            root,
                            snapshot.document ?: ByteArray(0),
                            snapshot.counter ?: ByteArray(0),
                            ByteArray(0),
                            bytes,
                            if (snapshot.counter == null) clock() else ByteArray(0),
                            expectedSession,
                            byteArrayOf(avatar.toByte())
                        ).use { prepared ->
                            if (prepared.outcome != 7) throw walletRefusal(prepared)
                            try {
                                val stored = lifetime.commit(ticket) {
                                    files.commit(
                                        snapshot,
                                        prepared.document,
                                        prepared.counter
                                    ) {
                                        if (!owner.isCurrent || !lifetime.isActive(ticket)) return@commit false
                                        val currentSession = selectedSession()
                                        try { currentSession.contentEquals(expectedSession) }
                                        finally { currentSession.fill(0) }
                                    }.also {
                                        changed.set(!prepared.document.contentEquals(snapshot.document))
                                    }
                                }
                                acknowledge(
                                    prepared.token,
                                    stored,
                                    lifetime,
                                    ticket
                                ).use { if (it.outcome != 0) throw walletRefusal(it) }
                                return ByteArray(0)
                            } finally {
                                if (!cancelPreparedMutation(
                                        prepared.token,
                                        snapshot.document ?: ByteArray(0)
                                    )
                                ) throw VaultFailure(
                                    VaultFailureCode.STORAGE
                                )
                            }
                        }
                    } catch (error: Exception) {
                        if (changed.get() || files.hasCustodyUncertainty()) {
                            files.latchUncertainty()
                            wallet.lock()
                            throw VaultFailure(
                                VaultFailureCode.STORAGE
                            )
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
                    lifetime.requireActive(ticket)

                    val root = rootAfterKeyAccess(authenticated, cipher, envelope)
                    try {
                        return prepareCredentialAction(root, kind, digits, auth, lifetime, ticket) {
                            changed.set(true)
                        }
                    } finally {
                        root.fill(0)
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
        val initial = files.snapshot()
        val originalDocument = initial.document ?: throw VaultFailure(VaultFailureCode.CUSTODY_MISSING)
        reconcileAuthenticated(root, initial)
        val reserved = wallet.call(
            2, root, originalDocument, initial.counter ?: ByteArray(0), ByteArray(0), ByteArray(0),
            clock(), authorization, byteArrayOf(kind.toByte()),
        )
        reserved.use {
            if (reserved.outcome != 0) {
                if (reserved.counter.isNotEmpty()) lifetime.commit(ticket) {
                    files.checkpoint(initial, reserved.counter) { owner.isCurrent && lifetime.isActive(ticket) }
                }
                throw walletRefusal(reserved)
            }
            val checkpoint = try {
                lifetime.commit(ticket) {
                    if (reserved.counter.isEmpty()) throw VaultFailure(VaultFailureCode.STORAGE)
                    files.checkpoint(initial, reserved.counter) { owner.isCurrent && lifetime.isActive(ticket) }
                }
            } catch (failure: Exception) {
                if (!cancelPreparedMutation(reserved.token, originalDocument))
                    throw VaultFailure(VaultFailureCode.STORAGE)
                throw failure
            }
            lifetime.requireActive(ticket)
            val prepared = wallet.call(
                3, root, originalDocument, checkpoint.counter ?: ByteArray(0), credential,
                ByteArray(0), clock(), reserved.token,
            )
            prepared.use {
                if (prepared.outcome != 7 || prepared.counter.isEmpty() || prepared.document.isEmpty())
                    throw walletRefusal(prepared)
                val token = prepared.token.copyOf()
                val document = prepared.document.copyOf()
                val counter = prepared.counter.copyOf()
                val parsedBinding = WalletCredentialBinding.parse(prepared.extra)
                val settledCheckpoint = try {
                    lifetime.commit(ticket) {
                        files.checkpoint(checkpoint, counter) {
                            owner.isCurrent && lifetime.isActive(ticket)
                        }
                    }
                } catch (failure: Exception) {
                    val cancelled = cancelPreparedMutation(token, originalDocument)
                    token.fill(0); document.fill(0); counter.fill(0); parsedBinding?.close()
                    if (!cancelled) throw VaultFailure(VaultFailureCode.STORAGE)
                    throw failure
                }
                return object : VaultCredentialAttempt {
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
                            val changesDocument = !document.contentEquals(settledCheckpoint.document)
                            if (kind == 5 && changesDocument && binding == null)
                                throw VaultFailure(VaultFailureCode.STORAGE)
                            if (kind == 5 && changesDocument) {
                                lifetime.requireActive(ticket)
                                logRetirementStarted = true
                                WalletSecurityLog.forApp(context).retire(checkNotNull(binding).walletId)
                            }
                            val stored = lifetime.commit(ticket) {
                                files.commit(settledCheckpoint, document, counter) {
                                    owner.isCurrent && lifetime.isActive(ticket)
                                }.also {
                                    documentChanged = changesDocument
                                    if (changesDocument) afterDocumentCommit()
                                }
                            }
                            if (kind == 5 && documentChanged) {
                                retireBiometricEnrollment(binding ?: throw VaultFailure(VaultFailureCode.BINDING_MISMATCH))
                            }
                            val result = acknowledge(token, stored, lifetime, ticket)
                            result.use {
                                if (documentChanged && result.outcome != 0) throw VaultFailure(VaultFailureCode.STORAGE)
                                if (result.outcome == 0 && kind != 4 && binding == null) {
                                    missingIdentity = true
                                    throw VaultFailure(VaultFailureCode.STORAGE)
                                }
                                val output = ByteBuffer.allocate(44).putInt(result.outcome).putLong(result.waitMs)
                                    .put(result.token).array()
                                return output
                            }
                        } catch (error: Exception) {
                            if (missingIdentity) {
                                if (documentChanged) files.latchUncertainty()
                                rejectMissingCredentialIdentity()
                            }
                            if (documentChanged) {
                                files.latchUncertainty(); wallet.lock()
                                throw VaultFailure(VaultFailureCode.STORAGE)
                            }
                            val uncertain = files.hasCustodyUncertainty()
                            if (cancelPreparedMutation(token, originalDocument) {
                                    if (logRetirementStarted && !uncertain)
                                        WalletSecurityLog.forApp(context).releaseRetirement(checkNotNull(binding).walletId)
                                } && !uncertain) throw error
                            if (uncertain || files.hasCustodyUncertainty()) {
                                files.latchUncertainty(); wallet.lock()
                            }
                            throw VaultFailure(VaultFailureCode.STORAGE)
                        } finally {
                            token.fill(0); document.fill(0); counter.fill(0); binding?.close()
                        }
                    }

                    override fun close() {
                        if (!terminal.compareAndSet(false, true)) return
                        val cancelled = cancelPreparedMutation(token, originalDocument)
                        token.fill(0); document.fill(0); counter.fill(0); binding?.close()
                        if (!cancelled) throw VaultFailure(VaultFailureCode.STORAGE)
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

    private fun sameDocument(a: AndroidWalletFiles.Snapshot, b: AndroidWalletFiles.Snapshot) =
        a.document != null && b.document != null && a.document.contentEquals(b.document)

    private fun <T> direct(payload: ByteArray, body: (ByteBuffer) -> T): T {
        val buffer = ByteBuffer.allocateDirect(payload.size)
        buffer.put(payload).flip()
        return try {
            body(buffer)
        } finally {
            buffer.clear()
            repeat(buffer.capacity()) { buffer.put(0) }
            buffer.clear()
        }
    }

    private fun checkStatus(status: Int) {
        if (status != 0) throw VaultFailure(
            when (status) {
                11 -> VaultFailureCode.NETWORK_MISMATCH
                5 -> VaultFailureCode.EXPIRED
                2, 6, 15 -> VaultFailureCode.CANCELLED
                4 -> VaultFailureCode.BUSY
                21 -> VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED
                33 -> VaultFailureCode.PQ_TRANSPARENT_NOT_OWNED
                22 -> VaultFailureCode.UNSUPPORTED_REQUEST
                23 -> VaultFailureCode.UNSUPPORTED_VERSION
                26 -> VaultFailureCode.ROUND_CONTINUATION_UNAVAILABLE
                else -> VaultFailureCode.NATIVE
            }
        )
    }

    private fun roundFinishPayload(packet: ByteArray): ByteArray = try {
        if (packet.size < 4 || packet.size > 70 * 1024) throw VaultFailure(VaultFailureCode.NATIVE)
        val status = ByteBuffer.wrap(packet).int
        if (status == 15) throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        checkStatus(status)
        packet.copyOfRange(4, packet.size)
    } finally {
        packet.fill(0)
    }
}
