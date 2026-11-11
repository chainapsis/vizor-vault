package com.chainapsis.seal

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class WalletFlowTest {
    @Test fun setupOutcomeNeverPublishesViewingReadinessAfterItsConfirmedLock() {
        AndroidViewingBootstrapState.removed()
        try {
            publishWalletFlowBootstrapOutcome(
                purpose = 1,
                outcome = Result.success(AndroidWalletFlowOutcome.SETUP),
            )
            assertEquals(
                VaultFailureCode.AUTHENTICATION_REQUIRED,
                AndroidViewingBootstrapState.classify(nativeStatus = 1),
            )

            publishWalletFlowBootstrapOutcome(
                purpose = 1,
                outcome = Result.success(AndroidWalletFlowOutcome.COMPLETED),
            )
            assertEquals(
                VaultFailureCode.UNAVAILABLE,
                AndroidViewingBootstrapState.classify(nativeStatus = 1),
            )
        } finally {
            AndroidViewingBootstrapState.removed()
        }
    }

    @Test fun unlockExitAttemptsLockEvenWhenAuthorizationRetirementFails() {
        AndroidViewingBootstrapState.removed()
        val authorization = ByteArray(32) { 7 }
        val calls = mutableListOf<String>()
        try {
            val result = releaseWalletFlowNative(
                authorization,
                lockSelectedWallet = true,
                cancelAuthorization = {
                    calls += "cancel"
                    false
                },
                lockWallet = {
                    calls += "lock"
                    true
                },
                now = { 1_000L },
                pause = {},
            )
            assertTrue(result.isFailure)
            assertEquals(listOf("cancel", "lock"), calls)
            assertTrue(authorization.all { it == 0.toByte() })
            assertEquals(
                VaultFailureCode.AUTHENTICATION_REQUIRED,
                AndroidViewingBootstrapState.classify(nativeStatus = 1),
            )
        } finally {
            AndroidViewingBootstrapState.removed()
        }
    }

    @Test fun unlockExitRetriesLockAndPublishesSuccessOnlyAfterItCompletes() {
        AndroidViewingBootstrapState.removed()
        val authorization = ByteArray(32) { 9 }
        var time = 1_000L
        var locks = 0
        try {
            val result = releaseWalletFlowNative(
                authorization,
                lockSelectedWallet = true,
                cancelAuthorization = { true },
                lockWallet = { ++locks >= 3 },
                now = { time },
                pause = { time += it },
            )
            assertTrue(result.isSuccess)
            assertEquals(3, locks)
            assertTrue(authorization.all { it == 0.toByte() })
            assertEquals(
                VaultFailureCode.AUTHENTICATION_REQUIRED,
                AndroidViewingBootstrapState.classify(nativeStatus = 1),
            )
        } finally {
            AndroidViewingBootstrapState.removed()
        }
    }

    @Test fun selectedKeyWithoutViewingIsFullyLockedBeforeAnotherUnlockCanStart() {
        AndroidViewingBootstrapState.ready()
        val entry = VaultInspectContract.nativeEntry(
            viewingFailure = VaultFailureCode.UNAVAILABLE,
            selectedWalletReady = true,
        )
        val calls = mutableListOf<String>()
        try {
            assertEquals(VaultInspectContract.NativeEntry.LOCK_THEN_UNLOCK, entry)
            val locked = releaseWalletFlowNative(
                authorization = ByteArray(0),
                lockSelectedWallet = true,
                cancelAuthorization = {
                    calls += "cancel"
                    true
                },
                lockWallet = {
                    calls += "lock"
                    true
                },
                now = { 1_000L },
                pause = {},
            )
            assertTrue(locked.isSuccess)
            assertEquals(listOf("cancel", "lock"), calls)
            assertEquals(
                VaultFailureCode.AUTHENTICATION_REQUIRED,
                AndroidViewingBootstrapState.classify(nativeStatus = 1),
            )
        } finally {
            AndroidViewingBootstrapState.removed()
        }
    }
}
