package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class ProtectedActionDeadlineTest {


    @Test fun protectedActionsKeepTheirFiniteCapAndRejectOverflow() {
        assertEquals(301_000L, protectedActionDeadline(1_000))
        assertEquals(120_000L, VaultLimits.CLEANUP_MS)
        assertEquals(121_000L, protectedActionDeadline(1_000, VaultLimits.CLEANUP_MS))
        assertEquals(1_100L, protectedActionDeadline(1_000, 100))
        assertNull(protectedActionDeadline(1_000, 0))
        assertNull(protectedActionDeadline(1_000, 300_001))
        assertNull(protectedActionDeadline(-1))
        assertNull(protectedActionDeadline(Long.MAX_VALUE))
    }






}
