package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

/** Native adapter ordering only; the fake does not prove Rust predecessor retention. */
class SigningRoundPreparationBoundaryTest {
    private class Scheduler : VaultScheduler {
        val workers = ArrayDeque<() -> Unit>()
        val mains = ArrayDeque<() -> Unit>()
        private class Timer(val due: Long, val body: () -> Unit) : AutoCloseable {
            var closed = false
            override fun close() { closed = true }
        }
        private val timers = mutableListOf<Timer>()
        private var clock = 100L
        var context = "main"
            private set

        override fun now() = clock
        override fun requireMain() { check(context == "main") }
        override fun worker(body: () -> Unit) { workers.addLast(body) }
        override fun main(body: () -> Unit) { mains.addLast(body) }
        override fun timeout(milliseconds: Long, body: () -> Unit): AutoCloseable =
            Timer(clock + milliseconds, body).also(timers::add)

        fun workerStep() = runIn("worker", workers.removeFirst())
        fun mainStep() = runIn("main", mains.removeFirst())
        fun drain() {
            while (workers.isNotEmpty() || mains.isNotEmpty() || timers.any { !it.closed }) {
                if (workers.isNotEmpty()) workerStep()
                while (mains.isNotEmpty()) mainStep()
                if (workers.isEmpty() && mains.isEmpty()) {
                    timers.filter { !it.closed }.minByOrNull { it.due }?.let {
                        clock = maxOf(clock, it.due)
                        it.close()
                        runIn("main", it.body)
                    }
                }
            }
        }
        private fun runIn(next: String, body: () -> Unit) {
            val before = context
            context = next
            try { body() } finally { context = before }
        }
    }

    private class Fixture {
        val scheduler = Scheduler()
        val packets = RoundNativeFake()
        val protected = RoundProtectedFake(packets)
        val snapshotContexts = mutableListOf<String>()
        val decodeContexts = mutableListOf<String>()
        var foreground = true
        var reviewTransform: (Map<String, Any?>) -> Map<String, Any?> = { it }
        val native = object : SigningRoundNative by packets {
            override fun review(review: ByteArray): ByteArray {
                snapshotContexts.add(scheduler.context)
                return packets.review(review)
            }
        }
        val adapter = AndroidSigningRoundAdapter(
            scheduler, native, protected, { foreground }, { true }, {}, {},
            jsonDecoder = { bytes ->
                val root = packets.decode(bytes)
                if (bytes.single() == 1.toByte()) {
                    decodeContexts.add(scheduler.context)
                    reviewTransform(root)
                } else root
            },
        )
        val id = "ab".repeat(32)

        fun scan(): String {
            val alias = adapter.start(id).getOrThrow().handle
            assertTrue(adapter.scanFrame(alias, byteArrayOf(1)).getOrThrow().complete)
            assertTrue(adapter.cameraStopped(alias))
            return alias
        }

        fun response(): Map<String, Any?> {
            var review: Result<Map<String, Any?>>? = null
            adapter.acknowledgeHidden(id, scan()) { review = it }
            scheduler.drain()
            val ready = checkNotNull(review).getOrThrow()
            var response: Result<Map<String, Any?>>? = null
            adapter.finish(id, ready["reviewId"] as String, ready["binding"] as String) { response = it }
            scheduler.drain()
            return checkNotNull(response).getOrThrow()
        }

        fun replacement(): String {
            packets.beginState = 4
            packets.outcome = 3
            packets.nativeId = "99".repeat(32)
            packets.scan.fill(10)
            packets.review.fill(12)
            packets.terminal = ByteArray(32) { 9 }
            return scan()
        }

        fun assertNoAdditionalAuthority() {
            assertEquals("Only the predecessor was approved", 1, packets.approvals)
            assertEquals("Only the predecessor read protected storage", 1, protected.reads)
        }
    }

    @Test fun reviewSnapshotIsCopiedOnWorkerBeforeMainAdoption() {
        val f = Fixture()
        var delivered = false
        f.adapter.acknowledgeHidden(f.id, f.scan()) { delivered = true }

        f.scheduler.workerStep()

        assertFalse(delivered)
        assertEquals("The bounded native snapshot must be read before the main continuation",
            listOf("worker"), f.snapshotContexts)
        assertEquals(0, f.packets.approvals)
        assertEquals(0, f.protected.reads)
    }

    @Test fun reviewJsonIsDecodedOnWorkerBeforeMainAdoption() {
        val f = Fixture()
        var delivered = false
        f.adapter.acknowledgeHidden(f.id, f.scan()) { delivered = true }

        f.scheduler.workerStep()

        assertFalse(delivered)
        assertEquals("JSON decode must complete before the main continuation can adopt",
            listOf("worker"), f.decodeContexts)
        assertEquals(0, f.packets.approvals)
        assertEquals(0, f.protected.reads)
    }

