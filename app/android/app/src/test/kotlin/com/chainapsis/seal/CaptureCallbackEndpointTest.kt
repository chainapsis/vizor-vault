package com.chainapsis.seal

import androidx.camera.core.ImageProxy
import java.lang.reflect.Proxy
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.*
import org.junit.Test

class CaptureCallbackEndpointTest {
    private val source = ScanCaptureSource(
        rootGeneration = 1,
        id = "1".repeat(64),
        handle = "2".repeat(64),
        generation = 3,
        admission = CameraAdmission(4, 5, "2".repeat(64), 6, CameraPurpose.UNIFIED),
    )

    @Test fun normalDispatchClosesImageAndMainChildKeepsTheRecordInDebt() {
        val record = record()
        val manager = manager()
        val lease = manager.acquire()!!
        val delivered = CountDownLatch(1)
        var mainDebt: ScanCaptureRecord.Debt? = null
        val actor = object : CaptureFrameActor {
            override fun onFrame(image: ImageProxy, workerDebt: ScanCaptureRecord.Debt) {
                assertTrue(workerDebt.canRun)
                mainDebt = workerDebt.child(ScanCaptureDebt.MAIN)
                delivered.countDown()
            }
        }
        val endpoint = CaptureCallbackEndpoint(6, record.consumerEpoch, record, actor, lease)
        val image = TestImage()

        endpoint.execute { endpoint.analyze(image.proxy) }

        assertTrue(delivered.await(3, TimeUnit.SECONDS))
        eventually { image.closed.get() == 1 }
        val fenced = AtomicBoolean()
        record.fence { fenced.set(true) }
        assertFalse(fenced.get())
        mainDebt!!.close()
        assertTrue(fenced.get())
        endpoint.retire()
        eventually { !manager.hasWorker }
    }

    @Test fun fencedQueuedDispatchRunsOpaqueCommandCloseOnly() {
        val record = record()
        val manager = manager()
        val actor = CountingActor()
        val endpoint = CaptureCallbackEndpoint(
            6,
            record.consumerEpoch,
            record,
            actor,
            manager.acquire()!!,
        )
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        endpoint.execute { entered.countDown(); release.await() }
        assertTrue(entered.await(3, TimeUnit.SECONDS))
        val image = TestImage()
        endpoint.execute { endpoint.analyze(image.proxy) }
        val fenced = AtomicBoolean()
        record.fence { fenced.set(true) }
        assertFalse(fenced.get())

        release.countDown()

        eventually { image.closed.get() == 1 }
        eventually { fenced.get() }
        val selected = record.selectRequest(
            source,
            "3".repeat(64),
            1,
            2,
            AndroidQrLifetime.Untimed,
        )
        assertFalse(endpoint.rebindConsumerEpoch(2, 3))
        assertTrue(endpoint.rebindConsumerEpoch(1, selected.consumerEpoch))
        val pausedImage = TestImage()
        endpoint.execute { endpoint.analyze(pausedImage.proxy) }
        assertEquals(1, pausedImage.closed.get())
        assertEquals(0, actor.calls.get())
        assertTrue(record.acknowledgeSelection(source, selected.handle))
        val selectedImage = TestImage()
        endpoint.execute { endpoint.analyze(selectedImage.proxy) }
        eventually { actor.calls.get() == 1 && selectedImage.closed.get() == 1 }
        assertEquals(1, manager.workerCreations)
        endpoint.retire()
        eventually { !manager.hasWorker }
    }

    @Test fun retirementClearsActorAndLateDispatchRunsOnCallerWithoutAWorker() {
        val record = record()
        val manager = manager()
        val actor = CountingActor()
        val endpoint = CaptureCallbackEndpoint(6, record.consumerEpoch, record, actor, manager.acquire()!!)
        endpoint.retire()
        eventually { !manager.hasWorker }
        val caller = Thread.currentThread()
        val image = TestImage()
        var commandThread: Thread? = null

        endpoint.execute { commandThread = Thread.currentThread(); endpoint.analyze(image.proxy) }

        assertSame(caller, commandThread)
        assertEquals(1, image.closed.get())
        assertEquals(0, actor.calls.get())
        assertEquals(1, manager.workerCreations)
    }

    @Test fun queueOverflowFaultsTheRecordAndRunsRejectedImageCloseOnly() {
        val record = record()
        val manager = manager()
        val actor = CountingActor()
        val endpoint = CaptureCallbackEndpoint(6, record.consumerEpoch, record, actor, manager.acquire()!!)
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        endpoint.execute { entered.countDown(); release.await() }
        assertTrue(entered.await(3, TimeUnit.SECONDS))
        endpoint.execute { }
        endpoint.execute { }
        val rejected = TestImage()

        endpoint.execute { endpoint.analyze(rejected.proxy) }

        assertEquals(1, rejected.closed.get())
        assertEquals(0, actor.calls.get())
        assertTrue(record.hasCleanupFault)
        assertTrue(manager.hasAdmissionFault)
        release.countDown()
        eventually { !manager.hasWorker }
    }

