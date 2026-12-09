package com.keplr.vizor.vault

import android.os.Looper
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.LooperMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
@LooperMode(LooperMode.Mode.PAUSED)
class CredentialSecurityOwnerTest {
    private class Fixture(purpose: WalletPasscodePurpose = WalletPasscodePurpose.UNLOCK,
        canRewind: Boolean = false) : AutoCloseable {
        val operation = "1".repeat(64)
        var current = true
        var safe = true
        var clock = 0L
        var deadline: Long? = null
        var autoCleanup = true
        var cancellations = 0
        var revocations = 0
        var nonce = 0
        val challenges = mutableListOf<CredentialOperationStep.Need>()
        val nativeCopies = mutableListOf<ByteArray>()
        val adoptedSources = mutableListOf<ByteArray>()
        val replies = mutableListOf<(Result<ByteArray?>) -> Unit>()
        val completed = mutableListOf<Result<ByteArray?>>()
        val rewoundDeadlines = mutableListOf<Long?>()
        var cleanup: ((Result<Unit>) -> Unit)? = null
        val owner = CredentialSecurityOwner(CredentialSecurityRequest(operation, purpose, WalletCredentialMethod.PIN,
            { current }, { deadline }, attempt = { bytes, reply ->
                adoptedSources += bytes; nativeCopies += bytes.copyOf(); replies += reply
            }, cancel = { done ->
                cancellations++
                if (autoCleanup) done(Result.success(Unit)) else cleanup = done
            }, currentAccepted = { deadline = clock + 1_000 },
            rewound = if (canRewind) { retained -> rewoundDeadlines.add(retained); Unit } else null,
            completed = completed::add),
            { safe }, challenges::add, { revocations++ }, now = { clock }, random = { bytes -> bytes.fill((++nonce).toByte()) })
        init { owner.start() }
        fun command(method: WalletCredentialMethod = WalletCredentialMethod.PIN, commit: Boolean = false,
            primary: ByteArray = byteArrayOf(49, 50, 51, 52, 53, 54), token: ByteArray? = null) =
            CredentialOperationCommand.Submit(operation, token ?: challenges.last().fields()["token"] as ByteArray,
                method, primary, if (commit && method == WalletCredentialMethod.PASSWORD) primary.copyOf() else null, commit)
        fun submit(commit: Boolean = false, primary: ByteArray = byteArrayOf(49, 50, 51, 52, 53, 54)) =
            owner.submit(command(commit = commit, primary = primary))
        fun idle() { shadowOf(Looper.getMainLooper()).idle() }
        override fun close() {
            autoCleanup = true
            owner.close(); cleanup?.invoke(Result.success(Unit)); idle()
            nativeCopies.forEach { it.fill(0) }
            completed.forEach { it.getOrNull()?.fill(0) }
        }
    }

    @Test fun replayAndConcurrentSubmissionCannotCompareTwiceAndBorrowedSourceIsErasedAfterAdoption() {
        Fixture().use { f ->
            val first = f.command()
            val replay = first.token.copyOf()
            assertNull(f.owner.submit(first))
            assertTrue(first.primary.all { it == 0.toByte() } && first.token.all { it == 0.toByte() })
            assertTrue(f.adoptedSources.single().all { it == 0.toByte() })
            assertTrue(f.nativeCopies.single().any { it != 0.toByte() })
            assertEquals(CredentialOperationFailure.BUSY, f.owner.submit(f.command(token = replay)))
            f.replies.single()(Result.success(null)); f.idle()
            assertEquals(1, f.completed.size)
            assertFalse(f.owner.hasPrivateWork)
            assertEquals(1, f.nativeCopies.size)
        }
    }

    @Test fun nativePinCandidateNeedsMatchingConfirmationBeforeAnyDurableAttempt() {
        Fixture(WalletPasscodePurpose.SET).use { f ->
            f.submit(commit = true)
            assertEquals("confirm", f.challenges.last().purpose)
            assertTrue(f.replies.isEmpty())
            f.submit(commit = true, primary = byteArrayOf(54, 53, 52, 51, 50, 49))
            assertEquals("set", f.challenges.last().purpose)
            assertEquals("confirmationMismatch", f.challenges.last().feedback)
            assertTrue(f.replies.isEmpty())
            f.submit(commit = true); f.submit(commit = true)
            assertEquals(1, f.replies.size)
            f.replies.single()(Result.success(null)); f.idle()
            assertTrue(f.completed.single().isSuccess)
        }
    }

