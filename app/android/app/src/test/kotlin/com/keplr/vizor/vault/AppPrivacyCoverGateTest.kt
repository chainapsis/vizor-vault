package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class AppPrivacyCoverGateTest {
    @Test fun completedSetupPublishesNoNewCoverOrSelectionRetirement() {
        val f = Fixture(AppPrivacyState.EMPTY); f.ready()
        val before = f.current; val protected = f.protected
        f.gate.testOperationSettlement(AppPrivacyState.OPEN, true)
        assertFalse(f.gate.held)
        assertEquals(before.copy(state = AppPrivacyState.OPEN), f.current)
        assertEquals(protected, f.protected)
        assertTrue(f.events.isEmpty())
    }
    @Test fun setupSettlementPreservesHeldBackgroundAndFailureProtection() {
        for (state in listOf(AppPrivacyState.OPEN, AppPrivacyState.UNAVAILABLE, AppPrivacyState.LOCK_UNCONFIRMED)) {
            val f = Fixture(AppPrivacyState.EMPTY); f.ready()
            val old = f.current
            f.gate.testOperationSettlement(state, state != AppPrivacyState.OPEN)
            assertTrue(f.gate.held)
            if (state != AppPrivacyState.OPEN) assertTrue(f.current.selectionEpoch > old.selectionEpoch)
            assertEquals("stale", f.ready(old))
            assertEquals("unsafe", f.ready(safe = false))
        }
        val held = Fixture(AppPrivacyState.EMPTY)
        val old = held.current
        held.gate.testOperationSettlement(AppPrivacyState.OPEN, true)
        assertTrue(held.gate.held)
        assertEquals(old.selectionEpoch, held.current.selectionEpoch)
        assertEquals("stale", held.ready(old))
    }

    @Test fun lockBehindPublicPinUpdatesFactWithoutInstallingAnotherPlate() {
        val f = Fixture(AppPrivacyState.OPEN)
        f.ready()
        val protections = f.protected
        f.gate.testOperationSettlement(AppPrivacyState.LOCKED, true)
        assertEquals(AppPrivacyState.LOCKED, f.current.state)
        assertEquals(listOf(f.current), f.events)
        assertFalse(f.gate.held)
        assertEquals(protections, f.protected)
    }

    @Test fun osProtectionAfterLockStartsStillRequiresItsOwnFreshFrame() {
        val f = Fixture(AppPrivacyState.OPEN)
        f.ready()
        val previous = f.current
        f.gate.requireProtection()
        f.gate.testOperationSettlement(AppPrivacyState.LOCKED, true)
        assertTrue(f.gate.held)
        assertEquals(AppPrivacyState.LOCKED, f.current.state)
        assertEquals("stale", f.ready(previous))
        assertEquals("unsafe", f.ready(safe = false))
    }
    private class Fixture(state: AppPrivacyState = AppPrivacyState.LOCKED) {
        val model = TestPrivacyDriver(state)
        var cover: Long
            get() = model.cover
            set(value) { model.cover = value }
        var selection: Long
            get() = model.selection
            set(value) { model.selection = value }
        var protected = 0
        var released = 0
        val events = mutableListOf<AppPrivacyTuple>()
        val gate = AppPrivacyCoverGate(model, { false },
            { protected++ }, { released++ }, events::add)
        init { gate.attach(); events.clear() }
        val current get() = checkNotNull(gate.current)
        fun ready(tuple: AppPrivacyTuple = current, engine: Boolean = true,
            safe: Boolean = true, secretSurfacesSafe: Boolean = true): String =
            gate.ready(tuple, { engine }, { safe }, { secretSurfacesSafe }, { false }).fields()["status"] as String

    }

    @Test fun matchingFrameReleasesPixelsOnlyAndSuccessfulUnlockCreatesNoCoverDependency() {
        val f = Fixture()
        val locked = f.current
        assertEquals("released", f.ready())
        val protections = f.protected
        f.gate.testNativeState(AppPrivacyState.OPEN)
        assertFalse(f.gate.held)
        assertEquals(protections, f.protected)
        assertEquals(locked.copy(state = AppPrivacyState.OPEN), f.current)
        assertEquals(listOf(f.current), f.events)
        assertEquals("stale", f.ready(locked))
        assertFalse(f.gate.held)
        // A same-open-vault credential/session rotation has no privacy transition.
        f.gate.testNativeState(AppPrivacyState.OPEN)
        assertEquals(1, f.events.size)
        assertEquals(1, f.released)
    }

    @Test fun inactiveSafeResumeAndCaptureStopAlwaysNeedFreshTupleWithoutPolling() {
        val f = Fixture(AppPrivacyState.OPEN)
        val original = f.current
        f.ready()
        f.gate.requireProtection()
        assertTrue(f.gate.held)
        assertEquals("stale", f.ready(original))
        assertEquals("unsafe", f.ready(safe = false))
        val inactive = f.current
        f.gate.requireProtection(force = true) // Safe resume/capture stop publication.
        assertEquals("stale", f.ready(inactive))
        assertEquals("released", f.ready())
        assertEquals(original.selectionEpoch, f.current.selectionEpoch)
        assertEquals(2, f.events.size)
    }

    @Test fun borrowSettlementSynchronouslyInvalidatesHeldProofWithoutReenteringCoverInstallation() {
        val f = Fixture(AppPrivacyState.OPEN)
        val old = f.current
        val protections = f.protected
        f.gate.wordBorrowSettled()
        assertEquals(protections, f.protected)
        assertTrue(f.current.coverEpoch > old.coverEpoch)
        assertEquals(old.selectionEpoch, f.current.selectionEpoch)
        assertEquals(listOf(f.current), f.events)
        assertEquals("stale", f.ready(old))
        assertTrue(f.gate.held)
        assertEquals("released", f.ready())
        val settled = f.current
        f.gate.wordBorrowSettled()
        assertEquals("Ordinary W close adds no cover or epoch", settled, f.current)
        assertFalse(f.gate.held)
    }

    @Test fun faultGuidanceCannotUseOldOpenProofAndDoesNotClearNativeFaultState() {
        val f = Fixture(AppPrivacyState.OPEN)
        val open = f.current
        f.ready()
        f.gate.testNativeState(AppPrivacyState.LOCK_UNCONFIRMED, selectionRetired = true)
        val fault = f.current
        assertTrue(fault.coverEpoch > open.coverEpoch && fault.selectionEpoch > open.selectionEpoch)
        assertEquals("stale", f.ready(open))
        assertEquals("unsafe", f.ready(secretSurfacesSafe = false))
        assertEquals("unsafe", f.ready(safe = false))
        assertEquals("released", f.ready())
        assertEquals(AppPrivacyState.LOCK_UNCONFIRMED, f.current.state)
        assertFalse(f.gate.held)
    }

    @Test fun foreignEngineCannotReleaseOrForceCoverOverCurrentSuccessor() {
        val f = Fixture(AppPrivacyState.OPEN)
        f.ready()
        val protections = f.protected
        val tuple = f.current
        assertEquals("unsafe", f.ready(engine = false, safe = false))
        assertFalse(f.gate.held)
        assertEquals(tuple, f.current)
        assertEquals(protections, f.protected)
        // A current adapter discovering a missed OS unsafe fact covers first.
        assertEquals("stale", f.ready(safe = false))
        assertTrue(f.gate.held)
        assertTrue(f.current.coverEpoch > tuple.coverEpoch)
    }

    @Test fun selectionReplacementFencesPreviouslyMatchingProofEvenWhenStateStaysOpen() {
        val f = Fixture(AppPrivacyState.OPEN)
        val old = f.current
        f.ready()
        f.gate.testNativeState(AppPrivacyState.OPEN, selectionRetired = true)
        assertTrue(f.gate.held)
        assertEquals("stale", f.ready(old))
        assertEquals("released", f.ready())
    }

    @Test fun generationOverflowStaysCoveredAndRejectsPreviouslyValidReady() {
        val f = Fixture()
        val old = f.current
        f.cover = Long.MAX_VALUE
        f.gate.requireProtection(force = true)
        assertTrue(f.gate.held)
        assertEquals("unsafe", f.ready(old))
        assertEquals(0, f.released)
        assertTrue(f.events.isEmpty())
    }
}
