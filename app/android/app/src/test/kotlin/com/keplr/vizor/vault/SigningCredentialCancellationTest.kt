package com.keplr.vizor.vault

import android.os.Looper
import java.lang.reflect.Proxy
import javax.crypto.Cipher
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** Actual credential cancellation -> protected cleanup -> adapter rollback, with synthetic native state. */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35], shadows = [LockTestDictionaryBridge::class])
class SigningCredentialCancellationTest {
    @Before fun bindNativeIdentity() {
        LockTestDictionaryBridge.__staticInitializer__()
        LockTestDictionaryBridge.selectedCredential = byteArrayOf(1) + ByteArray(16) { 3 }
    }

    private class Fixture : AutoCloseable {
        val scheduler = RoundScheduler()
        val native = SyntheticVaultNative()
        val round = RoundNativeFake()
        val gate = AndroidVaultStorageGate()
        val storage = gate.reserveOwner()
        var foreground = true
        var driver = newChild("1")
        val steps get() = driver.steps
        var comparisons = 0
        var finishes = 0
        var duringFinish: () -> Unit = {}
        var releases = 0
        val outcomes = mutableListOf<Result<Map<String, Any?>>>()
        val id = "ab".repeat(32)
        val coordinator = AndroidVaultCoordinator({
            Proxy.newProxyInstance(VaultProtectedStore::class.java.classLoader,
                arrayOf(VaultProtectedStore::class.java)) { _, called, arguments ->
                check(called.name == "prepareRoundSigning")
                object : VaultSelectedRead {
                    override val cipher: Cipher get() = error("No OS cipher before credential")
                    override fun finish(authenticated: Cipher?, lifetime: AndroidVaultLifetime,
                        ticket: AndroidVaultLifetime.Ticket): ByteArray = error("No generic read")
                    override fun finishWithPasscode(passcode: ByteArray, lifetime: AndroidVaultLifetime,
                        ticket: AndroidVaultLifetime.Ticket): ByteArray = error("No legacy credential path")
                    override fun prepareWithCredential(credential: ByteArray, lifetime: AndroidVaultLifetime,
                        ticket: AndroidVaultLifetime.Ticket): VaultCredentialAttempt =
                        error("Rust owns credential verification")
                    override fun acceptGrant(grant: ByteArray, lifetime: AndroidVaultLifetime,
                        ticket: AndroidVaultLifetime.Ticket): ByteArray {
                        lifetime.requireActive(ticket)
                        comparisons++
                        finishes++
                        duringFinish()
                        round.signed = true
                        return round.pair.copyOf()
                    }
                    override fun close() { releases++ }
                }
            } as VaultProtectedStore
        }, AndroidRustAdmission(), scheduler,
            Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, method, arguments ->
                if (method.name in sessionMethods) testSessionReply(arguments) else error("No native session read") } as VaultNativeSessions,
            { storage }, {}, nativeAccess = native, passcodePresenter = AndroidWalletPasscodePresenter(),
            biometricPresenter = object : WalletBiometricPresenter {
                override fun captureSigningAuthorization() = WalletSigningAuthorization(
                    WalletCredentialBinding(WalletCredentialMethod.PIN, ByteArray(16) { 3 }), WalletSigningPolicy.CREDENTIAL)
                override fun isConfigured(binding: WalletCredentialBinding) = false
                override fun present(binding: WalletCredentialBinding,
                    completed: (AndroidVaultBiometrics.Outcome) -> Unit): AutoCloseable = error("No biometric before credential")
            }, credentialOwner = { driver.owner })
        val adapter = roundCoordinator(scheduler, round, foreground = { foreground }, jsonDecoder = round::decode,
            sign = coordinator::finishRound)
        lateinit var review: Map<String, Any?>

        init {
            round.cancelApproval = { coordinator.endApproval(VaultFailureCode.CANCELLED) }
            coordinator.resume()
            val alias = adapter.startRound(id).getOrThrow().handle
            assertTrue(adapter.scanFrame(alias, byteArrayOf(1)).getOrThrow().complete)
            assertTrue(adapter.cameraStopped(alias))
            adapter.acknowledgeRoundHidden(id, alias) { review = it.getOrThrow() }
            scheduler.drain()
        }

        private fun newChild(digit: String): NativeCredentialTestDriver {
            val created = NativeCredentialTestDriver(digit.repeat(64))
            created.stagedCommit = true
            created.workerDispatch = { task -> scheduler.worker(task) }
            created.mainDispatch = { task -> scheduler.main(task) }
            return created
        }

        fun finish() {
            adapter.finishRound(id, review["reviewId"] as String, review["binding"] as String) { result ->
                outcomes += result
                driver.complete(result.map { Unit })
            }
            drain()
            assertTrue(steps.last() is CredentialOperationStep.Need)
        }

        fun drain() {
            scheduler.drain(); shadowOf(Looper.getMainLooper()).idle(); scheduler.drain()
        }

        fun retry() { driver = newChild("2"); finish() }

