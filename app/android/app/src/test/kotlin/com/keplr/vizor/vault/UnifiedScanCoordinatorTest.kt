package com.keplr.vizor.vault

import io.flutter.plugin.common.StandardMessageCodec
import java.nio.ByteBuffer
import org.junit.Assert.*
import org.junit.Test

internal class UnifiedScheduler(private val queuedMain: Boolean = false) : VaultScheduler {
    private val mainThread = Thread.currentThread()
    private val mains = ArrayDeque<() -> Unit>()
    var clock = 10L
    private val timers = mutableListOf<Triple<Long, BooleanArray, () -> Unit>>()
    override fun now() = clock
    override fun requireMain() { check(Thread.currentThread() === mainThread) }
    override fun worker(body: () -> Unit) = body()
    override fun main(body: () -> Unit) { if (!queuedMain && Thread.currentThread() === mainThread) body() else mains.addLast(body) }
    fun drain() { requireMain(); while (mains.isNotEmpty()) mains.removeFirst()() }
    override fun timeout(milliseconds: Long, body: () -> Unit): AutoCloseable {
        val closed = booleanArrayOf(false)
        timers += Triple(clock + milliseconds, closed, body)
        return AutoCloseable { closed[0] = true }
    }
    fun advance(ms: Long) {
        clock += ms
        timers.filter { !it.second[0] && it.first <= clock }.toList().forEach { it.second[0] = true; it.third() }
    }
}

class UnifiedScanCoordinatorTest {
    @Test fun addressHandoffBindsTheAdoptedAliasInsteadOfTheNativeLease() {
        val f = Fixture(); f.validAddress = true
        assertEquals(3, setOf(f.alias, f.selectedAlias, "44".repeat(32)).size)
        f.start(); f.frame("u".repeat(100)); f.stopped()
        val reply = f.adoptNow()
        assertEquals("address", reply["selection"])
        assertEquals(f.selectedAlias, (reply["session"] as Map<*, *>)["handle"])
        assertTrue(f.ack("address").isSuccess)
        assertTrue(f.targetOwned)
        assertEquals(0, f.targetCancelled)
    }

    @Test fun addressFailureAfterAdoptionCancelsTheClaimedAliasBeforeHiddenCleanup() {
        val f = Fixture(); f.validAddress = true
        assertEquals(3, setOf(f.alias, f.selectedAlias, "44".repeat(32)).size)
        f.addressAdoptionFailure = VaultFailureCode.UNAVAILABLE
        f.start(); f.frame("u".repeat(100)); f.stopped()
        var reply: Result<Map<String, Any?>>? = null
        f.adopt { reply = it }
        assertEquals(VaultFailureCode.UNAVAILABLE, (reply!!.exceptionOrNull() as VaultFailure).code)
        assertEquals(listOf(f.selectedAlias), f.targetCancelHandles)
        assertFalse(f.targetOwned)
        var hidden: Result<Map<String, Any?>>? = null
        f.hidden { hidden = it }
        assertEquals("closed", hidden!!.getOrThrow()["status"])
        assertFalse(f.coordinator.hasOwner)
        assertFalse(f.coordinator.hasCleanupFault)
        assertFalse(f.cameras.hasOwner)
        f.root = f.gate.reserveOwner()
        assertTrue(f.start().containsKey("handle"))
    }

    @Test fun selectedAddressCancellationKeepsTheExplicitUserOriginThroughDrain() {
        for (user in listOf(true, false)) {
            val f = Fixture(); f.validAddress = true; f.start(); f.frame("u".repeat(100))
            f.stopped(); f.adoptNow()
            if (user) f.cancel {} else f.coordinator.interrupt()
            f.scheduler.drain()
            assertEquals(listOf(user), f.targetCancelOrigins)
            assertEquals(listOf(user), f.revocations)
        }
    }

    @Test fun cancellationAfterExpiryDoesNotQualifyForTheForegroundExemption() {
        val f = Fixture(timed = true); f.start()
        f.scheduler.clock += 100_000
        f.cancel {}; f.scheduler.drain()
        assertEquals(listOf(false), f.revocations)
    }

    @Test fun userCancellationIsDistinctFromInterruptAndUnpublishedRetirement() {
        for (kind in listOf("cancel", "interrupt", "unpublished", "failure")) {
            val f = Fixture(); f.start()
            when (kind) {
                "cancel" -> f.cancel {}
                "interrupt" -> f.coordinator.interrupt()
                "unpublished" -> f.coordinator.unpublished(f.id)
                else -> f.coordinator.presentationFailure(f.id)
            }
            f.scheduler.drain()
            assertEquals(listOf(kind == "cancel"), f.revocations)
            assertFalse(f.coordinator.allowsCamera(f.alias))
            f.stopped(); f.hidden { it.getOrThrow() }
            assertFalse(f.coordinator.hasOwner)
        }
    }
    @Test fun interruptedUserCancellationProtectsWithoutDuplicatingRevocation() {
        val f = Fixture(); f.start(); f.cancel {}; f.scheduler.drain()
        f.foreground = false; f.coordinator.interrupt(); f.scheduler.drain()
        assertEquals(listOf(true), f.revocations)
        assertTrue(f.protections > 0)
        f.stopped(); f.hidden { it.getOrThrow() }
        assertFalse(f.coordinator.hasOwner)
    }
    @Test fun userCancellationCleanupFailureRestoresProtection() {
        val f = Fixture(); f.start(); f.nativeCancelStatus = 99
        f.cancel {}; f.scheduler.drain(); f.stopped()
        assertTrue(f.coordinator.hasCleanupFault)
        assertEquals(listOf(true), f.revocations)
        assertTrue(f.protections > 0)
    }

