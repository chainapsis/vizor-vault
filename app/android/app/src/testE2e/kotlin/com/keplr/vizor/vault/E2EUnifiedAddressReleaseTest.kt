package com.keplr.vizor.vault

import android.Manifest
import java.nio.ByteBuffer
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class E2EUnifiedAddressReleaseTest {
    private class Fixture(val observer: E2EUnifiedCaptures = E2EUnifiedCaptures()) {
        val id = "11".repeat(32)
        val sourceHandle = "22".repeat(32)
        val selectedHandle = "33".repeat(32)
        val activity = Robolectric.buildActivity(E2EMainActivity::class.java).get()
        val admission = CameraAdmission(19, 23, sourceHandle, 29, CameraPurpose.UNIFIED)
        lateinit var record: ScanCaptureRecord
        lateinit var operation: Any
        var logicalAddressOwned = false
        private val scheduler = object : VaultScheduler {
            override fun now() = 10L
            override fun requireMain() = Unit
            override fun worker(body: () -> Unit) = body()
            override fun main(body: () -> Unit) = body()
            override fun timeout(milliseconds: Long, body: () -> Unit): AutoCloseable = error("Untimed fixture")
        }
        private fun lease(token: Byte) = ByteBuffer.allocate(44).putInt(0)
            .put(ByteArray(32) { token }).putInt(2).putInt(0).array()
        private val native = object : UnifiedScanNative {
            override fun begin() = lease(1)
            override fun messageType(fragment: ByteArray) = 0
            override fun selectedNetwork() = 2
            override fun classifyAddress(address: ByteArray) = addressClassification(category = 1)
            override fun adoptAddress(neutral: ByteArray, address: ByteArray) = lease(0x33)
            override fun adoptRound(neutral: ByteArray, fragment: ByteArray): ByteArray? = error("Address only")
            override fun cancel(neutral: ByteArray) = error("No logical cancellation")
        }
        private val target = object : UnifiedScanTarget {
            override fun address(id: String, lease: AndroidQrLifetimeLease, address: ByteArray,
                stop: UnifiedStoppedTransfer, network: Int): Result<Map<String, Any?>> = runCatching {
                stop.claim(selectedHandle); logicalAddressOwned = true
                mapOf("version" to 1, "id" to id, "handle" to selectedHandle,
                    "lifetime" to lease.lifetime.channelValue(scheduler.now()))
            }
            override fun round(id: String, round: UnifiedRoundAdoption, capture: ScanCaptureRecord,
                activate: Boolean): Result<Map<String, Any?>> = error("Address only")
            override fun cameraStopped(id: String, handle: String) = error("No request capture")
            override fun current(id: String, selection: String, handle: String) =
                logicalAddressOwned && id == this@Fixture.id && selection == "address" && handle == selectedHandle
            override fun cancel(id: String, selection: String, handle: String?, userCancelled: Boolean, completion: (Result<Unit>) -> Unit) =
                error("No logical cancellation")
            override fun hidden(id: String, selection: String, completion: (Result<Unit>) -> Unit) =
                error("No logical address hidden ACK")
        }
        private val coordinator = AndroidUnifiedScanCoordinator(scheduler, native, target, { true }, {
            record = ScanCaptureRecord(ScanCaptureSource(7, id, sourceHandle, 1, admission), object : ScanCaptureResources {
                override fun stop(record: ScanCaptureRecord) {
                    observer.stopped(record, true, CameraStopEvidence.CLOSED)
                    record.observeConcealed(record.source); record.observeEndpointRetired(record.source)
                    record.observeUnbound(record.source); record.observeCameraClosed(record.source)
                }
                override fun appWorkDrained(record: ScanCaptureRecord) {
                    record.observeChannelRetired(record.source); record.observeCaptureUseClosed(record.source)
                    observer.appWorkDrained(record)
                }
                override fun releasePresentation(record: ScanCaptureRecord) = observer.releasePresentation(record)
            })
            observer.captureCreated(activity, record); observer.started(record); true
        }, { handle, reply -> record.close { result -> reply(result.map { UnifiedCaptureStop(handle, admission) }) } },
            { false }, { _, _ -> }, {}, { _, _ -> }, {}, { _, _ -> error("No logical root release") },
            { requestedId, handle, generation -> record.takeIf {
                requestedId == id && handle == sourceHandle && generation == 1L
            } }, { _, _ -> false }, { true }, { sourceHandle })
        init {
            shadowOf(RuntimeEnvironment.getApplication()).grantPermissions(Manifest.permission.CAMERA)
            MainActivity::class.java.getDeclaredField("unifiedScans\$delegate")
                .apply { isAccessible = true }.set(activity, lazyOf(coordinator))
            coordinator.start(id, UnifiedScanPurpose.ADDRESS).getOrThrow()
            operation = checkNotNull(activity.unifiedOperationForObservation())
            observer.begin(record, "public-address")
            check(coordinator.frame(admission, "public-address".encodeToByteArray()))
            var adopted: Result<Map<String, Any?>>? = null
            val command = UnifiedScanCommand("adoptUnifiedScan", id, sourceHandle, 1)
            coordinator.adopt(command) { adopted = it }; checkNotNull(adopted).getOrThrow()
            coordinator.selection(command.copy(method = "acknowledgeUnifiedScanSelection",
                selection = "address", selectedHandle = selectedHandle)).getOrThrow()
            check(activity.unifiedOperationForObservation() == null)
        }
        fun release() = record.acknowledgeHidden(id, selectedHandle, "address")
        fun replaceNativeField(name: String, value: Any) {
            operation.javaClass.getDeclaredField(name).apply { isAccessible = true }.set(operation, value)
        }
    }

    @Test fun realAddressReleaseRetainsFactsAfterLiveObserverAndCoordinatorAreCleared() {
        val f = Fixture()
        assertTrue(f.release()); assertTrue(f.record.presentationReleased)
        assertTrue(f.observer.allReleased()); assertTrue(f.logicalAddressOwned)
        f.observer.completeAddress(0)
        val item = f.observer.snapshot().getJSONObject(0)
        assertEquals(f.sourceHandle, item.getString("sourceHandle"))
        assertEquals(f.selectedHandle, item.getString("selectedHandle"))
        assertEquals(19L, item.getLong("selectedToken"))
        assertEquals(23, item.getInt("selectedViewId")); assertEquals(29L, item.getLong("selectedGeneration"))
        assertTrue(item.getBoolean("hiddenAdoptionObserved")); assertFalse(item.getBoolean("firstFragmentReinjected"))
    }

    @Test fun consecutiveReleasedCapturesRetainTheirOwnEvidenceBeyondEightOperations() {
        val observer = E2EUnifiedCaptures()
        repeat(64) { index ->
            val f = Fixture(observer)
            assertTrue(f.release())
            assertTrue(f.record.presentationReleased)
            assertTrue(observer.allReleased())
            observer.completeAddress(index)
            val records = observer.snapshot()
            assertEquals(index + 1, records.length())
            repeat(records.length()) { previous ->
                val record = records.getJSONObject(previous)
                assertTrue(record.getBoolean("presentationReleased"))
                assertTrue(record.getBoolean("presentationAckExact"))
                assertEquals(1, record.getInt("closedCount"))
            }
        }
        assertThrows(IllegalStateException::class.java) { Fixture(observer) }
        assertEquals(64, observer.snapshot().length())
        assertTrue(observer.allReleased())
    }

    @Test fun consecutiveSharedSpendStopsRemainRecordedAndBounded() {
        val observer = E2ESharedSpendStops()
        repeat(64) { index ->
            observer.stopped("public-handle-$index", true, true)
            val records = observer.snapshot()
            assertEquals(index + 1, records.length())
            assertEquals("public-handle-$index", records.getJSONObject(index).getString("handle"))
            assertTrue(records.getJSONObject(index).getBoolean("confirmed"))
        }
        assertThrows(IllegalStateException::class.java) {
            observer.stopped("public-over-limit", true, true)
        }
        assertEquals(64, observer.snapshot().length())
    }

    @Test fun incompleteReleaseOrWrongObservationIndexCannotUseRetainedEvidence() {
        val f = Fixture()
        assertThrows(IllegalStateException::class.java) { f.observer.completeAddress(0) }
        assertTrue(f.release())
        assertThrows(IllegalStateException::class.java) { f.observer.completeAddress(1) }
        f.observer.completeAddress(0)
    }

    @Test fun readinessIsReadOnlyAndChangesOnlyAfterTheExactReleaseCallback() {
        val f = Fixture()
        val pending = f.observer.snapshot().toString()
        repeat(3) {
            assertFalse(f.observer.addressReleaseReady(0))
            assertFalse(f.observer.addressReleaseReady(1))
        }
        assertEquals(pending, f.observer.snapshot().toString())
        assertTrue(f.release())
        val released = f.observer.snapshot().toString()
        assertTrue(f.observer.addressReleaseReady(0))
        assertFalse(f.observer.addressReleaseReady(-1))
        assertFalse(f.observer.addressReleaseReady(1))
        assertEquals(released, f.observer.snapshot().toString())
        f.observer.completeAddress(0)
    }

    @Test fun cleanupFaultCannotBecomeReleaseReady() {
        val f = Fixture(); f.record.failCleanup()
        assertFalse(f.release())
        assertFalse(f.observer.addressReleaseReady(0))
        assertThrows(IllegalStateException::class.java) { f.observer.completeAddress(0) }
    }

    @Test fun failureDiagnosticContainsOnlyReadOnlyBoundedPrimitiveMetadata() {
        val f = Fixture(); f.record.failCleanup()
        val before = f.observer.snapshot().toString()
        val diagnostic = f.observer.addressReleaseDiagnostic(0)
        assertEquals(0, diagnostic.getInt("expectedIndex"))
        assertTrue(diagnostic.getBoolean("exactIndex"))
        assertFalse(diagnostic.getBoolean("ready"))
        assertFalse(diagnostic.getBoolean("witnessPresent"))
        assertTrue(diagnostic.getBoolean("activeRecordPresent"))
        assertTrue(diagnostic.getBoolean("captureCleanupFault"))
        assertTrue(diagnostic.toString().length < 1024)
        diagnostic.keys().forEach { key ->
            val value = diagnostic.get(key)
            assertTrue(value is Int || value is Boolean || value === org.json.JSONObject.NULL)
        }
        assertEquals(before, f.observer.snapshot().toString())
    }

    @Test fun retainedNeutralFrameAtActualReleaseStillFailsTheObserver() {
        val f = Fixture(); f.replaceNativeField("frame", byteArrayOf(1))
        assertFalse(f.release()); assertTrue(f.record.hasCleanupFault)
        assertFalse(f.observer.allReleased())
        assertFalse(f.observer.addressReleaseReady(0))
    }

    @Test fun selectedHandleMismatchAtActualReleaseStillFailsTheObserver() {
        val f = Fixture(); f.replaceNativeField("selectedHandle", "44".repeat(32))
        assertFalse(f.release()); assertTrue(f.record.hasCleanupFault)
        assertFalse(f.observer.allReleased())
        assertFalse(f.observer.addressReleaseReady(0))
    }
}
