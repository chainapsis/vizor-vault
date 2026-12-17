package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicBoolean
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec

internal fun protectedCustodyFailureCode(failure: Exception): VaultFailureCode {
    if (failure is android.security.keystore.KeyPermanentlyInvalidatedException) {
        return VaultFailureCode.CUSTODY_CORRUPT
    }
    return when (val code = AndroidVaultStore.failureCode(failure)) {
        VaultFailureCode.MISSING -> VaultFailureCode.CUSTODY_MISSING
        VaultFailureCode.CORRUPT -> VaultFailureCode.CUSTODY_CORRUPT
        else -> code
    }
}

private fun <T> directPayload(payload: ByteArray, body: (ByteBuffer) -> T): T {
    val direct = ByteBuffer.allocateDirect(VaultEnvelope.PLAINTEXT_BYTES)
    return try {
        direct.put(payload).flip()
        body(direct)
    } finally {
        direct.clear()
        repeat(direct.capacity()) { direct.put(0) }
        direct.clear()
    }
}

/// Native UI only. The adapter has no plaintext getter or generic key-access callback.
internal class AndroidVaultStore(
    private val keys: VaultKeys,
    private val blobs: VaultBlobs,
    private val native: VaultNativeAccess,
    private val expectations: VaultExpectations,
    private val storageOwner: AndroidVaultStorageGate.Owner,
    private val pendingCreations: VaultPendingCreations = MemoryVaultPendingCreations(),
    private val decrypt: (Cipher, ByteArray) -> ByteArray = { cipher, ciphertext ->
        cipher.doFinal(ciphertext)
    },
) {
    private val network = VaultNetwork.MAINNET

    private fun requireProfile(profile: AndroidVaultProfile, key: VaultWrappingKey) {
        if (!AndroidVaultPolicy.accepts(profile, key.observation)) {
            throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        }
    }

    fun prepareCreation(profile: AndroidVaultProfile): Creation = guarded {
        val use = storageOwner.acquireUse()
        try {
            synchronized(CREATION_LOCK) {
                pendingCreations.reconcileOrphanedPrepareTemporaries()
                if (expectations.read() != null || keys.contains() || blobs.contains() || pendingCreations.read() != null) {
                    throw VaultFailure(VaultFailureCode.ALREADY_EXISTS)
                }
                // PREPARED is durable before the Keystore alias exists. It is
                // the proof that a later key and deterministic temporaries are
                // owned by this exact creation attempt.
                val pending = pendingCreations.prepare(profile, network)
                var key: VaultWrappingKey? = null
                try {
                    key = cryptoGuarded(VaultCryptoPhase.ENCRYPT_INIT) { keys.generate(profile) }
                    requireProfile(profile, key)
                    val cipher = cryptoGuarded(VaultCryptoPhase.ENCRYPT_INIT) {
                        Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key.key) }
                    }
                    Creation(profile, key, cipher, pending, use)
                } catch (failure: Exception) {
                    try { cleanupCreated(key, pending) } catch (cleanup: Exception) {
                        use.block()
                        throw VaultFailure(failureCode(cleanup),
                            (failure as? VaultFailure)?.diagnostic ?: (cleanup as? VaultFailure)?.diagnostic)
                    }
                    throw failure
                }
            }
        } catch (failure: Exception) { use.close(); throw failure }
    }

    inner class Creation internal constructor(
        private val profile: AndroidVaultProfile,
        private val key: VaultWrappingKey,
        override val cipher: Cipher,
        private val pending: VaultPendingCreation,
        private val use: AndroidVaultStorageGate.Use,
    ) : VaultProtectedCreation {
        override val commitsViewing = false
        private val consumed = AtomicBoolean(false)

        @Synchronized override fun confirmAndPersist(
            authenticated: Cipher?, token: ByteArray, answers: ByteArray,
            lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket,
            viewingToken: ByteArray?,
        ): ByteArray = persist(authenticated, answers, lifetime, ticket, viewingToken) {
            native.confirm(token, answers)
        }

        @Synchronized override fun completeRestoreAndPersist(
            authenticated: Cipher?, token: ByteArray,

            lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket,
            viewingToken: ByteArray?,
        ): ByteArray = persist(authenticated, ByteArray(0), lifetime, ticket, viewingToken) {
            native.completeRestore(token)
        }

        private fun persist(
            authenticated: Cipher?, answers: ByteArray,
            lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket,
            viewingToken: ByteArray?, finishDraft: () -> ByteArray,
        ): ByteArray = guarded {
            var claimed = false
            var diagnostic: VaultCryptoDiagnostic? = null
            try {
                claimed = consumed.compareAndSet(false, true)
                if (!claimed) throw VaultFailure(VaultFailureCode.CANCELLED)
                if (authenticated !== cipher) throw VaultFailure(VaultFailureCode.DENIED)
                lifetime.requireActive(ticket)
                // Bind this exact initialized Cipher to the envelope AAD. The caller
                // must return the same instance; replacing or reinitializing it is denied.
                cryptoGuarded(VaultCryptoPhase.ENCRYPT_AAD) {
                    cipher.updateAAD(VaultEnvelope.aad(profile, network))
                }
                lifetime.requireActive(ticket)
                val payload = nativePayload(finishDraft(), VaultEnvelope.PLAINTEXT_BYTES)
                try {
                    lifetime.requireActive(ticket)
                    if (native.validate(payload) != 0 || native.networkStatus(payload) != 0) throw VaultFailure(VaultFailureCode.CORRUPT)
                    val encrypted = cryptoGuarded(VaultCryptoPhase.ENCRYPT_FINAL) { cipher.doFinal(payload) }
                    try {
                        viewingToken?.let { install -> directPayload(payload) {
                            when (native.viewingInstallPrepare(install, it)) {
                                0 -> Unit
                                4 -> throw VaultFailure(VaultFailureCode.BUSY)
                                5 -> throw VaultFailure(VaultFailureCode.EXPIRED)
                                14, 15 -> throw VaultFailure(VaultFailureCode.UNAVAILABLE)
                                else -> throw VaultFailure(VaultFailureCode.NATIVE)
                            }
                        } }
                        VaultEnvelope.encrypted(profile, cipher.iv, encrypted).use { envelope ->
                            val record = envelope.encode()
                            try {
                                lifetime.commit(ticket) {
                                    synchronized(CREATION_LOCK) {
                                        val marker = VaultExpectationCodec.encode(profile, network)
                                        try {
                                            // Authorization is durable before either final name. The
                                            // journal carries the exact encrypted record needed to resume.
                                            val authorized = pendingCreations.authorize(pending, record, marker)
                                            blobs.commitOwned(record, authorized.transactionId)
                                            expectations.commitOwned(profile, authorized.transactionId, marker)
                                            pendingCreations.deleteExact(authorized)
                                        } finally { marker.fill(0) }
                                    }
                                }
                            } finally { record.fill(0) }
                        }
                    } finally { encrypted.fill(0) }
                    viewingToken?.copyOf() ?: ByteArray(0)
                } finally { payload.fill(0) }
            } catch (failure: Exception) {
                diagnostic = (failure as? VaultFailure)?.diagnostic
                throw failure
            } finally {
                viewingToken?.fill(0)
                answers.fill(0)
                if (claimed) try {
                    synchronized(CREATION_LOCK) { cleanupCreated(key, pending) }
                } catch (failure: Exception) {
                    use.block()
                    throw VaultFailure(failureCode(failure), diagnostic ?: (failure as? VaultFailure)?.diagnostic)
                }
                finally { use.close() }
            }
        }

        @Synchronized override fun close() {
            if (consumed.compareAndSet(false, true)) try {
                synchronized(CREATION_LOCK) { cleanupCreated(key, pending) }
            } catch (failure: Exception) { use.block(); throw failure }
            finally { use.close() }
        }
    }

    internal enum class ReadPurpose {
        SIGNING_ROUND_SIGN,
        NETWORK_ENTRY,
        PHRASE_REVEAL,
        PASSPHRASE_OPEN,
    }


    fun preparePhraseReveal(handle: ByteArray): Read {
        if (handle.size != 32 || handle.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
        return prepareRead(ReadPurpose.PHRASE_REVEAL, phraseHandle = handle)
    }

    fun prepareRoundSigning(lease: ByteArray, terminal: ByteArray,
        beforeFinish: () -> Unit = {}, onPublished: () -> Unit): Read {
        if (lease.size != 32 || lease.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
        if (terminal.size != 32 || terminal.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
        return prepareRead(ReadPurpose.SIGNING_ROUND_SIGN, lease, roundTerminal = terminal,
            roundPublished = onPublished, beforeRoundFinish = beforeFinish)
    }

    fun prepareNetworkEntry(token: ByteArray): Read {
        if (token.size != 32 || token.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
        return prepareRead(ReadPurpose.NETWORK_ENTRY, token)
    }

    fun preparePassphraseOpen(token: ByteArray): Read {
        if (token.size != 32 || token.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
        return prepareRead(ReadPurpose.PASSPHRASE_OPEN, token)
    }

    private fun prepareRead(purpose: ReadPurpose, lease: ByteArray? = null,
        addressHandle: ByteArray? = null, address: ByteArray? = null, phraseHandle: ByteArray? = null,
        roundTerminal: ByteArray? = null, roundPublished: (() -> Unit)? = null,
        beforeRoundFinish: (() -> Unit)? = null): Read = custodyGuarded {
        val use = storageOwner.acquireUse()
        try {
            synchronized(CREATION_LOCK) {
                val expected = expectations.read() ?: throw VaultFailure(VaultFailureCode.MISSING)
                val form = AndroidVaultStorageForm.bound(expected, network)
                if (!blobs.contains() || !keys.contains()) throw VaultFailure(VaultFailureCode.MISSING)
                if (!keys.containsExactly(form)) throw VaultFailure(VaultFailureCode.CORRUPT)
                val encoded = blobs.read()
                val envelope = try {
                    VaultEnvelope.parse(encoded)
                } finally { encoded.fill(0) }
                try {
                    if (!envelope.matches(form)) throw VaultFailure(VaultFailureCode.CORRUPT)
                    val key = cryptoGuarded(VaultCryptoPhase.DECRYPT_INIT, ::protectedCustodyFailureCode) { keys.load(form) }
                    requireProfile(envelope.profile, key)
                    val cipher = cryptoGuarded(VaultCryptoPhase.DECRYPT_INIT, ::protectedCustodyFailureCode) {
                        Cipher.getInstance("AES/GCM/NoPadding").apply {
                            init(Cipher.DECRYPT_MODE, key.key, GCMParameterSpec(128, envelope.iv))
                        }
                    }
                    Read(cipher, envelope, form, purpose, lease?.copyOf(), addressHandle?.copyOf(), address?.copyOf(), phraseHandle?.copyOf(), use, roundTerminal?.copyOf(), roundPublished, beforeRoundFinish)
                } catch (failure: Exception) { envelope.close(); throw failure }
            }
        } catch (failure: Exception) { use.close(); throw failure }
    }

    inner class Read internal constructor(
        override val cipher: Cipher,
        private val envelope: VaultEnvelope,
        private val form: AndroidVaultStorageForm,
        private val purpose: ReadPurpose,
        private val lease: ByteArray?,
        private val addressHandle: ByteArray?,
        private val address: ByteArray?,
        private val phraseHandle: ByteArray?,
        private val use: AndroidVaultStorageGate.Use,
        private val roundTerminal: ByteArray? = null,
        private val roundPublished: (() -> Unit)? = null,
        private val beforeRoundFinish: (() -> Unit)? = null,
    ) : VaultProtectedRead {
        private val consumed = AtomicBoolean(false)

        @Synchronized override fun finish(
            authenticated: Cipher?, lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket,
        ): ByteArray = guarded {
            if (!consumed.compareAndSet(false, true)) throw VaultFailure(VaultFailureCode.CANCELLED)
            try {
                if (authenticated !== cipher) throw VaultFailure(VaultFailureCode.DENIED)
                lifetime.requireActive(ticket)
                synchronized(CREATION_LOCK) {
                    custodyGuarded {
                        if (expectations.readForm() != form || !keys.containsExactly(form)) {
                            throw VaultFailure(VaultFailureCode.CORRUPT)
                        }
                    }
                }
                // Keep the exact initialized Cipher and original envelope AAD;
                // never reinitialize or replace the Cipher before final decryption.
                cryptoGuarded(VaultCryptoPhase.DECRYPT_AAD) { cipher.updateAAD(VaultEnvelope.aad(form)) }
                lifetime.requireActive(ticket)
                val payload = cryptoGuarded(VaultCryptoPhase.DECRYPT_FINAL, { failure ->
                    when (failure) {
                        is javax.crypto.AEADBadTagException,
                        is android.security.keystore.KeyPermanentlyInvalidatedException -> VaultFailureCode.CUSTODY_CORRUPT
                        else -> failureCode(failure)
                    }
                }) { decrypt(cipher, envelope.ciphertext) }
                try {
                    lifetime.requireActive(ticket)
                    if (payload.size != VaultEnvelope.PLAINTEXT_BYTES) throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
                    when (native.validate(payload)) {
                        0 -> Unit
                        1 -> throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
                        else -> throw VaultFailure(VaultFailureCode.NATIVE)
                    }
                    // The complete fixed Mainnet custody record passed. Derive
                    // only the native-selected transaction network for purposes
                    // that use it; phrase viewing does not derive an account.
                    if (purpose != ReadPurpose.NETWORK_ENTRY && purpose != ReadPurpose.PHRASE_REVEAL) when (native.networkStatus(payload)) {
                        0 -> Unit
                        11, 12 -> throw VaultFailure(VaultFailureCode.NETWORK_MISMATCH)
                        1 -> throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
                        else -> throw VaultFailure(VaultFailureCode.NATIVE)
                    }
                    lifetime.requireActive(ticket)
                    val result = when (purpose) {
                        ReadPurpose.SIGNING_ROUND_SIGN -> directPayload(payload) {
                            checkNotNull(beforeRoundFinish).invoke()
                            val packet = native.roundFinish(lease!!, roundTerminal!!, it)
                            // Publish before checking the post-call lifetime: cleanup must
                            // close the exact terminal if native signing already succeeded.
                            if (packet.size >= 4 && ByteBuffer.wrap(packet).int == 0) roundPublished?.invoke()
                            nativePayload(packet, maximumSize = 64, viewingStaleIsUnavailable = true)
                        }
                        ReadPurpose.NETWORK_ENTRY -> {
                            when (native.networkPrepare(lease!!, payload)) {
                                0 -> ByteArray(0)
                                1 -> throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
                                2, 6, 15 -> throw VaultFailure(VaultFailureCode.CANCELLED)
                                4 -> throw VaultFailure(VaultFailureCode.BUSY)
                                5 -> throw VaultFailure(VaultFailureCode.EXPIRED)
                                11 -> throw VaultFailure(VaultFailureCode.NETWORK_MISMATCH)
                                else -> throw VaultFailure(VaultFailureCode.NATIVE)
                            }
                        }
                        ReadPurpose.PHRASE_REVEAL -> {
                            val packet = native.revealPhrase(phraseHandle!!, payload)
                            try { AndroidPhraseWords.validate(packet); packet }
                            catch (failure: Exception) { packet.fill(0); throw failure }
                        }
                        ReadPurpose.PASSPHRASE_OPEN -> directPayload(payload) {
                            when (native.passphrasePrepare(lease!!, it)) {
                                0 -> ByteArray(0)
                                3 -> throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
                                4 -> throw VaultFailure(VaultFailureCode.BUSY)
                                5 -> throw VaultFailure(VaultFailureCode.EXPIRED)
                                7, 14, 15 -> throw VaultFailure(VaultFailureCode.UNAVAILABLE)
                                else -> throw VaultFailure(VaultFailureCode.NATIVE)
                            }
                        }
                    }
                    if (!lifetime.isActive(ticket)) {
                        result.fill(0)
                        lifetime.requireActive(ticket)
                    }
                    result
                } finally { payload.fill(0) }
            } finally { envelope.close(); lease?.fill(0); addressHandle?.fill(0); address?.fill(0); phraseHandle?.fill(0); roundTerminal?.fill(0) }
        }

        @Synchronized override fun close() {
            try {
                if (consumed.compareAndSet(false, true)) { envelope.close(); lease?.fill(0); addressHandle?.fill(0); address?.fill(0); phraseHandle?.fill(0); roundTerminal?.fill(0) }
            } catch (failure: Exception) { use.block(); throw failure }
            finally { use.close() }
        }
    }

    private fun cleanupCreated(key: VaultWrappingKey?, pending: VaultPendingCreation) {
        // If storage inspection fails, preserve the key: commit may already have
        // published the record before an fsync error or process interruption.
        val published = try { blobs.contains() }
            catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
        if (published) return
        val journal = try { pendingCreations.read() }
        catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
        if (journal == null || !journal.sameTransaction(pending)) throw VaultFailure(VaultFailureCode.STORAGE)
        // Once exact ciphertext authorization is durable, only startup
        // reconciliation may resume or classify it. Never erase its key.
        if (journal.state == VaultPendingCreationState.AUTHORIZED) return
        try {
            blobs.deleteOwnedTemporary(pending.transactionId)
            pendingCreations.deleteOwnedTemporary(pending)
            if (key != null) keys.deleteCreated(key)
            if (keys.contains()) throw VaultFailure(VaultFailureCode.STORAGE)
            pendingCreations.deleteExact(journal)
        } catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
    }

    companion object {
        private val CREATION_LOCK = Any()

        private fun nativePayload(
            packet: ByteArray,
            exactSize: Int? = null,
            maximumSize: Int = 70 * 1024,
            viewingStaleIsUnavailable: Boolean = false,
        ): ByteArray {
            try {
                if (packet.size < 4 || packet.size > 4 + maximumSize) throw VaultFailure(VaultFailureCode.NATIVE)
                when (ByteBuffer.wrap(packet).int) {
                    0 -> Unit
                    1 -> throw VaultFailure(VaultFailureCode.NATIVE)
                    5 -> throw VaultFailure(VaultFailureCode.EXPIRED)
                    11, 12 -> throw VaultFailure(VaultFailureCode.NETWORK_MISMATCH)
                    14 -> throw VaultFailure(VaultFailureCode.UNAVAILABLE)
                    15 -> throw VaultFailure(if (viewingStaleIsUnavailable) {
                        VaultFailureCode.UNAVAILABLE
                    } else VaultFailureCode.CUSTODY_CORRUPT)
                    22 -> throw VaultFailure(VaultFailureCode.UNSUPPORTED_REQUEST)
                    23 -> throw VaultFailure(VaultFailureCode.UNSUPPORTED_VERSION)
                    26 -> throw VaultFailure(VaultFailureCode.ROUND_CONTINUATION_UNAVAILABLE)
                    else -> throw VaultFailure(VaultFailureCode.NATIVE)
                }
                if (packet.size == 4) throw VaultFailure(VaultFailureCode.NATIVE)
                if (exactSize != null && packet.size != 4 + exactSize) throw VaultFailure(VaultFailureCode.NATIVE)
                return packet.copyOfRange(4, packet.size)
            } finally { packet.fill(0) }
        }

        internal fun failureCode(failure: Exception): VaultFailureCode = when (failure) {
            is VaultFailure -> failure.code
            is java.nio.file.FileAlreadyExistsException -> VaultFailureCode.ALREADY_EXISTS
            is java.nio.file.NoSuchFileException -> VaultFailureCode.MISSING
            is android.security.keystore.UserNotAuthenticatedException -> VaultFailureCode.DENIED
            is android.security.keystore.KeyPermanentlyInvalidatedException,
            is android.security.keystore.StrongBoxUnavailableException,
            is java.security.GeneralSecurityException,
            is java.security.ProviderException -> VaultFailureCode.UNAVAILABLE
            else -> VaultFailureCode.STORAGE
        }

        private fun <T> cryptoGuarded(
            phase: VaultCryptoPhase,
            classify: (Exception) -> VaultFailureCode = ::failureCode,
            body: () -> T,
        ): T = try { body() } catch (failure: Exception) {
            throw VaultFailure(classify(failure),
                (failure as? VaultFailure)?.diagnostic ?: VaultCryptoDiagnostic.capture(phase, failure))
        }

        private fun <T> guarded(body: () -> T): T = try { body() }
            catch (failure: Exception) { throw VaultFailure(failureCode(failure), (failure as? VaultFailure)?.diagnostic) }

        // Only the fixed protected storage boundary can classify custody faults.
        // Operation output and untrusted request errors never enter this helper.
        private fun <T> custodyGuarded(body: () -> T): T = try { body() }
            catch (failure: Exception) { throw VaultFailure(protectedCustodyFailureCode(failure), (failure as? VaultFailure)?.diagnostic) }
    }
}
