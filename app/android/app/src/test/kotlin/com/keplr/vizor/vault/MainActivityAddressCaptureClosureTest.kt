package com.keplr.vizor.vault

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
    @Test fun unifiedCancellationJoinsAnAlreadyRetiringAddressAlias() {
        val f = Fixture()
        val coordinator = (MainActivity::class.java.getDeclaredField("unifiedScans\$delegate")
            .apply { isAccessible = true }.get(f.activity) as Lazy<*>).value as AndroidUnifiedScanCoordinator
        val target = AndroidUnifiedScanCoordinator::class.java.getDeclaredField("target")
            .apply { isAccessible = true }.get(coordinator) as UnifiedScanTarget
        assertNotEquals(f.source, f.selected)
        assertNotEquals("34".repeat(32), f.selected)
        f.addresses.verify(f.id) {}
        f.addresses.interrupt()
        assertTrue(f.addresses.ownsHandle(f.selected))
        assertFalse(f.addresses.owns(f.id, f.selected))
        var joined: Result<Unit>? = null
        target.cancel(f.id, "address", f.selected, false) { joined = it }
        assertNull("The retiring alias still owes native cleanup", joined)
        f.scheduler.drain()
        assertTrue(joined!!.isSuccess)
        f.addresses.acknowledgeHidden(f.id) { assertTrue(it.isSuccess) }
        f.scheduler.drain()
        f.owner.close()
    }

    @Test fun userAddressCancelRemainsDistinctFromInterruptAndCleanupFailure() {
        val user = Fixture()
        user.addresses.cancelAndDrain(user.id, userCancelled = true) {}
        assertEquals(listOf(true), user.revocations)
        assertEquals(0, user.protections)
        user.addresses.interrupt()
        assertTrue(user.protections > 0)
        assertEquals(1, user.revocations.size)
        val fault = Fixture(); fault.nativeCancelStatus = 99
        fault.addresses.cancelAndDrain(fault.id, userCancelled = true) {}
        assertTrue(fault.addresses.hasCleanupFault)
        assertTrue(fault.protections > 0)
        val interrupted = Fixture(); interrupted.addresses.interrupt()
        assertEquals(listOf(false), interrupted.revocations)
        val expired = Fixture(timed = true); expired.scheduler.clock += 1_000
        expired.addresses.cancelAndDrain(expired.id, userCancelled = true) {}
        assertEquals(listOf(false), expired.revocations)
    }

    @Test fun transientPauseStillDiscardsAStandaloneAddressScan() {
        val activity = testMainActivityController().get()
        val work = TestActivityPrivateWork(activity)
        val scheduler = RoundScheduler()
        val id = "12".repeat(32)
        val kind = MainActivity::class.java.declaredClasses.single { it.simpleName == "ScopeKind" }
        val scope = MainActivity::class.java.getDeclaredMethod("reserveScope", kind, String::class.java, Boolean::class.javaPrimitiveType)
            .apply { isAccessible = true }.invoke(activity, kind.enumConstants.single { it.toString() == "ADDRESS" }, id, false)
        val root = scope.javaClass.getDeclaredField("owner").apply { isAccessible = true }.get(scope) as AndroidVaultStorageGate.Owner
        val vault = AndroidVaultCoordinator({ error("No protected read") }, AndroidRustAdmission(), scheduler,
            Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader, arrayOf(VaultNativeSessions::class.java)) { _, method, arguments ->
                if (method.name == "sessionTransition") testSessionReply(arguments) else error("No native session")
            } as VaultNativeSessions, { root }, {})
        val revocations = mutableListOf<Boolean>()
        val addresses = AndroidVaultAddressScan(vault, scheduler, { true }, { false },
            { java.nio.ByteBuffer.allocate(44).putInt(0).put(ByteArray(32) { 3 }).putInt(2).putInt(0).array() },
            { error("No candidate") }, { true }, {}, { 0 }, { _, cancelled -> revocations.add(cancelled) },
            {}, { 2 }, TestPrivateWork(), { root.privateWork })
        for ((name, value) in listOf("nativeVault\$delegate" to vault, "addressScans\$delegate" to addresses)) {
            MainActivity::class.java.getDeclaredField(name).apply { isAccessible = true }.set(activity, lazyOf(value))
        }
        org.robolectric.Shadows.shadowOf(activity.getSystemService(android.os.PowerManager::class.java)).setIsInteractive(true)
        org.robolectric.Shadows.shadowOf(activity.getSystemService(android.app.KeyguardManager::class.java)).setIsDeviceLocked(false)
        MainActivity::class.java.getDeclaredField("isForeground").apply { isAccessible = true }.set(activity, true)
        addresses.start(id) { assertTrue(it.isSuccess) }
        work.retire(PrivateWorkRetirement.INACTIVE)
        MainActivity::class.java.getDeclaredMethod("onPause").apply { isAccessible = true }.invoke(activity)
        scheduler.drain()
        assertEquals(listOf(false), revocations)
        addresses.acknowledgeHidden(id) { assertTrue(it.isSuccess) }
        scheduler.drain()
        root.close()
    }

    private class Reply : MethodChannel.Result {
        var value: Any? = null; var error: String? = null
        var onSuccess: () -> Unit = {}
        override fun success(result: Any?) { value = result; onSuccess() }
        override fun error(code: String, message: String?, details: Any?) { error = code }
        override fun notImplemented() = fail("Unexpected method")
    }
    private class Fixture(val timed: Boolean = false) {
        val id = "12".repeat(32); val source = "23".repeat(32); val selected: String
        val activity = testMainActivityController().get()
        val gate = AndroidVaultStorageGate(); val owner = gate.reserveOwner(); val use = owner.acquireUse()
        val record: ScanCaptureRecord
        val scheduler = RoundScheduler()
        val addresses: AndroidVaultAddressScan
        var releases = 0
        var nativeCancelStatus = 0
        var protections = 0
        val revocations = mutableListOf<Boolean>()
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
            val kindClass = MainActivity::class.java.declaredClasses.single { it.simpleName == "ScopeKind" }
            val kind = kindClass.enumConstants!!.single { (it as Enum<*>).name == "ADDRESS" }
            val scopeClass = MainActivity::class.java.declaredClasses.single { it.simpleName == "NativeScope" }
            val scope = scopeClass.declaredConstructors.single().apply { isAccessible = true }.newInstance(kind, id, owner, 1L)
            MainActivity::class.java.getDeclaredField("nativeScope").apply { isAccessible = true }.set(activity, scope)
            MainActivity::class.java.getDeclaredField("currentCapture").apply { isAccessible = true }.set(activity, record)
            val vault = AndroidVaultCoordinator({ error("No protected store access") }, AndroidRustAdmission(),
            scheduler, Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                    arrayOf(VaultNativeSessions::class.java)) { _, method, arguments ->
                if (method.name == "sessionTransition") testSessionReply(arguments) else error("No native session") } as VaultNativeSessions,
                { owner }, {}, nativeAccess = object : VaultNativeAccess by DirectVaultNativeAccess {
                    override fun verifyAddress(handle: ByteArray, address: ByteArray): ByteArray =
                        throw VaultFailure(VaultFailureCode.CANCELLED)
                })
            addresses = AndroidVaultAddressScan(vault, scheduler, { true }, { registry.hasOwner },
                { error("No new scan") }, { addressClassification() }, { false }, { registry.clearHandle(it)?.invoke() },
                { nativeCancelStatus }, { _, userCancelled -> revocations.add(userCancelled) }, { protections++ }, { 2 }, TestPrivateWork(), { _ -> null })
            val lease = AndroidQrLifetimeLease(ByteArray(32) { 0x34 }, if (timed) AndroidQrLifetime.Timed(scheduler.now() + 100) else AndroidQrLifetime.Untimed)
            try {
                selected = addresses.adoptCandidate(id, lease, syntheticReceiveAddress(),
                    UnifiedCaptureStop(source, physical).transfer(physical), 2,
                    PrivateWorkEffects { TestPrivateWork() }.bind(RustPrivateWork.UNIFIED_SCAN, owner,
                        { it() }, {}, {})!!).getOrThrow().handle
                check(record.selectAddress(record.source, selected))
            } finally { lease.close() }
            MainActivity::class.java.getDeclaredField("addressScans\$delegate").apply { isAccessible = true }.set(activity, lazyOf(addresses))
        }
        fun args() = mapOf<String, Any?>("version" to 1, "id" to id)
        fun call(handler: String, method: String, args: Map<String, Any?>, onSuccess: () -> Unit = {}): Reply {
            val result = Reply().also { it.onSuccess = onSuccess }
            val fn = MainActivity::class.java.getDeclaredMethod(handler, MethodCall::class.java, MethodChannel.Result::class.java).apply { isAccessible = true }
            assertEquals(true, fn.invoke(activity, MethodCall(method, args), result))
            return result
        }
    }
    @Test fun preparedAddressUsesActualCancelCameraAckThenFreshLogicalSdkHiddenOrder() {
        val f = Fixture()
        val cancelled = f.call("handleAddressCloseCall", "cancelVaultAddressScan", f.args())
        f.scheduler.drain()
        assertNull(cancelled.error); assertNotNull(cancelled.value)
        assertFalse(f.record.acknowledgeSelection(f.record.source, f.selected, "address"))
        assertNull(f.record.selectedMailbox); assertTrue(f.owner.isCurrent); assertTrue(f.addresses.hasOwner)
        val cameraHidden = f.call("handleScanPresentationCall", "acknowledgeScanPresentation",
            f.args() + mapOf("handle" to f.selected, "selection" to "address"))
        assertNull(cameraHidden.error); assertEquals(1, f.releases)
        assertTrue("Camera-hidden is not logical address-result-hidden", f.owner.isCurrent)
        assertTrue(f.addresses.hasOwner)
        val sdkHidden = f.call("handleAddressCloseCall", "acknowledgeVaultAddressScanHidden", f.args())
        f.scheduler.drain()
        assertNull(sdkHidden.error); assertFalse(f.addresses.hasOwner); assertFalse(f.owner.isCurrent)
    }
    @Test fun cachedCameraReceiptBeforeCancelStillNeedsAFreshLogicalHiddenReceipt() {
        val f = Fixture()
        val camera = f.args() + mapOf("handle" to f.selected, "selection" to "address")
        f.call("handleScanPresentationCall", "acknowledgeScanPresentation", camera)
        assertTrue(f.record.presentationReleased); assertTrue(f.owner.isCurrent)
        f.call("handleAddressCloseCall", "cancelVaultAddressScan", f.args()); f.scheduler.drain()
        // The Dart callback may just join its cached success here: no new camera RPC.
        assertTrue(f.owner.isCurrent); assertTrue(f.addresses.hasOwner)
        assertEquals(1, f.releases)
        val logical = f.call("handleAddressCloseCall", "acknowledgeVaultAddressScanHidden", f.args())
        f.scheduler.drain()
        assertNull(logical.error); assertFalse(f.owner.isCurrent); assertFalse(f.addresses.hasOwner)
        assertEquals(1, f.releases)
    }
    @Test fun logicalHiddenReplyFollowsCaptureAndOwnerRelease() {
        val f = Fixture()
        f.call("handleAddressCloseCall", "cancelVaultAddressScan", f.args())
        f.scheduler.drain()
        f.call("handleScanPresentationCall", "acknowledgeScanPresentation",
            f.args() + mapOf("handle" to f.selected, "selection" to "address"))
        var replies = 0
        val logical = f.call("handleAddressCloseCall", "acknowledgeVaultAddressScanHidden", f.args()) {
            assertTrue(f.record.closedAndDrained)
            assertTrue(f.record.presentationReleased)
            assertFalse(f.owner.isCurrent)
            assertFalse(f.addresses.hasOwner)
            val field = MainActivity::class.java.getDeclaredField("nativeScope").apply { isAccessible = true }
            assertNull(field.get(f.activity))
            assertNotNull(f.gate.observationTicket())
            replies++
        }
        f.scheduler.drain()
        assertNull(logical.error)
        assertEquals(1, replies)
    }
    @Test fun foreignAddressCancellationCannotConsumeTheCurrentPreparedAlias() {
        val f = Fixture()
        val reply = f.call("handleAddressCloseCall", "cancelVaultAddressScan", f.args() + ("id" to "56".repeat(32)))
        assertEquals("absent", (reply.value as Map<*, *>)["status"])
        assertTrue(f.record.acknowledgeSelection(f.record.source, f.selected, "address"))
        assertTrue(f.owner.isCurrent); assertEquals(0, f.releases)
    }
}
