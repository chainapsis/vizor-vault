package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class PrivateWorkEffectsTest {
    @Test fun expiredJoinFaultsOnlyItsUndrainedSnapshotWithoutForgingEndReceipts() {
        val work = TestPrivateWork()
        val effects = PrivateWorkEffects { work }
        val held = effects.begin(RustPrivateWork.CREDENTIAL) {}!!
        var replies = 0
        val expire = effects.applyRetirementsAndJoin { clean -> assertFalse(clean); replies++ }
        val later = effects.begin(RustPrivateWork.SETUP) {}!!
        expire(); expire()
        assertEquals(1, replies)
        assertTrue(work.faulted)
        assertEquals(setOf(held.ticket, later.ticket), work.pending)
        held.end(confirmed = true); later.end(confirmed = true)
        assertEquals(1, replies)
        assertTrue(work.pending.isEmpty())
    }

    @Test fun exactRetirementKeepsDebtUntilTheResourceReceipt() {
        val work = TestPrivateWork()
        val effects = PrivateWorkEffects { work }
        var retired = 0
        val first = effects.begin(RustPrivateWork.SECRET_REVEAL) { retired++ }!!
        val second = effects.begin(RustPrivateWork.SIGNING_ROUND) { error("Not retired") }!!
        work.retirements[first.ticket] = PrivateWorkRetirement.INACTIVE
        effects.applyRetirements(); effects.applyRetirements()
        assertEquals(1, retired)
        assertEquals(setOf(first.ticket, second.ticket), work.pending)
        first.end(confirmed = true)
        first.end(confirmed = true)
        assertEquals(setOf(second.ticket), work.pending)
        assertFalse(work.faulted)
    }

    @Test fun transferMovesTheExactEffectWithoutAnAdmissionGap() {
        val work = TestPrivateWork()
        val effects = PrivateWorkEffects { work }
        val deliveries = mutableListOf<String>()
        val owner = effects.begin(RustPrivateWork.UNIFIED_SCAN) { deliveries.add("neutral") }!!
        assertTrue(owner.transfer { deliveries.add("selected") })
        assertEquals(setOf(owner.ticket), work.pending)
        work.retirements[owner.ticket] = PrivateWorkRetirement.BACKGROUND
        effects.applyRetirements()
        assertEquals(listOf("selected"), deliveries)
        assertFalse(owner.transfer { deliveries.add("late") })
        owner.end(confirmed = true)
        assertTrue(work.pending.isEmpty())
    }

    @Test fun phaseFailureWithoutARetirementReceiptFaultsAndConceals() {
        val work = TestPrivateWork()
        val bridge = object : PrivateWork by work {
            override fun phase(ticket: Long, phase: PrivateWorkPhase) = false
        }
        val effects = PrivateWorkEffects { bridge }
        val deliveries = mutableListOf<PrivateWorkRetirement>()
        val owner = effects.begin(RustPrivateWork.SETUP) { deliveries.add(it) }!!
        assertFalse(owner.phase(PrivateWorkPhase.RETAINED))
        assertEquals(listOf(PrivateWorkRetirement.UNKNOWN), deliveries)
        assertTrue(work.faulted)
        assertTrue(owner.ticket in work.pending)
    }

    @Test fun callbackFailureDoesNotSkipAnotherExactRetirement() {
        val work = TestPrivateWork()
        val effects = PrivateWorkEffects { work }
        var secondRetired = false
        val first = effects.begin(RustPrivateWork.CREDENTIAL) { throw IllegalStateException() }!!
        val second = effects.begin(RustPrivateWork.SETUP) { secondRetired = true }!!
        work.retirements[first.ticket] = PrivateWorkRetirement.LOCK
        work.retirements[second.ticket] = PrivateWorkRetirement.LOCK
        effects.applyRetirements()
        assertTrue(secondRetired)
        assertTrue(work.faulted)
        assertEquals(2, work.pending.size)
    }

    @Test fun reentrantCleanupDoesNotDeliverAnEffectToAnEndedOwner() {
        val work = TestPrivateWork()
        val effects = PrivateWorkEffects { work }
        lateinit var second: PrivateWorkRegistration
        var stale = false
        val first = effects.begin(RustPrivateWork.SIGNING_ROUND) { second.end(confirmed = true) }!!
        second = effects.begin(RustPrivateWork.UNIFIED_SCAN) { stale = true }!!
        work.retirements[first.ticket] = PrivateWorkRetirement.LOCK
        work.retirements[second.ticket] = PrivateWorkRetirement.LOCK
        effects.applyRetirements()
        assertFalse(stale)
        assertEquals(setOf(first.ticket), work.pending)
    }

    @Test fun failedCleanupOrUnknownReceiptLatchesTheSharedFault() {
        for (unknown in listOf(false, true)) {
            val work = TestPrivateWork()
            val effects = PrivateWorkEffects { work }
            var retired: PrivateWorkRetirement? = null
            val owner = effects.begin(RustPrivateWork.SECRET_REVEAL) { retired = it }!!
            if (unknown) {
                work.pending.remove(owner.ticket)
                effects.applyRetirements()
                assertEquals(PrivateWorkRetirement.UNKNOWN, retired)
            } else owner.end(confirmed = false)
            assertTrue(work.faulted)
            assertNull(effects.begin(RustPrivateWork.CREDENTIAL) {})
        }
    }
}
