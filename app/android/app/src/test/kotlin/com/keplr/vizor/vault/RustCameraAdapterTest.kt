package com.keplr.vizor.vault

import java.nio.ByteBuffer
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.Implementation
import org.robolectric.annotation.Implements
import org.robolectric.util.ReflectionHelpers

private object AdapterBridgeState {
    var cameraId = 0L
    var nextCameraId = 0L
    var consumerEpoch = 1L
    var phase = CameraPhase.NONE
    var purpose = CameraPurpose.REQUEST_REVIEW.rust
    var actions = 0
    var refusal = 0
    var revision = 0
    var fault = CameraFault.NONE
    var workFailedEffects = 0
    var reserveCalls = 0
    var snapshotReads = 0
    val events = mutableListOf<Triple<Int, Long, Int>>()

    fun reset() {
        cameraId = 0L; nextCameraId = 0L; consumerEpoch = 1L
        phase = CameraPhase.NONE; purpose = CameraPurpose.REQUEST_REVIEW.rust
        actions = 0; refusal = 0; revision = 0; fault = CameraFault.NONE
        workFailedEffects = 0
        reserveCalls = 0; snapshotReads = 0; events.clear()
    }

    fun install(actions: Int, revision: Int) {
        this.actions = actions; this.revision = revision
    }

    fun lifecyclePacket(ticket: Long = 0L, effects: Int = 0): ByteArray = ByteBuffer.allocate(32)
        .putInt(VaultStatusCode.OK).putInt(effects).putInt(0).putInt(0).putLong(ticket).putLong(0).array()

    fun snapshotPacket(): ByteArray {
        if (cameraId == 0L) return ByteArray(40)
        return ByteBuffer.allocate(40).putLong(cameraId).putLong(consumerEpoch)
            .putInt(phase).putInt(purpose).putInt(actions).putInt(refusal)
            .putInt(revision).putInt(fault).array()
    }
}

@Implements(value = NativeBridge::class, isInAndroidSdk = false)
class RustCameraAdapterTestBridge {
    @Implementation fun cameraReserve(ticket: Long, viewId: Long, nowMs: Long, facts: Int): ByteArray {
        AdapterBridgeState.reserveCalls++
        if (AdapterBridgeState.cameraId != 0L) {
            return ByteBuffer.allocate(32).putInt(VaultStatusCode.INVALID_HANDLE)
                .putInt(0).putInt(0).putInt(0).putLong(0).putLong(0).array()
        }
        AdapterBridgeState.nextCameraId++
        AdapterBridgeState.cameraId = AdapterBridgeState.nextCameraId
        AdapterBridgeState.consumerEpoch = 1L
        AdapterBridgeState.phase = CameraPhase.RESERVED
        AdapterBridgeState.revision = 1
        return AdapterBridgeState.lifecyclePacket(AdapterBridgeState.cameraId)
    }

    @Implementation fun cameraSnapshot(camera: Long): ByteArray {
        AdapterBridgeState.snapshotReads++
        if (camera != 0L && camera != AdapterBridgeState.cameraId) return ByteArray(40)
        return AdapterBridgeState.snapshotPacket()
    }

    @Implementation fun lifecycleEvent(event: Int, nowMs: Long, facts: Int, arg: Long): ByteArray {
        AdapterBridgeState.events += Triple(event, arg, facts)
        val camera = arg and 0xffffffffL
        if (event == LifecycleEvent.CAMERA_WORK_FAILED && facts and AdmissionFact.CLEANUP_FAULT != 0 &&
            AdapterBridgeState.workFailedEffects != 0) {
            return AdapterBridgeState.lifecyclePacket(effects = AdapterBridgeState.workFailedEffects)
        }
        when (event) {
            LifecycleEvent.CAMERA_EFFECTS_DONE -> {
                val revision = (arg ushr 32).toInt()
                if (camera == AdapterBridgeState.cameraId && revision == AdapterBridgeState.revision) {
                    AdapterBridgeState.actions = 0
                }
            }
            LifecycleEvent.CAMERA_RELEASED -> if (camera == AdapterBridgeState.cameraId) {
                AdapterBridgeState.cameraId = 0L; AdapterBridgeState.phase = CameraPhase.NONE
                AdapterBridgeState.actions = 0; AdapterBridgeState.revision = 0
            }
        }
        return AdapterBridgeState.lifecyclePacket()
    }