    @Test fun workerCameraFailureReleasesWakeBeforeDrainWithoutLatchingStorageFault() {
        val f = Fixture(); f.start()
        val failure = java.util.concurrent.atomic.AtomicReference<Throwable?>()
        Thread {
            try { f.coordinator.cameraFailure(f.alias, VaultFailureCode.UNAVAILABLE) }
            catch (error: Throwable) { failure.set(error) }
        }.also { it.start(); it.join() }
        assertNull(failure.get())
        assertFalse(f.coordinator.allowsCamera(f.alias))
        assertTrue(f.awake)
        assertEquals(0, f.stops)
        f.cancel {}
        assertEquals(0, f.stops)
        assertEquals(0, f.nativeCancelled)
        f.scheduler.drain()
        assertFalse(f.awake)
        assertEquals(1, f.stops)
        f.stopped(); f.hidden {}
        assertFalse(f.coordinator.hasCleanupFault)
        assertEquals(1, f.rootReleases)
        assertFalse(f.coordinator.hasOwner)
    }

    @Test fun workerHiddenCompletionAndItsDuplicatePreserveSameIdReplacementWakeGrant() {
        val f = Fixture(); f.start(); f.frame(); f.adoptNow()
        f.deferTargetHidden = true
        f.cancel {}; f.stopped()
        var replacement = false
        f.hidden { outcome ->
            outcome.getOrThrow()
            f.root = f.gate.reserveOwner()
            f.start(); replacement = true
        }
        val callback = checkNotNull(f.pendingTargetHidden)
        Thread { repeat(2) { callback(Result.success(Unit)) } }.also { it.start(); it.join() }
        assertFalse(replacement)
        f.scheduler.drain()
        assertTrue(replacement)
        assertFalse(f.coordinator.hasCleanupFault)
        assertTrue(f.awake)
        assertTrue(f.coordinator.allowsCamera("4".repeat(64)))
        assertEquals(1, f.rootReleases)
    }

