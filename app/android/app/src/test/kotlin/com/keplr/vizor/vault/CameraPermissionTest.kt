package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class CameraPermissionTest {
    private fun busy(body: () -> Unit) {
        try { body(); fail("Expected exclusion while the OS prompt is pending") }
        catch (failure: VaultFailure) { assertEquals(VaultFailureCode.BUSY, failure.code) }
    }

    @Test fun onlyAnArmedUnexpiredTicketCanLaunchOrOwnLifecycleHints() {
        val storage = AndroidVaultStorageGate()
        var now = 1_000L
        val permission = AndroidCameraPermissionGate(storage) { now }
        val first = permission.reserve {}

        assertFalse(permission.markLaunched(first.requestCode))
        assertTrue(permission.arm(first.requestCode))
        assertTrue(permission.markLaunched(first.requestCode))
        assertTrue(permission.consumeExpectedUserLeaveHint())
        assertTrue(permission.complete(first.requestCode, false))

        val expired = permission.reserve {}
        assertTrue(permission.arm(expired.requestCode))
        now += AndroidCameraPermissionGate.ARM_WINDOW_MS
        assertFalse(permission.markLaunched(expired.requestCode))
        assertFalse(permission.consumeExpectedUserLeaveHint())
        assertFalse(permission.pauseForSystemPrompt())
        assertTrue(permission.expire(expired.requestCode))
        assertFalse(permission.fail(expired.requestCode))
        storage.reserveRemoval().close()
    }

    @Test fun exactLaunchedPromptPauseDefersItsCallbackUntilResume() {
        val storage = AndroidVaultStorageGate()
        val permission = AndroidCameraPermissionGate(storage)
        val replies = mutableListOf<Result<Boolean>>()
        val ticket = permission.reserve(replies::add)

        assertTrue(permission.arm(ticket.requestCode))
        assertFalse(permission.pauseForSystemPrompt())
        assertFalse(permission.markLaunched(ticket.requestCode + 1))
        assertTrue(permission.markLaunched(ticket.requestCode))
        assertTrue(permission.pauseForSystemPrompt())
        assertTrue(permission.complete(ticket.requestCode, true))
        assertTrue(replies.isEmpty())
        busy { storage.reserveRemoval() }

        assertTrue(permission.resumeFromSystemPrompt())
        assertFalse(permission.resumeFromSystemPrompt())
        assertEquals(listOf(true), replies.map { it.getOrThrow() })
        storage.reserveRemoval().close()
    }

    @Test fun exactLaunchedPromptConsumesOnlyItsFirstUserLeaveHintBeforePause() {
        val storage = AndroidVaultStorageGate()
        val permission = AndroidCameraPermissionGate(storage)
        val replies = mutableListOf<Result<Boolean>>()
        val ticket = permission.reserve(replies::add)

        assertTrue(permission.arm(ticket.requestCode))
        assertFalse(permission.consumeExpectedUserLeaveHint())
        assertTrue(permission.markLaunched(ticket.requestCode))
        assertTrue(permission.consumeExpectedUserLeaveHint())
        assertFalse(permission.consumeExpectedUserLeaveHint())
        assertTrue(permission.pauseForSystemPrompt())
        assertFalse(permission.consumeExpectedUserLeaveHint())
        assertTrue(permission.complete(ticket.requestCode, true))
        assertTrue(replies.isEmpty())
        assertTrue(permission.resumeFromSystemPrompt())
        assertEquals(listOf(true), replies.map { it.getOrThrow() })
        assertFalse(permission.consumeExpectedUserLeaveHint())
        storage.reserveRemoval().close()
    }

    @Test fun secondPauseRevokesTheConsumedPromptAuthority() {
        val storage = AndroidVaultStorageGate()
        val permission = AndroidCameraPermissionGate(storage)
        val replies = mutableListOf<Result<Boolean>>()
        val ticket = permission.reserve(replies::add)
        assertTrue(permission.arm(ticket.requestCode))
        assertTrue(permission.markLaunched(ticket.requestCode))
        assertTrue(permission.pauseForSystemPrompt())
        assertTrue(permission.complete(ticket.requestCode, true))

        assertFalse(permission.pauseForSystemPrompt())
        permission.background()
        assertFalse(permission.resumeFromSystemPrompt())
        assertEquals(1, replies.size)
        assertEquals(
            VaultFailureCode.INACTIVE,
            (replies.single().exceptionOrNull() as VaultFailure).code,
        )
        storage.reserveRemoval().close()
    }

    @Test fun actualBackgroundRevokesADeferredPermissionResult() {
        val storage = AndroidVaultStorageGate()
        val permission = AndroidCameraPermissionGate(storage)
        val replies = mutableListOf<Result<Boolean>>()
        val ticket = permission.reserve(replies::add)
        assertTrue(permission.arm(ticket.requestCode))
        assertTrue(permission.markLaunched(ticket.requestCode))
        assertTrue(permission.pauseForSystemPrompt())
        assertTrue(permission.complete(ticket.requestCode, true))

        permission.background()
        assertFalse(permission.resumeFromSystemPrompt())
        assertEquals(1, replies.size)
        assertEquals(
            VaultFailureCode.INACTIVE,
            (replies.single().exceptionOrNull() as VaultFailure).code,
        )
        storage.reserveRemoval().close()
    }

    @Test fun resumedPromptKeepsExclusionUntilItsLaterCallback() {
        val storage = AndroidVaultStorageGate()
        val permission = AndroidCameraPermissionGate(storage)
        val replies = mutableListOf<Result<Boolean>>()
        val ticket = permission.reserve(replies::add)
        assertTrue(permission.arm(ticket.requestCode))
        assertTrue(permission.markLaunched(ticket.requestCode))
        assertTrue(permission.pauseForSystemPrompt())
        assertTrue(permission.resumeFromSystemPrompt())
        assertTrue(replies.isEmpty())
        busy { storage.reserveRemoval() }

        assertTrue(permission.complete(ticket.requestCode, true))
        assertEquals(listOf(true), replies.map { it.getOrThrow() })
        storage.reserveRemoval().close()
    }

    @Test fun staleLaunchAndCallbackCannotPreserveOrReleaseAReplacement() {
        val storage = AndroidVaultStorageGate()
        val permission = AndroidCameraPermissionGate(storage)
        val old = permission.reserve {}
        assertTrue(permission.arm(old.requestCode))
        assertTrue(permission.markLaunched(old.requestCode))
        assertTrue(permission.fail(old.requestCode))

        val current = permission.reserve {}
        assertFalse(permission.markLaunched(old.requestCode))
        assertFalse(permission.pauseForSystemPrompt())
        assertFalse(permission.complete(old.requestCode, true))
        busy { storage.reserveRemoval() }
        assertTrue(permission.complete(current.requestCode, false))
        storage.reserveRemoval().close()
    }

    @Test fun backgroundReportsOnceButDuplicateRequestsCannotReleaseTheSystemPrompt() {
        val storage = AndroidVaultStorageGate()
        val permission = AndroidCameraPermissionGate(storage)
        val replies = mutableListOf<Result<Boolean>>()
        val ticket = permission.reserve(replies::add)
        permission.background(); permission.background()
        assertEquals(1, replies.size)
        assertEquals(VaultFailureCode.INACTIVE, (replies.single().exceptionOrNull() as VaultFailure).code)
        busy { permission.reserve { fail("A second request must not be admitted") } }
        busy { storage.reserveRemoval() }
        busy { storage.reserveOwner() }
        assertTrue(permission.complete(ticket.requestCode, true))
        assertEquals(1, replies.size)
        assertEquals(VaultFailureCode.INACTIVE, (replies.single().exceptionOrNull() as VaultFailure).code)
        storage.reserveRemoval().close()
        assertFalse(storage.hasCleanupFault)
    }

    @Test fun staleAndDuplicateCallbacksPreserveAReplacementPrompt() {
        val storage = AndroidVaultStorageGate()
        val permission = AndroidCameraPermissionGate(storage)
        val replies = mutableListOf<Result<Boolean>>()
        val old = permission.reserve(replies::add)
        assertTrue(permission.complete(old.requestCode, false))
        val current = permission.reserve(replies::add)
        assertNotEquals(old.requestCode, current.requestCode)
        assertFalse(permission.complete(old.requestCode, true))
        busy { storage.reserveRemoval() }
        assertTrue(permission.complete(current.requestCode, true))
        assertFalse(permission.complete(current.requestCode, false))
        assertEquals(listOf(false, true), replies.map { it.getOrThrow() })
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
        val replies = mutableListOf<Result<Boolean>>()
        val old = oldActivity.reserve(replies::add)
        oldActivity.background(); oldActivity.destroy(); oldActivity.destroy()
        val replacement = storage.reserveOwner()
        assertFalse(oldActivity.complete(old.requestCode, true))
        assertTrue(replacement.isCurrent)
        assertEquals(1, replies.size)
        assertEquals(VaultFailureCode.INACTIVE, (replies.single().exceptionOrNull() as VaultFailure).code)
        assertFalse(storage.hasCleanupFault)
        replacement.close()
    }

    @Test fun launchFailureIsNotPermissionDenialAndRetiresOnlyItsExactReservation() {
        val storage = AndroidVaultStorageGate()
        val permission = AndroidCameraPermissionGate(storage)
        val replies = mutableListOf<Result<Boolean>>()
        val ticket = permission.reserve(replies::add)
        assertTrue(permission.fail(ticket.requestCode))
        assertEquals(VaultFailureCode.UNAVAILABLE, (replies.single().exceptionOrNull() as VaultFailure).code)
        val current = permission.reserve(replies::add)
        assertFalse(permission.fail(ticket.requestCode))
        busy { storage.reserveRemoval() }
        permission.complete(current.requestCode, false)
        assertEquals(false, replies.last().getOrThrow())
        storage.reserveOwner().close()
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
