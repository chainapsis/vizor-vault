package com.keplr.vizor.vault

import java.nio.ByteBuffer

internal fun releaseStaleBiometricAuthorization(
    packet: ByteArray?,
    cancel: (ByteArray) -> Boolean,
): Boolean {
    if (packet == null) return true
    var token: ByteArray? = null
    return try {
        if (packet.size != 44) return false
        val source = ByteBuffer.wrap(packet)
        val status = source.int
        source.long
        token = ByteArray(32).also(source::get)
        if (status != 0) true
        else if (token.all { it == 0.toByte() }) false
        else cancel(token)
    } catch (_: Exception) {
        false
    } finally {
        token?.fill(0)
        packet.fill(0)
    }
}

internal class BiometricConfigurationAttemptState {
    private var pending = false
    private var deferredStatus: String? = null

    fun start() { check(!pending); pending = true }
    fun finish(): String? {
        pending = false
        return deferredStatus.also { deferredStatus = null }
    }
    fun settle(status: String): String? {
        if (!pending) return status
        if (deferredStatus == null) deferredStatus = status
        return null
    }
}
