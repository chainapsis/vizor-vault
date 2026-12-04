package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class SecretCredentialLeaseTest {
    private fun rendered(lease: SecretCredentialLease, surface: String) =
        lease.identity.fields() + mapOf("surface" to surface, "rendered" to true)

    private fun activate(lease: SecretCredentialLease) {
        assertTrue(lease.presented(rendered(lease, "pin"), "pin"))
        assertTrue(lease.beginActivation())
        assertTrue(lease.activated(lease.identity.fields() + ("accepted" to true)))
    }

    @Test fun noSubmissionBeforeBothFrameAndNativeActivation() {
        val lease = SecretCredentialLease(11, 2)
        assertFalse(lease.adopt(lease.identity))
        assertFalse(lease.beginActivation())
        assertFalse(lease.presented(rendered(lease, "pin") + ("extra" to true), "pin"))
        assertFalse(lease.presented(rendered(lease, "password"), "pin"))
        assertTrue(lease.presented(rendered(lease, "pin"), "pin"))
        assertFalse(lease.adopt(lease.identity))
        assertTrue(lease.beginActivation())
        assertFalse(lease.activated(lease.identity.fields() + ("accepted" to false)))
        assertFalse(lease.adopt(lease.identity))
        assertTrue(lease.activated(lease.identity.fields() + ("accepted" to true)))
        assertTrue(lease.adopt(lease.identity))
        assertFalse(lease.adopt(lease.identity))
    }

    @Test fun everyRetryNeedsHiddenAckAndAFreshActivatedRevision() {
        val lease = SecretCredentialLease(11, 2)
        activate(lease)
        val old = lease.identity
        assertTrue(lease.adopt(old))
        assertNull(lease.presentNext())
        lease.conceal()
        assertFalse(lease.hidden(old.fields() + mapOf("surface" to "hidden", "rendered" to true)))
        assertTrue(lease.hidden(rendered(lease, "hidden")))
        assertFalse(lease.hidden(rendered(lease, "hidden")))
        assertNotNull(lease.presentNext())
        assertTrue(lease.identity.revision > old.revision)
        assertFalse(lease.adopt(old))
        assertFalse(lease.adopt(lease.identity))
        activate(lease)
        assertTrue(lease.adopt(lease.identity))
    }

    @Test fun hiddenPublicAndRealNativeHandoffAreAllRequiredBeforeRelease() {
        for (nativeFirst in listOf(false, true)) {
            val lease = SecretCredentialLease(11, 2)
            activate(lease)
            lease.conceal()
            if (nativeFirst) lease.nativeHandoffCompleted()
            assertNull(lease.beginRelease())
            lease.publicOpaqueFrameAccepted()
            assertNull(lease.beginRelease())
            assertTrue(lease.hidden(rendered(lease, "hidden")))
            if (!nativeFirst) {
                assertNull(lease.beginRelease())
                lease.nativeHandoffCompleted()
            }
            assertNotNull(lease.beginRelease())
            assertFalse(lease.released(rendered(lease, "hidden")))
            assertTrue(lease.released(rendered(lease, "released")))
            assertFalse(lease.released(rendered(lease, "released")))
            assertNull(lease.conceal())
        }
    }

    @Test fun nativeOpaqueSuccessorCanReplacePublicWaitingButNotHiddenAck() {
        val lease = SecretCredentialLease(11, 2)
        activate(lease)
        lease.nativeHandoffCompleted()
        lease.nativeOpaqueSuccessorInstalled()
        assertNull(lease.beginRelease())
        lease.conceal()
        assertTrue(lease.hidden(rendered(lease, "hidden")))
        assertNull(lease.beginRelease())
        lease.nativeOpaqueSuccessorInstalled()
        assertNotNull(lease.beginRelease())
    }

    @Test fun replacementConcealInvalidatesOldHiddenAckAndRetirementIsTerminal() {
        val lease = SecretCredentialLease(11, 2)
        activate(lease)
        lease.conceal()
        val stale = rendered(lease, "hidden")
        lease.conceal()
        assertFalse(lease.hidden(stale))
        lease.retire()
        assertFalse(lease.hidden(rendered(lease, "hidden")))
        assertFalse(lease.adopt(lease.identity))
        assertNull(lease.presentNext())
        assertNull(lease.beginRelease())
    }
}