    @Test fun currentToSetRetainsOriginalGrantDeadlineAndRejectsProviderRenewal() {
        Fixture(WalletPasscodePurpose.OLD_PASSCODE).use { f ->
            assertEquals("current", f.challenges.last().purpose)
            f.submit(); f.replies.single()(Result.success(null)); f.idle()
            assertEquals("set", f.challenges.last().purpose)
            assertEquals(1_000L, f.deadline)
            f.clock = 900
            f.submit(commit = true)
            assertEquals("confirm", f.challenges.last().purpose)
            f.deadline = 2_000 // A later UI/owner step cannot renew the original grant.
            f.submit(commit = true); f.idle()
            assertEquals(1, f.replies.size)
            assertEquals(VaultFailureCode.EXPIRED, (f.completed.single().exceptionOrNull() as VaultFailure).code)
        }
    }

    @Test fun wrongCommitPhaseAndWrongStoredMethodDenyWithoutComparison() {
        for (wrongPhase in listOf(true, false)) Fixture(WalletPasscodePurpose.REAUTHORIZE).use { f ->
            val command = if (wrongPhase) f.command(commit = true) else
                f.command(method = WalletCredentialMethod.PASSWORD, primary = "PublicFixture1!".toByteArray())
            assertNull(f.owner.submit(command)); f.idle()
            assertTrue(f.replies.isEmpty())
            assertEquals(VaultFailureCode.DENIED, (f.completed.single().exceptionOrNull() as VaultFailure).code)
            assertEquals(1, f.cancellations)
        }
    }

    @Test fun nativeBackoffRefusesEarlyComparisonAndResumeDoesNotResubmit() {
        Fixture().use { f ->
            f.submit()
            f.replies.single()(Result.failure(VaultFailure(VaultFailureCode.PASSCODE_MISMATCH, waitMs = 1_000)))
            f.idle()
            val token = f.challenges.last().fields()["token"] as ByteArray
            assertEquals(1_000L, f.challenges.last().remainingDelayMs)
            assertEquals("mismatch", f.challenges.last().feedback)
            f.submit()
            assertEquals(1, f.replies.size)
            assertEquals(CredentialOperationFailure.STALE_OPERATION, f.owner.submit(f.command(token = token)))
            f.clock = 1_000; f.owner.resume()
            assertEquals(1, f.replies.size)
            f.submit()
            assertEquals(2, f.replies.size)
        }
    }

    @Test fun temporaryInactivePreservesUnusedTokenAndTerminalResultDoesNotWaitForPrivacyReadiness() {
        Fixture().use { f ->
            val token = f.challenges.last().fields()["token"] as ByteArray
            f.safe = false; f.owner.resume()
            assertEquals(1, f.challenges.size)
            assertTrue(f.owner.hasPrivateWork)
            f.safe = true
            assertNull(f.owner.submit(f.command(token = token)))
            f.safe = false
            f.replies.single()(Result.success(null)); f.idle()
            assertTrue(f.completed.single().isSuccess)
            assertEquals(0, f.cancellations)
        }
    }

    @Test fun biometricCancellationIssuesExplicitRetryAfterSafeReturnWithoutAutomaticComparison() {
        Fixture().use { f ->
            f.submit()
            var allowed = false
            f.owner.prepareBiometrics { allowed = it }
            assertTrue(allowed)
            f.safe = false
            f.replies.single()(Result.failure(VaultFailure(VaultFailureCode.CANCELLED))); f.idle()
            assertEquals(1, f.challenges.size)
            f.safe = true; f.owner.resume()
            assertEquals("biometricCancelled", f.challenges.last().feedback)
            assertEquals(1, f.replies.size)
            assertTrue(f.completed.isEmpty())
            f.submit(); assertEquals(2, f.replies.size)
        }
    }

    @Test fun biometricLockoutAndUnavailableKeepDistinctRetryGuidanceAndRequireFreshSubmission() {
        for ((code, feedback) in listOf(
            VaultFailureCode.BIOMETRICS_LOCKED_OUT to "biometricsLockedOut",
            VaultFailureCode.UNAVAILABLE to "biometricsUnavailable",
        )) Fixture().use { f ->
            f.submit()
            f.owner.prepareBiometrics { assertTrue(it) }
            f.replies.single()(Result.failure(VaultFailure(code))); f.idle()
            assertEquals(feedback, f.challenges.last().feedback)
            assertEquals(1, f.replies.size)
            assertTrue(f.completed.isEmpty())
            f.submit()
            assertEquals(2, f.replies.size)
        }
    }

