package com.keplr.vizor.vault

import android.os.Looper
import java.lang.reflect.Proxy
import java.nio.ByteBuffer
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
        val steps = mutableListOf<CredentialOperationStep>()
        var foreground = true
        var child = newChild("1")
        var comparisons = 0
        var finishes = 0
        var duringFinish: () -> Unit = {}
        var releases = 0
        val deadlines = mutableListOf<Long>()
        val outcomes = mutableListOf<Result<Map<String, Any?>>>()
        val id = "ab".repeat(32)
        val coordinator = AndroidVaultCoordinator({
            Proxy.newProxyInstance(VaultProtectedStore::class.java.classLoader,
                arrayOf(VaultProtectedStore::class.java)) { _, called, arguments ->
                check(called.name == "prepareRoundSigning")
                val beforeFinish = arguments[2] as Function0<*>
                val published = arguments[3] as Function0<*>
                object : VaultSelectedRead {
                    override val cipher: Cipher get() = error("No OS cipher before credential")
                    override fun finish(authenticated: Cipher?, lifetime: AndroidVaultLifetime,
                        ticket: AndroidVaultLifetime.Ticket): ByteArray = error("No generic read")
                    override fun finishWithPasscode(passcode: ByteArray, lifetime: AndroidVaultLifetime,
                        ticket: AndroidVaultLifetime.Ticket): ByteArray = error("No legacy credential path")
                    override fun prepareWithCredential(credential: ByteArray, lifetime: AndroidVaultLifetime,
                        ticket: AndroidVaultLifetime.Ticket): VaultCredentialAttempt {
                        comparisons++
                        return object : VaultCredentialAttempt {
                            override val binding = WalletCredentialBinding(WalletCredentialMethod.PIN, ByteArray(16) { 3 })
                            override fun commit(lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket): ByteArray {
                                try {
                                    beforeFinish()
                                    finishes++
                                    duringFinish()
                                    published()
                                    return round.pair.copyOf()
                                } finally { close() }
                            }
                            override fun close() = binding.close()
                        }
                    }
                    override fun close() { releases++ }
                }
            } as VaultProtectedStore
        }, AndroidRustAdmission(), scheduler,
            Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, method, arguments ->
                if (method.name == "sessionTransition") testSessionReply(arguments) else error("No native session read") } as VaultNativeSessions,
            { storage }, {}, nativeAccess = native, passcodePresenter = AndroidWalletPasscodePresenter(),
            biometricPresenter = object : WalletBiometricPresenter {
                override fun captureSigningAuthorization() = WalletSigningAuthorization(
                    WalletCredentialBinding(WalletCredentialMethod.PIN, ByteArray(16) { 3 }), WalletSigningPolicy.CREDENTIAL)
                override fun isConfigured(binding: WalletCredentialBinding) = false
                override fun present(binding: WalletCredentialBinding,
                    completed: (AndroidVaultBiometrics.Outcome) -> Unit): AutoCloseable = error("No biometric before credential")
            }, credentialOwner = { child })
        val adapter = AndroidSigningRoundAdapter(scheduler, object : SigningRoundNative by round {
            override fun rollback(lease: ByteArray): ByteArray {
                // Rust rollback_authorization accepts only the still-Authorizing lease.
                if (native.roundConceals.isNotEmpty() || native.roundTerminations.isNotEmpty()) return ByteBuffer.allocate(12).putInt(14).array()
                return round.rollback(lease)
            }
        }, object : SharedSpendProtectedAccess by coordinator {
            override fun finishRound(id: String, lease: ByteArray, requestRetire: ByteArray,
                terminal: ByteArray, deadline: Long, completion: (Result<ByteArray>) -> Unit) {
                deadlines += deadline
                coordinator.finishRound(id, lease, requestRetire, terminal, deadline, completion)
            }
        }, { foreground }, { true }, {}, {}, round::decode)
        lateinit var review: Map<String, Any?>

        init {
            coordinator.resume()
            val alias = adapter.start(id).getOrThrow().handle
            assertTrue(adapter.scanFrame(alias, byteArrayOf(1)).getOrThrow().complete)
            assertTrue(adapter.cameraStopped(alias))
            adapter.acknowledgeHidden(id, alias) { review = it.getOrThrow() }
            scheduler.drain()
        }

        private fun newChild(digit: String) = CredentialOperationOwner(PrivateWorkEffects { TestPrivateWork() }, digit.repeat(64), steps::add,
            { foreground }, { foreground }, {}, { _, _ -> }, {})

        fun finish() {
            adapter.finish(id, review["reviewId"] as String, review["binding"] as String) { result ->
                outcomes += result
                child.completed(if (result.isSuccess) "completed" else "cancelled")
            }
            drain()
            assertTrue(steps.last() is CredentialOperationStep.Need)
        }

        fun submitToWorker() {
            val need = steps.last() as CredentialOperationStep.Need
            child.submit(CredentialOperationCommand.Submit(need.operation, need.fields()["token"] as ByteArray,
                need.method, byteArrayOf(49, 50, 51, 52, 53, 54), null, false), steps::add)
            scheduler.workers.removeFirst()()
            scheduler.mains.removeFirst()()
        }

        fun drain() {
            scheduler.drain(); shadowOf(Looper.getMainLooper()).idle(); scheduler.drain()
        }

        fun retry() { child = newChild("2"); finish() }

        override fun close() {
            adapter.terminate(id) {}
            drain()
            storage.close()
            LockTestDictionaryBridge.selectedCredential?.fill(0)
            LockTestDictionaryBridge.selectedCredential = null
        }
    }

    @Test fun explicitCredentialCancelRestoresTheSameReviewAndOriginalDeadline() = Fixture().use { f ->
        f.finish()
        f.child.revoke {}
        f.drain()
        assertEquals(VaultFailureCode.CANCELLED, (f.outcomes.single().exceptionOrNull() as VaultFailure).code)
        assertTrue("Explicit Cancel must return to the frozen review", f.adapter.hasOwner)
        assertTrue(f.native.roundConceals.isEmpty())
        assertEquals(1, f.round.rollbacks)
        assertEquals(0, f.round.terminals)
        assertEquals(0, f.comparisons)
        assertEquals(1, f.releases)
        f.scheduler.advance(1_000)
        // Rust reports the original native deadline's remaining budget on retry.
        f.round.actionRemaining -= 1_000
        f.retry()
        assertEquals(2, f.round.approvals)
        assertEquals(f.deadlines.first(), f.deadlines.last())
    }

    @Test fun revokeBeforeFinishPreventsPublication() = Fixture().use { f ->
        f.finish()
        f.submitToWorker()
        f.child.revoke(f.steps::add)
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
        f.submitToWorker()
        if (during) f.duringFinish = { f.child.revoke(f.steps::add) }
        f.scheduler.workers.removeFirst()()
        if (!during) f.child.revoke(f.steps::add)
        assertEquals(1, f.steps.size)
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
        f.submitToWorker()
        f.scheduler.workers.removeFirst()()
        f.child.revoke(f.steps::add)
        f.child.retire("capture")
        f.drain()
        assertEquals(1, f.native.roundTerminations.size)
        assertTrue(f.outcomes.single().isFailure)
        assertFalse(f.adapter.hasOwner)
    }

    @Test fun approvalTimerRestoresReviewWithAnOpenKeypad() = Fixture().use { f ->
        f.finish()
        f.scheduler.advance(f.deadlines.single() - f.scheduler.clock)
        f.drain()
        assertEquals(VaultFailureCode.EXPIRED, (f.outcomes.single().exceptionOrNull() as VaultFailure).code)
        assertEquals(1, f.round.rollbacks)
        assertTrue(f.adapter.hasSigningDisplay(f.id))
        assertTrue(f.native.roundConceals.isEmpty())
        assertEquals(0, f.comparisons)
    }

    @Test fun expiredCredentialRollsBackBeforeFreshApproval() = Fixture().use { f ->
        assertTrue(f.adapter.hasSigningDisplay(f.id))
        f.finish()
        assertFalse(f.adapter.hasSigningDisplay(f.id))
        f.child.retire("expired")
        f.drain()
        assertEquals(VaultFailureCode.EXPIRED, (f.outcomes.single().exceptionOrNull() as VaultFailure).code)
        assertEquals(1, f.round.rollbacks)
        assertTrue(f.adapter.hasSigningDisplay(f.id))
        assertTrue(f.native.roundConceals.isEmpty())
        assertEquals(0, f.comparisons)
        f.scheduler.advance(1_000)
        f.retry()
        assertEquals(2, f.round.approvals)
        assertTrue(f.deadlines.last() > f.deadlines.first())
    }

    @Test fun nativeRevocationCannotBorrowTheExplicitCancelRollbackException() {
        for (reason in listOf("background", "capture", "lock", "selectionReplaced", "detached")) {
            LockTestDictionaryBridge.selectedCredential = byteArrayOf(1) + ByteArray(16) { 3 }
            Fixture().use { f ->
                f.finish()
                if (reason == "background") f.foreground = false
                f.child.retire(reason)
                f.drain()
                assertEquals(1, f.native.roundConceals.size)
                assertEquals(0, f.round.rollbacks)
                assertFalse(f.adapter.hasOwner)
                assertEquals(0, f.comparisons)
                assertEquals(1, f.releases)
            }
        }
    }
}
