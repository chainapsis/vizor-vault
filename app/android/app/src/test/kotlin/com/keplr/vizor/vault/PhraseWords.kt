package com.keplr.vizor.vault

// Synthetic setup packets for word-display ownership and erasure tests.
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
            val status = packet.packetReader().int
            if (status != 0) {
                if ((4..51).any { packet[it] != 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
                throw VaultFailure(VaultFailureCode.NATIVE)
            }
        }
    }
}
