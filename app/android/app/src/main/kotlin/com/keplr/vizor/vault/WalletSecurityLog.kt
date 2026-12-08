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
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

internal enum class SecurityEventKind(val tag: Int) {
    CREATED(1), RESTORED(2), SIGNED(3), WIFI(4), BLUETOOTH(5), CELLULAR(6), NETWORK(7), IGNORED(8), SETTINGS(9), SHARED_KEYS(10);
    companion object { fun from(tag: Int) = entries.singleOrNull { it.tag == tag } }
}
internal data class SecurityLogEvent(val kind: SecurityEventKind, val timestamp: Long) {
    fun channelValue(): Map<String, Any> = mapOf("kind" to kind.tag, "timestamp" to timestamp)
}

/** Encrypted, backup-excluded activity metadata; never an authorization or complete audit trail. */
internal class WalletSecurityLog(
    private val directory: Path,
    private val now: () -> Long = System::currentTimeMillis,
    private val schedule: (() -> Unit) -> Unit = { worker.execute(it) },
    private val crypt: (String, ByteArray, ByteArray, Boolean) -> ByteArray = ::nativeCrypt,
) {
    private val fileGate = Any()
    private val revision = AtomicLong()
    private val retired = mutableSetOf<String>()

    fun record(walletId: ByteArray, kind: SecurityEventKind, session: String, current: () -> Boolean) {
        val key = runCatching { key(walletId) }.getOrNull() ?: return
        val generation = revision.get()
        val timestamp = now()
        if (timestamp !in 0..MAX_TIME) return
        // Never wait for disk, a signing worker, or completion of this task.
        runCatching { schedule {
            synchronized(fileGate) {
                if (generation != revision.get() || key in retired || !current()) return@synchronized
                runCatching {
                    val events = (listOf(SecurityLogEvent(kind, timestamp)) + readKey(key, walletId, session)).take(CAP)
                    val plain = encode(events)
                    try {
                        val sealed = crypt(session, walletId, plain, true)
                        try { require(sealed.size == 211); replace(key, sealed) } finally { sealed.fill(0) }
                    } finally { plain.fill(0) }
                }
            }
        } }
    }

    fun readAsync(walletId: ByteArray, session: String, current: () -> Boolean = { true }, completion: (Result<List<SecurityLogEvent>>) -> Unit) {
        val key = key(walletId)
        try { schedule { completion(runCatching { synchronized(fileGate) {
            check(current())
            val events = readKey(key, walletId, session)
            check(current())
            events
        } }) } }
        catch (failure: Exception) { completion(Result.failure(failure)) }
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
            syncDirectory()
        }
    }

    /** Only the caller's exact unchanged-document cancellation may release this fence. */
    fun releaseRetirement(walletId: ByteArray) {
        revision.incrementAndGet()
        synchronized(fileGate) { retired.remove(key(walletId)) }
    }

    private fun readKey(key: String, walletId: ByteArray, session: String): List<SecurityLogEvent> {
        check(key !in retired)
        if (!Files.exists(directory, NOFOLLOW_LINKS)) return emptyList()
        require(!Files.isSymbolicLink(directory) && Files.isDirectory(directory, NOFOLLOW_LINKS))
        val path = directory.resolve(key)
        if (!Files.exists(path, NOFOLLOW_LINKS)) return emptyList()
        require(Files.isRegularFile(path, NOFOLLOW_LINKS) && Files.size(path) == 211L)
        val encrypted = FileChannel.open(path, READ, NOFOLLOW_LINKS).use { channel ->
            val bounded = ByteBuffer.allocate(212)
            while (bounded.hasRemaining() && channel.read(bounded) > 0) { /* bounded read */ }
            require(bounded.position() == 211)
            bounded.array().copyOf(211)
        }
        try {
            require(encrypted.size == 211)
            val plain = crypt(session, walletId, encrypted, false)
            try {
                val buffer = ByteBuffer.wrap(plain)
                require(buffer.remaining() in 2..182 && buffer.get().toInt() == 1)
                val count = buffer.get().toInt()
                require(count in 0..CAP && buffer.remaining() == count * 9)
                return List(count) {
                    val kind = SecurityEventKind.from(buffer.get().toInt()) ?: error("Invalid local event kind")
                    val time = buffer.long
                    require(time in 0..MAX_TIME)
                    SecurityLogEvent(kind, time)
                }
            } finally { plain.fill(0) }
        } finally { encrypted.fill(0) }
    }

    private fun encode(events: List<SecurityLogEvent>): ByteArray =
        ByteBuffer.allocate(2 + events.size * 9).apply {
            put(1.toByte()); put(events.size.toByte())
            events.forEach { put(it.kind.tag.toByte()); putLong(it.timestamp) }
        }.array()

    private fun replace(key: String, bytes: ByteArray) {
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
            syncDirectory()
        } finally { Files.deleteIfExists(temporary) }
    }
    private fun syncDirectory() { FileChannel.open(directory, READ).use { it.force(true) } }

    companion object {
        const val CAP = 20
        private const val MAX_TIME = 8_640_000_000_000_000L
        private val worker = ThreadPoolExecutor(1, 1, 0L, TimeUnit.MILLISECONDS, ArrayBlockingQueue(64),
            { task -> Thread(task, "vault-security-events").apply { isDaemon = true } }, ThreadPoolExecutor.AbortPolicy())
        @Volatile private var instance: WalletSecurityLog? = null
        @Synchronized fun forApp(context: Context): WalletSecurityLog = instance ?: WalletSecurityLog(
            context.noBackupFilesDir.toPath().resolve("security-log-v1")
        ).also { instance = it }
        fun isCurrent(session: String, walletId: ByteArray): Boolean =
            runCatching { nativeOperation(session, walletId, ByteArray(0), 25).isEmpty() }.getOrDefault(false)
        private fun nativeCrypt(session: String, walletId: ByteArray, bytes: ByteArray, seal: Boolean): ByteArray =
            nativeOperation(session, walletId, bytes, if (seal) 23 else 24)
        private fun nativeOperation(session: String, walletId: ByteArray, bytes: ByteArray, command: Int): ByteArray {
            require(session.length == 16 && session.all { it in '0'..'9' || it in 'a'..'f' })
            val token = session.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
            try {
                return WalletNative.call(command, ByteArray(0), ByteArray(0), ByteArray(0),
                    ByteArray(0), bytes, ByteArray(0), token, walletId).use {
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
    val methods = setOf("finishSharedSpend", "vaultPresentationWrite", "vaultAvatarWrite",
        "qrAutoCloseSet", "oneTimeAddressVerificationSet", "autoLockSet", "pqTransparentSigningSet", "launchVaultPasscodeChange", "configureVaultBiometrics")
    fun event(method: String, arguments: Any?, response: Any?, previousEnabled: Boolean? = null, metadataChanged: Boolean = true, eligibleAtStart: Boolean = true, previousDelaySeconds: Int? = null, publicKeys: Boolean = false): SecurityEventKind? {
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
            "finishSharedSpend" -> if (value["phase"] != "response") null
                else if (publicKeys) SecurityEventKind.SHARED_KEYS else SecurityEventKind.SIGNED
            "vaultPresentationWrite", "vaultAvatarWrite" -> if (metadataChanged && value["version"] == 2 && value["session"] is String) SecurityEventKind.SETTINGS else null
            "launchVaultPasscodeChange" -> if (value["status"] == "changed") SecurityEventKind.SETTINGS else null
            "configureVaultBiometrics" -> if (value["status"] == "configured") SecurityEventKind.SETTINGS else null
            "qrAutoCloseSet" -> if (value["outcome"] == "committed" && value["retryRequired"] == false &&
                value["enabled"] is Boolean && value["enabled"] == args?.get("enabled")) SecurityEventKind.SETTINGS else null
            "oneTimeAddressVerificationSet", "pqTransparentSigningSet" -> if (previousEnabled != null && value["enabled"] is Boolean &&
                value["enabled"] == args?.get("enabled") && previousEnabled != value["enabled"]) SecurityEventKind.SETTINGS else null
            else -> null
        }
    }
    /** Only the known mutation successor is accepted; lock/reopen cannot adopt a late reply. */
    fun completionSession(method: String, initial: String?, response: Any?): String? {
        if (initial == null) return null
        if (method !in setOf("vaultPresentationWrite", "vaultAvatarWrite", "launchVaultPasscodeChange")) return initial
        val epoch = initial.chunked(2).reversed().joinToString("").toULongOrNull(16) ?: return null
        if (epoch == ULong.MAX_VALUE) return null
        val next = (0..7).joinToString("") { "%02x".format(((epoch + 1uL) shr (it * 8)).toInt() and 255) }
        if (method != "launchVaultPasscodeChange" && (response as? Map<*, *>)?.get("session") != next) return null
        return next
    }
    fun request(arguments: Any?, signal: Boolean): Pair<String, SecurityEventKind?>? {
        val fields = arguments as? Map<*, *> ?: return null
        if (fields["version"] !is Int || fields["version"] != 1 ||
            fields.keys != (if (signal) setOf("version", "session", "kind") else setOf("version", "session"))) return null
        val session = fields["session"] as? String ?: return null
        if (session.length != 16 || session.any { it !in '0'..'9' && it !in 'a'..'f' } || session.all { it == '0' }) return null
        val kind = if (signal) SecurityEventKind.from(fields["kind"] as? Int ?: return null) ?: return null else null
        if (signal && kind !in setOf(SecurityEventKind.WIFI, SecurityEventKind.BLUETOOTH, SecurityEventKind.CELLULAR,
                SecurityEventKind.NETWORK, SecurityEventKind.IGNORED)) return null
        return session to kind
    }
}
