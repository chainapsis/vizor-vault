package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class NativeProtectedOperationsTest {
    private class FakeRevealBackend : RevealBackend {
        var loseSnapshot = false
        val snaps = ArrayDeque<ProtectedSnapshot>()
        var lastSnap = ProtectedSnapshot(0, 0, 0, 0, 0, 0, 0, 0, 0)
        var stored: ByteArray? = null
        var readCount = 0
        var ackCalls = 0
        var dirtyOwners = 0
        val acknowledged = mutableListOf<Int>()
        var onAck: () -> LifecycleResult = { LifecycleResult(status = VaultStatusCode.OK) }

        override fun begin(ticket: Long, intent: Int, nowMs: Long, facts: Int) = LifecycleResult(status = VaultStatusCode.OK)
        override fun snapshot(ticket: Long): ProtectedSnapshot {
            if (loseSnapshot) { loseSnapshot = false; error("snapshot") }
            if (snaps.isNotEmpty()) lastSnap = snaps.removeFirst()
            return lastSnap
        }
        override fun step(ticket: Long, step: Int, nowMs: Long) = LifecycleResult(status = VaultStatusCode.OK)
        override fun store(ticket: Long, bytes: ByteArray, nowMs: Long): LifecycleResult {
            stored = bytes.copyOf()
            return LifecycleResult(status = VaultStatusCode.OK, ticket = ticket)
        }
        override fun read(ticket: Long, nowMs: Long): RevealReadResult {
            readCount++
            val body = stored.also { stored = null }
            lastSnap = ProtectedSnapshot(ticket, ProtectedIntent.ACCOUNT_REVEAL, RevealPhase.TERMINAL,
                RevealAction.RETIRE, 2, if (body == null) ProtectedOutcome.CANCELLED else ProtectedOutcome.COMPLETED, 0, 0, 0)
            return if (body != null) RevealReadResult(VaultStatusCode.OK, ProtectedOutcome.COMPLETED, 1, body)
            else RevealReadResult(VaultStatusCode.OK, ProtectedOutcome.CANCELLED, 2, ByteArray(0))
        }
        override fun cancel(ticket: Long, reason: Int, nowMs: Long): LifecycleResult {
            if (lastSnap.ticket == ticket && lastSnap.phase == RevealPhase.READY) {
                stored?.fill(0)
                stored = null
                lastSnap = lastSnap.copy(phase = RevealPhase.TERMINAL, action = RevealAction.RETIRE,
                    revision = lastSnap.revision + 1, outcome = ProtectedOutcome.CANCELLED, flags = 0)
                dirtyOwners = DirtyOwner.REVEAL
            }
            return LifecycleResult(status = VaultStatusCode.OK, ticket = ticket, dirtyOwners = dirtyOwners)
        }
        override fun ack(ticket: Long, revision: Int, nowMs: Long): LifecycleResult {
            ackCalls++
            acknowledged.add(revision)
            if (ticket == lastSnap.ticket && revision == lastSnap.revision && lastSnap.action == RevealAction.RETIRE) {
                dirtyOwners = dirtyOwners and DirtyOwner.REVEAL.inv()
            }
            return onAck()
        }
    }

    private class FakeSwitchBackend : SwitchBackend {
        val snaps = ArrayDeque<ProtectedSnapshot>()
        var lastSnap = ProtectedSnapshot(0, 0, 0, 0, 0, 0, 0, 0, 0)
        var onAck: () -> LifecycleResult = { LifecycleResult(status = VaultStatusCode.OK) }

        var bindings = 0
        override fun bindCurrent(generation: ByteArray): Int {
            assertEquals(32, generation.size)
            bindings++
            return VaultStatusCode.OK
        }
        var beginReply = ProtectedOutcome.NONE
        var onStep: (Int) -> LifecycleResult = { LifecycleResult(status = VaultStatusCode.OK) }
        var admissions = 0
        var admission: LifecycleResult? = null
        override fun begin(ticket: Long, target: Int, nowMs: Long, facts: Int): LifecycleResult {
            admissions++
            return admission ?: LifecycleResult(status = VaultStatusCode.OK, ticket = ticket, reply = beginReply)
        }
        override fun snapshot(ticket: Long): ProtectedSnapshot {
            if (snaps.isNotEmpty()) lastSnap = snaps.removeFirst()
            return lastSnap
        }
        override fun step(ticket: Long, step: Int, status: Int, nowMs: Long) = onStep(step)
        override fun cancel(ticket: Long, reason: Int, nowMs: Long) = LifecycleResult(status = VaultStatusCode.OK)
        override fun ack(ticket: Long, revision: Int, nowMs: Long) = onAck()
    }

    @Test fun revealRelayReadsOnceAndErasesStoredInput() {
        val engine = Any()
        val backend = FakeRevealBackend()
        var shown = 0
        backend.snaps.add(ProtectedSnapshot(11L, ProtectedIntent.ACCOUNT_REVEAL, RevealPhase.READY, RevealAction.SHOW, 1, 0, RevealFlag.READY, 0, 0))
        val relay = NativeRevealRelay("01".repeat(32), 11L, engine, { 100L }, {}, { true }, onShow = { shown++ }, backend = backend)
        val input = byteArrayOf(1, 2, 3, 4)
        relay.store(input)
        assertTrue(input.all { it == 0.toByte() })
        assertEquals(1, shown)
        assertEquals(1, backend.ackCalls)

        val first = relay.read(engine)
        assertArrayEquals(byteArrayOf(1, 2, 3, 4), first["display"] as ByteArray)
        try {
            relay.read(engine)
            fail("Second read must fail after one-time consumption")
        } catch (failure: VaultFailure) {
            assertEquals(VaultFailureCode.CANCELLED, failure.code)
        }
        assertEquals(1, backend.readCount)
        assertEquals(2, backend.ackCalls)
    }

    @Test fun closeUnreadRevealAcknowledgesOnlyItsTerminalRevisionAndFencesDelivery() {
        val engine = Any()
        val backend = FakeRevealBackend()
        backend.lastSnap = ProtectedSnapshot(11L, ProtectedIntent.ACCOUNT_REVEAL, RevealPhase.READY,
            RevealAction.SHOW, 7, 0, RevealFlag.READY, 0, 0)
        lateinit var relay: NativeRevealRelay
        var shown = 0
        var reentrantRead = false
        relay = NativeRevealRelay("01".repeat(32), 11L, engine, { 100L }, apply = {
            if (it.dirtyOwners and DirtyOwner.REVEAL != 0) {
                relay.nativeChanged()
                reentrantRead = runCatching { relay.read(engine) }.exceptionOrNull() is VaultFailure
            }
        }, current = { true }, onShow = { shown++ }, backend = backend)
        relay.store(byteArrayOf(1, 2))
        repeat(2) { relay.close() }
        assertTrue(reentrantRead)
        assertEquals(listOf(7, 8), backend.acknowledged)
        assertEquals(0, backend.dirtyOwners and DirtyOwner.REVEAL)
        assertEquals(1, shown)
        assertTrue(runCatching { relay.read(engine) }.exceptionOrNull() is VaultFailure)
        assertTrue(runCatching { relay.readRaw(engine) }.exceptionOrNull() is VaultFailure)
        val late = byteArrayOf(3)
        assertTrue(runCatching { relay.store(late) }.exceptionOrNull() is VaultFailure)
        assertArrayEquals(byteArrayOf(0), late)
        assertEquals(0, backend.readCount)
        assertTrue(backend.stored == null)
    }

    @Test fun closeNeverAcknowledgesForeignOrUnreleasedRetire() {
        for ((ticket, flags) in listOf(12L to 0, 11L to RevealFlag.RELEASE_PENDING)) {
            val backend = FakeRevealBackend()
            backend.lastSnap = ProtectedSnapshot(ticket, ProtectedIntent.ACCOUNT_REVEAL, RevealPhase.TERMINAL,
                RevealAction.RETIRE, 8, ProtectedOutcome.CLEANUP_UNCERTAIN, flags, 0, 0)
            NativeRevealRelay("01".repeat(32), 11L, Any(), { 100L }, {}, { true }, backend = backend).close()
            assertTrue(backend.acknowledged.isEmpty())
        }
    }

    @Test fun failedReadAcknowledgesTerminalWithoutExternalNotification() {
        for (raw in listOf(false, true)) {
            val engine = Any()
            val backend = FakeRevealBackend()
            var terminal = 0
            val relay = NativeRevealRelay("01".repeat(32), 11L, engine, { 100L }, {}, { true },
                onTerminal = { terminal = it }, backend = backend)
            assertTrue(runCatching { if (raw) relay.readRaw(engine) else relay.read(engine) }.isFailure)
            assertEquals(ProtectedOutcome.CANCELLED, terminal)
            assertEquals(1, backend.ackCalls)
        }
    }

    @Test fun onlyMatchingLostWorkRevokesTheWorkerBeforeReleaseAck() {
        val backend = FakeRevealBackend()
        val relay = NativeRevealRelay("01".repeat(32), 11L, Any(), { 100L }, {}, { true }, backend = backend)
        val failures = mutableListOf<Pair<Long, VaultFailureCode>>()
        relay.onFailure = { ticket, code -> failures.add(ticket to code) }
        backend.lastSnap = ProtectedSnapshot(12L, ProtectedIntent.ACCOUNT_REVEAL, RevealPhase.TERMINAL,
            RevealAction.RETIRE, 2, ProtectedOutcome.CLEANUP_UNCERTAIN, RevealFlag.RELEASE_PENDING, 0, 0)
        relay.nativeChanged()
        assertTrue(failures.isEmpty())
        backend.lastSnap = backend.lastSnap.copy(ticket = 11L)
        repeat(2) { relay.nativeChanged() }
        assertEquals(listOf(11L to VaultFailureCode.STORAGE), failures)
        assertEquals(0, backend.ackCalls)
    }

    @Test fun completedRawRevealAllowsOnlyOneRenderedReadUntilClose() {
        val engine = Any()
        val backend = FakeRevealBackend()
        val relay = NativeRevealRelay("01".repeat(32), 11L, engine, { 100L }, {}, { true }, backend = backend)
        backend.lastSnap = backend.lastSnap.copy(ticket = 11, phase = RevealPhase.READY)
        relay.store(byteArrayOf(1))
        assertArrayEquals(byteArrayOf(1), relay.readRaw(engine))
        assertEquals(1, backend.ackCalls)
        relay.stageRendered(byteArrayOf(2))
        assertArrayEquals(byteArrayOf(2), relay.read(engine)["display"] as ByteArray)
        assertTrue(runCatching { relay.read(engine) }.exceptionOrNull() is VaultFailure)
        assertEquals(1, backend.readCount)
        relay.close()
        val late = byteArrayOf(3)
        assertTrue(runCatching { relay.stageRendered(late) }.exceptionOrNull() is VaultFailure)
        assertArrayEquals(byteArrayOf(0), late)
    }

    @Test fun revealRelayReReadsSnapshotOnDirtyOwnerDuringTerminalAck() {
        val engine = Any()
        val backend = FakeRevealBackend()
        var terminal: Int? = null
        lateinit var relay: NativeRevealRelay
        relay = NativeRevealRelay(
            "01".repeat(32), 12L, engine, { 100L },
            apply = { if ((it.dirtyOwners and DirtyOwner.REVEAL) != 0) relay.nativeChanged() },
            current = { true },
            onTerminal = { terminal = it },
            backend = backend,
        )
        backend.onAck = { LifecycleResult(dirtyOwners = DirtyOwner.REVEAL, status = VaultStatusCode.OK) }
        backend.snaps.addAll(listOf(
            ProtectedSnapshot(12L, ProtectedIntent.ACCOUNT_REVEAL, RevealPhase.TERMINAL, RevealAction.RETIRE, 1, ProtectedOutcome.CANCELLED, 0, 0, 0),
            ProtectedSnapshot(12L, ProtectedIntent.ACCOUNT_REVEAL, RevealPhase.TERMINAL, RevealAction.NONE, 2, ProtectedOutcome.CLEANUP_UNCERTAIN, 0, 0, 0),
        ))
        relay.begin(ProtectedIntent.ACCOUNT_REVEAL, 0)
        assertEquals(ProtectedOutcome.CLEANUP_UNCERTAIN, terminal)
    }

    @Test fun networkSwitchRequiresBoundSourceAndSameCredentialWorkBeforePrompt() {
        val backend = FakeSwitchBackend()
        fun fresh() = NativeSwitchRelay(21L, { 100L }, apply = {}, backend = backend)
        assertEquals(VaultFailureCode.CANCELLED, fresh().admitBound(2, 0, 22L))
        assertEquals(0, backend.admissions)
        backend.admission = LifecycleResult(reply = ProtectedOutcome.DENIED)
        assertEquals(VaultFailureCode.DENIED, fresh().admitBound(2, 0, 21L))
        backend.admission = LifecycleResult(ticket = 22L)
        assertEquals(VaultFailureCode.CANCELLED, fresh().admitBound(2, 0, 21L))
        backend.lastSnap = backend.lastSnap.copy(ticket = 21, phase = SwitchPhase.AUTHORIZING)
        backend.admission = LifecycleResult(ticket = 21L)
        assertEquals(null, fresh().admitBound(2, 0, 21L))
    }

    @Test fun switchRejectsRefusalAndWaitsForActiveAuthorizationBeforeFirstReadAndCachedReturn() {
        val backend = FakeSwitchBackend()
        val relay = NativeSwitchRelay(21L, { 100L }, {}, backend = backend)
        backend.beginReply = ProtectedOutcome.BUSY
        assertTrue(!relay.begin(2, 0).acceptedFor(21L))
        backend.beginReply = ProtectedOutcome.NONE
        val acks = mutableListOf<Int>()
        backend.onAck = {
            acks += backend.lastSnap.revision
            LifecycleResult(status = VaultStatusCode.OK)
        }
        backend.lastSnap = ProtectedSnapshot(21L, 2, SwitchPhase.AUTHORIZING, SwitchAction.AUTHORIZE,
            1, ProtectedOutcome.NONE, 0, 5000, 0)
        assertTrue(relay.begin(2, 0).acceptedFor(21L))
        assertEquals(0, backend.bindings)
        relay.bindCurrent(ByteArray(32) { 7 })
        assertEquals(1, backend.bindings)
        backend.onStep = { step ->
            assertEquals(SwitchStep.AUTHORIZED, step)
            backend.lastSnap = backend.lastSnap.copy(phase = SwitchPhase.STAGING, action = SwitchAction.NONE,
                revision = 2, retryDelayMs = 4900)
            LifecycleResult(status = VaultStatusCode.OK, ticket = 21)
        }
        assertTrue(relay.step(SwitchStep.AUTHORIZED, SwitchStepStatus.OK).acceptedFor(21))
        assertEquals(listOf(1), acks)
        backend.lastSnap = backend.lastSnap.copy(action = SwitchAction.BEGIN, revision = 3, retryDelayMs = 0)
        relay.nativeChanged()
        assertEquals(listOf(1, 3), acks)
        for (stage in listOf(SwitchStep.STAGED_READ, SwitchStep.STAGED_CACHED)) {
            val cached = stage == SwitchStep.STAGED_CACHED
            val current = if (!cached) relay else NativeSwitchRelay(22L, { 120L }, {}, backend = backend)
            if (cached) {
                backend.lastSnap = backend.lastSnap.copy(ticket = 22, kind = 1, revision = 1, phase = SwitchPhase.STAGING,
                    action = SwitchAction.BEGIN, outcome = ProtectedOutcome.NONE)
                assertTrue(current.begin(1, 0).acceptedFor(22))
                current.bindCurrent(ByteArray(32) { 7 })
            }
            backend.onStep = { step ->
                val (phase, action) = when (step) {
                    SwitchStep.STAGED_READ -> SwitchPhase.PREPARING to SwitchAction.PREPARE
                    SwitchStep.STAGED_CACHED, SwitchStep.PREPARED -> SwitchPhase.COMMITTING to SwitchAction.COMMIT
                    SwitchStep.COMMIT_BEGIN -> SwitchPhase.COMMITTING to SwitchAction.NONE
                    else -> SwitchPhase.TERMINAL to SwitchAction.RETIRE
                }
                val outcome = if (step == SwitchStep.COMMITTED) ProtectedOutcome.COMPLETED else ProtectedOutcome.NONE
                backend.lastSnap = backend.lastSnap.copy(phase = phase, action = action,
                    revision = backend.lastSnap.revision + 1, outcome = outcome)
                LifecycleResult(status = VaultStatusCode.OK, ticket = current.ticket, reply = outcome)
            }
            assertTrue(current.step(stage, SwitchStepStatus.OK).acceptedFor(current.ticket))
            if (!cached) assertTrue(current.step(SwitchStep.PREPARED, SwitchStepStatus.OK).acceptedFor(current.ticket))
            assertTrue(current.step(SwitchStep.COMMIT_BEGIN, SwitchStepStatus.OK).acceptedFor(current.ticket))
            assertEquals(ProtectedOutcome.COMPLETED, current.step(SwitchStep.COMMITTED, SwitchStepStatus.OK).reply)
            val results = mutableListOf<Boolean>()
            current.settleCommitted(LifecycleReply.SETTLED) { results += it }
            assertEquals(listOf(true), results)
        }
    }

    @Test fun switchRequiresReleaseClearanceAndAValidLifecycleReceipt() {
        val backend = FakeSwitchBackend()
        val terminal = mutableListOf<Int>()
        val relay = NativeSwitchRelay(21L, { 100L }, {}, onTerminal = { terminal += it }, backend = backend)
        backend.lastSnap = ProtectedSnapshot(21, 2, SwitchPhase.TERMINAL, SwitchAction.RETIRE, 5,
            ProtectedOutcome.COMPLETED, SwitchFlag.RELEASE_PENDING, 0, 0)
        relay.nativeChanged()
        assertTrue(terminal.isEmpty())
        backend.lastSnap = backend.lastSnap.copy(flags = 0)
        relay.nativeChanged()
        assertEquals(listOf(ProtectedOutcome.COMPLETED), terminal)
        val receipts = mutableListOf<Boolean>()
        relay.settleCommitted(LifecycleReply.STORAGE) { receipts += it }
        assertEquals(listOf(false), receipts)
    }

    @Test fun committedSwitchWaitsForHeldLockWakeAndFinalAckWithSibling() {
        val backend = FakeSwitchBackend()
        val acks = mutableListOf<Int>()
        val terminal = mutableListOf<Int>()
        val receipts = mutableListOf<Boolean>()
        val siblingWakes = mutableListOf<Long>()
        var dirty = 0
        lateinit var relay: NativeSwitchRelay
        relay = NativeSwitchRelay(21L, { 100L }, apply = {
            dirty = it.dirtyOwners
            if (dirty and DirtyOwner.SETTINGS != 0) siblingWakes += it.wakeMs
            if (dirty and DirtyOwner.SWITCH != 0) relay.nativeChanged()
        }, onTerminal = { terminal += it }, backend = backend)
        backend.onAck = {
            acks += backend.lastSnap.revision
            LifecycleResult(status = VaultStatusCode.OK, dirtyOwners = DirtyOwner.SETTINGS, wakeMs = 17)
        }
        var attempts = 0
        backend.onStep = { step ->
            val held = step == SwitchStep.SETTLED && ++attempts == 1
            val done = step == SwitchStep.SETTLED && !held
            backend.lastSnap = ProtectedSnapshot(21L, 2, if (done) SwitchPhase.TERMINAL else SwitchPhase.SETTLING,
                if (done) SwitchAction.RETIRE else SwitchAction.SETTLE, 1 + attempts,
                ProtectedOutcome.COMPLETED, 0, 0, if (held) 10L else 0L)
            LifecycleResult(status = VaultStatusCode.OK, ticket = 21, dirtyOwners = DirtyOwner.SWITCH,
                wakeMs = if (held) 10L else 0L, reply = if (done) ProtectedOutcome.COMPLETED else ProtectedOutcome.NONE)
        }
        assertTrue(relay.step(SwitchStep.COMMITTED, SwitchStepStatus.OK).acceptedFor(21))
        relay.settleCommitted(LifecycleReply.SETTLED) { receipts += it }
        relay.nativeChanged()
        assertEquals(1, attempts)
        assertTrue(terminal.isEmpty() && receipts.isEmpty())
        assertEquals(listOf(1), acks)
        backend.lastSnap = backend.lastSnap.copy(retryDelayMs = 0)
        relay.nativeChanged()
        relay.nativeChanged()
        assertEquals(2, attempts)
        assertEquals(listOf(1, 2, 3), acks)
        assertEquals(listOf(17L, 17L, 17L), siblingWakes)
        assertEquals(0, dirty and DirtyOwner.SWITCH)
        assertEquals(listOf(ProtectedOutcome.COMPLETED), terminal)
        assertEquals(listOf(true), receipts)
    }

    @Test fun switchRelayReReadsSnapshotOnDirtyOwnerDuringTerminalAck() {
        val backend = FakeSwitchBackend()
        var terminal: Int? = null
        val wakes = mutableListOf<Long>()
        lateinit var relay: NativeSwitchRelay
        relay = NativeSwitchRelay(
            21L, { 100L },
            apply = {
                if (it.dirtyOwners and DirtyOwner.SETTINGS != 0) wakes += it.wakeMs
                if (it.dirtyOwners and DirtyOwner.SWITCH != 0) relay.nativeChanged()
            },
            onTerminal = { terminal = it },
            backend = backend,
        )
        backend.onAck = { LifecycleResult(dirtyOwners = DirtyOwner.SWITCH or DirtyOwner.SETTINGS, wakeMs = 17, status = VaultStatusCode.OK) }
        backend.snaps.addAll(listOf(
            ProtectedSnapshot(21L, 2, SwitchPhase.TERMINAL, SwitchAction.RETIRE, 1, ProtectedOutcome.CANCELLED, 0, 0, 0),
            ProtectedSnapshot(21L, 2, SwitchPhase.TERMINAL, SwitchAction.NONE, 2, ProtectedOutcome.CLEANUP_UNCERTAIN, 0, 0, 0),
        ))
        relay.begin(2, 0)
        assertEquals(listOf(17L), wakes)
        assertEquals(ProtectedOutcome.CLEANUP_UNCERTAIN, terminal)
    }

    @Test fun failedSnapshotFencesReadAndStillDrainsCancelRetire() {
        val backend = FakeRevealBackend()
        val engine = Any()
        val relay = NativeRevealRelay("01".repeat(32), 11, engine, { 1 }, {}, { true }, backend = backend)
        backend.lastSnap = ProtectedSnapshot(11, ProtectedIntent.ACCOUNT_REVEAL, RevealPhase.READY,
            RevealAction.SHOW, 7, 0, RevealFlag.READY, 0, 0)
        var failure: VaultFailureCode? = null
        relay.onFailure = { _, code -> failure = code }
        backend.loseSnapshot = true
        relay.nativeChanged()
        assertEquals(VaultFailureCode.STORAGE, failure)
        assertEquals(listOf(8), backend.acknowledged)
        assertTrue(runCatching { relay.read(engine) }.isFailure)
        assertEquals(0, backend.readCount)
    }
}
