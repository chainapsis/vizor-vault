package com.keplr.vizor.vault

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import androidx.camera.core.Camera
import androidx.camera.core.CameraInfo
import androidx.camera.core.CameraControl
import androidx.camera.core.CameraState
import androidx.camera.core.TorchState
import com.google.common.util.concurrent.ListenableFuture
import java.util.concurrent.TimeUnit
import androidx.camera.view.PreviewView
import androidx.lifecycle.MutableLiveData
import android.os.Looper
import android.view.View
import java.nio.ByteBuffer
import java.lang.reflect.Proxy
import java.util.concurrent.Executor
import java.util.concurrent.ThreadFactory
import java.util.concurrent.atomic.AtomicBoolean
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class QrCameraViewHandoffTest {
    /** Exact native owner/registry with synthetic STREAMING, never a camera or protected storage. */
    private class PreviewFixture : AutoCloseable {
        private val controller = testMainActivityController()
        val activity = controller.get()
        val privacy: AppPrivacyCover
        val gate = AndroidVaultStorageGate()
        val owner = gate.reserveOwner()
        val cameras = MainActivity::class.java.getDeclaredField("cameraAdmissions")
            .apply { isAccessible = true }.get(activity) as CameraAdmissionRegistry
        val messages = mutableListOf<MethodCall>()
        val channels = mutableListOf<String>()
        val publishedOnMain = mutableListOf<Boolean>()
        var incoming: BinaryMessenger.BinaryMessageHandler? = null
        private val messenger = Proxy.newProxyInstance(BinaryMessenger::class.java.classLoader,
            arrayOf(BinaryMessenger::class.java)) { _, method, args ->
            if (method.name == "setMessageHandler") incoming = args!![1] as? BinaryMessenger.BinaryMessageHandler
            if (method.name == "send") {
                val bytes = (args!![1] as ByteBuffer).duplicate().apply { flip() }
                messages.add(StandardMethodCodec.INSTANCE.decodeMethodCall(bytes))
                channels.add(args[0] as String)
                publishedOnMain.add(Looper.myLooper() == Looper.getMainLooper())
            }
            null
        } as BinaryMessenger
        val physical: CameraAdmission
        val view: QrCameraView
        val record: ScanCaptureRecord
        private val manager = CallbackDispatchManager(Executor { it.run() },
            ThreadFactory { Thread(it, "preview-presentation-host-test") })
        private val endpoint: CaptureCallbackEndpoint
        val preview: PreviewView
        val stream: MutableLiveData<PreviewView.StreamState>
        val tuples = mutableListOf<AppPrivacyTuple>()
        val engine = Any()
        init {
            activityField("isForeground", true)
            activity.setContentView(android.widget.FrameLayout(activity))
            controller.visible()
            privacy = AppPrivacyCover(activity, { true }, { true }, driver = TestPrivacyDriver(AppPrivacyState.OPEN))
            activityField("appPrivacyCover\$delegate", lazyOf(privacy))
            privacy.bind(engine, tuples::add)
            privacy.attach(engine) {}
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            privacy.testNativeState(AppPrivacyState.OPEN)
            assertEquals("released", privacy.ready(engine, tuples.last()).fields()["status"])
            check(cameras.beginScan("11".repeat(32), CameraPurpose.UNIFIED))
            physical = cameras.reserve(5, "11".repeat(32))!!
            view = QrCameraView(activity, messenger, 5, physical.handle, physical)
            record = ScanCaptureRecord(ScanCaptureSource(1, "22".repeat(32), physical.handle, 1, physical), view)
            check(cameras.associateRecord(physical, record))
            viewField("captureRecord", record)
            activity.scanSession.installTestCapture(record)
            installScope(1)
            val addresses = AndroidVaultAddressScan(activity.nativeVault, RoundScheduler(), { true }, { false },
                { error("No native scan") }, { error("No native address classification") }, { false }, {}, { 0 }, { _, _ -> }, {}, { 2 }, TestPrivateWork(), { _ -> null })
            activityField("addressScans\$delegate", lazyOf(addresses))
            endpoint = CaptureCallbackEndpoint(physical.token, 1, record, view, manager.acquire()!!)
            viewField("endpoint", endpoint)
            preview = QrCameraView::class.java.getDeclaredField("previewView")
                .apply { isAccessible = true }.get(view) as PreviewView
            stream = preview.previewStreamState as MutableLiveData<PreviewView.StreamState>
            view.observePreviewFrames()
        }
        fun installScope(generation: Long) {
            val kindClass = MainActivity::class.java.declaredClasses.single { it.simpleName == "ScopeKind" }
            val kind = kindClass.enumConstants!!.single { (it as Enum<*>).name == "UNIFIED" }
            val type = MainActivity::class.java.declaredClasses.single { it.simpleName == "NativeScope" }
            activityField("nativeScope", type.declaredConstructors.single().apply { isAccessible = true }
                .newInstance(kind, record.source.id, owner, generation))
        }
        fun pause(): SelectedScanBinding {
            record.fence {}
            return record.selectRequest(record.source, "33".repeat(32), 1, 3, SelectedScanTransportBounds.SPEND)
        }
        fun transfer(binding: SelectedScanBinding) = checkNotNull(cameras.transferConsumer(physical, binding.handle))
        fun activityField(name: String, value: Any?) = MainActivity::class.java.getDeclaredField(name)
            .apply { isAccessible = true }.set(activity, value)
        fun viewField(name: String, value: Any?) = QrCameraView::class.java.getDeclaredField(name)
            .apply { isAccessible = true }.set(view, value)
        fun requestTorch(value: Any?): Any? {
            val input = StandardMethodCodec.INSTANCE.encodeMethodCall(MethodCall("setTorch", value))
            input.flip()
            var response: Any? = "NO_REPLY"
            incoming!!.onMessage(input) { buffer ->
                val reply = buffer!!.duplicate().apply { flip() }
                response = try { StandardMethodCodec.INSTANCE.decodeEnvelope(reply) }
                    catch (error: io.flutter.plugin.common.FlutterException) { error.code }
            }
            shadowOf(Looper.getMainLooper()).idle()
            return response
        }
        fun observeTorch() = QrCameraView::class.java.getDeclaredMethod("observeTorch")
            .apply { isAccessible = true }.invoke(view)
        /** Flutter's public-frame proof through MainActivity's cover release path. */
        fun readyPrivacy(): CredentialOperationReply = (MainActivity::class.java
            .getDeclaredMethod("readyAppPrivacy", Any::class.java, AppPrivacyTuple::class.java)
            .apply { isAccessible = true }.invoke(activity, engine, tuples.last()) as CredentialOperationReply)
            .also { shadowOf(Looper.getMainLooper()).idle() }
        fun torchStates() = messages.filter { it.method == "torchState" }.map { it.arguments }
        /** Real window focus: updates hasWindowFocus() and calls onWindowFocusChanged. */
        fun focus(has: Boolean) {
            controller.windowFocusChanged(has)
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals(has, activity.hasWindowFocus())
        }
        fun assertOneFrame() {
            assertEquals(listOf("firstVideoFrame"), messages.map { it.method })
            assertEquals(mapOf("version" to 1, "viewId" to 5), messages.single().arguments)
            assertEquals(listOf("com.keplr.vizor.vault/qr-camera/5"), channels)
            assertEquals(listOf(true), publishedOnMain)
        }
        override fun close() {
            view.dispose(); endpoint.retire(); privacy.destroy()
            if (activity.window.decorView.isAttachedToWindow)
                activity.windowManager.removeViewImmediate(activity.window.decorView)
        }
    }

    private class TorchCamera(val hasFlash: Boolean = true) {
        val writes = mutableListOf<Boolean>()
        val state = MutableLiveData(TorchState.OFF)
        val cameraState = MutableLiveData(CameraState.create(CameraState.Type.CLOSED))
        val control = Proxy.newProxyInstance(CameraControl::class.java.classLoader,
            arrayOf(CameraControl::class.java)) { _, method, args ->
            if (method.name == "enableTorch") {
                val enabled = args!![0] as Boolean
                writes.add(enabled)
                state.value = if (enabled) TorchState.ON else TorchState.OFF
                object : ListenableFuture<Void?> {
                    override fun addListener(task: Runnable, executor: Executor) = executor.execute(task)
                    override fun cancel(interrupt: Boolean) = false
                    override fun isCancelled() = false
                    override fun isDone() = true
                    override fun get(): Void? = null
                    override fun get(timeout: Long, unit: TimeUnit): Void? = null
                }
            } else null
        } as CameraControl
        val info = Proxy.newProxyInstance(CameraInfo::class.java.classLoader,
            arrayOf(CameraInfo::class.java)) { _, method, _ -> when (method.name) {
                "hasFlashUnit" -> hasFlash
                "getTorchState" -> state
                "getCameraState" -> cameraState
                else -> null
            }
        } as CameraInfo
        val camera = Proxy.newProxyInstance(Camera::class.java.classLoader,
            arrayOf(Camera::class.java)) { _, method, _ -> when (method.name) {
                "getCameraInfo" -> info
                "getCameraControl" -> control
                else -> null
            }
        } as Camera
    }

    @Test fun aQueuedFrameDroppedAtTransientInactivityIsReadAgainAfterResume() {
        PreviewFixture().use { f ->
            val last = QrCameraView::class.java.getDeclaredField("lastFragment").apply { isAccessible = true }
            val analyzing = QrCameraView::class.java.getDeclaredField("analyzing")
                .apply { isAccessible = true }.get(f.view) as AtomicBoolean
            for (kind in CameraDeliveryKind.entries - CameraDeliveryKind.FATAL - CameraDeliveryKind.PREFLIGHT) {
                // analyze() recorded the fragment for dedup and queued its main delivery.
                last.set(f.view, "ur:test-request/static"); analyzing.set(true)
                // Transient onPause clears foreground but keeps a retained scan's admission.
                f.activityField("isForeground", false)
                assertTrue(f.cameras.isActive(f.physical))
                f.view.receiveFrame(CameraDelivery(kind, f.physical, bytes = byteArrayOf(1), text = "t1"))
                assertNull("$kind delivery dropped while inactive must release dedup", last.get(f.view))
                assertFalse(analyzing.get())
                // Resume: the same admission is live again and the same QR passes the dedup check.
                f.activityField("isForeground", true)
                assertTrue(f.activity.isCameraActive(f.physical))
                assertNotEquals("ur:test-request/static", last.get(f.view))
            }
        }
    }

    @Test fun torchDefaultsOffReportsHardwareStateAndSwitchesOffBeforeClose() {
        PreviewFixture().use { f ->
            val hardware = TorchCamera()
            f.viewField("camera", hardware.camera)
            f.observeTorch()
            assertEquals(listOf(false), hardware.writes)
            assertTrue(f.messages.isEmpty())
            f.stream.value = PreviewView.StreamState.STREAMING
            assertEquals(mapOf("version" to 1, "viewId" to 5, "available" to true,
                "enabled" to false), f.messages.last().arguments)
            assertNull(f.requestTorch(true))
            assertEquals(TorchState.ON, hardware.state.value)
            assertEquals(true, (f.messages.last().arguments as Map<*, *>)["enabled"])
            assertEquals("invalid_argument", f.requestTorch(1))
            assertTrue(f.record.ingressOpen)
            f.view.closeForLifecycle()
            assertEquals(false, hardware.writes.last())
            assertEquals(TorchState.OFF, hardware.state.value)
            assertFalse(hardware.state.hasObservers())
            assertEquals("camera_inactive", f.requestTorch(true))
            assertFalse(f.messages.any { it.method == "result" })
        }
    }

    @Test fun transientInactivityTurnsALitTorchOffAndOnlyTheCoverReleaseRepublishesIt() {
        PreviewFixture().use { f ->
            val hardware = TorchCamera()
            f.viewField("camera", hardware.camera)
            f.observeTorch()
            f.stream.value = PreviewView.StreamState.STREAMING
            assertNull(f.requestTorch(true))
            assertEquals(TorchState.ON, hardware.state.value)
            val before = f.torchStates()
            // onPause: foreground ends, the cover is held, and the retained capture pauses its torch.
            f.activityField("isForeground", false)
            f.privacy.protectForOsTransition()
            f.record.pauseTorch()
            assertEquals(false, hardware.writes.last())
            assertEquals(TorchState.OFF, hardware.state.value)
            assertEquals("Nothing is published while covered", before, f.torchStates())
            assertEquals("camera_inactive", f.requestTorch(true))
            // onResume: still covered until Flutter proves a public frame.
            f.activityField("isForeground", true)
            f.privacy.safeReturn()
            f.focus(true)
            f.record.republishTorch()
            assertEquals(before, f.torchStates())
            assertEquals("Still covered", "camera_inactive", f.requestTorch(true))
            assertFalse(hardware.writes.drop(2).contains(true))
            assertEquals("released", f.readyPrivacy().fields()["status"])
            val off = mapOf("version" to 1, "viewId" to 5, "available" to true, "enabled" to false)
            assertEquals(before + listOf(off), f.torchStates())
            // A later proof while already released does not repeat it.
            f.readyPrivacy()
            assertEquals(before + listOf(off), f.torchStates())
            // The foreground, focused release reopened the fence.
            assertNull(f.requestTorch(true))
            assertEquals(TorchState.ON, hardware.state.value)
        }
    }

    @Test fun aFocusOnlyIntervalTurnsALitTorchOffAndRepublishesOnReturn() {
        PreviewFixture().use { f ->
            val hardware = TorchCamera()
            f.viewField("camera", hardware.camera)
            f.observeTorch()
            f.stream.value = PreviewView.StreamState.STREAMING
            f.focus(true)
            assertNull(f.requestTorch(true))
            val before = f.torchStates()
            // The notification shade can take window focus without pausing the Activity.
            f.focus(false)
            assertEquals(false, hardware.writes.last())
            assertEquals(TorchState.OFF, hardware.state.value)
            assertEquals("No availability while fenced", before, f.torchStates())
            // Still foreground and uncovered, but the fence rejects a write until focus returns.
            val writes = hardware.writes.size
            assertEquals("camera_inactive", f.requestTorch(true))
            assertEquals(writes, hardware.writes.size)
            assertEquals(TorchState.OFF, hardware.state.value)
            f.focus(true)
            assertTrue("Focus return still waits for the global public-frame proof", f.privacy.held)
            assertEquals(before, f.torchStates())
            assertEquals("camera_inactive", f.requestTorch(true))
            assertEquals("released", f.readyPrivacy().fields()["status"])
            val off = mapOf("version" to 1, "viewId" to 5, "available" to true, "enabled" to false)
            assertEquals("Flutter resumes after focus returns; native reports again",
                before + listOf(off), f.torchStates())
            assertNull(f.requestTorch(true))
            assertEquals(TorchState.ON, hardware.state.value)
        }
    }

    @Test fun aFocusIntervalBeforeTheFirstFrameStillLeavesTheTorchUsable() {
        PreviewFixture().use { f ->
            val hardware = TorchCamera()
            f.viewField("camera", hardware.camera)
            f.observeTorch()
            f.focus(true)
            f.focus(false)
            // The return cannot reopen the fence before the first frame is presented.
            f.focus(true)
            assertTrue(f.torchStates().isEmpty())
            f.stream.value = PreviewView.StreamState.STREAMING
            assertTrue("The streaming frame is concealed until the global cover releases", f.messages.isEmpty())
            assertEquals("camera_inactive", f.requestTorch(true))
            assertEquals("released", f.readyPrivacy().fields()["status"])
            assertEquals(listOf("firstVideoFrame"), f.messages.filter { it.method == "firstVideoFrame" }.map { it.method })
            val off = mapOf("version" to 1, "viewId" to 5, "available" to true, "enabled" to false)
            assertEquals(listOf(off), f.torchStates())
            assertNull(f.requestTorch(true))
            assertEquals(TorchState.ON, hardware.state.value)
            assertEquals(true, (f.torchStates().last() as Map<*, *>)["enabled"])
        }
    }

    @Test fun aFirstFrameWhileUnfocusedPublishesNoTorchUntilFocusReturns() {
        PreviewFixture().use { f ->
            val hardware = TorchCamera()
            f.viewField("camera", hardware.camera)
            f.observeTorch()
            f.focus(true)
            f.focus(false)
            f.stream.value = PreviewView.StreamState.STREAMING
            assertTrue("The global cover also conceals first-frame metadata", f.messages.isEmpty())
            assertEquals("camera_inactive", f.requestTorch(true))
            assertFalse(hardware.writes.contains(true))
            assertTrue(f.torchStates().isEmpty())
            f.focus(true)
            assertTrue(f.messages.isEmpty())
            assertEquals("camera_inactive", f.requestTorch(true))
            assertEquals("released", f.readyPrivacy().fields()["status"])
            assertEquals(listOf("firstVideoFrame"), f.messages.filter { it.method == "firstVideoFrame" }.map { it.method })
            val off = mapOf("version" to 1, "viewId" to 5, "available" to true, "enabled" to false)
            assertEquals(listOf(off), f.torchStates())
            assertNull(f.requestTorch(true))
            assertEquals(TorchState.ON, hardware.state.value)
        }
    }

    @Test fun torchWithoutAFlashOrAVisibleOwnerCannotTurnOn() {
        PreviewFixture().use { f ->
            val hardware = TorchCamera(false)
            f.viewField("camera", hardware.camera)
            f.observeTorch()
            f.stream.value = PreviewView.StreamState.STREAMING
            assertEquals(false, (f.messages.last().arguments as Map<*, *>)["available"])
            assertEquals("torch_unavailable", f.requestTorch(true))
            assertFalse(hardware.writes.contains(true))
        }
        PreviewFixture().use { f ->
            val hardware = TorchCamera()
            f.viewField("camera", hardware.camera)
            f.observeTorch()
            f.stream.value = PreviewView.StreamState.STREAMING
            f.activityField("isForeground", false)
            assertEquals("camera_inactive", f.requestTorch(true))
            assertFalse(hardware.writes.contains(true))
        }
    }

    @Test fun coverReleaseCannotPublishTheStreamingFrameOfAReplacedCaptureOwner() {
        PreviewFixture().use { f ->
            val hardware = TorchCamera()
            f.viewField("camera", hardware.camera)
            f.observeTorch()
            f.focus(false)
            f.stream.value = PreviewView.StreamState.STREAMING
            assertTrue(f.messages.isEmpty())
            f.installScope(2)
            f.focus(true)
            assertEquals("released", f.readyPrivacy().fields()["status"])
            assertTrue("A cover release cannot renew a stale capture", f.messages.isEmpty())
            assertEquals("camera_inactive", f.requestTorch(true))
            assertFalse(hardware.writes.contains(true))
        }
    }

    @Test fun compatibleVisibleStreamPublishesOnlyTheExactMetadataOnce() {
        PreviewFixture().use { f ->
            assertEquals(PreviewView.ImplementationMode.COMPATIBLE, f.preview.implementationMode)
            assertTrue(f.stream.hasObservers())
            assertEquals(1f, f.view.view.alpha)
            assertTrue(f.view.view.isOpaque)
            assertEquals(android.graphics.Color.rgb(0x23, 0x28, 0x28),
                (f.view.view.background as android.graphics.drawable.ColorDrawable).color)
            f.stream.value = PreviewView.StreamState.IDLE
            assertTrue(f.messages.isEmpty())
            f.stream.value = PreviewView.StreamState.STREAMING
            f.assertOneFrame()
            assertFalse(f.stream.hasObservers())
            f.stream.value = PreviewView.StreamState.IDLE
            f.stream.value = PreviewView.StreamState.STREAMING
            f.assertOneFrame()
            assertTrue(f.record.ingressOpen)
        }
    }

    @Test fun aRealStreamObservedWhileFencedPublishesAfterSuccessfulRebindWithoutOpeningIngress() {
        PreviewFixture().use { f ->
            f.record.fence {}
            f.stream.value = PreviewView.StreamState.STREAMING
            assertTrue(f.messages.isEmpty())
            val binding = f.record.selectRequest(f.record.source, "33".repeat(32), 1, 3, SelectedScanTransportBounds.SPEND)
            val consumer = f.transfer(binding)
            assertFalse(f.view.rebindConsumer(f.record, 1, 3))
            assertTrue(f.messages.isEmpty())
            assertTrue(f.view.rebindConsumer(f.record, 1, 2))
            f.assertOneFrame()
            assertFalse(f.record.ingressOpen)
            assertFalse(f.activity.isCameraActive(consumer))
            assertNull(f.record.admit(ScanCaptureDebt.WORKER, 2))
            assertEquals(binding, f.record.previewPresentation!!.pausedBinding)
        }
    }

    @Test fun anIdlePreviewDoesNotReuseEarlierRenderingEvidenceAtTheRebind() {
        PreviewFixture().use { f ->
            f.record.fence {}
            f.stream.value = PreviewView.StreamState.STREAMING
            f.stream.value = PreviewView.StreamState.IDLE
            val binding = f.record.selectRequest(f.record.source, "33".repeat(32), 1, 3, SelectedScanTransportBounds.SPEND)
            f.transfer(binding)
            assertTrue(f.view.rebindConsumer(f.record, 1, 2))
            assertTrue(f.messages.isEmpty())
            f.stream.value = PreviewView.StreamState.STREAMING
            f.assertOneFrame()
            assertFalse(f.record.ingressOpen)
        }
    }

    @Test fun firstStreamCanArriveAfterTheSuccessfulPausedRebind() {
        PreviewFixture().use { f ->
            val binding = f.pause(); f.transfer(binding)
            assertTrue(f.view.rebindConsumer(f.record, 1, 2))
            assertTrue(f.messages.isEmpty())
            f.stream.value = PreviewView.StreamState.STREAMING
            f.assertOneFrame()
            assertFalse(f.record.ingressOpen)
        }
    }

    @Test fun selectedTransferKeepsTheAlreadyPublishedPreviewAndDoesNotReplay() {
        PreviewFixture().use { f ->
            val host = f.view.view
            f.stream.value = PreviewView.StreamState.STREAMING
            f.assertOneFrame()
            val binding = f.pause(); f.transfer(binding)
            assertTrue(f.view.rebindConsumer(f.record, 1, 2))
            f.view.observePreviewFrames()
            assertFalse(f.stream.hasObservers())
            assertSame(host, f.view.view)
            f.assertOneFrame()
        }
    }

    @Test fun unsafeOrStalePresentationsCannotLatchOrPublishAFrame() {
        val mutations: List<(PreviewFixture) -> Unit> = listOf(
            { it.activityField("isForeground", false) },
            { it.activityField("recoveryStarting", true) },
            { AndroidScanSession::class.java.getDeclaredField("unifiedPrivacyId").apply { isAccessible = true }.set(it.activity.scanSession, "44".repeat(32)) },
            { AndroidScanSession::class.java.getDeclaredField("addressPrivacyId").apply { isAccessible = true }.set(it.activity.scanSession, "44".repeat(32)) },
            { it.privacy.protectForOsTransition() },
            { it.activity.scanSession.installTestCapture(null) },
            { it.installScope(2) },
            { it.viewField("admission", it.physical.copy(token = it.physical.token + 1)) },
            { it.viewField("viewId", 6) },
            { it.owner.block() },
            { check(it.cameras.completeIntake(it.physical)) },
        )
        mutations.forEachIndexed { index, mutate ->
            PreviewFixture().use { f ->
                mutate(f)
                f.stream.value = PreviewView.StreamState.STREAMING
                assertTrue("Unsafe preview case $index", f.messages.isEmpty())
            }
        }
    }

    @Test fun aStaleConsumerEpochCannotPublishEvenWithRealRenderingEvidence() {
        PreviewFixture().use { f ->
            f.viewField("presentationConsumerEpoch", 2L)
            f.stream.value = PreviewView.StreamState.STREAMING
            assertTrue(f.messages.isEmpty())
            assertFalse(f.activity.canPublishCameraPreview(f.record, f.physical, 5, 2))
        }
    }

    @Test fun aBackgroundObservationIsNotReusedAtTheSelectedRebind() {
        PreviewFixture().use { f ->
            f.activityField("isForeground", false)
            f.stream.value = PreviewView.StreamState.STREAMING
            f.activityField("isForeground", true)
            val binding = f.pause(); f.transfer(binding)
            assertTrue(f.view.rebindConsumer(f.record, 1, 2))
            assertTrue(f.messages.isEmpty())
        }
    }

    @Test fun disposeRemovesTheObserverAndRejectsLateRenderingBeforeCleanupFinishes() {
        PreviewFixture().use { f ->
            val startup = f.record.admit(ScanCaptureDebt.STARTUP, 1)!!
            try {
                f.view.dispose()
                assertNull(f.record.previewPresentation)
                assertFalse(f.stream.hasObservers())
                f.stream.value = PreviewView.StreamState.STREAMING
                assertTrue(f.messages.isEmpty())
            } finally { startup.close() }
        }
    }

    @Test fun lifecycleCloseAlsoRemovesTheObserverWithoutWaitingForAFrame() {
        PreviewFixture().use { f ->
            f.view.closeForLifecycle()
            assertFalse(f.stream.hasObservers())
            assertNull(f.record.previewPresentation)
            f.stream.value = PreviewView.StreamState.STREAMING
            assertTrue(f.messages.isEmpty())
        }
    }

    @Test fun offMainRenderingObservationRechecksForegroundOnTheMainThread() {
        PreviewFixture().use { f ->
            val method = QrCameraView::class.java.getDeclaredMethod("previewStreamChanged", PreviewView.StreamState::class.java)
                .apply { isAccessible = true }
            Thread { method.invoke(f.view, PreviewView.StreamState.STREAMING) }.apply { start(); join() }
            assertTrue(f.messages.isEmpty())
            f.activityField("isForeground", false)
            shadowOf(Looper.getMainLooper()).idle()
            assertTrue(f.messages.isEmpty())
        }
    }

    private class Fixture {
        val activity = testMainActivityController().get()
        private val messenger = Proxy.newProxyInstance(BinaryMessenger::class.java.classLoader,
            arrayOf(BinaryMessenger::class.java)) { _, _, _ -> null } as BinaryMessenger
        val view = QrCameraView(activity, messenger, 5, null, null)
        val physical = CameraAdmission(1, 5, "11".repeat(32), 1, CameraPurpose.UNIFIED)
        val record = ScanCaptureRecord(ScanCaptureSource(1, "22".repeat(32), physical.handle, 1, physical), view)
        val manager = CallbackDispatchManager(Executor { it.run() }, ThreadFactory { Thread(it, "camera-handoff-host-test") })
        val endpoint = CaptureCallbackEndpoint(physical.token, 1, record, view, manager.acquire()!!)
        val analyzing = field("analyzing").get(view) as AtomicBoolean
        init {
            field("captureRecord").set(view, record)
            field("endpoint").set(view, endpoint)
            record.fence {}
            record.selectRequest(record.source, "33".repeat(32), 1, 3, SelectedScanTransportBounds.SPEND)
            analyzing.set(true)
        }
        private fun field(name: String) = QrCameraView::class.java.getDeclaredField(name).apply { isAccessible = true }
    }
    @Test fun consumerRebindUnblocksTheSameActorWithoutReplacingTheNativeHostOrEndpoint() {
        val f = Fixture(); val host = f.view.view
        try {
            assertTrue(f.view.rebindConsumer(f.record, 1, 2))
            assertFalse("The source first-frame gate must not block every selected fragment", f.analyzing.get())
            assertSame(host, f.view.view)
            assertEquals(1, f.manager.workerCreations)
            assertEquals(f.physical, f.record.source.admission)
        } finally { f.endpoint.retire() }
    }
    @Test fun wrongEpochCannotUnblockTheActorOrRebindItsEndpoint() {
        val f = Fixture(); val host = f.view.view
        try {
            assertFalse(f.view.rebindConsumer(f.record, 1, 3))
            assertTrue(f.analyzing.get()); assertSame(host, f.view.view)
            assertTrue(f.view.rebindConsumer(f.record, 1, 2))
            assertFalse(f.analyzing.get()); assertEquals(1, f.manager.workerCreations)
        } finally { f.endpoint.retire() }
    }
}
