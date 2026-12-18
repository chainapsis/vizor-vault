package com.keplr.vizor.vault

import android.system.Os
import android.system.OsConstants
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.Path
import java.nio.file.StandardCopyOption.ATOMIC_MOVE
import java.nio.file.StandardCopyOption.REPLACE_EXISTING
import java.nio.file.StandardOpenOption.CREATE_NEW
import java.nio.file.StandardOpenOption.WRITE
import java.nio.file.attribute.BasicFileAttributes
import java.util.UUID

internal enum class WalletOrphanState { ABSENT, ROOT_ONLY, DOCUMENT_ONLY, BOTH, PREPARE_ONLY }
internal enum class WalletWriteStage { WRITTEN, FILE_SYNCED, REPLACED, DIRECTORY_SYNCED, READ_BACK }

private fun identifyAndroidWalletFile(path: Path): VaultTemporaryIdentity {
    val stat = Os.lstat(path.toString())
    return VaultTemporaryIdentity(stat.st_dev, stat.st_ino)
}

private fun inspectAbandonedWalletTemporary(path: Path): VaultTemporaryIdentity {
    val descriptor = Os.open(path.toString(),
        OsConstants.O_RDONLY or OsConstants.O_NOFOLLOW or OsConstants.O_NONBLOCK, 0)
    try {
        val stat = Os.fstat(descriptor)
        validateVaultTemporaryAttributesAtMost(VaultTemporaryAttributes(
            OsConstants.S_ISREG(stat.st_mode), stat.st_size, stat.st_uid, stat.st_nlink, stat.st_mode,
        ), VaultLimits.WALLET_DOCUMENT_BYTES, Os.getuid())
        return VaultTemporaryIdentity(stat.st_dev, stat.st_ino)
    } finally { Os.close(descriptor) }
}

/** Ciphertext files only. Authentication UI runs before entering this single writer.
 * Any uncertain write blocks mutation until authenticated reread explicitly reconciles it. */