    internal class Fixture(val timed: Boolean = false, var ready: Boolean = false, val withCapture: Boolean = true,
        val registrationElapsed: Long = 0, queuedMain: Boolean = false, val rootGeneration: Long = 1) {
        val revocations = mutableListOf<Boolean>()
        val targetCancelOrigins = mutableListOf<Boolean>()
        val targetCancelHandles = mutableListOf<String?>()
        var addressAdoptionFailure: VaultFailureCode? = null
        var protections = 0
        val id = "1".repeat(64); val alias = "2".repeat(64); val selectedAlias = "3".repeat(64)
        val scheduler = UnifiedScheduler(queuedMain)
        var awake = false
        val idle = AndroidIdlePreferenceController({ awake }, { awake = it }, scheduler)
        val keepAwake = AndroidRequestKeepAwakeController(idle)
        val gate = AndroidVaultStorageGate(); var root = gate.reserveOwner()
        val cameras = CameraAdmissionRegistry()
        val events = mutableListOf<Map<String, Any?>>()
        var physical: CameraAdmission? = null
        var capture: ScanCaptureRecord? = null
        var captureUse: AndroidVaultStorageGate.Use? = null
        var stops = 0; var releasedViews = 0; var rootReleases = 0; var registrations = 0; var rebinds = 0
        var rejectedSelected = 0
        var adopted = 0; var requestTargetEntries = 0; var nativeCancelStatus = 0; var nativeCancelled = 0; var targetCancelled = 0; var targetHidden = 0; var stoppedSelected = 0
        var targetOwned = false; var foreground = true; var validAddress = false; var nullAdoption = false
        var urMessageType = VaultUrMessageType.ROUND_REQUEST.nativeValue
        var afterNativeAdopt: (() -> Unit)? = null
        var input: ByteArray? = null
        var observedInput: ByteArray? = null
        var deferTargetCancel = false
        var pendingTargetCancel: ((Result<Unit>) -> Unit)? = null
        var deferTargetHidden = false
        var pendingTargetHidden: ((Result<Unit>) -> Unit)? = null
        val classifications = mutableListOf<ByteArray>()
        private var initialUnique = 1; private var initialExpected = 3
        private var selectedLifetime: AndroidQrLifetime = AndroidQrLifetime.Untimed
        fun lease(token: Byte): ByteArray = ByteBuffer.allocate(44).putInt(0).put(ByteArray(32) { token })
            .putInt(if (timed) 1 else 2).putInt(if (timed) 100 else 0).array()
        val native = object : UnifiedScanNative {
            override fun begin() = lease(1)
            override fun messageType(fragment: ByteArray) = urMessageType
            override fun selectedNetwork() = 2
            override fun classifyAddress(address: ByteArray) = if (classifications.isNotEmpty()) classifications.removeAt(0)
                else addressClassification(category = if (validAddress) 1 else 4)
            override fun adoptAddress(neutral: ByteArray, address: ByteArray): ByteArray? {
                adopted++; input = address; observedInput = address.copyOf(); afterNativeAdopt?.invoke()
                return if (nullAdoption) null else lease(0x44)
            }
            override fun adoptRound(neutral: ByteArray, fragment: ByteArray): ByteArray? {
                adopted++; input = fragment; observedInput = fragment.copyOf(); afterNativeAdopt?.invoke()
                return if (nullAdoption) null else ByteBuffer.allocate(56).putInt(if (ready) 0 else 4)
                    .put(ByteArray(32) { 2 }).putInt(1).putInt(if (ready) 1 else 3)
                    .putInt(if (timed) 1 else 2).putInt(if (timed) 100 else 0).putInt(if (ready) 3 else 1).array()
            }
            override fun cancel(neutral: ByteArray): Int { nativeCancelled++; return nativeCancelStatus }
        }
        val target = object : UnifiedScanTarget {
            private fun request(id: String, unique: Int, expected: Int, signingRound: Boolean,
                lifetime: AndroidQrLifetime, capture: ScanCaptureRecord, activate: Boolean): Result<Map<String, Any?>> = runCatching {
                requestTargetEntries++
                if (!activate) throw VaultFailure(VaultFailureCode.CANCELLED)
                capture.selectRequest(
                    capture.source,
                    selectedAlias,
                    unique,
                    expected,
                    lifetime,
                    if (signingRound) SelectedScanTransportBounds.ROUND else SelectedScanTransportBounds.SPEND,
                )
                initialUnique = unique; initialExpected = expected; selectedLifetime = lifetime
                targetOwned = true
                mapOf("version" to 1, "id" to id, "handle" to selectedAlias, "phase" to "scanning",
                    "stagedFinalCandidate" to false, "signingRound" to signingRound,
                    "lifetime" to lifetime.channelValue(scheduler.now()))
            }.onFailure { rejectedSelected++ }
            override fun round(id: String, first: UnifiedRoundAdoption, capture: ScanCaptureRecord,
                activate: Boolean) = request(id, first.unique, first.expected, true, first.lifetime, capture, activate)
            override fun address(id: String, lease: AndroidQrLifetimeLease, address: ByteArray,
                stop: UnifiedStoppedTransfer, network: Int): Result<Map<String, Any?>> = runCatching {
                stop.claim(selectedAlias); targetOwned = true
                addressAdoptionFailure?.let { throw VaultFailure(it) }
                mapOf("version" to 1, "id" to id, "handle" to selectedAlias, "lifetime" to lease.lifetime.channelValue(scheduler.now()))
            }
            override fun cameraStopped(id: String, handle: String): Boolean {
                val record = capture!!; stoppedSelected++
                return record.selectedMailbox!!.ready(record.selectedBinding!!, initialUnique, initialExpected, selectedLifetime)
            }
            override fun current(id: String, selection: String, handle: String) = targetOwned && handle == selectedAlias
            override fun cancel(id: String, selection: String, handle: String?, userCancelled: Boolean, completion: (Result<Unit>) -> Unit) {
                targetCancelOrigins.add(userCancelled)
                targetCancelHandles.add(handle)
                if (handle != selectedAlias) { completion(Result.success(Unit)); return }
                targetCancelled++; targetOwned = false
                if (deferTargetCancel) pendingTargetCancel = completion else completion(Result.success(Unit))
            }
            override fun hidden(id: String, selection: String, completion: (Result<Unit>) -> Unit) {
                targetHidden++
                if (targetOwned) { completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return }
                if (deferTargetHidden) pendingTargetHidden = completion else completion(Result.success(Unit))
            }
        }
        val coordinator = AndroidUnifiedScanCoordinator(scheduler, native, target, { foreground }, {
            registrations++
            val begun = cameras.beginScan(it, CameraPurpose.UNIFIED)
            scheduler.clock += registrationElapsed
            if (begun && withCapture) {
                val admission = cameras.reserve(42, it)!!; physical = admission
                captureUse = root.acquireUse()
                val record = ScanCaptureRecord(ScanCaptureSource(rootGeneration, id, it, registrations.toLong(), admission), object : ScanCaptureResources {
                    override fun stop(record: ScanCaptureRecord) { stops++ }
                    override fun rebindConsumer(record: ScanCaptureRecord, previous: Long, next: Long): Boolean {
                        rebinds++; return previous == 1L && next == 2L
                    }
                    override fun appWorkDrained(record: ScanCaptureRecord) {
                        record.observeChannelRetired(record.source)
                        captureUse?.close(); captureUse = null
                        record.observeCaptureUseClosed(record.source)
                    }
                    override fun releasePresentation(record: ScanCaptureRecord) { releasedViews++ }
                })
                capture = record; check(cameras.associateRecord(admission, record))
            }
            begun
        }, { handle, reply -> cameras.stopUnified(handle, reply) }, cameras::retireUnifiedStop,
            { _, _ -> }, events::add, { _, userCancelled -> revocations.add(userCancelled) }, { protections++ }, { _, verified -> rootReleases++; if (verified) root.close() else root.abandon() },
            { id, handle, generation -> capture?.takeIf { it.source.id == id && it.source.handle == handle && it.source.generation == generation } },
            { record, binding -> cameras.transferConsumer(record.source.admission, binding.handle) != null && record.rebindSelectedConsumer(binding) },
            { record -> if (cameras.recordFor(record.source.admission) === record) cameras.complete(record.source.admission) else !cameras.hasOwner },
            { if (registrations == 0) alias else "4".repeat(64) },
            beginKeepAwake = keepAwake::begin, endKeepAwake = { keepAwake.end(it) })
        fun start(purpose: UnifiedScanPurpose = UnifiedScanPurpose.ANY) = coordinator.start(id, purpose).getOrThrow()
        fun command(method: String = "adoptUnifiedScan") = UnifiedScanCommand(method, id, physical?.handle ?: alias, registrations.toLong())
        fun frame(text: String = "ur:test-request/public") = coordinator.frame(physical!!, text.encodeToByteArray())
        fun adopt(done: (Result<Map<String, Any?>>) -> Unit) = coordinator.adopt(command(), done)
        fun adoptNow(): Map<String, Any?> { var result: Result<Map<String, Any?>>? = null; adopt { result = it }; return result!!.getOrThrow() }
        fun stopped() {
            val record = capture!!
            record.observeConcealed(record.source); record.observeEndpointRetired(record.source)
            record.observeUnbound(record.source); record.observeCameraClosed(record.source)
        }
        fun ack(selection: String = "request") = coordinator.selection(command("acknowledgeUnifiedScanSelection").copy(selection = selection, selectedHandle = selectedAlias))
        fun cancel(done: (Result<Map<String, Any?>>) -> Unit) = coordinator.cancel(command("cancelUnifiedScan"), done)
        fun hidden(done: (Result<Map<String, Any?>>) -> Unit) = coordinator.cancelledHidden(command("acknowledgeUnifiedScanCancelledHidden"), done)
    }