    @Test fun reviewConstructionFailurePreservesOriginalOwnerAndExactResponse() {
        val f = Fixture()
        f.response()
        val oldNativeId = f.packets.nativeId
        val oldPair = f.packets.pair.copyOf()
        val allocationFailure = OutOfMemoryError("synthetic review construction allocation")
        var constructionReads = 0
        // The first access is validation; the second constructs the local Review.
        // Throw at that consumer allocation boundary, after bounded decode succeeds.
        f.reviewTransform = { root ->
            object : Map<String, Any?> by root {
                override fun get(key: String): Any? {
                    if (key == "round_index" && ++constructionReads == 2) throw allocationFailure
                    return root[key]
                }
            }
        }
        var result: Result<Map<String, Any?>>? = null
        f.adapter.acknowledgeHidden(f.id, f.replacement()) { result = it }
        f.scheduler.drain()

        assertSame("The injected failure must reach local Review construction",
            allocationFailure, checkNotNull(result).exceptionOrNull())
        f.assertNoAdditionalAuthority()
        assertTrue("Precommit construction failure must not rotate the caller's opaque owner",
            f.adapter.owns(f.id))
        // Restore the fake's producer metadata to inspect the retained native object.
        // This is deliberately not evidence that a real Rust predecessor survived.
        f.packets.nativeId = oldNativeId
        f.reviewTransform = { it }
        val redisplayed = f.adapter.redisplay(f.id)
        assertTrue("The original response must remain redisplayable", redisplayed.isSuccess)
        val last = f.packets.redisplayArguments.last()
        assertArrayEquals(oldPair.copyOfRange(0, 32), last.first)
        assertArrayEquals(oldPair.copyOfRange(32, 64), last.second)
        assertEquals(0, f.packets.terminals)
        assertFalse(f.adapter.hasCleanupFault)
    }

    @Test fun originalScanCancellationClosesCommittedReplacementAfterUndeliveredReply() {
        val f = Fixture()
        f.response()
        val alias = f.replacement()
        var reply: Map<String, Any?>? = null
        f.adapter.acknowledgeHidden(f.id, alias) { reply = it.getOrThrow() }
        f.scheduler.drain()
        val replacementOwner = checkNotNull(reply)["ownerId"] as String
        assertNotEquals(f.id, replacementOwner)
        assertTrue(f.adapter.owns(replacementOwner))
        // The reply is held here, before MethodChannel/Dart acceptance. The caller
        // can only clean up using the original owner and exact scan alias.
        var cancellation: Result<Boolean>? = null
        f.adapter.cancelScan(f.id, alias) { cancellation = it }
        f.scheduler.drain()

        f.assertNoAdditionalAuthority()
        assertFalse("An undelivered replacement must not be orphaned behind a new owner ID",
            f.adapter.hasOwner)
        assertNotNull(cancellation)
        assertTrue(checkNotNull(cancellation).isSuccess)
        assertEquals(1, f.packets.terminals)
        assertArrayEquals(f.packets.terminal, f.packets.cancelledRounds.single())
        assertFalse(f.adapter.hasCleanupFault)
    }

    @Test fun boundedDecodeRejectionAlreadyPreservesLocalOwnerAndResponse() {
        val f = Fixture()
        f.response()
        val oldNativeId = f.packets.nativeId
        val oldPair = f.packets.pair.copyOf()
        f.reviewTransform = { throw VaultFailure(VaultFailureCode.NATIVE) }
        var result: Result<Map<String, Any?>>? = null
        f.adapter.acknowledgeHidden(f.id, f.replacement()) { result = it }
        f.scheduler.drain()

        assertEquals(VaultFailureCode.NATIVE,
            (checkNotNull(result).exceptionOrNull() as VaultFailure).code)
        assertTrue(f.adapter.owns(f.id))
        assertArrayEquals(f.packets.scan, f.packets.cancelledScans.single())
        f.assertNoAdditionalAuthority()
        f.packets.nativeId = oldNativeId
        f.reviewTransform = { it }
        assertTrue(f.adapter.redisplay(f.id).isSuccess)
        val last = f.packets.redisplayArguments.last()
        assertArrayEquals(oldPair.copyOfRange(0, 32), last.first)
        assertArrayEquals(oldPair.copyOfRange(32, 64), last.second)
        assertEquals(0, f.packets.terminals)
    }

    @Test fun backgroundBeforeHiddenWorkerReturnsCannotPublishReplacement() {
        val f = Fixture()
        f.response()
        var result: Result<Map<String, Any?>>? = null
        f.adapter.acknowledgeHidden(f.id, f.replacement()) { result = it }
        f.foreground = false
        f.adapter.interrupt()
        f.scheduler.drain()

        assertTrue(checkNotNull(result).isFailure)
        assertFalse(f.adapter.hasOwner)
        f.assertNoAdditionalAuthority()
        assertFalse(f.adapter.hasCleanupFault)
    }

    @Test fun staleScanCannotCancelAnUnrelatedReplacementIntake() {
        val f = Fixture()
        f.response()
        val oldAlias = f.scan()
        f.adapter.cancelScan(f.id, oldAlias) {}
        f.scheduler.drain()
        val currentAlias = f.scan()
        var cancelled: Boolean? = null
        f.adapter.cancelScan(f.id, oldAlias) { cancelled = it.getOrThrow() }
        f.scheduler.drain()

        assertEquals(false, cancelled)
        assertTrue(f.adapter.ownsStage(f.id, currentAlias))
        f.assertNoAdditionalAuthority()
    }
}
