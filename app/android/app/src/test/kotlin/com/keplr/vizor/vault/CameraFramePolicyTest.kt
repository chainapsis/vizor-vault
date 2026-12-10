package com.keplr.vizor.vault

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CameraFramePolicyTest {
    @Test
    fun `handle must be exact lowercase hex`() {
        assertTrue(CameraFramePolicy.isValidHandle("0a".repeat(32)))
        assertFalse(CameraFramePolicy.isValidHandle("0A".repeat(32)))
        assertFalse(CameraFramePolicy.isValidHandle("0a".repeat(31)))
        assertFalse(CameraFramePolicy.isValidHandle("z".repeat(64)))
    }

    @Test
    fun `fragment policy distinguishes resource limits from malformed input`() {
        assertNull(CameraFramePolicy.fragmentError("ur:test-request/abcd"))
        assertNull(CameraFramePolicy.fragmentError("a".repeat(4096)))
        assertEquals("camera_invalid_fragment", CameraFramePolicy.fragmentError(""))
        assertEquals(
            "camera_resource_limit",
            CameraFramePolicy.fragmentError("a".repeat(4097)),
        )
        assertEquals("camera_invalid_fragment", CameraFramePolicy.fragmentError("ur:test-request/한"))
        assertEquals("camera_invalid_frame", CameraFramePolicy.channelError(""))
        assertEquals("camera_invalid_frame", CameraFramePolicy.channelError("ur:test-request/한"))
        assertEquals("camera_resource_limit", CameraFramePolicy.channelError("a".repeat(4097)))
    }

    @Test
    fun `only a ur drawn in uppercase is lowercased`() {
        assertEquals("ur:test-request/1-2/abcd", CameraFramePolicy.lowercaseUr("UR:TEST-REQUEST/1-2/ABCD"))
        for (text in listOf("ur:test-request/ABCD", "Ur:TEST", "zcash:tmABC", "tmABC", "UR", "")) {
            assertEquals(text, CameraFramePolicy.lowercaseUr(text))
        }
    }

    @Test
    fun `shared spend sends exact bounded raw ur`() {
        val handle = "0a".repeat(32)
        val fragment = "ur:test-request/1-2/lpadamcscy"

        assertArrayEquals(
            fragment.encodeToByteArray(),
            CameraFramePolicy.nativePayload(CameraPurpose.SHARED_SPEND, handle, fragment),
        )
        assertNull(CameraFramePolicy.nativePayload(CameraPurpose.SHARED_SPEND, handle.uppercase(), fragment))
        assertNull(CameraFramePolicy.nativePayload(CameraPurpose.SHARED_SPEND, handle, "ur:test-request/한"))
        assertArrayEquals(
            "a".repeat(4096).encodeToByteArray(),
            CameraFramePolicy.nativePayload(CameraPurpose.SHARED_SPEND, handle, "a".repeat(4096)),
        )
        assertNull(CameraFramePolicy.nativePayload(CameraPurpose.SHARED_SPEND, handle, "a".repeat(4097)))
    }

}
