package com.keplr.vizor.vault

import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction

/** Public synthetic fixture comparison only; never an account admission path. */
internal object AccountExportEvidence {
    private class Reader(val bytes: ByteArray) {
        var offset = 0
        fun head(major: Int): Int {
            check(offset < bytes.size)
            val first = bytes[offset++].toInt() and 255
            check(first ushr 5 == major)
            val additional = first and 31
            if (additional < 24) return additional
            val width = when (additional) { 24 -> 1; 25 -> 2; else -> error("Unbounded fixture head") }
            check(offset + width <= bytes.size)
            var value = 0
            repeat(width) { value = (value shl 8) or (bytes[offset++].toInt() and 255) }
            check(value >= if (width == 1) 24 else 256)
            return value
        }
        fun data(major: Int, maximum: Int): ByteArray {
            val size = head(major)
            check(size in 1..maximum && size <= bytes.size - offset)
            return bytes.copyOfRange(offset, offset + size).also { offset += size }
        }
    }
    data class Parsed(val identity: ByteArray, val name: String?)
    fun parse(bytes: ByteArray): Parsed {
        check(bytes.size in 1..4096)
        val reader = Reader(bytes)
        val count = reader.head(5)
        check(count in 5..6)
        val identity = ByteArrayOutputStream().apply { write(0xa5) }
        for (key in 2..6) {
            val start = reader.offset
            check(reader.head(0) == key)
            when (key) {
                2 -> check(reader.head(0) in 1..2)
                3 -> check(reader.head(0) == 0)
                4, 6 -> check(reader.data(2, 32).size == 32)
                5 -> {
                    check(reader.head(5) == 6)
                    for (tag in 2..7) {
                        check(reader.head(0) == tag)
                        when (tag) {
                            2, 7 -> check(reader.head(0) == 1)
                            4 -> check(reader.data(2, 65).size == 65)
                            else -> check(reader.data(2, 96).size == 96)
                        }
                    }
                }
            }
            identity.write(bytes, start, reader.offset - start)
        }
        val name = if (count == 6) {
            check(reader.head(0) == 21)
            text(reader.data(3, 64))
        } else null
        check(reader.offset == bytes.size)
        return Parsed(identity.toByteArray(), name)
    }
    private fun text(bytes: ByteArray): String = Charsets.UTF_8.newDecoder()
        .onMalformedInput(CodingErrorAction.REPORT)
        .onUnmappableCharacter(CodingErrorAction.REPORT)
        .decode(ByteBuffer.wrap(bytes)).toString()
    fun verify(actual: ByteArray, identityFixture: ByteArray, expectedName: String) {
        val exported = parse(actual)
        val fixture = parse(identityFixture)
        check(fixture.name == null)
        check(expectedName.isNotEmpty() && expectedName.toByteArray(Charsets.UTF_8).size <= 64)
        check(exported.identity.contentEquals(fixture.identity))
        check(exported.name == expectedName)
    }
}
