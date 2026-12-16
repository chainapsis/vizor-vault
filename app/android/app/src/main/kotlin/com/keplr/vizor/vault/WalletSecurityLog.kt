package com.keplr.vizor.vault

import android.content.Context
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.Path
import java.nio.file.StandardCopyOption.ATOMIC_MOVE
import java.nio.file.StandardCopyOption.REPLACE_EXISTING
import java.nio.file.StandardOpenOption.*
import java.nio.file.attribute.PosixFilePermissions
import java.security.MessageDigest
import java.time.LocalDate
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

internal enum class SecurityEventKind(val tag: Int) {
    CREATED(1), RESTORED(2), SIGNED(3), NETWORK(4), IGNORED(5), SETTINGS(6), PHRASE_VIEWED(7), FAILED_UNLOCK(8);
    companion object { fun from(tag: Int) = entries.singleOrNull { it.tag == tag } }
}

/** One log row: local calendar day (days since 1970-01-01) and how many times it happened in a row. */
internal data class SecurityLogEvent(val kind: SecurityEventKind, val day: Int, val count: Int) {
    fun channelValue(): Map<String, Any> = mapOf("kind" to kind.tag, "day" to day, "count" to count)
}

/**
 * Encrypted, backup-excluded activity metadata; never an authorization or complete audit trail.
 * Rust owns the row policy (merge, eviction, expiry). This class only moves the sealed bytes of
 * the standard vault between Rust and one file, and forwards the extra-word vault's events to
 * Rust's in-memory log, which never reaches storage.
 */
