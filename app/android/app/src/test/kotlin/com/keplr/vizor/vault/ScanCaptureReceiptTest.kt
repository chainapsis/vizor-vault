package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class ScanCaptureReceiptTest {
    private fun admission(purpose: CameraPurpose = CameraPurpose.UNIFIED) =
        CameraAdmission(1, 2, "cc".repeat(32), 1, purpose)

    private fun source(purpose: CameraPurpose = CameraPurpose.UNIFIED): ScanCaptureSource {
        val physical = admission(purpose)
        return ScanCaptureSource(1, "aa".repeat(32), physical.handle, 1, physical)
    }

    private fun receipts(record: ScanCaptureRecord) {
        record.observeConcealed(record.source)
        record.observeEndpointRetired(record.source)
        record.observeUnbound(record.source)
        record.observeCameraClosed(record.source)
    }

    @Test fun receiptsWithoutCloseRequestStillCompleteAfterSuccessfulScan() {
        var appDrained = 0
        var released = 0
        val record = ScanCaptureRecord(source(), object : ScanCaptureResources {
            override fun stop(record: ScanCaptureRecord) = fail("a successful scan has no close request")
            override fun appWorkDrained(record: ScanCaptureRecord) {
                appDrained++
                record.observeChannelRetired(record.source)
                record.observeCaptureUseClosed(record.source)
            }
            override fun releasePresentation(record: ScanCaptureRecord) { released++ }
        })
        receipts(record)
        assertTrue(record.closedAndDrained)
        assertEquals(1, appDrained)
        assertFalse(record.presentationReleased)
    }

    @Test fun addressAdoptionFollowsReceiptsWithoutAnyLocalClosingPhase() {
        val record = ScanCaptureRecord(source(), object : ScanCaptureResources {
            override fun stop(record: ScanCaptureRecord) {}
            override fun appWorkDrained(record: ScanCaptureRecord) {
                record.observeChannelRetired(record.source)
                record.observeCaptureUseClosed(record.source)
            }
            override fun releasePresentation(record: ScanCaptureRecord) {}
        })
        // The final frame closed the camera and Rust reported receipts; nobody
        // called record.close(), which used to leave the old record SOURCE_ACTIVE.
        receipts(record)
        assertTrue(record.closedAndDrained)
        val selected = "dd".repeat(32)
        assertTrue(record.acknowledgeHidden(record.source.id, selected, "address"))
        assertTrue(record.presentationReleased)
    }

    @Test fun directSigningScanHiddenAckUsesReceiptsAndLivePurpose() {
        val record = ScanCaptureRecord(source(CameraPurpose.REQUEST_REVIEW), object : ScanCaptureResources {
            override fun stop(record: ScanCaptureRecord) {}
            override fun appWorkDrained(record: ScanCaptureRecord) {
                record.observeChannelRetired(record.source)
                record.observeCaptureUseClosed(record.source)
            }
            override fun releasePresentation(record: ScanCaptureRecord) {}
        })
        receipts(record)
        assertTrue(record.acknowledgeDirectHidden(record.source))
        assertTrue(record.presentationReleased)
    }

    @Test fun receiptsMayArriveBeforeCloseRequestAndResolveItsWaiter() {
        val record = ScanCaptureRecord(source(), object : ScanCaptureResources {
            override fun stop(record: ScanCaptureRecord) {}
            override fun appWorkDrained(record: ScanCaptureRecord) {
                record.observeChannelRetired(record.source)
                record.observeCaptureUseClosed(record.source)
            }
            override fun releasePresentation(record: ScanCaptureRecord) {}
        })
        receipts(record)
        var outcome: Result<Unit>? = null
        record.close { outcome = it }
        assertEquals(true, outcome?.isSuccess)
        assertTrue(record.closedAndDrained)
    }

    @Test fun multiPartRequestCloseRoutesToTheSelectedSigningHandle() {
        val selected = "ee".repeat(32)
        val lease = RustCameraLease(
            cameraId = 1, viewId = 2, handle = selected, ownerTicket = 99,
            consumerEpoch = 2, purpose = CameraPurpose.REQUEST_REVIEW,
        )
        val route = captureClosedRoute(lease)
        assertEquals(CameraPurpose.REQUEST_REVIEW, route.purpose)
        assertEquals(selected, route.handle)
        // The frozen source admission still says UNIFIED; routing must not use it.
        val frozen = CameraAdmission(1, 2, "cc".repeat(32), 1, CameraPurpose.UNIFIED)
        assertNotEquals(frozen.handle, route.handle)
        assertNotEquals(frozen.purpose, route.purpose)
    }

    @Test fun workFailureFactsNeverIncludeCleanupFault() {
        for (error in listOf("camera_invalid_frame", "camera_decode", "camera_permission", "camera_unavailable", "camera_timeout")) {
            assertEquals(0, cameraFailureFacts(error))
        }
    }
}
