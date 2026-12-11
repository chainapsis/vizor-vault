package com.keplr.vizor.vault

import java.nio.ByteBuffer

/// Borrows the coordinator's exact native-only result. No complete phrase is
/// materialized; the word-display packet builder resolves one public
/// dictionary word at a time for the Flutter display exception.
internal class AndroidPhraseWords(
    private val packet: ByteArray,
) : AutoCloseable {
    private var closed = false
    init {
        try { validate(packet) } catch (failure: Exception) { packet.fill(0); throw failure }
    }
    fun wordIndex(position: Int): Int? {
        if (closed || position !in 0..23) return null
        val offset = 4 + position * 2
        return (packet[offset].toInt() and 255) * 256 + (packet[offset + 1].toInt() and 255)
    }
    override fun close() { closed = true; packet.fill(0) }

    companion object {
        fun validate(packet: ByteArray) {
            if (packet.size != 52) throw VaultFailure(VaultFailureCode.NATIVE)
            val status = ByteBuffer.wrap(packet).int
            if (status != 0) {
                if ((4..51).any { packet[it] != 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
                throw VaultFailure(if (status == 5) VaultFailureCode.EXPIRED else VaultFailureCode.NATIVE)
            }
            if ((0..23).any { position ->
                val offset = 4 + position * 2
                (packet[offset].toInt() and 255) * 256 + (packet[offset + 1].toInt() and 255) >= 2048
            }) throw VaultFailure(VaultFailureCode.NATIVE)
        }
    }
}

internal fun consumeRecoveryDictionary(packet: ByteArray): List<String> {
    try {
        if (packet.size !in 5..(4 + 20 * 1024) || ByteBuffer.wrap(packet).int != 0) throw VaultFailure(VaultFailureCode.NATIVE)
        val words = String(packet, 4, packet.size - 4, Charsets.US_ASCII).trimEnd('\n').split('\n')
        if (words.size != 2048 || words.toSet().size != 2048 || words != words.sorted() ||
            words.any { it.length !in 1..8 || it.any { c -> c !in 'a'..'z' } }) throw VaultFailure(VaultFailureCode.NATIVE)
        return words
    } finally { packet.fill(0) }
}
