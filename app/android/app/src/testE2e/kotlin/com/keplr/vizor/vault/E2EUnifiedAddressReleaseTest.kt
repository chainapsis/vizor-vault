package com.keplr.vizor.vault

import android.Manifest
import java.nio.ByteBuffer
import org.junit.After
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
    private companion object {
        // JVM Robolectric has no Android JNI library. Supply the mailbox
        // observation the fake native flow leaves after selection was seen.
        fun fakeMailboxRead(ticket: Long, id: String, handle: String): Map<String, Any?> = linkedMapOf(
            "version" to 1, "id" to id, "handle" to handle,
            "status" to "absent", "flowPhase" to UnifiedPhase.PASSIVE,
            "flowKind" to FlowKind.ADDRESS, "revision" to 0,
            "phase" to "scanning", "consumed" to false, "retired" to false,
        )
    }
    private class Fixture(
        val observer: E2EUnifiedCaptures = E2EUnifiedCaptures(::fakeMailboxRead),
    ) {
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
        private var flowPhase = UnifiedPhase.NONE
        private var adoptPending = false
        private val native = object : UnifiedFlowNative {
            var host: ((Int) -> Unit)? = null
            fun notifyUnified(): LifecycleResult {
                host?.invoke(ScanSignal.UNIFIED_CHANGED)
                return LifecycleResult(dirtyOwners = DirtyOwner.UNIFIED_FLOW)
            }
            fun deliver(effects: Int, status: Int = 0): LifecycleResult {
                for (bit in 0 until 32) if (effects and (1 shl bit) != 0) host?.invoke(1 shl bit)
                return LifecycleResult(effects = effects, status = status)
            }
            override fun event(event: Int, ticket: Long, facts: Int): LifecycleResult = when (event) {
                LifecycleEvent.UNIFIED_SCAN_START -> {
                    flowPhase = UnifiedPhase.SCANNING
                    adoptPending = false
                    LifecycleResult()
                }
                LifecycleEvent.UNIFIED_CAMERA_CLOSED -> {
                    if (flowPhase == UnifiedPhase.STOPPING) {
                        flowPhase = UnifiedPhase.CANDIDATE
                        notifyUnified()
                    } else LifecycleResult(status = VaultStatusCode.PENDING)
                }
                LifecycleEvent.UNIFIED_SELECTED -> {
                    if (flowPhase == UnifiedPhase.TRANSFERRING && adoptPending) {
                        adoptPending = false
                        flowPhase = UnifiedPhase.HANDOFF
                        notifyUnified()
                    } else LifecycleResult(status = VaultStatusCode.PENDING)
                }
                LifecycleEvent.UNIFIED_SELECTION_SEEN -> {
                    if (flowPhase == UnifiedPhase.HANDOFF) {
                        flowPhase = UnifiedPhase.PASSIVE
                        LifecycleResult()
                    } else LifecycleResult(status = VaultStatusCode.INVALID_HANDLE)
                }
                else -> LifecycleResult(status = VaultStatusCode.PENDING)
            }
            override fun fragment(ticket: Long, bytes: ByteArray): LifecycleResult {
                if (flowPhase != UnifiedPhase.SCANNING) return LifecycleResult(status = VaultStatusCode.INVALID_HANDLE)
                flowPhase = UnifiedPhase.STOPPING
                return LifecycleResult(effects = LifecycleEffect.CAMERA_CLOSE, reply = CameraFrame.TERMINAL)
            }
            override fun state(ticket: Long): Int =
                (flowPhase and 0xff) or ((FlowKind.ADDRESS and 0xff) shl 8)
            override fun progress(ticket: Long): Long = 0L
            override fun adoptAddress(ticket: Long): Int {
                if (flowPhase != UnifiedPhase.CANDIDATE) return VaultStatusCode.INVALID_HANDLE
                flowPhase = UnifiedPhase.TRANSFERRING
                adoptPending = true
                return VaultStatusCode.OK
            }
            override fun adoptRound(ticket: Long): ByteArray? = error("Address only")
            override fun consume(ticket: Long, revision: Int): Int = FlowConsume.ABSENT
            override fun report(ticket: Long, report: Int, value: Int, extra: Int) = LifecycleResult()
            override fun flowCodeNamed(name: String): Int = -1
            override fun selectedRead(ticket: Long, id: String, handle: String): String? = null
            override fun selectedEvent(ticket: Long, event: ByteArray, handle: String, progress: Long) = LifecycleResult()
            override fun notice(ticket: Long): String? = "{}"
        }
        private val target = object : UnifiedScanTarget {
            override fun address(id: String): Result<Map<String, Any?>> = runCatching {
                logicalAddressOwned = true
                mapOf("version" to 1, "id" to id, "handle" to selectedHandle)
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
        private val coordinator = AndroidUnifiedScanCoordinator(
            scheduler = scheduler,
            native = native,
            ticket = { 7L },
            target = target,
            foreground = { true },
            selected = { _, _ -> },
            selectedStateChanged = {},
            event = {},
            revoke = { _, _ -> },
            protect = {},
            releaseRoot = { _, _ -> error("No logical root release") },
            captureForSource = { requestedId, handle, generation -> recordOrNull()?.takeIf {
                requestedId == id && handle == sourceHandle && generation == 1L
            } },
            installConsumer = { _, _ -> false },
            releaseCapture = { true },
            identity = { sourceHandle },
        )
        private fun recordOrNull(): ScanCaptureRecord? = if (::record.isInitialized) record else null
        init {
            // Production records are created after RustCameraAdapter.reserve
            // installs the presentation receipt. Model that receipt here so
            // ScanCaptureRecord reads the Rust epoch instead of its fallback.
            RustCameraAdapter::class.java.getDeclaredField("presentation").apply {
                isAccessible = true
                set(RustCameraAdapter, CameraPresentation(admission.token, admission.viewId,
                    sourceHandle, 1, CameraPurpose.UNIFIED))
            }
            native.host = coordinator::effect
            shadowOf(RuntimeEnvironment.getApplication()).grantPermissions(Manifest.permission.CAMERA)
            MainActivity::class.java.getDeclaredField("unifiedScans\$delegate")
                .apply { isAccessible = true }.set(activity, lazyOf(coordinator))
            coordinator.start(id, UnifiedScanPurpose.ADDRESS).getOrThrow()
            operation = checkNotNull(activity.unifiedOperationForObservation())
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
                override fun releasePresentation(record: ScanCaptureRecord) = observer.releasePresentation(activity, record)
            })
            observer.captureCreated(activity, record); observer.started(record)
            observer.begin(record, "public-address".encodeToByteArray())
            check(coordinator.frame(admission, "public-address".encodeToByteArray()))
            record.close {}
            coordinator.cameraClosed(sourceHandle)
            var adopted: Result<Map<String, Any?>>? = null
            val command = UnifiedScanCommand("adoptUnifiedScan", id, sourceHandle, 1)
            coordinator.adopt(command) { adopted = it }; checkNotNull(adopted).getOrThrow()
            coordinator.selection(command.copy(method = "acknowledgeUnifiedScanSelection",
                selection = "address", selectedHandle = selectedHandle)).getOrThrow()
            check(activity.unifiedOperationForObservation() == null)
        }
        fun release() = record.acknowledgeHidden(id, selectedHandle, "address")
        fun replaceNativeField(name: String, value: Any?) {
            operation.javaClass.getDeclaredField(name).apply { isAccessible = true }.set(operation, value)
        }
    }

    @After fun clearPresentationReceipt() {
        RustCameraAdapter::class.java.getDeclaredField("presentation").apply {
            isAccessible = true
            set(RustCameraAdapter, null)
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
        val observer = E2EUnifiedCaptures(::fakeMailboxRead)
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
        val f = Fixture(); f.replaceNativeField("capture", null)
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
