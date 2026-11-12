package com.chainapsis.seal

import org.junit.Assert.*
import org.junit.Test
import java.nio.ByteBuffer

private class SharedSpendScheduler : VaultScheduler {
    class Timer(val milliseconds: Long, private val body: () -> Unit) : AutoCloseable {
        var closed = false
        override fun close() { closed = true }
        fun fire() { if (!closed) body() }
    }
    var clock = 100L
    val timers = mutableListOf<Timer>()
    private val mainTasks = ArrayDeque<() -> Unit>()
    private var onMain = true
    override fun now() = clock
    override fun requireMain() { check(onMain) }
    override fun worker(body: () -> Unit) = body()
    override fun main(body: () -> Unit) {
        if (onMain) body() else mainTasks.addLast(body)
    }
    override fun timeout(milliseconds: Long, body: () -> Unit) = Timer(milliseconds, body).also(timers::add)

    fun workerCall(body: () -> Unit) {
        check(onMain)
        onMain = false
        try { body() } finally { onMain = true }
    }

    fun drainMain() {
        requireMain()
        while (mainTasks.isNotEmpty()) mainTasks.removeFirst().invoke()
    }
}

private class SharedSpendNativeFake : SharedSpendNative {
    val handle = ByteArray(32) { 1 }
    val lease = ByteArray(32) { 2 }
    var completeFrame = true
    var malformedFrame = false
    var framePacket: ByteArray? = null
    var throwOnFrame = false
    var onScan: () -> Unit = {}
    var cameraStops = 0
    var beginPacket: ByteArray? = null
    var begins = 0
    var aborts = 0
    var rollbacks = 0
    var cancels = 0
    var requestProfile = SharedSpendProfile.SHARED_SPEND
    var begunProfile: SharedSpendProfile? = null
    var renderedProfile: SharedSpendProfile? = null
    var render: ByteArray = ByteBuffer.allocate(5).putInt(0).put(1).array()
    var phase = 1
    var lifetimeKind = AndroidQrLifetime.TIMED_TAG
    var remainingMs = 42_000
    var returnedFramePacket: ByteArray? = null
    override fun beginScan() = scanPacket(0, handle, 0, 0)
    override fun scanFrame(handle: ByteArray, fragment: ByteArray): ByteArray {
        onScan()
        if (throwOnFrame) throw IllegalStateException("synthetic scan failure")
        if (malformedFrame) return byteArrayOf(1, 2, 3)
        framePacket?.let { return it.copyOf().also { owned -> returnedFramePacket = owned } }
        return if (completeFrame) scanPacket(0, this.handle, 0, 0).also { phase = 2 }
        else scanPacket(4, this.handle, 2, 5)
    }
    override fun cameraStopped(handle: ByteArray): Int { cameraStops++; phase = 3; return 0 }
    override fun phase(token: ByteArray): ByteArray = ByteBuffer.allocate(16)
        .putInt(0).putInt(phase).putInt(lifetimeKind).putInt(remainingMs).array()
    override fun requestProfile(token: ByteArray) = requestProfile.nativeValue
    override fun begin(profile: SharedSpendProfile, binding: ByteArray): ByteArray {
        begins++
        begunProfile = profile
        phase = 6
        return beginPacket?.copyOf() ?: ByteBuffer.allocate(36).putInt(0).put(lease).array()
    }
    override fun status(profile: SharedSpendProfile, lease: ByteArray) = 0
    override fun abort(profile: SharedSpendProfile, lease: ByteArray): Int { aborts++; return 0 }
    override fun rollback(profile: SharedSpendProfile, lease: ByteArray): ByteArray {
        rollbacks++
        phase = 5
        return ByteBuffer.allocate(12)
            .putInt(0)
            .putInt(AndroidQrLifetime.TIMED_TAG)
            .putInt(remainingMs)
            .array()
    }
    override fun cancelHandle(handle: ByteArray): Int { cancels++; return 0 }
    override fun render(profile: SharedSpendProfile, lease: ByteArray, response: ByteArray) =
        render.copyOf().also { renderedProfile = profile; phase = 8 }

    companion object {
        fun scanPacket(status: Int, handle: ByteArray, unique: Int, expected: Int) =
            ByteBuffer.allocate(44).putInt(status).put(handle).putInt(unique).putInt(expected).array()

    }
}

private class SharedSpendProtectedFake : SharedSpendProtectedAccess {
    var reviews = 0
    var finishes = 0
    var cancels = 0
    var reviewResult: Result<ByteArray> = Result.success(binding.copyOf())
    var finishResult: Result<ByteArray> = Result.success(byteArrayOf(7, 8, 9))
    var onReview: () -> Unit = {}
    var onFinish: () -> Unit = {}
    var delayFinish = false
    var delayReview = false
    var delayCancel = false
    private var finishCompletion: ((Result<ByteArray>) -> Unit)? = null
    private var reviewCompletion: ((Result<ByteArray>) -> Unit)? = null
    private var cancelCompletion: ((Result<Unit>) -> Unit)? = null
    private var lastCancelCompletion: ((Result<Unit>) -> Unit)? = null
    var reviewProfile: SharedSpendProfile? = null
    var finishProfile: SharedSpendProfile? = null
    var reviewDeadline: Long? = null
    var finishDeadline: Long? = null
    override fun review(profile: SharedSpendProfile, handle: ByteArray, deadline: Long, completion: (Result<ByteArray>) -> Unit) {
        reviews++
        reviewProfile = profile
        reviewDeadline = deadline
        handle.fill(0)
        onReview()
        if (delayReview) reviewCompletion = completion else completion(reviewResult)
    }
    override fun finish(id: String, profile: SharedSpendProfile, lease: ByteArray, deadline: Long, completion: (Result<ByteArray>) -> Unit) {
        finishes++
        finishProfile = profile
        finishDeadline = deadline
        lease.fill(0)
        onFinish()
        if (delayFinish) finishCompletion = completion else completion(finishResult)
    }
    override fun cancel(completion: ((Result<Unit>) -> Unit)?) {
        cancels++
        lastCancelCompletion = completion
        if (delayCancel) cancelCompletion = completion else completion?.invoke(Result.success(Unit))
    }
    fun completeFinish() { finishCompletion!!.also { finishCompletion = null }.invoke(finishResult) }
    fun completeReview() { reviewCompletion!!.also { reviewCompletion = null }.invoke(reviewResult) }
    fun completeCancel() { cancelCompletion!!.also { cancelCompletion = null }.invoke(Result.success(Unit)) }
    fun replayLastCancel() { lastCancelCompletion!!.invoke(Result.success(Unit)) }

    companion object {
        val binding = listOf("01", "11", "22", "44", "33", "55", "66")
            .flatMap { value -> List(32) { value.toInt(16).toByte() } }.toByteArray()
        val linkedBinding = listOf("01", "77", "33")
            .flatMap { value -> List(32) { value.toInt(16).toByte() } }.toByteArray()
        val transparentBinding = listOf("01", "88", "33")
            .flatMap { value -> List(32) { value.toInt(16).toByte() } }.toByteArray()
        val independentBatchBinding = listOf("01", "99", "33")
            .flatMap { value -> List(32) { value.toInt(16).toByte() } }.toByteArray()

    }
}

