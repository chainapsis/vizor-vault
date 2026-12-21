package com.keplr.vizor.vault

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LiveQrCadenceTest {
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

    @Test fun decodedFramePreservesLosslessBinaryQrBytesAndTextFallback() {
        val binary = byteArrayOf(0x08, 0x01, 0x10, 0x02, 0xFF.toByte(), 0x00, 0xFE.toByte())
        assertTrue(isBinaryQrFramePrefix(binary))
        val binFrame = QrDecodedFrame(rawBytes = binary, text = "\uFFFDcorrupted")
        assertArrayEquals(binary, binFrame.payloadBytes())

        val ur = "ur:vv-round-request/1-2/abc"
        assertFalse(isBinaryQrFramePrefix(ur.encodeToByteArray()))
        val textFrame = QrDecodedFrame(rawBytes = ur.encodeToByteArray(), text = ur)
        assertArrayEquals(ur.encodeToByteArray(), textFrame.payloadBytes())
    }
}
