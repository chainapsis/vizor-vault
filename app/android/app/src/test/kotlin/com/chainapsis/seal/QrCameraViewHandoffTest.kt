package com.chainapsis.seal

import io.flutter.plugin.common.BinaryMessenger
import java.lang.reflect.Proxy
import java.util.concurrent.Executor
import java.util.concurrent.ThreadFactory
import java.util.concurrent.atomic.AtomicBoolean
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class QrCameraViewHandoffTest {
    private class Fixture {
        val activity = Robolectric.buildActivity(MainActivity::class.java).get()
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
            record.selectRequest(record.source, "33".repeat(32), 1, 3, AndroidQrLifetime.Untimed, SelectedScanTransportBounds.SPEND)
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