class SharedSpendCoordinatorTest {
    private class Fixture(val profile: SharedSpendProfile = SharedSpendProfile.SHARED_SPEND) {
        val scheduler = SharedSpendScheduler()
        val native = SharedSpendNativeFake()
        val protected = SharedSpendProtectedFake()
        val events = mutableListOf<Map<String, Any?>>()
        var foreground = true
        var camera = false
        init {
            native.requestProfile = profile
            if (profile == SharedSpendProfile.INDEPENDENT_BATCH) {
                native.render = ByteBuffer.allocate(13)
                    .putInt(0)
                    .putInt(AndroidQrLifetime.TIMED_TAG)
                    .putInt(native.remainingMs)
                    .put(1)
                    .array()
            }
            protected.reviewResult = Result.success(
                when (profile) {
                    SharedSpendProfile.SHARED_SPEND -> SharedSpendProtectedFake.binding.copyOf()
                    SharedSpendProfile.LINKED_TEX_V1 -> SharedSpendProtectedFake.linkedBinding.copyOf()
                    SharedSpendProfile.TRANSPARENT_OPERATION_V1 -> SharedSpendProtectedFake.transparentBinding.copyOf()
                    SharedSpendProfile.INDEPENDENT_BATCH -> SharedSpendProtectedFake.independentBatchBinding.copyOf()
                },
            )
        }
        val coordinator = AndroidSharedSpendCoordinator(
            scheduler, native, protected, { foreground },
            { camera = true; true }, { camera = false }, events::add,
            { decodedProfile, bytes ->
                when (decodedProfile) {
                    SharedSpendProfile.SHARED_SPEND -> SharedSpendBinding.parse(bytes)
                    SharedSpendProfile.LINKED_TEX_V1 -> LinkedTexBinding.parse(bytes)
                    SharedSpendProfile.TRANSPARENT_OPERATION_V1 -> TransparentOperationBinding.parse(bytes)
                    SharedSpendProfile.INDEPENDENT_BATCH -> IndependentBatchBinding.parse(bytes)
                }?.let { binding -> SharedSpendReview(binding, mapOf("network" to "testnet")) }
            },
            { _, _, _ -> listOf(SharedSpendFrame(0, 1, 21, "1" + "0".repeat(440))) },
        )
        init {
            protected.onReview = { native.phase = 5 }
            protected.onFinish = { native.phase = 8 }
        }
        val id = "ab".repeat(32)
        val handle get() = native.handle.joinToString("") { "%02x".format(it) }
    }

    private fun assertCapturedCompletionRetainsProgress(
        profile: SharedSpendProfile,
        advanceProgress: Boolean = true,
    ) {
        val f = Fixture(profile)
        val sourceHandle = "cd".repeat(32)
        val source = ScanCaptureSource(1, f.id, sourceHandle, 1,
            CameraAdmission(1, 2, sourceHandle, 3, CameraPurpose.UNIFIED))
        val capture = ScanCaptureRecord(source, object : ScanCaptureResources {
            override fun stop(record: ScanCaptureRecord) {
                record.observeConcealed(source)
                record.observeEndpointRetired(source)
                record.observeUnbound(source)
                record.observeCameraClosed(source)
            }
            override fun appWorkDrained(record: ScanCaptureRecord) {
                record.observeChannelRetired(source)
                record.observeCaptureUseClosed(source)
            }
            override fun releasePresentation(record: ScanCaptureRecord) {}
        })
        capture.fence {}
        UnifiedSpendAdoption.consume(
            SharedSpendNativeFake.scanPacket(4, f.native.handle, 1, 5),
            AndroidQrLifetime.Timed(f.scheduler.now() + f.native.remainingMs),
        ).use { first ->
            assertTrue(f.coordinator.adoptUnifiedSpend(f.id, first, capture, true).isSuccess)
        }
        val binding = checkNotNull(capture.selectedBinding)
        assertTrue(capture.acknowledgeSelection(source, f.handle))
        if (advanceProgress) {
            f.native.completeFrame = false
            assertFalse(f.coordinator.scanFrame(f.handle, byteArrayOf(1)).getOrThrow().complete)
        }
        val retained = mapOf("uniqueFragments" to if (advanceProgress) 2 else 1,
            "expectedFragments" to 5)
        assertEquals(retained, capture.selectedMailbox!!.read(binding, f.scheduler.now())["progress"])

        f.native.completeFrame = true
        val completed = f.coordinator.scanFrame(f.handle, byteArrayOf(2)).getOrThrow()
        assertTrue(completed.complete)
        // The C/JNI terminal packet has no counters; its wire representation stays 0/0.
        assertEquals(0, completed.uniqueFragments)
        assertEquals(0, completed.expectedFragments)
        assertEquals(0, f.protected.reviews)
        capture.close {}
        assertTrue(capture.closedAndDrained)
        assertTrue(f.coordinator.cameraStopped(f.handle))
        val snapshot = capture.selectedMailbox!!.read(binding, f.scheduler.now())
        assertEquals("scanReady", snapshot["phase"])
        assertEquals(retained, snapshot["progress"])
        assertEquals(false, snapshot["consumed"])
        assertFalse(f.coordinator.hasCleanupFault)
        assertEquals(0, f.protected.reviews)
        val revision = snapshot["revision"] as Int
        assertEquals("consumed", capture.selectedMailbox!!.consume(binding, revision, f.scheduler.now())["status"])
        assertTrue(capture.acknowledgeHidden(f.id, f.handle, "request"))
        var review: Result<Map<String, Any?>>? = null
        assertTrue(f.coordinator.acknowledgeCaptureHidden(f.id) { review = it })
        assertEquals("review", review!!.getOrThrow()["phase"])
        assertEquals(1, f.protected.reviews)
        assertEquals(0, f.native.begins)
        assertEquals(0, f.protected.finishes)
    }

    @Test fun capturedOrdinaryCompletionPreservesProgressThroughReviewHandoff() {
        assertCapturedCompletionRetainsProgress(SharedSpendProfile.SHARED_SPEND)
    }

    @Test fun capturedIndependentBatchCompletionPreservesProgressThroughReviewHandoff() {
        assertCapturedCompletionRetainsProgress(SharedSpendProfile.INDEPENDENT_BATCH)
    }

    @Test fun capturedCompletionPreservesAdoptionCountersWithoutAnotherProgressSample() {
        for (profile in listOf(SharedSpendProfile.SHARED_SPEND, SharedSpendProfile.INDEPENDENT_BATCH)) {
            assertCapturedCompletionRetainsProgress(profile, advanceProgress = false)
        }
    }

    @Test fun terminalPacketWithNonzeroCountersStillFailsBeforeReview() {
        val f = Fixture()
        f.coordinator.start(f.id).getOrThrow()
        f.native.phase = 2
        f.native.framePacket = SharedSpendNativeFake.scanPacket(0, f.native.handle, 2, 5)
        val result = f.coordinator.scanFrame(f.handle, byteArrayOf(1))
        assertEquals(VaultFailureCode.NATIVE, (result.exceptionOrNull() as VaultFailure).code)
        assertEquals(0, f.protected.reviews)
        assertEquals(0, f.native.begins)
        assertEquals(0, f.protected.finishes)
    }

