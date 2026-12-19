package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicBoolean
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec

private val TEST_AAD = "com.keplr.vizor.vault/test/protected-vault".encodeToByteArray()
private const val TEST_RECORD_BYTES = VaultLimits.VAULT_PAYLOAD_BYTES

private fun <T> testDirectPayload(payload: ByteArray, body: (ByteBuffer) -> T): T {
    val direct = ByteBuffer.allocateDirect(TEST_RECORD_BYTES)
    return try {
        direct.put(payload).flip()
        body(direct)
    } finally {
        direct.clear()
        repeat(direct.capacity()) { direct.put(0) }
        direct.clear()
    }
}

private fun testNativePayload(
    packet: ByteArray,
    exactSize: Int? = null,
    maximumSize: Int = 70 * 1024,
    roundFinish: Boolean = false,
): ByteArray {
    try {
        if (packet.size < 4 || packet.size > 4 + maximumSize) throw VaultFailure(VaultFailureCode.NATIVE)
        val status = ByteBuffer.wrap(packet).int
        if (status != 0) throw VaultFailure(if (roundFinish) roundFinishFailure(status) else draftPayloadFailure(status))
        if (packet.size == 4) throw VaultFailure(VaultFailureCode.NATIVE)
        if (exactSize != null && packet.size != 4 + exactSize) throw VaultFailure(VaultFailureCode.NATIVE)
        return packet.copyOfRange(4, packet.size)
    } finally { packet.fill(0) }
}

private fun <T> testCryptoGuarded(
    phase: VaultCryptoPhase,
    classify: (Exception) -> VaultFailureCode = { AndroidVaultStore.failureCode(it) },
    body: () -> T,
): T = try { body() } catch (failure: Exception) {
    throw VaultFailure(classify(failure),
        (failure as? VaultFailure)?.diagnostic ?: VaultCryptoDiagnostic.capture(phase, failure))
}

private fun <T> testGuarded(body: () -> T): T = try { body() }
    catch (failure: Exception) {
        throw VaultFailure(AndroidVaultStore.failureCode(failure),
            (failure as? VaultFailure)?.diagnostic)
    }

internal class RecordPresence(private val source: () -> Boolean) {
    fun contains(): Boolean = source()
}

