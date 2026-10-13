package com.chainapsis.seal

import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CameraAdmissionRegistryTest {
    private val firstHandle = "1".repeat(64)
    private val secondHandle = "2".repeat(64)

    @Test
    fun `only the observed scan handle can reserve the single camera`() {
        val registry = CameraAdmissionRegistry()

        assertTrue(registry.beginScan(firstHandle, CameraPurpose.REQUEST_REVIEW))
        assertNull(registry.reserve(3, secondHandle))
        val first = registry.reserve(3, firstHandle)
        assertNotNull(first)
        assertNull(registry.reserve(4, firstHandle))
        assertNull(registry.reserve(4, secondHandle))
    }

    @Test
    fun `a reserved scan cannot be replaced before its camera view attaches`() {
        val registry = CameraAdmissionRegistry()
        assertTrue(registry.beginScan(firstHandle, CameraPurpose.REQUEST_REVIEW))
        assertFalse(registry.beginScan(secondHandle, CameraPurpose.REQUEST_REVIEW))
        assertFalse(registry.beginScan(firstHandle, CameraPurpose.REQUEST_REVIEW))
        assertNull(registry.clearHandle(secondHandle))
        assertNull(registry.reserve(5, secondHandle))
        val original = registry.reserve(5, firstHandle)!!
        assertTrue(registry.complete(original))
        assertTrue(registry.beginScan(secondHandle, CameraPurpose.REQUEST_REVIEW))
        assertNotNull(registry.reserve(6, secondHandle))
    }

    @Test
    fun `lifecycle invalidation closes once and rejects every stale callback`() {
        val registry = CameraAdmissionRegistry()
        var closes = 0
        assertTrue(registry.beginScan(firstHandle, CameraPurpose.REQUEST_REVIEW))
        val stale = registry.reserve(7, firstHandle)!!
        assertTrue(registry.attach(stale) { closes++ })

        registry.invalidate()?.invoke()

        assertFalse(registry.isActive(stale))
        assertFalse(registry.complete(stale))
        assertFalse(registry.release(stale))
        assertEqualsOnce(1, closes)
        assertNull(registry.reserve(8, firstHandle))

        assertTrue(registry.beginScan(secondHandle, CameraPurpose.REQUEST_REVIEW))
        val current = registry.reserve(8, secondHandle)!!
        assertTrue(registry.isActive(current))
        assertFalse(registry.complete(stale))
        assertTrue(registry.isActive(current))
    }

    @Test
    fun `wrong handle cleanup cannot close or clear the current camera`() {
        val registry = CameraAdmissionRegistry()
        var closes = 0
        assertTrue(registry.beginScan(firstHandle, CameraPurpose.REQUEST_REVIEW))
        val current = registry.reserve(11, firstHandle)!!
        assertTrue(registry.attach(current) { closes++ })

        assertNull(registry.clearHandle(secondHandle))
        assertTrue(registry.isActive(current))
        assertEqualsOnce(0, closes)

        registry.clearHandle(firstHandle)?.invoke()
        assertFalse(registry.isActive(current))
        assertEqualsOnce(1, closes)
    }

    @Test
    fun `completed camera releases local admission without closing review owner`() {
        val registry = CameraAdmissionRegistry()
        var closes = 0
        assertTrue(registry.beginScan(firstHandle, CameraPurpose.REQUEST_REVIEW))
        val current = registry.reserve(13, firstHandle)!!
        assertTrue(registry.attach(current) { closes++ })

        assertTrue(registry.complete(current))

        assertFalse(registry.isActive(current))
        assertEqualsOnce(0, closes)
        assertNull(registry.reserve(14, firstHandle))
    }

    private fun assertEqualsOnce(expected: Int, actual: Int) {
        org.junit.Assert.assertEquals(expected, actual)
    }
}