    @Test fun protectedReviewStartsOnlyAfterPhysicalCaptureStopAcknowledgement() {
        val f = Fixture()
        assertEquals(f.handle, f.coordinator.start(f.id).getOrThrow().handle)
        assertTrue(f.camera)
        assertTrue(f.coordinator.allowsCamera(f.handle))
        assertFalse(f.coordinator.allowsTerminalResponse(f.handle))
        assertTrue(f.coordinator.scanFrame(f.handle, "ur:test-request/test".encodeToByteArray()).getOrThrow().complete)
        assertEquals(0, f.protected.reviews)
        assertTrue(f.coordinator.awaitingCaptureStop(f.handle))
        assertFalse(f.coordinator.allowsCamera(f.handle))
        assertTrue(f.coordinator.allowsTerminalResponse(f.handle))
        assertFalse(f.coordinator.allowsTerminalResponse("ff".repeat(32)))
        f.foreground = false
        assertFalse(f.coordinator.allowsTerminalResponse(f.handle))
        f.foreground = true
        assertTrue(f.coordinator.cameraStopped(f.handle))
        assertFalse(f.coordinator.allowsTerminalResponse(f.handle))
        assertEquals(1, f.native.cameraStops)
        assertEquals(0, f.protected.reviews)
        assertEquals("scanReady", f.events.last()["phase"])
        assertEquals("timed", ((f.events.last()["result"] as Map<*, *>)["lifetime"] as Map<*, *>)["kind"])
        assertTrue(f.coordinator.acknowledgeCaptureHidden(f.id))
        assertEquals(1, f.protected.reviews)
        assertFalse(f.camera)
        assertEquals("review", f.events.last()["phase"])
    }

    @Test fun selectedSpendReturnsReviewEnvelopeWithoutPublishingADuplicateEvent() {
        val f = Fixture()
        f.coordinator.start(f.id).getOrThrow()
        f.coordinator.scanFrame(f.handle, byteArrayOf(1)).getOrThrow()
        assertTrue(f.coordinator.cameraStopped(f.handle))
        val before = f.events.size
        var reviewed: Result<Map<String, Any?>>? = null

        assertTrue(f.coordinator.acknowledgeCaptureHidden(f.id) { reviewed = it })

        val envelope = reviewed!!.getOrThrow()
        assertEquals(setOf("version", "kind", "id", "phase", "result"), envelope.keys)
        assertEquals("sharedSpend", envelope["kind"])
        assertEquals("review", envelope["phase"])
        assertEquals(before, f.events.size)
    }

    @Test fun untimedQrPhasesKeepProtectedActionsFiniteWithoutPresentationTimers() {
        val f = Fixture()
        f.native.lifetimeKind = AndroidQrLifetime.UNTIMED_TAG
        f.native.remainingMs = 0
        val adoption = f.coordinator.start(f.id).getOrThrow()
        assertSame(AndroidQrLifetime.Untimed, adoption.lifetime)
        assertTrue(f.scheduler.timers.isEmpty())

        f.coordinator.scanFrame(f.handle, byteArrayOf(1)).getOrThrow()
        assertTrue(f.coordinator.cameraStopped(f.handle))
        assertTrue(f.coordinator.acknowledgeCaptureHidden(f.id))
        assertEquals(f.scheduler.clock + 120_000, f.protected.reviewDeadline)
        @Suppress("UNCHECKED_CAST")
        val binding = (f.events.last()["result"] as Map<String, Any?>)["binding"] as Map<*, *>
        var finished: Result<SharedSpendResponse>? = null
        f.coordinator.finish(f.id, binding) { finished = it }
        assertSame(AndroidQrLifetime.Untimed, finished!!.getOrThrow().lifetime)
        assertEquals(f.scheduler.clock + 120_000, f.protected.finishDeadline)
        assertTrue(f.scheduler.timers.isEmpty())
    }

    @Test fun exactBindingFreshFinishAndOneFrameResponseStayNative() {
        val f = Fixture()
        f.coordinator.start(f.id).getOrThrow()
        f.coordinator.scanFrame(f.handle, byteArrayOf(1)).getOrThrow()
        assertTrue(f.coordinator.cameraStopped(f.handle))
        assertTrue(f.coordinator.acknowledgeCaptureHidden(f.id))
        @Suppress("UNCHECKED_CAST")
        val result = f.events.last()["result"] as Map<String, Any?>
        @Suppress("UNCHECKED_CAST")
        val binding = result["binding"] as Map<String, String>
        var finished: Result<SharedSpendResponse>? = null
        f.coordinator.finish(f.id, binding) { finished = it }
        val response = finished!!.getOrThrow()
        val displayId = response.displayId
        assertEquals(1, f.native.begins)
        assertEquals(1, f.protected.finishes)
        assertEquals(1, response.frameCount)
        val frame = f.coordinator.frame(f.id, displayId, 0)!!
        assertEquals(21, frame.size)
        assertEquals(441, frame.modules.length)
        var hidden: Result<Boolean>? = null
        f.coordinator.acknowledgeHidden(f.id, displayId) { hidden = it }
        assertTrue(hidden!!.getOrThrow())
        assertEquals(1, f.native.aborts)
        assertEquals(1, f.protected.cancels)
        assertFalse(f.coordinator.hasOwner)
    }

    @Test fun progressWrongBindingLifecycleAndTimeoutFailClosed() {
        val f = Fixture()
        f.native.completeFrame = false
        f.coordinator.start(f.id).getOrThrow()
        val progress = f.coordinator.scanFrame(f.handle, byteArrayOf(1)).getOrThrow()
        assertFalse(progress.complete)
        assertEquals(2, progress.uniqueFragments)
        assertEquals("scanProgress", f.events.last()["phase"])
        f.foreground = false
        assertTrue(f.coordinator.scanFrame(f.handle, byteArrayOf(2)).isFailure)
        assertEquals(1, f.native.cancels)

        val timeout = Fixture()
        timeout.coordinator.start(timeout.id).getOrThrow()
        timeout.scheduler.timers.last().fire()
        assertFalse(timeout.coordinator.hasOwner)
        assertEquals("error", timeout.events.last()["phase"])
        assertEquals("expired", (timeout.events.last()["result"] as Map<*, *>)["code"])
    }

    @Test fun ordinaryAndBatchScanPacketsKeepTheSpendTransportBounds() {
        val accepted = Fixture()
        accepted.coordinator.start(accepted.id).getOrThrow()
        accepted.native.framePacket = SharedSpendNativeFake.scanPacket(4, accepted.native.handle, 256, 128)
        assertFalse(accepted.coordinator.scanFrame(accepted.handle, byteArrayOf(1)).getOrThrow().complete)

        for ((unique, expected) in listOf(257 to 128, 256 to 129)) {
            val rejected = Fixture()
            rejected.coordinator.start(rejected.id).getOrThrow()
            rejected.native.framePacket = SharedSpendNativeFake.scanPacket(4, rejected.native.handle, unique, expected)
            assertTrue(rejected.coordinator.scanFrame(rejected.handle, byteArrayOf(1)).isFailure)
            assertFalse(rejected.coordinator.hasOwner)
        }
    }

