package com.keplr.vizor.vault

import android.os.SystemClock

/** Original native QR result, retained once under the same reveal owner and original expiry. */
internal class AccountRevealObservationOwner(
    val id: String,
    private val engine: Any,
    private val current: () -> Boolean,
    private val now: () -> Long = SystemClock::elapsedRealtime,
) : AutoCloseable {
    private var display: ByteArray? = null
    private var lifetime: AndroidQrLifetime? = null
    private var consumed = false
    private var closed = false

    fun completed(value: Map<*, *>, lease: AndroidQrLifetime) {
        if (closed || consumed || display != null || !current()) throw VaultFailure(VaultFailureCode.CANCELLED)
        if (value.keys != setOf("version", "id", "display", "lifetime") ||
            value["version"] !is Int || value["version"] != 1 || value["id"] != id)
            throw VaultFailure(VaultFailureCode.NATIVE)
        lease.failure(now())?.let { throw VaultFailure(it) }
        val bytes = value["display"] as? ByteArray ?: throw VaultFailure(VaultFailureCode.NATIVE)
        display = bytes.copyOf()
        lifetime = lease
    }

    /** Transfers the native-owned display to this one synchronous purpose reply. */
    fun read(candidate: Any?): Map<String, Any> {
        if (candidate !== engine) throw VaultFailure(VaultFailureCode.CANCELLED)
        if (closed || consumed || !current()) { close(); throw VaultFailure(VaultFailureCode.CANCELLED) }
        val lease = lifetime ?: throw VaultFailure(VaultFailureCode.BUSY)
        lease.failure(now())?.let { close(); throw VaultFailure(it) }
        val remaining = lease.channelValue(now()) ?: run { close(); throw VaultFailure(VaultFailureCode.EXPIRED) }
        val bytes = display ?: throw VaultFailure(VaultFailureCode.CANCELLED)
        consumed = true
        display = null
        return mapOf("version" to 1, "id" to id, "display" to bytes, "lifetime" to remaining)
    }

    override fun close() {
        closed = true
        display?.fill(0)
        display = null
        lifetime = null
    }
}
