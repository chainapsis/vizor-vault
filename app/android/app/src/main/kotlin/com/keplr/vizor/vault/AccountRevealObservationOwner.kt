package com.keplr.vizor.vault


/** Original native QR result, retained once under the same reveal owner. */
internal class AccountRevealObservationOwner(
    val id: String,
    private val engine: Any,
    private val current: () -> Boolean,
) : AutoCloseable {
    private var display: ByteArray? = null
    private var consumed = false
    private var closed = false

    fun completed(value: Map<*, *>) {
        if (closed || consumed || display != null || !current()) throw VaultFailure(VaultFailureCode.CANCELLED)
        if (value.keys != setOf("version", "id", "display") ||
            value["version"] !is Int || value["version"] != 1 || value["id"] != id)
            throw VaultFailure(VaultFailureCode.NATIVE)
        val bytes = value["display"] as? ByteArray ?: throw VaultFailure(VaultFailureCode.NATIVE)
        display = bytes.copyOf()
    }

    /** Transfers the native-owned display to this one synchronous purpose reply. */
    fun read(candidate: Any?): Map<String, Any> {
        if (candidate !== engine) throw VaultFailure(VaultFailureCode.CANCELLED)
        if (closed || consumed || !current()) { close(); throw VaultFailure(VaultFailureCode.CANCELLED) }
        val bytes = display ?: throw VaultFailure(VaultFailureCode.BUSY)
        consumed = true
        display = null
        return mapOf("version" to 1, "id" to id, "display" to bytes)
    }

    override fun close() {
        closed = true
        display?.fill(0)
        display = null
    }
}
