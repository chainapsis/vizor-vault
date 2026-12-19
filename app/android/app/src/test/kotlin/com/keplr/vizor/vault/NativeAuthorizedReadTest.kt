package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class NativeAuthorizedReadTest {
    @Test fun authorizedReadDecodeAccepts80ByteRecordAndErasesPacket() {
        val raw = ByteBuffer.allocate(16 + 80).order(ByteOrder.BIG_ENDIAN)
            .putInt(VaultStatusCode.OK).putInt(0).putInt(4).putInt(80)
            .put(ByteArray(80) { 0x42 }).array()
        AuthorizedReadResult.decode(raw).use { res ->
            assertEquals(VaultStatusCode.OK, res.status)
            assertEquals(4, res.revision)
            assertEquals(80, res.bytes.size)
            assertTrue(res.bytes.all { it == 0x42.toByte() })
            assertTrue(raw.all { it == 0.toByte() })
        }
    }

    @Test fun authorizedReadDecodeRejectsOversizedRecordAndErasesPacket() {
        val raw = ByteBuffer.allocate(16 + 81).order(ByteOrder.BIG_ENDIAN)
            .putInt(VaultStatusCode.OK).putInt(0).putInt(1).putInt(81)
            .put(ByteArray(81) { 0x11 }).array()
        try {
            AuthorizedReadResult.decode(raw)
            fail("Oversized record must be rejected")
        } catch (expected: VaultFailure) {
            assertEquals(VaultFailureCode.NATIVE, expected.code)
        }
        assertTrue(raw.all { it == 0.toByte() })
    }

    @Test fun authorizedReadRelayErasesRootAndIntentOnSuccessAndFailure() {
        val root = ByteArray(103) { 0x22 }
        val intent = ByteArray(33) { 0x33 }
        val okRelay = AuthorizedReadRelay(object : AuthorizedReadBackend {
            override fun read(ticket: Long, root: ByteArray, intent: ByteArray, nowMs: Long) =
                AuthorizedReadResult(VaultStatusCode.OK, 0, 1, ByteArray(80) { 0x55 })
        })
        okRelay.read(7L, root, intent, 100L).use { assertEquals(80, it.bytes.size) }
        assertTrue(root.all { it == 0.toByte() })
        assertTrue(intent.all { it == 0.toByte() })

        val badRoot = ByteArray(103) { 0x22 }
        val badIntent = ByteArray(33) { 0x33 }
        val failRelay = AuthorizedReadRelay(object : AuthorizedReadBackend {
            override fun read(ticket: Long, root: ByteArray, intent: ByteArray, nowMs: Long) =
                AuthorizedReadResult(VaultStatusCode.VIEWING_STALE, 0, 1, ByteArray(0))
        })
        try {
            failRelay.read(7L, badRoot, badIntent, 100L)
            fail("Stale status must throw")
        } catch (expected: VaultFailure) {
            assertEquals(VaultFailureCode.CANCELLED, expected.code)
        }
        assertTrue(badRoot.all { it == 0.toByte() })
        assertTrue(badIntent.all { it == 0.toByte() })
    }

    @Test fun passcodeChangeRelayReReadsSnapshotOnBit30DuringTerminalAck() {
        val snaps = ArrayDeque(listOf(
            CredentialChangeSnapshot(9L, 0, 1, CredentialOutcome.CANCELLED, 0, 0L),
            CredentialChangeSnapshot(9L, 0, 2, CredentialOutcome.CLEANUP_UNCERTAIN, 0, 0L),
        ))
        var terminal: Int? = null
        lateinit var relay: NativePasscodeChangeRelay
        relay = NativePasscodeChangeRelay(
            ticket = 9L,
            nowMs = { 100L },
            apply = { if ((it.effects and LifecycleEffect.CREDENTIAL_CHANGED) != 0) relay.nativeChanged() },
            backend = object : PasscodeChangeBackend {
                override fun snapshot(ticket: Long) = snaps.removeFirst()
                override fun ackAction(ticket: Long, revision: Int, nowMs: Long) =
                    LifecycleResult(effects = LifecycleEffect.CREDENTIAL_CHANGED, status = VaultStatusCode.OK)
                override fun cancel(ticket: Long, reason: Int, nowMs: Long) =
                    LifecycleResult(status = VaultStatusCode.OK)
            },
            onTerminal = { terminal = it },
        )
        relay.dispatch()
        assertEquals(CredentialOutcome.CLEANUP_UNCERTAIN, terminal)
    }

    @Test fun passcodeChangeRelayDefersTerminalWhileReleasePendingOrRetryDelaySet() {
        val snaps = ArrayDeque(listOf(
            CredentialChangeSnapshot(10L, 0, 1, CredentialOutcome.COMPLETED_CHANGED, CredentialFlag.RELEASE_PENDING, 0L),
            CredentialChangeSnapshot(10L, 0, 2, CredentialOutcome.COMPLETED_CHANGED, 0, 250L),
            CredentialChangeSnapshot(10L, 0, 3, CredentialOutcome.COMPLETED_CHANGED, 0, 0L),
        ))
        var terminal: Int? = null
        val relay = NativePasscodeChangeRelay(
            ticket = 10L,
            nowMs = { 100L },
            apply = {},
            backend = object : PasscodeChangeBackend {
                override fun snapshot(ticket: Long) = snaps.removeFirst()
                override fun ackAction(ticket: Long, revision: Int, nowMs: Long) =
                    LifecycleResult(status = VaultStatusCode.OK)
                override fun cancel(ticket: Long, reason: Int, nowMs: Long) =
                    LifecycleResult(status = VaultStatusCode.OK)
            },
            onTerminal = { terminal = it },
        )
        relay.dispatch()
        assertEquals(null, terminal)
        relay.dispatch()
        assertEquals(null, terminal)
        relay.dispatch()
        assertEquals(CredentialOutcome.COMPLETED_CHANGED, terminal)
    }
}
