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
        var releases = 0
        val deadlines = mutableListOf<Long>()
        val outcomes = mutableListOf<Result<Map<String, Any?>>>()
        val id = "ab".repeat(32)
        val coordinator = AndroidVaultCoordinator({
            Proxy.newProxyInstance(VaultProtectedStore::class.java.classLoader,
                arrayOf(VaultProtectedStore::class.java)) { _, called, _ ->
                check(called.name == "prepareRoundSigning")
                object : VaultSelectedRead {
                    override val cipher: Cipher get() = error("No OS cipher before credential")
                    override fun finish(authenticated: Cipher?, lifetime: AndroidVaultLifetime,
                        ticket: AndroidVaultLifetime.Ticket): ByteArray = error("No generic read")
                    override fun finishWithPasscode(passcode: ByteArray, lifetime: AndroidVaultLifetime,
                        ticket: AndroidVaultLifetime.Ticket): ByteArray = error("No legacy credential path")
                    override fun prepareWithCredential(credential: ByteArray, lifetime: AndroidVaultLifetime,
                        ticket: AndroidVaultLifetime.Ticket): VaultCredentialAttempt {
                        comparisons++; error("These cases cancel before submission")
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
                if (native.roundConceals.isNotEmpty()) return ByteBuffer.allocate(12).putInt(14).array()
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
                child.completed("cancelled")
            }
            drain()
            assertTrue(steps.last() is CredentialOperationStep.Need)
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

    @Test fun nativeRevocationCannotBorrowTheExplicitCancelRollbackException() {
        for (reason in listOf("background", "capture", "lock", "expired", "selectionReplaced", "detached")) {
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