    @Test fun cancellationRetainsWorkerBorrowUntilRealDrainAndWipesLateResult() {
        Fixture().use { f ->
            f.autoCleanup = false
            f.submit(); f.owner.close()
            assertEquals(1, f.revocations)
            assertTrue(f.completed.isEmpty())
            assertTrue(f.nativeCopies.single().any { it != 0.toByte() })
            val late = ByteArray(32) { 7 }
            f.replies.single()(Result.success(late)); f.idle()
            assertTrue(late.all { it == 0.toByte() })
            assertTrue(f.completed.isEmpty())
            f.nativeCopies.single().fill(0)
            f.cleanup!!(Result.success(Unit)); f.idle()
            assertEquals(VaultFailureCode.CANCELLED, (f.completed.single().exceptionOrNull() as VaultFailure).code)
            assertFalse(f.owner.hasPrivateWork)
        }
    }

    @Test fun duplicateCallbackAliasCannotEraseFirstOwnedResultBeforeItsDelivery() {
        Fixture(WalletPasscodePurpose.REAUTHORIZE).use { f ->
            f.submit()
            val native = ByteArray(32) { 7 }
            f.replies.single()(Result.success(native))
            f.replies.single()(Result.success(native))
            assertTrue(native.all { it == 0.toByte() })
            f.idle()
            assertArrayEquals(ByteArray(32) { 7 }, f.completed.single().getOrThrow())
            assertEquals(1, f.completed.size)
        }
    }

    @Test fun localUnlockMethodChoiceUsesOriginalTokenAndOnlyOneNativeSubmission() {
        Fixture().use { f ->
            val token = f.challenges.single().fields()["token"] as ByteArray
            assertNull(f.owner.submit(f.command(method = WalletCredentialMethod.PASSWORD,
                primary = "PublicFixture1!".toByteArray(), token = token)))
            assertEquals(1, f.challenges.size)
            assertEquals(1, f.replies.size)
            f.replies.single()(Result.success(null)); f.idle()
            assertTrue(f.completed.single().isSuccess)
        }
    }

    @Test fun replacedNativeOwnerCannotConsumeItsOldChallengeOrStartComparison() {
        Fixture(WalletPasscodePurpose.REAUTHORIZE).use { f ->
            f.current = false
            f.submit(); f.idle()
            assertTrue(f.replies.isEmpty())
            assertEquals(1, f.cancellations)
            assertTrue(f.completed.single().isFailure)
            assertFalse(f.owner.hasPrivateWork)
        }
    }

    @Test fun uncertainCancellationCleanupCannotBecomeOrdinaryCancelledSuccess() {
        Fixture().use { f ->
            f.autoCleanup = false
            f.owner.close()
            assertTrue(f.completed.isEmpty())
            f.cleanup!!(Result.failure(VaultFailure(VaultFailureCode.STORAGE))); f.idle()
            assertEquals(VaultFailureCode.STORAGE, (f.completed.single().exceptionOrNull() as VaultFailure).code)
            assertFalse(f.owner.hasPrivateWork)
        }
    }

    @Test fun confirmChildRewindErasesCandidateAndPreservesOriginalParentDeadline() {
        Fixture(WalletPasscodePurpose.OLD_PASSCODE, canRewind = true).use { f ->
            f.submit(); f.replies.single()(Result.success(null)); f.idle()
            assertEquals(1_000L, f.deadline)
            f.submit(commit = true)
            assertEquals("confirm", f.challenges.last().purpose)
            val stale = f.command(commit = true)
            f.clock = 900
            assertTrue(f.owner.rewindCandidate())
            assertEquals(listOf(1_000L), f.rewoundDeadlines)
            assertEquals(0, f.cancellations)
            assertTrue(f.completed.isEmpty())
            assertFalse(f.owner.hasPrivateWork)
            assertFalse(f.owner.rewindCandidate())
            assertEquals(CredentialOperationFailure.STALE_OPERATION, f.owner.submit(stale))
            assertEquals(1, f.replies.size)
        }
        Fixture(WalletPasscodePurpose.SET, canRewind = true).use { f ->
            assertFalse(f.owner.rewindCandidate())
            f.submit(commit = true)
            assertTrue(f.owner.rewindCandidate())
            assertEquals(listOf<Long?>(null), f.rewoundDeadlines)
            assertEquals(0, f.cancellations)
        }
    }
}
