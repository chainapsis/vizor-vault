package com.keplr.vizor.vault

import android.text.Editable
import java.nio.ByteBuffer
import java.nio.CharBuffer
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets

internal enum class AndroidPassphraseInputFailure { INVALID_INPUT, RESOURCE_LIMIT }

internal class AndroidPassphraseInputException(val reason: AndroidPassphraseInputFailure) : Exception()

internal class DirectPassphraseInput private constructor(
    val buffer: ByteBuffer,
    val length: Int,
) : AutoCloseable {
    override fun close() {
        buffer.clear()
        repeat(buffer.capacity()) { buffer.put(0) }
        buffer.clear()
    }

    companion object {
        internal const val MAX_PLATFORM_UTF16_UNITS = 1024

        fun encode(editable: Editable): DirectPassphraseInput {
            val length = editable.length
            if (length > MAX_PLATFORM_UTF16_UNITS) {
                throw AndroidPassphraseInputException(AndroidPassphraseInputFailure.RESOURCE_LIMIT)
            }
            val chars = CharArray(length)
            try { editable.getChars(0, length, chars, 0) }
            catch (failure: Exception) {
                chars.fill('\u0000')
                throw AndroidPassphraseInputException(AndroidPassphraseInputFailure.INVALID_INPUT)
            }
            return encodeOwned(chars)
        }

        internal fun encodeOwned(chars: CharArray): DirectPassphraseInput {
            try {
                val length = chars.size
                if (length > MAX_PLATFORM_UTF16_UNITS) {
                    throw AndroidPassphraseInputException(AndroidPassphraseInputFailure.RESOURCE_LIMIT)
                }
                val encoder = StandardCharsets.UTF_8.newEncoder()
                    .onMalformedInput(CodingErrorAction.REPORT)
                    .onUnmappableCharacter(CodingErrorAction.REPORT)
                val capacity = maxOf(1, kotlin.math.ceil(length * encoder.maxBytesPerChar()).toInt())
                val direct = ByteBuffer.allocateDirect(capacity)
                try {
                    val source = CharBuffer.wrap(chars)
                    val encoded = encoder.encode(source, direct, true)
                    if (encoded.isError) encoded.throwException()
                    val flushed = encoder.flush(direct)
                    if (flushed.isError) flushed.throwException()
                    if (source.hasRemaining()) {
                        throw AndroidPassphraseInputException(AndroidPassphraseInputFailure.INVALID_INPUT)
                    }
                    val bytes = direct.position()
                    direct.flip()
                    return DirectPassphraseInput(direct, bytes)
                } catch (failure: Exception) {
                    direct.clear()
                    repeat(direct.capacity()) { direct.put(0) }
                    direct.clear()
                    throw if (failure is AndroidPassphraseInputException) failure
                    else AndroidPassphraseInputException(AndroidPassphraseInputFailure.INVALID_INPUT)
                }
            } finally {
                chars.fill('\u0000')
            }
        }
    }
}
