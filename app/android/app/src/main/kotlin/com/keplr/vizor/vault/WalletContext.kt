package com.keplr.vizor.vault

import java.nio.ByteBuffer

/** Value-free observation; it carries no native capability or private identity material. */
internal data class WalletContext(val kind: AndroidPassphraseContextKind, val generation: ULong) {
    fun fields(): Map<String, Any> = mapOf("kind" to kind.name.lowercase(), "generation" to generation.toString())
    companion object {
        fun consume(packet: ByteArray): WalletContext? = try {
            require(packet.size == 16)
            val source = ByteBuffer.wrap(packet)
            val status = source.int; val kind = source.int; val generation = source.long.toULong()
            if (status != 0) { require(generation == 0uL && (status == VaultStatusCode.PENDING && kind in 0..1 || kind == 0)); null }
            else {
                require(kind in 1..2 && generation != 0uL)
                WalletContext(if (kind == 1) AndroidPassphraseContextKind.BASE else AndroidPassphraseContextKind.PASSPHRASE, generation)
            }
        } finally { packet.fill(0) }
    }
}
