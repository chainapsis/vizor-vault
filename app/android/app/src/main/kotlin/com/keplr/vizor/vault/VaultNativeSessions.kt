package com.keplr.vizor.vault

import android.app.Activity
import java.nio.ByteBuffer

internal interface VaultNativeSessions {
    fun beginPhrase(): ByteArray
    fun renderAccount(account: ByteArray): ByteArray =
        NativeBridge.vaultRenderAccount(account)
    fun beginAccountExport(kind: Int, intent: ByteArray): ByteArray
    fun finishAccountExport(token: ByteArray): ByteArray = throw VaultFailure(VaultFailureCode.NATIVE)
    fun cancelAccountExport(token: ByteArray): Int
    fun beginPassphrase(): ByteArray = throw VaultFailure(VaultFailureCode.NATIVE)
    fun submitPassphrase(
        token: ByteArray,
        first: ByteBuffer,
        firstLength: Int,
        confirmation: ByteBuffer,
        confirmationLength: Int,
    ): Int = throw VaultFailure(VaultFailureCode.NATIVE)
    fun commitPassphrase(token: ByteArray): Int = throw VaultFailure(VaultFailureCode.NATIVE)
    fun cancelPassphrase(token: ByteArray): Int = throw VaultFailure(VaultFailureCode.NATIVE)
    fun sessionTransition(command: Int, nowMs: Long, ticket: Long): SessionTransitionResult =
        RustSessionTransitionDriver.call(command, nowMs, ticket)
    fun passphraseStatus(): ByteArray = ByteBuffer.allocate(16).putInt(14).putInt(0).putLong(0).array()
    fun abortDraft(token: ByteArray): Int
    fun cancelHandle(handle: ByteArray): Int
    fun reset(): Boolean
}

internal class VaultBeginRejection(status: Int) : Exception("native_begin_rejected") {
    val code = when (status) {
        11 -> VaultFailureCode.NETWORK_MISMATCH
        13 -> VaultFailureCode.RESOURCE_LIMIT
        19 -> VaultFailureCode.UNSUPPORTED_ADDRESS
        27 -> VaultFailureCode.EXTERNAL_SAPLING_RECIPIENT
        28 -> VaultFailureCode.ORCHARD_INFLOW
        29 -> VaultFailureCode.SAPLING_NEW_FUNDS
        30 -> VaultFailureCode.MIXED_PURPOSE
        20 -> VaultFailureCode.CONSENSUS_BRANCH_EXPIRY
        31 -> VaultFailureCode.EXPIRY_OUT_OF_RANGE
        21 -> VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED
        1 -> VaultFailureCode.INVALID_INPUT
        2 -> VaultFailureCode.NATIVE
        3 -> VaultFailureCode.BINDING_MISMATCH
        8 -> VaultFailureCode.SIGNING_FAILED
        4 -> VaultFailureCode.BUSY
        5 -> VaultFailureCode.EXPIRED
        7, 14, 15 -> VaultFailureCode.UNAVAILABLE
        22 -> VaultFailureCode.UNSUPPORTED_REQUEST
        23 -> VaultFailureCode.UNSUPPORTED_VERSION
        26 -> VaultFailureCode.ROUND_CONTINUATION_UNAVAILABLE
        else -> throw IllegalArgumentException("Unknown native begin status")
    }
}

internal class ActivityVaultNativeSessions(private val activity: Activity) : VaultNativeSessions {
    override fun sessionTransition(command: Int, nowMs: Long, ticket: Long) =
        ((activity as? MainActivity)?.sessionSelection?.driver
            ?: RustSessionTransitionDriver).call(command, nowMs, ticket)

    override fun beginPhrase() = consumeNativeBeginPacket(NativeBridge.beginPhraseReveal())
    override fun beginAccountExport(kind: Int, intent: ByteArray) =
        NativeBridge.vaultExportBegin(kind, intent)
    override fun finishAccountExport(token: ByteArray) = NativeBridge.vaultExportFinish(token)
    override fun cancelAccountExport(token: ByteArray) = NativeBridge.vaultExportCancel(token)
    override fun beginPassphrase() = consumeNativeBeginPacket(NativeBridge.passphraseBegin())
    override fun submitPassphrase(
        token: ByteArray,
        first: ByteBuffer,
        firstLength: Int,
        confirmation: ByteBuffer,
        confirmationLength: Int,
    ) = NativeBridge.passphraseSubmit(token, first, firstLength, confirmation, confirmationLength)
    override fun commitPassphrase(token: ByteArray) = NativeBridge.passphraseCommit(token)
    override fun cancelPassphrase(token: ByteArray) = NativeBridge.passphraseCancel(token)
    override fun passphraseStatus() = NativeBridge.passphraseStatus()
    override fun abortDraft(token: ByteArray) = NativeBridge.vaultAbort(token)
    override fun cancelHandle(handle: ByteArray) = NativeBridge.cancelNativeHandle(handle)
    override fun reset() = NativeBridge.resetOwner()
}