    @Test fun workerScanFailureRevokesNativeBeforeMainThreadProtectedCleanup() {
        for ((expected, configure) in listOf<Pair<VaultFailureCode, (Fixture) -> Unit>>(
            VaultFailureCode.NATIVE to { it.native.malformedFrame = true },
            VaultFailureCode.NATIVE to { it.native.throwOnFrame = true },
            VaultFailureCode.EXPIRED to { it.scheduler.clock += 120_000 },
        )) {
            val f = Fixture()
            f.coordinator.start(f.id).getOrThrow()
            var outcome: Result<SharedSpendScanProgress>? = null
            configure(f)

            f.scheduler.workerCall {
                outcome = f.coordinator.scanFrame(f.handle, "ur:test-request/test".encodeToByteArray())
            }

            assertEquals(expected, (outcome!!.exceptionOrNull() as VaultFailure).code)
            assertEquals(1, f.native.cancels)
            assertEquals(0, f.protected.cancels)
            assertTrue(f.coordinator.hasOwner)
            assertTrue(f.camera)
            assertTrue(f.events.isEmpty())

            f.scheduler.drainMain()
            assertEquals(1, f.protected.cancels)
            assertFalse(f.coordinator.hasOwner)
            assertFalse(f.camera)
            assertEquals("error", f.events.single()["phase"])
            assertEquals(
                expected.name.lowercase(),
                (f.events.single()["result"] as Map<*, *>)["code"],
            )
        }
    }

    @Test fun canonicalLocalRefusalsRetireBeforeReviewAndKeepTheirTypedCause() {
        for ((status, expected) in mapOf(
            1 to VaultFailureCode.INVALID_INPUT, 3 to VaultFailureCode.BINDING_MISMATCH,
            8 to VaultFailureCode.SIGNING_FAILED, 11 to VaultFailureCode.NETWORK_MISMATCH,
            22 to VaultFailureCode.UNSUPPORTED_REQUEST, 23 to VaultFailureCode.UNSUPPORTED_VERSION,
        )) {
            val f = Fixture()
            f.native.framePacket = SharedSpendNativeFake.scanPacket(status, ByteArray(32), 0, 0)
            f.coordinator.start(f.id).getOrThrow()
            var result: Result<SharedSpendScanProgress>? = null
            f.scheduler.workerCall { result = f.coordinator.scanFrame(f.handle, byteArrayOf(1)) }
            assertEquals(expected, (result!!.exceptionOrNull() as VaultFailure).code)
            assertTrue(f.native.returnedFramePacket!!.all { it == 0.toByte() })
            assertEquals(1, f.native.cancels)
            assertEquals(0, f.native.begins + f.protected.reviews + f.protected.finishes + f.protected.cancels)
            assertTrue(f.coordinator.hasOwner)
            f.scheduler.drainMain()
            assertEquals(1, f.protected.cancels)
            assertFalse(f.coordinator.hasOwner)
            assertEquals(expected.name.lowercase(), (f.events.single()["result"] as Map<*, *>)["code"])
        }
    }

    @Test fun malformedLocalRefusalPacketsRemainNativeFailuresAndCannotReachSigning() {
        for (status in listOf(1, 3, 8, 11)) {
            val canonical = SharedSpendNativeFake.scanPacket(status, ByteArray(32), 0, 0)
            for (packet in listOf(
                canonical.copyOf().also { it[4] = 1 },
                canonical.copyOf().also { it[36] = 1 },
                canonical.copyOf().also { it[43] = 1 },
                canonical.copyOf(43), canonical.copyOf(45),
            )) {
                val f = Fixture()
                f.native.framePacket = packet
                f.coordinator.start(f.id).getOrThrow()
                val result = f.coordinator.scanFrame(f.handle, byteArrayOf(1))
                assertEquals(VaultFailureCode.NATIVE, (result.exceptionOrNull() as VaultFailure).code)
                assertTrue(f.native.returnedFramePacket!!.all { it == 0.toByte() })
                f.scheduler.drainMain()
                assertEquals(1, f.native.cancels)
                assertEquals(0, f.native.begins + f.protected.reviews + f.protected.finishes)
                assertFalse(f.coordinator.hasOwner)
            }
        }
    }

    @Test fun canonicalResourceLimitRetiresExactOwnerWithoutProtectedAccessAndAllowsFreshOwner() {
        val f = Fixture()
        f.native.framePacket = SharedSpendNativeFake.scanPacket(13, ByteArray(32), 0, 0)
        f.coordinator.start(f.id).getOrThrow()
        var outcome: Result<SharedSpendScanProgress>? = null

        f.scheduler.workerCall {
            outcome = f.coordinator.scanFrame(f.handle, "ur:test-request/test".encodeToByteArray())
        }

        assertEquals(
            VaultFailureCode.RESOURCE_LIMIT,
            (outcome!!.exceptionOrNull() as VaultFailure).code,
        )
        assertEquals(1, f.native.cancels)
        assertEquals(0, f.native.begins)
        assertEquals(0, f.protected.reviews)
        assertEquals(0, f.protected.finishes)
        assertEquals(0, f.protected.cancels)
        assertTrue(f.coordinator.hasOwner)

        f.scheduler.drainMain()
        assertFalse(f.coordinator.hasOwner)
        assertEquals(1, f.protected.cancels)
        assertEquals("resource_limit", (f.events.single()["result"] as Map<*, *>)["code"])

        f.native.framePacket = null
        assertTrue(f.coordinator.start("cd".repeat(32)).isSuccess)
        assertTrue(f.coordinator.hasOwner)
        assertTrue(f.coordinator.allowsCamera(f.handle))
    }

    @Test fun oneTimeVerificationNativeBeginRefusesBeforeProtectedReadAndRejectsMalformedPackets() {
        for (malformed in listOf(false, true)) {
            val f = Fixture()
            f.coordinator.start(f.id).getOrThrow()
            f.coordinator.scanFrame(f.handle, byteArrayOf(1)).getOrThrow()
            assertTrue(f.coordinator.cameraStopped(f.handle))
            assertTrue(f.coordinator.acknowledgeCaptureHidden(f.id))
            val binding = (f.events.last()["result"] as Map<*, *>)["binding"] as Map<*, *>
            f.native.beginPacket = ByteBuffer.allocate(36).putInt(21).array().also { if (malformed) it[4] = 1 }
            var outcome: Result<SharedSpendResponse>? = null
            f.coordinator.finish(f.id, binding) { outcome = it }
            assertEquals(if (malformed) VaultFailureCode.NATIVE else VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED,
                (outcome!!.exceptionOrNull() as VaultFailure).code)
            assertEquals(0, f.protected.finishes)
            assertFalse(f.coordinator.hasOwner)
        }
    }

    @Test fun oneTimeVerificationReviewFailureNeverBeginsProtectedSigning() {
        val f = Fixture()
        f.protected.reviewResult = Result.failure(VaultFailure(VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED))
        f.coordinator.start(f.id).getOrThrow()
        f.coordinator.scanFrame(f.handle, "ur:test-request/test".encodeToByteArray()).getOrThrow()
        assertTrue(f.coordinator.cameraStopped(f.handle))
        f.coordinator.acknowledgeCaptureHidden(f.id)
        assertEquals(0, f.native.begins)
        assertEquals(0, f.protected.finishes)
        assertEquals("one_time_address_verification_disabled", (f.events.last()["result"] as Map<*, *>)["code"])
    }

