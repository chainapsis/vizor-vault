package com.chainapsis.seal

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyProperties
import android.system.Os
import android.system.OsConstants
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.Path
import java.nio.file.StandardOpenOption.READ
import java.nio.file.StandardOpenOption.WRITE
import java.nio.file.attribute.BasicFileAttributes
import java.security.KeyStore
import java.util.concurrent.atomic.AtomicBoolean
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec

private const val MAX_SHARED_SPEND_RESPONSE_BYTES = 64 * 1024

internal class VaultWrappingKey(val key: SecretKey, val observation: VaultKeyObservation)

internal fun inspectNewVaultKey(
    key: SecretKey,
    inspect: (SecretKey) -> VaultWrappingKey,
    deleteAndConfirm: () -> Boolean,
): VaultWrappingKey {
    try { return inspect(key) }
    catch (failure: Exception) {
        val absent = try { deleteAndConfirm() }
            catch (_: Exception) { false }
        if (!absent) throw VaultFailure(VaultFailureCode.STORAGE)
        throw failure
    }
}

internal interface VaultKeys {
    fun contains(): Boolean
    /// Exactly one known alias exists and it is the alias named by `form`.
    fun containsExactly(form: AndroidVaultStorageForm): Boolean = contains()
    fun generate(profile: AndroidVaultProfile): VaultWrappingKey
    fun load(): VaultWrappingKey
    fun load(form: AndroidVaultStorageForm): VaultWrappingKey = load()
    fun observationForInventory(): VaultKeyObservation = load().observation
    fun observationForInventory(form: AndroidVaultStorageForm): VaultKeyObservation = load(form).observation
    fun deleteCreated(key: VaultWrappingKey)
}

/// The wrapping key alias is bound to the build network. Any known alias,
/// including the historical unbound one, counts as existing custody: it blocks
/// creation and is never treated as an empty installation.
internal object VaultKeyAliases {
    const val LEGACY = "vizor_offline_vault_v1"
    fun bound(network: VaultNetwork) = "vizor_offline_vault_${network.label}_v2"
    val known: List<String> = listOf(LEGACY) + VaultNetwork.entries.map(::bound)
    fun forForm(form: AndroidVaultStorageForm): String = form.network?.let(::bound) ?: LEGACY
}

private class SystemVaultKeys(private val network: VaultNetwork) : VaultKeys, VaultRemovalKeys {
    private val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    private val ALIAS = VaultKeyAliases.bound(network)

    override fun contains(): Boolean = VaultKeyAliases.known.any(store::containsAlias)
    override fun containsExactly(form: AndroidVaultStorageForm): Boolean =
        VaultKeyAliases.known.filter(store::containsAlias) == listOf(VaultKeyAliases.forForm(form))

