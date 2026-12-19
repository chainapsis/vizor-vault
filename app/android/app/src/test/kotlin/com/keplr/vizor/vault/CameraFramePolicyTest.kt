package com.keplr.vizor.vault

import java.io.File
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CameraFramePolicyTest {
    private fun sharedBoundary(kind: String): List<String> {
        val fixture = generateSequence(File(".").canonicalFile) { it.parentFile }
            .map { File(it, "fixtures/qr-transport-boundaries.tsv") }
            .first { it.isFile }
        return fixture.readLines(Charsets.UTF_8)
            .filterNot { it.startsWith("#") }
            .map { it.split('\t') }
            .single { it[1] == kind }
    }

    @Test
    fun `shared mixed-case body is passed unchanged for Rust to refuse`() {
        val vector = sharedBoundary("mixed_case")
        val mixed = vector[6]
        val lower = mixed.lowercase()
        assertEquals("invalid_ur_framing", vector[3])
        assertEquals("invalid_ur_framing", vector[5])
        assertTrue(mixed.startsWith("ur:vv-round-request/"))
        assertFalse(mixed == lower)
        assertEquals(mixed, CameraFramePolicy.lowercaseUr(mixed))
        assertEquals(lower, CameraFramePolicy.lowercaseUr(mixed.uppercase()))
        assertNull(CameraFramePolicy.fragmentError(mixed))
        assertArrayEquals(mixed.encodeToByteArray(), CameraFramePolicy.nativePayload(
            CameraPurpose.REQUEST_REVIEW, "0a".repeat(32), mixed,
        ))
    }

    @Test
    fun `shared non-ASCII length vector cannot reach native parsing`() {
        val vector = sharedBoundary("non_ascii")
        val text = vector[6]
        assertEquals("invalid_ur_framing", vector[3])
        assertEquals("unsupported_request", vector[5])
        assertEquals(1500, vector[2].toInt())
        assertEquals(1500, text.length)
        assertEquals(4500, text.toByteArray(Charsets.UTF_8).size)
        assertTrue(text.length < CameraFramePolicy.MAX_FRAGMENT_BYTES)
        assertTrue(text.toByteArray(Charsets.UTF_8).size > CameraFramePolicy.MAX_FRAGMENT_BYTES)
        assertEquals("camera_invalid_fragment", CameraFramePolicy.fragmentError(text))
        assertEquals("camera_invalid_frame", CameraFramePolicy.channelError(text))
        assertNull(CameraFramePolicy.nativePayload(CameraPurpose.REQUEST_REVIEW, "0a".repeat(32), text))
    }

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
            CameraFramePolicy.nativePayload(CameraPurpose.REQUEST_REVIEW, handle, fragment),
        )
        assertNull(CameraFramePolicy.nativePayload(CameraPurpose.REQUEST_REVIEW, handle.uppercase(), fragment))
        assertNull(CameraFramePolicy.nativePayload(CameraPurpose.REQUEST_REVIEW, handle, "ur:test-request/한"))
        assertArrayEquals(
            "a".repeat(4096).encodeToByteArray(),
            CameraFramePolicy.nativePayload(CameraPurpose.REQUEST_REVIEW, handle, "a".repeat(4096)),
        )
        assertNull(CameraFramePolicy.nativePayload(CameraPurpose.REQUEST_REVIEW, handle, "a".repeat(4097)))
    }

}
