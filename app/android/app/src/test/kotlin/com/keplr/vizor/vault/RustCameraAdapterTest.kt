package com.keplr.vizor.vault

import android.Manifest
import android.os.Looper
import android.view.ViewGroup
import android.widget.FrameLayout
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageInfo
import androidx.camera.core.ImageProxy
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import java.lang.reflect.Proxy
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicBoolean
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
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
    var startRefused = false
    var resend = false
    var startRefusals = 0
    var frameSubmissions = 0
    var nextFrameOutcome = CameraFrame.PROGRESS
    var nextFrameClaim = 0L
    val deliveredFrames = mutableListOf<Triple<Long, Long, Int>>()
    val events = mutableListOf<Triple<Int, Long, Int>>()

    fun reset() {
        cameraId = 0L; nextCameraId = 0L; consumerEpoch = 1L
        phase = CameraPhase.NONE; purpose = CameraPurpose.REQUEST_REVIEW.rust
        actions = 0; refusal = 0; revision = 0; fault = CameraFault.NONE
        workFailedEffects = 0
        reserveCalls = 0; snapshotReads = 0
        startRefused = false; resend = false; startRefusals = 0
        frameSubmissions = 0; nextFrameOutcome = CameraFrame.PROGRESS; nextFrameClaim = 0L
        deliveredFrames.clear()
        events.clear()
    }

    fun install(actions: Int, revision: Int) {
        this.actions = actions; this.revision = revision
    }

    fun lifecyclePacket(ticket: Long = 0L, effects: Int = 0,
        status: Int = VaultStatusCode.OK): ByteArray = ByteBuffer.allocate(36)
        .putInt(status).putInt(effects and LifecycleEffect.CAMERA_CLOSE).putInt(effects and DirtyOwner.CAMERA).putInt(0).putInt(0).putLong(ticket).putLong(0).array()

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
            return ByteBuffer.allocate(36).putInt(VaultStatusCode.INVALID_HANDLE).putInt(0)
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

    @Implementation fun cameraFrame(camera: Long, consumerEpoch: Long, bytes: ByteArray): ByteArray {
        AdapterBridgeState.frameSubmissions++
        return ByteBuffer.allocate(CameraFrameResultPacket.BYTE_SIZE)
            .putInt(VaultStatusCode.OK)
            .putInt(0)
            .putInt(0)
            .putInt(0)
            .putInt(0)
            .putLong(0L)
            .putLong(0L)
            .putInt(AdapterBridgeState.nextFrameOutcome)
            .putInt(0)
            .putInt(0)
            .putInt(AdapterBridgeState.purpose)
            .putLong(AdapterBridgeState.nextFrameClaim)
            .putInt(1)
            .putInt(2)
            .array()
    }

    @Implementation fun cameraFrameDelivered(camera: Long, claim: Long, delivered: Int): Int {
        AdapterBridgeState.deliveredFrames += Triple(camera, claim, delivered)
        return VaultStatusCode.OK
    }

    @Implementation fun lifecycleEvent(event: Int, nowMs: Long, facts: Int, arg: Long): ByteArray {
        AdapterBridgeState.events += Triple(event, arg, facts)
        val camera = arg and 0xffffffffL
        if (event == LifecycleEvent.CAMERA_WORK_FAILED && facts and AdmissionFact.CLEANUP_FAULT != 0 &&
            AdapterBridgeState.workFailedEffects != 0) {
            return AdapterBridgeState.lifecyclePacket(effects = AdapterBridgeState.workFailedEffects)
        }
        if (event == LifecycleEvent.CAMERA_START) {
            if (facts and AdmissionFact.FOREGROUND == 0) {
                if (AdapterBridgeState.phase == CameraPhase.RESERVED) {
                    AdapterBridgeState.startRefused = true
                    AdapterBridgeState.startRefusals++
                }
                return AdapterBridgeState.lifecyclePacket(
                    effects = if (AdapterBridgeState.resend && AdapterBridgeState.startRefusals <= 8)
                        DirtyOwner.CAMERA else 0,
                    status = VaultStatusCode.VIEWING_STALE,
                )
            }
            if (AdapterBridgeState.phase == CameraPhase.RESERVED) {
                AdapterBridgeState.phase = CameraPhase.STARTING
                AdapterBridgeState.resend = false
                AdapterBridgeState.startRefused = false
            }
            return AdapterBridgeState.lifecyclePacket()
        }
        if (event == LifecycleEvent.ACTIVE) {
            if (AdapterBridgeState.phase == CameraPhase.RESERVED && AdapterBridgeState.startRefused) {
                AdapterBridgeState.resend = true
                return AdapterBridgeState.lifecyclePacket(effects = DirtyOwner.CAMERA)
            }
            return AdapterBridgeState.lifecyclePacket()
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
    var onCaptureClosedReported: ((Boolean) -> Unit)? = null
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
    override fun captureClosedReported(ok: Boolean) {
        reportedClose += ok
        onCaptureClosedReported?.invoke(ok)
    }
}

@RunWith(RobolectricTestRunner::class)
// A Kotlin object retains its first Robolectric shadow for the sandbox lifetime.
// Give the camera bridge its own instrumentation configuration when JVMs are reused.
@Config(
    manifest = Config.NONE, sdk = [35], shadows = [RustCameraAdapterTestBridge::class],
    instrumentedPackages = ["com.keplr.vizor.vault.test.camera"],
)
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

    @Test fun detachedHostStillFencesPrivacyUntilRustRelease() {
        val (_, host, _) = reserve()
        RustCameraAdapter.detach(host)
        for (phase in listOf(CameraPhase.CLOSING, CameraPhase.CLOSED, CameraPhase.RELEASING,
                CameraPhase.CLEANUP_FAULT, CameraPhase.HANDOFF_FAULT)) {
            AdapterBridgeState.phase = phase
            assertTrue(RustCameraAdapter.requiresPrivacyCover)
            assertEquals(phase == CameraPhase.CLEANUP_FAULT || phase == CameraPhase.HANDOFF_FAULT,
                RustCameraAdapter.hasCleanupFault)
        }
        AdapterBridgeState.phase = CameraPhase.ACTIVE
        assertFalse(RustCameraAdapter.requiresPrivacyCover)
        AdapterBridgeState.fault = CameraFault.CLEANUP
        assertTrue(RustCameraAdapter.hasCleanupFault)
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

    @Test fun failedCloseSchedulesOneRetryAndStopDoesNotDoubleClose() {
        val (lease, host, _) = reserve()
        host.closeOutcomes.addAll(listOf(false, true))
        host.onCaptureClosedReported = { ok ->
            if (!ok) RustCameraAdapter.stopRecord(lease.cameraId)
        }
        var first: Boolean? = null
        RustCameraAdapter.closeWithoutSnapshot { first = it }
        assertEquals(false, first)
        assertEquals(1, host.closeCalls)
        assertEquals(listOf(false), host.reportedClose)
        // A stop after the failed close joins the existing retry owner; it
        // must not start an immediate second physical attempt.
        assertEquals(1, host.closeCalls)
        val looper = shadowOf(android.os.Looper.getMainLooper())
        looper.idleFor(java.time.Duration.ofMillis(99))
        assertEquals(1, host.closeCalls)
        looper.idleFor(java.time.Duration.ofMillis(1))
        assertEquals(2, host.closeCalls)
        assertEquals(listOf(false), host.reportedClose)
        RustCameraAdapter.stopRecord(lease.cameraId)
        assertEquals(2, host.closeCalls)
        RustCameraAdapter.releaseHost(lease.cameraId)
        assertFalse(RustCameraAdapter.hasCamera)
        assertEquals(1, host.releaseCalls)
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

    @Test fun focusLossAlonePausesTheSlotAndRevokesAwakeUntilResumedAndFocused() {
        val (_, camera, _) = reserve()
        val events = mutableListOf<Int>()
        var awake = true
        val host = object : AndroidLifecycleDriver.Host {
            override fun lifecycleFacts() = 0
            override fun lifecycleEffect(effect: Int) {
                if (effect == LifecycleEffect.RETIRE) awake = false
            }
        }
        val driver = AndroidLifecycleDriver({ true }, SystemVaultScheduler()) { event, _, _, _ ->
            events += event
            if (event == LifecycleEvent.INACTIVE) {
                AdapterBridgeState.install(CameraAction.PAUSE, 11)
                LifecycleResult(effects = LifecycleEffect.RETIRE, dirtyOwners = DirtyOwner.CAMERA)
            } else LifecycleResult(flags = LifecycleFlag.ADMITTED)
        }
        driver.attach(host)
        val window = WindowActivity()
        val activate = { driver.active(); Unit }
        val deactivate = { driver.pause(host) }
        window.resume(activate)
        assertTrue(events.isEmpty())
        window.focus(true, activate, deactivate)
        window.focus(false, activate, deactivate)
        assertFalse(awake)
        assertEquals(listOf(CameraAction.PAUSE), camera.actions)
        window.pause(deactivate)
        window.focus(true, activate, deactivate)
        assertEquals(listOf(LifecycleEvent.ACTIVE, LifecycleEvent.INACTIVE), events)
        window.resume(activate)
        assertEquals(LifecycleEvent.ACTIVE, events.last())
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
        AdapterBridgeState.phase = CameraPhase.HANDOFF
        RustCameraAdapter.openIngress(lease.cameraId)
        assertTrue("openIngress must not open before Rust ACTIVE", host.ingress.isEmpty())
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

    private class CameraViewMessenger : BinaryMessenger {
        var handler: BinaryMessenger.BinaryMessageHandler? = null
        override fun send(channel: String, message: ByteBuffer?) = send(channel, message, null)
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
            callback?.reply(StandardMethodCodec.INSTANCE.encodeSuccessEnvelope(null).apply { flip() })
        }
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {
            this.handler = handler
        }
        fun start() {
            val encoded = StandardMethodCodec.INSTANCE.encodeMethodCall(MethodCall("start", null))
            encoded.flip()
            checkNotNull(handler).onMessage(encoded) { }
        }
    }

    private object IdlePrivateWork : PrivateWork {
        override val faulted = false
        override fun begin(): Long? = null
        override fun phase(ticket: Long, phase: PrivateWorkPhase) = true
        override fun retirement(ticket: Long) = PrivateWorkRetirement.LIVE
        override fun retained(ticket: Long, facts: Int) = true
        override fun end(ticket: Long) {}
        override fun fault() {}
    }

    @Test fun refusedStartDuringPauseResendsOnceAfterForegroundReturns() {
        val controller = testMainActivityController()
        val activity = controller.get()
        activity.setContentView(FrameLayout(activity))
        shadowOf(activity.application).grantPermissions(Manifest.permission.CAMERA)
        val owner = AndroidVaultStorageGate.process.reserveOwner()
        val scope = MainActivity.NativeScope(
            MainActivity.ScopeKind.UNIFIED, "a".repeat(64), owner, 1,
        ).apply { committed = true }
        val sessions = Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
            arrayOf(VaultNativeSessions::class.java)) { _, method, arguments ->
            check(method.name in sessionMethods)
            testSessionReply(arguments)
        } as VaultNativeSessions
        val vault = AndroidVaultCoordinator({ error("No protected read") }, AndroidRustAdmission(),
            RoundScheduler(), sessions, { error("No custody") }, {})
        ReflectionHelpers.setField(activity, "nativeVault\$delegate", lazyOf(vault))
        val addressFlow = object : AddressFlowNative {
            override fun event(event: Int, ticket: Long, facts: Int) = LifecycleResult()
            override fun fragment(ticket: Long, text: ByteArray) = LifecycleResult()
            override fun snapshot(ticket: Long) = 0L
            override fun verify(ticket: Long): ByteArray? = null
        }
        val addressScan = AndroidVaultAddressScan(SystemVaultScheduler(), addressFlow, { false }, {},
            {}, IdlePrivateWork, { null })
        ReflectionHelpers.setField(activity, "addressScans\$delegate", lazyOf(addressScan))
        val driver = AndroidLifecycleDriver({ true }, RoundScheduler()) { event, _, _, _ ->
            if (event == LifecycleEvent.ACTIVE) {
                val effects = if (AdapterBridgeState.phase == CameraPhase.RESERVED &&
                    AdapterBridgeState.startRefused) {
                    AdapterBridgeState.resend = true
                    DirtyOwner.CAMERA
                } else 0
                LifecycleResult(dirtyOwners = effects, flags = LifecycleFlag.ADMITTED)
            } else LifecycleResult(flags = LifecycleFlag.ADMITTED)
        }
        driver.attach(activity.lifecycleHost)
        activity.lifecycleDriver = driver
        ReflectionHelpers.setField(activity, "isForeground", true)
        val handle = "a".repeat(64)
        val lease = checkNotNull(RustCameraAdapter.reserve(100, 7, handle, AdmissionFact.FOREGROUND))
        val messenger = CameraViewMessenger()
        val view = QrCameraView(activity, messenger, 7, handle, lease)
        assertTrue(RustCameraAdapter.attach(view, lease.cameraId))
        ReflectionHelpers.setField(activity, "nativeScope", scope)
        ReflectionHelpers.setField(activity, "isForeground", false)
        try {
            // A start while the Activity is paused is refused without an action.
            messenger.start()
            var starts = AdapterBridgeState.events.filter { it.first == LifecycleEvent.CAMERA_START }
            assertEquals(1, starts.size)
            assertEquals(0, starts.single().third and AdmissionFact.FOREGROUND)
            assertEquals(CameraPhase.RESERVED, AdapterBridgeState.phase)

            ReflectionHelpers.callInstanceMethod<Void>(activity, "resumeIfAdmitted")
            starts = AdapterBridgeState.events.filter { it.first == LifecycleEvent.CAMERA_START }
            assertEquals(2, starts.size)
            assertNotEquals(0, starts.last().third and AdmissionFact.FOREGROUND)
            assertEquals(CameraPhase.STARTING, AdapterBridgeState.phase)
            RustCameraAdapter.sync()
            assertEquals(CameraPhase.STARTING, RustCameraAdapter.currentSnapshot().phase)
        } finally {
            view.releaseCameraHost()
            owner.close()
        }
    }

    private class TestImage(private val timestamp: Long) {
        var closed = false
        val proxy: ImageProxy = Proxy.newProxyInstance(
            ImageProxy::class.java.classLoader,
            arrayOf(ImageProxy::class.java),
        ) { _, method, _ ->
            when (method.name) {
                "close" -> { closed = true; null }
                "getImageInfo" -> Proxy.newProxyInstance(
                    ImageInfo::class.java.classLoader,
                    arrayOf(ImageInfo::class.java),
                ) { _, infoMethod, _ ->
                    when (infoMethod.name) {
                        "getTimestamp" -> timestamp
                        "getRotationDegrees" -> 0
                        else -> null
                    }
                }
                "getWidth" -> 640
                "getHeight" -> 480
                "getFormat" -> 35
                else -> null
            }
        } as ImageProxy
    }

    @Test fun analyzeSkipsAndClosesFramesWhileDeliveryIsPendingThenRecovers() {
        val activity = testMainActivityController().get()
        activity.setContentView(FrameLayout(activity))
        shadowOf(activity.application).grantPermissions(Manifest.permission.CAMERA)
        val owner = AndroidVaultStorageGate.process.reserveOwner()
        val scope = MainActivity.NativeScope(MainActivity.ScopeKind.ADDRESS, "c".repeat(64), owner, 1)
            .apply { committed = true }
        ReflectionHelpers.setField(activity, "nativeScope", scope)
        ReflectionHelpers.setField(activity, "isForeground", true)

        val handle = "b".repeat(64)
        AdapterBridgeState.purpose = CameraPurpose.RECEIVE_ADDRESS.rust
        val lease = checkNotNull(RustCameraAdapter.reserve(100, 9, handle, AdmissionFact.FOREGROUND))
        var decodedPayload: ByteArray? = null
        var decodeCalls = 0
        val view = QrCameraView(activity, CameraViewMessenger(), 9, handle, lease) {
            decodeCalls++
            decodedPayload?.copyOf()
        }
        assertTrue(RustCameraAdapter.attach(view, lease.cameraId))
        val analyzer = QrCameraView::class.java.getDeclaredField("analyzer")
            .apply { isAccessible = true }.get(view) as ImageAnalysis.Analyzer
        val analyzing = QrCameraView::class.java.getDeclaredField("analyzing")
            .apply { isAccessible = true }.get(view) as AtomicBoolean

        try {
            // An empty frame closes the proxy and releases the admission flag immediately.
            val emptyFrame = TestImage(10L)
            analyzer.analyze(emptyFrame.proxy)
            assertTrue(emptyFrame.closed)
            assertFalse(analyzing.get())
            assertEquals(1, decodeCalls)
            assertEquals(0, AdapterBridgeState.frameSubmissions)

            // An ignored frame (claim == 0) also releases the admission flag immediately.
            decodedPayload = "ignored".encodeToByteArray()
            AdapterBridgeState.nextFrameClaim = 0L
            val ignoredFrame = TestImage(20L)
            analyzer.analyze(ignoredFrame.proxy)
            assertTrue(ignoredFrame.closed)
            assertFalse(analyzing.get())
            assertEquals(2, decodeCalls)
            assertEquals(1, AdapterBridgeState.frameSubmissions)

            // Hold main-thread delivery behind a queued runnable so analyzing stays true.
            AdapterBridgeState.nextFrameClaim = 7L
            decodedPayload = "accepted-1".encodeToByteArray()
            val acceptedFirst = TestImage(30L)
            val blockedSecond = TestImage(40L)
            val workerThread = Thread {
                analyzer.analyze(acceptedFirst.proxy)
                analyzer.analyze(blockedSecond.proxy)
            }
            workerThread.start()
            workerThread.join(5_000)
            assertFalse(workerThread.isAlive)

            assertTrue(acceptedFirst.closed)
            assertTrue(blockedSecond.closed)
            assertTrue("Admission flag must stay held while main delivery is pending", analyzing.get())
            assertEquals("Busy backpressure must skip decoding the second frame", 3, decodeCalls)
            assertEquals("Busy backpressure must skip JNI submission for the second frame", 2, AdapterBridgeState.frameSubmissions)
            assertTrue(AdapterBridgeState.deliveredFrames.isEmpty())

            // Drain main Looper: delivery finishes, claim is acknowledged, and admission reopens.
            shadowOf(Looper.getMainLooper()).idle()
            assertFalse(analyzing.get())
            assertEquals(
                listOf(Triple(lease.cameraId, 7L, CameraFrameDelivery.DELIVERED)),
                AdapterBridgeState.deliveredFrames,
            )

            AdapterBridgeState.nextFrameClaim = 8L
            decodedPayload = "accepted-2".encodeToByteArray()
            val acceptedThird = TestImage(50L)
            val secondWorker = Thread { analyzer.analyze(acceptedThird.proxy) }
            secondWorker.start()
            secondWorker.join(5_000)
            assertFalse(secondWorker.isAlive)
            assertTrue(acceptedThird.closed)
            assertTrue(analyzing.get())
            assertEquals(4, decodeCalls)
            assertEquals(3, AdapterBridgeState.frameSubmissions)

            shadowOf(Looper.getMainLooper()).idle()
            assertFalse(analyzing.get())
            assertEquals(2, AdapterBridgeState.deliveredFrames.size)
            assertEquals(Triple(lease.cameraId, 8L, CameraFrameDelivery.DELIVERED), AdapterBridgeState.deliveredFrames.last())
        } finally {
            view.releaseCameraHost()
            owner.close()
        }
    }
}
