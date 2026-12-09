package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class AppPrivacyCoverGateTest {
    @Test fun completedSetupPublishesNoNewCoverOrSelectionRetirement() {
        val f = Fixture(AppPrivacyState.EMPTY); f.ready()
        val before = f.gate.current; val protected = f.protected
        f.gate.observeOperationSettlement(AppPrivacyState.OPEN, true)
        assertFalse(f.gate.held)
        assertEquals(before.copy(state = AppPrivacyState.OPEN), f.gate.current)
        assertEquals(protected, f.protected)
        assertTrue(f.events.isEmpty())
    }
    @Test fun setupSettlementPreservesHeldBackgroundAndFailureProtection() {
        for (state in listOf(AppPrivacyState.OPEN, AppPrivacyState.UNAVAILABLE, AppPrivacyState.LOCK_UNCONFIRMED)) {
            val f = Fixture(AppPrivacyState.EMPTY); f.ready()
            val old = f.gate.current
            f.gate.observeOperationSettlement(state, state != AppPrivacyState.OPEN)
            assertTrue(f.gate.held)
            if (state != AppPrivacyState.OPEN) assertTrue(f.gate.current.selectionEpoch > old.selectionEpoch)
            assertEquals("stale", f.ready(old))
            assertEquals("unsafe", f.ready(safe = false))
        }
        val held = Fixture(AppPrivacyState.EMPTY)
        val old = held.gate.current
        held.gate.observeOperationSettlement(AppPrivacyState.OPEN, true)
        assertTrue(held.gate.held)
        assertEquals(old.selectionEpoch, held.gate.current.selectionEpoch)
        assertEquals("stale", held.ready(old))
    }

    @Test fun lockBehindPublicPinUpdatesFactWithoutInstallingAnotherPlate() {
        val f = Fixture(AppPrivacyState.OPEN)
        f.ready()
        val protections = f.protected
        f.gate.observeOperationSettlement(AppPrivacyState.LOCKED, true)
        assertEquals(AppPrivacyState.LOCKED, f.gate.current.state)
        assertFalse(f.gate.held)
        assertEquals(protections, f.protected)
    }

    @Test fun osProtectionAfterLockStartsStillRequiresItsOwnFreshFrame() {
        val f = Fixture(AppPrivacyState.OPEN)
        f.ready()
        val previous = f.gate.current
        f.gate.requireProtection()
        f.gate.observeOperationSettlement(AppPrivacyState.LOCKED, true)
        assertTrue(f.gate.held)
        assertEquals(AppPrivacyState.LOCKED, f.gate.current.state)
        assertEquals("stale", f.ready(previous))
        assertEquals("unsafe", f.ready(safe = false))
    }
    private class Fixture(state: AppPrivacyState = AppPrivacyState.LOCKED) {
        var cover = 1L
        var selection = 1L
        var protected = 0
        var released = 0
        val events = mutableListOf<AppPrivacyTuple>()
        val gate = AppPrivacyCoverGate(AppPrivacyTuple(cover, selection, state),
            { Math.addExact(cover, 1).also { cover = it } },
            { Math.addExact(selection, 1).also { selection = it } },
            { protected++ }, { released++ }, events::add)
        fun ready(tuple: AppPrivacyTuple = gate.current, engine: Boolean = true,
            safe: Boolean = true, secretSurfacesSafe: Boolean = true): String =
            gate.ready(tuple, engine, safe, secretSurfacesSafe).fields()["status"] as String
    }

    @Test fun matchingFrameReleasesPixelsOnlyAndSuccessfulUnlockCreatesNoCoverDependency() {
        val f = Fixture()
        val locked = f.gate.current
        assertEquals("released", f.ready())
        val protections = f.protected
        f.gate.nativeState(AppPrivacyState.OPEN)
        assertFalse(f.gate.held)
        assertEquals(protections, f.protected)
        assertEquals(locked.copy(state = AppPrivacyState.OPEN), f.gate.current)
        assertEquals(listOf(f.gate.current), f.events)
        assertEquals("stale", f.ready(locked))
        assertFalse(f.gate.held)
        // A same-open-vault credential/session rotation has no privacy transition.
        f.gate.nativeState(AppPrivacyState.OPEN)
        assertEquals(1, f.events.size)
        assertEquals(1, f.released)
    }

    @Test fun inactiveSafeResumeAndCaptureStopAlwaysNeedFreshTupleWithoutPolling() {
        val f = Fixture(AppPrivacyState.OPEN)
        val original = f.gate.current
        f.ready()
        f.gate.requireProtection()
        assertTrue(f.gate.held)
        assertEquals("stale", f.ready(original))
        assertEquals("unsafe", f.ready(safe = false))
        val inactive = f.gate.current
        f.gate.requireProtection() // Safe resume/capture stop publication.
        assertEquals("stale", f.ready(inactive))
        assertEquals("released", f.ready())
        assertEquals(original.selectionEpoch, f.gate.current.selectionEpoch)
        assertEquals(2, f.events.size)
    }

    @Test fun borrowSettlementSynchronouslyInvalidatesHeldProofWithoutReenteringCoverInstallation() {
        val f = Fixture(AppPrivacyState.OPEN)
        val old = f.gate.current
        val protections = f.protected
        f.gate.wordBorrowSettled()
        assertEquals(protections, f.protected)
        assertTrue(f.gate.current.coverEpoch > old.coverEpoch)
        assertEquals(old.selectionEpoch, f.gate.current.selectionEpoch)
        assertEquals(listOf(f.gate.current), f.events)
        assertEquals("stale", f.ready(old))
        assertTrue(f.gate.held)
        assertEquals("released", f.ready())
        val settled = f.gate.current
        f.gate.wordBorrowSettled()
        assertEquals("Ordinary W close adds no cover or epoch", settled, f.gate.current)
        assertFalse(f.gate.held)
    }

    @Test fun faultGuidanceCannotUseOldOpenProofAndDoesNotClearNativeFaultState() {
        val f = Fixture(AppPrivacyState.OPEN)
        val open = f.gate.current
        f.ready()
        f.gate.nativeState(AppPrivacyState.LOCK_UNCONFIRMED, selectionRetired = true)
        val fault = f.gate.current
        assertTrue(fault.coverEpoch > open.coverEpoch && fault.selectionEpoch > open.selectionEpoch)
        assertEquals("stale", f.ready(open))
        assertEquals("unsafe", f.ready(secretSurfacesSafe = false))
        assertEquals("unsafe", f.ready(safe = false))
        assertEquals("released", f.ready())
        assertEquals(AppPrivacyState.LOCK_UNCONFIRMED, f.gate.current.state)
        assertFalse(f.gate.held)
    }

    @Test fun foreignEngineCannotReleaseOrForceCoverOverCurrentSuccessor() {
        val f = Fixture(AppPrivacyState.OPEN)
        f.ready()
        val protections = f.protected
        val tuple = f.gate.current
        assertEquals("unsafe", f.ready(engine = false, safe = false))
        assertFalse(f.gate.held)
        assertEquals(tuple, f.gate.current)
        assertEquals(protections, f.protected)
        // A current adapter discovering a missed OS unsafe fact covers first.
        assertEquals("stale", f.ready(safe = false))
        assertTrue(f.gate.held)
        assertTrue(f.gate.current.coverEpoch > tuple.coverEpoch)
    }

    @Test fun selectionReplacementFencesPreviouslyMatchingProofEvenWhenStateStaysOpen() {
        val f = Fixture(AppPrivacyState.OPEN)
        val old = f.gate.current
        f.ready()
        f.gate.nativeState(AppPrivacyState.OPEN, selectionRetired = true)
        assertTrue(f.gate.held)
        assertEquals("stale", f.ready(old))
        assertEquals("released", f.ready())
    }

    @Test fun generationOverflowStaysCoveredAndRejectsPreviouslyValidReady() {
        val f = Fixture()
        val old = f.gate.current
        f.cover = Long.MAX_VALUE
        f.gate.requireProtection()
        assertTrue(f.gate.held)
        assertEquals("unsafe", f.ready(old))
        assertEquals(0, f.released)
        assertTrue(f.events.isEmpty())
    }
}