    companion object {
        @JvmStatic @Implementation fun __staticInitializer__() {
            val constructor = NativeBridge::class.java.getDeclaredConstructor().apply { isAccessible = true }
            ReflectionHelpers.setStaticField(NativeBridge::class.java, "INSTANCE", constructor.newInstance())
        }
    }
}

private class AdapterFakeHost : RustCameraHost {
    val actions = mutableListOf<Int>()
    val pending = mutableListOf<() -> Unit>()
    var autoComplete = true
    val closeOutcomes = ArrayDeque<Boolean>()
    var closeCalls = 0
    var holdClose = false
    var pendingClose: ((Boolean) -> Unit)? = null
    val reportedClose = mutableListOf<Boolean>()
    val ingress = mutableListOf<Long>()
    val refused = mutableListOf<Pair<Long, Int>>()
    var releaseResult = true
    var releaseCalls = 0

    override fun executeCameraAction(action: Int, snapshot: CameraSnapshot, completion: () -> Unit) {
        actions += action
        if (autoComplete) completion() else pending += completion
    }

    override fun closeCameraPhysically(completion: (Boolean) -> Unit) {
        closeCalls++
        if (holdClose) { pendingClose = completion; return }
        completion(closeOutcomes.removeFirstOrNull() ?: true)
    }

    fun finishClose(ok: Boolean) {
        holdClose = false
        val done = pendingClose
        pendingClose = null
        done?.invoke(ok)
    }

    override fun releaseCameraHost(): Boolean {
        releaseCalls++
        return releaseResult
    }

    override fun openIngress(cameraId: Long) { ingress += cameraId }
    override fun cameraRefused(cameraId: Long, refusal: Int) { refused += cameraId to refusal }
    override fun captureClosedReported(ok: Boolean) { reportedClose += ok }
}

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35], shadows = [RustCameraAdapterTestBridge::class])
class RustCameraAdapterTest {
    private fun resetAdapter() {
        fun set(name: String, value: Any?) {
            RustCameraAdapter::class.java.getDeclaredField(name).apply {
                isAccessible = true
                set(RustCameraAdapter, value)
            }
        }
        set("deliverResult", null)
        set("lease", null)
        set("host", null)
        set("snapshot", CameraSnapshot.EMPTY)
        set("closing", false)
        @Suppress("UNCHECKED_CAST")
        (RustCameraAdapter::class.java.getDeclaredField("closeWaiters").apply { isAccessible = true }
            .get(RustCameraAdapter) as MutableList<() -> Unit>).clear()
        set("syncing", false)
        set("syncAgain", false)
        set("actionBatch", null)
        set("hiddenReportedFor", 0L)
        set("applyingCloseFailure", false)
        set("closeRetryScheduled", false)
        set("closeRetryAttempt", 0)
        set("closeRetryToken", 0L)
        set("closeFailureReportedFor", 0L)
        set("closeReceiptFor", 0L)
        set("ingressOpenFor", 0L)
        set("refusalNotified", null)
        set("presentation", null)
    }

    private fun reserve(actions: Int = 0, revision: Int = 0): Triple<RustCameraLease, AdapterFakeHost, AdapterFakeHost> {
        val lease = checkNotNull(RustCameraAdapter.reserve(100, 7, "a".repeat(64), AdmissionFact.FOREGROUND))
        val host = AdapterFakeHost()
        assertTrue(RustCameraAdapter.attach(host, lease.cameraId))
        AdapterBridgeState.install(actions, revision)
        return Triple(lease, host, host)
    }

    @Before fun setUp() {
        AdapterBridgeState.reset()
        resetAdapter()
    }

    @After fun tearDown() {
        resetAdapter()
        AdapterBridgeState.reset()
    }

    @Test fun actionsRunInOrderAndOneAckWaitsUntilEveryActionCompletes() {
        val (lease, host, _) = reserve(
            CameraAction.RUN or CameraAction.PAUSE or CameraAction.TORCH, revision = 7,
        )
        host.autoComplete = false
        RustCameraAdapter.sync()
        assertEquals(listOf(CameraAction.RUN, CameraAction.PAUSE, CameraAction.TORCH), host.actions)
        assertTrue(AdapterBridgeState.events.none { it.first == LifecycleEvent.CAMERA_EFFECTS_DONE })
        host.pending[1](); host.pending[2]()
        assertTrue(AdapterBridgeState.events.none { it.first == LifecycleEvent.CAMERA_EFFECTS_DONE })
        host.pending[0](); host.pending[0]()
        val acks = AdapterBridgeState.events.filter { it.first == LifecycleEvent.CAMERA_EFFECTS_DONE }
        assertEquals(1, acks.size)
        assertEquals((7L shl 32) or lease.cameraId, acks.single().second)
        assertEquals(0, AdapterBridgeState.actions)
    }