    @Test fun neutralAliasHidesLeaseAndRejectsUnknownOrRetiredIdentity() {
        val f = Fixture()
        val started = f.start()
        val alias = started["handle"] as String
        val leaseHex = "01".repeat(32)
        assertNotEquals(leaseHex, alias)
        assertTrue(f.coordinator.allowsCamera(alias))
        assertFalse(f.coordinator.allowsCamera(leaseHex))
        f.coordinator.cancel(f.command("cancelUnifiedScan").copy(handle = leaseHex)) {
            assertEquals("absent", it.getOrThrow()["status"])
        }
        assertTrue(f.coordinator.allowsCamera(alias))
        f.cancel {}
        assertTrue(f.coordinator.hasOwner)
        assertFalse(f.coordinator.allowsCamera(alias))
        f.stopped(); f.hidden {}
        assertFalse(f.coordinator.hasOwner)
        assertFalse(f.coordinator.allowsCamera(alias))
    }

    @Test fun scannerStaysAwakeBeforeClassificationBeyondTwoMinutesAndReleasesOnCancel() {
        val f = Fixture()
        f.scheduler.advance(121_000)
        f.start()
        f.scheduler.advance(121_000)
        assertTrue(f.awake)
        f.cancel {}
        assertFalse(f.awake)
        f.stopped()
        f.hidden {}
    }

    @Test fun transientInactivityKeepsAScanningOperationAndRestoresOnlyItsLiveGrant() {
        val f = Fixture(timed = true)
        f.start()
        assertTrue(f.awake)
        // MainActivity revokes keep-awake on transient inactivity and does not interrupt the scan.
        f.foreground = false; f.keepAwake.revokeAll(); assertFalse(f.awake)
        f.coordinator.restoreKeepAwake(); assertFalse(f.awake)
        assertFalse(f.coordinator.allowsCamera(f.alias))
        f.foreground = true
        f.coordinator.restoreKeepAwake(); assertTrue(f.awake)
        assertTrue(f.coordinator.hasOwner); assertTrue(f.coordinator.allowsCamera(f.alias))
        assertTrue(f.revocations.isEmpty())
        f.keepAwake.revokeAll()
        f.scheduler.clock += 600_000
        f.coordinator.restoreKeepAwake()
        assertFalse("An expired scan never reacquires its grant", f.awake)
    }

    @Test fun scannerBackgroundReleasesWakeGrantBeforeCaptureDrain() {
        val f = Fixture()
        f.start(); f.scheduler.advance(121_000)
        assertTrue(f.awake)
        f.foreground = false
        f.coordinator.interrupt()
        assertFalse(f.awake)
        f.stopped(); f.hidden {}
    }

    @Test fun startReplyMatchesStrictDartSessionEnvelopeAfterPlatformCodecDelivery() {
        for (timed in listOf(false, true)) {
            val f = Fixture(timed = timed, registrationElapsed = 17)
            val encoded = StandardMessageCodec.INSTANCE.encodeMessage(f.start())!!
            encoded.flip()
            val delivered = StandardMessageCodec.INSTANCE.decodeMessage(encoded) as Map<*, *>
            // UnifiedScanSession.fromReply requires exactly these keys, including phase.
            assertEquals(setOf("version", "id", "handle", "generation", "phase", "lifetime"), delivered.keys)
            assertEquals(1, delivered["version"])
            assertEquals(f.id, delivered["id"])
            assertEquals(f.alias, delivered["handle"])
            assertEquals("scanning", delivered["phase"])
            assertEquals(1L, delivered["generation"])
            assertEquals(f.coordinator.captureSourceGeneration(f.alias), delivered["generation"])
            assertEquals(if (timed) mapOf("kind" to "timed", "remainingMs" to 83)
                else mapOf("kind" to "untimed"), delivered["lifetime"])
            assertTrue(f.coordinator.allowsCamera(f.alias))
        }
    }