internal fun consumeNativeBeginPacket(packet: ByteArray): ByteArray {
    try {
        if (packet.size != 36) throw VaultFailure(VaultFailureCode.NATIVE)
        val status = ByteBuffer.wrap(packet).int
        if (status != 0) {
            if ((4 until packet.size).any { packet[it] != 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
            if (status == 9) throw VaultFailure(VaultFailureCode.STORAGE)
            throw VaultBeginRejection(status)
        }
        if ((4 until packet.size).all { packet[it] == 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
        return packet.copyOfRange(4, 36)
    } finally { packet.fill(0) }
}

internal data class NativeLease(val lease: ByteArray) : AutoCloseable {
    override fun close() = lease.fill(0)
}

internal fun consumeNativeLeasePacket(packet: ByteArray): NativeLease =
    NativeLease(consumeNativeBeginPacket(packet))

private fun displayFailure(status: Int): VaultFailureCode = when (status) {
    11 -> VaultFailureCode.NETWORK_MISMATCH
    13 -> VaultFailureCode.RESOURCE_LIMIT
    19 -> VaultFailureCode.UNSUPPORTED_ADDRESS
    27 -> VaultFailureCode.EXTERNAL_SAPLING_RECIPIENT
    28 -> VaultFailureCode.ORCHARD_INFLOW
    29 -> VaultFailureCode.SAPLING_NEW_FUNDS
    20 -> VaultFailureCode.CONSENSUS_BRANCH_EXPIRY
    31 -> VaultFailureCode.EXPIRY_OUT_OF_RANGE
    21 -> VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED
    1 -> VaultFailureCode.INVALID_INPUT
    3 -> VaultFailureCode.BINDING_MISMATCH
    8 -> VaultFailureCode.SIGNING_FAILED
    9 -> VaultFailureCode.STORAGE
    5 -> VaultFailureCode.EXPIRED
    22 -> VaultFailureCode.UNSUPPORTED_REQUEST
    23 -> VaultFailureCode.UNSUPPORTED_VERSION
    else -> VaultFailureCode.NATIVE
}

/** Account renderer metadata is unbound; exact export ownership is retained by its caller. */
internal fun consumeNativeAccountDisplayPacket(packet: ByteArray): ByteArray {
    try {
        if (packet.size !in 4..(4 + 96 * 1024)) throw VaultFailure(VaultFailureCode.NATIVE)
        val fields = ByteBuffer.wrap(packet)
        val status = fields.int
        if (status != 0) {
            if (packet.size != 4) throw VaultFailure(VaultFailureCode.NATIVE)
            throw VaultFailure(displayFailure(status))
        }
        return AccountReveal.validateOwnedDisplay(packet.copyOfRange(4, packet.size))
    } finally { packet.fill(0) }
}

internal enum class AndroidAccountExportKind(val nativeValue: Int) {
    ACCOUNT(1),
    RECEIVE_ADDRESS(2),
    PQ_RECEIVE_ADDRESS(3),
}

/** A Quantum-Safe reveal derived from the seed, by the read purpose its one-use grant is bound to. */
internal enum class AndroidPqReveal(val purpose: Byte) {
    /** The account QR with Quantum storage keys 0 and 1. */
    ACCOUNT_QR(6),
}

internal enum class AndroidPassphraseSubmitResult {
    ACCEPTED,
    INVALID_INPUT,
    RESOURCE_LIMIT,
    MISMATCH,
}

internal enum class AndroidPassphraseContextKind {
    BASE,
    PASSPHRASE,
    UNAVAILABLE,
}

internal fun decodeAccountExportIntent(id: String): ByteArray {
    if (id.length != 64 || id.all { it == '0' } || id.any { it !in '0'..'9' && it !in 'a'..'f' }) {
        throw VaultFailure(VaultFailureCode.NATIVE)
    }
    return ByteArray(32) { index ->
        val high = id[index * 2].digitToInt(16)
        val low = id[index * 2 + 1].digitToInt(16)
        ((high shl 4) or low).toByte()
    }
}

internal fun consumeNativeProductPacket(packet: ByteArray, maximumSize: Int): ByteArray {
    try {
        if (packet.size !in 4..(4 + maximumSize)) throw VaultFailure(VaultFailureCode.NATIVE)
        val status = ByteBuffer.wrap(packet).int
        if (status != 0) {
            if (packet.size != 4) throw VaultFailure(VaultFailureCode.NATIVE)
            throw VaultFailure(when (status) {
                4 -> VaultFailureCode.BUSY
                7, 14, 15 -> VaultFailureCode.UNAVAILABLE
                26 -> VaultFailureCode.ROUND_CONTINUATION_UNAVAILABLE
                else -> displayFailure(status)
            })
        }
        if (packet.size == 4) throw VaultFailure(VaultFailureCode.NATIVE)
        return packet.copyOfRange(4, packet.size)
    } finally { packet.fill(0) }
}