    // Explicit removal retires every known alias, including unbound or foreign ones.
    override fun deleteFixed() { val fresh = freshStore(); VaultKeyAliases.known.forEach(fresh::deleteEntry) }
    override fun requireAbsent() {
        val fresh = freshStore()
        if (VaultKeyAliases.known.any(fresh::containsAlias)) throw VaultFailure(VaultFailureCode.STORAGE)
    }
    private fun freshStore() = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }

    override fun generate(profile: AndroidVaultProfile): VaultWrappingKey {
        if (Build.VERSION.SDK_INT < 31) throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        if (contains()) throw VaultFailure(VaultFailureCode.ALREADY_EXISTS)
        val spec = KeyGenParameterSpec.Builder(ALIAS, AndroidVaultPolicy.PURPOSES)
            .setKeySize(256)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setRandomizedEncryptionRequired(true)
            .setUserAuthenticationRequired(true)
            .setUserAuthenticationParameters(0, AndroidVaultPolicy.AUTHENTICATION_TYPES)
            .setIsStrongBoxBacked(profile == AndroidVaultProfile.STRONGBOX)
            .build()
        val key = KeyGenerator.getInstance("AES", "AndroidKeyStore")
            .apply { init(spec) }.generateKey()
        // The global creation lock and absent-alias precondition prove this
        // alias was created here and has not escaped to any caller yet.
        return inspectNewVaultKey(key, ::inspect) {
            store.deleteEntry(ALIAS)
            !store.containsAlias(ALIAS)
        }
    }

    override fun load(): VaultWrappingKey = load(AndroidVaultStorageForm.bound(AndroidVaultProfile.TEE, network))

    override fun load(form: AndroidVaultStorageForm): VaultWrappingKey {
        val alias = VaultKeyAliases.forForm(form)
        if (!store.containsAlias(alias)) throw VaultFailure(VaultFailureCode.MISSING)
        val key = store.getKey(alias, null) as? SecretKey
            ?: throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        return inspect(key)
    }

    override fun observationForInventory(): VaultKeyObservation =
        inspect(requireInventoryKey(if (store.containsAlias(ALIAS)) store.getKey(ALIAS, null) else null)).observation

    override fun observationForInventory(form: AndroidVaultStorageForm): VaultKeyObservation =
        load(form).observation

    override fun deleteCreated(key: VaultWrappingKey) {
        // The store's process-wide lock excludes every other creator. Never
        // delete a pre-existing key, and never repair a committed vault here.
        if (store.getKey(ALIAS, null) == key.key) store.deleteEntry(ALIAS)
    }

    private fun inspect(key: SecretKey): VaultWrappingKey {
        if (Build.VERSION.SDK_INT < 31 || key.algorithm != "AES") {
            throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        }
        val info = SecretKeyFactory.getInstance("AES", "AndroidKeyStore")
            .getKeySpec(key, KeyInfo::class.java) as KeyInfo
        val exported = key.encoded
        val nonExportable = exported == null
        exported?.fill(0)
        return VaultWrappingKey(key, VaultKeyObservation(
            apiLevel = Build.VERSION.SDK_INT,
            securityLevel = info.securityLevel,
            keySize = info.keySize,
            purposes = info.purposes,
            blockModes = info.blockModes.toSet(),
            encryptionPaddings = info.encryptionPaddings.toSet(),
            generated = info.origin == KeyProperties.ORIGIN_GENERATED,
            nonExportable = nonExportable,
            authenticationRequired = info.isUserAuthenticationRequired,
            authenticationTypes = info.userAuthenticationType,
            authenticationValiditySeconds = info.userAuthenticationValidityDurationSeconds,
            hardwareAuthentication = info.isUserAuthenticationRequirementEnforcedBySecureHardware,
            onBodyReuse = info.isUserAuthenticationValidWhileOnBody,
        ))
    }

}

internal interface VaultBlobs {
    fun contains(): Boolean
    fun read(): ByteArray
    fun commitNew(record: ByteArray)
}

internal fun syncVaultDirectory(path: Path) {
    val descriptor = Os.open(path.toString(), OsConstants.O_RDONLY or OsConstants.O_NOFOLLOW, 0)
    try {
        if (!OsConstants.S_ISDIR(Os.fstat(descriptor).st_mode)) throw VaultFailure(VaultFailureCode.STORAGE)
        Os.fsync(descriptor)
    } finally { Os.close(descriptor) }
}

internal fun publishAndroidVaultRecord(source: Path, target: Path) {
    if (target != source.parent.resolve("vault.bin")) throw VaultFailure(VaultFailureCode.STORAGE)
    when (NativeBridge.publishVaultRecord(source.parent.toString().encodeToByteArray(), source.fileName.toString().encodeToByteArray())) {
        0 -> Unit
        1 -> throw java.nio.file.FileAlreadyExistsException(target.toString())
        2 -> throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        else -> throw VaultFailure(VaultFailureCode.STORAGE)
    }
}

/// Ciphertext only. Production uses the kernel's atomic no-replace publication.
internal class FileVaultBlobs(
    private val directory: Path,
    private val publish: (Path, Path) -> Unit,
    private val syncDirectory: (Path) -> Unit = { path ->
        FileChannel.open(path, READ).use { it.force(true) }
    },
) : VaultBlobs {
    private val record = directory.resolve("vault.bin")

    init {
        try {
            if (!Files.exists(directory, NOFOLLOW_LINKS)) Files.createDirectory(directory)
            if (!Files.isDirectory(directory, NOFOLLOW_LINKS)) throw VaultFailure(VaultFailureCode.STORAGE)
            // Flush the child directory's own name before allowing Keystore
            // creation. Retry this even if an earlier initialization left it.
            syncDirectory(directory.parent ?: throw VaultFailure(VaultFailureCode.STORAGE))
        } catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
    }

    override fun contains(): Boolean = try {
        Files.readAttributes(record, BasicFileAttributes::class.java, NOFOLLOW_LINKS)
        true
    } catch (_: java.nio.file.NoSuchFileException) { false }

    override fun read(): ByteArray {
        val attributes = Files.readAttributes(record, BasicFileAttributes::class.java, NOFOLLOW_LINKS)
        if (!attributes.isRegularFile || attributes.size() != VaultEnvelope.BYTES.toLong()) {
            throw VaultFailure(VaultFailureCode.CORRUPT)
        }
        val bytes = ByteArray(VaultEnvelope.BYTES)
        FileChannel.open(record, READ, NOFOLLOW_LINKS).use { channel ->
            val destination = ByteBuffer.wrap(bytes)
            while (destination.hasRemaining()) {
                if (channel.read(destination) <= 0) throw VaultFailure(VaultFailureCode.CORRUPT)
            }
            if (channel.read(ByteBuffer.allocate(1)) != -1) throw VaultFailure(VaultFailureCode.CORRUPT)
        }
        return bytes
    }

    override fun commitNew(record: ByteArray) {
        VaultEnvelope.parse(record).close()
        val temporary = Files.createTempFile(directory, ".vault-", ".tmp")
        try {
            FileChannel.open(temporary, WRITE, NOFOLLOW_LINKS).use { channel ->
                val source = ByteBuffer.wrap(record)
                while (source.hasRemaining()) channel.write(source)
                channel.force(true)
            }
            // An interrupted commit may leave a ciphertext temporary file. It
            // is never opened as a vault or used to repair a missing record.
            publish(temporary, this.record)
            syncDirectory(directory)
        } finally {
            Files.deleteIfExists(temporary)
        }
    }
}

