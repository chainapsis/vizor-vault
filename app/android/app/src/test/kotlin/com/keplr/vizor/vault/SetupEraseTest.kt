package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class SetupEraseTest {
    @Test fun quizAloneCanConsumeTheExactReleasedFrame() {
        val request = SetupFlowRequest("fixture", 1, 10, action = "beginQuiz")
        assertTrue(request.matchesBackupRevision(12, 10, SetupFlag.WORDS_RELEASED))
        assertFalse(request.matchesBackupRevision(12, 9, SetupFlag.WORDS_RELEASED))
        assertFalse(request.matchesBackupRevision(12, 10, 0))
        assertFalse(request.copy(action = "save").matchesBackupRevision(12, 10, SetupFlag.WORDS_RELEASED))
    }

    @Test fun refusedOrUnchangedEraseStopsAndFaultsOnce() {
        for (reply in listOf(SetupOutcome.STORAGE, SetupOutcome.CLEANUP_UNCERTAIN, SetupOutcome.NONE)) {
            var reports = 0
            var faults = 0
            assertFalse(settleSetupErase(true, {
                reports++
                assertEquals(1, it)
                LifecycleResult(status = VaultStatusCode.OK, reply = reply)
            }, { false }, { faults++ }))
            assertEquals(1, reports)
            assertEquals(1, faults)
        }
    }

    @Test fun unconfirmedLocalCleanupIsNeverClean() {
        var fault = false
        assertFalse(settleSetupErase(false, {
            assertEquals(0, it)
            LifecycleResult(status = VaultStatusCode.OK)
        }, { true }, { fault = true }))
        assertTrue(fault)
        assertTrue(settleSetupErase(true, { LifecycleResult(status = VaultStatusCode.OK) }, { true }, { fail() }))
    }
}
