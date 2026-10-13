package com.chainapsis.seal

import org.junit.Assert.*
import org.junit.Test

class CameraPermissionTest {
    private fun busy(body: () -> Unit) {
        try { body(); fail("Expected exclusion while the OS prompt is pending") }
        catch (failure: VaultFailure) { assertEquals(VaultFailureCode.BUSY, failure.code) }
    }

    @Test fun backgroundReportsOnceButDuplicateRequestsCannotReleaseTheSystemPrompt() {
        val storage = AndroidVaultStorageGate()
        val permission = AndroidCameraPermissionGate(storage)
        val replies = mutableListOf<Boolean>()
        val ticket = permission.reserve(replies::add)
        permission.background(); permission.background()
        assertEquals(listOf(false), replies)
        busy { permission.reserve { fail("A second request must not be admitted") } }
        busy { storage.reserveRemoval() }
        busy { storage.reserveOwner() }
        assertTrue(permission.complete(ticket.requestCode, true))
        assertEquals(listOf(false), replies)
        storage.reserveRemoval().close()
        assertFalse(storage.hasCleanupFault)
    }

    @Test fun staleAndDuplicateCallbacksPreserveAReplacementPrompt() {
        val storage = AndroidVaultStorageGate()
        val permission = AndroidCameraPermissionGate(storage)
        val replies = mutableListOf<Boolean>()
        val old = permission.reserve(replies::add)
        assertTrue(permission.complete(old.requestCode, false))
        val current = permission.reserve(replies::add)
        assertNotEquals(old.requestCode, current.requestCode)
        assertFalse(permission.complete(old.requestCode, true))
        busy { storage.reserveRemoval() }
        assertTrue(permission.complete(current.requestCode, true))
        assertFalse(permission.complete(current.requestCode, false))
        assertEquals(listOf(false, true), replies)
        storage.reserveRemoval().close()
    }

    @Test fun lostPermissionReplyDoesNotPoisonCustodyOrReleaseDuringItsCallback() {
        for (background in listOf(false, true)) {
            val storage = AndroidVaultStorageGate()
            val permission = AndroidCameraPermissionGate(storage)
            val ticket = permission.reserve {
                busy { storage.reserveRemoval() }
                throw IllegalStateException("Synthetic detached callback")
            }
            if (background) { permission.background(); busy { storage.reserveRemoval() } }
            assertTrue(permission.complete(ticket.requestCode, false))
            assertFalse(storage.hasCleanupFault)
            storage.reserveOwner().close()
        }
    }

    @Test fun destructionClosesOnlyItsOwnReservationAndNeverRepliesTwice() {
        val storage = AndroidVaultStorageGate()
        val oldActivity = AndroidCameraPermissionGate(storage)
        val replies = mutableListOf<Boolean>()
        val old = oldActivity.reserve(replies::add)
        oldActivity.background(); oldActivity.destroy(); oldActivity.destroy()
        val replacement = storage.reserveOwner()
        assertFalse(oldActivity.complete(old.requestCode, true))
        assertTrue(replacement.isCurrent)
        assertEquals(listOf(false), replies)
        assertFalse(storage.hasCleanupFault)
        replacement.close()
    }

    @Test fun aForeignActivityCannotReplaceOrCancelThePendingPermissionOwner() {
        val storage = AndroidVaultStorageGate()
        val first = AndroidCameraPermissionGate(storage)
        val second = AndroidCameraPermissionGate(storage)
        val ticket = first.reserve {}
        busy { second.reserve {} }
        second.background(); second.destroy()
        assertFalse(second.complete(ticket.requestCode, false))
        busy { storage.reserveRemoval() }
        first.complete(ticket.requestCode, true)
        storage.reserveRemoval().close()
    }

    @Test fun aRejectedPermissionRequestCannotReleaseAProtectedSession() {
        val storage = AndroidVaultStorageGate()
        val protected = storage.reserveOwner()
        val child = protected.acquireUse()
        val permission = AndroidCameraPermissionGate(storage)
        busy { permission.reserve {} }
        permission.background(); permission.destroy()
        assertTrue(protected.isCurrent)
        busy { storage.reserveRemoval() }
        child.close(); protected.close()
        storage.reserveRemoval().close()
    }
}