internal class WalletSecurityLog(
    private val directory: Path,
    private val today: () -> Long = { localEpochDay() },
    private val schedule: (() -> Unit) -> Unit = { worker.execute(it) },
    private val native: (Int, ByteArray, ByteArray, String, ByteArray) -> ByteArray = ::nativeOperation,
    private val syncDirectory: (Path) -> Unit = ::forceDirectory,
) {
    private val fileGate = Any()
    private val revision = AtomicLong()
    private val retired = mutableSetOf<String>()

    /** [failed] runs once, on any thread, if the event is not written for any reason. */
    fun record(
        ticket: AndroidSecurityLogTicket,
        kind: SecurityEventKind,
        count: Int = 1,
        failed: () -> Unit = {},
        current: () -> Boolean,
    ) {
        val day = today()
        if (day !in 0..MAX_DAY || count !in 1..255) return failed()
        val event = ByteBuffer.allocate(6).put(kind.tag.toByte()).putInt(day.toInt()).put(count.toByte()).array()
        if (ticket.hidden) {
            val binding = ticket.walletId.copyOf()
            val scheduled = runCatching { schedule {
                val written = current() && runCatching { native(30, ByteArray(0), event, ticket.session, binding) }.isSuccess
                if (!written) failed()
            } }
            if (scheduled.isFailure) failed()
            return
        }
        val walletId = ticket.walletId.copyOf()
        val key = runCatching { key(walletId) }.getOrNull() ?: return failed()
        val generation = revision.get()
        // Never wait for disk, a signing worker, or completion of this task.
        val scheduled = runCatching { schedule {
            var written = false
            try {
                synchronized(fileGate) {
                    if (generation != revision.get() || key in retired || !current()) return@synchronized
                    var landed = false
                    written = runCatching {
                        val existing = readSealed(key) ?: ByteArray(0)
                        try {
                            val sealed = native(28, existing, event, ticket.session, walletId)
                            try {
                                require(sealed.size == SEALED_BYTES)
                                replace(key, sealed) { landed = true }
                            } finally { sealed.fill(0) }
                        } finally { existing.fill(0) }
                    }.isSuccess || landed // Once in the file, it is written even if a later step fails.
                }
            } finally {
                walletId.fill(0)
                if (!written) failed()
            }
        } }
        if (scheduled.isFailure) { walletId.fill(0); failed() }
    }

    fun readAsync(ticket: AndroidSecurityLogTicket, current: () -> Boolean = { true }, completion: (Result<List<SecurityLogEvent>>) -> Unit) {
        val walletId = ticket.walletId.copyOf()
        try { schedule { completion(runCatching {
            try {
                val day = today()
                require(day in 0..MAX_DAY)
                val dayBytes = ByteBuffer.allocate(4).putInt(day.toInt()).array()
                if (ticket.hidden) {
                    check(current())
                    decode(native(31, ByteArray(0), dayBytes, ticket.session, walletId)).also { check(current()) }
                } else synchronized(fileGate) {
                    val key = key(walletId)
                    check(current() && key !in retired)
                    val existing = readSealed(key) ?: ByteArray(0)
                    try {
                        decode(native(29, existing, dayBytes, ticket.session, walletId)).also { check(current()) }
                    } finally { existing.fill(0) }
                }
            } finally { walletId.fill(0) }
        }) } }
        catch (failure: Exception) { walletId.fill(0); completion(Result.failure(failure)) }
    }

    /**
     * Deletes the log directory of the earlier format, whose rows are not carried over.
     * Best effort on the worker: a failure never blocks or changes anything else.
     */
    fun discard(earlier: Path) {
        runCatching { schedule {
            runCatching {
                if (Files.exists(earlier, NOFOLLOW_LINKS) && !Files.isSymbolicLink(earlier) &&
                    Files.isDirectory(earlier, NOFOLLOW_LINKS)) {
                    Files.list(earlier).use { entries -> entries.forEach { Files.deleteIfExists(it) } }
                    Files.deleteIfExists(earlier)
                }
            }
        } }
    }

    /** Clears only an authenticated removal target before its custody document commit. */
    fun retire(walletId: ByteArray) {
        val key = key(walletId)
        revision.incrementAndGet()
        synchronized(fileGate) {
            retired.add(key)
            if (!Files.exists(directory, NOFOLLOW_LINKS)) return
            require(!Files.isSymbolicLink(directory) && Files.isDirectory(directory, NOFOLLOW_LINKS))
            Files.deleteIfExists(directory.resolve(key))
            Files.deleteIfExists(directory.resolve(".$key.tmp"))
            syncDirectory(directory)
        }
    }

    /** Only the caller's exact unchanged-document cancellation may release this fence. */
    fun releaseRetirement(walletId: ByteArray) {
        revision.incrementAndGet()
        synchronized(fileGate) { retired.remove(key(walletId)) }
    }

    private fun readSealed(key: String): ByteArray? {
        check(key !in retired)
        if (!Files.exists(directory, NOFOLLOW_LINKS)) return null
        require(!Files.isSymbolicLink(directory) && Files.isDirectory(directory, NOFOLLOW_LINKS))
        val path = directory.resolve(key)
        if (!Files.exists(path, NOFOLLOW_LINKS)) return null
        require(Files.isRegularFile(path, NOFOLLOW_LINKS) && Files.size(path) == SEALED_BYTES.toLong())
        return FileChannel.open(path, READ, NOFOLLOW_LINKS).use { channel ->
            val bounded = ByteBuffer.allocate(SEALED_BYTES + 1)
            while (bounded.hasRemaining() && channel.read(bounded) > 0) { /* bounded read */ }
            require(bounded.position() == SEALED_BYTES)
            try { bounded.array().copyOf(SEALED_BYTES) } finally { bounded.array().fill(0) }
        }
    }

    private fun replace(key: String, bytes: ByteArray, landed: () -> Unit) {
        Files.createDirectories(directory)
        require(!Files.isSymbolicLink(directory) && Files.isDirectory(directory, NOFOLLOW_LINKS))
        Files.setPosixFilePermissions(directory, PosixFilePermissions.fromString("rwx------"))
        val temporary = directory.resolve(".$key.tmp")
        Files.deleteIfExists(temporary)
        try {
            FileChannel.open(temporary, CREATE_NEW, WRITE, NOFOLLOW_LINKS).use { channel ->
                Files.setPosixFilePermissions(temporary, PosixFilePermissions.fromString("rw-------"))
                val buffer = ByteBuffer.wrap(bytes)
                while (buffer.hasRemaining()) channel.write(buffer)
                channel.force(true)
            }
            Files.move(temporary, directory.resolve(key), ATOMIC_MOVE, REPLACE_EXISTING)
            landed()
            syncDirectory(directory)
        } finally { Files.deleteIfExists(temporary) }
    }

    companion object {
        const val CAP = 20
        const val SEALED_BYTES = 211
        /** 9999-12-31 as a local epoch day; the same bound Rust enforces. */
        const val MAX_DAY = 2_932_896L
        private val worker = ThreadPoolExecutor(1, 1, 0L, TimeUnit.MILLISECONDS, ArrayBlockingQueue(64),
            { task -> Thread(task, "vault-security-events").apply { isDaemon = true } }, ThreadPoolExecutor.AbortPolicy())
        @Volatile private var instance: WalletSecurityLog? = null
        @Synchronized fun forApp(context: Context): WalletSecurityLog = instance ?: WalletSecurityLog(
            context.noBackupFilesDir.toPath().resolve("security-log")
        ).also {
            instance = it
            it.discard(context.noBackupFilesDir.toPath().resolve("security-log-v1"))
        }
        private fun forceDirectory(directory: Path) { FileChannel.open(directory, READ).use { it.force(true) } }
        /** The device's local calendar date, counted in days from 1970-01-01. */
        fun localEpochDay(clock: java.time.Clock = java.time.Clock.systemDefaultZone()): Long =
            LocalDate.now(clock).toEpochDay()
        /** The generation an extra-word ticket carries; Rust refuses it once that context closes. */
        fun hiddenBinding(session: String): ByteArray =
            nativeOperation(32, ByteArray(0), ByteArray(0), session, ByteArray(0)).also { require(it.size == 8) }
        fun isCurrent(session: String, walletId: ByteArray): Boolean =
            runCatching { nativeOperation(25, ByteArray(0), ByteArray(0), session, walletId).isEmpty() }.getOrDefault(false)

        /** Plaintext from Rust: `[1][rows]` then `[kind][day u32 BE][count]` per row, newest first. */
        internal fun decode(plain: ByteArray): List<SecurityLogEvent> = try {
            val buffer = ByteBuffer.wrap(plain)
            require(buffer.remaining() >= 2 && buffer.get().toInt() == 1)
            val rows = buffer.get().toInt()
            require(rows in 0..CAP && buffer.remaining() == rows * 6)
            List(rows) {
                val kind = SecurityEventKind.from(buffer.get().toInt()) ?: error("Invalid local event kind")
                val day = buffer.int
                val count = buffer.get().toInt() and 255
                require(day in 0..MAX_DAY && count in 1..255)
                SecurityLogEvent(kind, day, count)
            }
        } finally { plain.fill(0) }

        private fun nativeOperation(command: Int, stored: ByteArray, value: ByteArray, session: String, walletId: ByteArray): ByteArray {
            require(session.length == 16 && session.all { it in '0'..'9' || it in 'a'..'f' })
            val token = session.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
            try {
                return WalletNative.call(command, ByteArray(0), ByteArray(0), ByteArray(0),
                    ByteArray(0), stored, value, token, walletId).use {
                    check(it.outcome == 0)
                    it.extra.copyOf()
                }
            } finally { token.fill(0) }
        }
        private fun key(walletId: ByteArray): String {
            require(walletId.size == 16)
            val digest = MessageDigest.getInstance("SHA-256")
            digest.update("vizor-vault-security-log-v1".toByteArray(Charsets.US_ASCII))
            return digest.digest(walletId).joinToString("") { "%02x".format(it.toInt() and 255) }
        }
    }
}