    @Test fun unsupportedAddressRetiresBeforeReviewWithoutProtectedAccess() {
        val f = Fixture()
        f.native.framePacket = SharedSpendNativeFake.scanPacket(19, ByteArray(32), 0, 0)
        f.coordinator.start(f.id).getOrThrow()
        var outcome: Result<SharedSpendScanProgress>? = null

        f.scheduler.workerCall {
            outcome = f.coordinator.scanFrame(f.handle, "ur:test-request/test".encodeToByteArray())
        }

        assertEquals(
            VaultFailureCode.UNSUPPORTED_ADDRESS,
            (outcome!!.exceptionOrNull() as VaultFailure).code,
        )
        assertEquals(0, f.protected.reviews)
        assertEquals(0, f.protected.finishes)
        f.scheduler.drainMain()
        assertEquals("unsupported_address", (f.events.single()["result"] as Map<*, *>)["code"])
    }

    @Test fun consensusBranchExpiryRetiresBeforeReviewWithoutProtectedAccess() {
        val f = Fixture()
        f.native.framePacket = SharedSpendNativeFake.scanPacket(20, ByteArray(32), 0, 0)
        f.coordinator.start(f.id).getOrThrow()
        var outcome: Result<SharedSpendScanProgress>? = null

        f.scheduler.workerCall {
            outcome = f.coordinator.scanFrame(f.handle, "ur:test-request/test".encodeToByteArray())
        }

        assertEquals(
            VaultFailureCode.CONSENSUS_BRANCH_EXPIRY,
            (outcome!!.exceptionOrNull() as VaultFailure).code,
        )
        assertEquals(0, f.protected.reviews)
        assertEquals(0, f.protected.finishes)
        f.scheduler.drainMain()
        assertEquals(
            "consensus_branch_expiry",
            (f.events.single()["result"] as Map<*, *>)["code"],
        )
    }
    @Test fun oneTimeVerificationOffRetiresBeforeReviewWithoutProtectedAccess() {
        val f = Fixture()
        f.native.framePacket = SharedSpendNativeFake.scanPacket(21, ByteArray(32), 0, 0)
        f.coordinator.start(f.id).getOrThrow()
        var outcome: Result<SharedSpendScanProgress>? = null

        f.scheduler.workerCall {
            outcome = f.coordinator.scanFrame(f.handle, "ur:test-request/test".encodeToByteArray())
        }

        assertEquals(
            VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED,
            (outcome!!.exceptionOrNull() as VaultFailure).code,
        )
        assertEquals(0, f.protected.reviews)
        assertEquals(0, f.protected.finishes)
        f.scheduler.drainMain()
        assertEquals(
            "one_time_address_verification_disabled",
            (f.events.single()["result"] as Map<*, *>)["code"],
        )
    }

    @Test fun cameraResourceLimitRetiresOnlyTheExactScanningOwnerBeforeCancellation() {
        val f = Fixture()
        f.coordinator.start(f.id).getOrThrow()
        assertFalse(f.coordinator.rejectResourceLimit("ff".repeat(32)))
        assertTrue(f.coordinator.hasOwner)
        assertEquals(0, f.native.cancels)

        f.native.phase = 2
        assertFalse(f.coordinator.rejectResourceLimit(f.handle))
        assertEquals(0, f.native.cancels)
        f.native.phase = 1

        assertTrue(f.coordinator.rejectResourceLimit(f.handle))
        f.coordinator.cancelHandle(f.handle)
        f.scheduler.drainMain()
        assertEquals(1, f.native.cancels)
        assertEquals(0, f.protected.reviews)
        assertEquals(0, f.protected.finishes)
        assertEquals("error", f.events.single()["phase"])
        assertEquals("resource_limit", (f.events.single()["result"] as Map<*, *>)["code"])
        assertFalse(f.coordinator.hasOwner)
        assertFalse(f.coordinator.rejectResourceLimit(f.handle))

        assertTrue(f.coordinator.start("cd".repeat(32)).isSuccess)
        f.coordinator.scanFrame(f.handle, byteArrayOf(1)).getOrThrow()
        assertFalse(f.coordinator.rejectResourceLimit(f.handle))
        assertTrue(f.coordinator.awaitingCaptureStop(f.handle))
        assertEquals(1, f.native.cancels)
    }

    @Test fun inactiveCameraResourceLimitKeepsTheLifecycleFailure() {
        val f = Fixture()
        f.coordinator.start(f.id).getOrThrow()
        f.foreground = false
        assertFalse(f.coordinator.rejectResourceLimit(f.handle))
        f.scheduler.drainMain()
        assertEquals("revoked", f.events.single()["phase"])
        assertFalse(f.coordinator.hasOwner)
    }

    @Test fun lifecycleChangeDuringNativeScanTakesPrecedenceOverResourceFailure() {
        listOf(false, true).forEach { expire ->
            val f = Fixture()
            f.native.framePacket = SharedSpendNativeFake.scanPacket(13, ByteArray(32), 0, 0)
            f.native.onScan = {
                if (expire) f.scheduler.clock += 120_001 else f.foreground = false
            }
            f.coordinator.start(f.id).getOrThrow()
            var outcome: Result<SharedSpendScanProgress>? = null
            f.scheduler.workerCall {
                outcome = f.coordinator.scanFrame(f.handle, byteArrayOf(1))
            }
            assertEquals(
                if (expire) VaultFailureCode.EXPIRED else VaultFailureCode.CANCELLED,
                (outcome!!.exceptionOrNull() as VaultFailure).code,
            )
            f.scheduler.drainMain()
            assertEquals(1, f.native.cancels)
            assertEquals(0, f.protected.reviews)
            assertEquals(0, f.protected.finishes)
            assertFalse(f.coordinator.hasOwner)
            val terminal = f.events.single()
            assertEquals(if (expire) "error" else "revoked", terminal["phase"])
            if (expire) assertEquals("expired", (terminal["result"] as Map<*, *>)["code"])
        }
    }

    @Test fun malformedStatusThirteenPacketsRemainNativeFailures() {
        val malformed = listOf(
            SharedSpendNativeFake.scanPacket(13, ByteArray(32) { 1 }, 0, 0),
            SharedSpendNativeFake.scanPacket(13, ByteArray(32), 1, 0),
            SharedSpendNativeFake.scanPacket(13, ByteArray(32), 0, 1),
            SharedSpendNativeFake.scanPacket(13, ByteArray(32), 0, 0).copyOf(43),
        )
        malformed.forEach { packet ->
            val f = Fixture()
            f.native.framePacket = packet
            f.coordinator.start(f.id).getOrThrow()

            val outcome = f.coordinator.scanFrame(f.handle, byteArrayOf(1))

            assertEquals(VaultFailureCode.NATIVE, (outcome.exceptionOrNull() as VaultFailure).code)
            assertEquals(1, f.native.cancels)
            assertEquals(0, f.native.begins)
            assertEquals(0, f.protected.reviews)
        }
    }

    @Test fun staleWorkerCleanupCannotCloseReplacementOwner() {
        val f = Fixture()
        f.protected.delayCancel = true
        f.native.malformedFrame = true
        f.coordinator.start(f.id).getOrThrow()
        var staleFrame: Result<SharedSpendScanProgress>? = null
        f.scheduler.workerCall {
            staleFrame = f.coordinator.scanFrame("ff".repeat(32), byteArrayOf(1))
        }
        assertEquals(
            VaultFailureCode.CANCELLED,
            (staleFrame!!.exceptionOrNull() as VaultFailure).code,
        )
        assertEquals(0, f.native.cancels)
        assertTrue(f.coordinator.hasOwner)
        assertTrue(f.camera)

        f.scheduler.workerCall { f.coordinator.scanFrame(f.handle, byteArrayOf(1)) }
        f.scheduler.drainMain()
        assertEquals(1, f.protected.cancels)
        assertTrue(f.coordinator.hasOwner)

        f.protected.completeCancel()
        assertFalse(f.coordinator.hasOwner)
        f.native.malformedFrame = false
        val replacementId = "cd".repeat(32)
        assertTrue(f.coordinator.start(replacementId).isSuccess)
        assertTrue(f.coordinator.hasOwner)
        assertTrue(f.camera)

        f.protected.replayLastCancel()
        assertTrue(f.coordinator.hasOwner)
        assertTrue(f.camera)
        assertTrue(f.coordinator.allowsCamera(f.handle))
    }

