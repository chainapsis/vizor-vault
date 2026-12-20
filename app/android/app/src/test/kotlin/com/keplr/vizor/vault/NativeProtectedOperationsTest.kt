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
        val snaps = ArrayDeque<ProtectedSnapshot>()
        var lastSnap = ProtectedSnapshot(0, 0, 0, 0, 0, 0, 0, 0, 0)
        var stored: ByteArray? = null
        var readCount = 0
        var ackCalls = 0
        var onAck: () -> LifecycleResult = { LifecycleResult(status = VaultStatusCode.OK) }

        override fun begin(ticket: Long, intent: Int, nowMs: Long, facts: Int) = LifecycleResult(status = VaultStatusCode.OK)
        override fun snapshot(ticket: Long): ProtectedSnapshot {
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
        override fun cancel(ticket: Long, reason: Int, nowMs: Long) = LifecycleResult(status = VaultStatusCode.OK)
        override fun ack(ticket: Long, revision: Int, nowMs: Long): LifecycleResult {
            ackCalls++
            return onAck()
        }
    }

    private class FakeSwitchBackend : SwitchBackend {
        val snaps = ArrayDeque<ProtectedSnapshot>()
        var lastSnap = ProtectedSnapshot(0, 0, 0, 0, 0, 0, 0, 0, 0)
        var onAck: () -> LifecycleResult = { LifecycleResult(status = VaultStatusCode.OK) }

        override fun begin(ticket: Long, target: Int, nowMs: Long, facts: Int) = LifecycleResult(status = VaultStatusCode.OK)
        override fun snapshot(ticket: Long): ProtectedSnapshot {
            if (snaps.isNotEmpty()) lastSnap = snaps.removeFirst()
            return lastSnap
        }
        override fun step(ticket: Long, step: Int, status: Int, nowMs: Long) = LifecycleResult(status = VaultStatusCode.OK)
        override fun cancel(ticket: Long, reason: Int, nowMs: Long) = LifecycleResult(status = VaultStatusCode.OK)
        override fun ack(ticket: Long, revision: Int, nowMs: Long) = onAck()
    }

    @Test fun protectedSnapshotDecodesExact48BytesAndErasesPacket() {
        val raw = ByteBuffer.allocate(48).order(ByteOrder.BIG_ENDIAN)
            .putLong(77L).putInt(1).putInt(2).putInt(RevealAction.SHOW)
            .putInt(3).putInt(ProtectedOutcome.NONE).putInt(RevealFlag.READY)
            .putLong(5_000L).putLong(250L).array()
        val snap = ProtectedSnapshot.decode(raw)
        assertEquals(77L, snap.ticket)
        assertEquals(RevealAction.SHOW, snap.action)
        assertEquals(3, snap.revision)
        assertEquals(5_000L, snap.deadlineMs)
        assertEquals(250L, snap.retryDelayMs)
        assertTrue(raw.all { it == 0.toByte() })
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
}