    @Test fun closeFailureIsRetryableAndReportsCleanupFaultThenClosed() {
        val (lease, host, _) = reserve()
        host.closeOutcomes.addAll(listOf(false, true))
        var first: Boolean? = null
        var second: Boolean? = null
        RustCameraAdapter.closeWithoutSnapshot { first = it }
        assertEquals(false, first)
        assertEquals(1, host.closeCalls)
        assertTrue(AdapterBridgeState.events.any {
            it.first == LifecycleEvent.CAMERA_WORK_FAILED && it.second == lease.cameraId &&
                it.third and AdmissionFact.CLEANUP_FAULT != 0
        })
        assertEquals(listOf(false), host.reportedClose)
        RustCameraAdapter.closeWithoutSnapshot { second = it }
        assertEquals(true, second)
        assertEquals(2, host.closeCalls)
        assertTrue(AdapterBridgeState.events.any {
            it.first == LifecycleEvent.CAMERA_CAPTURE_CLOSED && it.second == lease.cameraId
        })
        assertEquals(listOf(false), host.reportedClose)
    }

    @Test fun failedCloseWithCloseEffectReportsOnceAndNeverRecursesInTheSameCall() {
        val (lease, host, _) = reserve()
        AdapterBridgeState.workFailedEffects = LifecycleEffect.CAMERA_CLOSE
        host.closeOutcomes.addAll(listOf(false, true))
        var first: Boolean? = null
        RustCameraAdapter.closeWithoutSnapshot { first = it }
        assertEquals(false, first)
        assertEquals(1, host.closeCalls)
        assertEquals(1, AdapterBridgeState.events.count {
            it.first == LifecycleEvent.CAMERA_WORK_FAILED && it.second == lease.cameraId
        })
        assertEquals(listOf(false), host.reportedClose)
        AdapterBridgeState.workFailedEffects = 0
        var second: Boolean? = null
        RustCameraAdapter.closeWithoutSnapshot { second = it }
        assertEquals(true, second)
        assertEquals(2, host.closeCalls)
        assertEquals(1, AdapterBridgeState.events.count {
            it.first == LifecycleEvent.CAMERA_WORK_FAILED && it.second == lease.cameraId
        })
        assertEquals(1, AdapterBridgeState.events.count {
            it.first == LifecycleEvent.CAMERA_CAPTURE_CLOSED && it.second == lease.cameraId
        })
        assertEquals(listOf(false), host.reportedClose)
    }

    @Test fun pauseAndResumeEachAckOnceAfterTheirHardwareActionsFinish() {
        val (_, host, _) = reserve(CameraAction.PAUSE or CameraAction.TORCH, revision = 11)
        host.autoComplete = false
        RustCameraAdapter.sync()
        assertEquals(listOf(CameraAction.PAUSE, CameraAction.TORCH), host.actions)
        host.pending.forEach { it() }
        assertEquals(1, AdapterBridgeState.events.count { it.first == LifecycleEvent.CAMERA_EFFECTS_DONE })
        host.pending.clear(); host.actions.clear()
        AdapterBridgeState.install(CameraAction.RESUME or CameraAction.TORCH, revision = 13)
        RustCameraAdapter.sync()
        assertEquals(listOf(CameraAction.RESUME, CameraAction.TORCH), host.actions)
        assertTrue(AdapterBridgeState.events.none { it.first == LifecycleEvent.CAMERA_EFFECTS_DONE && (it.second ushr 32).toInt() == 13 })
        host.pending.forEach { it() }
        val acks = AdapterBridgeState.events.filter { it.first == LifecycleEvent.CAMERA_EFFECTS_DONE }
            .map { (it.second ushr 32).toInt() }
        assertEquals(listOf(11, 13), acks)
    }

    @Test fun fenceRebindAndIngressOpenAreSeparateRelaySteps() {
        val (lease, host, _) = reserve(CameraAction.FENCE, revision = 20)
        RustCameraAdapter.sync()
        assertEquals(listOf(CameraAction.FENCE), host.actions)
        AdapterBridgeState.install(CameraAction.REBIND or CameraAction.TORCH, revision = 21)
        RustCameraAdapter.sync()
        assertEquals(listOf(CameraAction.FENCE, CameraAction.REBIND, CameraAction.TORCH), host.actions)
        assertTrue(host.ingress.isEmpty())
        AdapterBridgeState.phase = CameraPhase.ACTIVE
        RustCameraAdapter.openIngress(lease.cameraId)
        assertEquals(listOf(lease.cameraId), host.ingress)
    }

