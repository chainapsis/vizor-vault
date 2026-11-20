package com.keplr.vizor.vault

import android.content.Context
import android.os.SystemClock
import android.provider.Settings
import android.system.Os
import android.system.OsConstants
import java.nio.ByteBuffer
import java.nio.ByteOrder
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

/** All arrays are native-only. In particular extra can contain a root or transient wallet
 * material. No toString/data-class/string getter may expose it to a channel or diagnostics. */
internal class WalletReply(
    val outcome: Int, val waitMs: Long, val token: ByteArray,
    val counter: ByteArray, val document: ByteArray, val extra: ByteArray,
) : AutoCloseable {
    override fun close() {
        token.fill(0)
        counter.fill(0)
        document.fill(0)
        extra.fill(0)
    }
}

internal interface WalletNativeClient {
    fun call(command: Int, vararg supplied: ByteArray): WalletReply
    fun clock(context: Context): ByteArray
    fun cancel(token: ByteArray, originalDocument: ByteArray? = null): Boolean
    fun lock(): Boolean
}

internal object WalletNative : WalletNativeClient {
    override fun call(command: Int, vararg supplied: ByteArray): WalletReply {
        if (supplied.size > 8) throw VaultFailure(VaultFailureCode.NATIVE)
        val fields = Array(8) { supplied.getOrNull(it) ?: ByteArray(0) }
        val size = 32 + fields.sumOf { it.size }
        if (size > 4096) throw VaultFailure(VaultFailureCode.NATIVE)
        val input = ByteBuffer.allocateDirect(size).order(ByteOrder.BIG_ENDIAN)
        return try {
            fields.forEach { input.putInt(it.size).put(it) }
            input.flip()
            val packet = NativeBridge.walletCall(command, input, size) ?: throw VaultFailure(
                VaultFailureCode.NATIVE
            )
            try {
                decode(packet)
            } finally {
                packet.fill(0)
            }
        } finally {
            input.clear()
            repeat(input.capacity()) { input.put(0) }
            input.clear()
        }
    }

    fun decode(packet: ByteArray): WalletReply {
        if (packet.size !in 60..4100) throw VaultFailure(VaultFailureCode.NATIVE)
        val source = ByteBuffer.wrap(packet).order(ByteOrder.BIG_ENDIAN)
        if (source.int != 0) throw VaultFailure(VaultFailureCode.NATIVE)
        val outcome = source.int
        val wait = source.long
        if (outcome !in 0..8 || wait < 0) throw VaultFailure(VaultFailureCode.NATIVE)
        val token = ByteArray(32).also { source.get(it) }
        val fields = mutableListOf<ByteArray>()
        try {
            repeat(3) {
                if (source.remaining() < 4) throw VaultFailure(VaultFailureCode.NATIVE)
                val n = source.int
                if (n < 0 || n > source.remaining()) throw VaultFailure(VaultFailureCode.NATIVE)
                fields += ByteArray(n).also { source.get(it) }
            }
            if (source.hasRemaining()) throw VaultFailure(VaultFailureCode.NATIVE)
            return WalletReply(outcome, wait, token, fields[0], fields[1], fields[2])
        } catch (failure: Exception) {
            token.fill(0)
            fields.forEach { it.fill(0) }
            throw failure
        }
    }

    override fun clock(context: Context): ByteArray {
        val boot = Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT)
        if (boot < 0) throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        // Domain+OS boot count is stable across engine/process restarts; no wall clock.
        return ByteBuffer.allocate(24).putLong(0x5656424f4f543031)
            .putLong(boot.toLong())
            .putLong(SystemClock.elapsedRealtime()).array()
    }

    override fun cancel(token: ByteArray, originalDocument: ByteArray?): Boolean {
        if (token.size != 32 || token.all { it == 0.toByte() }) return true
        val deadline = SystemClock.elapsedRealtime() + 120_000
        while (SystemClock.elapsedRealtime() < deadline) {
            call(
                10,
                ByteArray(0),
                originalDocument ?: ByteArray(0),
                ByteArray(0),
                ByteArray(0),
                ByteArray(0),
                ByteArray(0),
                token
            ).use {
                if (it.outcome != 7) return it.outcome == 0
            }
            Thread.sleep(10)
        }
        return false
    }

    override fun lock(): Boolean = call(6).use { reply ->
        when (reply.outcome) {
            0 -> true
            7 -> false
            else -> throw walletRefusal(reply)
        }
    }
}

/**
 * Process-wide fence for wallet-selection invalidation. A lifecycle drain owns
 * the fence before its first native Lock call, so replacement Activities cannot
 * admit a new protected operation that an older drain could later invalidate.
 */