    @Test fun cancelledResponseAcceptsOnlyItsExactDisplayAcknowledgementWhileCleanupDrains() {
        val f = Fixture()
        f.coordinator.start(f.id).getOrThrow()
        f.coordinator.scanFrame(f.handle, byteArrayOf(1)).getOrThrow()
        assertTrue(f.coordinator.cameraStopped(f.handle))
        assertTrue(f.coordinator.acknowledgeCaptureHidden(f.id))
        @Suppress("UNCHECKED_CAST")
        val binding = (f.events.last()["result"] as Map<String, Any?>)["binding"] as Map<String, String>
        var finished: Result<SharedSpendResponse>? = null
        f.coordinator.finish(f.id, binding) { finished = it }
        val displayId = finished!!.getOrThrow().displayId
        f.protected.delayCancel = true

        assertTrue(f.coordinator.cancel(f.id))
        assertEquals(displayId, f.coordinator.displayId(f.id))
        assertFalse(f.coordinator.matchesDisplay("cd".repeat(32), displayId))
        assertFalse(f.coordinator.matchesDisplay(f.id, "ef".repeat(32)))
        assertTrue(f.coordinator.matchesDisplay(f.id, displayId))
        var stale: Result<Boolean>? = null
        assertFalse(f.coordinator.acknowledgeHidden("cd".repeat(32), displayId) { stale = it })
        assertFalse(stale!!.getOrThrow())
        assertEquals(displayId, f.coordinator.displayId(f.id))
        var wrong: Result<Boolean>? = null
        assertFalse(f.coordinator.acknowledgeHidden(f.id, "ef".repeat(32)) { wrong = it })
        assertTrue(wrong!!.isFailure)
        assertEquals(displayId, f.coordinator.displayId(f.id))
        var hidden: Result<Boolean>? = null
        assertTrue(f.coordinator.acknowledgeHidden(f.id, displayId) { hidden = it })
        assertNull(hidden)

        f.protected.completeCancel()
        assertTrue(hidden!!.getOrThrow())
        assertNull(f.coordinator.displayId(f.id))
        assertFalse(f.coordinator.hasOwner)
    }

    @Test fun cancellationCompletesPendingFinishExactlyOnce() {
        val f = Fixture()
        f.coordinator.start(f.id).getOrThrow()
        f.coordinator.scanFrame(f.handle, byteArrayOf(1)).getOrThrow()
        assertTrue(f.coordinator.cameraStopped(f.handle))
        assertTrue(f.coordinator.acknowledgeCaptureHidden(f.id))
        @Suppress("UNCHECKED_CAST")
        val binding = (f.events.last()["result"] as Map<String, Any?>)["binding"] as Map<String, String>
        f.protected.delayFinish = true
        f.protected.delayCancel = true
        val finishes = mutableListOf<Result<SharedSpendResponse>>()
        f.coordinator.finish(f.id, binding, finishes::add)
        assertTrue(f.coordinator.cancel(f.id))
        f.protected.completeFinish()
        assertEquals(1, finishes.size)
        assertEquals(VaultFailureCode.CANCELLED, (finishes.single().exceptionOrNull() as VaultFailure).code)
        f.protected.completeCancel()
        assertEquals(1, finishes.size)
        assertFalse(f.coordinator.hasOwner)
    }

    @Test fun removedLegacyProfilesRetireBeforeProtectedAuthentication() {
        listOf(
            SharedSpendProfile.LINKED_TEX_V1,
            SharedSpendProfile.TRANSPARENT_OPERATION_V1,
        ).forEach { profile ->
            val f = Fixture(profile)
            f.coordinator.start(f.id).getOrThrow()
            val failure = f.coordinator.scanFrame(f.handle, byteArrayOf(1)).exceptionOrNull()
            assertEquals(VaultFailureCode.UNSUPPORTED_REQUEST, (failure as VaultFailure).code)
            assertEquals(0, f.protected.reviews)
            assertEquals(0, f.native.begins)
            assertEquals(0, f.protected.finishes)
            assertFalse(f.coordinator.hasOwner)
        }
    }

    @Test fun independentBatchUsesExactBindingAndSharedProtectedLifecycle() {
        val f = Fixture(SharedSpendProfile.INDEPENDENT_BATCH)
        f.coordinator.start(f.id).getOrThrow()
        f.coordinator.scanFrame(f.handle, byteArrayOf(1)).getOrThrow()
        assertTrue(f.coordinator.cameraStopped(f.handle))
        assertTrue(f.coordinator.acknowledgeCaptureHidden(f.id))
        assertEquals(SharedSpendProfile.INDEPENDENT_BATCH, f.protected.reviewProfile)

        @Suppress("UNCHECKED_CAST")
        val result = f.events.last()["result"] as Map<String, Any?>
        assertEquals("independent_transaction_batch_v1", result["profile"])
        @Suppress("UNCHECKED_CAST")
        val binding = result["binding"] as Map<String, String>
        assertEquals(setOf("profile", "handle", "batchDigest", "reviewHash"), binding.keys)

        var finished: Result<SharedSpendResponse>? = null
        f.coordinator.finish(f.id, binding) { finished = it }
        assertEquals(1, finished!!.getOrThrow().frameCount)
        assertEquals(SharedSpendProfile.INDEPENDENT_BATCH, f.native.begunProfile)
        assertEquals(SharedSpendProfile.INDEPENDENT_BATCH, f.protected.finishProfile)
        assertEquals(SharedSpendProfile.INDEPENDENT_BATCH, f.native.renderedProfile)
    }

    @Test fun pinCancellationRollsBackExactApprovalAndSameBindingRetries() {
        for (profile in listOf(SharedSpendProfile.SHARED_SPEND, SharedSpendProfile.INDEPENDENT_BATCH)) {
            val f = Fixture(profile)
            f.coordinator.start(f.id).getOrThrow()
            f.coordinator.scanFrame(f.handle, byteArrayOf(1)).getOrThrow()
            assertTrue(f.coordinator.cameraStopped(f.handle))
            assertTrue(f.coordinator.acknowledgeCaptureHidden(f.id))
            @Suppress("UNCHECKED_CAST")
            val binding = (f.events.last()["result"] as Map<String, Any?>)["binding"] as Map<String, String>
            f.protected.finishResult = Result.failure(VaultFailure(VaultFailureCode.CANCELLED))

            var cancelled: Result<SharedSpendResponse>? = null
            f.coordinator.finish(f.id, binding) { cancelled = it }

            assertEquals(VaultFailureCode.CANCELLED, (cancelled!!.exceptionOrNull() as VaultFailure).code)
            assertTrue(f.coordinator.hasOwner)
            assertEquals(1, f.native.rollbacks)
            assertEquals(0, f.native.aborts)

            f.protected.finishResult = Result.success(byteArrayOf(7, 8, 9))
            var retried: Result<SharedSpendResponse>? = null
            f.coordinator.finish(f.id, binding) { retried = it }

            assertNotNull(retried!!.getOrThrow().displayId)
            assertEquals(2, f.native.begins)
            assertEquals(2, f.protected.finishes)
            assertEquals(0, f.native.aborts)
        }
    }

