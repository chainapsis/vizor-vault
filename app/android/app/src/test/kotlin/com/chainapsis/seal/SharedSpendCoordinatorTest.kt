package com.chainapsis.seal

import org.junit.Assert.*
import org.junit.Test
import java.nio.ByteBuffer

private class SharedSpendScheduler : VaultScheduler {
    class Timer(private val body: () -> Unit) : AutoCloseable {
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
    override fun timeout(milliseconds: Long, body: () -> Unit) = Timer(body).also(timers::add)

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
    var begins = 0
    var aborts = 0
    var cancels = 0
    var render: ByteArray = ByteBuffer.allocate(5).putInt(0).put(1).array()
    var phase = 1
    override fun beginScan() = scanPacket(0, handle, 0, 0)
    override fun scanFrame(handle: ByteArray, fragment: ByteArray): ByteArray {
        onScan()
        if (throwOnFrame) throw IllegalStateException("synthetic scan failure")
        if (malformedFrame) return byteArrayOf(1, 2, 3)
        framePacket?.let { return it.copyOf() }
        return if (completeFrame) scanPacket(0, this.handle, 0, 0).also { phase = 2 }
        else scanPacket(4, this.handle, 2, 5)
    }
    override fun cameraStopped(handle: ByteArray): Int { cameraStops++; phase = 3; return 0 }
    override fun phase(token: ByteArray): ByteArray = ByteBuffer.allocate(12)
        .putInt(0).putInt(phase).putInt(42_000).array()
    override fun begin(binding: ByteArray): ByteArray {
        begins++
        phase = 6
        return ByteBuffer.allocate(36).putInt(0).put(lease).array()
    }
    override fun status(lease: ByteArray) = 0
    override fun abort(lease: ByteArray): Int { aborts++; return 0 }
    override fun cancelHandle(handle: ByteArray): Int { cancels++; return 0 }
    override fun render(lease: ByteArray, response: ByteArray) = render.copyOf().also { phase = 8 }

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
    var delayFinish = false
    var delayCancel = false
    private var finishCompletion: ((Result<ByteArray>) -> Unit)? = null
    private var cancelCompletion: ((Result<Unit>) -> Unit)? = null
    private var lastCancelCompletion: ((Result<Unit>) -> Unit)? = null
    override fun review(handle: ByteArray, deadline: Long, completion: (Result<ByteArray>) -> Unit) {
        reviews++
        handle.fill(0)
        onReview()
        completion(reviewResult)
    }
    override fun finish(lease: ByteArray, deadline: Long, completion: (Result<ByteArray>) -> Unit) {
        finishes++
        lease.fill(0)
        if (delayFinish) finishCompletion = completion else completion(finishResult)
    }
    override fun cancel(completion: ((Result<Unit>) -> Unit)?) {
        cancels++
        lastCancelCompletion = completion
        if (delayCancel) cancelCompletion = completion else completion?.invoke(Result.success(Unit))
    }
    fun completeFinish() { finishCompletion!!.also { finishCompletion = null }.invoke(finishResult) }
    fun completeCancel() { cancelCompletion!!.also { cancelCompletion = null }.invoke(Result.success(Unit)) }
    fun replayLastCancel() { lastCancelCompletion!!.invoke(Result.success(Unit)) }

    companion object {
        val binding = listOf("01", "11", "22", "44", "33", "55", "66")
            .flatMap { value -> List(32) { value.toInt(16).toByte() } }.toByteArray()

    }
}

class SharedSpendCoordinatorTest {
    private class Fixture {
        val scheduler = SharedSpendScheduler()
        val native = SharedSpendNativeFake()
        val protected = SharedSpendProtectedFake()
        val events = mutableListOf<Map<String, Any?>>()
        var foreground = true
        var camera = false
        val coordinator = AndroidSharedSpendCoordinator(
            scheduler, native, protected, { foreground },
            { camera = true; true }, { camera = false }, events::add,
            { bytes ->
                SharedSpendBinding.parse(bytes)?.let { binding ->
                    SharedSpendReview(binding, mapOf(
                        "request_id" to "11".repeat(32),
                        "request_digest" to "22".repeat(32),
                    ))
                }
            },
            { listOf(SharedSpendFrame(0, 1, 21, "1" + "0".repeat(440))) },
        )
        init { protected.onReview = { native.phase = 5 } }
        val id = "ab".repeat(32)
        val handle get() = native.handle.joinToString("") { "%02x".format(it) }
    }

    @Test fun protectedReviewStartsOnlyAfterPhysicalCaptureStopAcknowledgement() {
        val f = Fixture()
        assertEquals(f.handle, f.coordinator.start(f.id).getOrThrow().first)
        assertTrue(f.camera)
        assertTrue(f.coordinator.allowsCamera(f.handle))
        assertFalse(f.coordinator.allowsTerminalResponse(f.handle))
        assertTrue(f.coordinator.scanFrame(f.handle, "ur:bytes/test".encodeToByteArray()).getOrThrow().complete)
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
        assertEquals(42_000, (f.events.last()["result"] as Map<*, *>)["remainingMs"])
        assertTrue(f.coordinator.acknowledgeCaptureHidden(f.id))
        assertEquals(1, f.protected.reviews)
        assertFalse(f.camera)
        assertEquals("review", f.events.last()["phase"])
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
                outcome = f.coordinator.scanFrame(f.handle, "ur:bytes/test".encodeToByteArray())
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

    @Test fun canonicalResourceLimitRetiresExactOwnerWithoutProtectedAccessAndAllowsFreshOwner() {
        val f = Fixture()
        f.native.framePacket = SharedSpendNativeFake.scanPacket(13, ByteArray(32), 0, 0)
        f.coordinator.start(f.id).getOrThrow()
        var outcome: Result<SharedSpendScanProgress>? = null

        f.scheduler.workerCall {
            outcome = f.coordinator.scanFrame(f.handle, "ur:bytes/test".encodeToByteArray())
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

}
