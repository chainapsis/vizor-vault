package com.keplr.vizor.vault

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class LiveQrCadenceTest {
    @Test fun keepsAnOwnedCopyOfBinaryFramesAndAddressBytes() {
        val raw = byteArrayOf(8, 1, 16, 4, 0, -1, -128)
        val owned = checkNotNull(cameraFrameBytes(raw))
        raw.fill(0)
        assertEquals(listOf<Byte>(8, 1, 16, 4, 0, -1, -128), owned.toList())
        assertEquals("u1test", cameraFrameBytes("u1test".encodeToByteArray())?.decodeToString())
        assertNull(cameraFrameBytes(byteArrayOf()))
    }

    @Test fun recoversOnEverySecondMissAndResetsAfterFastSuccess() {
        val cadence = LiveQrCadence()
        var attempts = 0
        repeat(10) { assertNull(cadence.decode(null) { attempts++; null }) }
        assertEquals(5, attempts)
        assertNull(cadence.decode(null) { error("first miss") })
        assertEquals("fast", cadence.decode("fast") { error("fast hit") })
        assertNull(cadence.decode(null) { error("first miss after hit") })
        assertEquals("recovered", cadence.decode(null) { "recovered" })
    }
}
