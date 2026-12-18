package com.keplr.vizor.vault

internal object AccountReveal {
    fun parse(arguments: Any?): String? {
        val source = arguments as? Map<*, *> ?: return null
        if (source.keys != setOf("version", "id") || source["version"] !is Int || source["version"] != 1) return null
        val id = source["id"] as? String ?: return null
        return id.takeIf { it.length == 64 && it.all { c -> c in '0'..'9' || c in 'a'..'f' } }
    }

    /** The display Rust serialized, after its status. */
    fun consumeDisplay(packet: ByteArray, failure: (Int) -> VaultFailureCode): ByteArray = try {
        if (packet.size < 4) throw VaultFailure(VaultFailureCode.NATIVE)
        val status = java.nio.ByteBuffer.wrap(packet).int
        if (status != 0) throw VaultFailure(failure(status))
        packet.copyOfRange(4, packet.size)
    } finally { packet.fill(0) }
}
