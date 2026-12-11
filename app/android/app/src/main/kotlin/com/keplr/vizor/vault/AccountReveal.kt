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

    /**
     * Status-prefixed packet of the account QR with Quantum storage keys; always erases
     * [packet]. Only an account display that says it carries the keys is accepted.
     */
    fun consumePqAccountQr(packet: ByteArray): ByteArray = try {
        if (packet.size < 4) throw VaultFailure(VaultFailureCode.NATIVE)
        val status = java.nio.ByteBuffer.wrap(packet).int
        if (status != 0) {
            if (packet.size != 4) throw VaultFailure(VaultFailureCode.NATIVE)
            throw VaultFailure(pqReceiveAddressFailure(status))
        }
        val display = packet.copyOfRange(4, packet.size)
        try {
            validateDisplay(display, "account")
            val suffix = QUANTUM_STORAGE_SUFFIX.encodeToByteArray()
            if (display.size < suffix.size ||
                !display.copyOfRange(display.size - suffix.size, display.size).contentEquals(suffix)) {
                throw VaultFailure(VaultFailureCode.NATIVE)
            }
            display
        } catch (failure: Throwable) {
            display.fill(0)
            throw failure
        }
    } finally { packet.fill(0) }

    /** Rust serializes this flag last, and only when the QR carries the keys. */
    private const val QUANTUM_STORAGE_SUFFIX = ",\"quantumStorage\":true}"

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
        32 -> VaultFailureCode.PQ_TRANSPARENT_SIGNING_DISABLED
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
