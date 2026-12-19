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
        var rounds: AndroidSharedSpendCoordinator? = null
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
                val adapter = roundCoordinator(scheduler, native,
                    registerCamera = { cameras.beginScan(it, CameraPurpose.SHARED_SPEND) },
                    clearCamera = { cameras.clearHandle(it)?.invoke() },
                    event = { value -> if (wireEvents) AndroidScanSession::class.java.getDeclaredMethod("deliverSharedSpendEvent", Map::class.java)
                        .apply { isAccessible = true }.invoke(activity.scanSession, value) }, jsonDecoder = native::decode)
                native.adopted(ready = true)
                rounds = adapter
                val packet = java.nio.ByteBuffer.allocate(48).putInt(0).put(native.scan).putInt(1).putInt(1)
                    .putInt(3).array()
                selected = UnifiedRoundAdoption.consume(packet).use {
                    adapter.adoptUnifiedRound(id, it, record, true).getOrThrow().handle
                }
                field("sharedSpends\$delegate", lazyOf(adapter))
                binding = record.selectedBinding!!
            } else {
                selected = "ef".repeat(32)
                binding = record.selectRequest(record.source, selected, 1, 3)
            }
            check(cameras.transferConsumer(physical, selected) != null)
            check(record.acknowledgeSelection(record.source, selected))
            val scopeKind = MainActivity::class.java.declaredClasses.single { it.simpleName == "ScopeKind" }
            val kind = scopeKind.enumConstants!!.single { (it as Enum<*>).name == "SHARED_SPEND" }
            val scopeType = MainActivity::class.java.declaredClasses.single { it.simpleName == "NativeScope" }
            val scope = scopeType.declaredConstructors.single().apply { isAccessible = true }.newInstance(kind, id, owner, 1L)
            field("nativeScope", scope); activity.scanSession.installTestCapture(record)
            work.bind(PrivateWorkCode.UNIFIED_SCAN, owner) {
                activity.scanSession.interruptScanOwners()
            }
        }
        private fun field(name: String, value: Any?) = MainActivity::class.java.getDeclaredField(name).apply { isAccessible = true }.set(activity, value)
        fun call(method: String, args: Map<String, Any?>, reply: Reply = Reply()): Reply {
            assertEquals(true, activity.scanSession.handle(MethodCall(method, args), reply))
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
        }

        fun scopeId(): String? {
            val scope = MainActivity::class.java.getDeclaredField("nativeScope").apply { isAccessible = true }.get(activity)
                ?: return null
            return scope.javaClass.getDeclaredField("id").apply { isAccessible = true }.get(scope) as String
        }

        fun signedPredecessor() {
            ready()
            val value = call("readSelectedScanState", selectedArgs()).value as Map<*, *>
            call("consumeSelectedScanState", selectedArgs() + ("revision" to value["revision"]))
            val first = call("acknowledgeSigningScanHidden", selectedArgs())
            scheduler.drain()
            val review = first.value as Map<*, *>
            rounds!!.finishRound(id, review["reviewId"] as String, review["binding"] as String) { it.getOrThrow() }
            scheduler.drain()
            val hidden = call("acknowledgeScanPresentation", presentationArgs())
            assertNull(hidden.error); assertTrue(record.presentationReleased)
        }

        fun currentRecord(): ScanCaptureRecord = checkNotNull(activity.scanSession.currentCapture)

        fun completeCapture() {
            val current = currentRecord()
            current.observeConcealed(current.source); current.observeEndpointRetired(current.source)
            current.observeUnbound(current.source); current.observeCameraClosed(current.source)
        }

        fun acknowledgeDirectHidden(alias: String) {
            if (!currentRecord().presentationReleased) {
                val method = AndroidCameraSession::class.java.getDeclaredMethod("retireDirectCapture", String::class.java, String::class.java)
                    .apply { isAccessible = true }
                assertEquals(true, method.invoke(activity.scanSession, id, alias))
            }
            assertTrue(currentRecord().presentationReleased)
            assertFalse(cameras.hasOwner)
        }

        fun replacementCapture(closeCapture: Boolean = true): String {
            val native = checkNotNull(sdk)
            val adapter = checkNotNull(rounds)
            native.outcome = 3; native.nativeId = "99".repeat(32)
            native.scan.fill(10); native.review.fill(12); native.terminal = ByteArray(32) { 9 }
            val alias = adapter.startRound(id).getOrThrow().handle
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
            activity.scanSession.installTestCapture(next)
            assertTrue(adapter.scanFrame(alias, byteArrayOf(1)).getOrThrow().complete)
            next.close {}
            if (closeCapture) {
                completeCapture()
                assertTrue(adapter.cameraStopped(alias))
            }
            return alias
        }
    }

    /** Real coordinator and Activity wiring, with a scripted unified flow until HANDOFF. */
    private class UnifiedHandoffFixture(private val withSharedSpends: Boolean) {
        val id = "ab".repeat(32)
        val sourceHandle = "cd".repeat(32)
        val scheduler = RoundScheduler()
        val activity = testMainActivityController().get()
        val sent = mutableListOf<MethodCall>()
        val cameras = MainActivity::class.java.getDeclaredField("cameraAdmissions")
            .apply { isAccessible = true }.get(activity) as CameraAdmissionRegistry
        var gate = AndroidVaultStorageGate()
        var owner = gate.reserveOwner()
        var scope = MainActivity.NativeScope(MainActivity.ScopeKind.UNIFIED, id, owner, 1L)
        var physical: CameraAdmission? = null
        var record: ScanCaptureRecord? = null
        var selectedHandle: String? = null
        var currentGeneration = 0L
        var stops = 0
        var viewReleases = 0
        var rebinds = 0
        val script = ScriptedUnifiedNative("ef".repeat(32))
        private lateinit var channel: MethodChannel
        lateinit var rounds: AndroidSharedSpendCoordinator
        lateinit var coordinator: AndroidUnifiedScanCoordinator
        val native: UnifiedFlowNative = object : UnifiedFlowNative by script {
            override fun selectedEvent(
                ticket: Long, event: ByteArray, handle: String, progress: Long,
            ): LifecycleResult {
                val result = script.selectedEvent(ticket, event, handle, progress)
                val phase = runCatching {
                    org.json.JSONObject(event.toString(Charsets.UTF_8)).optString("phase")
                }.getOrDefault("")
                val live = script.mailbox && !script.retired &&
                    (script.flags and (FlowFlag.MAILBOX_ERROR or FlowFlag.MAILBOX_REVOKED)) == 0 &&
                    (script.flags and (FlowFlag.MAILBOX_SCANNING or FlowFlag.MAILBOX_READY)) != 0
                return if (phase in setOf("scanProgress", "scanReady") && live) {
                    LifecycleResult(result.effects, result.reply,
                        result.flags or LifecycleFlag.SELECTED_MAILBOX, result.ticket, result.wakeMs, result.status)
                } else result
            }
        }
        val nativeScopeId: String?
            get() = (MainActivity::class.java.getDeclaredField("nativeScope")
                .apply { isAccessible = true }.get(activity))?.let { value ->
                value.javaClass.getDeclaredField("id").apply { isAccessible = true }.get(value) as String
            }

        init {
            val messenger = object : io.flutter.plugin.common.BinaryMessenger {
                override fun send(channel: String, message: java.nio.ByteBuffer?) = send(channel, message, null)
                override fun send(channel: String, message: java.nio.ByteBuffer?,
                    callback: io.flutter.plugin.common.BinaryMessenger.BinaryReply?) {
                    sent += io.flutter.plugin.common.StandardMethodCodec.INSTANCE
                        .decodeMethodCall(message!!.also { it.rewind() })
                }
                override fun setMessageHandler(channel: String,
                    handler: io.flutter.plugin.common.BinaryMessenger.BinaryMessageHandler?) {}
            }
            channel = MethodChannel(messenger, "test/account")
            MainActivity::class.java.getDeclaredField("accountChannel").apply { isAccessible = true }
                .set(activity, channel)
            MainActivity::class.java.getDeclaredField("nativeScope").apply { isAccessible = true }
                .set(activity, scope)
            val deliver = AndroidScanSession::class.java.getDeclaredMethod(
                "deliverSharedSpendEvent", Map::class.java).apply { isAccessible = true }
            script.adoptExpected = 3
            val roundNative = RoundNativeFake().also { it.scheduler = scheduler }
            roundNative.adopted(ready = false)
            rounds = roundCoordinator(scheduler, roundNative,
                registerCamera = { cameras.beginScan(it, CameraPurpose.SHARED_SPEND) },
                clearCamera = { cameras.clearHandle(it)?.invoke() },
                event = { value -> deliver.invoke(activity.scanSession, value) },
                jsonDecoder = roundNative::decode)
            MainActivity::class.java.getDeclaredField("sharedSpends\$delegate").apply { isAccessible = true }
                .set(activity, lazyOf(rounds))
            val releaseCaptureSlot = AndroidCameraSession::class.java.getDeclaredMethod(
                "releaseCaptureSlot", ScanCaptureRecord::class.java).apply { isAccessible = true }
            val target = object : UnifiedScanTarget {
                override fun round(id: String, round: UnifiedRoundAdoption, capture: ScanCaptureRecord,
                    activate: Boolean): Result<Map<String, Any?>> = runCatching {
                    val handle = if (withSharedSpends) {
                        rounds.adoptUnifiedRound(id, round, capture, activate).getOrThrow().handle
                    } else {
                        capture.selectRequest(capture.source, "ef".repeat(32), round.unique, round.expected)
                        "ef".repeat(32)
                    }
                    selectedHandle = handle
                    mapOf("version" to 1, "id" to id, "handle" to handle, "phase" to "scanning",
                        "replacementCandidate" to false, "signingRound" to true)
                }
                override fun address(id: String, stop: UnifiedStoppedTransfer): Result<Map<String, Any?>> =
                    Result.failure(VaultFailure(VaultFailureCode.CANCELLED))
                override fun cameraStopped(id: String, handle: String): Boolean = false
                override fun current(id: String, selection: String, handle: String): Boolean =
                    selection == "request" && handle == selectedHandle &&
                        (!withSharedSpends || rounds.ownsUnifiedRound(id, handle))
                override fun cancel(id: String, selection: String, handle: String?, userCancelled: Boolean,
                    completion: (Result<Unit>) -> Unit) {
                    if (selection == "request" && withSharedSpends) {
                        rounds.terminateRound(id) { completion(it.map { Unit }) }
                    } else completion(Result.success(Unit))
                }
                override fun hidden(id: String, selection: String, completion: (Result<Unit>) -> Unit) {
                    completion(Result.success(Unit))
                }
            }
            coordinator = AndroidUnifiedScanCoordinator(
                scheduler = scheduler,
                native = native,
                ticket = { 7L },
                target = target,
                foreground = { true },
                registerCamera = { handle -> registerCamera(handle) },
                stopCamera = { handle, reply ->
                    reply(Result.success(UnifiedCaptureStop(handle, null, CameraStopEvidence.NEVER_STARTED)))
                },
                retireCamera = { true },
                selected = { _, selection -> scope.kind =
                    if (selection == "request") MainActivity.ScopeKind.SHARED_SPEND
                    else MainActivity.ScopeKind.ADDRESS },
                selectedStateChanged = { channel.invokeMethod("selectedScanStateChanged", it) },
                event = { channel.invokeMethod("unifiedScanEvent", it) },
                revoke = { revokedId, _ -> channel.invokeMethod("privacyRevoked",
                    mapOf("version" to 1, "kind" to "unifiedScan", "id" to revokedId)) },
                protect = {},
                releaseRoot = { releasedId, verified ->
                    if (releasedId == id && MainActivity::class.java.getDeclaredField("nativeScope")
                            .apply { isAccessible = true }.get(activity) === scope) finishScope(verified)
                },
                captureForSource = { requestId, handle, generation ->
                    record?.takeIf { it.source.id == requestId && it.source.handle == handle &&
                        it.source.generation == generation }
                },
                installConsumer = { capture, binding ->
                    cameras.transferConsumer(capture.source.admission, binding.handle) != null &&
                        capture.rebindSelectedConsumer(binding)
                },
                releaseCapture = { capture ->
                    releaseCaptureSlot.invoke(activity.scanSession, capture) as Boolean
                },
                identity = { sourceHandle },
            )
            script.coordinator = coordinator
            script.host = { coordinator.effect(it) }
            MainActivity::class.java.getDeclaredField("unifiedScans\$delegate")
                .apply { isAccessible = true }.set(activity, lazyOf(coordinator))
        }

        private fun registerCamera(handle: String): Boolean {
            if (!cameras.beginScan(handle, CameraPurpose.UNIFIED)) return false
            val admission = cameras.reserve(9, handle) ?: return false
            physical = admission
            val use = owner.acquireUse()
            val created = ScanCaptureRecord(
                ScanCaptureSource(1L, id, handle, currentGeneration, admission),
                object : ScanCaptureResources {
                    override fun stop(record: ScanCaptureRecord) { stops++ }
                    override fun rebindConsumer(record: ScanCaptureRecord, previous: Long, next: Long): Boolean {
                        rebinds++; return previous == 1L && next == 2L
                    }
                    override fun appWorkDrained(record: ScanCaptureRecord) {
                        record.observeChannelRetired(record.source)
                        use.close()
                        record.observeCaptureUseClosed(record.source)
                    }
                    override fun releasePresentation(record: ScanCaptureRecord) { viewReleases++ }
                },
            )
            record = created
            check(cameras.associateRecord(admission, created))
            activity.scanSession.installTestCapture(created)
            return true
        }

        private fun finishScope(verified: Boolean) {
            val method = MainActivity::class.java.getDeclaredMethod(
                "finishScope", scope.javaClass, Boolean::class.javaPrimitiveType,
                kotlin.jvm.functions.Function0::class.java)
            method.isAccessible = true
            val delivery: () -> Unit = {}
            method.invoke(activity, scope, verified, delivery)
        }

        fun drain() {
            repeat(4) {
                scheduler.drain()
                org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            }
        }

        fun prepareNextScope() {
            check(!cameras.hasOwner)
            gate = AndroidVaultStorageGate()
            owner = gate.reserveOwner()
            scope = MainActivity.NativeScope(MainActivity.ScopeKind.UNIFIED, id, owner, 1L)
            physical = null
            record = null
            selectedHandle = null
            MainActivity::class.java.getDeclaredField("nativeScope").apply { isAccessible = true }
                .set(activity, scope)
        }

        fun start(): Map<String, Any?> {
            currentGeneration++
            val started = coordinator.start(id, UnifiedScanPurpose.ANY).getOrThrow()
            drain()
            return started
        }

        fun frame(): Boolean {
            val accepted = coordinator.frame(checkNotNull(physical), "ur:test-request/public".encodeToByteArray())
            drain()
            return accepted
        }

        fun adopt(): Result<Map<String, Any?>> {
            var outcome: Result<Map<String, Any?>>? = null
            coordinator.adopt(command("adoptUnifiedScan")) { outcome = it }
            drain()
            return checkNotNull(outcome)
        }

        fun cancel(): Result<Map<String, Any?>> {
            var outcome: Result<Map<String, Any?>>? = null
            coordinator.cancel(command("cancelUnifiedScan")) { outcome = it }
            drain()
            return checkNotNull(outcome)
        }

        fun observeCaptureDrain() {
            val current = checkNotNull(record)
            current.observeConcealed(current.source)
            current.observeEndpointRetired(current.source)
            current.observeUnbound(current.source)
            current.observeCameraClosed(current.source)
            drain()
        }

        fun completeHidden(): Result<Map<String, Any?>> {
            var outcome: Result<Map<String, Any?>>? = null
            coordinator.cancelledHidden(command("acknowledgeUnifiedScanCancelledHidden")) { outcome = it }
            drain()
            return checkNotNull(outcome)
        }

        fun deliver(value: Map<String, Any?>) {
            val method = AndroidScanSession::class.java.getDeclaredMethod(
                "deliverSharedSpendEvent", Map::class.java).apply { isAccessible = true }
            method.invoke(activity.scanSession, value)
            drain()
        }

        fun command(method: String, handle: String = checkNotNull(physical).handle) =
            UnifiedScanCommand(method, id, handle, currentGeneration)
    }

    @Test fun joinedCancelCannotAdvertiseRetainedOwnerAfterTerminalDrain() {
        for (cameraFirst in listOf(false, true)) {
            val f = Fixture(withSdk = true); f.signedPredecessor()
            val alias = f.replacementCapture(closeCapture = false)
            if (cameraFirst) { assertTrue(f.rounds!!.cancelHandle(alias)); f.scheduler.drain() }
            val args = mapOf("version" to 1, "id" to f.id, "handle" to alias)
            val cancelled = f.call("cancelSigningScan", args)
            f.scheduler.drain()
            assertNull(cancelled.value); assertNull(cancelled.error)
            assertTrue("Native abort retains the original response while capture close waits", f.rounds!!.hasOwner)
            val terminal = f.call("terminateSigningOperation", mapOf("version" to 1, "id" to f.id))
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
        fun cancel(arguments: Map<String, Any?>) = f.call("cancelSigningScan", arguments).also {
            f.scheduler.drain(); assertNull(it.error)
        }
        assertEquals(mapOf("version" to 1, "id" to f.id, "status" to "absent", "retained" to true), cancel(args).value)
        f.acknowledgeDirectHidden(alias)
        assertEquals(mapOf("version" to 1, "id" to f.id, "status" to "absent", "retained" to false),
            cancel(args + ("handle" to "fe".repeat(32))).value)
        assertEquals(mapOf("version" to 1, "id" to f.id, "status" to "absent", "retained" to true), cancel(args).value)
        // Restore the fake's producer metadata, not native ownership, for exact replay inspection.
        f.sdk!!.nativeId = "11".repeat(32)
        assertTrue(f.rounds!!.redisplayRound(f.id).isSuccess)
        val fresh = f.rounds!!.startRound(f.id).getOrThrow().handle
        assertEquals(mapOf("version" to 1, "id" to f.id, "status" to "absent", "retained" to false), cancel(args).value)
        assertTrue(f.rounds!!.allowsCamera(fresh))
        assertEquals(1, f.sdk!!.commits); assertEquals(1, f.sdk!!.approvals)
        f.rounds!!.cancelRoundScan(f.id, fresh) {}; f.scheduler.drain()
        f.call("terminateSigningOperation", mapOf("version" to 1, "id" to f.id))
        f.scheduler.drain()
        assertFalse(f.rounds!!.hasOwner)
    }

    @Test fun cameraFirstSettledAbortKeepsExactAssociationUntilFreshIntake() {
        val f = Fixture(withSdk = true); f.signedPredecessor()
        val alias = f.replacementCapture()
        assertTrue(f.rounds!!.cancelHandle(alias))
        f.scheduler.drain()
        assertFalse(f.currentRecord().presentationReleased); assertTrue(f.cameras.hasOwner)
        assertSettledAbortAssociation(f, alias)
    }

    @Test fun preparationRefusalFirstSettledAbortKeepsExactAssociationUntilFreshIntake() {
        val f = Fixture(withSdk = true); f.signedPredecessor()
        val alias = f.replacementCapture()
        f.sdk!!.hiddenStatus = 8
        val refused = f.call("acknowledgeSigningScanHidden", mapOf("version" to 1, "id" to f.id, "handle" to alias))
        f.scheduler.drain()
        assertNotNull(refused.error)
        assertTrue(f.rounds!!.ownsRound(f.id))
        // The real prepare-hidden handler has already crossed the DIRECT barrier.
        assertTrue(f.currentRecord().presentationReleased); assertFalse(f.cameras.hasOwner)
        assertSettledAbortAssociation(f, alias)
    }

    @Test fun joinedCancellationNeverTurnsNativeOrCaptureFailureIntoSuccess() {
        for (nativeFailure in listOf(false, true)) {
            val f = Fixture(withSdk = true); f.signedPredecessor()
            val alias = f.replacementCapture(closeCapture = false)
            if (nativeFailure) f.sdk!!.cancellationStatus = 9
            val cancelled = f.call("cancelSigningScan", mapOf("version" to 1, "id" to f.id, "handle" to alias))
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
        val replacement = f.call("acknowledgeSigningScanHidden", args)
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
        val cancelled = f.call("cancelSigningScan", args)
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
        f.call("acknowledgeSigningScanHidden", args, Reply(loseDelivery = true))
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
        val ready = f.call("readSelectedScanState", f.selectedArgs()).value as Map<*, *>
        f.call("consumeSelectedScanState", f.selectedArgs() + ("revision" to ready["revision"]))
        val pending = f.call("acknowledgeSigningScanHidden", f.selectedArgs())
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
        val args = mapOf("version" to 1, "id" to f.id, "handle" to alias)
        val hidden = f.call("acknowledgeSigningScanHidden", args)
        f.scheduler.drain()
        assertNotNull(hidden.error); assertFalse(f.rounds!!.hasOwner)
        assertNull("Confirmed terminal cleanup must release the exact captured scope", f.scopeId())
        assertFalse(f.owner.isCurrent); assertNotNull(f.gate.observationTicket())
        val cleanup = f.call("cancelSigningScan", args)
        f.scheduler.drain()
        assertNull(cleanup.error)
        assertEquals("absent", (cleanup.value as Map<*, *>)["status"])
        val foreign = f.call("cancelSigningScan", args + ("handle" to "fe".repeat(32)))
        assertEquals("invalid_argument", foreign.error)
        assertEquals(1, f.sdk!!.approvals)
    }

    @Test fun unifiedStartRejectsOldOrAmbiguousInputBeforeNativeAdmission() {
        val activity = testMainActivityController().get()
        val input = mapOf<String, Any?>("version" to 2, "id" to "ab".repeat(32), "purpose" to "address")
        for (invalid in listOf(input - "purpose", input + ("purpose" to "request"), input + ("version" to 1),
            input + ("version" to 2.0), input + ("version" to true), input + ("unexpected" to "field"))) {
            val reply = Reply()
            assertEquals(true, activity.scanSession.handle(MethodCall("startUnifiedScan", invalid), reply))
            assertEquals("invalid_argument", reply.error); assertNull(reply.value)
            assertNull(MainActivity::class.java.getDeclaredField("nativeScope").apply { isAccessible = true }.get(activity))
        }
    }

    @Test fun selectedCancellationJoinsTheRetainedCaptureEvenWhenTheSigningStageIsAlreadyAbsent() {
        val f = Fixture()
        val reply = f.call("cancelSigningScan", f.selectedArgs())
        assertNull(reply.value); assertNull(reply.error); assertEquals(1, f.stops)
        assertTrue(f.owner.isCurrent); assertEquals(0, f.viewReleases)
        f.stopped()
        assertEquals("absent", (reply.value as Map<*, *>)["status"])
        assertTrue(f.owner.isCurrent); assertTrue(f.cameras.hasOwner)
        val hidden = f.call("acknowledgeScanPresentation", f.presentationArgs())
        assertEquals("hidden", (hidden.value as Map<*, *>)["status"])
        assertEquals(1, f.viewReleases); assertFalse(f.cameras.hasOwner); assertFalse(f.owner.isCurrent)
        assertNotNull(f.gate.observationTicket())
    }

    @Test fun terminalCloseOfAnAbsentSdkStageStillRetainsThenReleasesItsCapturedStorageOwner() {
        val f = Fixture()
        val reply = f.call("terminateSigningOperation", mapOf("version" to 1, "id" to f.id))
        assertNull(reply.value); assertTrue(f.owner.isCurrent)
        f.stopped()
        assertEquals("absent", (reply.value as Map<*, *>)["status"])
        assertTrue(f.owner.isCurrent); assertFalse(f.record.presentationReleased)
        f.call("acknowledgeScanPresentation", f.presentationArgs())
        assertFalse(f.owner.isCurrent); assertEquals(1, f.viewReleases)
    }

    @Test fun handlelessCancelAfterFailedStartCompletesAbsentWithoutANativeOwner() {
        val activity = testMainActivityController().get()
        val args = mapOf("version" to 1, "id" to "ab".repeat(32))
        repeat(2) {
            val reply = Reply()
            assertEquals(true, activity.scanSession.handle(MethodCall("cancelSigningScan", args), reply))
            assertNull(reply.error)
            assertEquals(args + ("status" to "absent") + ("retained" to false), reply.value)
        }
        for (invalid in listOf(args + ("version" to 2), args + ("extra" to true),
                               args + ("handle" to "cd".repeat(32)), args - "id")) {
            val reply = Reply()
            assertEquals(true, activity.scanSession.handle(MethodCall("cancelSigningScan", invalid), reply))
            assertEquals("invalid_argument", reply.error)
            assertNull(reply.value)
        }
    }

    @Test fun handlelessCancelCannotRetireADifferentLiveRoundOrCancelItsOwnWithoutAHandle() {
        val f = Fixture(withSdk = true)
        val reply = f.call("cancelSigningScan", mapOf("version" to 1, "id" to "fe".repeat(32)))
        assertNull(reply.error)
        assertEquals("absent", (reply.value as Map<*, *>)["status"])
        val rejected = f.call("cancelSigningScan", mapOf("version" to 1, "id" to f.id))
        assertEquals("invalid_argument", rejected.error)
        assertTrue(f.rounds!!.hasOwner)
        assertTrue(f.owner.isCurrent)
        assertTrue(f.cameras.hasOwner)
    }

    @Test fun lateTerminalCloseWithoutAnyOwnerRemainsRecognizedAndIdempotent() {
        val activity = testMainActivityController().get()
        val args = mapOf("version" to 1, "id" to "ab".repeat(32))
        repeat(2) {
            val reply = Reply()
            assertEquals(true, activity.scanSession.handle(MethodCall("terminateSigningOperation", args), reply))
            assertNull(reply.error)
            assertEquals(args + ("status" to "absent"), reply.value)
        }
    }

    @Test fun lateTerminalCloseStillRejectsMalformedArguments() {
        val activity = testMainActivityController().get()
        val args = mapOf("version" to 1, "id" to "ab".repeat(32))
        for (invalid in listOf(args + ("version" to 2), args + ("extra" to true), args - "id")) {
            val reply = Reply()
            assertEquals(true, activity.scanSession.handle(MethodCall("terminateSigningOperation", invalid), reply))
            assertEquals("invalid_argument", reply.error)
            assertNull(reply.value)
        }
    }

    @Test fun lateTerminalCloseDoesNotRetireADifferentLiveRound() {
        val f = Fixture(withSdk = true)
        val otherId = "fe".repeat(32)
        val reply = f.call("terminateSigningOperation", mapOf("version" to 1, "id" to otherId))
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
        f.activity.lifecycleDriver.start(f.activity.lifecycleHost)
        f.ready()
        val pending = f.call("acknowledgeSigningScanHidden", f.selectedArgs())
        assertNull(pending.value)
        assertNull(pending.error)
        assertTrue(f.scheduler.workers.isNotEmpty())
        // Exercise the real Activity callback; OS wallet locking is a separate
        // native/actual-store lane, and Robolectric cannot load device JNI.
        f.activity.lifecycleWalletLock = { true }
        val sessions = object : VaultNativeSessions {
            override fun sessionTransition(command: Int, ticket: Long) =
                testSessionReply(arrayOf<Any?>(command, ticket)) as SessionTransitionResult
            override fun closeHidden(reply: (Int) -> Unit) = reply(LifecycleReply.NOT_OPEN)
            override fun beginPhrase(): ByteArray = error("No phrase access")
            override fun beginAccountExport(kind: Int, intent: ByteArray): ByteArray = error("No account access")
            override fun cancelAccountExport(token: ByteArray) = 0
            override fun abortDraft(token: ByteArray) = 0
            override fun cancelHandle(handle: ByteArray) = 0
            override fun reset() = true
        }
        val idleVault = AndroidVaultCoordinator({ error("No protected read") }, AndroidRustAdmission(),
            f.scheduler, sessions, { error("No new owner") }, {})
        val idleAddress = idleAddressScans(f.scheduler)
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
        val reply = f.call("acknowledgeSigningScanHidden", f.selectedArgs())
        assertEquals("vault_storage", reply.error); assertNull(reply.value)
        assertTrue(f.scheduler.workers.isEmpty()); assertTrue(f.owner.isCurrent)
        assertFalse(f.record.closedAndDrained); assertEquals(0, f.viewReleases)
    }

    @Test fun actualDartOrderPreparesReviewAfterClosedAndOnlyThenAcknowledgesRenderedPresentation() {
        val f = Fixture(withSdk = true); f.ready()
        assertFalse(f.record.presentationReleased)
        val ready = f.call("readSelectedScanState", f.selectedArgs()).value as Map<*, *>
        f.call("consumeSelectedScanState", f.selectedArgs() + ("revision" to ready["revision"]))
        val review = f.call("acknowledgeSigningScanHidden", f.selectedArgs())
        assertNull(review.value); f.scheduler.drain()
        assertNull(review.error)
        assertEquals("reviewing", (review.value as Map<*, *>)["phase"])
        assertFalse("Preparing metadata must not invent the later rendered-hidden ACK", f.record.presentationReleased)
        assertTrue(f.owner.isCurrent); assertEquals(0, f.viewReleases)
        val hidden = f.call("acknowledgeScanPresentation", f.presentationArgs())
        assertEquals("hidden", (hidden.value as Map<*, *>)["status"])
        assertEquals(1, f.viewReleases); assertTrue(f.owner.isCurrent)
    }

    @Test fun lostReviewReplyCancellationClosesTheCapturedSdkOwnerAfterItsScanStageIsGone() {
        val f = Fixture(withSdk = true); f.ready()
        val ready = f.call("readSelectedScanState", f.selectedArgs()).value as Map<*, *>
        f.call("consumeSelectedScanState", f.selectedArgs() + ("revision" to ready["revision"]))
        f.call("acknowledgeSigningScanHidden", f.selectedArgs())
        f.scheduler.drain() // The native reply may be lost before the caller receives this review.
        assertTrue(f.rounds!!.hasOwner); assertFalse(f.rounds!!.ownsCamera(f.selected))
        val cancelled = f.call("cancelSigningScan", f.selectedArgs())
        f.scheduler.drain()
        assertNull(cancelled.error); assertNotNull(cancelled.value)
        assertFalse(f.rounds!!.hasOwner)
        assertTrue("SDK retirement is not the rendered capture hidden ACK", f.owner.isCurrent)
        assertFalse(f.record.presentationReleased)
        f.call("acknowledgeScanPresentation", f.presentationArgs())
        assertFalse(f.owner.isCurrent); assertNotNull(f.gate.observationTicket())
    }

    @Test fun prematureWrongSelectionAndExtraFieldsCannotHideTheLiveCamera() {
        val f = Fixture()
        assertEquals("vault_storage", f.call("acknowledgeScanPresentation", f.presentationArgs()).error)
        f.ready()
        assertEquals("vault_storage", f.call("acknowledgeScanPresentation", f.presentationArgs() + ("selection" to "address")).error)
        assertEquals("invalid_argument", f.call("acknowledgeScanPresentation", f.presentationArgs() + ("content" to "review")).error)
        assertEquals(0, f.viewReleases); assertTrue(f.owner.isCurrent)
    }
    @Test fun lostHiddenReplyKeepsExactAbsenceAndARepeatedAckIsIdempotent() {
        val f = Fixture(); f.ready()
        val failure = assertThrows(IllegalStateException::class.java) {
            f.call("acknowledgeScanPresentation", f.presentationArgs(), Reply(true))
        }
        assertEquals("Synthetic reply loss", failure.message)
        assertTrue(f.record.presentationReleased); assertEquals(1, f.viewReleases)
        val repeat = f.call("acknowledgeScanPresentation", f.presentationArgs())
        assertEquals("hidden", (repeat.value as Map<*, *>)["status"]); assertEquals(1, f.viewReleases)
        assertTrue(f.owner.isCurrent)
    }
    @Test fun foreignSelectedHandleCannotCancelOrRetireTheCurrentCapture() {
        val f = Fixture()
        val wrong = f.selectedArgs() + ("handle" to "99".repeat(32))
        val read = f.call("readSelectedScanState", wrong).value as Map<*, *>
        assertEquals("absent", read["status"])
        f.call("cancelSigningScan", wrong)
        assertEquals(0, f.stops + f.viewReleases); assertTrue(f.owner.isCurrent)
        f.ready()
        f.call("acknowledgeScanPresentation", f.presentationArgs())
        assertTrue("A foreign cancel must not leave a deferred parent close", f.owner.isCurrent)
    }

    @Test fun cancelUnifiedInHandoffEndsScopeOnceWithoutCleanupFault() {
        val f = UnifiedHandoffFixture(withSharedSpends = true)
        f.start()
        assertTrue(f.frame())
        val adopted = f.adopt().getOrThrow()
        assertEquals("scanning", adopted["requestState"])
        assertTrue(f.coordinator.hasOwner)
        assertEquals(UnifiedPhase.HANDOFF, f.script.phase)
        assertEquals(MainActivity.ScopeKind.SHARED_SPEND, f.scope.kind)
        assertTrue("Adoption sets the unified operation before the selection ACK",
            f.coordinator.passiveSelection(f.id))
        assertEquals("revoked", f.cancel().getOrThrow()["status"])
        f.observeCaptureDrain()
        assertEquals("closed", f.completeHidden().getOrThrow()["status"])
        f.drain()
        assertEquals(1, f.stops)
        assertEquals(1, f.viewReleases)
        assertEquals(1, f.sent.count { it.method == "privacyRevoked" })
        assertEquals(1, f.sent.count { it.method == "sharedSpendEvent" })
        assertTrue("privacyRevoked must precede the direct sharedSpendEvent",
            f.sent.indexOfFirst { it.method == "privacyRevoked" } <
                f.sent.indexOfFirst { it.method == "sharedSpendEvent" })
        assertNull("The selected scope must end exactly through the joined close", f.nativeScopeId)
        assertFalse("The selected scope owner must be closed", f.owner.isCurrent)
        assertFalse("Cancellation must not latch a cleanup fault", f.coordinator.hasCleanupFault)
    }

    @Test fun selectedRequestMailboxHintSuppressesDirectSharedSpendUntilPresentationRetired() {
        val f = UnifiedHandoffFixture(withSharedSpends = false)
        f.start()
        assertTrue(f.frame())
        f.adopt().getOrThrow()
        assertTrue(f.coordinator.hasOwner)
        assertEquals(UnifiedPhase.HANDOFF, f.script.phase)
        f.sent.clear()
        val progress = mapOf(
            "version" to 1, "kind" to "sharedSpend", "id" to f.id, "phase" to "scanProgress",
            "result" to mapOf("uniqueFragments" to 2, "expectedFragments" to 3),
        )
        f.deliver(progress)
        assertEquals(listOf("selectedScanStateChanged"), f.sent.map { it.method })
        val hint = f.sent.single().arguments as Map<*, *>
        assertEquals(f.id, hint["id"])
        assertEquals(f.selectedHandle, hint["handle"])
        assertEquals(2, (hint["revision"] as Number).toInt())

        f.coordinator.selectedRetired(f.id)
        f.drain()
        f.sent.clear()
        f.deliver(progress)
        assertEquals(listOf("sharedSpendEvent"), f.sent.map { it.method })
    }

    @Test fun selectedRequestRevokedAndErrorWhileMailboxLiveAreDeliveredAndEndTheScope() {
        for (phase in listOf("revoked", "error")) {
            val f = UnifiedHandoffFixture(withSharedSpends = false)
            f.start()
            assertTrue(f.frame())
            f.adopt().getOrThrow()
            assertTrue(f.coordinator.hasOwner)
            assertEquals(UnifiedPhase.HANDOFF, f.script.phase)
            f.sent.clear()
            f.deliver(mapOf(
                "version" to 1, "kind" to "sharedSpend", "id" to f.id, "phase" to phase,
                "result" to if (phase == "error") mapOf("code" to "native") else emptyMap<String, Any?>(),
            ))
            assertTrue("$phase must be delivered directly while the mailbox is live",
                f.sent.any { it.method == "sharedSpendEvent" &&
                    (it.arguments as? Map<*, *>)?.get("phase") == phase })
            // Dart closes the selected request after this terminal event.
            assertEquals("revoked", f.cancel().getOrThrow()["status"])
            f.observeCaptureDrain()
            assertEquals("closed", f.completeHidden().getOrThrow()["status"])
            f.drain()
            assertEquals(1, f.sent.count { it.method == "sharedSpendEvent" })
            assertEquals(1, f.viewReleases)
            assertNull("$phase must end the selected scope", f.nativeScopeId)
            assertFalse("$phase must close the scope owner", f.owner.isCurrent)
            assertFalse("$phase must not latch a cleanup fault", f.coordinator.hasCleanupFault)
        }
    }

    @Test fun sameIdContinuationScanDeliversDirectSharedSpendEventAgain() {
        val f = UnifiedHandoffFixture(withSharedSpends = false)
        f.start()
        assertTrue(f.frame())
        f.adopt().getOrThrow()
        assertEquals(UnifiedPhase.HANDOFF, f.script.phase)
        f.coordinator.selectedRetired(f.id)
        f.drain()
        assertEquals("revoked", f.cancel().getOrThrow()["status"])
        f.observeCaptureDrain()
        assertEquals("closed", f.completeHidden().getOrThrow()["status"])
        f.drain()
        assertNull(f.nativeScopeId)
        f.prepareNextScope()
        f.sent.clear()
        val next = f.start()
        assertEquals("scanning", next["phase"])
        assertTrue(f.coordinator.hasOwner)
        f.deliver(mapOf(
            "version" to 1, "kind" to "sharedSpend", "id" to f.id, "phase" to "scanProgress",
            "result" to mapOf("uniqueFragments" to 2, "expectedFragments" to 3),
        ))
        assertEquals(1, f.sent.count { it.method == "sharedSpendEvent" })
        val event = f.sent.single { it.method == "sharedSpendEvent" }.arguments as Map<*, *>
        assertEquals(f.id, event["id"])
        assertEquals("scanProgress", event["phase"])
        assertFalse("A continuation scan has no live selected mailbox",
            f.sent.any { it.method == "selectedScanStateChanged" })
        assertEquals("revoked", f.cancel().getOrThrow()["status"])
        f.observeCaptureDrain()
        assertEquals("closed", f.completeHidden().getOrThrow()["status"])
    }
}
