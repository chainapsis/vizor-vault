package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction

/** Public synthetic fixture comparison only; never an account admission path. */
internal object AccountExportEvidence {
    private class Reader(private val bytes: ByteArray) {
        var offset = 0
            private set

        private fun next(): Int {
            check(offset < bytes.size)
            return bytes[offset++].toInt() and 255
        }

        // All tags, lengths and scalar values in these fixtures fit two bytes.
        fun varint(): Int {
            val low = next()
            if (low < 128) return low
            val high = next()
            check(high in 1..127)
            return (low and 127) or (high shl 7)
        }

        private fun field(number: Int, length: IntRange): ByteBuffer {
            check(varint() == ((number shl 3) or 2))
            val size = varint()
            check(size in length && size <= bytes.size - offset)
            return ByteBuffer.wrap(bytes, offset, size).also { offset += size }
        }

        fun fixedBytes(number: Int, size: Int) { field(number, size..size) }

        fun viewingKey() {
            val key = field(5, 1..1024)
            while (key.hasRemaining()) check(key.get() >= 0)
        }

        fun hasName(): Boolean = offset < bytes.size && bytes[offset] == 0xaa.toByte()

        fun shieldedKeys() {
            check(varint() == ((25 shl 3) or 2) && varint() == 140)
            check(varint() == (1 shl 3) && varint() == 1)
            fixedBytes(2, 36)
            fixedBytes(3, 32)
            fixedBytes(4, 64)
        }

        fun text(number: Int, maximum: Int): String = try {
            Charsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(field(number, 1..maximum)).toString()
        } catch (_: CharacterCodingException) {
            error("Invalid fixture text")
        }
    }

    class Parsed(val identity: ByteArray, val name: String?)

    fun parse(bytes: ByteArray): Parsed {
        check(bytes.size in 1..2048)
        val reader = Reader(bytes)
        // Canonical Account Protobuf for the base identity. Index zero is omitted.
        check(reader.varint() == (2 shl 3) && reader.varint() in 1..2)
        reader.fixedBytes(4, 32)
        reader.viewingKey()
        reader.fixedBytes(6, 32)
        // Remove only the selected name. The unnamed fixture binds all of tag 25.
        val nameStart = reader.offset
        val name = if (reader.hasName()) reader.text(21, 64) else null
        val nameEnd = reader.offset
        if (reader.offset < bytes.size) reader.shieldedKeys()
        check(reader.offset == bytes.size)
        return Parsed(bytes.copyOf(nameStart) + bytes.copyOfRange(nameEnd, bytes.size), name)
    }

    fun verify(actual: ByteArray, identityFixture: ByteArray, expectedName: String) {
        val exported = parse(actual)
        val fixture = parse(identityFixture)
        check(fixture.name == null)
        check(expectedName.isNotEmpty() && expectedName.toByteArray(Charsets.UTF_8).size <= 64)
        check(exported.identity.contentEquals(fixture.identity))
        check(exported.name == expectedName)
    }
}