internal class WalletLockAdmission {
    class Ticket internal constructor(internal val generation: Long)

    private val lock = Any()
    private var generation = 0L
    private var draining: Ticket? = null
    private var inFlight = false

    fun begin(): Ticket? = synchronized(lock) {
        val current = draining
        if (current != null && inFlight) {
            null
        } else if (current != null) {
            inFlight = true
            current
        } else {
            Ticket(++generation).also {
                draining = it
                inFlight = true
            }
        }
    }

    /** A retired worker cannot issue a process-wide Lock against a new selection. */
    fun lockIfCurrent(ticket: Ticket, nativeLock: () -> Boolean): Boolean? = synchronized(lock) {
        if (draining !== ticket || !inFlight) null else nativeLock()
    }

    fun complete(ticket: Ticket, succeeded: Boolean): Boolean = synchronized(lock) {
        if (draining !== ticket) {
            return@synchronized false
        }
        if (succeeded) {
            draining = null
            inFlight = false
        } else {
            inFlight = false
        }
        true
    }

    /**
     * Relinquishes work owned by a destroyed Activity. Replacing the ticket keeps
     * the drain blocking admission while making it retryable by the next foreground.
     * A late completion from the abandoned worker is then stale and cannot clear the
     * replacement drain.
     */
    fun abandon(ticket: Ticket): Boolean = synchronized(lock) {
        if (draining !== ticket) return@synchronized false
        draining = Ticket(++generation)
        inFlight = false
        true
    }

    fun requireAdmission() = synchronized(lock) {
        if (draining != null) {
            throw VaultFailure(VaultFailureCode.BUSY)
        }
    }

    fun <T> admit(body: () -> T): T = synchronized(lock) {
        requireAdmission()
        body()
    }

    fun isDraining(): Boolean = synchronized(lock) { draining != null }
}

