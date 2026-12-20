package com.keplr.vizor.vault

import java.nio.BufferUnderflowException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class NativePacketReaderTest {
    @Test fun windowPreservesSignedFieldsBoundsAndOwnerErasure() {
        val packet = byteArrayOf(9, -128, 0, 0, 1, 2)
        val cursor = packet.packetReader(1, 4)
        assertEquals(1, cursor.position())
        assertEquals(Int.MIN_VALUE + 1, cursor.int)
        assertThrows(BufferUnderflowException::class.java) { cursor.get() }
        packet.fill(0)
        assertEquals(0, cursor.getInt(1))
        assertThrows(IndexOutOfBoundsException::class.java) { packet.packetReader(3, 4) }
    }
}
