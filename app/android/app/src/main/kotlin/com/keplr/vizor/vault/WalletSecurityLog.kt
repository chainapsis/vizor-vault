package com.keplr.vizor.vault

import android.content.Context
import android.os.Looper
import java.nio.ByteBuffer
import java.time.LocalDate
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/** One log row: local calendar day (days since 1970-01-01) and how many times it happened in a row. */
internal data class SecurityLogEvent(val kind: SecurityEventKind, val day: Int, val count: Int) {
    fun channelValue(): Map<String, Any> = mapOf("kind" to kind.tag, "day" to day, "count" to count)
}

/**
 * Thin serial-worker relay for Rust's security log owner (`VAULT_STORAGE_AREA_SECURITY_LOG`).
 * Rust owns selection, capture tickets, queue ordering, waiting cleared failures, delete
 * retirement and sealed file I/O. This class keeps only the dedicated worker, local calendar
 * day calculation, request parsing and plaintext row decoding.
 */
internal class WalletSecurityLog(
    private val directory: ByteArray,
    private val today: () -> Int = { localEpochDayInt() },
    private val schedule: (() -> Unit) -> Unit = { worker.execute(it) },
    private val installStorage: (ByteArray) -> Int = { NativeBridge.storageInstall(StorageArea.SECURITY_LOG, it) },
    private val flushNative: () -> Int = { NativeBridge.securityLogFlush() },
    private val readNative: (ByteArray, Int, Int) -> ByteArray? = { session, day, facts ->
        NativeBridge.securityLogRead(session, day, facts)
    },
) {
    @Volatile private var installed = false

    internal fun currentDay(): Int = today()

    @Synchronized
    fun ensureInstalled(): Boolean {
        if (installed) return true
        check(Looper.myLooper() != Looper.getMainLooper()) { "Security log install must run on the worker" }
        val status = runCatching { installStorage(directory) }.getOrDefault(VaultStatusCode.UNAVAILABLE)
        if (status == VaultStatusCode.OK || status == VaultStatusCode.PENDING) {
            installed = true
            return true
        }
        return false
    }

    /** Schedules a non-blocking drain of queued Rust writes on the dedicated log worker. */
    fun scheduleFlush() {
        runCatching {
            schedule {
                if (ensureInstalled()) {
                    runCatching { flushNative() }
                }
            }
        }
    }

    /**
     * Reads visible rows for `session` on the dedicated log worker. Delivers
     * `Result.success(events)` or `Result.failure(VaultFailure(CANCELLED | UNAVAILABLE))`.
     */
    fun readAsync(
        session: ByteArray,
        facts: Int,
        completion: (Result<List<SecurityLogEvent>>) -> Unit,
    ) {
        val copy = session.copyOf()
        val scheduled = runCatching {
            schedule {
                val outcome = try {
                    if (!ensureInstalled()) {
                        Result.failure(VaultFailure(VaultFailureCode.UNAVAILABLE))
                    } else {
                        val packet = readNative(copy, today(), facts)
                        try {
                            if (packet == null || packet.size < 4) {
                                Result.failure(VaultFailure(VaultFailureCode.UNAVAILABLE))
                            } else {
                                val status = ByteBuffer.wrap(packet, 0, 4).int
                                when (status) {
                                    VaultStatusCode.OK -> {
                                        val plain = packet.copyOfRange(4, packet.size)
                                        runCatching { decode(plain) }
                                            .recoverCatching { throw VaultFailure(VaultFailureCode.UNAVAILABLE) }
                                    }
                                    VaultStatusCode.VIEWING_STALE ->
                                        Result.failure(VaultFailure(VaultFailureCode.CANCELLED))
                                    else ->
                                        Result.failure(VaultFailure(VaultFailureCode.UNAVAILABLE))
                                }
                            }
                        } finally {
                            packet?.fill(0)
                        }
                    }
                } finally {
                    copy.fill(0)
                }
                completion(outcome)
            }
        }
        if (scheduled.isFailure) {
            copy.fill(0)
            completion(Result.failure(VaultFailure(VaultFailureCode.UNAVAILABLE)))
        }
    }

    companion object {
        private val worker = ThreadPoolExecutor(
            1, 1, 0L, TimeUnit.MILLISECONDS, ArrayBlockingQueue(64),
            { task -> Thread(task, "vault-security-events").apply { isDaemon = true } },
            ThreadPoolExecutor.AbortPolicy(),
        )

        @Volatile private var instance: WalletSecurityLog? = null

        @Synchronized
        fun forApp(context: Context): WalletSecurityLog = instance ?: WalletSecurityLog(
            context.applicationContext.noBackupFilesDir.toPath().resolve("security-log")
                .toString().toByteArray(Charsets.UTF_8),
        ).also {
            instance = it
            it.scheduleFlush()
        }

        /** The device's local calendar date, counted in days from 1970-01-01. */
        fun localEpochDay(clock: java.time.Clock = java.time.Clock.systemDefaultZone()): Long =
            LocalDate.now(clock).toEpochDay()

        /** Returns local epoch day in `0..SECURITY_LOG_MAX_DAY`, or `-1` (`u32::MAX`) if out of range. */
        fun localEpochDayInt(clock: java.time.Clock = java.time.Clock.systemDefaultZone()): Int {
            val day = localEpochDay(clock)
            return if (day in 0L..VaultLimits.SECURITY_LOG_MAX_DAY.toLong()) day.toInt() else -1
        }

        fun sessionBytes(session: String): ByteArray =
            session.chunked(2).map { it.toInt(16).toByte() }.toByteArray()

        /** Plaintext from Rust: `[1][rows]` then `[kind][day u32 BE][count]` per row, newest first. */
        internal fun decode(plain: ByteArray): List<SecurityLogEvent> = try {
            require(plain.size >= 2 && plain[0] == 1.toByte())
            val count = plain[1].toInt() and 255
            require(plain.size == 2 + count * 6)
            val buffer = ByteBuffer.wrap(plain, 2, plain.size - 2)
            List(count) {
                val kind = buffer.get().toInt() and 255
                SecurityLogEvent(
                    SecurityEventKind.entries.first { it.tag == kind },
                    buffer.int,
                    buffer.get().toInt() and 255,
                )
            }
        } finally {
            plain.fill(0)
        }
    }
}

internal object SecurityLogSource {
    /** Flutter channel argument validation only; Rust owns source selection and policy. */
    fun request(arguments: Any?, signal: Boolean): Pair<String, SecurityEventKind?>? {
        val fields = arguments as? Map<*, *> ?: return null
        if (fields["version"] !is Int || fields["version"] != 1 ||
            fields.keys != (if (signal) setOf("version", "session", "kind") else setOf("version", "session"))
        ) return null
        val session = fields["session"] as? String ?: return null
        if (session.length != 16 || session.any { it !in '0'..'9' && it !in 'a'..'f' } ||
            session.all { it == '0' }
        ) return null
        val kind = if (signal) setOf(SecurityEventKind.NETWORK, SecurityEventKind.IGNORED)
            .firstOrNull { it.tag == fields["kind"] } ?: return null else null
        return session to kind
    }
}
