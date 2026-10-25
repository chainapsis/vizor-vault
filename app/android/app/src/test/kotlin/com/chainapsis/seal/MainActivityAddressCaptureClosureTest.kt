package com.chainapsis.seal

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.reflect.Proxy
import javax.crypto.Cipher
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class MainActivityAddressCaptureClosureTest {
    private class Reply : MethodChannel.Result {
        var value: Any? = null; var error: String? = null
        override fun success(result: Any?) { value = result }
        override fun error(code: String, message: String?, details: Any?) { error = code }
        override fun notImplemented() = fail("Unexpected method")
    }
    private class Fixture {
        val id = "12".repeat(32); val source = "23".repeat(32); val selected = "34".repeat(32)
        val activity = Robolectric.buildActivity(MainActivity::class.java).get()
        val gate = AndroidVaultStorageGate(); val owner = gate.reserveOwner(); val use = owner.acquireUse()
        val record: ScanCaptureRecord
        var releases = 0
        init {
            val registry = MainActivity::class.java.getDeclaredField("cameraAdmissions").apply { isAccessible = true }.get(activity) as CameraAdmissionRegistry
            check(registry.beginScan(source, CameraPurpose.UNIFIED)); val physical = registry.reserve(3, source)!!
            record = ScanCaptureRecord(ScanCaptureSource(1, id, source, 1, physical), object : ScanCaptureResources {
                override fun stop(record: ScanCaptureRecord) {}
                override fun appWorkDrained(record: ScanCaptureRecord) {
                    record.observeChannelRetired(record.source); use.close(); record.observeCaptureUseClosed(record.source)
                }
                override fun releasePresentation(record: ScanCaptureRecord) { releases++ }
            })
            check(registry.associateRecord(physical, record))
            record.close {}
            record.observeConcealed(record.source); record.observeEndpointRetired(record.source)
            record.observeUnbound(record.source); record.observeCameraClosed(record.source)
            check(record.selectAddress(record.source, selected))
            val kindClass = MainActivity::class.java.declaredClasses.single { it.simpleName == "ScopeKind" }
            val kind = kindClass.enumConstants!!.single { (it as Enum<*>).name == "ADDRESS" }
            val scopeClass = MainActivity::class.java.declaredClasses.single { it.simpleName == "NativeScope" }
            val scope = scopeClass.declaredConstructors.single().apply { isAccessible = true }.newInstance(kind, id, owner, 1L)
            MainActivity::class.java.getDeclaredField("nativeScope").apply { isAccessible = true }.set(activity, scope)
            MainActivity::class.java.getDeclaredField("currentCapture").apply { isAccessible = true }.set(activity, record)
            val scheduler = RoundScheduler()
            val vault = AndroidVaultCoordinator({ error("No protected store access") }, AndroidRustAdmission(),
                object : VaultAuthenticator {
                    override fun authenticate(cipher: Cipher, reason: String, success: (Cipher?) -> Unit,
                        failure: (VaultFailureCode) -> Unit): AutoCloseable = error("No authentication")
                }, scheduler, Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                    arrayOf(VaultNativeSessions::class.java)) { _, _, _ -> error("No native session") } as VaultNativeSessions,
                { owner }, {})
            val addresses = AndroidVaultAddressScan(vault, scheduler, { true }, { registry.hasOwner },
                { error("No new scan") }, { addressClassification() }, { false }, { registry.clearHandle(it)?.invoke() },
                { 0 }, {}, { 2 })
            MainActivity::class.java.getDeclaredField("addressScans\$delegate").apply { isAccessible = true }.set(activity, lazyOf(addresses))
        }
        fun args() = mapOf<String, Any?>("version" to 1, "id" to id)
        fun call(handler: String, method: String, args: Map<String, Any?>): Reply {
            val result = Reply()
            val fn = MainActivity::class.java.getDeclaredMethod(handler, MethodCall::class.java, MethodChannel.Result::class.java).apply { isAccessible = true }
            assertEquals(true, fn.invoke(activity, MethodCall(method, args), result))
            return result
        }
    }
    @Test fun preparedAddressCancellationConsumesOnlyItsAliasAndKeepsCustodyThroughBothHiddenBoundaries() {
        val f = Fixture()
        val cancelled = f.call("handleAddressCloseCall", "cancelVaultAddressScan", f.args())
        assertNull(cancelled.error); assertNotNull(cancelled.value)
        assertFalse(f.record.acknowledgeSelection(f.record.source, f.selected, "address"))
        assertNull(f.record.selectedMailbox); assertTrue(f.owner.isCurrent)
        val sdkHidden = f.call("handleAddressCloseCall", "acknowledgeVaultAddressScanHidden", f.args())
        assertNull(sdkHidden.error); assertTrue(f.owner.isCurrent)
        assertFalse(f.record.presentationReleased); assertEquals(0, f.releases)
        val rendered = f.call("handleScanPresentationCall", "acknowledgeScanPresentation",
            f.args() + mapOf("handle" to f.selected, "selection" to "address"))
        assertNull(rendered.error); assertEquals("hidden", (rendered.value as Map<*, *>)["status"])
        assertFalse(f.owner.isCurrent); assertEquals(1, f.releases)
    }
    @Test fun foreignAddressCancellationCannotConsumeTheCurrentPreparedAlias() {
        val f = Fixture()
        val reply = f.call("handleAddressCloseCall", "cancelVaultAddressScan", f.args() + ("id" to "56".repeat(32)))
        assertEquals("absent", (reply.value as Map<*, *>)["status"])
        assertTrue(f.record.acknowledgeSelection(f.record.source, f.selected, "address"))
        assertTrue(f.owner.isCurrent); assertEquals(0, f.releases)
    }
}
