package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class ScanCaptureAuthorityTest {
    private val source = ScanCaptureSource(1, "1".repeat(64), "2".repeat(64), 3,
        CameraAdmission(4, 5, "2".repeat(64), 6, CameraPurpose.UNIFIED))
    private val selected = "3".repeat(64)
    private class Resources : ScanCaptureResources {
        var stops = 0; var releases = 0
        var releasing: (ScanCaptureRecord) -> Unit = {}
        var finalizing: (ScanCaptureRecord) -> Unit = {}
        override fun stop(record: ScanCaptureRecord) { stops++ }
        override fun appWorkDrained(record: ScanCaptureRecord) { finalizing(record) }
        override fun releasePresentation(record: ScanCaptureRecord) { releases++; releasing(record) }
    }
    private val resources = Resources()
    private val record = ScanCaptureRecord(source, resources)
    private fun adopt(): SelectedScanBinding {
        var fenced = false
        record.fence { fenced = true }
        assertTrue(fenced)
        return record.selectRequest(source, selected, 1, 3, AndroidQrLifetime.Untimed, SelectedScanTransportBounds.SPEND)
    }
    private fun drained() {
        record.observeConcealed(source)
        record.observeEndpointRetired(source)
        record.observeUnbound(source)
        record.observeCameraClosed(source)
        record.observeChannelRetired(source)
        record.observeCaptureUseClosed(source)
    }

    @Test fun finalizerWaitsForRealCameraAndEveryAppDebtThenClosesUseBeforeSuccess() {
        val startup = record.admit(ScanCaptureDebt.STARTUP, 1)!!
        val worker = record.admit(ScanCaptureDebt.WORKER, 1)!!
        val main = worker.child(ScanCaptureDebt.MAIN)!!
        var finalized = 0
        var closed = false
        resources.finalizing = { owner ->
            finalized++
            assertFalse(owner.closedAndDrained)
            owner.observeChannelRetired(source)
            assertFalse(closed)
            owner.observeCaptureUseClosed(source)
        }
        record.close { closed = it.isSuccess }
        record.observeConcealed(source); record.observeEndpointRetired(source); record.observeUnbound(source)
        startup.close(); worker.close()
        record.observeCameraClosed(source)
        assertEquals(0, finalized)
        assertFalse(closed)
        main.close()
        assertEquals(1, finalized)
        assertTrue(closed)
        assertFalse(record.presentationReleased)
        record.observeCameraClosed(source)
        assertEquals(1, finalized)
    }

    @Test fun finalizerFailureCannotPublishAnAlreadyQueuedSuccessfulClose() {
        val worker = record.admit(ScanCaptureDebt.WORKER, 1)!!
        var successes = 0; var failures = 0
        resources.finalizing = { throw IllegalStateException("Finalization failed") }
        record.close { if (it.isSuccess) successes++ else failures++ }
        drained()
        assertEquals(0, successes + failures)
        worker.close()
        assertEquals(0, successes)
        assertEquals(1, failures)
        assertTrue(record.hasCleanupFault)
        assertFalse(record.closedAndDrained)
    }

    @Test fun fencingWaitsForEveryAdmittedOldEpochAndDoesNotStopTheCamera() {
        val worker = record.admit(ScanCaptureDebt.WORKER, 1)!!
        val delivery = worker.child(ScanCaptureDebt.MAIN)!!
        var fenced = false
        record.fence { fenced = true }
        assertNull(record.admit(ScanCaptureDebt.WORKER, 1))
        assertFalse(worker.canRun)
        worker.close()
        assertFalse(fenced)
        delivery.close()
        assertTrue(fenced)
        assertEquals(0, resources.stops)
        val key = record.selectRequest(source, selected, 1, 3, AndroidQrLifetime.Untimed, SelectedScanTransportBounds.SPEND)
        assertNotNull(record.selectedMailbox)
        assertEquals(2, key.consumerEpoch)
        assertNull(record.admit(ScanCaptureDebt.WORKER, 2))
        assertTrue(record.acknowledgeSelection(source, selected))
        assertNotNull(record.admit(ScanCaptureDebt.WORKER, 2))
    }

    @Test fun lostAdoptionReplySourceCancelJoinsExactCaptureDespiteStageAbsence() {
        adopt()
        var first = false; var duplicate = false
        assertTrue(record.cancelSource(source) { assertTrue(it.isSuccess); first = true })
        assertTrue(record.cancelSource(source) { duplicate = true })
        assertFalse(record.acknowledgeSelection(source, selected))
        assertEquals(1, resources.stops)
        assertFalse(first)
        record.observeCameraClosed(source)
        assertFalse(first)
        drained()
        assertTrue(first && duplicate)
        assertTrue(record.closedAndDrained)
        assertFalse(record.presentationReleased)
        assertEquals(0, resources.releases)
        assertTrue(record.acknowledgeHidden(source.id, selected, "request"))
        assertTrue(record.presentationReleased)
        assertEquals(1, resources.releases)
    }

    @Test fun preparedAddressCancellationConsumesItsSourceAliasAndNeedsTheRealHiddenAck() {
        record.close {}; drained()
        assertTrue(record.selectAddress(source, selected))
        assertNull(record.selectedMailbox)
        var joined = false
        record.cancelSelectedAddress(source, selected) { joined = it.isSuccess }
        assertTrue(joined)
        assertFalse(record.acknowledgeSelection(source, selected, "address"))
        assertEquals(0, resources.releases)
        assertTrue(record.acknowledgeCancelledHidden(source))
        assertTrue(record.presentationReleased); assertEquals(1, resources.releases)
    }

    @Test fun ackWinnerRejectsStaleSourceButSelectedCancelStillJoinsWithoutReleasingCustody() {
        val key = adopt()
        assertTrue(record.acknowledgeSelection(source, selected))
        assertFalse(record.cancelSource(source) { fail("Reconciled source closed selected") })
        var cancelled = false
        record.cancelSelected(key) { cancelled = true }
        assertFalse(cancelled)
        drained()
        assertTrue(cancelled)
        assertEquals(0, resources.releases)
        assertFalse(record.acknowledgeHidden(source.id, "4".repeat(64), "request"))
        assertFalse(record.acknowledgeHidden(source.id, selected, "address"))
        assertTrue(record.acknowledgeHidden(source.id, selected, "request"))
        assertEquals(1, resources.releases)
    }

    @Test fun closedAndAllOtherDebtDoNotHideOrReleaseBeforeTheLastImageProxyCloses() {
        val image = record.admit(ScanCaptureDebt.IMAGE, 1)!!
        var closed = false
        record.cancelSource(source) { closed = true }
        drained()
        assertFalse(closed)
        assertFalse(record.closedAndDrained)
        assertFalse(record.acknowledgeCancelledHidden(source))
        image.close()
        assertTrue(closed)
        assertTrue(record.acknowledgeCancelledHidden(source))
    }

    @Test fun wrongGenerationAndDuplicateLateCompletionsCannotRetireOrReopenARecord() {
        adopt()
        assertFalse(record.cancelSource(source.copy(generation = 99)) { fail("Wrong source joined") })
        record.close {}
        record.observeCameraClosed(source.copy(admission = source.admission.copy(generation = 99)))
        assertFalse(record.closedAndDrained)
        drained()
        assertTrue(record.acknowledgeHidden(source.id, selected, "request"))
        record.observeCameraClosed(source)
        assertEquals(1, resources.releases)
        assertNull(record.admit(ScanCaptureDebt.WORKER, 1))
    }

    @Test fun lostCloseReplyDoesNotLoseAnotherJoinerOrTheFirstRequestFailure() {
        adopt()
        record.noteFailure(VaultFailureCode.NETWORK_MISMATCH)
        record.noteFailure(VaultFailureCode.CANCELLED)
        record.cancelSource(source) { error("Synthetic dropped channel reply") }
        var joined = false
        record.cancelSource(source) { joined = true }
        drained()
        assertTrue(joined)
        assertEquals(VaultFailureCode.NETWORK_MISMATCH, record.failure)
        assertFalse(record.presentationReleased)
    }

    @Test fun presentationReleaseIsCommittedOnlyAfterSuccessAndFaultRetainsExactResources() {
        adopt()
        record.cancelSource(source) {}
        drained()
        resources.releasing = {
            assertFalse(it.presentationReleased)
            assertTrue(it.closedAndDrained)
            error("Synthetic release failure")
        }
        assertFalse(record.acknowledgeHidden(source.id, selected, "request"))
        assertFalse(record.presentationReleased)
        assertTrue(record.hasCleanupFault)
        val field = ScanCaptureRecord::class.java.getDeclaredField("resources").apply { isAccessible = true }
        assertSame(resources, field.get(record))
        var failed = false
        record.cancelSource(source) { failed = it.isFailure }
        assertTrue(failed)
    }
}