internal object AndroidWalletLockAdmission {
    val process = WalletLockAdmission()
}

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
        ), 1652, Os.getuid())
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

    class LegacyRetirementSnapshot internal constructor(
        val root: ByteArray?,
        val document: ByteArray?,
        val counter: ByteArray?,
        val journal: ByteArray?,
    ) : AutoCloseable {
        override fun close() {
            root?.fill(0)
            document?.fill(0)
            counter?.fill(0)
            journal?.fill(0)
        }
    }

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
            read(counterPath, 128)
        } catch (_: Exception) {
            try { read(counterPath, 128) } catch (_: Exception) { null }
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
            read(counterPath, 128)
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
        return Snapshot(read(documentPath, 1652), counter.bytes, counter.identity)
    }

    fun snapshot(): Snapshot = synchronized(LOCK) { snapshotLocked() }

    fun document(): ByteArray? = synchronized(LOCK) { read(documentPath, 1652) }

    fun rootRecord(): ByteArray? = synchronized(LOCK) { read(rootPath, 103) }

    fun legacyRetirementBlocked(root: ByteArray?): Boolean = synchronized(LOCK) {
        val path = directory.toAbsolutePath().normalize()
        val blocked = RETIREMENT_BLOCKED[path] ?: return@synchronized false
        val identity = root ?: EMPTY_ROOT_IDENTITY
        if (blocked.contentEquals(identity)) {
            true
        } else {
            blocked.fill(0)
            RETIREMENT_BLOCKED.remove(path)
            false
        }
    }

    fun blockLegacyRetirement(root: ByteArray?) = synchronized(LOCK) {
        val path = directory.toAbsolutePath().normalize()
        RETIREMENT_BLOCKED.put(path, root?.copyOf() ?: ByteArray(0))?.fill(0)
    }

    /** Strictly captures every fixed legacy-custody file under the wallet writer lock. */
    fun legacyRetirementSnapshot(expectedRoot: ByteArray?): LegacyRetirementSnapshot = synchronized(LOCK) {
        requireAvailable()
        if (legacyRetirementBlocked(expectedRoot)) throw VaultFailure(VaultFailureCode.STORAGE)
        val root = read(rootPath, 103)
        if (!same(root, expectedRoot)) {
            root?.fill(0)
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        try {
            LegacyRetirementSnapshot(
                root,
                read(documentPath, 1652),
                read(counterPath, 128),
                journal(),
            )
        } catch (failure: Exception) {
            root?.fill(0)
            throw failure
        }
    }

    /**
     * Retires only the exact snapshot already classified as legacy and unused.
     * The wrapping key goes first; any later failure leaves a primary record that
     * cannot be opened and permanently blocks another automatic cleanup attempt.
     */
    fun retireLegacyUnused(
        expected: LegacyRetirementSnapshot,
        removeKey: () -> Unit,
    ) = synchronized(LOCK) {
        requireAvailable()
        if (legacyRetirementBlocked(expected.root)) throw VaultFailure(VaultFailureCode.STORAGE)

        fun matchesSnapshot(): Boolean {
            val root = read(rootPath, 103)
            val document = read(documentPath, 1652)
            val counter = read(counterPath, 128)
            val pending = journal()
            return try {
                same(root, expected.root) && same(document, expected.document) &&
                    same(counter, expected.counter) && same(pending, expected.journal)
            } finally {
                root?.fill(0)
                document?.fill(0)
                counter?.fill(0)
                pending?.fill(0)
            }
        }

        try {
            if (!matchesSnapshot()) throw VaultFailure(VaultFailureCode.STORAGE)
            removeKey()
            if (!matchesSnapshot()) throw VaultFailure(VaultFailureCode.STORAGE)
            val removedFile = expected.counter != null || expected.journal != null ||
                expected.document != null || expected.root != null
            if (expected.counter != null) delete(counterPath)
            if (expected.journal != null) delete(preparePath)
            if (expected.document != null) delete(documentPath)
            if (expected.root != null) delete(rootPath)
            if (removedFile) sync(directory)
            val remainingRoot = read(rootPath, 103)
            val remainingDocument = read(documentPath, 1652)
            val remainingCounter = read(counterPath, 128)
            val remainingJournal = journal()
            try {
                if (remainingRoot != null || remainingDocument != null ||
                    remainingCounter != null || remainingJournal != null
                ) throw VaultFailure(VaultFailureCode.STORAGE)
            } finally {
                remainingRoot?.fill(0)
                remainingDocument?.fill(0)
                remainingCounter?.fill(0)
                remainingJournal?.fill(0)
            }
            uncertain = false
            RETIREMENT_BLOCKED.remove(directory.toAbsolutePath().normalize())?.fill(0)
        } catch (failure: Exception) {
            uncertain = true
            blockLegacyRetirement(expected.root)
            throw failure
        }
    }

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
        val document = read(documentPath, 1652)
        val pending = journal()
        when {
            rootPresent && document != null -> WalletOrphanState.BOTH
            rootPresent -> WalletOrphanState.ROOT_ONLY
            document != null -> WalletOrphanState.DOCUMENT_ONLY
            pending != null -> WalletOrphanState.PREPARE_ONLY
            else -> WalletOrphanState.ABSENT
        }
    }

    fun prepareRoot(storeId: ByteArray) = synchronized(LOCK) {
        requireAvailable()
        if (storeId.size != 16 || storeId.all { it == 0.toByte() } || read(
                documentPath,
                1652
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
                1652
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

    fun removeUnclaimedRoot(expected: ByteArray, removeKey: () -> Unit) = synchronized(LOCK) {
        if (expected.size != 103 || read(documentPath, 1652) != null || read(
                counterPath,
                128
            ) != null
        ) {
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        if (!same(read(rootPath, 103), expected)) {
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        val pending = journal()
        try {
            removeKey()
            if (read(documentPath, 1652) != null || read(counterPath, 128) != null ||
                !same(read(rootPath, 103), expected)
            ) {
                throw VaultFailure(VaultFailureCode.STORAGE)
            }
            Files.delete(rootPath)
            if (pending != null) {
                Files.delete(preparePath)
            }
            sync(directory)
        } catch (failure: Exception) {
            uncertain = true
            throw failure
        }
    }

    fun reconcileEmpty() = synchronized(LOCK) {
        if (read(rootPath, 103) != null || read(documentPath, 1652) != null ||
            read(counterPath, 128) != null || journal() != null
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
        if (bytes.size != 1652 || !bytes.copyOfRange(12, 28)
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
            if (bytes.size != 128 || !current()) throw VaultFailure(VaultFailureCode.CANCELLED)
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
        if (document.size != 1652 || counter.size != 128 || !current()) throw VaultFailure(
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
        val document = read(documentPath, 1652)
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
            read(documentPath, 1652)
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
        val current = try { read(documentPath, 1652) } catch (_: Exception) { return@synchronized false }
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
        if (!same(read(documentPath, 1652), expected.document) || !currentCounterMatches(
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
        private val RETIREMENT_BLOCKED = mutableMapOf<Path, ByteArray>()
        private val EMPTY_ROOT_IDENTITY = ByteArray(0)
    }
}
