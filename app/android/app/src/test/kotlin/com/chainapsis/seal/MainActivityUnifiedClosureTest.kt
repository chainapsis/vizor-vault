package com.chainapsis.seal

import android.os.SystemClock
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.time.Duration
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowSystemClock

/** Real native handlers and storage ownership, without a Flutter engine, JNI or a device. */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class MainActivityUnifiedClosureTest {
    private class Reply(val loseDelivery: Boolean = false) : MethodChannel.Result {
        var value: Any? = null; var error: String? = null
        override fun success(result: Any?) {
            if (loseDelivery) throw IllegalStateException("Synthetic reply loss")
            value = result
        }
        override fun error(code: String, message: String?, details: Any?) { error = code }
        override fun notImplemented() = fail("Unexpected method")
    }
    private class Fixture(val lifetime: AndroidQrLifetime = AndroidQrLifetime.Untimed) {
        val id = "ab".repeat(32); val source = "cd".repeat(32); val selected = "ef".repeat(32)
        val activity = Robolectric.buildActivity(MainActivity::class.java).get()
        val gate = AndroidVaultStorageGate(); val owner = gate.reserveOwner(); val captureUse = owner.acquireUse()
        val cameras = MainActivity::class.java.getDeclaredField("cameraAdmissions").apply { isAccessible = true }.get(activity) as CameraAdmissionRegistry
        val physical: CameraAdmission
        val record: ScanCaptureRecord
        val binding: SelectedScanBinding
        var stops = 0; var viewReleases = 0
        init {
            check(cameras.beginScan(source, CameraPurpose.UNIFIED)); physical = cameras.reserve(9, source)!!
            record = ScanCaptureRecord(ScanCaptureSource(1, id, source, 1, physical), object : ScanCaptureResources {
                override fun stop(record: ScanCaptureRecord) { stops++ }
                override fun appWorkDrained(record: ScanCaptureRecord) {
                    record.observeChannelRetired(record.source); captureUse.close(); record.observeCaptureUseClosed(record.source)
                }
                override fun releasePresentation(record: ScanCaptureRecord) { viewReleases++ }
            })
            check(cameras.associateRecord(physical, record)); record.fence {}
            binding = record.selectRequest(record.source, selected, 1, 3, lifetime)
            check(cameras.transferConsumer(physical, selected) != null)
            check(record.acknowledgeSelection(record.source, selected))
            val scopeKind = MainActivity::class.java.declaredClasses.single { it.simpleName == "ScopeKind" }
            val kind = scopeKind.enumConstants!!.single { (it as Enum<*>).name == "SHARED_SPEND" }
            val scopeType = MainActivity::class.java.declaredClasses.single { it.simpleName == "NativeScope" }
            val scope = scopeType.declaredConstructors.single().apply { isAccessible = true }.newInstance(kind, id, owner, 1L)
            field("nativeScope", scope); field("currentCapture", record)
        }
        private fun field(name: String, value: Any?) = MainActivity::class.java.getDeclaredField(name).apply { isAccessible = true }.set(activity, value)
        fun call(handler: String, method: String, args: Map<String, Any?>, reply: Reply = Reply()): Reply {
            val fn = MainActivity::class.java.getDeclaredMethod(handler, MethodCall::class.java, MethodChannel.Result::class.java).apply { isAccessible = true }
            assertEquals(true, fn.invoke(activity, MethodCall(method, args), reply))
            return reply
        }
        fun selectedArgs() = mapOf<String, Any?>("version" to 1, "id" to id, "handle" to selected)
        fun presentationArgs() = selectedArgs() + ("selection" to "request")
        fun stopped() {
            record.observeConcealed(record.source); record.observeEndpointRetired(record.source)
            record.observeUnbound(record.source); record.observeCameraClosed(record.source)
        }
        fun ready() {
            record.close {}; stopped()
            assertTrue(record.selectedMailbox!!.ready(binding, 3, 3, lifetime))
        }
    }

    @Test fun selectedCancellationJoinsTheRetainedCaptureEvenWhenTheSigningStageIsAlreadyAbsent() {
        val f = Fixture()
        val reply = f.call("handleRoundCall", "cancelSigningScan", f.selectedArgs())
        assertNull(reply.value); assertNull(reply.error); assertEquals(1, f.stops)
        assertTrue(f.owner.isCurrent); assertEquals(0, f.viewReleases)
        f.stopped()
        assertEquals("absent", (reply.value as Map<*, *>)["status"])
        assertTrue(f.owner.isCurrent); assertTrue(f.cameras.hasOwner)
        val hidden = f.call("handleScanPresentationCall", "acknowledgeScanPresentation", f.presentationArgs())
        assertEquals("hidden", (hidden.value as Map<*, *>)["status"])
        assertEquals(1, f.viewReleases); assertFalse(f.cameras.hasOwner); assertFalse(f.owner.isCurrent)
        assertNotNull(f.gate.observationTicket())
    }
    @Test fun normalReadyPresentationReleasesCaptureWithoutClosingTheSelectedCustodyOwner() {
        val f = Fixture(); f.ready()
        val hidden = f.call("handleScanPresentationCall", "acknowledgeScanPresentation", f.presentationArgs())
        assertEquals("hidden", (hidden.value as Map<*, *>)["status"])
        assertTrue(f.owner.isCurrent); assertEquals(1, f.viewReleases)
        assertFalse(f.cameras.hasOwner)
        val retired = f.call("handleUnifiedCall", "readSelectedScanState", f.selectedArgs())
        assertEquals("retired", (retired.value as Map<*, *>)["status"])
    }
    @Test fun prematureWrongSelectionAndExtraFieldsCannotHideTheLiveCamera() {
        val f = Fixture()
        assertEquals("vault_storage", f.call("handleScanPresentationCall", "acknowledgeScanPresentation", f.presentationArgs()).error)
        f.ready()
        assertEquals("vault_storage", f.call("handleScanPresentationCall", "acknowledgeScanPresentation", f.presentationArgs() + ("selection" to "address")).error)
        assertEquals("invalid_argument", f.call("handleScanPresentationCall", "acknowledgeScanPresentation", f.presentationArgs() + ("content" to "review")).error)
        assertEquals(0, f.viewReleases); assertTrue(f.owner.isCurrent)
    }
    @Test fun lostHiddenReplyKeepsExactAbsenceAndARepeatedAckIsIdempotent() {
        val f = Fixture(); f.ready()
        try { f.call("handleScanPresentationCall", "acknowledgeScanPresentation", f.presentationArgs(), Reply(true)); fail("Reply was not lost") }
        catch (_: java.lang.reflect.InvocationTargetException) { }
        assertTrue(f.record.presentationReleased); assertEquals(1, f.viewReleases)
        val repeat = f.call("handleScanPresentationCall", "acknowledgeScanPresentation", f.presentationArgs())
        assertEquals("hidden", (repeat.value as Map<*, *>)["status"]); assertEquals(1, f.viewReleases)
        assertTrue(f.owner.isCurrent)
    }
    @Test fun readAndConsumeUseTheNativeRevisionAndExpiredConsumedReadyBecomesANewError() {
        val now = SystemClock.elapsedRealtime()
        val f = Fixture(AndroidQrLifetime.Timed(now + 20)); f.ready()
        val read = f.call("handleUnifiedCall", "readSelectedScanState", f.selectedArgs()).value as Map<*, *>
        val revision = read["revision"] as Int
        val consumed = f.call("handleUnifiedCall", "consumeSelectedScanState", f.selectedArgs() + ("revision" to revision)).value as Map<*, *>
        assertEquals("consumed", consumed["status"])
        ShadowSystemClock.advanceBy(Duration.ofMillis(21))
        val expired = f.call("handleUnifiedCall", "readSelectedScanState", f.selectedArgs()).value as Map<*, *>
        assertEquals("expired", expired["code"]); assertEquals("error", expired["phase"])
        assertEquals(false, expired["consumed"]); assertTrue((expired["revision"] as Int) > revision)
        assertFalse(expired.containsKey("lifetime")); assertFalse(expired.containsKey("progress"))
        val stale = f.call("handleUnifiedCall", "consumeSelectedScanState", f.selectedArgs() + ("revision" to revision)).value as Map<*, *>
        assertEquals("changed", stale["status"])
    }
    @Test fun foreignSelectedHandleCannotCancelOrRetireTheCurrentCapture() {
        val f = Fixture()
        val wrong = f.selectedArgs() + ("handle" to "99".repeat(32))
        val read = f.call("handleUnifiedCall", "readSelectedScanState", wrong).value as Map<*, *>
        assertEquals("absent", read["status"])
        f.call("handleRoundCall", "cancelSigningScan", wrong)
        assertEquals(0, f.stops + f.viewReleases); assertTrue(f.owner.isCurrent)
    }
}
