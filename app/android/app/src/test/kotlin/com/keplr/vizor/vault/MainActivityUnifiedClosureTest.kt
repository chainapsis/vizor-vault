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
    private class Fixture(withSdk: Boolean = false, wireEvents: Boolean = false) {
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
                val native = RoundNativeFake()
                sdk = native
                val adapter = AndroidSigningRoundAdapter(scheduler, native, RoundProtectedFake(native), { true },
                    { cameras.beginScan(it, CameraPurpose.SHARED_SPEND) }, { cameras.clearHandle(it)?.invoke() },
                    { value -> if (wireEvents) MainActivity::class.java.getDeclaredMethod("deliverSharedSpendEvent", Map::class.java)
                        .apply { isAccessible = true }.invoke(activity, value) }, native::decode)
                rounds = adapter
                val packet = java.nio.ByteBuffer.allocate(48).putInt(0).put(native.scan).putInt(1).putInt(1)
                    .putInt(3).array()
                selected = UnifiedRoundAdoption.consume(packet).use {
                    adapter.adoptInitial(id, it, record, true).getOrThrow().handle
                }
                val shared = AndroidSharedSpendCoordinator(scheduler, RoundProtectedFake(native), { true },
                    { cameras.beginScan(it, CameraPurpose.SHARED_SPEND) }, { cameras.clearHandle(it)?.invoke() }, {})
                AndroidSharedSpendCoordinator::class.java.getDeclaredField("rounds").apply { isAccessible = true }.set(shared, adapter)
                field("sharedSpends\$delegate", lazyOf(shared))
                binding = record.selectedBinding!!
            } else {
                selected = "ef".repeat(32)
                binding = record.selectRequest(record.source, selected, 1, 3, SelectedScanTransportBounds.ROUND)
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
            else assertTrue(record.selectedMailbox!!.ready(binding, 3, 3))
        }

        fun scopeId(): String? {
            val scope = MainActivity::class.java.getDeclaredField("nativeScope").apply { isAccessible = true }.get(activity)
                ?: return null
            return scope.javaClass.getDeclaredField("id").apply { isAccessible = true }.get(scope) as String
        }

        fun signedPredecessor() {
            ready()
            val value = call("handleUnifiedCall", "readSelectedScanState", selectedArgs()).value as Map<*, *>
            call("handleUnifiedCall", "consumeSelectedScanState", selectedArgs() + ("revision" to value["revision"]))
            val first = call("handleRoundCall", "acknowledgeSigningScanHidden", selectedArgs())
            scheduler.drain()
            val review = first.value as Map<*, *>
            rounds!!.finish(id, review["reviewId"] as String, review["binding"] as String) { it.getOrThrow() }
            scheduler.drain()
            val hidden = call("handleScanPresentationCall", "acknowledgeScanPresentation", presentationArgs())
            assertNull(hidden.error); assertTrue(record.presentationReleased)
        }

        fun currentRecord(): ScanCaptureRecord = MainActivity::class.java.getDeclaredField("currentCapture")
            .apply { isAccessible = true }.get(activity) as ScanCaptureRecord

        fun completeCapture() {
            val current = currentRecord()
            current.observeConcealed(current.source); current.observeEndpointRetired(current.source)
            current.observeUnbound(current.source); current.observeCameraClosed(current.source)
        }

        fun acknowledgeDirectHidden(alias: String) {
            if (!currentRecord().presentationReleased) {
                val method = MainActivity::class.java.getDeclaredMethod("retireDirectCapture", String::class.java, String::class.java)
                    .apply { isAccessible = true }
                assertEquals(true, method.invoke(activity, id, alias))
            }
            assertTrue(currentRecord().presentationReleased)
            assertFalse(cameras.hasOwner)
        }

        fun replacementCapture(closeCapture: Boolean = true): String {
            val native = checkNotNull(sdk)
            val adapter = checkNotNull(rounds)
            native.beginState = 4; native.outcome = 3; native.nativeId = "99".repeat(32)
            native.scan.fill(10); native.review.fill(12); native.terminal = ByteArray(32) { 9 }
            val alias = adapter.start(id).getOrThrow().handle
            val camera = checkNotNull(cameras.reserve(10, alias))
            val use = owner.acquireUse()
            val next = ScanCaptureRecord(ScanCaptureSource(1, id, alias, 1, camera), object : ScanCaptureResources {
                override fun stop(record: ScanCaptureRecord) = Unit
                override fun appWorkDrained(record: ScanCaptureRecord) {
                    record.observeChannelRetired(record.source); use.close(); record.observeCaptureUseClosed(record.source)
                }
                override fun releasePresentation(record: ScanCaptureRecord) = Unit
            })
            assertTrue(cameras.associateRecord(camera, next)); next.fence {}
            assertTrue(adapter.attachCapture(id, alias, next))
            field("currentCapture", next)
            assertTrue(adapter.scanFrame(alias, byteArrayOf(1)).getOrThrow().complete)
            next.close {}
            if (closeCapture) {
                completeCapture()
                assertTrue(adapter.cameraStopped(alias))
            }
            return alias
        }
    }

    @Test fun joinedCancelCannotAdvertiseRetainedOwnerAfterTerminalDrain() {
        for (cameraFirst in listOf(false, true)) {
            val f = Fixture(withSdk = true); f.signedPredecessor()
            val alias = f.replacementCapture(closeCapture = false)
            if (cameraFirst) { assertTrue(f.rounds!!.cancelCamera(alias)); f.scheduler.drain() }
            val args = mapOf("version" to 1, "id" to f.id, "handle" to alias)
            val cancelled = f.call("handleRoundCall", "cancelSigningScan", args)
            f.scheduler.drain()
            assertNull(cancelled.value); assertNull(cancelled.error)
            assertTrue("Native abort retains the original response while capture close waits", f.rounds!!.hasOwner)
            val terminal = f.call("handleRoundCall", "terminateSigningOperation", mapOf("version" to 1, "id" to f.id))
            f.scheduler.drain()
            assertFalse(f.rounds!!.hasOwner)
            assertNull(cancelled.value); assertNull(terminal.value)
            f.completeCapture(); f.scheduler.drain()
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            assertNull(cancelled.error); assertNull(terminal.error)
            assertEquals(mapOf("version" to 1, "id" to f.id, "status" to if (cameraFirst) "absent" else "revoked", "retained" to false), cancelled.value)
            // Direct close has no selected ACK and still holds its presentation
            // and root. Retention correctness is independent of that later barrier.
            assertFalse(f.currentRecord().presentationReleased); assertTrue(f.cameras.hasOwner)
            assertNotNull(f.scopeId()); assertNull(f.gate.observationTicket())
            f.acknowledgeDirectHidden(alias)
            assertNull(f.scopeId()); assertNotNull(f.gate.observationTicket())
            assertEquals(1, f.sdk!!.commits); assertEquals(1, f.sdk!!.approvals)
        }
    }

    private fun assertSettledAbortAssociation(f: Fixture, alias: String) {
        val args = mapOf("version" to 1, "id" to f.id, "handle" to alias)
        fun cancel(arguments: Map<String, Any?>) = f.call("handleRoundCall", "cancelSigningScan", arguments).also {
            f.scheduler.drain(); assertNull(it.error)
        }
        assertEquals(mapOf("version" to 1, "id" to f.id, "status" to "absent", "retained" to true), cancel(args).value)
        f.acknowledgeDirectHidden(alias)
        assertEquals(mapOf("version" to 1, "id" to f.id, "status" to "absent", "retained" to false),
            cancel(args + ("handle" to "fe".repeat(32))).value)
        assertEquals(mapOf("version" to 1, "id" to f.id, "status" to "absent", "retained" to true), cancel(args).value)
        // Restore the fake's producer metadata, not native ownership, for exact replay inspection.
        f.sdk!!.nativeId = "11".repeat(32)
        assertTrue(f.rounds!!.redisplay(f.id).isSuccess)
        val fresh = f.rounds!!.start(f.id).getOrThrow().handle
        assertEquals(mapOf("version" to 1, "id" to f.id, "status" to "absent", "retained" to false), cancel(args).value)
        assertTrue(f.rounds!!.allowsCamera(fresh))
        assertEquals(1, f.sdk!!.commits); assertEquals(1, f.sdk!!.approvals)
        f.rounds!!.cancelScan(f.id, fresh) {}; f.scheduler.drain()
        f.call("handleRoundCall", "terminateSigningOperation", mapOf("version" to 1, "id" to f.id))
        f.scheduler.drain()
        assertFalse(f.rounds!!.hasOwner)
    }

    @Test fun cameraFirstSettledAbortKeepsExactAssociationUntilFreshIntake() {
        val f = Fixture(withSdk = true); f.signedPredecessor()
        val alias = f.replacementCapture()
        assertTrue(f.rounds!!.cancelCamera(alias))
        f.scheduler.drain()
        assertFalse(f.currentRecord().presentationReleased); assertTrue(f.cameras.hasOwner)
        assertSettledAbortAssociation(f, alias)
    }

    @Test fun preparationRefusalFirstSettledAbortKeepsExactAssociationUntilFreshIntake() {
        val f = Fixture(withSdk = true); f.signedPredecessor()
        val alias = f.replacementCapture()
        f.sdk!!.hiddenStatus = 8
        val refused = f.call("handleRoundCall", "acknowledgeSigningScanHidden", mapOf("version" to 1, "id" to f.id, "handle" to alias))
        f.scheduler.drain()
        assertNotNull(refused.error)
        assertTrue(f.rounds!!.owns(f.id))
        // The real prepare-hidden handler has already crossed the DIRECT barrier.
        assertTrue(f.currentRecord().presentationReleased); assertFalse(f.cameras.hasOwner)
        assertSettledAbortAssociation(f, alias)
    }

    @Test fun joinedCancellationNeverTurnsNativeOrCaptureFailureIntoSuccess() {
        for (nativeFailure in listOf(false, true)) {
            val f = Fixture(withSdk = true); f.signedPredecessor()
            val alias = f.replacementCapture(closeCapture = false)
            if (nativeFailure) f.sdk!!.cancellationStatus = 9
            val cancelled = f.call("handleRoundCall", "cancelSigningScan", mapOf("version" to 1, "id" to f.id, "handle" to alias))
            f.scheduler.drain()
            assertNull(cancelled.value)
            if (nativeFailure) f.completeCapture() else f.currentRecord().failCleanup()
            f.scheduler.drain(); f.scheduler.advance(20)
            assertNull(cancelled.value)
            assertEquals("vault_storage", cancelled.error)
            assertEquals(1, f.sdk!!.commits); assertEquals(1, f.sdk!!.approvals)
        }
    }

    @Test fun replacementRebindsScopeOnlyAfterCommitAndOldScanCleanupClosesThatExactScope() {
        val f = Fixture(withSdk = true); f.signedPredecessor()
        val alias = f.replacementCapture()
        val args = mapOf("version" to 1, "id" to f.id, "handle" to alias)
        val replacement = f.call("handleRoundCall", "acknowledgeSigningScanHidden", args)
        assertEquals(f.id, f.scopeId())
        f.scheduler.workers.removeFirst()() // Prepare, snapshot and decode only.
        while (f.scheduler.mains.isNotEmpty()) f.scheduler.mains.removeFirst()()
        assertEquals(f.id, f.scopeId()); assertEquals(1, f.sdk!!.commits)
        assertNull(replacement.value)
        f.scheduler.workers.removeFirst()() // Commit, before native adoption/reply.
        assertEquals(f.id, f.scopeId()); assertEquals(2, f.sdk!!.commits)
        f.scheduler.drain()
        assertNull(replacement.error)
        val newId = (replacement.value as Map<*, *>)["ownerId"] as String
        assertNotEquals(f.id, newId); assertEquals(newId, f.scopeId())
        // The caller lost/rejected the reply and still has the original exact scan.
        val cancelled = f.call("handleRoundCall", "cancelSigningScan", args)
        f.scheduler.drain()
        assertNull(cancelled.error); assertNotNull(cancelled.value)
        assertFalse(f.rounds!!.hasOwner); assertNull(f.scopeId())
        assertFalse(f.owner.isCurrent); assertNotNull(f.gate.observationTicket())
        assertArrayEquals(f.sdk!!.candidate, f.sdk!!.abortedCandidates.single())
        assertEquals(1, f.sdk!!.approvals)
    }

    @Test fun failedReplacementMethodDeliveryClosesTheReboundScopeWithoutAnotherCallerAction() {
        val f = Fixture(withSdk = true, wireEvents = true); f.signedPredecessor()
        val alias = f.replacementCapture()
        val args = mapOf("version" to 1, "id" to f.id, "handle" to alias)
        f.call("handleRoundCall", "acknowledgeSigningScanHidden", args, Reply(loseDelivery = true))
        f.scheduler.drain()
        org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
        assertFalse(f.rounds!!.hasOwner)
        assertNull(f.scopeId()); assertFalse(f.owner.isCurrent)
        assertNotNull(f.gate.observationTicket())
        assertArrayEquals(f.sdk!!.candidate, f.sdk!!.abortedCandidates.single())
        assertEquals(1, f.sdk!!.approvals)
    }

    @Test fun revokedPreparationScopeCannotPublishAndKeepsStorageUseUntilItsReplySettles() {
        val f = Fixture(withSdk = true); f.ready()
        val ready = f.call("handleUnifiedCall", "readSelectedScanState", f.selectedArgs()).value as Map<*, *>
        f.call("handleUnifiedCall", "consumeSelectedScanState", f.selectedArgs() + ("revision" to ready["revision"]))
        val pending = f.call("handleRoundCall", "acknowledgeSigningScanHidden", f.selectedArgs())
        assertNull(pending.value); assertNull(pending.error)
        f.owner.close()
        assertNull("The captured use must outlive queued native preparation", f.gate.observationTicket())
        f.scheduler.drain(); f.scheduler.advance(20)
        assertNull(pending.value); assertEquals("vault_cancelled", pending.error)
        assertEquals(0, f.sdk!!.commits + f.sdk!!.approvals)
        assertFalse(f.rounds!!.hasOwner)
        assertNotNull(f.gate.observationTicket())
    }

    @Test fun unprovableCommitTerminalCleanupReleasesCapturedScopeAndAllowsAbsentScanCleanup() {
        val f = Fixture(withSdk = true); f.signedPredecessor()
        val alias = f.replacementCapture()
        f.sdk!!.commitPacketOverride = byteArrayOf(0)
        f.sdk!!.statePacketOverride = byteArrayOf(0)
        val args = mapOf("version" to 1, "id" to f.id, "handle" to alias)
        val hidden = f.call("handleRoundCall", "acknowledgeSigningScanHidden", args)
        f.scheduler.drain()
        assertNotNull(hidden.error); assertFalse(f.rounds!!.hasOwner)
        assertNull("Confirmed terminal cleanup must release the exact captured scope", f.scopeId())
        assertFalse(f.owner.isCurrent); assertNotNull(f.gate.observationTicket())
        val cleanup = f.call("handleRoundCall", "cancelSigningScan", args)
        f.scheduler.drain()
        assertNull(cleanup.error)
        assertEquals("absent", (cleanup.value as Map<*, *>)["status"])
        val foreign = f.call("handleRoundCall", "cancelSigningScan", args + ("handle" to "fe".repeat(32)))
        assertEquals("invalid_argument", foreign.error)
        assertEquals(1, f.sdk!!.approvals)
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
            assertEquals(args + ("status" to "absent") + ("retained" to false), reply.value)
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
            assertEquals(1, f.sdk!!.terminals + f.sdk!!.aborts)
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
    @Test fun readAndConsumeKeepTheNativeRevisionAfterElapsedPresentationTime() {
        val f = Fixture(); f.ready()
        val read = f.call("handleUnifiedCall", "readSelectedScanState", f.selectedArgs()).value as Map<*, *>
        val revision = read["revision"] as Int
        val consumed = f.call("handleUnifiedCall", "consumeSelectedScanState", f.selectedArgs() + ("revision" to revision)).value as Map<*, *>
        assertEquals("consumed", consumed["status"])
        ShadowSystemClock.advanceBy(Duration.ofSeconds(121))
        val retained = f.call("handleUnifiedCall", "readSelectedScanState", f.selectedArgs()).value as Map<*, *>
        assertEquals("scanReady", retained["phase"])
        assertEquals(true, retained["consumed"])
        assertEquals(revision, retained["revision"])
        assertFalse(retained.containsKey("lifetime"))
        val repeated = f.call("handleUnifiedCall", "consumeSelectedScanState", f.selectedArgs() + ("revision" to revision)).value as Map<*, *>
        assertEquals("consumed", repeated["status"])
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