internal class VaultEnvelope private constructor(
    val version: Int,
    val profile: AndroidVaultProfile,
    val iv: ByteArray,
    val ciphertext: ByteArray,
) : AutoCloseable {
    fun encode(): ByteArray =
        ByteBuffer.allocate(BYTES).put(MAGIC).putShort(version.toShort()).put(profile.tag).put(iv).put(ciphertext).array()

    override fun close() { iv.fill(0); ciphertext.fill(0) }

    companion object {
        const val HEADER_BYTES = 11
        const val PLAINTEXT_BYTES = 80
        const val BYTES = 8 + 2 + 1 + 12 + PLAINTEXT_BYTES + 16
        private val MAGIC = byteArrayOf(0x56, 0x5a, 0x41, 0x56, 0x4c, 0x54, 0x31, 0)
        // Version 2 authenticates the build network; version 1 had a fixed
        // historical domain that did not select the signing network.
        private const val LEGACY_VERSION = 1
        private const val BOUND_VERSION = 2

        private val legacyDomain =
            "com.chainapsis.seal/vault/bip39-english-24/testnet/0".encodeToByteArray()

        private fun domain(network: VaultNetwork) =
            "com.chainapsis.seal/vault/bip39-english-24/${network.label}/0".encodeToByteArray()

        fun aad(profile: AndroidVaultProfile, network: VaultNetwork): ByteArray {
            val domain = domain(network)
            return ByteBuffer.allocate(MAGIC.size + 4 + domain.size).put(MAGIC)
                .putShort(BOUND_VERSION.toShort()).put(profile.tag).put(network.wire).put(domain).array()
        }

        fun aad(form: AndroidVaultStorageForm): ByteArray = form.network?.let { aad(form.profile, it) }
            ?: ByteBuffer.allocate(MAGIC.size + 3 + legacyDomain.size).put(MAGIC)
                .putShort(LEGACY_VERSION.toShort()).put(form.profile.tag).put(legacyDomain).array()

        fun encrypted(profile: AndroidVaultProfile, iv: ByteArray, ciphertext: ByteArray): VaultEnvelope {
            if (iv.size != 12 || ciphertext.size != PLAINTEXT_BYTES + 16) {
                throw VaultFailure(VaultFailureCode.CORRUPT)
            }
            return VaultEnvelope(BOUND_VERSION, profile, iv.copyOf(), ciphertext.copyOf())
        }

        fun parse(bytes: ByteArray): VaultEnvelope {
            val envelope = parseAny(bytes)
            if (envelope.version != BOUND_VERSION) { envelope.close(); throw VaultFailure(VaultFailureCode.CORRUPT) }
            return envelope
        }

        fun parseAny(bytes: ByteArray): VaultEnvelope {
            if (bytes.size != BYTES) throw VaultFailure(VaultFailureCode.CORRUPT)
            val source = ByteBuffer.wrap(bytes)
            val (version, profile) = parseAnyHeader(bytes.copyOfRange(0, HEADER_BYTES))
            source.position(HEADER_BYTES)
            return VaultEnvelope(version, profile, ByteArray(12).also { source.get(it) },
                ByteArray(PLAINTEXT_BYTES + 16).also { source.get(it) })
        }

        fun parseHeader(bytes: ByteArray): AndroidVaultProfile {
            val (version, profile) = parseAnyHeader(bytes)
            if (version != BOUND_VERSION) throw VaultFailure(VaultFailureCode.CORRUPT)
            return profile
        }

        fun parseAnyHeader(bytes: ByteArray): Pair<Int, AndroidVaultProfile> {
            if (bytes.size != HEADER_BYTES) throw VaultFailure(VaultFailureCode.CORRUPT)
            val source = ByteBuffer.wrap(bytes)
            val marker = ByteArray(8).also { source.get(it) }
            val version = source.short.toInt()
            if (!marker.contentEquals(MAGIC) || version !in setOf(LEGACY_VERSION, BOUND_VERSION)) {
                throw VaultFailure(VaultFailureCode.CORRUPT)
            }
            return version to AndroidVaultProfile.fromTag(source.get())
        }
    }

    fun matches(form: AndroidVaultStorageForm): Boolean = version == form.version && profile == form.profile
}