        override fun close() {
            adapter.terminateRound(id) {}
            drain()
            storage.close()
            LockTestDictionaryBridge.selectedCredential?.fill(0)
            LockTestDictionaryBridge.selectedCredential = null
        }
    }

    @Test fun explicitCredentialCancelRestoresTheSameReview() = Fixture().use { f ->
        f.finish()
        f.driver.owner.revoke {}
        f.drain()
        assertEquals(VaultFailureCode.CANCELLED, (f.outcomes.single().exceptionOrNull() as VaultFailure).code)
        assertTrue("Explicit Cancel must return to the frozen review", f.adapter.hasOwner)
        assertEquals(1, f.round.rollbacks)
        assertEquals(0, f.round.terminals)
        assertEquals(0, f.comparisons)
        assertEquals(1, f.releases)
        f.retry()
        assertEquals(2, f.round.approvals)
    }

    @Test fun revokeBeforeFinishPreventsPublication() = Fixture().use { f ->
        f.finish()
        f.driver.submit()
        f.driver.owner.revoke(f.steps::add)
        f.drain()
        assertEquals(0, f.finishes)
        assertEquals(1, f.round.rollbacks)
        assertEquals(0, f.round.terminals)
        assertEquals("cancelled", (f.steps.last() as CredentialOperationStep.Done).outcome)
    }

    @Test fun revokeDuringFinishWaitsForTheSameDurableReceipt() = checkCommittedRevoke(true)
    @Test fun revokeBetweenPublicationAndMainDeliveryKeepsResponse() = checkCommittedRevoke(false)

    private fun checkCommittedRevoke(during: Boolean) = Fixture().use { f ->
        f.finish()
        f.driver.submit()
        if (during) f.duringFinish = { f.driver.owner.revoke(f.steps::add) }
        else f.duringFinish = { f.scheduler.main { f.driver.owner.revoke(f.steps::add) } }
        f.drain()
        assertEquals(1, f.finishes)
        assertEquals(1, f.releases)
        assertEquals("response", f.outcomes.single().getOrThrow()["phase"])
        assertEquals(3, f.steps.size)
        assertSame(f.steps[1], f.steps[2])
        assertEquals("completed", (f.steps.last() as CredentialOperationStep.Done).outcome)
        assertEquals(0, f.round.rollbacks)
        assertEquals(0, f.round.terminals)
        assertTrue(f.adapter.hasOwner)
        assertTrue(f.adapter.hasSigningDisplay(f.id))
    }

    @Test fun captureStillTerminatesWhileExplicitRevokeWaitsOnFinish() = Fixture().use { f ->
        f.finish()
        f.driver.submit()
        f.duringFinish = {
            f.driver.owner.revoke(f.steps::add)
            f.driver.owner.retire("capture")
        }
        f.drain()
        assertEquals(1, f.round.terminals)
        assertTrue(f.outcomes.single().isFailure)
        assertFalse(f.adapter.hasOwner)
    }

    @Test fun approvalExpiryRestoresReviewWithAnOpenKeypad() = Fixture().use { f ->
        f.finish()
        f.scheduler.advance(3_600_000)
        f.drain()
        assertTrue("Only Rust closes the window", f.outcomes.isEmpty())
        f.coordinator.endApproval(VaultFailureCode.EXPIRED)
        f.drain()
        assertEquals(VaultFailureCode.EXPIRED, (f.outcomes.single().exceptionOrNull() as VaultFailure).code)
        assertEquals(1, f.round.rollbacks)
        assertTrue(f.adapter.hasSigningDisplay(f.id))
        assertEquals(0, f.comparisons)
    }

    @Test fun expiredCredentialRollsBackBeforeFreshApproval() = Fixture().use { f ->
        assertTrue(f.adapter.hasSigningDisplay(f.id))
        f.finish()
        assertFalse(f.adapter.hasSigningDisplay(f.id))
        f.driver.owner.retire("expired")
        f.drain()
        assertEquals(VaultFailureCode.EXPIRED, (f.outcomes.single().exceptionOrNull() as VaultFailure).code)
        assertEquals(1, f.round.rollbacks)
        assertTrue(f.adapter.hasSigningDisplay(f.id))
        assertEquals(0, f.comparisons)
        f.scheduler.advance(1_000)
        f.retry()
        assertEquals(2, f.round.approvals)
    }

    @Test fun nativeRevocationCannotBorrowTheExplicitCancelRollbackException() {
        for (reason in listOf("background", "capture", "lock", "selectionReplaced", "detached")) {
            LockTestDictionaryBridge.selectedCredential = byteArrayOf(1) + ByteArray(16) { 3 }
            Fixture().use { f ->
                f.finish()
                if (reason == "background") f.foreground = false
                f.driver.owner.retire(reason)
                f.drain()
                assertEquals(1, f.round.terminals)
                assertEquals(0, f.round.rollbacks)
                assertFalse(f.adapter.hasOwner)
                assertEquals(0, f.comparisons)
                assertEquals(1, f.releases)
            }
        }
    }
}
