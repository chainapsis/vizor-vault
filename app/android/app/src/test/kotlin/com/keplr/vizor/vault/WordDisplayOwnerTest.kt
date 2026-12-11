package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class WordDisplayOwnerTest {
    private class Fixture(setup: Boolean = false) : AutoCloseable {
        val engine = Any()
        val request = if (setup) WordDisplayRequest("1".repeat(64), 2, 3) else WordDisplayRequest("1".repeat(64))
        var failure: WordDisplayFailure? = null
        var read: ((Result<WordDisplayReply.Words>) -> Unit)? = null
        var drain: ((Boolean) -> Unit)? = null
        var reads = 0
        var closes = 0
        var settled: Boolean? = null
        val terminal = mutableListOf<WordDisplayReply>()
        val consumed = mutableListOf<WordDisplayReply>()
        val indices = ByteArray(52).also { it[51] = 1 }
        var afterSettled: () -> Unit = {}
        val work = TestPrivateWork()
        val effects = PrivateWorkEffects { work }
        val owner = WordDisplayOwner(effects, request, engine, { failure }, {
            reads++; read = it
        }, { _, done -> closes++; drain = done }, { settled = it; afterSettled() })
        fun observe() = owner.receive(engine, request, false, terminal::add)
        fun consume() = owner.receive(engine, request, true, consumed::add)
        fun deliver() {
            val words = AndroidPhraseWords(indices)
            val callback = read!!; read = null
            callback(Result.success(WordDisplayReply.Words(request, listOf("public", "sample"), words::wordIndex, words::close)))
        }
        override fun close() {
            owner.interrupt()
            drain?.invoke(true)
            read?.also { read = null }?.invoke(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
        }
    }

    @Test fun rustRetirementWaitsForLatePacketErasureAndFoldsUnknownEndIntoTerminalCleanup() {
        for (failEnd in listOf(false, true)) Fixture().use { f ->
            f.observe(); f.consume()
            val ticket = f.work.pending.single()
            f.work.failEnd = failEnd
            f.work.retirements[ticket] = PrivateWorkRetirement.INACTIVE
            f.effects.applyRetirements()
            f.drain!!(true)
            assertEquals(setOf(ticket), f.work.pending)
            assertTrue(f.terminal.isEmpty())
            f.deliver()
            assertTrue(f.indices.all { it == 0.toByte() })
            assertTrue(f.work.pending.isEmpty())
            assertEquals(failEnd, (f.terminal.single() as WordDisplayReply.Ended).uncertain)
        }
    }

    @Test fun observerIsRequiredAndDuplicateOrForeignCallsCannotTakeItsAuthority() {
        Fixture(true).use { f ->
            f.consume()
            assertEquals(WordDisplayFailure.STALE_READ, (f.consumed.single() as WordDisplayReply.Failed).code)
            assertEquals(0, f.reads)
            f.owner.receive(Any(), f.request, false) { assertTrue(it is WordDisplayReply.Failed) }
            f.owner.receive(f.engine, f.request.copy(revision = 4), false) { assertTrue(it is WordDisplayReply.Failed) }
            f.observe()
            f.owner.receive(f.engine, f.request, false) {
                assertEquals(WordDisplayFailure.BUSY, (it as WordDisplayReply.Failed).code)
            }
            f.consumed.clear(); f.consume(); f.deliver()
            assertEquals(1, f.reads)
            assertTrue(f.owner.delivered)
            assertTrue(f.indices.all { it == 0.toByte() })
            f.consume()
            assertEquals(WordDisplayFailure.STALE_READ, (f.consumed.last() as WordDisplayReply.Failed).code)
            assertEquals(1, f.reads)
            assertTrue(f.terminal.isEmpty())
        }
    }

    @Test fun anotherProcessBorrowCannotStartUntilTheOriginalNativeDrainSettles() {
        Fixture().use { first -> Fixture().use { second ->
            first.observe(); first.consume()
            second.observe(); second.consume()
            assertEquals(WordDisplayFailure.BUSY, (second.consumed.single() as WordDisplayReply.Failed).code)
            assertEquals(0, second.reads)
            first.owner.interrupt()
            assertTrue(first.owner.borrowed)
            assertTrue(first.terminal.isEmpty())
            first.deliver()
            assertTrue(first.consumed.single() is WordDisplayReply.Failed)
            assertTrue(first.indices.all { it == 0.toByte() })
            first.drain!!(true)
            assertFalse(first.owner.borrowed)
            second.drain!!(true)
            second.consume()
            assertEquals(0, second.reads)
            Fixture().use { fresh ->
                fresh.observe(); fresh.consume(); fresh.deliver()
                assertEquals(1, fresh.reads)
            }
        } }
    }

    @Test fun captureExposureAndExpirySurviveGenericInterruptionAndUncertainCleanup() {
        for (reason in listOf(WordDisplayEnd.CAPTURE, WordDisplayEnd.EXPOSURE, WordDisplayEnd.EXPIRED)) {
            Fixture().use { f ->
                f.observe(); f.consume(); f.deliver()
                f.owner.close(reason)
                f.owner.interrupt()
                assertFalse(f.owner.delivered)
                assertTrue(f.owner.borrowed)
                f.drain!!(false)
                val terminal = f.terminal.single() as WordDisplayReply.Ended
                assertEquals(reason, terminal.reason)
                assertTrue(terminal.uncertain)
                assertEquals(false, f.settled)
                f.owner.close(WordDisplayEnd.CANCELLED)
                assertEquals(1, f.closes)
            }
        }
    }

    @Test fun safetyInvalidationDuringNativeReadPreservesItsSpecificCauseAndErasesLateWords() {
        for ((failure, reason) in listOf(WordDisplayFailure.CAPTURE to WordDisplayEnd.CAPTURE,
            WordDisplayFailure.EXPOSURE to WordDisplayEnd.EXPOSURE, WordDisplayFailure.EXPIRED to WordDisplayEnd.EXPIRED)) {
            Fixture().use { f ->
                f.observe(); f.consume()
                f.failure = failure
                f.deliver()
                assertEquals(failure, (f.consumed.single() as WordDisplayReply.Failed).code)
                assertFalse(f.owner.delivered)
                assertTrue(f.indices.all { it == 0.toByte() })
                assertTrue(f.owner.borrowed)
                f.owner.interrupt()
                f.drain!!(false)
                val terminal = f.terminal.single() as WordDisplayReply.Ended
                assertEquals(reason, terminal.reason)
                assertTrue(terminal.uncertain)
            }
        }
    }

    @Test fun originalReadRefusalAndLateSuccessNeverPublishWordsOrAReplacementRead() {
        Fixture().use { f ->
            f.observe(); f.failure = WordDisplayFailure.EXPIRED
            f.consume()
            assertEquals(WordDisplayFailure.EXPIRED, (f.consumed.single() as WordDisplayReply.Failed).code)
            assertEquals(0, f.reads)
            f.drain!!(true)
            f.failure = null; f.consume()
            assertEquals(0, f.reads)
            assertEquals(WordDisplayEnd.EXPIRED, (f.terminal.single() as WordDisplayReply.Ended).reason)
        }
        Fixture().use { f ->
            f.observe(); f.consume()
            f.owner.close(WordDisplayEnd.EXPIRED)
            f.deliver()
            assertEquals(WordDisplayFailure.STALE_READ, (f.consumed.single() as WordDisplayReply.Failed).code)
            assertTrue(f.indices.all { it == 0.toByte() })
            f.drain!!(true)
            assertEquals(WordDisplayEnd.EXPIRED, (f.terminal.single() as WordDisplayReply.Ended).reason)
        }
    }

    @Test fun nativeCoverPrecedesInterruptWithFlutterStalledAndSettlementPublishesAFreshEpoch() {
        Fixture().use { f ->
            val events = mutableListOf<String>()
            lateinit var gate: AppPrivacyCoverGate
            gate = AppPrivacyCoverGate(TestPrivacyDriver(AppPrivacyState.OPEN), { false }, {
                events += "covered"
                if (f.owner.borrowed) { events += "interrupt"; f.owner.interrupt() }
            }, { events += "released" }, { events += "published" })
            gate.attach()
            f.afterSettled = { gate.wordBorrowSettled() }
            assertEquals(AppPrivacyReadyStatus.RELEASED,
                gate.ready(checkNotNull(gate.current), { true }, { true }, { true }, { false }).status)
            f.observe(); f.consume()
            assertEquals(AppPrivacyReadyStatus.UNSAFE,
                gate.ready(checkNotNull(gate.current), { true }, { true }, { false }, { f.owner.borrowed }).status)
            assertFalse("Ordinary W navigation adds no cover", gate.held)
            gate.requireProtection()
            assertTrue(gate.held)
            assertEquals(listOf("covered", "interrupt", "published"), events.takeLast(3))
            val interruptedEpoch = checkNotNull(gate.current).coverEpoch
            f.deliver()
            assertTrue(f.consumed.single() is WordDisplayReply.Failed)
            assertTrue(f.terminal.isEmpty())
            assertEquals(AppPrivacyReadyStatus.UNSAFE,
                gate.ready(checkNotNull(gate.current), { true }, { true }, { !f.owner.borrowed }, { f.owner.borrowed }).status)
            f.drain!!(true)
            assertTrue(checkNotNull(gate.current).coverEpoch > interruptedEpoch)
            assertTrue(gate.held)
            assertEquals(WordDisplayEnd.INTERRUPTED, (f.terminal.single() as WordDisplayReply.Ended).reason)
            assertEquals(AppPrivacyReadyStatus.RELEASED,
                gate.ready(checkNotNull(gate.current), { true }, { true }, { !f.owner.borrowed }, { f.owner.borrowed }).status)
        }
    }

    @Test fun setupContinuationAndPhraseCloseSettleOnlyAfterTheirExactCleanup() {
        for (setup in listOf(false, true)) Fixture(setup).use { f ->
            f.observe(); f.consume(); f.deliver()
            var callbacks = 0
            val reason = if (setup) WordDisplayEnd.CONTINUED else WordDisplayEnd.CLOSED
            f.owner.close(reason) { assertTrue(it); callbacks++ }
            assertEquals(0, callbacks)
            assertTrue(f.owner.borrowed)
            f.drain!!(true)
            assertEquals(1, callbacks)
            assertEquals(reason, (f.terminal.single() as WordDisplayReply.Ended).reason)
        }
    }
}