internal interface VaultNativeAccess {
    fun confirm(token: ByteArray, answers: ByteArray): ByteArray
    fun validate(payload: ByteArray): Int
    fun networkStatus(payload: ByteArray): Int
    fun export(payload: ByteArray): ByteArray
    fun exportPairingContext(payload: ByteArray): ByteArray =
        NativeBridge.vaultExportPairingContext(payload)
    fun beginReviewScan(payload: ByteArray): ByteArray
    fun beginMultipleRecipientReviewScan(payload: ByteArray): ByteArray
    fun beginIndependentBatchReviewScan(payload: ByteArray): ByteArray
    fun validateAddressCandidate(address: ByteArray): Int
    fun verifyAddress(handle: ByteArray, payload: ByteArray, address: ByteArray): ByteArray
    fun revealPhrase(handle: ByteArray, payload: ByteArray): ByteArray
    fun spendReview(handle: ByteArray, payload: ByteBuffer): ByteArray
    fun spendFinish(lease: ByteArray, payload: ByteBuffer): ByteArray
    fun cancelHandle(handle: ByteArray): Int
    fun finish(lease: ByteArray, payload: ByteArray): ByteArray
}

private object DirectVaultNativeAccess : VaultNativeAccess {
    override fun confirm(token: ByteArray, answers: ByteArray) = NativeBridge.vaultConfirm(token, answers)
    override fun validate(payload: ByteArray) = NativeBridge.vaultValidate(payload)
    override fun networkStatus(payload: ByteArray) = NativeBridge.vaultNetworkStatus(payload)
    override fun export(payload: ByteArray) = NativeBridge.vaultExport(payload)
    override fun exportPairingContext(payload: ByteArray) =
        NativeBridge.vaultExportPairingContext(payload)
    override fun beginReviewScan(payload: ByteArray) = NativeBridge.vaultBeginReviewScan(payload)
    override fun beginMultipleRecipientReviewScan(payload: ByteArray) =
        NativeBridge.vaultBeginMultipleRecipientReviewScan(payload)
    override fun beginIndependentBatchReviewScan(payload: ByteArray) =
        NativeBridge.vaultBeginIndependentBatchReviewScan(payload)
    override fun validateAddressCandidate(address: ByteArray) = NativeBridge.validateAddressCandidate(address)
    override fun verifyAddress(handle: ByteArray, payload: ByteArray, address: ByteArray) = NativeBridge.verifyVaultAddress(handle, payload, address)
    override fun revealPhrase(handle: ByteArray, payload: ByteArray) = NativeBridge.revealVaultPhrase(handle, payload)
    override fun spendReview(handle: ByteArray, payload: ByteBuffer) = NativeBridge.vaultSpendReview(handle, payload)
    override fun spendFinish(lease: ByteArray, payload: ByteBuffer) = NativeBridge.vaultSpendFinish(lease, payload)
    override fun cancelHandle(handle: ByteArray) = NativeBridge.cancelNativeHandle(handle)
    override fun finish(lease: ByteArray, payload: ByteArray) = NativeBridge.finishNativeOperation(lease, payload)
}

