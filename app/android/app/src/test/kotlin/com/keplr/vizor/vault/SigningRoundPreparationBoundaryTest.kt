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
        fun lastMainStep() = runIn("main", mains.removeLast())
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
        var descriptorTransform: (ByteArray) -> ByteArray = { it }
        var snapshotTransform: (ByteArray) -> ByteArray = { it }
        var invalidAbortAfterScanCancel = false
        var scanCancelled = false
        var abortCalls = 0
        val native = object : SigningRoundNative by packets {
            override fun prepareHidden(hidden: ByteArray) = descriptorTransform(packets.prepareHidden(hidden))
            override fun preparedReview(candidate: ByteArray): ByteArray {
                snapshotContexts.add(scheduler.context)
                return snapshotTransform(packets.preparedReview(candidate))
            }
            override fun cancel(scan: ByteArray): Int = packets.cancel(scan).also {
                if (it == 0) scanCancelled = true
            }
            override fun abortPrepared(candidate: ByteArray): ByteArray {
                abortCalls++
                return if (invalidAbortAfterScanCancel && scanCancelled)
                    java.nio.ByteBuffer.allocate(8).putInt(2).array()
                else packets.abortPrepared(candidate)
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
                    if (key == "member_count" && ++constructionReads == 2) throw allocationFailure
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
        var cancellation: Result<SigningScanCancelOutcome>? = null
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
        assertArrayEquals(f.packets.candidate, f.packets.abortedCandidates.single())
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
        f.adapter.cancelScan(f.id, oldAlias) { cancelled = it.getOrThrow().retained }
        f.scheduler.drain()

        assertEquals(false, cancelled)
        assertTrue(f.adapter.ownsStage(f.id, currentAlias))
        f.assertNoAdditionalAuthority()
    }

    @Test fun lostCommitReplyQueriesTheExactReceiptWithoutRepeatingCommit() {
        val f = Fixture(); f.response()
        f.packets.loseCommitReply = true
        var result: Result<Map<String, Any?>>? = null
        f.adapter.acknowledgeHidden(f.id, f.replacement()) { result = it }
        f.scheduler.drain()
        val owner = checkNotNull(result).getOrThrow()["ownerId"] as String
        assertTrue(f.adapter.owns(owner))
        assertEquals(2, f.packets.commits) // Predecessor plus exactly one replacement.
        assertEquals(1, f.packets.stateQueries)
        assertEquals(0, f.packets.aborts)
        f.assertNoAdditionalAuthority()
    }

    @Test fun unprovableCommitReceiptAbortsInsteadOfAdvertisingPredecessorRollback() {
        val f = Fixture(); f.response()
        f.packets.commitPacketOverride = byteArrayOf(0)
        f.packets.statePacketOverride = byteArrayOf(0)
        var result: Result<Map<String, Any?>>? = null
        f.adapter.acknowledgeHidden(f.id, f.replacement()) { result = it }
        f.scheduler.drain()
        assertTrue(checkNotNull(result).isFailure)
        assertFalse(f.adapter.hasOwner)
        assertFalse(f.adapter.redisplay(f.id).isSuccess)
        assertEquals(2, f.packets.commits)
        assertEquals(1, f.packets.stateQueries)
        assertArrayEquals(f.packets.candidate, f.packets.abortedCandidates.single())
        f.assertNoAdditionalAuthority()
    }

    @Test fun malformedAbortReceiptLatchesCleanupFaultAndBlocksAnotherOwner() {
        val f = Fixture(); f.response()
        f.reviewTransform = { throw VaultFailure(VaultFailureCode.NATIVE) }
        f.packets.abortPacketOverride = java.nio.ByteBuffer.allocate(8).putInt(0).putInt(2).array()
        var result: Result<Map<String, Any?>>? = null
        f.adapter.acknowledgeHidden(f.id, f.replacement()) { result = it }
        f.scheduler.drain()
        assertEquals(VaultFailureCode.STORAGE,
            (checkNotNull(result).exceptionOrNull() as VaultFailure).code)
        assertTrue(f.adapter.hasCleanupFault)
        assertTrue(f.adapter.start("cd".repeat(32)).isFailure)
        f.assertNoAdditionalAuthority()
    }

    @Test fun invalidDescriptorLengthAbortsTheKnownCandidateBeforeAnyCommit() {
        val f = Fixture(); f.response()
        f.descriptorTransform = { packet ->
            java.nio.ByteBuffer.wrap(packet).putInt(136, ResponseLimits.maximumReviewBytes + 1)
            packet
        }
        var result: Result<Map<String, Any?>>? = null
        f.adapter.acknowledgeHidden(f.id, f.replacement()) { result = it }
        f.scheduler.drain()
        assertTrue(checkNotNull(result).isFailure)
        assertTrue(f.adapter.owns(f.id))
        assertEquals(1, f.packets.commits)
        assertArrayEquals(f.packets.candidate, f.packets.abortedCandidates.single())
        assertTrue(f.packets.hiddenPacket!!.all { it == 0.toByte() })
        f.assertNoAdditionalAuthority()
    }

    @Test fun changedSnapshotBindingAbortsBeforeCommitAndDoesNotRotateScope() {
        val f = Fixture(); f.response()
        f.snapshotTransform = { packet -> packet[36] = (packet[36].toInt() xor 1).toByte(); packet }
        var result: Result<Map<String, Any?>>? = null
        f.adapter.acknowledgeHidden(f.id, f.replacement()) { result = it }
        f.scheduler.drain()
        assertTrue(checkNotNull(result).isFailure)
        assertTrue(f.adapter.owns(f.id))
        assertEquals(1, f.packets.commits)
        assertArrayEquals(f.packets.candidate, f.packets.abortedCandidates.single())
        f.assertNoAdditionalAuthority()
    }

    @Test fun lockBetweenCommitAndAdoptionCannotPublishOrReviveEitherOwner() {
        val f = Fixture(); f.response()
        f.packets.commitDelay = { f.foreground = false; f.adapter.interrupt() }
        var result: Result<Map<String, Any?>>? = null
        f.adapter.acknowledgeHidden(f.id, f.replacement()) { result = it }
        f.scheduler.drain()
        assertTrue(checkNotNull(result).isFailure)
        assertFalse(f.adapter.hasOwner)
        assertEquals(2, f.packets.commits)
        f.assertNoAdditionalAuthority()
    }

    @Test fun transientCoverDefersPreparedCommitUntilForegroundReturns() {
        val f = Fixture(); f.response()
        f.packets.reviewDelay = { f.foreground = false }
        var result: Result<Map<String, Any?>>? = null
        f.adapter.acknowledgeHidden(f.id, f.replacement()) { result = it }
        f.scheduler.drain()
        assertNull(result); assertTrue(f.adapter.owns(f.id)); assertEquals(1, f.packets.commits)
        assertTrue(f.adapter.start(f.id).isFailure)
        f.foreground = true
        f.adapter.restoreKeepAwake(); f.scheduler.drain()
        val owner = checkNotNull(result).getOrThrow()["ownerId"] as String
        assertTrue(f.adapter.owns(owner)); assertNotEquals(f.id, owner)
        assertEquals(2, f.packets.commits)
        f.assertNoAdditionalAuthority()
    }

    @Test fun transientCoverAfterCommitDefersOnlyAdoptionWithoutRepeatingCommit() {
        val f = Fixture(); f.response()
        f.packets.commitDelay = { f.foreground = false }
        var result: Result<Map<String, Any?>>? = null
        f.adapter.acknowledgeHidden(f.id, f.replacement()) { result = it }
        f.scheduler.drain()
        assertNull(result); assertTrue(f.adapter.owns(f.id)); assertEquals(2, f.packets.commits)
        assertTrue(f.adapter.redisplay(f.id).isFailure)
        f.foreground = true
        f.adapter.restoreKeepAwake(); f.scheduler.drain()
        assertTrue(checkNotNull(result).isSuccess)
        assertEquals(2, f.packets.commits); assertEquals(0, f.packets.stateQueries)
        f.assertNoAdditionalAuthority()
    }

    @Test fun cancellingCoveredPreparedWorkSettlesItsReplyAndKeepsEligiblePredecessor() {
        val f = Fixture(); f.response()
        f.packets.reviewDelay = { f.foreground = false }
        var result: Result<Map<String, Any?>>? = null
        val alias = f.replacement()
        f.adapter.acknowledgeHidden(f.id, alias) { result = it }
        f.scheduler.drain(); assertNull(result)
        var retained: Boolean? = null
        f.adapter.cancelScan(f.id, alias) { retained = it.getOrThrow().retained }
        f.scheduler.drain()
        assertEquals(true, retained); assertTrue(checkNotNull(result).isFailure)
        assertTrue(f.adapter.owns(f.id)); assertEquals(1, f.packets.commits)
        f.foreground = true
        f.adapter.restoreKeepAwake(); f.scheduler.drain()
        assertEquals(1, f.packets.commits)
        f.assertNoAdditionalAuthority()
    }

    @Test fun cancellingCoveredCommittedWorkCannotAdvertisePredecessorRollback() {
        val f = Fixture(); f.response()
        f.packets.commitDelay = { f.foreground = false }
        var result: Result<Map<String, Any?>>? = null
        val alias = f.replacement()
        f.adapter.acknowledgeHidden(f.id, alias) { result = it }
        f.scheduler.drain(); assertNull(result)
        f.adapter.cancelScan(f.id, alias) { assertTrue(it.isSuccess) }
        f.scheduler.drain()
        assertTrue(checkNotNull(result).isFailure); assertFalse(f.adapter.hasOwner)
        assertArrayEquals(f.packets.candidate, f.packets.abortedCandidates.single())
        f.foreground = true
        f.adapter.restoreKeepAwake(); f.scheduler.drain()
        assertFalse(f.adapter.hasOwner); assertEquals(2, f.packets.commits)
        f.assertNoAdditionalAuthority()
    }

    @Test fun backgroundDrainsCoveredPreparedPayloadAndItsPendingReply() {
        val f = Fixture(); f.response()
        f.packets.reviewDelay = { f.foreground = false }
        var result: Result<Map<String, Any?>>? = null
        f.adapter.acknowledgeHidden(f.id, f.replacement()) { result = it }
        f.scheduler.drain(); assertNull(result)
        f.adapter.interrupt(); f.scheduler.drain()
        assertTrue(checkNotNull(result).isFailure); assertFalse(f.adapter.hasOwner)
        f.foreground = true
        f.adapter.restoreKeepAwake(); f.scheduler.drain()
        assertFalse(f.adapter.hasOwner); assertEquals(1, f.packets.commits)
        f.assertNoAdditionalAuthority()
    }

    @Test fun replacedStorageOwnerBeforeCommitRetiresOldOwnerAndCandidate() {
        val f = Fixture(); f.response()
        var ownerCurrent = true
        f.packets.reviewDelay = { ownerCurrent = false }
        var result: Result<Map<String, Any?>>? = null
        f.adapter.acknowledgeHidden(f.id, f.replacement(), { ownerCurrent }) { result = it }
        f.scheduler.drain()
        assertTrue(checkNotNull(result).isFailure); assertFalse(f.adapter.hasOwner)
        assertEquals(1, f.packets.commits)
        f.assertNoAdditionalAuthority()
    }

    @Test fun replacedStorageOwnerAfterCommitNeverPublishesLateReview() {
        val f = Fixture(); f.response()
        var ownerCurrent = true
        f.packets.commitDelay = { ownerCurrent = false }
        var result: Result<Map<String, Any?>>? = null
        f.adapter.acknowledgeHidden(f.id, f.replacement(), { ownerCurrent }) { result = it }
        f.scheduler.drain()
        assertTrue(checkNotNull(result).isFailure); assertFalse(f.adapter.hasOwner)
        assertEquals(2, f.packets.commits)
        f.assertNoAdditionalAuthority()
    }

    @Test fun canonicalCommitFailureCannotBecomeAdoptionThroughAContradictoryReceipt() {
        val f = Fixture(); f.response()
        f.packets.commitPacketOverride = java.nio.ByteBuffer.allocate(104).putInt(8).array()
        var result: Result<Map<String, Any?>>? = null
        f.adapter.acknowledgeHidden(f.id, f.replacement()) { result = it }
        f.scheduler.drain()
        assertTrue(checkNotNull(result).isFailure); assertFalse(f.adapter.hasOwner)
        assertEquals(1, f.packets.stateQueries)
        assertArrayEquals(f.packets.candidate, f.packets.abortedCandidates.single())
        f.assertNoAdditionalAuthority()
    }

    @Test fun repeatedCoveredCommitCancellationJoinsOneExactCleanup() {
        val f = Fixture(); f.response()
        f.packets.commitDelay = { f.foreground = false }
        var hidden: Result<Map<String, Any?>>? = null
        val alias = f.replacement()
        f.adapter.acknowledgeHidden(f.id, alias) { hidden = it }
        f.scheduler.drain(); assertNull(hidden)
        f.packets.abortPendingReplies = 1
        val cancellations = mutableListOf<Result<SigningScanCancelOutcome>>()
        repeat(2) { f.adapter.cancelScan(f.id, alias) { cancellations.add(it) } }
        f.scheduler.drain()
        assertEquals(2, cancellations.size); assertTrue(cancellations.all { it.isSuccess })
        assertTrue(checkNotNull(hidden).isFailure); assertFalse(f.adapter.hasOwner)
        assertEquals(2, f.packets.aborts) // One pending reply and one settled reply.
        f.packets.abortedCandidates.forEach { assertArrayEquals(f.packets.candidate, it) }
        assertEquals(1, f.packets.terminals)
        assertFalse(f.adapter.hasCleanupFault)
        f.assertNoAdditionalAuthority()
    }

    @Test fun queuedTerminationSettlesAfterRejectedPreparationAndRetiresThePredecessor() {
        for (candidateKnown in listOf(false, true)) {
            val f = Fixture(); f.response()
            val oldTerminal = f.packets.terminal.copyOf()
            val alias = f.replacement()
            if (candidateKnown) f.reviewTransform = { throw VaultFailure(VaultFailureCode.NATIVE) }
            else f.packets.hiddenStatus = 8
            var hidden: Result<Map<String, Any?>>? = null
            var terminal: Result<Boolean>? = null
            f.adapter.acknowledgeHidden(f.id, alias) { hidden = it }
            f.adapter.terminate(f.id) { terminal = it }
            f.scheduler.drain()

            assertTrue(checkNotNull(hidden).isFailure)
            assertEquals("Queued termination must settle after a preparation refusal", true, terminal?.getOrThrow())
            assertFalse(f.adapter.hasOwner)
            assertArrayEquals(oldTerminal, f.packets.cancelledRounds.single())
            assertFalse(f.adapter.hasCleanupFault)
            f.assertNoAdditionalAuthority()
        }
    }

    @Test fun refusedPreparationJoinsClosedIntakeInEitherCompletionOrder() {
        for (scanClosesFirst in listOf(true, false)) {
            val f = Fixture(); f.response()
            val alias = f.replacement(); f.scheduler.drain()
            f.packets.hiddenStatus = 8
            var hidden = 0; var scan = 0; var terminal = 0
            f.adapter.acknowledgeHidden(f.id, alias) { assertTrue(it.isFailure); hidden++ }
            f.adapter.cancelScan(f.id, alias) { assertTrue(it.isSuccess); scan++ }
            f.adapter.terminate(f.id) { assertTrue(it.isSuccess); terminal++ }
            if (scanClosesFirst) while (f.scheduler.mains.isNotEmpty()) f.scheduler.mainStep()
            else { f.scheduler.workerStep(); f.scheduler.lastMainStep() }
            f.scheduler.drain()
            assertEquals("hidden after scanClosesFirst=$scanClosesFirst", 1, hidden)
            assertEquals(1, scan); assertEquals(1, terminal)
            assertFalse(f.adapter.hasOwner); assertFalse(f.adapter.hasCleanupFault)
            f.assertNoAdditionalAuthority()
        }
    }

    @Test fun knownPreparedCandidateCancellationUsesOneCleanupDriver() {
        val f = Fixture(); f.response()
        val oldNativeId = f.packets.nativeId
        val alias = f.replacement(); f.scheduler.drain()
        f.invalidAbortAfterScanCancel = true
        var hidden: Result<Map<String, Any?>>? = null
        var cancelled: Result<SigningScanCancelOutcome>? = null
        f.adapter.acknowledgeHidden(f.id, alias) { hidden = it }
        f.scheduler.workerStep() // Candidate and snapshot exist; main adoption has not run.
        f.adapter.cancelScan(f.id, alias) { cancelled = it }
        f.scheduler.lastMainStep() // Let the requested scan cleanup win its scheduling race.
        f.scheduler.drain()
        assertTrue(checkNotNull(hidden).isFailure)
        assertEquals(true, checkNotNull(cancelled).getOrThrow().retained)
        assertFalse(f.adapter.hasCleanupFault); assertTrue(f.adapter.owns(f.id))
        assertEquals(0, f.packets.cancellations); assertEquals(1, f.abortCalls)
        f.packets.nativeId = oldNativeId
        assertTrue(f.adapter.redisplay(f.id).isSuccess)
        f.assertNoAdditionalAuthority()
    }

    @Test fun resumingWhilePreparedCancellationIsPendingDoesNotStartAnotherAbort() {
        val f = Fixture(); f.response()
        f.packets.reviewDelay = { f.foreground = false }
        val alias = f.replacement(); f.scheduler.drain()
        var hidden = 0; var cancelled = 0
        f.adapter.acknowledgeHidden(f.id, alias) { assertTrue(it.isFailure); hidden++ }
        f.scheduler.drain(); assertEquals(0, hidden)
        f.packets.abortPendingReplies = 1
        f.adapter.cancelScan(f.id, alias) { assertTrue(it.isSuccess); cancelled++ }
        f.scheduler.mainStep(); f.scheduler.workerStep(); f.scheduler.mainStep()
        assertEquals(1, f.abortCalls); assertEquals(0, hidden)
        f.foreground = true; f.adapter.restoreKeepAwake(); f.scheduler.drain()
        assertEquals(2, f.abortCalls) // One pending reply and one settled reply from the same driver.
        assertEquals(0, f.packets.cancellations); assertEquals(1, f.packets.commits)
        assertEquals(1, hidden); assertEquals(1, cancelled)
        assertTrue(f.adapter.owns(f.id)); assertFalse(f.adapter.hasCleanupFault)
        f.assertNoAdditionalAuthority()
    }

    @Test fun pauseBeforeScheduledCommitWorkerEntryDefersTheCommitItself() {
        val f = Fixture(); f.response()
        val alias = f.replacement(); f.scheduler.drain()
        var hidden: Result<Map<String, Any?>>? = null
        f.adapter.acknowledgeHidden(f.id, alias) { hidden = it }
        f.scheduler.workerStep(); f.scheduler.mainStep() // Commit is queued, not entered.
        f.foreground = false
        f.scheduler.drain()
        assertNull(hidden); assertEquals("No commit while covered before worker entry", 1, f.packets.commits)
        f.foreground = true; f.adapter.restoreKeepAwake(); f.scheduler.drain()
        assertTrue(checkNotNull(hidden).isSuccess); assertEquals(2, f.packets.commits)
        f.assertNoAdditionalAuthority()
    }

    @Test fun preparedOutcomeMustMatchTheCapturedFinalStageInBothDirections() {
        for (stagedFinal in listOf(true, false)) {
            val f = Fixture(); f.response()
            val oldNativeId = f.packets.nativeId
            if (stagedFinal) { f.packets.beginState = 4; f.packets.outcome = 1 }
            else { f.packets.beginState = 0; f.packets.outcome = 3; f.packets.nativeId = "99".repeat(32) }
            val alias = f.scan()
            var hidden: Result<Map<String, Any?>>? = null
            f.adapter.acknowledgeHidden(f.id, alias) { hidden = it }; f.scheduler.drain()
            assertTrue("Reject outcome for stagedFinal=$stagedFinal", checkNotNull(hidden).isFailure)
            assertEquals(1, f.packets.commits); assertEquals(1, f.abortCalls)
            assertTrue(f.adapter.owns(f.id)); assertFalse(f.adapter.hasCleanupFault)
            f.packets.nativeId = oldNativeId
            assertTrue(f.adapter.redisplay(f.id).isSuccess)
            f.assertNoAdditionalAuthority()
        }
    }
}
