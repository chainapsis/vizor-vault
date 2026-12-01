package com.keplr.vizor.vault

import java.util.concurrent.Executor
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class WalletFlowTest {
    @Test fun rejectedAuthorizationCleanupDispatchErasesAndBlocksCustodyExactlyOnce() {
        val authorization = ByteArray(32) { 8 }
        var blocks = 0
        val results = mutableListOf<Result<Unit>>()

        releaseWalletFlowAuthorization(
            authorization,
            worker = Executor { throw IllegalStateException("rejected") },
            cancelAuthorization = { error("Rejected work must not reach native cancellation") },
            blockCustody = { blocks++ },
            completed = results::add,
        )

        assertTrue(authorization.all { it == 0.toByte() })
        assertEquals(1, blocks)
        assertEquals(VaultFailureCode.STORAGE, (results.single().exceptionOrNull() as VaultFailure).code)
    }

    @Test fun refusedAuthorizationCleanupErasesAndBlocksCustody() {
        val authorization = ByteArray(32) { 9 }
        var blocks = 0
        var result: Result<Unit>? = null

        releaseWalletFlowAuthorization(
            authorization,
            worker = Executor { command -> command.run() },
            cancelAuthorization = { false },
            blockCustody = { blocks++ },
            completed = { result = it },
        )

        assertTrue(authorization.all { it == 0.toByte() })
        assertEquals(1, blocks)
        assertEquals(VaultFailureCode.STORAGE, (result?.exceptionOrNull() as VaultFailure).code)
    }

    @Test fun passcodeChangeRetriesRetainTheOriginalAuthorizationDeadline() {
        val original = walletFlowAuthorizationDeadline(step = 3, retained = null, now = 1_000L)

        assertEquals(121_000L, original)
        assertEquals(original, walletFlowAuthorizationDeadline(step = 4, retained = original, now = 2_000L))
        assertEquals(original, walletFlowAuthorizationDeadline(step = 4, retained = original, now = 120_999L))
    }

    @Test fun completedUnlockStillRequiresAvailableNativeViewingStatus() {
        AndroidViewingBootstrapState.removed()
        try {
            publishWalletFlowBootstrapOutcome(
                purpose = 1,
                outcome = Result.success(Unit),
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
                VaultFailureCode.UNAVAILABLE,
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
                VaultFailureCode.UNAVAILABLE,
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
                VaultFailureCode.UNAVAILABLE,
                AndroidViewingBootstrapState.classify(nativeStatus = 1),
            )
        } finally {
            AndroidViewingBootstrapState.removed()
        }
    }
}