/// Native UI only. The adapter has no plaintext getter or generic key-access callback.
internal class AndroidVaultStore(
    private val keys: VaultKeys,
    private val blobs: VaultBlobs,
    private val native: VaultNativeAccess,
    private val expectations: VaultExpectations,
    private val storageOwner: AndroidVaultStorageGate.Owner,
    private val network: VaultNetwork,
) {
    private fun requireProfile(profile: AndroidVaultProfile, key: VaultWrappingKey) {
        if (!AndroidVaultPolicy.accepts(profile, key.observation)) {
            throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        }
    }

    fun prepareCreation(profile: AndroidVaultProfile): Creation = guarded {
        val use = storageOwner.acquireUse()
        try {
            synchronized(CREATION_LOCK) {
                if (expectations.read() != null || keys.contains() || blobs.contains()) throw VaultFailure(VaultFailureCode.ALREADY_EXISTS)
                val key = keys.generate(profile)
                try {
                    requireProfile(profile, key)
                    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                    cipher.init(Cipher.ENCRYPT_MODE, key.key)
                    cipher.updateAAD(VaultEnvelope.aad(profile, network))
                    Creation(profile, key, cipher, use)
                } catch (failure: Exception) {
                    try { cleanupCreated(key) } catch (cleanup: Exception) { use.block(); throw cleanup }
                    throw failure
                }
            }
        } catch (failure: Exception) { use.close(); throw failure }
    }

    inner class Creation internal constructor(
        private val profile: AndroidVaultProfile,
        private val key: VaultWrappingKey,
        val cipher: Cipher,
        private val use: AndroidVaultStorageGate.Use,
    ) : AutoCloseable {
        private val consumed = AtomicBoolean(false)

        @Synchronized fun confirmAndPersist(
            authenticated: Cipher?, token: ByteArray, answers: ByteArray,
            lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket,
        ) = guarded {
            var claimed = false
            try {
                claimed = consumed.compareAndSet(false, true)
                if (!claimed) throw VaultFailure(VaultFailureCode.CANCELLED)
                if (authenticated !== cipher) throw VaultFailure(VaultFailureCode.DENIED)
                lifetime.requireActive(ticket)
                val payload = nativePayload(native.confirm(token, answers), VaultEnvelope.PLAINTEXT_BYTES)
                try {
                    lifetime.requireActive(ticket)
                    if (native.validate(payload) != 0 || native.networkStatus(payload) != 0) throw VaultFailure(VaultFailureCode.CORRUPT)
                    val encrypted = cipher.doFinal(payload)
                    try {
                        VaultEnvelope.encrypted(profile, cipher.iv, encrypted).use { envelope ->
                            val record = envelope.encode()
                            try {
                                lifetime.commit(ticket) {
                                    synchronized(CREATION_LOCK) {
                                        // Preserve the committed record/key if the expectation write fails.
                                        blobs.commitNew(record)
                                        expectations.commitNew(profile)
                                    }
                                }
                            } finally { record.fill(0) }
                        }
                    } finally { encrypted.fill(0) }
                } finally { payload.fill(0) }
            } finally {
                answers.fill(0)
                if (claimed) try {
                    synchronized(CREATION_LOCK) { cleanupCreated(key) }
                } catch (failure: Exception) { use.block(); throw failure }
                finally { use.close() }
            }
        }

        @Synchronized override fun close() {
            if (consumed.compareAndSet(false, true)) try {
                synchronized(CREATION_LOCK) { cleanupCreated(key) }
            } catch (failure: Exception) { use.block(); throw failure }
            finally { use.close() }
        }
    }

    internal enum class ReadPurpose {
        ACCOUNT_EXPORT,
        PAIRING_CONTEXT_EXPORT,
        REVIEW_SCAN,
        MULTIPLE_RECIPIENT_REVIEW_SCAN,
        INDEPENDENT_BATCH_REVIEW_SCAN,
        SHARED_SPEND_REVIEW,
        SHARED_SPEND_SIGN,
        SIGN,
        ADDRESS_VERIFY,
        PHRASE_REVEAL,
    }

    fun prepareAccountExport(): Read = prepareRead(ReadPurpose.ACCOUNT_EXPORT)

    fun preparePairingContextExport(): Read = prepareRead(ReadPurpose.PAIRING_CONTEXT_EXPORT)

    fun prepareReviewScan(): Read = prepareRead(ReadPurpose.REVIEW_SCAN)

    fun prepareMultipleRecipientReviewScan(): Read =
        prepareRead(ReadPurpose.MULTIPLE_RECIPIENT_REVIEW_SCAN)

    fun prepareIndependentBatchReviewScan(): Read =
        prepareRead(ReadPurpose.INDEPENDENT_BATCH_REVIEW_SCAN)

    fun preparePhraseReveal(handle: ByteArray): Read {
        if (handle.size != 32 || handle.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
        return prepareRead(ReadPurpose.PHRASE_REVEAL, phraseHandle = handle)
    }

    fun prepareAddressVerification(handle: ByteArray, address: ByteArray): Read {
        if (handle.size != 32 || handle.all { it == 0.toByte() } || address.size !in 1..128 ||
            address.any { it < 0 } || native.validateAddressCandidate(address) != 0) throw VaultFailure(VaultFailureCode.NATIVE)
        return prepareRead(ReadPurpose.ADDRESS_VERIFY, addressHandle = handle, address = address)
    }

    fun prepareSigning(lease: ByteArray): Read {
        if (lease.size != 32) throw VaultFailure(VaultFailureCode.NATIVE)
        return prepareRead(ReadPurpose.SIGN, lease)
    }

    fun prepareSharedSpendReview(handle: ByteArray): Read {
        if (handle.size != 32 || handle.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
        return prepareRead(ReadPurpose.SHARED_SPEND_REVIEW, handle)
    }

    fun prepareSharedSpendSigning(lease: ByteArray): Read {
        if (lease.size != 32 || lease.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
        return prepareRead(ReadPurpose.SHARED_SPEND_SIGN, lease)
    }

    private fun prepareRead(purpose: ReadPurpose, lease: ByteArray? = null,
        addressHandle: ByteArray? = null, address: ByteArray? = null, phraseHandle: ByteArray? = null): Read = custodyGuarded {
        val use = storageOwner.acquireUse()
        try {
            synchronized(CREATION_LOCK) {
                val form = if (purpose == ReadPurpose.PHRASE_REVEAL) {
                    expectations.readForm() ?: throw VaultFailure(VaultFailureCode.MISSING)
                } else {
                    val expected = expectations.read() ?: throw VaultFailure(VaultFailureCode.MISSING)
                    AndroidVaultStorageForm.bound(expected, network)
                }
                if (!blobs.contains() || !keys.contains()) throw VaultFailure(VaultFailureCode.MISSING)
                if (!keys.containsExactly(form)) throw VaultFailure(VaultFailureCode.CORRUPT)
                val encoded = blobs.read()
                val envelope = try {
                    if (purpose == ReadPurpose.PHRASE_REVEAL) VaultEnvelope.parseAny(encoded)
                    else VaultEnvelope.parse(encoded)
                } finally { encoded.fill(0) }
                try {
                    if (!envelope.matches(form)) throw VaultFailure(VaultFailureCode.CORRUPT)
                    val key = keys.load(form)
                    requireProfile(envelope.profile, key)
                    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                    cipher.init(Cipher.DECRYPT_MODE, key.key, GCMParameterSpec(128, envelope.iv))
                    cipher.updateAAD(VaultEnvelope.aad(form))
                    Read(cipher, envelope, form, purpose, lease?.copyOf(), addressHandle?.copyOf(), address?.copyOf(), phraseHandle?.copyOf(), use)
                } catch (failure: Exception) { envelope.close(); throw failure }
            }
        } catch (failure: Exception) { use.close(); throw failure }
    }

    inner class Read internal constructor(
        val cipher: Cipher,
        private val envelope: VaultEnvelope,
        private val form: AndroidVaultStorageForm,
        private val purpose: ReadPurpose,
        private val lease: ByteArray?,
        private val addressHandle: ByteArray?,
        private val address: ByteArray?,
        private val phraseHandle: ByteArray?,
        private val use: AndroidVaultStorageGate.Use,
    ) : AutoCloseable {
        private val consumed = AtomicBoolean(false)
        private var adoptedScan: ByteArray? = null
        private var scanCleanupUncertain = false

        @Synchronized fun finish(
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
                val payload = try { cipher.doFinal(envelope.ciphertext) }
                    catch (_: javax.crypto.AEADBadTagException) { throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT) }
                try {
                    lifetime.requireActive(ticket)
                    if (payload.size != VaultEnvelope.PLAINTEXT_BYTES) throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
                    when (native.validate(payload)) {
                        0 -> Unit
                        1 -> throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
                        else -> throw VaultFailure(VaultFailureCode.NATIVE)
                    }
                    // Integrity passed: a valid record for another network is
                    // typed before any purpose primitive. Phrase viewing alone
                    // is network-neutral.
                    if (purpose != ReadPurpose.PHRASE_REVEAL) when (native.networkStatus(payload)) {
                        0 -> Unit
                        11, 12 -> throw VaultFailure(VaultFailureCode.NETWORK_MISMATCH)
                        1 -> throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
                        else -> throw VaultFailure(VaultFailureCode.NATIVE)
                    }
                    lifetime.requireActive(ticket)
                    val result = when (purpose) {
                        ReadPurpose.ACCOUNT_EXPORT -> nativePayload(native.export(payload))
                        ReadPurpose.PAIRING_CONTEXT_EXPORT ->
                            nativePayload(native.exportPairingContext(payload))
                        ReadPurpose.REVIEW_SCAN,
                        ReadPurpose.MULTIPLE_RECIPIENT_REVIEW_SCAN,
                        ReadPurpose.INDEPENDENT_BATCH_REVIEW_SCAN -> beginScan(payload, purpose)
                        ReadPurpose.SIGN -> nativePayload(native.finish(lease!!, payload), maximumSize = 1536)
                        ReadPurpose.SHARED_SPEND_REVIEW -> directSpendPayload(payload) {
                            nativePayload(native.spendReview(lease!!, it), maximumSize = 128 * 1024 + 224)
                        }
                        ReadPurpose.SHARED_SPEND_SIGN -> directSpendPayload(payload) {
                            nativePayload(
                                native.spendFinish(lease!!, it),
                                maximumSize = MAX_SHARED_SPEND_RESPONSE_BYTES,
                            )
                        }
                        ReadPurpose.ADDRESS_VERIFY -> {
                            val packet = native.verifyAddress(addressHandle!!, payload, address!!)
                            try { VaultAddressVerification.validate(packet, address); packet }
                            catch (failure: Exception) { packet.fill(0); throw failure }
                        }
                        ReadPurpose.PHRASE_REVEAL -> {
                            val packet = native.revealPhrase(phraseHandle!!, payload)
                            try { AndroidPhraseWords.validate(packet); packet }
                            catch (failure: Exception) { packet.fill(0); throw failure }
                        }
                    }
                    if (!lifetime.isActive(ticket)) {
                        result.fill(0)
                        lifetime.requireActive(ticket)
                    }
                    result
                } finally { payload.fill(0) }
            } finally { envelope.close(); lease?.fill(0); addressHandle?.fill(0); address?.fill(0); phraseHandle?.fill(0) }
        }

        @Synchronized private fun beginScan(payload: ByteArray, purpose: ReadPurpose): ByteArray {
            // A failed JNI delivery can hide whether adoption occurred. Without
            // an exact handle, fail closed rather than reset another owner.
            scanCleanupUncertain = true
            val packet = when (purpose) {
                ReadPurpose.REVIEW_SCAN -> native.beginReviewScan(payload)
                ReadPurpose.MULTIPLE_RECIPIENT_REVIEW_SCAN -> native.beginMultipleRecipientReviewScan(payload)
                ReadPurpose.INDEPENDENT_BATCH_REVIEW_SCAN -> native.beginIndependentBatchReviewScan(payload)
                else -> throw VaultFailure(VaultFailureCode.NATIVE)
            }
            val result: ByteArray
            try {
                if (packet.size != 36) throw VaultFailure(VaultFailureCode.STORAGE)
                val status = ByteBuffer.wrap(packet).int
                if (status !in setOf(0, 1, 4, 9, 11, 12)) throw VaultFailure(VaultFailureCode.STORAGE)
                if (status != 0 && packet.asSequence().drop(4).all { it == 0.toByte() }) {
                    scanCleanupUncertain = false
                }
                result = nativePayload(packet, 32)
            } finally { packet.fill(0) }
            if (result.all { it == 0.toByte() }) {
                result.fill(0)
                throw VaultFailure(VaultFailureCode.STORAGE)
            }
            adoptedScan = result.copyOf()
            scanCleanupUncertain = false
            return result
        }

        private fun directSpendPayload(payload: ByteArray, body: (ByteBuffer) -> ByteArray): ByteArray {
            val direct = ByteBuffer.allocateDirect(VaultEnvelope.PLAINTEXT_BYTES)
            direct.put(payload).flip()
            return try { body(direct) }
            finally {
                direct.clear()
                repeat(direct.capacity()) { direct.put(0) }
                direct.clear()
            }
        }

        // The native receiver must already own this exact handle and its
        // original deadline. This moves ownership; it grants no signing lease.
        @Synchronized fun transferReviewScan(expected: ByteArray) {
            val handle = adoptedScan
            if (purpose !in setOf(
                    ReadPurpose.REVIEW_SCAN,
                    ReadPurpose.MULTIPLE_RECIPIENT_REVIEW_SCAN,
                    ReadPurpose.INDEPENDENT_BATCH_REVIEW_SCAN,
                ) ||
                !consumed.get() || scanCleanupUncertain ||
                handle == null || !handle.contentEquals(expected)) throw VaultFailure(VaultFailureCode.NATIVE)
            adoptedScan = null
            handle.fill(0)
        }

        @Synchronized override fun close() {
            try {
                if (consumed.compareAndSet(false, true)) { envelope.close(); lease?.fill(0); addressHandle?.fill(0); address?.fill(0); phraseHandle?.fill(0) }
                adoptedScan?.let { handle ->
                    val status = try { native.cancelHandle(handle) }
                        catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
                    if (status !in setOf(0, 2, 5)) throw VaultFailure(VaultFailureCode.STORAGE)
                    adoptedScan = null
                    handle.fill(0)
                }
                if (scanCleanupUncertain) throw VaultFailure(VaultFailureCode.STORAGE)
            } catch (failure: Exception) { use.block(); throw failure }
            finally { use.close() }
        }
    }

    private fun cleanupCreated(key: VaultWrappingKey) {
        // If storage inspection fails, preserve the key: commit may already have
        // published the record before an fsync error or process interruption.
        val published = try { blobs.contains() }
            catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
        if (published) return
        try {
            keys.deleteCreated(key)
            if (keys.contains()) throw VaultFailure(VaultFailureCode.STORAGE)
        } catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
    }

    companion object {
        private val CREATION_LOCK = Any()

        fun removalForApp(context: Context): AndroidVaultRemoval {
            val directory = context.applicationContext.noBackupFilesDir.toPath().resolve("vault-v1")
            return AndroidVaultRemoval(AndroidVaultStorageGate.process, SystemVaultKeys(VaultNetwork.selected())) {
                NativeVaultRemovalFiles.open(directory)
            }
        }

        fun inventoryForApp(context: Context): AndroidVaultInventory = try {
            // Do not instantiate FileVaultBlobs here: its creation path prepares
            // directories durably before key generation. Inventory is read-only.
            val path = context.noBackupFilesDir.toPath().resolve("vault-v1/vault.bin")
            val network = VaultNetwork.selected()
            AndroidVaultStorageGate.process.acquireObservation().use { synchronized(CREATION_LOCK) {
                inspectVaultInventory(SystemVaultKeys(network), FileVaultExpectations(path.parent, network), {
                    try { Files.readAttributes(path, BasicFileAttributes::class.java, NOFOLLOW_LINKS); true }
                    catch (_: java.nio.file.NoSuchFileException) { false }
                }, { inspectAndroidVaultHeader(path) })
            } }
        } catch (_: Exception) { AndroidVaultInventory(VaultInventoryState.UNAVAILABLE) }

        fun forApp(context: Context, owner: AndroidVaultStorageGate.Owner): AndroidVaultStore = guarded {
            val network = VaultNetwork.selected()
            AndroidVaultStore(
                SystemVaultKeys(network),
                FileVaultBlobs(context.noBackupFilesDir.toPath().resolve("vault-v1"), ::publishAndroidVaultRecord, ::syncVaultDirectory),
                DirectVaultNativeAccess,
                FileVaultExpectations(context.noBackupFilesDir.toPath().resolve("vault-v1"), network),
                owner,
                network,
            )
        }

        private fun nativePayload(packet: ByteArray, exactSize: Int? = null, maximumSize: Int = 70 * 1024): ByteArray {
            try {
                if (packet.size < 4 || packet.size > 4 + maximumSize) throw VaultFailure(VaultFailureCode.NATIVE)
                when (ByteBuffer.wrap(packet).int) {
                    0 -> Unit
                    1 -> throw VaultFailure(VaultFailureCode.NATIVE)
                    5 -> throw VaultFailure(VaultFailureCode.EXPIRED)
                    11, 12 -> throw VaultFailure(VaultFailureCode.NETWORK_MISMATCH)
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

        private fun <T> guarded(body: () -> T): T = try { body() }
            catch (failure: Exception) { throw VaultFailure(failureCode(failure)) }

        // Only the fixed protected storage boundary can classify custody faults.
        // Operation output and untrusted request errors never enter this helper.
        private fun <T> custodyGuarded(body: () -> T): T = try { guarded(body) }
            catch (failure: VaultFailure) { throw VaultFailure(when (failure.code) {
                VaultFailureCode.MISSING -> VaultFailureCode.CUSTODY_MISSING
                VaultFailureCode.CORRUPT -> VaultFailureCode.CUSTODY_CORRUPT
                else -> failure.code
            }) }
    }
}