    @Test fun cancellationReplyDoesNotAcquireTheStartOnlyPhaseField() {
        val f = Fixture(); f.start()
        var cancelled: Result<Map<String, Any?>>? = null
        f.cancel { cancelled = it }; f.stopped()
        val reply = cancelled!!.getOrThrow()
        assertEquals(setOf("version", "id", "handle", "generation", "status"), reply.keys)
        assertEquals("revoked", reply["status"])
    }

    @Test fun unknownInputDoesNotStopOrSelectAndGuidanceIsDeduplicated() {
        val f = Fixture(); f.start()
        repeat(3) { assertFalse(f.frame("zcash:unsupported")) }
        assertEquals(1, f.events.size); assertEquals("unsupported", f.events.single()["phase"])
        assertEquals(0, f.stops + f.adopted)
        assertTrue(f.coordinator.allowsCamera(f.alias))
        f.classifications += addressClassification(category = 3)
        assertFalse(f.frame(" malformed "))
        assertEquals("address_malformed", (f.events.last()["result"] as Map<*, *>)["code"])
    }

    @Test fun paymentLinkGuidanceNeverSelectsParsesOrRetainsTheDecodedAddress() {
        val f = Fixture(); f.start()
        repeat(2) {
            val bytes = "zcash:utest1example?amount=1".encodeToByteArray()
            assertFalse(f.coordinator.frame(f.physical!!, bytes))
            assertTrue(bytes.all { it == 0.toByte() })
        }
        assertEquals("payment_link", (f.events.single()["result"] as Map<*, *>)["code"])
        assertEquals(0, f.stops + f.adopted + f.requestTargetEntries)
        assertNull(f.input); assertNull(f.observedInput)
        assertTrue(f.coordinator.allowsCamera(f.alias))
        assertFalse(f.events.toString().contains("utest1example"))
        for (value in listOf("ZCASH:utest1example", "https://example.com", "zcash:",
            "zcash: bad", "zcash:bad\n", "zcash:é")) {
            val invalid = Fixture(); invalid.start()
            assertFalse(invalid.frame(value))
            assertEquals("unsupported_qr", (invalid.events.single()["result"] as Map<*, *>)["code"])
            assertEquals(0, invalid.stops + invalid.adopted + invalid.requestTargetEntries)
        }
        f.classifications += addressClassification(category = 3)
        assertFalse(f.frame("zcash:malformed"))
        assertEquals("address_malformed", (f.events.last()["result"] as Map<*, *>)["code"])
    }
    @Test fun classifierLengthAndUnavailableNetworkRemainNativeGuards() {
        val f = Fixture(); f.start()
        f.classifications += addressClassification(category = 2, network = 1)
        assertFalse(f.frame("a".repeat(513)))
        assertEquals("address_too_long_wrong_network", (f.events.last()["result"] as Map<*, *>)["code"])
        val invalid = Fixture(); invalid.start(); invalid.classifications += addressClassification(category = 2)
        assertTrue(invalid.frame("too short")); assertTrue(invalid.coordinator.hasCleanupFault)
        assertEquals(0, invalid.adopted)
    }
    @Test fun partialReusesPhysicalCaptureAndInstallsMailboxBeforeTheAckOpensIngress() {
        val f = Fixture(); f.start(); val physical = f.physical!!
        assertTrue(f.frame()); assertEquals("candidate", f.events.single()["phase"])
        assertEquals(0, f.stops)
        val reply = f.adoptNow(); val record = f.capture!!
        assertEquals("scanning", reply["requestState"])
        assertEquals(mapOf("uniqueFragments" to 1, "expectedFragments" to 3), reply["progress"])
        assertEquals(physical.token, record.selectedBinding!!.captureToken)
        assertEquals(physical.viewId, record.selectedBinding!!.viewId)
        assertEquals(physical.generation, record.selectedBinding!!.captureGeneration)
        assertEquals(1, f.registrations); assertEquals(1, f.rebinds); assertEquals(0, f.stops)
        assertNull(record.admit(ScanCaptureDebt.WORKER, 2))
        assertEquals("scanning", record.selectedMailbox!!.read(record.selectedBinding!!, 10)["phase"])
        assertTrue(f.input!!.all { it == 0.toByte() }); assertEquals(1, f.adopted)
        assertTrue(f.ack().isSuccess)
        record.admit(ScanCaptureDebt.WORKER, 2)!!.close()
        assertTrue(f.root.isCurrent); assertEquals(0, f.rootReleases)
    }
    @Test fun candidateWaitsForEveryOldEpochDebtWithoutStoppingTheCamera() {
        val f = Fixture(); f.start(); val record = f.capture!!
        val worker = record.admit(ScanCaptureDebt.WORKER, 1)!!
        val main = worker.child(ScanCaptureDebt.MAIN)!!
        assertTrue(f.frame()); assertTrue(f.events.isEmpty())
        worker.close(); assertTrue(f.events.isEmpty()); main.close()
        assertEquals("candidate", f.events.single()["phase"]); assertEquals(0, f.stops)
    }
    @Test fun alreadyReadyAdoptionWaitsForActualStopAndPublishesNoSelectedIngress() {
        val f = Fixture(ready = true); f.start(); f.frame()
        var reply: Result<Map<String, Any?>>? = null; f.adopt { reply = it }
        assertNull(reply); assertEquals(1, f.stops); assertEquals(0, f.stoppedSelected)
        f.stopped()
        assertEquals("scanReady", reply!!.getOrThrow()["requestState"])
        assertEquals(1, f.stoppedSelected); assertEquals(1, f.registrations)
        assertTrue(f.awake)
        assertTrue(f.ack().isSuccess)
        assertFalse(f.awake)
        assertNull(f.capture!!.admit(ScanCaptureDebt.WORKER, 2))
        assertTrue(f.root.isCurrent); assertEquals(0, f.releasedViews)
    }
    @Test fun addressClosesBeforeCandidateAndHasNoRequestMailboxOrSelectedIngress() {
        val f = Fixture(); f.validAddress = true; f.start(); f.frame("u".repeat(100))
        assertTrue(f.events.isEmpty()); assertEquals(1, f.stops)
        f.stopped(); assertEquals("candidate", f.events.single()["phase"])
        val reply = f.adoptNow(); assertEquals("address", reply["selection"])
        val record = f.capture!!; assertNull(record.selectedMailbox)
        assertTrue(f.ack("address").isSuccess); assertEquals(0, f.rebinds)
        assertTrue(record.acknowledgeHidden(f.id, f.selectedAlias, "address"))
        assertTrue(f.root.isCurrent); assertEquals(0, f.rootReleases)
    }
    @Test fun retiredRequestHeadersUseUnsupportedQrForEveryAsciiCaseAndPurpose() {
        for ((kind, type) in listOf("vv-sign-request" to VaultUrMessageType.SIGN_REQUEST,
                                   "vv-batch-request" to VaultUrMessageType.BATCH_REQUEST)) {
            val header = "ur:$kind"
            val variants = (listOf(header, header.uppercase(java.util.Locale.ROOT)) +
                header.indices.filter { header[it].isLetter() }.map { index ->
                    header.replaceRange(index, index + 1, header[index].uppercaseChar().toString())
                }).distinct()
            for (purpose in UnifiedScanPurpose.entries) for (variant in variants) {
                val f = Fixture()
                f.urMessageType = if (variant == header) type.nativeValue else 0
                f.start(purpose)
                assertTrue(f.frame("$variant/PuBlIc"))
                assertEquals("error", f.events.single()["phase"])
                assertEquals("unsupported_qr", (f.events.single()["result"] as Map<*, *>)["code"])
                assertEquals(0, f.adopted)
                assertEquals(0, f.requestTargetEntries)
                assertNull(f.observedInput)
                f.cancel { assertTrue(it.isSuccess) }
                f.stopped()
                f.hidden { assertTrue(it.isSuccess) }
                assertFalse(f.coordinator.hasOwner)
                assertEquals(1, f.nativeCancelled)
            }
        }
    }

