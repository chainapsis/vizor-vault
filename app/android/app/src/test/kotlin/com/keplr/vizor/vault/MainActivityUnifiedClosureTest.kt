package com.keplr.vizor.vault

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
    private class Fixture(val lifetime: AndroidQrLifetime = AndroidQrLifetime.Untimed, withSdk: Boolean = false) {
        val id = "ab".repeat(32); val source = "cd".repeat(32); val selected: String
        val scheduler = RoundScheduler()
        var rounds: AndroidSigningRoundAdapter? = null
        var sdk: RoundNativeFake? = null
        val activity = testMainActivityController().get()
        val work = TestActivityPrivateWork(activity)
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
            if (withSdk) {
                val native = RoundNativeFake().apply { lifetimeKind = 2; remaining = 0 }
                sdk = native
                val adapter = AndroidSigningRoundAdapter(scheduler, native, RoundProtectedFake(native), { true },
                    { cameras.beginScan(it, CameraPurpose.SHARED_SPEND) }, { cameras.clearHandle(it)?.invoke() }, {}, native::decode)
                rounds = adapter
                val packet = java.nio.ByteBuffer.allocate(56).putInt(0).put(native.scan).putInt(1).putInt(1)
                    .putInt(2).putInt(0).putInt(3).array()
                selected = UnifiedRoundAdoption.consume(packet, lifetime, scheduler.now()).use {
                    adapter.adoptInitial(id, it, record, true).getOrThrow().handle
                }
                val shared = AndroidSharedSpendCoordinator(scheduler, RoundProtectedFake(native), { true },
                    { cameras.beginScan(it, CameraPurpose.SHARED_SPEND) }, { cameras.clearHandle(it)?.invoke() }, {})
                AndroidSharedSpendCoordinator::class.java.getDeclaredField("rounds").apply { isAccessible = true }.set(shared, adapter)
                field("sharedSpends\$delegate", lazyOf(shared))
                binding = record.selectedBinding!!
            } else {
                selected = "ef".repeat(32)
                binding = record.selectRequest(record.source, selected, 1, 3, lifetime, SelectedScanTransportBounds.ROUND)
            }
            check(cameras.transferConsumer(physical, selected) != null)
            check(record.acknowledgeSelection(record.source, selected))
            val scopeKind = MainActivity::class.java.declaredClasses.single { it.simpleName == "ScopeKind" }
            val kind = scopeKind.enumConstants!!.single { (it as Enum<*>).name == "SHARED_SPEND" }
            val scopeType = MainActivity::class.java.declaredClasses.single { it.simpleName == "NativeScope" }
            val scope = scopeType.declaredConstructors.single().apply { isAccessible = true }.newInstance(kind, id, owner, 1L)
            field("nativeScope", scope); field("currentCapture", record)
            work.bind(RustPrivateWork.UNIFIED_SCAN, owner) {
                MainActivity::class.java.getDeclaredMethod("interruptScanOwners", Boolean::class.javaPrimitiveType)
                    .apply { isAccessible = true }.invoke(activity, false)
            }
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
            val adapter = rounds
            if (adapter != null) assertTrue(adapter.cameraStopped(selected))
            else assertTrue(record.selectedMailbox!!.ready(binding, 3, 3, lifetime))
        }
    }

    @Test fun unifiedStartRejectsOldOrAmbiguousInputBeforeNativeAdmission() {
        val activity = testMainActivityController().get()
        val method = MainActivity::class.java.getDeclaredMethod("handleUnifiedCall", MethodCall::class.java,
            MethodChannel.Result::class.java).apply { isAccessible = true }
        val input = mapOf<String, Any?>("version" to 2, "id" to "ab".repeat(32), "purpose" to "address")
        for (invalid in listOf(input - "purpose", input + ("purpose" to "request"), input + ("version" to 1),
            input + ("version" to 2.0), input + ("version" to true), input + ("unexpected" to "field"))) {
            val reply = Reply()
            assertEquals(true, method.invoke(activity, MethodCall("startUnifiedScan", invalid), reply))
            assertEquals("invalid_argument", reply.error); assertNull(reply.value)
            assertNull(MainActivity::class.java.getDeclaredField("nativeScope").apply { isAccessible = true }.get(activity))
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

    @Test fun terminalCloseOfAnAbsentSdkStageStillRetainsThenReleasesItsCapturedStorageOwner() {
        val f = Fixture()
        val reply = f.call("handleRoundCall", "terminateSigningOperation", mapOf("version" to 1, "id" to f.id))
        assertNull(reply.value); assertTrue(f.owner.isCurrent)
        f.stopped()
        assertEquals("absent", (reply.value as Map<*, *>)["status"])
        assertTrue(f.owner.isCurrent); assertFalse(f.record.presentationReleased)
        f.call("handleScanPresentationCall", "acknowledgeScanPresentation", f.presentationArgs())
        assertFalse(f.owner.isCurrent); assertEquals(1, f.viewReleases)
    }

    @Test fun handlelessCancelAfterFailedStartCompletesAbsentWithoutANativeOwner() {
        val activity = testMainActivityController().get()
        val method = MainActivity::class.java.getDeclaredMethod("handleRoundCall", MethodCall::class.java,
            MethodChannel.Result::class.java).apply { isAccessible = true }
        val args = mapOf("version" to 1, "id" to "ab".repeat(32))
        repeat(2) {
            val reply = Reply()
            assertEquals(true, method.invoke(activity, MethodCall("cancelSigningScan", args), reply))
            assertNull(reply.error)
            assertEquals(args + ("status" to "absent"), reply.value)
        }
        for (invalid in listOf(args + ("version" to 2), args + ("extra" to true),
                               args + ("handle" to "cd".repeat(32)), args - "id")) {
            val reply = Reply()
            assertEquals(true, method.invoke(activity, MethodCall("cancelSigningScan", invalid), reply))
            assertEquals("invalid_argument", reply.error)
            assertNull(reply.value)
        }
    }

    @Test fun handlelessCancelCannotRetireADifferentLiveRoundOrCancelItsOwnWithoutAHandle() {
        val f = Fixture(withSdk = true)
        val reply = f.call("handleRoundCall", "cancelSigningScan", mapOf("version" to 1, "id" to "fe".repeat(32)))
        assertNull(reply.error)
        assertEquals("absent", (reply.value as Map<*, *>)["status"])
        val rejected = f.call("handleRoundCall", "cancelSigningScan", mapOf("version" to 1, "id" to f.id))
        assertEquals("invalid_argument", rejected.error)
        assertTrue(f.rounds!!.hasOwner)
        assertTrue(f.owner.isCurrent)
        assertTrue(f.cameras.hasOwner)
    }

    @Test fun lateTerminalCloseWithoutAnyOwnerRemainsRecognizedAndIdempotent() {
        val activity = testMainActivityController().get()
        val method = MainActivity::class.java.getDeclaredMethod("handleRoundCall", MethodCall::class.java,
            MethodChannel.Result::class.java).apply { isAccessible = true }
        val args = mapOf("version" to 1, "id" to "ab".repeat(32))
        repeat(2) {
            val reply = Reply()
            assertEquals(true, method.invoke(activity, MethodCall("terminateSigningOperation", args), reply))
            assertNull(reply.error)
            assertEquals(args + ("status" to "absent"), reply.value)
        }
    }

    @Test fun lateTerminalCloseStillRejectsMalformedArguments() {
        val activity = testMainActivityController().get()
        val method = MainActivity::class.java.getDeclaredMethod("handleRoundCall", MethodCall::class.java,
            MethodChannel.Result::class.java).apply { isAccessible = true }
        val args = mapOf("version" to 1, "id" to "ab".repeat(32))
        for (invalid in listOf(args + ("version" to 2), args + ("extra" to true), args - "id")) {
            val reply = Reply()
            assertEquals(true, method.invoke(activity, MethodCall("terminateSigningOperation", invalid), reply))
            assertEquals("invalid_argument", reply.error)
            assertNull(reply.value)
        }
    }

    @Test fun lateTerminalCloseDoesNotRetireADifferentLiveRound() {
        val f = Fixture(withSdk = true)
        val otherId = "fe".repeat(32)
        val reply = f.call("handleRoundCall", "terminateSigningOperation", mapOf("version" to 1, "id" to otherId))
        assertNull(reply.error)
        assertEquals("absent", (reply.value as Map<*, *>)["status"])
        assertTrue(f.rounds!!.hasOwner)
        assertTrue(f.owner.isCurrent)
        assertTrue(f.cameras.hasOwner)
    }
    @Test fun readyAdoptionStoppedTransitionInvalidatesPriorNativeAdmissionTickets() {
        val f = Fixture(withSdk = true)
        f.record.close {}; f.stopped()
        val admission = MainActivity::class.java.getDeclaredField("rustAdmission").apply { isAccessible = true }.get(f.activity) as AndroidRustAdmission
        val before = admission.ticket()
        val lazyCoordinator = MainActivity::class.java.getDeclaredField("unifiedScans\$delegate").apply { isAccessible = true }.get(f.activity) as Lazy<*>
        val coordinator = lazyCoordinator.value as AndroidUnifiedScanCoordinator
        val target = AndroidUnifiedScanCoordinator::class.java.getDeclaredField("target").apply { isAccessible = true }.get(coordinator) as UnifiedScanTarget
        assertTrue(target.cameraStopped(f.id, f.selected))
        assertFalse(admission.isCurrent(before))
    }

    @Test fun actualStopDuringVerificationCannotPublishTheQueuedReview() = checkLifecycleDuringVerification(stop = true)

    @Test fun transientPauseDuringVerificationKeepsTheRoundAndPublishesTheReviewBehindTheCover() =
        checkLifecycleDuringVerification(stop = false)

    private fun checkLifecycleDuringVerification(stop: Boolean) {
        val f = Fixture(withSdk = true)
        org.robolectric.Shadows.shadowOf(f.activity.getSystemService(android.os.PowerManager::class.java)).setIsInteractive(true)
        org.robolectric.Shadows.shadowOf(f.activity.getSystemService(android.app.KeyguardManager::class.java)).setIsDeviceLocked(false)
        assertTrue(AndroidAutoLock.deviceSafe(f.activity))
        f.ready()
        val pending = f.call("handleRoundCall", "acknowledgeSigningScanHidden", f.selectedArgs())
        assertNull(pending.value)
        assertNull(pending.error)
        assertTrue(f.scheduler.workers.isNotEmpty())
        // Exercise the real Activity callback; OS wallet locking is a separate
        // native/actual-store lane, and Robolectric cannot load device JNI.
        f.activity.lifecycleWalletLock = { true }
        val sessions = object : VaultNativeSessions {
            override fun sessionTransition(command: Int, nowMs: Long, ticket: Long) =
                testSessionReply(arrayOf<Any?>(command, nowMs, ticket))
            override fun beginPhrase(): ByteArray = error("No phrase access")
            override fun beginAccountExport(kind: Int, intent: ByteArray): ByteArray = error("No account access")
            override fun cancelAccountExport(token: ByteArray) = 0
            override fun abortDraft(token: ByteArray) = 0
            override fun cancelHandle(handle: ByteArray) = 0
            override fun reset() = true
        }
        val idleVault = AndroidVaultCoordinator({ error("No protected read") }, AndroidRustAdmission(),
            f.scheduler, sessions, { error("No new owner") }, {})
        val idleAddress = AndroidVaultAddressScan(idleVault, f.scheduler, { false }, { false },
            { error("No new scan") }, { error("No address classification") }, { false }, {}, { 0 }, { _, _ -> }, {}, { 2 }, TestPrivateWork(), { _ -> null })
        for ((name, value) in listOf("nativeVault\$delegate" to idleVault, "addressScans\$delegate" to idleAddress)) {
            MainActivity::class.java.getDeclaredField(name).apply { isAccessible = true }.set(f.activity, lazyOf(value))
        }
        val pause = MainActivity::class.java.getDeclaredMethod("onPause").apply { isAccessible = true }
        f.work.retire(PrivateWorkRetirement.INACTIVE)
        pause.invoke(f.activity)
        if (stop) f.work.retire(PrivateWorkRetirement.BACKGROUND)
        if (stop) MainActivity::class.java.getDeclaredMethod("onStop").apply { isAccessible = true }.invoke(f.activity)
        f.scheduler.drain()
        assertEquals(0, f.sdk!!.approvals)
        if (stop) {
            assertNull(pending.value)
            assertEquals("vault_cancelled", pending.error)
            assertEquals(1, f.sdk!!.terminals)
        } else {
            // The immutable review is retained behind the cover; approval still needs a fresh gesture.
            assertNull(pending.error)
            assertEquals("reviewing", (pending.value as Map<*, *>)["phase"])
            assertEquals(0, f.sdk!!.terminals)
            assertTrue(f.rounds!!.hasOwner)
        }
    }

    @Test fun sdkPrepareStillRejectsBeforeActualCameraAndAppWorkDrain() {
        val f = Fixture(withSdk = true)
        val reply = f.call("handleRoundCall", "acknowledgeSigningScanHidden", f.selectedArgs())
        assertEquals("vault_storage", reply.error); assertNull(reply.value)
        assertTrue(f.scheduler.workers.isEmpty()); assertTrue(f.owner.isCurrent)
        assertFalse(f.record.closedAndDrained); assertEquals(0, f.viewReleases)
    }

    @Test fun consumeOfScanningStateReturnsATypedErrorInsteadOfThrowingOnThePlatformThread() {
        val f = Fixture()
        val reply = f.call("handleUnifiedCall", "consumeSelectedScanState", f.selectedArgs() + ("revision" to 1))
        assertEquals("vault_busy", reply.error); assertNull(reply.value)
        assertTrue(f.owner.isCurrent); assertEquals(0, f.stops)
    }

    @Test fun actualDartOrderPreparesReviewAfterClosedAndOnlyThenAcknowledgesRenderedPresentation() {
        val f = Fixture(withSdk = true); f.ready()
        assertFalse(f.record.presentationReleased)
        val ready = f.call("handleUnifiedCall", "readSelectedScanState", f.selectedArgs()).value as Map<*, *>
        f.call("handleUnifiedCall", "consumeSelectedScanState", f.selectedArgs() + ("revision" to ready["revision"]))
        val review = f.call("handleRoundCall", "acknowledgeSigningScanHidden", f.selectedArgs())
        assertNull(review.value); f.scheduler.drain()
        assertNull(review.error)
        assertEquals("reviewing", (review.value as Map<*, *>)["phase"])
        assertFalse("Preparing metadata must not invent the later rendered-hidden ACK", f.record.presentationReleased)
        assertTrue(f.owner.isCurrent); assertEquals(0, f.viewReleases)
        val hidden = f.call("handleScanPresentationCall", "acknowledgeScanPresentation", f.presentationArgs())
        assertEquals("hidden", (hidden.value as Map<*, *>)["status"])
        assertEquals(1, f.viewReleases); assertTrue(f.owner.isCurrent)
    }

    @Test fun lostReviewReplyCancellationClosesTheCapturedSdkOwnerAfterItsScanStageIsGone() {
        val f = Fixture(withSdk = true); f.ready()
        val ready = f.call("handleUnifiedCall", "readSelectedScanState", f.selectedArgs()).value as Map<*, *>
        f.call("handleUnifiedCall", "consumeSelectedScanState", f.selectedArgs() + ("revision" to ready["revision"]))
        f.call("handleRoundCall", "acknowledgeSigningScanHidden", f.selectedArgs())
        f.scheduler.drain() // The native reply may be lost before the caller receives this review.
        assertTrue(f.rounds!!.hasOwner); assertFalse(f.rounds!!.ownsCamera(f.selected))
        val cancelled = f.call("handleRoundCall", "cancelSigningScan", f.selectedArgs())
        f.scheduler.drain()
        assertNull(cancelled.error); assertNotNull(cancelled.value)
        assertFalse(f.rounds!!.hasOwner)
        assertTrue("SDK retirement is not the rendered capture hidden ACK", f.owner.isCurrent)
        assertFalse(f.record.presentationReleased)
        assertFalse(f.record.selectedMailbox!!.hasContractFault)
        f.call("handleScanPresentationCall", "acknowledgeScanPresentation", f.presentationArgs())
        assertFalse(f.owner.isCurrent); assertNotNull(f.gate.observationTicket())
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
        f.ready()
        f.call("handleScanPresentationCall", "acknowledgeScanPresentation", f.presentationArgs())
        assertTrue("A foreign cancel must not leave a deferred parent close", f.owner.isCurrent)
    }
}
