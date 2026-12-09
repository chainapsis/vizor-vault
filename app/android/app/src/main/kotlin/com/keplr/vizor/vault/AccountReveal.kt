package com.keplr.vizor.vault

internal object AccountReveal {
    fun parse(arguments: Any?): String? {
        val source = arguments as? Map<*, *> ?: return null
        if (source.keys != setOf("version", "id") || source["version"] !is Int || source["version"] != 1) return null
        val id = source["id"] as? String ?: return null
        return id.takeIf { it.length == 64 && it.all { c -> c in '0'..'9' || c in 'a'..'f' } }
    }

    fun validateOwnedDisplay(display: ByteArray, kind: String = "account"): ByteArray = try {
        validateDisplay(display, kind)
    } catch (failure: Throwable) {
        display.fill(0)
        throw failure
    }

    /** Status-prefixed Quantum-Safe address packet; always erases [packet]. */
    fun consumePqReceiveAddress(packet: ByteArray): ByteArray = try {
        if (packet.size < 4) throw VaultFailure(VaultFailureCode.NATIVE)
        val status = java.nio.ByteBuffer.wrap(packet).int
        if (status != 0) {
            if (packet.size != 4) throw VaultFailure(VaultFailureCode.NATIVE)
            throw VaultFailure(pqReceiveAddressFailure(status))
        }
        validateOwnedDisplay(packet.copyOfRange(4, packet.size), "pqReceiveAddress")
    } finally { packet.fill(0) }

    // Signing's refusals for the same statuses, with 7/14/15 as the receive-address export
    // reports them. 10 (display limit) has no neighbour mapping.
    fun pqReceiveAddressFailure(status: Int): VaultFailureCode = when (status) {
        1 -> VaultFailureCode.INVALID_INPUT
        3 -> VaultFailureCode.BINDING_MISMATCH
        4 -> VaultFailureCode.BUSY
        8 -> VaultFailureCode.SIGNING_FAILED
        9 -> VaultFailureCode.STORAGE
        11 -> VaultFailureCode.NETWORK_MISMATCH
        7, 14, 15 -> VaultFailureCode.UNAVAILABLE
        31 -> VaultFailureCode.PQ_TRANSPARENT_SIGNING_DISABLED
        else -> VaultFailureCode.NATIVE
    }

    fun validateDisplay(display: ByteArray, kind: String = "account"): ByteArray {
        // Rust serializes AccountDisplay deterministically with these first two
        // fields. Keeping this check byte-exact avoids reparsing a native-owned
        // QR frame array on the platform boundary and rejects error envelopes.
        val prefix = "{\"ok\":true,\"kind\":\"$kind\",".encodeToByteArray()
        if (display.size !in (prefix.size + 1)..(96 * 1024) ||
            !display.copyOfRange(0, prefix.size).contentEquals(prefix) ||
            display.last() != '}'.code.toByte()) {
            throw VaultFailure(VaultFailureCode.NATIVE)
        }
        return display
    }
}
