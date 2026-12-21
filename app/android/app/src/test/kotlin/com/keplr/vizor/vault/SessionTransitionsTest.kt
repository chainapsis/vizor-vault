package com.keplr.vizor.vault

import java.io.File
import java.nio.ByteBuffer
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class SessionTransitionsTest {
    @Test fun nativePacketRequiresTheExactLayoutAndKnownMetadata() {
        val packet = ByteBuffer.allocate(40).putInt(0).putInt(8).putLong(42)
            .putLong(3).putLong(4).putLong(5).array()
        val result = checkNotNull(SessionTransitionResult.decode(packet))
        assertEquals(42L, result.ticket)
        assertEquals(5L, result.walletEpoch)
        assertTrue(result.closePending)
        assertNull(SessionTransitionResult.decode(null))
        for (size in listOf(0, 39, 41)) assertNull(SessionTransitionResult.decode(ByteArray(size)))
        for ((offset, value) in listOf(0 to 99, 4 to 64)) {
            val invalid = packet.copyOf()
            ByteBuffer.wrap(invalid).putInt(offset, value)
            assertNull(SessionTransitionResult.decode(invalid))
        }
        ByteBuffer.wrap(packet).putLong(8, -1)
        assertNull(SessionTransitionResult.decode(packet))
    }

    @Test fun aLifecyclePacketNeedsItsExactLayoutAndALostOneFailsClosed() {
        val result = LifecycleResult.decode(ByteBuffer.allocate(36).putInt(0).putInt(1).putInt(0).putInt(2)
            .putInt(3).putLong(4).putLong(5).array())
        assertEquals(listOf(1L, 2L, 3L, 4L, 5L),
            listOf(result.effects.toLong(), result.reply.toLong(), result.flags.toLong(), result.ticket, result.wakeMs))
        for (packet in listOf(null, ByteArray(31), ByteArray(32), ByteArray(33), ByteArray(35), ByteArray(37)))
            assertSame(LifecycleResult.lost, LifecycleResult.decode(packet))
    }

    @Test fun selectedMailboxFlagSurvivesTheLifecyclePacketDecoder() {
        val packet = ByteBuffer.allocate(36)
            .putInt(0)
            .putInt(0).putInt(DirtyOwner.UNIFIED_FLOW)
            .putInt(0)
            .putInt(LifecycleFlag.SELECTED_MAILBOX)
            .putLong(7L)
            .putLong(0L)
            .array()
        val result = LifecycleResult.decode(packet)
        assertEquals(0, result.status)
        assertEquals(DirtyOwner.UNIFIED_FLOW, result.dirtyOwners)
        assertEquals(0, result.reply)
        assertEquals(8, LifecycleFlag.SELECTED_MAILBOX)
        assertEquals(LifecycleFlag.SELECTED_MAILBOX, result.flags)
        assertEquals(7L, result.ticket)
        assertEquals(0L, result.wakeMs)
    }

    @Test fun admissionNamesAndRepliesMatchTheSharedRustContract() {
        val contract = JSONObject(File("../../../fixtures/app/admission_v1.json").readText())
        fun numbers(table: String) = contract.getJSONObject(table).let { rows -> rows.keys().asSequence().associateWith(rows::getInt) }
        fun String.constant() = replace(Regex("([A-Z])"), "_$1").uppercase()
        assertEquals(numbers("purposes").mapKeys { it.key.constant() }, Admit.entries.associate { it.name to it.raw })
        assertEquals(numbers("facts"), mapOf("foreground" to AdmissionFact.FOREGROUND,
            "cleanupFault" to AdmissionFact.CLEANUP_FAULT, "root" to AdmissionFact.ROOT,
            "operation" to AdmissionFact.OPERATION,
            "presentation" to AdmissionFact.PRESENTATION, "stale" to AdmissionFact.STALE))
        val kinds = numbers("workKinds")
        val refusals = mapOf("ok" to null, "storage" to VaultFailureCode.STORAGE,
            "inactive" to VaultFailureCode.INACTIVE, "busy" to VaultFailureCode.BUSY)
        val cases = contract.getJSONArray("cases")
        for (index in 0 until cases.length()) {
            val case = cases.getJSONObject(index)
            val purpose = Admit.valueOf(case.getString("purpose").constant())
            val code = numbers("decisions").getValue(case.getString("decision"))
            val work = if (case.isNull("work")) 0 else 1 shl kinds.getValue(case.getString("work"))
            val selection = SessionSelection(object : SessionTransitionDriver {
                override fun call(command: Int, ticket: Long) = SessionTransitionResult(0, 0)
                override fun admission(purpose: Int, facts: Int) = code.also {
                    // The JVM fake must agree with the decision Rust recorded.
                    assertEquals(case.toString(), it, scriptedAdmission(purpose, facts, call(SessionCommand.STATE, 0), work))
                }
            }) { true }
            assertEquals(case.toString(), refusals.getValue(case.getString("decision")),
                selection.refusal(purpose, case.getInt("facts")))
        }
    }

    @Test fun anUnreadableAdmissionReplyFailsClosedAndAnExpiredReturnIsInactive() {
        fun selection(reply: () -> Int, admitted: Boolean = true) = SessionSelection(object : SessionTransitionDriver {
            override fun call(command: Int, ticket: Long) = SessionTransitionResult(0, 0)
            override fun admission(purpose: Int, facts: Int) =
                if (facts and AdmissionFact.FOREGROUND == 0) 2 else reply()
        }) { admitted }
        for (reply in listOf({ 9 }, { error("No native library") }))
            assertEquals(VaultFailureCode.STORAGE, selection(reply).refusal(Admit.START, AdmissionFact.FOREGROUND))
        assertEquals(VaultFailureCode.INACTIVE, selection({ 0 }, false).refusal(Admit.START, AdmissionFact.FOREGROUND))
        assertNull("A read does not run the expiry check", selection({ 0 }, false).refusal(Admit.READ, AdmissionFact.FOREGROUND))
    }

    @Test fun storageUseRunsBetweenTheExactNativePermitCalls() {
        val calls = mutableListOf<Pair<Int, Long>>()
        val selection = SessionSelection(scriptedSessionDriver { command, ticket ->
            calls.add(command to ticket)
            SessionTransitionResult(0, 0, ticket = if (command == SessionCommand.ADMISSION_BEGIN) 42 else 0)
        }) { true }
        val value = selection.admit({
            assertEquals(listOf(SessionCommand.ADMISSION_BEGIN to 0L), calls)
            "owned resource"
        }, { fail("Unexpected rollback") })
        assertEquals("owned resource", value)
        assertEquals(listOf(SessionCommand.ADMISSION_BEGIN to 0L, SessionCommand.ADMISSION_END to 42L), calls)
    }

    @Test fun refusedAdmissionNeverAcquiresAnOsResource() {
        val selection = SessionSelection(scriptedSessionDriver { _, _ ->
            SessionTransitionResult(4, SessionCommand.LOCK_PENDING)
        }) { true }
        val failure = assertThrows(VaultFailure::class.java) {
            selection.admit({ fail("A refused permit cannot acquire a resource") }, {})
        }
        assertEquals(VaultFailureCode.BUSY, failure.code)
    }

    @Test fun anUnconfirmedPermitReleaseRollsBackTheAcquiredResource() {
        var rolledBack: Any? = null
        val resource = Any()
        val selection = SessionSelection(scriptedSessionDriver { command, _ ->
            if (command == SessionCommand.ADMISSION_BEGIN) SessionTransitionResult(0, 0, ticket = 7)
            else SessionTransitionResult.unavailable()
        }) { true }
        assertThrows(VaultFailure::class.java) {
            selection.admit<Any>({ resource }, { rolledBack = it })
        }
        assertSame(resource, rolledBack)
    }

    @Test fun aThrowingOsAcquisitionStillReleasesItsExactPermit() {
        val ended = mutableListOf<Long>()
        val selection = SessionSelection(scriptedSessionDriver { command, ticket ->
            if (command == SessionCommand.ADMISSION_END) ended.add(ticket)
            SessionTransitionResult(0, 0, ticket = 9)
        }) { true }
        assertThrows(IllegalStateException::class.java) {
            selection.admit<Any>({ throw IllegalStateException("fixture") }, {})
        }
        assertEquals(listOf(9L), ended)
    }
}
