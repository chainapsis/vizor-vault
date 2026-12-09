package com.keplr.vizor.vault

import java.nio.ByteBuffer
import org.junit.Assert.*
import org.junit.Test

class SessionTransitionsTest {
    @Test fun nativePacketRequiresTheExactLayoutAndKnownMetadata() {
        val packet = ByteBuffer.allocate(48).putInt(0).putInt(8).putLong(42)
            .putLong(3).putLong(4).putLong(5).putInt(1).putInt(0).array()
        val result = checkNotNull(SessionTransitionResult.decode(packet))
        assertEquals(42L, result.ticket)
        assertEquals(5L, result.walletEpoch)
        assertTrue(result.changed)
        assertTrue(result.closePending)
        assertNull(SessionTransitionResult.decode(null))
        for (size in listOf(0, 47, 49)) assertNull(SessionTransitionResult.decode(ByteArray(size)))
        for ((offset, value) in listOf(0 to 99, 4 to 64, 40 to 2, 44 to 1)) {
            val invalid = packet.copyOf()
            ByteBuffer.wrap(invalid).putInt(offset, value)
            assertNull(SessionTransitionResult.decode(invalid))
        }
        ByteBuffer.wrap(packet).putLong(8, -1)
        assertNull(SessionTransitionResult.decode(packet))
    }

    @Test fun storageUseRunsBetweenTheExactNativePermitCalls() {
        val calls = mutableListOf<Pair<Int, Long>>()
        val selection = SessionSelection(SessionTransitionDriver { command, now, ticket ->
            assertEquals(17L, now)
            calls.add(command to ticket)
            SessionTransitionResult(0, 0, ticket = if (command == SessionCommand.ADMISSION_BEGIN) 42 else 0)
        }, { 17 }, {}, { true })
        val value = selection.admit({
            assertEquals(listOf(SessionCommand.ADMISSION_BEGIN to 0L), calls)
            "owned resource"
        }, { fail("Unexpected rollback") })
        assertEquals("owned resource", value)
        assertEquals(listOf(SessionCommand.ADMISSION_BEGIN to 0L, SessionCommand.ADMISSION_END to 42L), calls)
    }

    @Test fun refusedAdmissionNeverAcquiresAnOsResource() {
        val selection = SessionSelection(SessionTransitionDriver { _, _, _ ->
            SessionTransitionResult(4, SessionCommand.LOCK_PENDING)
        }, { 0 }, {}, { true })
        val failure = assertThrows(VaultFailure::class.java) {
            selection.admit({ fail("A refused permit cannot acquire a resource") }, {})
        }
        assertEquals(VaultFailureCode.BUSY, failure.code)
    }

    @Test fun anUnconfirmedPermitReleaseRollsBackTheAcquiredResource() {
        var rolledBack: Any? = null
        val resource = Any()
        val selection = SessionSelection(SessionTransitionDriver { command, _, _ ->
            if (command == SessionCommand.ADMISSION_BEGIN) SessionTransitionResult(0, 0, ticket = 7)
            else SessionTransitionResult.unavailable()
        }, { 0 }, {}, { true })
        assertThrows(VaultFailure::class.java) {
            selection.admit<Any>({ resource }, { rolledBack = it })
        }
        assertSame(resource, rolledBack)
    }

    @Test fun aThrowingOsAcquisitionStillReleasesItsExactPermit() {
        val ended = mutableListOf<Long>()
        val selection = SessionSelection(SessionTransitionDriver { command, _, ticket ->
            if (command == SessionCommand.ADMISSION_END) ended.add(ticket)
            SessionTransitionResult(0, 0, ticket = 9)
        }, { 0 }, {}, { true })
        assertThrows(IllegalStateException::class.java) {
            selection.admit<Any>({ throw IllegalStateException("fixture") }, {})
        }
        assertEquals(listOf(9L), ended)
    }
}
