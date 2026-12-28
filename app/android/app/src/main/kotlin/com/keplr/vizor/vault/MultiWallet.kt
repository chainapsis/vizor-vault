package com.keplr.vizor.vault

import android.content.Context
import android.os.SystemClock
import android.provider.Settings
import java.nio.ByteBuffer
import java.nio.ByteOrder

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
    /** The token must be gone; unchanged, committed-changed and unknown all mean released. */
    fun release(token: ByteArray): Boolean
    /** Null means the call failed or carried no settlement byte (never proof). */
    fun cancelChange(token: ByteArray): Int?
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
        val source = packet.packetReader()
        if (source.int != 0) throw VaultFailure(VaultFailureCode.NATIVE)
        val outcome = source.int
        val wait = source.long
        if (outcome !in 0..9 || wait < 0) throw VaultFailure(VaultFailureCode.NATIVE)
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

    private fun cancelSettlement(token: ByteArray): Pair<Int, Int>? {
        if (token.size != 32 || token.all { it == 0.toByte() }) return 0 to WalletSettlementResult.UNCHANGED
        val deadline = protectedActionDeadline(SystemClock.elapsedRealtime(), VaultLimits.CLEANUP_MS) ?: return null
        while (true) {
            call(10, *WalletPackets.cancel(token)).use { reply ->
                if (reply.outcome != 7) {
                    if (reply.outcome != 0 || reply.extra.size != 1) return null
                    return reply.outcome to (reply.extra[0].toInt() and 255)
                }
            }
            if (SystemClock.elapsedRealtime() >= deadline) return null
            Thread.sleep(10)
        }
    }

    override fun release(token: ByteArray): Boolean {
        val settlement = try { cancelSettlement(token) } catch (_: Exception) { null } ?: return false
        val (outcome, result) = settlement
        return outcome == 0 && (result == WalletSettlementResult.UNCHANGED ||
            result == WalletSettlementResult.COMMITTED_CHANGED || result == WalletSettlementResult.UNKNOWN_HANDLE)
    }

    override fun cancelChange(token: ByteArray): Int? = try {
        cancelSettlement(token)?.takeIf { it.first == 0 }?.second
    } catch (_: Exception) {
        null
    }

    override fun lock(): Boolean = call(6, *WalletPackets.lock()).use { reply ->
        when (reply.outcome) {
            0 -> true
            7 -> false
            else -> throw walletRefusal(reply)
        }
    }
}

internal fun walletRefusal(outcome: Int, waitMs: Long): VaultFailure = when (outcome) {
    1 -> VaultFailure(VaultFailureCode.PASSCODE_MISMATCH, waitMs = waitMs)
    2 -> VaultFailure(VaultFailureCode.PASSCODE_UNAVAILABLE)
    3 -> VaultFailure(VaultFailureCode.WALLET_FULL)
    4 -> VaultFailure(VaultFailureCode.PASSCODE_DELAYED, waitMs = waitMs)
    6 -> VaultFailure(VaultFailureCode.CANCELLED)
    7 -> VaultFailure(VaultFailureCode.BUSY)
    8 -> VaultFailure(VaultFailureCode.INVALID_INPUT)
    9 -> VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
    else -> VaultFailure(VaultFailureCode.STORAGE)
}

internal fun walletRefusal(reply: WalletReply): VaultFailure = walletRefusal(reply.outcome, reply.waitMs)

/**
 * Transfers the exact selected-wallet action into Rust's post-lock setup
 * permission. A pending reply only polls the drain started by this call.
 */
internal fun WalletNativeClient.beginAdditionTransfer(
    current: () -> Boolean,
    now: () -> Long = SystemClock::elapsedRealtime,
    pause: (Long) -> Unit = Thread::sleep,
) {
    val deadline = protectedActionDeadline(now(), VaultLimits.CLEANUP_MS) ?: throw VaultFailure(VaultFailureCode.STORAGE)
    while (true) {
        if (!current()) throw VaultFailure(VaultFailureCode.CANCELLED)
        call(17, *WalletPackets.additionBegin()).use { reply ->
            when (reply.outcome) {
                0 -> return
                7 -> if (now() >= deadline) throw VaultFailure(VaultFailureCode.STORAGE)
                else -> throw walletRefusal(reply)
            }
        }
        pause(10)
    }
}

/** Claims the one pending Rust permission for the first occupied recovery entry. */
internal fun WalletNativeClient.claimAdditionRecovery(): ByteArray {
    call(18, *WalletPackets.additionClaim()).use { reply ->
        if (reply.outcome != 0) throw walletRefusal(reply)
        if (reply.extra.size != 8) throw VaultFailure(VaultFailureCode.STORAGE)
        return reply.extra.copyOf()
    }
}

/** Finishes generic Lock without allowing a stale owner to reach a successor. */
internal fun WalletNativeClient.lockUntilSettled(
    current: () -> Boolean = { true },
    now: () -> Long = SystemClock::elapsedRealtime,
    pause: (Long) -> Unit = Thread::sleep,
) {
    val deadline = protectedActionDeadline(now(), VaultLimits.CLEANUP_MS) ?: throw VaultFailure(VaultFailureCode.STORAGE)
    while (true) {
        if (!current()) throw VaultFailure(VaultFailureCode.CANCELLED)
        if (lock()) return
        if (now() >= deadline) throw VaultFailure(VaultFailureCode.STORAGE)
        pause(10)
    }
}
