package com.keplr.vizor.vault

import androidx.camera.lifecycle.ProcessCameraProvider
import com.google.common.util.concurrent.ListenableFuture
import io.flutter.plugin.common.BinaryMessenger
import java.lang.reflect.Proxy
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class CaptureProviderRegistrationTest {
    private class ThrowingFuture(private val enqueue: Boolean) : ListenableFuture<ProcessCameraProvider> {
        var pending: Runnable? = null
        var providerReads = 0
        override fun addListener(listener: Runnable, executor: Executor) {
            if (enqueue) pending = Runnable { executor.execute(listener) }
            throw IllegalStateException("Registration outcome is uncertain")
        }
        override fun get(): ProcessCameraProvider { providerReads++; error("A retired callback must not bind a provider") }
        override fun get(timeout: Long, unit: TimeUnit) = get()
        override fun cancel(mayInterruptIfRunning: Boolean) = false
        override fun isCancelled() = false
        override fun isDone() = false
    }
    private class Fixture {
        val activity = Robolectric.buildActivity(MainActivity::class.java).get()
        val gate = AndroidVaultStorageGate(); val owner = gate.reserveOwner()
        val cameras = MainActivity::class.java.getDeclaredField("cameraAdmissions").apply { isAccessible = true }.get(activity) as CameraAdmissionRegistry
        private val messenger = Proxy.newProxyInstance(BinaryMessenger::class.java.classLoader,
            arrayOf(BinaryMessenger::class.java)) { _, _, _ -> null } as BinaryMessenger
        val view = QrCameraView(activity, messenger, 5, null, null)
        val record: ScanCaptureRecord
        val startup: ScanCaptureRecord.Debt
        init {
            check(cameras.beginScan("11".repeat(32), CameraPurpose.UNIFIED))
            val physical = cameras.reserve(5, "11".repeat(32))!!
            record = ScanCaptureRecord(ScanCaptureSource(1, "22".repeat(32), physical.handle, 1, physical), view)
            check(cameras.associateRecord(physical, record))
            startup = record.admit(ScanCaptureDebt.STARTUP, 1)!!
            viewField("admission", physical); viewField("captureRecord", record)
            viewField("startupDebt", startup); viewField("providerPending", true)
            viewField("captureUse", owner.acquireUse())
            val kindClass = MainActivity::class.java.declaredClasses.single { it.simpleName == "ScopeKind" }
            val kind = kindClass.enumConstants!!.single { (it as Enum<*>).name == "UNIFIED" }
            val scopeClass = MainActivity::class.java.declaredClasses.single { it.simpleName == "NativeScope" }
            val scope = scopeClass.declaredConstructors.single().apply { isAccessible = true }.newInstance(kind, record.source.id, owner, 1L)
            MainActivity::class.java.getDeclaredField("nativeScope").apply { isAccessible = true }.set(activity, scope)
            MainActivity::class.java.getDeclaredField("currentCapture").apply { isAccessible = true }.set(activity, record)
        }
        private fun viewField(name: String, value: Any?) = QrCameraView::class.java.getDeclaredField(name).apply { isAccessible = true }.set(view, value)
        fun startupCount() = (ScanCaptureRecord::class.java.getDeclaredField("debts").apply { isAccessible = true }.get(record) as IntArray)[ScanCaptureDebt.STARTUP.ordinal]
        fun register(future: ThrowingFuture) = registerCaptureProviderListener(future,
            CaptureProviderDelivery(view, record, startup, future), Executor { it.run() }, record)
        fun assertQuarantined() {
            assertTrue(record.hasCleanupFault); assertFalse(record.closedAndDrained); assertFalse(record.presentationReleased)
            assertFalse(owner.isCurrent); assertTrue(gate.hasCleanupFault)
            assertFalse(cameras.complete(record.source.admission)); assertFalse(cameras.beginScan("33".repeat(32), CameraPurpose.UNIFIED))
            assertNull(record.admit(ScanCaptureDebt.WORKER, 1))
            var failure: Result<Unit>? = null; record.close { failure = it }
            assertEquals(VaultFailureCode.STORAGE, (failure!!.exceptionOrNull() as VaultFailure).code)
        }
    }
    @Test fun enqueueThenThrowKeepsTheExactStartupTicketUntilTheLateFaultedCallbackFinishes() {
        val f = Fixture(); val future = ThrowingFuture(true)
        f.register(future)
        f.assertQuarantined(); assertEquals(1, f.startupCount())
        future.pending!!.run()
        assertEquals(0, f.startupCount()); assertEquals(0, future.providerReads)
        f.assertQuarantined()
    }
    @Test fun noLateCallbackReportsFaultWithoutInventingAClosedCameraOrDischargingStartup() {
        val f = Fixture(); val future = ThrowingFuture(false)
        f.register(future)
        assertNull(future.pending); assertEquals(1, f.startupCount()); assertEquals(0, future.providerReads)
        f.assertQuarantined()
    }
}
