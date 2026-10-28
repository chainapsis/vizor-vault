package com.chainapsis.seal

import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CameraAdmissionRegistryTest {
    private val firstHandle = "1".repeat(64)
    private val secondHandle = "2".repeat(64)

    @Test fun stoppingPhysicalCaptureCannotGainARecordOrTransferItsConsumer() {
        for (associateBeforeStop in listOf(true, false)) {
            val registry = CameraAdmissionRegistry()
            assertTrue(registry.beginScan(firstHandle, CameraPurpose.UNIFIED))
            val physical = registry.reserve(3, firstHandle)!!
            val record = ScanCaptureRecord(ScanCaptureSource(1, "3".repeat(64), firstHandle, 1, physical), object : ScanCaptureResources {
                override fun stop(record: ScanCaptureRecord) {}
                override fun releasePresentation(record: ScanCaptureRecord) {}
            })
            if (associateBeforeStop) assertTrue(registry.associateRecord(physical, record))
            registry.attach(physical, {}, { _ -> })
            registry.stopUnified(firstHandle) {}
            if (!associateBeforeStop) assertFalse(registry.associateRecord(physical, record))
            record.fence {}
            record.selectRequest(record.source, secondHandle, 1, 3, AndroidQrLifetime.Untimed, SelectedScanTransportBounds.SPEND)
            assertNull(registry.transferConsumer(physical, secondHandle))
            assertTrue(registry.isActive(physical))
        }
    }

    @Test fun unifiedStopJoinsTheRealCaptureAndStaleReceiptCannotRetireItsSuccessor() {
        val registry = CameraAdmissionRegistry()
        assertTrue(registry.beginScan(firstHandle, CameraPurpose.UNIFIED))
        val admission = checkNotNull(registry.reserve(1, firstHandle))
        var stopped: ((Result<CameraStopEvidence>) -> Unit)? = null
        var requested = 0
        assertTrue(registry.attach(admission, {}, { reply -> requested++; stopped = reply }))
        val replies = mutableListOf<UnifiedCaptureStop>()
        repeat(2) { registry.stopUnified(firstHandle) { replies.add(it.getOrThrow()) } }
        assertTrue(registry.release(admission))
        assertTrue(replies.isEmpty())
        org.junit.Assert.assertEquals(1, requested)
        checkNotNull(stopped).invoke(Result.success(CameraStopEvidence.CLOSED))
        org.junit.Assert.assertEquals(2, replies.size)
        org.junit.Assert.assertEquals(admission, replies.first().admission)
        assertTrue(registry.retireUnifiedStop(replies.first()))
        assertTrue(registry.beginScan(secondHandle, CameraPurpose.SHARED_SPEND))
        val successor = checkNotNull(registry.reserve(2, secondHandle))
        assertFalse(registry.retireUnifiedStop(replies.last()))
        assertTrue(registry.isActive(successor))
    }

    @Test fun unifiedCancellationBeforeAViewExistsRecordsOnlyNoCameraStartedEvidence() {
        val registry = CameraAdmissionRegistry()
        assertTrue(registry.beginScan(firstHandle, CameraPurpose.UNIFIED))
        var stopped: UnifiedCaptureStop? = null
        registry.stopUnified(firstHandle) { stopped = it.getOrThrow() }
        org.junit.Assert.assertEquals(CameraStopEvidence.NEVER_STARTED, stopped!!.evidence)
        assertNull(stopped!!.admission)
        assertTrue(registry.retireUnifiedStop(stopped!!))
    }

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
    @Test fun onlyTheExactLiveUnifiedAdmissionCanPrepareOneSnapshotBeforeStopping() {
        val registry = CameraAdmissionRegistry()
        assertTrue(registry.beginScan(firstHandle, CameraPurpose.UNIFIED))
        val source = registry.reserve(1, firstHandle)!!
        var copies = 0
        var stop: ((Result<CameraStopEvidence>) -> Unit)? = null
        assertTrue(registry.attach(source, {}, { stop = it }, { copies++; true }))
        assertFalse(registry.freezeUnified(source.copy(token = 90)))
        assertTrue(registry.freezeUnified(source)); org.junit.Assert.assertEquals(1, copies)
        registry.stopUnified(firstHandle) { }
        assertFalse(registry.freezeUnified(source)); org.junit.Assert.assertEquals(1, copies)
        stop!!.invoke(Result.success(CameraStopEvidence.CLOSED))
        registry.invalidate()?.invoke()
        assertFalse(registry.freezeUnified(source))
    }

    @Test fun stableCaptureChangesOnlyConsumerAndRetainsItsSlotUntilHiddenRelease() {
        val registry = CameraAdmissionRegistry()
        assertTrue(registry.beginScan(firstHandle, CameraPurpose.UNIFIED))
        val physical = registry.reserve(9, firstHandle)!!
        assertTrue(physical.generation > 0)
        val source = ScanCaptureSource(1, "3".repeat(64), firstHandle, 1, physical)
        val resources = object : ScanCaptureResources {
            override fun stop(record: ScanCaptureRecord) = Unit
            override fun releasePresentation(record: ScanCaptureRecord) = Unit
        }
        val record = ScanCaptureRecord(source, resources)
        assertTrue(registry.associateRecord(physical, record))
        record.fence {}
        record.selectRequest(source, secondHandle, 1, 2, AndroidQrLifetime.Untimed, SelectedScanTransportBounds.SPEND)
        val selected = registry.transferConsumer(physical, secondHandle)!!
        org.junit.Assert.assertEquals(physical.token, selected.token)
        org.junit.Assert.assertEquals(physical.viewId, selected.viewId)
        org.junit.Assert.assertEquals(physical.generation, selected.generation)
        assertFalse(registry.isActive(physical))
        assertTrue(registry.isActive(selected))
        org.junit.Assert.assertEquals(selected, registry.currentConsumer(physical))
        assertFalse(registry.complete(physical))
        assertFalse(registry.beginScan("4".repeat(64), CameraPurpose.UNIFIED))
        record.cancelSource(source) {}
        record.observeConcealed(source); record.observeEndpointRetired(source)
        record.observeUnbound(source); record.observeCameraClosed(source)
        record.observeChannelRetired(source); record.observeCaptureUseClosed(source)
        assertFalse(registry.complete(physical))
        assertTrue(record.acknowledgeHidden(source.id, secondHandle, "request"))
        assertTrue(registry.complete(physical))
        assertTrue(registry.beginScan(firstHandle, CameraPurpose.UNIFIED))
        val next = registry.reserve(9, firstHandle)!!
        assertTrue(next.generation > physical.generation)
        assertFalse(registry.complete(physical))
    }

}