    @Test fun realBackgroundDuringPinCancellationStillRetiresSharedApproval() {
        val f = Fixture()
        f.coordinator.start(f.id).getOrThrow()
        f.coordinator.scanFrame(f.handle, byteArrayOf(1)).getOrThrow()
        assertTrue(f.coordinator.cameraStopped(f.handle))
        assertTrue(f.coordinator.acknowledgeCaptureHidden(f.id))
        @Suppress("UNCHECKED_CAST")
        val binding = (f.events.last()["result"] as Map<String, Any?>)["binding"] as Map<String, String>
        f.protected.finishResult = Result.failure(VaultFailure(VaultFailureCode.CANCELLED))
        f.foreground = false

        var cancelled: Result<SharedSpendResponse>? = null
        f.coordinator.finish(f.id, binding) { cancelled = it }

        assertEquals(VaultFailureCode.CANCELLED, (cancelled!!.exceptionOrNull() as VaultFailure).code)
        assertFalse(f.coordinator.hasOwner)
        assertEquals(0, f.native.rollbacks)
        assertEquals(0, f.native.aborts)
        assertEquals(1, f.native.cancels)
    }


    @Test fun transparentOperationRecipientMemoContractIsStrict() {
        fun review(recipient: Map<String, Any?>) = mapOf<String, Any?>(
            "schema_version" to 1,
            "network" to "testnet",
            "account_commitment" to List(32) { 1 },
            "presentation_kind" to "payment",
            "amount_zat" to 75_000,
            "total_fee_zat" to 1_000,
            "total_debit_zat" to 76_000,
            "recipient" to recipient,
            "owned_internal_outputs" to emptyList<Map<String, Any?>>(),
            "transaction_count" to 1,
            "transactions" to listOf(
                mapOf(
                    "fee_zat" to 1_000,
                    "expiry_height" to 100,
                    "transparent_input_count" to 1,
                    "shielded_input_count" to 0,
                    "temporary_output_zat" to 0,
                    "temporary_input_zat" to 0,
                ),
            ),
        )
        fun recipient(kind: String, memoKind: String, memo: Any?) = mapOf(
            "kind" to kind,
            "address" to when (kind) {
                "transparent" -> "tm" + "1".repeat(33)
                "sapling" -> "ztestsapling1" + "q".repeat(74)
                else -> "utest1" + "q".repeat(104)
            },
            "memo_kind" to memoKind,
            "memo" to memo,
        )
        val empty = listOf(0xf6) + List(511) { 0 }
        val text = "hello".encodeToByteArray().map { it.toInt() } + List(507) { 0 }
        val arbitrary = List(512) { 0xff }

        assertTrue(validateTransparentOperationReview(review(recipient("unified", "empty", empty))))
        assertFalse(validateTransparentOperationReview(review(recipient("sapling", "text", text))))
        assertTrue(validateTransparentOperationReview(review(recipient("unified", "arbitrary", arbitrary))))
        assertTrue(validateTransparentOperationReview(review(recipient("transparent", "none", null))))
        assertFalse(validateTransparentOperationReview(review(recipient("transparent", "empty", empty))))
        assertFalse(validateTransparentOperationReview(review(recipient("unified", "none", null))))
        assertFalse(validateTransparentOperationReview(review(recipient("sapling", "text", empty))))
        assertFalse(validateTransparentOperationReview(review(recipient("unified", "arbitrary", List(511) { 0xff }))))
        assertFalse(validateTransparentOperationReview(review(
            recipient("unified", "empty", empty) + ("address" to ("u1" + "q".repeat(104))),
        )))
    }

    @Test fun opaqueZeroOutputsRequireClosedCanonicalTypedPoolCounts() {
        fun item(pool: Any?, count: Any?) = mapOf("pool" to pool, "count" to count)
        assertTrue(validateOpaqueZeroOutputs(emptyList<Any>()))
        assertTrue(validateOpaqueZeroOutputs(listOf(item("orchard", 1))))
        assertTrue(validateOpaqueZeroOutputs(listOf(item("ironwood", 1L))))
        assertTrue(validateOpaqueZeroOutputs(listOf(item("orchard", 1), item("ironwood", 2))))
        for (invalid in listOf<Any?>(null, false, 1, "[]", emptyMap<String, Any>(), listOf(null))) {
            assertFalse(validateOpaqueZeroOutputs(invalid))
        }
        for (invalid in listOf<Any?>(null, false, 0, -1, 0x1_0000_0000L, 1.0, "1")) {
            assertFalse(validateOpaqueZeroOutputs(listOf(item("orchard", invalid))))
        }
        for (pool in listOf<Any?>(null, true, "transparent", "sapling", "ORCHARD")) {
            assertFalse(validateOpaqueZeroOutputs(listOf(item(pool, 1))))
        }
        assertFalse(validateOpaqueZeroOutputs(listOf(item("orchard", 1), item("orchard", 2))))
        assertFalse(validateOpaqueZeroOutputs(listOf(item("ironwood", 1), item("orchard", 1))))
        assertFalse(validateOpaqueZeroOutputs(listOf(item("orchard", 1), item("ironwood", 1), item("ironwood", 2))))
        assertFalse(validateOpaqueZeroOutputs(listOf(mapOf("pool" to "orchard"))))
        assertFalse(validateOpaqueZeroOutputs(listOf(mapOf("count" to 1))))
        assertFalse(validateOpaqueZeroOutputs(listOf(item("orchard", 1) + ("address" to "invented"))))
        assertFalse(validateOpaqueZeroOutputs(listOf(item("orchard", 1) + ("memo_kind" to "none"))))
    }