    @Test fun onlyRoundRequestsCanBecomeRequestCandidates() {
        listOf(VaultUrMessageType.ROUND_REQUEST).forEach { type ->
            val f = Fixture(); f.urMessageType = type.nativeValue; f.start()
            assertTrue(f.frame())
            val adopted = f.adoptNow()
            assertEquals("scanning", adopted["requestState"])
            @Suppress("UNCHECKED_CAST")
            val session = adopted["session"] as Map<String, Any?>
            assertEquals(true, session["signingRound"])
            assertArrayEquals("ur:test-request/public".encodeToByteArray(), f.observedInput)
        }
        listOf(
            0,
            VaultUrMessageType.ACCOUNT.nativeValue,
            VaultUrMessageType.SIGN_REQUEST.nativeValue,
            VaultUrMessageType.SIGN_RESPONSE.nativeValue,
            VaultUrMessageType.ROUND_RESPONSE.nativeValue,
            VaultUrMessageType.BATCH_REQUEST.nativeValue,
            VaultUrMessageType.BATCH_RESPONSE.nativeValue,
        ).forEach { type ->
            val f = Fixture(); f.urMessageType = type; f.start()
            assertTrue(f.frame())
            assertEquals("error", f.events.single()["phase"])
            @Suppress("UNCHECKED_CAST")
            assertEquals(
                if (type == VaultUrMessageType.SIGN_REQUEST.nativeValue || type == VaultUrMessageType.BATCH_REQUEST.nativeValue)
                    "unsupported_qr" else "unsupported_request",
                (f.events.single()["result"] as Map<String, Any?>)["code"],
            )
            assertEquals(0, f.adopted)
            assertEquals(0, f.requestTargetEntries)
            assertNull(f.observedInput)
            var cancelled: Result<Map<String, Any?>>? = null
            f.cancel { cancelled = it }
            f.stopped()
            assertEquals("revoked", cancelled!!.getOrThrow()["status"])
            assertTrue(f.coordinator.hasOwner)
            var hidden: Result<Map<String, Any?>>? = null
            f.hidden { hidden = it }
            assertEquals("closed", hidden!!.getOrThrow()["status"])
            assertFalse(f.coordinator.hasOwner)
            assertEquals(1, f.nativeCancelled)
        }
    }
    @Test fun unknownProtocolKindUsesUpdateGuidanceWithoutEnteringRequestOwner() {
        val f = Fixture()
        f.urMessageType = VaultUrMessageType.UNSUPPORTED_PROTOCOL.nativeValue
        f.start()
        assertTrue(f.frame("ur:vv-future-request/public"))
        assertEquals("error", f.events.single()["phase"])
        assertEquals("unsupported_version", (f.events.single()["result"] as Map<*, *>)["code"])
        assertEquals(0, f.requestTargetEntries)
        assertEquals(0, f.adopted)
        var cancelled: Result<Map<String, Any?>>? = null
        f.cancel { cancelled = it }
        f.stopped()
        assertEquals("revoked", cancelled!!.getOrThrow()["status"])
        var hidden: Result<Map<String, Any?>>? = null
        f.hidden { hidden = it }
        assertEquals("closed", hidden!!.getOrThrow()["status"])
        assertFalse(f.coordinator.hasOwner)
    }
    @Test fun addressPurposeRejectsAllSigningFamiliesBeforeAdoptionAndWaitsForExactClosure() {
        for (type in listOf(VaultUrMessageType.SIGN_REQUEST, VaultUrMessageType.BATCH_REQUEST, VaultUrMessageType.ROUND_REQUEST)) {
            val f = Fixture(); f.urMessageType = type.nativeValue
            val session = f.start(UnifiedScanPurpose.ADDRESS)
            assertEquals(1, session["version"])
            assertFalse(session.containsKey("purpose"))
            val oldAdmission = f.physical!!
            val bytes = "ur:test-request/public".encodeToByteArray()
            assertTrue(f.coordinator.frame(oldAdmission, bytes))
            assertTrue(bytes.all { it == 0.toByte() })
            assertEquals("error", f.events.single()["phase"])
            assertEquals(
                if (type == VaultUrMessageType.ROUND_REQUEST) "scan_purpose_request_not_allowed" else "unsupported_qr",
                (f.events.single()["result"] as Map<*, *>)["code"],
            )
            assertEquals(0, f.adopted); assertEquals(0, f.requestTargetEntries)
            assertFalse(f.targetOwned); assertTrue(f.coordinator.hasOwner)
            assertFalse(f.coordinator.hasCleanupFault)
            assertTrue(f.root.isCurrent); assertEquals(1, f.stops)
            assertTrue(f.coordinator.start(f.id, UnifiedScanPurpose.ANY).isFailure)
            val late = "ur:test-request/late".encodeToByteArray()
            assertFalse(f.coordinator.frame(oldAdmission, late))
            assertTrue(late.all { it == 0.toByte() })
            var adopted: Result<Map<String, Any?>>? = null
            f.adopt { adopted = it }
            assertTrue(adopted!!.isFailure)
            assertEquals(0, f.adopted); assertEquals(0, f.requestTargetEntries)
            var cancelled: Result<Map<String, Any?>>? = null
            f.cancel { cancelled = it }; assertNull(cancelled)
            f.stopped()
            assertEquals("revoked", cancelled!!.getOrThrow()["status"])
            assertEquals(1, f.nativeCancelled); assertEquals(0, f.targetCancelled)
            assertTrue(f.root.isCurrent); assertTrue(f.coordinator.hasOwner)
            var hidden: Result<Map<String, Any?>>? = null
            f.hidden { hidden = it }
            assertEquals("closed", hidden!!.getOrThrow()["status"])
            assertFalse(f.root.isCurrent); assertFalse(f.coordinator.hasOwner)
            assertFalse(f.cameras.hasOwner); assertEquals(1, f.rootReleases)
            assertEquals(1, f.releasedViews); assertFalse(f.coordinator.hasCleanupFault)
            f.root = f.gate.reserveOwner()
            val next = f.start(UnifiedScanPurpose.ANY)
            assertEquals(2L, next["generation"])
            val stale = "ur:test-request/stale".encodeToByteArray()
            assertFalse(f.coordinator.frame(oldAdmission, stale))
            assertTrue(stale.all { it == 0.toByte() })
            f.urMessageType = VaultUrMessageType.ROUND_REQUEST.nativeValue
            assertTrue(f.frame()); f.adoptNow()
            assertEquals(1, f.adopted); assertEquals(1, f.requestTargetEntries)
            assertTrue(f.targetOwned)
        }
    }