internal class AndroidWalletFiles(
    val directory: Path,
    private val stage: (WalletWriteStage) -> Unit = {},
    private val inspect: (Path, Int) -> VaultTemporaryInspection = ::inspectAndroidVaultTemporary,
    private val requireCurrent: (Path, VaultTemporaryInspection) -> Unit = ::requireCurrentAndroidVaultTemporary,
    private val protect: (Path, Boolean) -> Unit = { path, directory ->
        Os.chmod(
            path.toString(),
            if (directory) 0x1c0 else 0x180
        )
    },
    private val sync: (Path) -> Unit = ::syncVaultDirectory,
    private val identify: (Path) -> VaultTemporaryIdentity = ::identifyAndroidWalletFile,
    private val delete: (Path) -> Unit = Files::delete,
    private val inspectAbandoned: (Path) -> VaultTemporaryIdentity = ::inspectAbandonedWalletTemporary,
) {
    private var uncertain: Boolean
        get() = synchronized(LOCK) { directory.toAbsolutePath().normalize() in FAULTS }
        set(value) {
            synchronized(LOCK) {
                if (value) FAULTS.add(
                    directory.toAbsolutePath().normalize()
                ) else FAULTS.remove(directory.toAbsolutePath().normalize())
            }
        }
    private val documentPath get() = directory.resolve("wallets.bin")
    private val counterPath get() = directory.resolve("attempts.bin")
    private val preparePath get() = directory.resolve("root.prepare")
    private val rootPath get() = directory.resolve("root.bin")

    fun removeAbandonedTemporaries() = synchronized(LOCK) {
        requireAvailable()
        val attributes = try {
            Files.readAttributes(directory, BasicFileAttributes::class.java, NOFOLLOW_LINKS)
        } catch (_: java.nio.file.NoSuchFileException) { return@synchronized }
        if (!attributes.isDirectory || attributes.isSymbolicLink) throw VaultFailure(VaultFailureCode.STORAGE)
        var removed = false
        try {
            Files.newDirectoryStream(directory).use { entries ->
                for (path in entries) {
                    if (!ABANDONED_TEMPORARY.matches(path.fileName.toString())) continue
                    // Startup recovery principle: KeystoneHQ/keystone3-firmware 3.2.0,
                    // 3690bf1f, src/main.c:83-86 and src/managers/account_manager.c:755-799; no code reused.
                    val expected = inspectAbandoned(path)
                    if (identify(path) != expected) throw VaultFailure(VaultFailureCode.STORAGE)
                    delete(path)
                    removed = true
                }
            }
        } finally {
            if (removed) sync(directory)
        }
    }

    private data class CounterObservation(
        val bytes: ByteArray?,
        val identity: VaultTemporaryIdentity?,
    )

    class Snapshot internal constructor(
        val document: ByteArray?,
        val counter: ByteArray?,
        internal val counterIdentity: VaultTemporaryIdentity?,
    )

    private fun read(path: Path, size: Int): ByteArray? {
        try {
            Files.readAttributes(path, BasicFileAttributes::class.java, NOFOLLOW_LINKS)
        } catch (_: java.nio.file.NoSuchFileException) {
            return null
        }
        val inspected = inspect(path, size)
        return try {
            requireCurrent(path, inspected)
            inspected.bytes.copyOf()
        } finally {
            inspected.bytes.fill(0)
        }
    }

    private fun observeCounter(): CounterObservation {
        try {
            Files.readAttributes(counterPath, BasicFileAttributes::class.java, NOFOLLOW_LINKS)
        } catch (_: java.nio.file.NoSuchFileException) {
            return CounterObservation(null, null)
        }
        val identity = try {
            identify(counterPath)
        } catch (_: Exception) {
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        val bytes = try {
            read(counterPath, VaultLimits.WALLET_COUNTER_BYTES)
        } catch (_: Exception) {
            try { read(counterPath, VaultLimits.WALLET_COUNTER_BYTES) } catch (_: Exception) { null }
        }
        return CounterObservation(bytes, identity)
    }

    private fun currentCounterMatches(expected: CounterObservation): Boolean {
        if (expected.identity == null) {
            return try {
                Files.readAttributes(counterPath, BasicFileAttributes::class.java, NOFOLLOW_LINKS)
                false
            } catch (_: java.nio.file.NoSuchFileException) {
                true
            }
        }
        val currentIdentity = try {
            identify(counterPath)
        } catch (_: Exception) {
            return false
        }
        if (currentIdentity != expected.identity) return false
        val expectedBytes = expected.bytes ?: return true
        val current = try {
            read(counterPath, VaultLimits.WALLET_COUNTER_BYTES)
        } catch (_: Exception) {
            return false
        } ?: return false
        return try {
            current.contentEquals(expectedBytes)
        } finally {
            current.fill(0)
        }
    }

    private fun snapshotLocked(): Snapshot {
        val counter = observeCounter()
        return Snapshot(read(documentPath, VaultLimits.WALLET_DOCUMENT_BYTES), counter.bytes, counter.identity)
    }

    fun snapshot(): Snapshot = synchronized(LOCK) { snapshotLocked() }

    fun document(): ByteArray? = synchronized(LOCK) { read(documentPath, VaultLimits.WALLET_DOCUMENT_BYTES) }

    fun rootRecord(): ByteArray? = synchronized(LOCK) { read(rootPath, 103) }

    fun createRootRecord(bytes: ByteArray) = synchronized(LOCK) {
        requireAvailable()
        if (bytes.size != 103) throw VaultFailure(VaultFailureCode.CORRUPT)
        replace(rootPath, bytes, null)
    }

    private fun journal(): ByteArray? = read(preparePath, 25)?.also {
        if (!it.copyOfRange(0, 8)
                .contentEquals("VVMINIT1".encodeToByteArray()) || it[8] !in 0.toByte()..1.toByte() || !it.copyOfRange(
                9,
                25
            ).any { b -> b != 0.toByte() }
        ) throw VaultFailure(VaultFailureCode.CORRUPT)
    }

    fun classify(rootPresent: Boolean): WalletOrphanState = synchronized(LOCK) {
        val document = read(documentPath, VaultLimits.WALLET_DOCUMENT_BYTES)
        val pending = journal()
        when {
            rootPresent && document != null -> WalletOrphanState.BOTH
            rootPresent -> WalletOrphanState.ROOT_ONLY
            document != null -> WalletOrphanState.DOCUMENT_ONLY
            pending != null -> WalletOrphanState.PREPARE_ONLY
            else -> WalletOrphanState.ABSENT
        }
    }

    /** A current journal can authorize retry after the first root write was interrupted. */
    fun pendingRootPreparation(): Boolean = synchronized(LOCK) {
        if (read(documentPath, VaultLimits.WALLET_DOCUMENT_BYTES)?.let { it.fill(0); true } == true) {
            throw VaultFailure(VaultFailureCode.CUSTODY_MISSING)
        }
        val counter = observeCounter()
        counter.bytes?.fill(0)
        if (counter.identity != null) throw VaultFailure(VaultFailureCode.STORAGE)
        val pending = journal() ?: return@synchronized false
        try {
            if (pending[8] != 0.toByte()) throw VaultFailure(VaultFailureCode.STORAGE)
            true
        } finally {
            pending.fill(0)
        }
    }

    fun prepareRoot(storeId: ByteArray) = synchronized(LOCK) {
        requireAvailable()
        if (storeId.size != 16 || storeId.all { it == 0.toByte() } || read(
                documentPath,
                VaultLimits.WALLET_DOCUMENT_BYTES
            ) != null) throw VaultFailure(VaultFailureCode.STORAGE)
        val record = "VVMINIT1".encodeToByteArray() + byteArrayOf(0) + storeId
        replace(preparePath, record, journal())
    }

    fun finishRoot(storeId: ByteArray) = synchronized(LOCK) {
        requireAvailable()
        val prepared = journal() ?: throw VaultFailure(VaultFailureCode.STORAGE)
        if (!prepared.copyOfRange(9, 25)
                .contentEquals(storeId)
        ) throw VaultFailure(VaultFailureCode.STORAGE)
        val committed = prepared.copyOf().also { it[8] = 1 }
        replace(preparePath, committed, prepared)
    }

    fun confirmRootIfPrepared(storeId: ByteArray) = synchronized(LOCK) {
        val record = journal() ?: return@synchronized
        if (!record.copyOfRange(9, 25)
                .contentEquals(storeId)
        ) throw VaultFailure(VaultFailureCode.STORAGE)
        if (record[8] == 0.toByte()) finishRoot(storeId)
    }

    fun clearPrepareOnly(rootPresent: Boolean) = synchronized(LOCK) {
        if (rootPresent || read(
                documentPath,
                VaultLimits.WALLET_DOCUMENT_BYTES
            ) != null
        ) throw VaultFailure(VaultFailureCode.STORAGE)
        journal()?.let {
            if (!it.copyOfRange(0, 8)
                    .contentEquals("VVMINIT1".encodeToByteArray())
            ) throw VaultFailure(VaultFailureCode.STORAGE)
            Files.delete(preparePath)
            sync(directory)
        }
    }

    fun reconcileEmpty() = synchronized(LOCK) {
        if (read(rootPath, 103) != null || read(documentPath, VaultLimits.WALLET_DOCUMENT_BYTES) != null ||
            read(counterPath, VaultLimits.WALLET_COUNTER_BYTES) != null || journal() != null
        ) {
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        uncertain = false
    }

    fun createDocument(bytes: ByteArray, storeId: ByteArray) = synchronized(LOCK) {
        requireAvailable()
        val pending = journal()
        if (pending != null && (!pending.copyOfRange(9, 25)
                .contentEquals(storeId) || pending[8] != 1.toByte())
        ) throw VaultFailure(VaultFailureCode.STORAGE)
        if (bytes.size != VaultLimits.WALLET_DOCUMENT_BYTES || !bytes.copyOfRange(12, 28)
                .contentEquals(storeId)
        ) throw VaultFailure(VaultFailureCode.STORAGE)
        replace(documentPath, bytes, null)
        if (pending != null) {
            Files.delete(preparePath)
            sync(directory)
        }
    }

    fun checkpoint(expected: Snapshot, bytes: ByteArray, current: () -> Boolean): Snapshot =
        synchronized(LOCK) {
            requireAvailable()
            requireSnapshot(expected)
            if (bytes.size != VaultLimits.WALLET_COUNTER_BYTES || !current()) throw VaultFailure(VaultFailureCode.CANCELLED)
            replaceCounter(bytes, expected)
            snapshotLocked()
        }

    fun commit(
        expected: Snapshot,
        document: ByteArray,
        counter: ByteArray,
        current: () -> Boolean
    ): Snapshot = synchronized(LOCK) {
        requireAvailable()
        requireSnapshot(expected)
        if (document.size != VaultLimits.WALLET_DOCUMENT_BYTES || counter.size != VaultLimits.WALLET_COUNTER_BYTES || !current()) throw VaultFailure(
            VaultFailureCode.CANCELLED
        )
        // Reservation was already durable. Publish settlement before the optional document.
        replaceCounter(counter, expected)
        if (!current()) {
            throw VaultFailure(VaultFailureCode.CANCELLED)
        }
        val changesDocument = !document.contentEquals(expected.document)
        if (changesDocument) replace(documentPath, document, expected.document)
        if (!current()) {
            if (changesDocument) {
                uncertain = true
                throw VaultFailure(VaultFailureCode.STORAGE)
            }
            throw VaultFailure(VaultFailureCode.CANCELLED)
        }
        try {
            snapshotLocked()
        } catch (failure: Exception) {
            if (changesDocument) uncertain = true
            throw failure
        }
    }

    /** Rust validates the exact current root/document/counter while the writer is held. */
    fun reconcileAuthenticated(
        expected: Snapshot,
        validate: (document: ByteArray?, counter: ByteArray?) -> Boolean,
    ) = synchronized(LOCK) {
        requireSnapshot(expected)
        val document = read(documentPath, VaultLimits.WALLET_DOCUMENT_BYTES)
        val counter = observeCounter().bytes
        try {
            if (!validate(document, counter)) {
                throw VaultFailure(VaultFailureCode.STORAGE)
            }
        } finally {
            document?.fill(0)
            counter?.fill(0)
        }
        requireSnapshot(expected)
        uncertain = false
    }

    fun latchUncertainty() = synchronized(LOCK) { uncertain = true }
    fun hasCustodyUncertainty(): Boolean = synchronized(LOCK) { uncertain }

    fun preparedMutationCancellationProof(originalDocument: ByteArray): ByteArray? = synchronized(LOCK) {
        val current = try {
            read(documentPath, VaultLimits.WALLET_DOCUMENT_BYTES)
        } catch (_: Exception) {
            return@synchronized null
        } ?: return@synchronized null
        if (!current.contentEquals(originalDocument)) {
            current.fill(0)
            return@synchronized null
        }
        current
    }

    fun confirmPreparedMutationCancelled(proof: ByteArray): Boolean = synchronized(LOCK) {
        val current = try { read(documentPath, VaultLimits.WALLET_DOCUMENT_BYTES) } catch (_: Exception) { return@synchronized false }
            ?: return@synchronized false
        try {
            if (!current.contentEquals(proof)) return@synchronized false
            uncertain = false
            true
        } finally { current.fill(0) }
    }
    private fun requireAvailable() {
        if (uncertain) throw VaultFailure(VaultFailureCode.STORAGE)
    }

    private fun requireSnapshot(expected: Snapshot) {
        if (!same(read(documentPath, VaultLimits.WALLET_DOCUMENT_BYTES), expected.document) || !currentCounterMatches(
                CounterObservation(expected.counter, expected.counterIdentity)
            )
        ) throw VaultFailure(VaultFailureCode.STORAGE)
    }

    private fun same(a: ByteArray?, b: ByteArray?) =
        if (a == null) b == null else b != null && a.contentEquals(b)

    private fun replace(path: Path, bytes: ByteArray, expected: ByteArray?) {
        replace(path, bytes) { same(read(path, bytes.size), expected) }
    }

    private fun replaceCounter(bytes: ByteArray, expected: Snapshot) {
        val observation = CounterObservation(expected.counter, expected.counterIdentity)
        replace(counterPath, bytes) { currentCounterMatches(observation) }
    }

    private fun replace(path: Path, bytes: ByteArray, current: () -> Boolean) {
        val temporary = directory.resolve(".wallet-${UUID.randomUUID()}.tmp")
        var replacementAttempted = false
        try {
            Files.createDirectories(directory)
            val attrs =
                Files.readAttributes(directory, BasicFileAttributes::class.java, NOFOLLOW_LINKS)
            if (!attrs.isDirectory || attrs.isSymbolicLink) throw VaultFailure(VaultFailureCode.STORAGE)
            protect(directory, true)
            if (!current()) throw VaultFailure(VaultFailureCode.STORAGE)
            FileChannel.open(temporary, CREATE_NEW, WRITE, NOFOLLOW_LINKS).use { channel ->
                protect(temporary, false)
                val input =
                    ByteBuffer.wrap(bytes)
                while (input.hasRemaining()) channel.write(input)
                stage(WalletWriteStage.WRITTEN)
                channel.force(true)
                stage(WalletWriteStage.FILE_SYNCED)
            }
            if (!current()) throw VaultFailure(VaultFailureCode.STORAGE)
            replacementAttempted = true
            Files.move(
                temporary,
                path,
                ATOMIC_MOVE,
                REPLACE_EXISTING
            )
            stage(WalletWriteStage.REPLACED)
            sync(directory)
            stage(WalletWriteStage.DIRECTORY_SYNCED)
            if (!read(
                    path,
                    bytes.size
                ).contentEquals(bytes)
            ) throw VaultFailure(VaultFailureCode.STORAGE)
            stage(WalletWriteStage.READ_BACK)
        } catch (failure: Exception) {
            if (replacementAttempted && path != counterPath) uncertain = true
            throw failure
        } finally {
            try {
                Files.deleteIfExists(temporary)
            } catch (failure: Exception) {
                if (replacementAttempted && path != counterPath) uncertain = true
                throw failure
            }
        }
    }

    companion object {
        private val ABANDONED_TEMPORARY = Regex(
            "\\.wallet-[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\\.tmp",
        )
        private val LOCK = Any()

        private val FAULTS = mutableSetOf<Path>()
    }
}