    @Test fun sharedSpendReviewRejectsSaplingFactsAcrossSchemaTwoCollections() {
        fun review(): MutableMap<String, Any?> = mutableMapOf(
            "schema_version" to 2,
            "network" to "testnet",
            "transaction_version" to 5,
            "consensus_branch_id" to 1,
            "expiry_height" to 100,
            "fee_zat" to 10_000,
            "conventional_fee_zat" to 10_000,
            "fee_overpay_zat" to 0,
            "fee_above_standard" to false,
            "change_index_unusual" to false,
            "external_payment_zat" to 1,
            "external_debit_zat" to 10_001,
            "request_id" to "11".repeat(32),
            "request_digest" to "22".repeat(32),
            "review_hash" to "33".repeat(32),
            "account_commitment" to "44".repeat(32),
            "effect_hash" to "55".repeat(32),
            "shielded_sighash" to "66".repeat(32),
            "scope" to mapOf("kind" to "single"),
            "opaque_zero_outputs" to emptyList<Any>(),
            "inputs" to listOf(mapOf(
                "pool" to "orchard", "action_index" to 0, "value_zat" to 1,
                "nullifier" to "01".repeat(32), "randomized_key" to "02".repeat(32),
                "authorization" to "required",
                "address_source" to "standard",
            )),
            "outputs" to listOf(mapOf(
                "pool" to "orchard", "action_index" to 0, "role" to "external_payment",
                "address_kind" to "unified", "receiver_kind" to "orchard", "address" to "utest1q",
                "receiver_hex" to "01", "amount_zat" to 1, "memo_hex" to null, "memo_kind" to "none",
            )),
            "pool_balances" to listOf(mapOf("pool" to "orchard", "input_zat" to 1, "output_zat" to 1, "net_zat" to 0)),
            "required_signatures" to listOf(mapOf("pool" to "orchard", "action_index" to 0)),
            "action_counts" to listOf(mapOf("pool" to "orchard", "actions" to 1)),
            "resource_usage" to mapOf("signer_pczt_bytes" to 1, "total_actions" to 1, "required_signatures" to 1, "review_cbor_bytes" to 1),
        )
        assertTrue(validateSharedSpendReview(review()))
        assertFalse(validateSharedSpendReview(review().apply { remove("opaque_zero_outputs") }))
        assertFalse(validateSharedSpendReview(review().apply { this["opaque_zero_outputs"] = null }))
        val verifiedZero = review()
        @Suppress("UNCHECKED_CAST")
        val zeroOutput = ((verifiedZero["outputs"] as List<Map<String, Any?>>).single()).toMutableMap()
        zeroOutput["amount_zat"] = 0
        zeroOutput["memo_kind"] = "text"
        zeroOutput["memo_hex"] = "6869"
        verifiedZero["outputs"] = listOf(zeroOutput)
        assertTrue(validateSharedSpendReview(verifiedZero))
        assertEquals("utest1q", zeroOutput["address"])
        assertEquals("6869", zeroOutput["memo_hex"])
        assertEquals("text", zeroOutput["memo_kind"])
        for (flag in listOf(null, "false", 0)) {
            val changed = review()
            if (flag == null) changed.remove("fee_above_standard") else changed["fee_above_standard"] = flag
            assertFalse(validateSharedSpendReview(changed))
        }
        assertTrue(validateSharedSpendReview(review().apply { this["fee_above_standard"] = true }))
        for (flag in listOf<Any?>(null, "false", 0, 1, 0.0, emptyList<Boolean>())) {
            val changed = review()
            if (flag == null) changed.remove("change_index_unusual") else changed["change_index_unusual"] = flag
            assertFalse("accepted non-boolean change warning: $flag", validateSharedSpendReview(changed))
        }
        assertFalse(validateSharedSpendReview(review().apply { this["change_index_unusual"] = null }))
        assertTrue(validateSharedSpendReview(review().apply { this["change_index_unusual"] = true }))
        for (source in listOf(null, "otivk", 16, 21)) {
            val changed = review()
            @Suppress("UNCHECKED_CAST")
            val input = ((changed["inputs"] as List<Map<String, Any?>>).single()).toMutableMap()
            if (source == null) input.remove("address_source") else input["address_source"] = source
            changed["inputs"] = listOf(input)
            assertFalse(validateSharedSpendReview(changed))
        }
        for (source in listOf("one_time", "refund")) {
            val input = mapOf("address_source" to source, "pool" to "ironwood", "authorization" to "required")
            assertTrue(validateShieldedInputAddressSource(input))
            assertFalse(validateShieldedInputAddressSource(input + ("pool" to "orchard")))
            assertFalse(validateShieldedInputAddressSource(input + ("authorization" to "preauthorized_dummy")))
        }
        for (field in listOf("inputs", "pool_balances", "required_signatures", "action_counts")) {
            val changed = review()
            @Suppress("UNCHECKED_CAST")
            val item = ((changed[field] as List<Map<String, Any?>>).single()).toMutableMap()
            item["pool"] = "sapling"
            changed[field] = listOf(item)
            assertFalse("accepted Sapling in $field", validateSharedSpendReview(changed))
        }
        for ((field, value) in listOf(
            "pool" to "sapling", "address_kind" to "sapling", "receiver_kind" to "sapling",
        )) {
            val changed = review()
            @Suppress("UNCHECKED_CAST")
            val output = ((changed["outputs"] as List<Map<String, Any?>>).single()).toMutableMap()
            output[field] = value
            changed["outputs"] = listOf(output)
            assertFalse("accepted Sapling $field", validateSharedSpendReview(changed))
        }
    }

    @Test fun linkedTexReviewRequiresSelectedNetworkAndTexAddressPrefix() {
        fun review(network: String, address: String) = mapOf<String, Any?>(
            "network" to network,
            "account_commitment" to List(32) { 1 },
            "expiry_height" to 100,
            "funding_input_zat" to 100_000,
            "shielded_change_zat" to 0,
            "ephemeral_value_zat" to 85_000,
            "funding_fee_zat" to 15_000,
            "recipient_value_zat" to 75_000,
            "payment_fee_zat" to 10_000,
            "total_debit_zat" to 100_000,
            "ephemeral_index" to 0,
            "ephemeral_output_index" to 0,
            "recipient_p2pkh_hash" to List(20) { 4 },
            "recipient_tex_address" to address,
        )
        for (selected in listOf("mainnet", "testnet")) {
            val selectedAddress = (if (selected == "mainnet") "tex1" else "textest1") + "q".repeat(38)
            val other = if (selected == "mainnet") "testnet" else "mainnet"
            val otherAddress = (if (other == "mainnet") "tex1" else "textest1") + "q".repeat(38)

            assertTrue(validateLinkedTexReview(review(selected, selectedAddress), selected))
            assertFalse(validateLinkedTexReview(review(other, otherAddress), selected))
            assertFalse(validateLinkedTexReview(review(selected, otherAddress), selected))
            assertFalse(validateLinkedTexReview(review(selected, selectedAddress.dropLast(1)), selected))
            assertFalse(validateLinkedTexReview(review(selected, selectedAddress.dropLast(1) + "b"), selected))
        }
    }

    @Test fun transparentResponseFramesKeepTheExistingTwelveFrameLimit() {
        assertFalse(sharedResponseFrameCountAllowed(0))
        assertTrue(sharedResponseFrameCountAllowed(1))
        assertTrue(sharedResponseFrameCountAllowed(12))
        assertFalse(sharedResponseFrameCountAllowed(13))
        assertFalse(sharedResponseFrameCountAllowed(32))
        assertTrue(signingRoundResponseFrameCountAllowed(13))
        assertTrue(signingRoundResponseFrameCountAllowed(32))
        assertFalse(signingRoundResponseFrameCountAllowed(33))
    }

    @Test fun unknownCompletedProfileRetiresBeforeProtectedAuthentication() {
        val f = Fixture()
        // A profile getter outside the live ordinary/batch contract must fail closed.
        val invalidNative = object : SharedSpendNative by f.native {
            override fun requestProfile(token: ByteArray) = 0
        }
        val replacement = AndroidSharedSpendCoordinator(
            f.scheduler, invalidNative, f.protected, { f.foreground },
            { f.camera = true; true }, { f.camera = false }, f.events::add,
            { _, _ -> null }, { _, _, _ -> null },
        )
        replacement.start(f.id).getOrThrow()
        assertTrue(replacement.scanFrame(f.handle, byteArrayOf(1)).isFailure)
        assertEquals(0, f.protected.reviews)
        assertEquals(0, f.native.begins)
        assertEquals(0, f.protected.finishes)
        assertFalse(replacement.hasOwner)
    }

}