internal object SecurityLogSource {
    /** Name and picture changes are not security settings and are not recorded. */
    val methods = setOf("finishSharedSpend", "oneTimeAddressVerificationSet", "autoLockSet",
        "launchVaultPasscodeChange", "configureVaultBiometrics", "configureVaultSigningSettings")
    fun event(method: String, arguments: Any?, response: Any?, previousEnabled: Boolean? = null, eligibleAtStart: Boolean = true, previousDelaySeconds: Int? = null): SecurityEventKind? {
        if (!eligibleAtStart) return null
        val value = response as? Map<*, *> ?: return null
        val args = arguments as? Map<*, *>
        return when (method) {
            "autoLockSet" -> if (AutoLockDelay.valid(previousDelaySeconds) &&
                args?.keys == setOf("version", "delaySeconds") && args["version"] is Int && args["version"] == 1 &&
                AutoLockDelay.valid(args["delaySeconds"]) && value.keys == args.keys &&
                value["version"] is Int && value["version"] == 1 && value["delaySeconds"] is Int &&
                value["delaySeconds"] == args["delaySeconds"] && value["delaySeconds"] != previousDelaySeconds)
                SecurityEventKind.SETTINGS else null
            "finishSharedSpend" -> if (value["phase"] == "response") SecurityEventKind.SIGNED else null
            "launchVaultPasscodeChange" -> if (value["status"] == "changed") SecurityEventKind.SETTINGS else null
            "configureVaultBiometrics", "configureVaultSigningSettings" ->
                if (value["status"] == "configured") SecurityEventKind.SETTINGS else null
            "oneTimeAddressVerificationSet" -> if (previousEnabled != null && value["enabled"] is Boolean &&
                value["enabled"] == args?.get("enabled") && previousEnabled != value["enabled"]) SecurityEventKind.SETTINGS else null
            else -> null
        }
    }
    /** Only the known mutation successor is accepted; lock/reopen cannot adopt a late reply. */
    fun completionSession(method: String, initial: String?, response: Any?): String? {
        if (initial == null) return null
        if (method != "launchVaultPasscodeChange") return initial
        val epoch = initial.chunked(2).reversed().joinToString("").toULongOrNull(16) ?: return null
        if (epoch == ULong.MAX_VALUE) return null
        return (0..7).joinToString("") { "%02x".format(((epoch + 1uL) shr (it * 8)).toInt() and 255) }
    }
    fun request(arguments: Any?, signal: Boolean): Pair<String, SecurityEventKind?>? {
        val fields = arguments as? Map<*, *> ?: return null
        if (fields["version"] !is Int || fields["version"] != 1 ||
            fields.keys != (if (signal) setOf("version", "session", "kind") else setOf("version", "session"))) return null
        val session = fields["session"] as? String ?: return null
        if (session.length != 16 || session.any { it !in '0'..'9' && it !in 'a'..'f' } || session.all { it == '0' }) return null
        val kind = if (signal) SecurityEventKind.from(fields["kind"] as? Int ?: return null) ?: return null else null
        if (signal && kind !in setOf(SecurityEventKind.NETWORK, SecurityEventKind.IGNORED)) return null
        return session to kind
    }
}

/**
 * Wrong PIN or password entries reported by successful checks and not yet written. The count
 * lives in process memory only, outside any Activity, until the standard vault's log is
 * reachable; later reports add to it, saturating at 255.
 */
internal object ClearedFailureReports {
    @Volatile var listener: (() -> Unit)? = null
    private var pending = 0
    fun publish(count: Int) {
        synchronized(this) { pending = minOf(255, pending + count) }
        runCatching { listener?.invoke() }
    }
    @Synchronized fun pending(): Int = pending
    @Synchronized fun take(): Int = pending.also { pending = 0 }
    /** Puts back a taken count whose write did not happen, without asking for another write. */
    @Synchronized fun restore(count: Int) { pending = minOf(255, pending + count) }
}
