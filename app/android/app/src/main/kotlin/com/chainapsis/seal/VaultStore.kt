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
private const val MAX_TRANSPARENT_OPERATION_RESPONSE_BYTES = 8 * 1024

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

/// Only the fixed canonical Mainnet alias participates in custody operations.
internal object VaultKeyAliases {
    const val bound = "vizor_offline_mainnet_custody_key"
    fun known(): List<String> = listOf(bound)
    fun forForm(form: AndroidVaultStorageForm): String {
        form.requireBoundTo(VaultNetwork.MAINNET)
        return bound
    }
}

private class SystemVaultKeys : VaultKeys, VaultRemovalKeys {
    private val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    private val ALIAS = VaultKeyAliases.bound

    override fun contains(): Boolean = VaultKeyAliases.known().any(store::containsAlias)
    override fun containsExactly(form: AndroidVaultStorageForm): Boolean =
        VaultKeyAliases.known().filter(store::containsAlias) == listOf(VaultKeyAliases.forForm(form))

    // Explicit removal retires only current app-owned network aliases.
    override fun deleteFixed() { val fresh = freshStore(); VaultKeyAliases.known().forEach(fresh::deleteEntry) }
    override fun requireAbsent() {
        val fresh = freshStore()
        if (VaultKeyAliases.known().any(fresh::containsAlias)) throw VaultFailure(VaultFailureCode.STORAGE)
    }
    private fun freshStore() = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }

    override fun generate(profile: AndroidVaultProfile): VaultWrappingKey {
        if (Build.VERSION.SDK_INT < 31) throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        if (contains()) throw VaultFailure(VaultFailureCode.ALREADY_EXISTS)
        val spec = KeyGenParameterSpec.Builder(
            ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setKeySize(256)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setRandomizedEncryptionRequired(true)
            .setUserAuthenticationRequired(true)
            .setUserAuthenticationParameters(0, KeyProperties.AUTH_DEVICE_CREDENTIAL)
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

    override fun load(): VaultWrappingKey = load(AndroidVaultStorageForm.bound(AndroidVaultProfile.TEE, VaultNetwork.MAINNET))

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
    fun commitOwned(record: ByteArray, transactionId: ByteArray) = commitNew(record)
    fun deleteOwnedTemporary(transactionId: ByteArray) = Unit
    fun reconcileOwnedTemporary(record: ByteArray, transactionId: ByteArray) = Unit
}

private fun ByteArray.hex(): String = joinToString("") { "%02x".format(it) }

internal data class VaultTemporaryAttributes(
    val regular: Boolean,
    val size: Long,
    val uid: Int,
    val links: Long,
    val mode: Int,
)

internal data class VaultTemporaryIdentity(val device: Long, val inode: Long)
internal data class VaultTemporaryInspection(val bytes: ByteArray, val identity: VaultTemporaryIdentity)

internal fun validateVaultTemporaryAttributes(
    attributes: VaultTemporaryAttributes,
    expectedSize: Int,
    currentUid: Int,
) {
    validateVaultTemporaryAttributesAtMost(attributes, expectedSize, currentUid)
    if (attributes.size != expectedSize.toLong()) throw VaultFailure(VaultFailureCode.STORAGE)
}

internal fun validateVaultTemporaryAttributesAtMost(
    attributes: VaultTemporaryAttributes,
    maximumSize: Int,
    currentUid: Int,
) {
    if (!attributes.regular || attributes.size < 0 || attributes.size > maximumSize.toLong() ||
        attributes.uid != currentUid ||
        attributes.links != 1L || attributes.mode and 0x3F != 0) {
        throw VaultFailure(VaultFailureCode.STORAGE)
    }
}

private fun inspectAndroidVaultTemporaryAtMost(path: Path, maximumSize: Int): VaultTemporaryInspection {
    val descriptor = try {
        Os.open(path.toString(), OsConstants.O_RDONLY or OsConstants.O_NOFOLLOW or OsConstants.O_NONBLOCK, 0)
    } catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
    var bytes: ByteArray? = null
    try {
        val stat = Os.fstat(descriptor)
        validateVaultTemporaryAttributesAtMost(VaultTemporaryAttributes(
            OsConstants.S_ISREG(stat.st_mode), stat.st_size, stat.st_uid, stat.st_nlink, stat.st_mode,
        ), maximumSize, Os.getuid())
        val contents = ByteArray(stat.st_size.toInt())
        bytes = contents
        if (Os.pread(descriptor, contents, 0, contents.size, 0L) != contents.size ||
            Os.pread(descriptor, ByteArray(1), 0, 1, contents.size.toLong()) != 0) {
            contents.fill(0)
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        val named = Os.lstat(path.toString())
        if (named.st_dev != stat.st_dev || named.st_ino != stat.st_ino) {
            contents.fill(0)
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        return VaultTemporaryInspection(contents, VaultTemporaryIdentity(stat.st_dev, stat.st_ino))
    } catch (_: Exception) {
        bytes?.fill(0)
        throw VaultFailure(VaultFailureCode.STORAGE)
    }
    finally {
        try { Os.close(descriptor) }
        catch (_: Exception) {
            bytes?.fill(0)
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
    }
}

internal fun inspectAndroidVaultTemporary(path: Path, expectedSize: Int): VaultTemporaryInspection =
    inspectAndroidVaultTemporaryAtMost(path, expectedSize).also {
        if (it.bytes.size != expectedSize) {
            it.bytes.fill(0)
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
    }

internal fun inspectIncompleteAndroidVaultTemporary(path: Path, maximumSize: Int): VaultTemporaryInspection =
    inspectAndroidVaultTemporaryAtMost(path, maximumSize)

internal fun requireCurrentAndroidVaultTemporary(path: Path, inspection: VaultTemporaryInspection) {
    val named = try { Os.lstat(path.toString()) }
    catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
    if (named.st_dev != inspection.identity.device || named.st_ino != inspection.identity.inode) {
        throw VaultFailure(VaultFailureCode.STORAGE)
    }
}

internal fun restrictAndroidVaultTemporary(path: Path) {
    try { Os.chmod(path.toString(), 0x180) }
    catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
}

internal fun syncVaultDirectory(path: Path) {
    val descriptor = Os.open(path.toString(), OsConstants.O_RDONLY or OsConstants.O_NOFOLLOW, 0)
    try {
        if (!OsConstants.S_ISDIR(Os.fstat(descriptor).st_mode)) throw VaultFailure(VaultFailureCode.STORAGE)
        Os.fsync(descriptor)
    } finally { Os.close(descriptor) }
}

internal enum class AndroidVaultPublishTarget(val wire: Int, val fileName: String) {
    RECORD(1, "vault.bin"), EXPECTATION(2, "vault.expected"), PENDING_CREATION(3, "vault.creation.pending"),
}

internal fun publishAndroidVaultFile(source: Path, target: Path) {
    val kind = AndroidVaultPublishTarget.entries.singleOrNull {
        target == source.parent.resolve(it.fileName)
    } ?: throw VaultFailure(VaultFailureCode.STORAGE)
    when (NativeBridge.publishVaultFile(
        source.parent.toString().encodeToByteArray(), source.fileName.toString().encodeToByteArray(), kind.wire,
    )) {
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
    private val inspectTemporary: (Path, Int) -> VaultTemporaryInspection = ::inspectAndroidVaultTemporary,
    private val requireCurrentTemporary: (Path, VaultTemporaryInspection) -> Unit = ::requireCurrentAndroidVaultTemporary,
    private val restrictTemporary: (Path) -> Unit = ::restrictAndroidVaultTemporary,
    private val inspectIncompleteTemporary: (Path, Int) -> VaultTemporaryInspection = ::inspectIncompleteAndroidVaultTemporary,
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
        commit(record, null)
    }

    override fun commitOwned(record: ByteArray, transactionId: ByteArray) {
        commit(record, transactionId)
    }

    private fun commit(record: ByteArray, transactionId: ByteArray?) {
        VaultEnvelope.parse(record).close()
        val temporary = transactionId?.let {
            require(it.size == VaultPendingCreation.TRANSACTION_ID_BYTES)
            directory.resolve(".vault-${it.hex()}.tmp")
        } ?: Files.createTempFile(directory, ".vault-", ".tmp")
        var inspection: VaultTemporaryInspection? = null
        fun inspectExact(): VaultTemporaryInspection {
            val checked = inspectTemporary(temporary, VaultEnvelope.BYTES)
            try { if (!checked.bytes.contentEquals(record)) throw VaultFailure(VaultFailureCode.STORAGE) }
            finally { checked.bytes.fill(0) }
            return checked
        }
        try {
            if (transactionId != null && Files.exists(temporary, NOFOLLOW_LINKS)) {
                inspection = inspectExact()
            } else {
                val channel = if (transactionId == null) FileChannel.open(temporary, WRITE, NOFOLLOW_LINKS)
                    else FileChannel.open(temporary, WRITE, java.nio.file.StandardOpenOption.CREATE_NEW, NOFOLLOW_LINKS)
                channel.use {
                    if (transactionId != null) restrictTemporary(temporary)
                    val source = ByteBuffer.wrap(record)
                    while (source.hasRemaining()) it.write(source)
                    it.force(true)
                }
                if (transactionId != null) {
                    inspection = inspectExact()
                }
            }
            // Only the deterministic temporary named by the durable journal
            // may be resumed. Unowned random or mismatched files are ignored.
            inspection?.let { requireCurrentTemporary(temporary, it) }
            publish(temporary, this.record)
            syncDirectory(directory)
            val persisted = read()
            try { if (!persisted.contentEquals(record)) throw VaultFailure(VaultFailureCode.STORAGE) }
            finally { persisted.fill(0) }
        } finally { inspection?.bytes?.fill(0) }
    }

    override fun deleteOwnedTemporary(transactionId: ByteArray) {
        if (transactionId.size != VaultPendingCreation.TRANSACTION_ID_BYTES) {
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        val temporary = directory.resolve(".vault-${transactionId.hex()}.tmp")
        if (Files.exists(temporary, NOFOLLOW_LINKS)) throw VaultFailure(VaultFailureCode.STORAGE)
    }

    override fun reconcileOwnedTemporary(record: ByteArray, transactionId: ByteArray) {
        VaultEnvelope.parse(record).close()
        if (transactionId.size != VaultPendingCreation.TRANSACTION_ID_BYTES) {
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        val temporary = directory.resolve(".vault-${transactionId.hex()}.tmp")
        if (!Files.exists(temporary, NOFOLLOW_LINKS)) return
        val inspection = inspectIncompleteTemporary(temporary, VaultEnvelope.BYTES)
        try {
            if (inspection.bytes.size == record.size && inspection.bytes.contentEquals(record)) return
            // The caller has already validated the exact AUTHORIZED journal and
            // fixed target absence under the exclusive process writer. Within
            // that boundary this exact random transaction name is the unfinished
            // write; direct commitOwned never receives this repair authority.
            requireCurrentTemporary(temporary, inspection)
            Files.delete(temporary)
            syncDirectory(directory)
            if (Files.exists(temporary, NOFOLLOW_LINKS)) throw VaultFailure(VaultFailureCode.STORAGE)
        } catch (failure: VaultFailure) { throw failure }
        catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
        finally { inspection.bytes.fill(0) }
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
        // Keep the current network-authenticated envelope bytes unchanged.
        private const val BOUND_VERSION = 2

        private fun domain(network: VaultNetwork) =
            "com.chainapsis.seal/vault/bip39-english-24/${network.label}/0".encodeToByteArray()

        fun aad(profile: AndroidVaultProfile, network: VaultNetwork): ByteArray {
            val domain = domain(network)
            return ByteBuffer.allocate(MAGIC.size + 4 + domain.size).put(MAGIC)
                .putShort(BOUND_VERSION.toShort()).put(profile.tag).put(network.wire).put(domain).array()
        }

        fun aad(form: AndroidVaultStorageForm): ByteArray = aad(form.profile, form.network)

        fun encrypted(profile: AndroidVaultProfile, iv: ByteArray, ciphertext: ByteArray): VaultEnvelope {
            if (iv.size != 12 || ciphertext.size != PLAINTEXT_BYTES + 16) {
                throw VaultFailure(VaultFailureCode.CORRUPT)
            }
            return VaultEnvelope(BOUND_VERSION, profile, iv.copyOf(), ciphertext.copyOf())
        }

        fun parse(bytes: ByteArray): VaultEnvelope {
            if (bytes.size != BYTES) throw VaultFailure(VaultFailureCode.CORRUPT)
            val source = ByteBuffer.wrap(bytes)
            val (version, profile) = parseRecordHeader(bytes.copyOfRange(0, HEADER_BYTES))
            source.position(HEADER_BYTES)
            return VaultEnvelope(version, profile, ByteArray(12).also { source.get(it) },
                ByteArray(PLAINTEXT_BYTES + 16).also { source.get(it) })
        }

        fun parseHeader(bytes: ByteArray): AndroidVaultProfile {
            val (version, profile) = parseRecordHeader(bytes)
            if (version != BOUND_VERSION) throw VaultFailure(VaultFailureCode.CORRUPT)
            return profile
        }

        fun parseRecordHeader(bytes: ByteArray): Pair<Int, AndroidVaultProfile> {
            if (bytes.size != HEADER_BYTES) throw VaultFailure(VaultFailureCode.CORRUPT)
            val source = ByteBuffer.wrap(bytes)
            val marker = ByteArray(8).also { source.get(it) }
            val version = source.short.toInt()
            if (!marker.contentEquals(MAGIC) || version != BOUND_VERSION) {
                throw VaultFailure(VaultFailureCode.CORRUPT)
            }
            return version to AndroidVaultProfile.fromTag(source.get())
        }
    }

    fun matches(form: AndroidVaultStorageForm): Boolean = version == form.version && profile == form.profile
}

internal interface VaultNativeAccess {
    fun confirm(token: ByteArray, answers: ByteArray): ByteArray
    fun completeRestore(token: ByteArray): ByteArray
    fun validate(payload: ByteArray): Int
    fun networkStatus(payload: ByteArray): Int
    fun beginReviewScan(): ByteArray
    fun beginMultipleRecipientReviewScan(): ByteArray
    fun beginIndependentBatchReviewScan(): ByteArray
    fun classifyAddressCandidate(address: ByteArray): ByteArray
    fun verifyAddress(handle: ByteArray, address: ByteArray): ByteArray
    fun revealPhrase(handle: ByteArray, payload: ByteArray): ByteArray
    fun spendReview(handle: ByteArray): ByteArray
    fun spendFinish(lease: ByteArray, payload: ByteBuffer): ByteArray
    fun roundFinish(lease: ByteArray, terminal: ByteArray, payload: ByteBuffer): ByteArray =
        throw VaultFailure(VaultFailureCode.NATIVE)
    fun roundConceal(requestRetire: ByteArray): Int = throw VaultFailure(VaultFailureCode.NATIVE)
    fun roundTerminate(terminal: ByteArray): Int = throw VaultFailure(VaultFailureCode.NATIVE)
    fun roundRollback(lease: ByteArray): ByteArray = throw VaultFailure(VaultFailureCode.NATIVE)
    fun linkedTexReview(handle: ByteArray): ByteArray
    fun linkedTexFinish(lease: ByteArray, payload: ByteBuffer): ByteArray
    fun transparentOperationReview(handle: ByteArray): ByteArray
    fun transparentOperationFinish(lease: ByteArray, payload: ByteBuffer): ByteArray
    fun networkPrepare(token: ByteArray, payload: ByteArray): Int = throw VaultFailure(VaultFailureCode.NATIVE)
    fun viewingInstallBegin(): ByteArray
    fun viewingInstallPrepare(token: ByteArray, payload: ByteBuffer): Int
    fun viewingInstallCommit(token: ByteArray): Int
    fun viewingInstallCancel(token: ByteArray): Int
    fun viewingInvalidate(): Int
    fun viewingStatus(): Int
    fun passphrasePrepare(token: ByteArray, payload: ByteBuffer): Int =
        throw VaultFailure(VaultFailureCode.NATIVE)
    fun cancelHandle(handle: ByteArray): Int
    fun finish(lease: ByteArray, payload: ByteArray): ByteArray
}

internal object DirectVaultNativeAccess : VaultNativeAccess {
    override fun confirm(token: ByteArray, answers: ByteArray) = NativeBridge.vaultConfirm(token, answers)
    override fun completeRestore(token: ByteArray) = NativeBridge.vaultCompleteRestore(token)
    override fun validate(payload: ByteArray) = NativeBridge.vaultValidate(payload)
    override fun networkStatus(payload: ByteArray) = NativeBridge.vaultNetworkStatus(payload)
    override fun beginReviewScan() = NativeBridge.vaultBeginReviewScan()
    override fun beginMultipleRecipientReviewScan() = NativeBridge.vaultBeginMultipleRecipientReviewScan()
    override fun beginIndependentBatchReviewScan() = NativeBridge.vaultBeginIndependentBatchReviewScan()
    override fun classifyAddressCandidate(address: ByteArray) = NativeBridge.classifyAddressCandidate(address)
    override fun verifyAddress(handle: ByteArray, address: ByteArray) = NativeBridge.verifyVaultAddress(handle, address)
    override fun revealPhrase(handle: ByteArray, payload: ByteArray) = NativeBridge.revealVaultPhrase(handle, payload)
    override fun spendReview(handle: ByteArray) = NativeBridge.vaultSpendReview(handle)
    override fun spendFinish(lease: ByteArray, payload: ByteBuffer) = NativeBridge.vaultSpendFinish(lease, payload)
    override fun roundFinish(lease: ByteArray, terminal: ByteArray, payload: ByteBuffer) = NativeBridge.vaultRoundFinish(lease, terminal, payload)
    override fun roundConceal(requestRetire: ByteArray) = NativeBridge.roundConcealRequest(requestRetire)
    override fun roundTerminate(terminal: ByteArray) = NativeBridge.roundTerminalCancel(terminal)
    override fun roundRollback(lease: ByteArray) = NativeBridge.roundRollback(lease)
    override fun linkedTexReview(handle: ByteArray) = NativeBridge.vaultLinkedTexReview(handle)
    override fun linkedTexFinish(lease: ByteArray, payload: ByteBuffer) = NativeBridge.vaultLinkedTexFinish(lease, payload)
    override fun transparentOperationReview(handle: ByteArray) = NativeBridge.vaultTransparentOperationReview(handle)
    override fun transparentOperationFinish(lease: ByteArray, payload: ByteBuffer) =
        NativeBridge.vaultTransparentOperationFinish(lease, payload)
    override fun networkPrepare(token: ByteArray, payload: ByteArray) = NativeBridge.networkSwitchPrepare(token, payload)
    override fun viewingInstallBegin() = NativeBridge.viewingInstallBegin()
    override fun viewingInstallPrepare(token: ByteArray, payload: ByteBuffer) =
        NativeBridge.vaultViewingInstallPrepare(token, payload)
    override fun viewingInstallCommit(token: ByteArray) = NativeBridge.viewingInstallCommit(token)
    override fun viewingInstallCancel(token: ByteArray) = NativeBridge.viewingInstallCancel(token)
    override fun viewingInvalidate() = NativeBridge.viewingInvalidate()
    override fun viewingStatus() = NativeBridge.viewingStatus()
    override fun passphrasePrepare(token: ByteArray, payload: ByteBuffer) =
        NativeBridge.passphrasePrepare(token, payload)
    override fun cancelHandle(handle: ByteArray) = NativeBridge.cancelNativeHandle(handle)
    override fun finish(lease: ByteArray, payload: ByteArray) = NativeBridge.finishNativeOperation(lease, payload)
}

/** Reconcile only evidence owned by one exact durable creation transaction. */
internal fun reconcilePendingCreation(
    keys: VaultKeys,
    blobs: VaultBlobs,
    expectations: VaultExpectations,
    pendingCreations: VaultPendingCreations,
    network: VaultNetwork,
) {
    val pending = pendingCreations.read() ?: return
    val form = pending.form
    if (form.network != network) throw VaultFailure(VaultFailureCode.STORAGE)
    val marker = expectations.readForm()
    val hasBlob = blobs.contains()

    if (pending.state == VaultPendingCreationState.PREPARED) {
        // PREPARED has no authenticated payload, so it can only roll back an
        // otherwise-empty installation whose key is exactly the owned form.
        if (marker != null || hasBlob) throw VaultFailure(VaultFailureCode.STORAGE)
        // Classify every transaction-owned temporary before mutating the key.
        // A foreign or unsafe occupant must preserve all custody unchanged.
        expectations.requireOwnedTemporaryAbsent(pending.transactionId)
        blobs.deleteOwnedTemporary(pending.transactionId)
        pendingCreations.deleteOwnedTemporary(pending)
        if (keys.contains()) {
            if (!keys.containsExactly(form)) throw VaultFailure(VaultFailureCode.STORAGE)
            val key = keys.load(form)
            if (!AndroidVaultPolicy.accepts(form.profile, key.observation)) throw VaultFailure(VaultFailureCode.STORAGE)
            keys.deleteCreated(key)
            if (keys.contains()) throw VaultFailure(VaultFailureCode.STORAGE)
        }
        pendingCreations.deleteExact(pending)
        return
    }

    if (!keys.containsExactly(form)) throw VaultFailure(VaultFailureCode.STORAGE)
    val key = keys.load(form)
    if (!AndroidVaultPolicy.accepts(form.profile, key.observation)) throw VaultFailure(VaultFailureCode.STORAGE)
    val digest = VaultPendingCreationCodec.digest(pending.record)
    try {
        if (!digest.contentEquals(pending.recordDigest)) throw VaultFailure(VaultFailureCode.STORAGE)
    } finally { digest.fill(0) }

    if (hasBlob) {
        val existing = blobs.read()
        try { if (!existing.contentEquals(pending.record)) throw VaultFailure(VaultFailureCode.STORAGE) }
        finally { existing.fill(0) }
    } else {
        if (marker != null) throw VaultFailure(VaultFailureCode.STORAGE)
        blobs.reconcileOwnedTemporary(pending.record, pending.transactionId)
        blobs.commitOwned(pending.record, pending.transactionId)
    }

    when (marker) {
        null -> {
            expectations.reconcileOwnedTemporary(form.profile, pending.transactionId, pending.expectation)
            expectations.commitOwned(form.profile, pending.transactionId, pending.expectation)
        }
        form -> Unit
        else -> throw VaultFailure(VaultFailureCode.STORAGE)
    }
    if (expectations.readForm() != form) throw VaultFailure(VaultFailureCode.STORAGE)
    pendingCreations.deleteOwnedTemporary(pending)
    pendingCreations.deleteExact(pending)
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
        val cipher: Cipher,
        private val pending: VaultPendingCreation,
        private val use: AndroidVaultStorageGate.Use,
    ) : AutoCloseable {
        private val consumed = AtomicBoolean(false)

        @Synchronized fun confirmAndPersist(
            authenticated: Cipher?, token: ByteArray, answers: ByteArray,
            lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket,
            viewingToken: ByteArray? = null,
        ): ByteArray = persist(authenticated, answers, lifetime, ticket, viewingToken) {
            native.confirm(token, answers)
        }

        @Synchronized fun completeRestoreAndPersist(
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
                // Per-use Keystore data operations require the authentication
                // token for this exact initialized CryptoObject, including AAD.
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

        private fun <T> directPayload(payload: ByteArray, body: (ByteBuffer) -> T): T {
            val direct = ByteBuffer.allocateDirect(VaultEnvelope.PLAINTEXT_BYTES)
            direct.put(payload).flip()
            return try { body(direct) }
            finally {
                direct.clear()
                repeat(direct.capacity()) { direct.put(0) }
                direct.clear()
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
        SHARED_SPEND_SIGN,
        SIGNING_ROUND_SIGN,
        LINKED_TEX_SIGN,
        TRANSPARENT_OPERATION_SIGN,
        VIEWING_INSTALL,
        NETWORK_ENTRY,
        SIGN,
        PHRASE_REVEAL,
        PASSPHRASE_OPEN,
    }


    fun preparePhraseReveal(handle: ByteArray): Read {
        if (handle.size != 32 || handle.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
        return prepareRead(ReadPurpose.PHRASE_REVEAL, phraseHandle = handle)
    }

    fun prepareSigning(lease: ByteArray): Read {
        if (lease.size != 32) throw VaultFailure(VaultFailureCode.NATIVE)
        return prepareRead(ReadPurpose.SIGN, lease)
    }

    fun prepareSharedSpendSigning(lease: ByteArray): Read {
        if (lease.size != 32 || lease.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
        return prepareRead(ReadPurpose.SHARED_SPEND_SIGN, lease)
    }

    fun prepareRoundSigning(lease: ByteArray, terminal: ByteArray, onPublished: () -> Unit): Read {
        if (lease.size != 32 || lease.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
        if (terminal.size != 32 || terminal.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
        return prepareRead(ReadPurpose.SIGNING_ROUND_SIGN, lease, roundTerminal = terminal, roundPublished = onPublished)
    }

    fun prepareLinkedTexSigning(lease: ByteArray): Read {
        if (lease.size != 32 || lease.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
        return prepareRead(ReadPurpose.LINKED_TEX_SIGN, lease)
    }

    fun prepareTransparentOperationSigning(lease: ByteArray): Read {
        if (lease.size != 32 || lease.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
        return prepareRead(ReadPurpose.TRANSPARENT_OPERATION_SIGN, lease)
    }

    fun prepareNetworkEntry(token: ByteArray): Read {
        if (token.size != 32 || token.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
        return prepareRead(ReadPurpose.NETWORK_ENTRY, token)
    }

    fun prepareViewingInstall(token: ByteArray): Read {
        if (token.size != 32 || token.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
        return prepareRead(ReadPurpose.VIEWING_INSTALL, token)
    }

    fun preparePassphraseOpen(token: ByteArray): Read {
        if (token.size != 32 || token.all { it == 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
        return prepareRead(ReadPurpose.PASSPHRASE_OPEN, token)
    }

    private fun prepareRead(purpose: ReadPurpose, lease: ByteArray? = null,
        addressHandle: ByteArray? = null, address: ByteArray? = null, phraseHandle: ByteArray? = null,
        roundTerminal: ByteArray? = null, roundPublished: (() -> Unit)? = null): Read = custodyGuarded {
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
                    Read(cipher, envelope, form, purpose, lease?.copyOf(), addressHandle?.copyOf(), address?.copyOf(), phraseHandle?.copyOf(), use, roundTerminal?.copyOf(), roundPublished)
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
        private val roundTerminal: ByteArray? = null,
        private val roundPublished: (() -> Unit)? = null,
    ) : AutoCloseable {
        private val consumed = AtomicBoolean(false)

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
                // Keep the authenticated operation and original envelope AAD;
                // never reinitialize or replace the Cipher after authentication.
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
                        ReadPurpose.SIGN -> nativePayload(
                            native.finish(lease!!, payload),
                            maximumSize = 1536,
                            viewingStaleIsUnavailable = true,
                        )
                        ReadPurpose.SHARED_SPEND_SIGN -> directSpendPayload(payload) {
                            nativePayload(
                                native.spendFinish(lease!!, it),
                                maximumSize = MAX_SHARED_SPEND_RESPONSE_BYTES,
                                viewingStaleIsUnavailable = true,
                            )
                        }
                        ReadPurpose.SIGNING_ROUND_SIGN -> directSpendPayload(payload) {
                            val packet = native.roundFinish(lease!!, roundTerminal!!, it)
                            // Publish before checking the post-call lifetime: cleanup must
                            // close the exact terminal if native signing already succeeded.
                            if (packet.size >= 4 && ByteBuffer.wrap(packet).int == 0) roundPublished?.invoke()
                            nativePayload(packet, maximumSize = 72, viewingStaleIsUnavailable = true)
                        }
                        ReadPurpose.LINKED_TEX_SIGN -> directSpendPayload(payload) {
                            nativePayload(
                                native.linkedTexFinish(lease!!, it),
                                maximumSize = MAX_SHARED_SPEND_RESPONSE_BYTES,
                                viewingStaleIsUnavailable = true,
                            )
                        }
                        ReadPurpose.TRANSPARENT_OPERATION_SIGN -> directSpendPayload(payload) {
                            nativePayload(
                                native.transparentOperationFinish(lease!!, it),
                                maximumSize = MAX_TRANSPARENT_OPERATION_RESPONSE_BYTES,
                                viewingStaleIsUnavailable = true,
                            )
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
                        ReadPurpose.VIEWING_INSTALL -> directSpendPayload(payload) {
                            when (native.viewingInstallPrepare(lease!!, it)) {
                                0 -> lease.copyOf()
                                4 -> throw VaultFailure(VaultFailureCode.BUSY)
                                5 -> throw VaultFailure(VaultFailureCode.EXPIRED)
                                14, 15 -> throw VaultFailure(VaultFailureCode.UNAVAILABLE)
                                else -> throw VaultFailure(VaultFailureCode.NATIVE)
                            }
                        }
                        ReadPurpose.PHRASE_REVEAL -> {
                            val packet = native.revealPhrase(phraseHandle!!, payload)
                            try { AndroidPhraseWords.validate(packet); packet }
                            catch (failure: Exception) { packet.fill(0); throw failure }
                        }
                        ReadPurpose.PASSPHRASE_OPEN -> directSpendPayload(payload) {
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

        fun removalForApp(context: Context): AndroidVaultRemoval {
            val directory = VaultNamespace.directory(context.applicationContext.noBackupFilesDir.toPath(), "vault-v1")
            return AndroidVaultRemoval(
                AndroidVaultStorageGate.process,
                SystemVaultKeys(),
                {
                    val released = DirectVaultNativeAccess.viewingInvalidate() == 0 && NativeBridge.networkWalletRemoved() == 0
                    if (released) AndroidViewingBootstrapState.removed()
                    else AndroidViewingBootstrapState.invalidated()
                    released
                },
                { NativeVaultRemovalFiles.open(directory) },
            )
        }

        fun reconcileCreationForApp(context: Context) {
            val directory = VaultNamespace.directory(context.applicationContext.noBackupFilesDir.toPath(), "vault-v1")
            if (!FileVaultPendingCreations.hasReconciliationWork(directory)) return
            val owner = try { AndroidVaultStorageGate.process.reserveOwner() }
            catch (_: Exception) { return }
            try {
                // Construction performs reconciliation while this exact owner
                // excludes observations, removal and every protected session.
                forApp(context.applicationContext, owner)
            } catch (_: Exception) {
                owner.block()
            } finally { owner.close() }
        }

        fun inventoryForApp(context: Context): AndroidVaultInventory = try {
            // Do not instantiate FileVaultBlobs here: its creation path prepares
            // directories durably before key generation. Inventory is read-only.
            val path = VaultNamespace.directory(context.noBackupFilesDir.toPath(), "vault-v1").resolve("vault.bin")
            AndroidVaultStorageGate.process.acquireObservation().use { synchronized(CREATION_LOCK) {
                inspectVaultInventory(SystemVaultKeys(), FileVaultExpectations(path.parent), {
                    try { Files.readAttributes(path, BasicFileAttributes::class.java, NOFOLLOW_LINKS); true }
                    catch (_: java.nio.file.NoSuchFileException) { false }
                }, { inspectAndroidVaultHeader(path) })
            } }
        } catch (_: Exception) { AndroidVaultInventory(VaultInventoryState.UNAVAILABLE) }

        fun inventoryForOwner(context: Context, owner: AndroidVaultStorageGate.Owner): AndroidVaultInventory = owner.acquireUse().use {
            synchronized(CREATION_LOCK) {
                val path = VaultNamespace.directory(context.noBackupFilesDir.toPath(), "vault-v1").resolve("vault.bin")
                inspectVaultInventory(SystemVaultKeys(), FileVaultExpectations(path.parent), {
                    try { Files.readAttributes(path, BasicFileAttributes::class.java, NOFOLLOW_LINKS); true }
                    catch (_: java.nio.file.NoSuchFileException) { false }
                }, { inspectAndroidVaultHeader(path) })
            }
        }

        fun forApp(context: Context, owner: AndroidVaultStorageGate.Owner): AndroidVaultStore = guarded {
            val directory = VaultNamespace.directory(context.noBackupFilesDir.toPath(), "vault-v1")
            val keys = SystemVaultKeys()
            val blobs = FileVaultBlobs(directory, ::publishAndroidVaultFile, ::syncVaultDirectory)
            val expectations = FileVaultExpectations(directory)
            val pending = FileVaultPendingCreations(directory)
            owner.acquireUse().use {
                synchronized(CREATION_LOCK) {
                    pending.reconcileOrphanedPrepareTemporaries()
                    reconcilePendingCreation(keys, blobs, expectations, pending, VaultNetwork.MAINNET)
                }
            }
            AndroidVaultStore(keys, blobs, DirectVaultNativeAccess, expectations, owner, pending)
        }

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
