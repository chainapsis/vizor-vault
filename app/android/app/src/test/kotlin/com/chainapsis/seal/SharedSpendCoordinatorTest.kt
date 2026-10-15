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
    override fun now() = clock
    override fun requireMain() = Unit
    override fun worker(body: () -> Unit) = body()
    override fun main(body: () -> Unit) = body()
    override fun timeout(milliseconds: Long, body: () -> Unit) = Timer(body).also(timers::add)
}

private class SharedSpendNativeFake : SharedSpendNative {
    val handle = ByteArray(32) { 1 }
    val lease = ByteArray(32) { 2 }
    var completeFrame = true
    var cameraStops = 0
    var begins = 0
    var aborts = 0
    var cancels = 0
    var render: ByteArray = ByteBuffer.allocate(5).putInt(0).put(1).array()
    var phase = 1
    override fun beginScan() = scanPacket(0, handle, 0, 0)
    override fun scanFrame(handle: ByteArray, fragment: ByteArray): ByteArray =
        if (completeFrame) scanPacket(0, this.handle, 0, 0).also { phase = 2 }
        else scanPacket(4, this.handle, 2, 5)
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
        if (delayCancel) cancelCompletion = completion else completion?.invoke(Result.success(Unit))
    }
    fun completeFinish() { finishCompletion!!.also { finishCompletion = null }.invoke(finishResult) }
    fun completeCancel() { cancelCompletion!!.also { cancelCompletion = null }.invoke(Result.success(Unit)) }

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
        assertTrue(f.coordinator.scanFrame(f.handle, "ur:bytes/test".encodeToByteArray()).getOrThrow().complete)
        assertEquals(0, f.protected.reviews)
        assertTrue(f.coordinator.awaitingCaptureStop(f.handle))
        assertTrue(f.coordinator.cameraStopped(f.handle))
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