    @Test fun addressPurposeStillAdoptsAndVerifiesAddressQrNormally() {
        val f = Fixture(); f.validAddress = true
        f.start(UnifiedScanPurpose.ADDRESS)
        assertTrue(f.frame("u".repeat(100)))
        assertTrue(f.events.isEmpty()); assertEquals(1, f.stops)
        f.stopped()
        assertEquals("candidate", f.events.single()["phase"])
        val selected = f.adoptNow()
        assertEquals("address", selected["selection"])
        assertTrue(f.ack("address").isSuccess)
        assertEquals(1, f.adopted); assertEquals(0, f.requestTargetEntries)
        assertFalse(f.coordinator.hasOwner); assertTrue(f.targetOwned)
    }

    @Test fun failedWrongPurposeCleanupCannotReopenAScanner() {
        val f = Fixture(); f.nativeCancelStatus = 1
        f.start(UnifiedScanPurpose.ADDRESS); f.frame()
        f.stopped()
        assertTrue(f.coordinator.hasCleanupFault)
        var hidden: Result<Map<String, Any?>>? = null
        f.hidden { hidden = it }
        assertTrue(hidden!!.isFailure)
        assertTrue(f.coordinator.start(f.id, UnifiedScanPurpose.ANY).isFailure)
        assertEquals(1, f.registrations); assertEquals(0, f.adopted)
        assertEquals(0, f.requestTargetEntries)
    }

