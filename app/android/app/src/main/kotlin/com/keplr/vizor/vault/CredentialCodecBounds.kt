package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.charset.StandardCharsets

/** Validate allocation sizes and the flat wire shape before the generic codec. */
internal object CredentialCodecBounds {
    fun methodName(message: ByteBuffer?): String? {
        val buffer = message?.asReadOnlyBuffer()?.order(ByteOrder.nativeOrder()) ?: return null
        return try { string(buffer) } catch (_: RuntimeException) { null }
    }

    fun methodCall(message: ByteBuffer?, maxKeys: Int = 6, maxInputBytes: Int = 64): Boolean = scan(message) { buffer ->
        string(buffer) != null && flatMap(buffer, maxKeys, maxInputBytes)
    }

    private fun scan(message: ByteBuffer?, inspect: (ByteBuffer) -> Boolean): Boolean {
        if (message == null || message.remaining() !in 1..CredentialOperationProtocol.maxEnvelopeBytes) return false
        val buffer = message.asReadOnlyBuffer().order(ByteOrder.nativeOrder())
        return try { inspect(buffer) && !buffer.hasRemaining() } catch (_: RuntimeException) { false }
    }

    private fun size(buffer: ByteBuffer, max: Int): Int? {
        val marker = buffer.get().toInt() and 255
        val count = when (marker) {
            254 -> buffer.char.code
            255 -> buffer.int
            else -> marker
        }
        return count.takeIf { it in 0..max }
    }

    private fun string(buffer: ByteBuffer): String? {
        if (buffer.get().toInt() != 7) return null
        val length = size(buffer, 64) ?: return null
        if (length > buffer.remaining()) return null
        val bytes = ByteArray(length)
        buffer.get(bytes)
        return String(bytes, StandardCharsets.UTF_8)
    }

    private fun flatMap(buffer: ByteBuffer, maxKeys: Int, maxInputBytes: Int): Boolean {
        if (buffer.get().toInt() != 13) return false
        val count = size(buffer, maxKeys) ?: return false
        val keys = HashSet<String>()
        repeat(count) {
            val key = string(buffer) ?: return false
            if (!keys.add(key) || !scalar(buffer, if (key == "primary" || key == "confirmation") maxInputBytes else 64)) return false
        }
        return true
    }

    private fun scalar(buffer: ByteBuffer, maxInputBytes: Int): Boolean {
      val tag = buffer.get().toInt()
      return when (tag) {
        0, 1, 2 -> true
        3 -> { buffer.int; true }
        4 -> { buffer.long; true }
        7, 8 -> {
            val length = size(buffer, if (tag == 8) maxInputBytes else 64)
            if (length == null || length > buffer.remaining()) false
            else { buffer.position(buffer.position() + length); true }
        }
        // No nested maps/lists, big integers or typed numeric arrays occur in
        // these closed requests. Reject them before codec allocation.
        else -> false
      }
    }
}