    @Test fun actorFailureStillClosesImageAndFaultsCleanup() {
        val record = record()
        val manager = manager()
        val delivered = CountDownLatch(1)
        val actor = object : CaptureFrameActor {
            override fun onFrame(image: ImageProxy, workerDebt: ScanCaptureRecord.Debt) {
                delivered.countDown()
                error("decode failed")
            }
        }
        val endpoint = CaptureCallbackEndpoint(
            6,
            record.consumerEpoch,
            record,
            actor,
            manager.acquire()!!,
        )
        val image = TestImage()

        endpoint.execute { endpoint.analyze(image.proxy) }

        assertTrue(delivered.await(3, TimeUnit.SECONDS))
        eventually { image.closed.get() == 1 }
        assertTrue(record.hasCleanupFault)
        assertTrue(manager.hasAdmissionFault)
        eventually { !manager.hasWorker }
    }

    @Test fun closeOnlyFailureIsVisibleAndPermanentlyBlocksManagerReuse() {
        val record = record()
        val manager = manager()
        val endpoint = CaptureCallbackEndpoint(6, record.consumerEpoch, record, CountingActor(), manager.acquire()!!)
        endpoint.retire()
        eventually { !manager.hasWorker }

        val failure = assertThrows(IllegalStateException::class.java) {
            endpoint.execute { error("late CameraX failure") }
        }

        assertEquals("late CameraX failure", failure.message)
        assertTrue(manager.hasAdmissionFault)
        assertNull(manager.acquire())
    }

    @Test fun retiringWorkerAllowsOneWeakWaiterAndNoReplacementUntilTermination() {
        val manager = manager()
        val record = record()
        val endpoint = CaptureCallbackEndpoint(
            6,
            record.consumerEpoch,
            record,
            CountingActor(),
            manager.acquire()!!,
        )
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        endpoint.execute { entered.countDown(); release.await() }
        assertTrue(entered.await(3, TimeUnit.SECONDS))
        endpoint.retire()
        val available = CountDownLatch(1)
        val waiter = CaptureWorkerWaiter { available.countDown() }

        assertNull(manager.acquire(waiter))
        assertNull(manager.acquire(CaptureWorkerWaiter { fail("second waiter replaced the first") }))
        assertEquals(1, manager.workerCreations)
        release.countDown()
        assertTrue(available.await(3, TimeUnit.SECONDS))
        eventually { !manager.hasWorker }

        val replacement = manager.acquire()
        assertNotNull(replacement)
        assertEquals(2, manager.workerCreations)
        replacement!!.retire()
        eventually { !manager.hasWorker }
    }

    private fun record() = ScanCaptureRecord(source, object : ScanCaptureResources {
        override fun stop(record: ScanCaptureRecord) = Unit
        override fun releasePresentation(record: ScanCaptureRecord) = Unit
    })

    private fun manager() = CallbackDispatchManager(
        waiterExecutor = Executor { it.run() },
        threadFactory = { runnable ->
            Thread(runnable, "capture-callback-test").apply { isDaemon = true }
        },
    )

    private class CountingActor : CaptureFrameActor {
        val calls = AtomicInteger()
        override fun onFrame(image: ImageProxy, workerDebt: ScanCaptureRecord.Debt) {
            calls.incrementAndGet()
        }
    }

    private class TestImage {
        val closed = AtomicInteger()
        val proxy: ImageProxy = Proxy.newProxyInstance(
            ImageProxy::class.java.classLoader,
            arrayOf(ImageProxy::class.java),
        ) { instance, method, args ->
            when (method.name) {
                "close" -> { closed.incrementAndGet(); null }
                "equals" -> instance === args?.firstOrNull()
                "hashCode" -> System.identityHashCode(instance)
                "toString" -> "TestImageProxy"
                else -> when (method.returnType) {
                    java.lang.Boolean.TYPE -> false
                    java.lang.Integer.TYPE -> 0
                    java.lang.Long.TYPE -> 0L
                    java.lang.Float.TYPE -> 0F
                    java.lang.Double.TYPE -> 0.0
                    else -> null
                }
            }
        } as ImageProxy
    }

    private fun eventually(predicate: () -> Boolean) {
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(3)
        while (!predicate()) {
            if (System.nanoTime() >= deadline) fail("Condition did not become true")
            Thread.yield()
        }
    }
}