    @Test fun disposeDuringCloseJoinsTheSamePhysicalClose() {
        val (lease, host, _) = reserve()
        host.holdClose = true
        var first: Boolean? = null
        var second: Boolean? = null
        RustCameraAdapter.closeWithoutSnapshot { first = it }
        RustCameraAdapter.closeWithoutSnapshot { second = it }
        assertNull(first); assertNull(second); assertEquals(1, host.closeCalls)
        RustCameraAdapter.reportDisposed(lease.cameraId)
        assertTrue(AdapterBridgeState.events.any { it.first == LifecycleEvent.CAMERA_DISPOSED })
        host.finishClose(true)
        assertEquals(true, first); assertEquals(true, second)
        val disposed = AdapterBridgeState.events.indexOfFirst { it.first == LifecycleEvent.CAMERA_DISPOSED }
        val closed = AdapterBridgeState.events.indexOfFirst { it.first == LifecycleEvent.CAMERA_CAPTURE_CLOSED }
        assertTrue(disposed in 0 until closed)
    }

    @Test fun lateActionCompletionAfterReleaseCannotRunAnotherAction() {
        val (lease, host, _) = reserve(CameraAction.RUN, revision = 31)
        host.autoComplete = false
        RustCameraAdapter.sync()
        val late = host.pending.single()
        RustCameraAdapter.releaseHost(lease.cameraId)
        assertFalse(RustCameraAdapter.hasCamera)
        val reads = AdapterBridgeState.snapshotReads
        RustCameraAdapter.sync()
        assertEquals(reads, AdapterBridgeState.snapshotReads)
        late()
        assertEquals(listOf(CameraAction.RUN), host.actions)
    }

    @Test fun startExpiryRefusalIsRelayedOncePerRefusalRevision() {
        val (lease, host, _) = reserve()
        AdapterBridgeState.refusal = 5
        RustCameraAdapter.sync()
        RustCameraAdapter.sync()
        assertEquals(listOf(lease.cameraId to 5), host.refused)
        AdapterBridgeState.refusal = 0
        RustCameraAdapter.sync()
        AdapterBridgeState.refusal = 5
        RustCameraAdapter.sync()
        assertEquals(listOf(lease.cameraId to 5, lease.cameraId to 5), host.refused)
    }

    @Test fun selectedBindingComesFromAdapterPresentationReceipt() {
        val (lease, _, _) = reserve()
        val admission = CameraAdmission(
            lease.cameraId, lease.viewId, lease.handle, lease.consumerEpoch, CameraPurpose.UNIFIED,
        )
        val record = ScanCaptureRecord(
            ScanCaptureSource(1, "a".repeat(64), lease.handle, 1, admission),
            object : ScanCaptureResources {
                override fun stop(record: ScanCaptureRecord) {}
                override fun releasePresentation(record: ScanCaptureRecord) {}
            },
        )
        val selected = "b".repeat(64)
        AdapterBridgeState.purpose = CameraPurpose.REQUEST_REVIEW.rust
        AdapterBridgeState.phase = CameraPhase.ACTIVE
        AdapterBridgeState.consumerEpoch = 2
        RustCameraAdapter.selectConsumer(lease.cameraId, selected, 2)
        RustCameraAdapter.sync()
        assertEquals(selected, record.selectedBinding?.handle)
        assertEquals(2L, record.selectedBinding?.consumerEpoch)
        assertTrue(record.selectedRequest)
    }

    @Test fun secondCameraInSameProcessIsRefusedUntilTheFirstSlotIsReleased() {
        val (lease, host, _) = reserve()
        val calls = AdapterBridgeState.reserveCalls
        assertNull(RustCameraAdapter.reserve(200, 8, "b".repeat(64), AdmissionFact.FOREGROUND))
        assertEquals(calls, AdapterBridgeState.reserveCalls)
        RustCameraAdapter.releaseHost(lease.cameraId)
        assertFalse(RustCameraAdapter.hasCamera)
        assertEquals(1, host.releaseCalls)
        val next = checkNotNull(RustCameraAdapter.reserve(200, 8, "b".repeat(64), AdmissionFact.FOREGROUND))
        assertNotEquals(lease.cameraId, next.cameraId)
        assertEquals(next.cameraId, AdapterBridgeState.cameraId)
    }
}