    @Test fun cancelJoinsPhysicalAndNativeCleanupThenKeepsCustodyUntilTheHiddenAck() {
        val f = Fixture(); f.start(); f.frame(); f.adoptNow(); f.deferTargetCancel = true
        var cancelled: Result<Map<String, Any?>>? = null; f.cancel { cancelled = it }
        assertNull(cancelled); assertEquals(1, f.stops)
        f.stopped(); assertNull(cancelled); assertEquals(1, f.targetCancelled)
        f.pendingTargetCancel!!.invoke(Result.success(Unit))
        assertEquals("revoked", cancelled!!.getOrThrow()["status"])
        assertTrue(f.root.isCurrent); assertEquals(0, f.releasedViews)
        var hidden: Result<Map<String, Any?>>? = null; f.hidden { hidden = it }
        assertEquals("closed", hidden!!.getOrThrow()["status"])
        assertFalse(f.root.isCurrent); assertEquals(1, f.releasedViews); assertEquals(1, f.rootReleases)
    }
    @Test fun lostAdoptionReplySourceCancellationStillFindsTheExactSelectedCapture() {
        val f = Fixture(); f.start(); f.frame(); f.adopt { }
        var result: Result<Map<String, Any?>>? = null; repeat(2) { f.cancel { result = it } }
        assertNull(result); f.stopped()
        assertEquals("revoked", result!!.getOrThrow()["status"])
        assertEquals(1, f.stops); assertEquals(1, f.targetCancelled)
        assertFalse(f.ack().isSuccess)
        assertEquals("revoked", f.capture!!.selectedMailbox!!.read(f.capture!!.selectedBinding!!, 10)["phase"])
    }
    @Test fun lostAckReplyCannotLetAStaleSourceCancelTheCommittedSelection() {
        val f = Fixture(); f.start(); f.frame(); f.adoptNow(); assertTrue(f.ack().isSuccess)
        var result: Result<Map<String, Any?>>? = null; f.cancel { result = it }
        assertEquals("absent", result!!.getOrThrow()["status"])
        assertTrue(f.targetOwned); assertEquals(0, f.stops + f.targetCancelled)
        var joined = false; val record = f.capture!!
        record.cancelSelected(record.selectedBinding!!) { joined = it.isSuccess }
        assertFalse(joined); f.stopped(); assertTrue(joined)
        assertTrue(f.root.isCurrent)
    }
    @Test fun wrongSourceGenerationCannotAdoptCancelOrReleaseTheLiveRoot() {
        val f = Fixture(); f.start(); f.frame()
        var bad: Result<Map<String, Any?>>? = null
        f.coordinator.adopt(f.command().copy(generation = 2)) { bad = it }; assertTrue(bad!!.isFailure)
        f.coordinator.cancel(f.command().copy(generation = 2)) { bad = it }
        assertEquals("absent", bad!!.getOrThrow()["status"])
        assertEquals(0, f.stops + f.adopted); assertTrue(f.root.isCurrent)
    }
    @Test fun untimedDoesNotInventExpiryAndTimedReadyCannotOutliveItsOriginalDeadline() {
        val untimed = Fixture(); untimed.start(); untimed.frame(); untimed.scheduler.advance(1_000_000)
        assertEquals("scanning", untimed.adoptNow()["requestState"])
        val timed = Fixture(timed = true, ready = true); timed.start(); timed.frame()
        var reply: Result<Map<String, Any?>>? = null; timed.adopt { reply = it }
        timed.scheduler.advance(101); assertNull(reply)
        timed.stopped(); assertTrue(reply!!.isFailure); assertFalse(timed.targetOwned)
    }
    @Test fun cancellationInsideNativeAdoptionCannotPublishOrLeakTheFirstBuffer() {
        val f = Fixture(); f.start(); f.frame()
        f.afterNativeAdopt = { f.coordinator.interrupt() }
        var reply: Result<Map<String, Any?>>? = null; f.adopt { reply = it }
        assertTrue(reply!!.isFailure); assertFalse(f.targetOwned)
        assertTrue(f.input!!.all { it == 0.toByte() })
        f.stopped(); assertEquals(1, f.rejectedSelected + f.nativeCancelled + f.targetCancelled)
    }
    @Test fun nullAdoptionFailsClosedWithoutPublishingASelectedSession() {
        val f = Fixture(); f.start(); f.frame(); f.nullAdoption = true
        var reply: Result<Map<String, Any?>>? = null; f.adopt { reply = it }
        assertTrue(reply!!.isFailure); assertTrue(f.coordinator.hasCleanupFault)
        assertTrue(f.input!!.all { it == 0.toByte() }); assertFalse(f.targetOwned)
    }
    @Test fun cancellationBeforeAnyViewUsesOnlyActualNoCameraEvidence() {
        val f = Fixture(withCapture = false); f.start()
        var reply: Result<Map<String, Any?>>? = null; f.cancel { reply = it }
        assertEquals("revoked", reply!!.getOrThrow()["status"]); assertTrue(f.root.isCurrent)
        f.hidden { reply = it }; assertEquals("closed", reply!!.getOrThrow()["status"])
        assertFalse(f.root.isCurrent); assertEquals(0, f.stops + f.releasedViews)
    }
}
