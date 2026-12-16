package com.keplr.vizor.vault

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