/** Test-local protected-store double for coordinator ownership tests; no file or journal model. */
internal class InMemoryProtectedVault(
    private val keys: SyntheticVaultKeys,
    private val native: SyntheticVaultNative,
    private val storageOwner: AndroidVaultStorageGate.Owner,
    private val decrypt: (Cipher, ByteArray) -> ByteArray = { cipher, ciphertext -> cipher.doFinal(ciphertext) },
) {
    class Record(val profile: AndroidVaultProfile, val iv: ByteArray, val ciphertext: ByteArray) : AutoCloseable {
        override fun close() { iv.fill(0); ciphertext.fill(0) }
    }

    private var record: Record? = null
    val published: Boolean get() = record != null
    val blobs = RecordPresence { record != null }
    private val network = VaultNetwork.MAINNET

    private fun requireProfile(profile: AndroidVaultProfile, key: VaultWrappingKey) {
        if (!AndroidVaultPolicy.accepts(profile, key.observation)) {
            throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        }
    }

    private fun cleanupCreated(key: VaultWrappingKey?) {
        if (record != null) return
        try {
            if (key != null) keys.deleteCreated(key)
            if (keys.contains()) throw VaultFailure(VaultFailureCode.STORAGE)
        } catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
    }

    fun prepareAuthorizedCreation(
        @Suppress("UNUSED_PARAMETER") authorization: ByteArray,
    ): VaultProtectedCreation = prepareCreation(AndroidVaultProfile.TEE)

    fun prepareCreation(
        profile: AndroidVaultProfile,
        @Suppress("UNUSED_PARAMETER") passcode: ByteArray = ByteArray(0),
    ): VaultProtectedCreation = testGuarded {
        val use = storageOwner.acquireUse()
        try {
            if (record != null || keys.contains()) throw VaultFailure(VaultFailureCode.ALREADY_EXISTS)
            var key: VaultWrappingKey? = null
            try {
                key = testCryptoGuarded(VaultCryptoPhase.ENCRYPT_INIT) { keys.generate(profile) }
                requireProfile(profile, key)
                val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                testCryptoGuarded(VaultCryptoPhase.ENCRYPT_INIT) { cipher.init(Cipher.ENCRYPT_MODE, key.key) }
                Creation(profile, key, cipher, use)
            } catch (failure: Exception) {
                try {
                    cleanupCreated(key)
                } catch (cleanup: Exception) {
                    use.block()
                    throw VaultFailure(AndroidVaultStore.failureCode(cleanup as? Exception ?: Exception()),
                        (failure as? VaultFailure)?.diagnostic ?: (cleanup as? VaultFailure)?.diagnostic)
                }
                throw failure
            }
        } catch (failure: Exception) { use.close(); throw failure }
    }

    inner class Creation internal constructor(
        private val profile: AndroidVaultProfile,
        private val key: VaultWrappingKey,
        override val cipher: Cipher,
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
        ): ByteArray = testGuarded {
            var claimed = false
            var diagnostic: VaultCryptoDiagnostic? = null
            try {
                claimed = consumed.compareAndSet(false, true)
                if (!claimed) throw VaultFailure(VaultFailureCode.CANCELLED)
                if (authenticated !== cipher) throw VaultFailure(VaultFailureCode.DENIED)
                lifetime.requireActive(ticket)
                testCryptoGuarded(VaultCryptoPhase.ENCRYPT_AAD) {
                    cipher.updateAAD(TEST_AAD)
                }
                lifetime.requireActive(ticket)
                val payload = testNativePayload(finishDraft(), TEST_RECORD_BYTES)
                try {
                    lifetime.requireActive(ticket)
                    if (native.validate(payload) != 0 || native.networkStatus(payload) != 0) {
                        throw VaultFailure(VaultFailureCode.CORRUPT)
                    }
                    val encrypted = testCryptoGuarded(VaultCryptoPhase.ENCRYPT_FINAL) { cipher.doFinal(payload) }
                    try {
                        viewingToken?.let { install ->
                            testDirectPayload(payload) {
                                val status = native.viewingInstallPrepare(install, it)
                                if (status != 0) throw VaultFailure(viewingInstallFailure(status))
                            }
                        }
                        val iv = cipher.iv.copyOf()
                        lifetime.commit(ticket) {
                            record?.close()
                            record = Record(profile, iv, encrypted.copyOf())
                        }
                        if (!lifetime.isActive(ticket)) {
                            iv.fill(0)
                            lifetime.requireActive(ticket)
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
                    cleanupCreated(key)
                } catch (failure: Exception) {
                    use.block()
                    throw VaultFailure(AndroidVaultStore.failureCode(failure),
                        diagnostic ?: (failure as? VaultFailure)?.diagnostic)
                } finally { use.close() }
            }
        }

        @Synchronized override fun close() {
            if (consumed.compareAndSet(false, true)) try {
                cleanupCreated(key)
            } catch (failure: Exception) { use.block(); throw failure } finally { use.close() }
        }
    }

    internal enum class ReadPurpose { SIGNING_ROUND_SIGN, NETWORK_ENTRY, PHRASE_REVEAL, PASSPHRASE_OPEN }

    fun preparePhraseReveal(handle: ByteArray): Read {
        if (handle.size != 32 || handle.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
        return prepareRead(ReadPurpose.PHRASE_REVEAL, phraseHandle = handle)
    }

    fun prepareRoundSigning(lease: ByteArray, beforeFinish: () -> Unit = {}): Read {
        if (lease.size != 32 || lease.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
        return prepareRead(ReadPurpose.SIGNING_ROUND_SIGN, lease, beforeRoundFinish = beforeFinish)
    }

    fun prepareNetworkEntry(token: ByteArray): Read {
        if (token.size != 32 || token.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
        return prepareRead(ReadPurpose.NETWORK_ENTRY, token)
    }

    fun preparePassphraseOpen(token: ByteArray): Read {
        if (token.size != 32 || token.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
        return prepareRead(ReadPurpose.PASSPHRASE_OPEN, token)
    }

    private fun prepareRead(
        purpose: ReadPurpose, lease: ByteArray? = null, phraseHandle: ByteArray? = null,
        beforeRoundFinish: (() -> Unit)? = null,
    ): Read = try {
        val use = storageOwner.acquireUse()
        try {
            val current = record ?: throw VaultFailure(VaultFailureCode.MISSING)
            val form = AndroidVaultStorageForm.bound(current.profile, network)
            if (!keys.contains()) throw VaultFailure(VaultFailureCode.MISSING)
            if (!keys.containsExactly(form)) throw VaultFailure(VaultFailureCode.CORRUPT)
            val key = testCryptoGuarded(VaultCryptoPhase.DECRYPT_INIT, ::protectedCustodyFailureCode) {
                keys.load(form)
            }
            requireProfile(current.profile, key)
            val cipher = testCryptoGuarded(VaultCryptoPhase.DECRYPT_INIT, ::protectedCustodyFailureCode) {
                Cipher.getInstance("AES/GCM/NoPadding").apply {
                    init(Cipher.DECRYPT_MODE, key.key, GCMParameterSpec(128, current.iv))
                }
            }
            Read(
                cipher, Record(current.profile, current.iv.copyOf(), current.ciphertext.copyOf()),
                form, purpose, lease?.copyOf(), phraseHandle?.copyOf(), use, beforeRoundFinish,
            )
        } catch (failure: Exception) { use.close(); throw failure }
    } catch (failure: Exception) {
        throw VaultFailure(protectedCustodyFailureCode(failure), (failure as? VaultFailure)?.diagnostic)
    }

    inner class Read internal constructor(
        override val cipher: Cipher,
        private val current: Record,
        private val form: AndroidVaultStorageForm,
        private val purpose: ReadPurpose,
        private val lease: ByteArray?,
        private val phraseHandle: ByteArray?,
        private val use: AndroidVaultStorageGate.Use,
        private val beforeRoundFinish: (() -> Unit)? = null,
    ) : VaultProtectedRead {
        private val consumed = AtomicBoolean(false)

        @Synchronized override fun finish(
            authenticated: Cipher?, lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket,
        ): ByteArray = testGuarded {
            if (!consumed.compareAndSet(false, true)) throw VaultFailure(VaultFailureCode.CANCELLED)
            try {
                if (authenticated !== cipher) throw VaultFailure(VaultFailureCode.DENIED)
                lifetime.requireActive(ticket)
                val stored = record ?: throw VaultFailure(VaultFailureCode.CORRUPT)
                if (stored.profile != form.profile || !keys.containsExactly(form)) {
                    throw VaultFailure(VaultFailureCode.CORRUPT)
                }
                testCryptoGuarded(VaultCryptoPhase.DECRYPT_AAD) {
                    cipher.updateAAD(TEST_AAD)
                }
                lifetime.requireActive(ticket)
                val payload = testCryptoGuarded(VaultCryptoPhase.DECRYPT_FINAL, { failure ->
                    when (failure) {
                        is javax.crypto.AEADBadTagException,
                        is android.security.keystore.KeyPermanentlyInvalidatedException -> VaultFailureCode.CUSTODY_CORRUPT
                        else -> AndroidVaultStore.failureCode(failure)
                    }
                }) { decrypt(cipher, current.ciphertext) }
                try {
                    lifetime.requireActive(ticket)
                    if (payload.size != TEST_RECORD_BYTES) throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
                    val validation = native.validate(payload)
                    if (validation != 0) throw VaultFailure(custodyValidationFailure(validation))
                    if (purpose != ReadPurpose.NETWORK_ENTRY && purpose != ReadPurpose.PHRASE_REVEAL) {
                        val status = native.networkStatus(payload)
                        if (status != 0) throw VaultFailure(custodyNetworkFailure(status))
                    }
                    lifetime.requireActive(ticket)
                    val result = when (purpose) {
                        ReadPurpose.SIGNING_ROUND_SIGN -> testDirectPayload(payload) {
                            checkNotNull(beforeRoundFinish).invoke()
                            val packet = native.roundFinish(lease!!, it)
                            testNativePayload(packet, maximumSize = 64, roundFinish = true)
                        }
                        ReadPurpose.NETWORK_ENTRY -> {
                            val status = native.networkPrepare(lease!!, payload)
                            if (status != 0) throw VaultFailure(networkEntryFailure(status))
                            ByteArray(0)
                        }
                        ReadPurpose.PHRASE_REVEAL -> {
                            val packet = native.revealPhrase(phraseHandle!!, payload)
                            try { AndroidPhraseWords.validate(packet); packet }
                            catch (failure: Exception) { packet.fill(0); throw failure }
                        }
                        ReadPurpose.PASSPHRASE_OPEN -> testDirectPayload(payload) {
                            val status = native.passphrasePrepare(lease!!, it)
                            if (status != 0) throw VaultFailure(passphrasePrepareFailure(status))
                            ByteArray(0)
                        }
                    }
                    if (!lifetime.isActive(ticket)) {
                        result.fill(0)
                        lifetime.requireActive(ticket)
                    }
                    result
                } finally { payload.fill(0) }
            } finally { current.close(); lease?.fill(0); phraseHandle?.fill(0); use.close() }
        }

        @Synchronized override fun close() {
            try {
                if (consumed.compareAndSet(false, true)) { current.close(); lease?.fill(0); phraseHandle?.fill(0) }
            } catch (failure: Exception) { use.block(); throw failure } finally { use.close() }
        }
    }
}
