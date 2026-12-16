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

internal fun walletRefusal(reply: WalletReply): VaultFailure = when (reply.outcome) {
    1 -> VaultFailure(VaultFailureCode.PASSCODE_MISMATCH, waitMs = reply.waitMs)
    2 -> VaultFailure(VaultFailureCode.PASSCODE_UNAVAILABLE)
    3 -> VaultFailure(VaultFailureCode.WALLET_FULL)
    4 -> VaultFailure(VaultFailureCode.PASSCODE_DELAYED, waitMs = reply.waitMs)
    6 -> VaultFailure(VaultFailureCode.CANCELLED)
    7 -> VaultFailure(VaultFailureCode.BUSY)
    8 -> VaultFailure(VaultFailureCode.INVALID_INPUT)
    else -> VaultFailure(VaultFailureCode.STORAGE)
}

private const val WALLET_OPERATION_DEADLINE_MS = 120_000L

/**
 * Transfers the exact selected-wallet action into Rust's post-lock setup
 * permission. A pending reply only polls the drain started by this call.
 */
internal fun WalletNativeClient.beginAdditionTransfer(
    current: () -> Boolean,
    now: () -> Long = SystemClock::elapsedRealtime,
    pause: (Long) -> Unit = Thread::sleep,
) {
    val deadline = now() + WALLET_OPERATION_DEADLINE_MS
    while (true) {
        if (!current()) throw VaultFailure(VaultFailureCode.CANCELLED)
        call(17).use { reply ->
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
    call(18).use { reply ->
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
    val deadline = now() + WALLET_OPERATION_DEADLINE_MS
    while (true) {
        if (!current()) throw VaultFailure(VaultFailureCode.CANCELLED)
        if (lock()) return
        if (now() >= deadline) throw VaultFailure(VaultFailureCode.STORAGE)
        pause(10)
    }
}
