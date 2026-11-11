package com.chainapsis.seal

import java.lang.reflect.Proxy
import java.nio.ByteBuffer
import javax.crypto.Cipher
import org.junit.Assert.*
import org.junit.Test

class MultiWalletCoordinatorTest {
    private class Fixture {
        val scheduler = RoundScheduler()
        val gate = AndroidVaultStorageGate()
        val owner = gate.reserveOwner()
        var success: ((Cipher?) -> Unit)? = null
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        var changed = false
        var finished = 0
        var closed = 0
        var invalidated = 0
        var afterRead: (AndroidVaultLifetime, AndroidVaultLifetime.Ticket) -> Unit = {_, _ -> }
        var receivedPIN: ByteArray? = null
        var result: Result<ByteArray?>? = null
        var requestedKind = 0
        val cancelledAuthorizations = mutableListOf<ByteArray>()
        val store = object : VaultProtectedStore {
            override fun prepareWalletAction(kind: Int, passcode: ByteArray, authorization: ByteArray): VaultProtectedRead {
                requestedKind = kind
                receivedPIN = passcode
                return object : VaultProtectedRead {
                    override val cipher = this@Fixture.cipher
                    override val durableMutation get() = changed
                    override fun finish(authenticated: Cipher?, lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket): ByteArray {
                        assertSame(cipher, authenticated)
                        finished++
                        afterRead(lifetime, ticket)
                        val resultAuthorization =
                            if (kind == 3) ByteArray(32) { 7 } else ByteArray(32)
                        return ByteBuffer.allocate(44).putInt(0).putLong(0)
                            .put(resultAuthorization).array()
                    }
                    override fun close() {
                        closed++
                    }
                }
            }
            override fun prepareCreation(profile: AndroidVaultProfile, passcode: ByteArray): VaultProtectedCreation = error("wrong operation")
            override fun preparePresentation(name: ByteArray, avatar: Int, session: ByteArray): VaultProtectedRead = error("wrong operation")
            override fun preparePhraseReveal(handle: ByteArray): VaultProtectedRead = error("wrong operation")
            override fun prepareSigning(lease: ByteArray): VaultProtectedRead = error("wrong operation")
            override fun prepareSharedSpendSigning(lease: ByteArray): VaultProtectedRead = error("wrong operation")
            override fun prepareIndependentBatchSigning(lease: ByteArray): VaultProtectedRead = error("wrong operation")
            override fun prepareRoundSigning(lease: ByteArray, terminal: ByteArray, onPublished: () -> Unit): VaultProtectedRead = error("wrong operation")
            override fun prepareNetworkEntry(token: ByteArray): VaultProtectedRead = error("wrong operation")
            override fun prepareViewingInstall(token: ByteArray): VaultProtectedRead = error("wrong operation")
            override fun preparePassphraseOpen(token: ByteArray): VaultProtectedRead = error("wrong operation")
        }
        val sessions = Proxy.newProxyInstance(VaultNativeSessions:: class.java.classLoader, arrayOf(VaultNativeSessions:: class.java)) {_, method, _ ->
            if (method.name=="reset")true else error("No old custody command expected")
        } as VaultNativeSessions
        val native = Proxy.newProxyInstance(VaultNativeAccess:: class.java.classLoader, arrayOf(VaultNativeAccess:: class.java)) {_, method, _ ->
            if (method.name == "viewingInvalidate") {
                invalidated++
                0
            } else error("No seed or old custody command expected")
        } as VaultNativeAccess
        val handoff = object : CredentialHandoff {
            override fun begin(
                purpose: String,
                id: String?,
                remainingMs: Int,
                completion: (Result<CredentialHandoffTicket>) -> Unit
            ) {
                completion(Result.success(CredentialHandoffTicket(purpose, id, "public-fixture")))
            }
            override fun beginNative(purpose: String, remainingMs: Int, completion: (Result<CredentialHandoffTicket>) -> Unit) = begin(purpose, null, remainingMs, completion)
            override fun launched(ticket: CredentialHandoffTicket) = true
            override fun complete(ticket: CredentialHandoffTicket, delivery: () -> Unit) = delivery()
            override fun revoke(ticket: CredentialHandoffTicket) = Unit
        }
        val coordinator = AndroidVaultCoordinator( { store}, AndroidRustAdmission(), object : VaultAuthenticator{
            override fun authenticate(
                cipher: Cipher,
                reason: VaultAuthReason,
                success: (Cipher?) -> Unit,
                failure: (VaultFailureCode) -> Unit
            ): AutoCloseable {
                this@Fixture.success = success
                return AutoCloseable {}
            }
        }, scheduler, sessions, {owner}, {}, nativeAccess = native, credentialHandoff = handoff,
            walletAuthorizationCancel = { authorization ->
                cancelledAuthorizations += authorization.copyOf()
                true
            })
        init {
            coordinator.resume()
        }
        fun start(kind: Int = 5) {
            val pin = byteArrayOf(49, 50, 51, 52, 53, 54)
            assertTrue(coordinator.walletAction(kind, pin) { result = it })
            pin.fill(0)
            scheduler.drain()
        }
        fun approve() {
            success!!(cipher)
            scheduler.drain()
        }
    }
    @Test fun nativePINIsCopiedAndErasedAfterFreshProtectedRead() {
        val f = Fixture()
        f.start()
        assertTrue(f.receivedPIN!!.any { it!=0.toByte()})
        assertEquals(0, f.finished)
        f.approve()
        assertTrue(f.result!!.isSuccess)
        assertEquals(1, f.closed)
        assertTrue(f.receivedPIN!!.all { it==0.toByte()})
    }
    @Test
    fun deliveredOldPINAuthorizationIsNotCancelledBeforeTheNewPINScreenOwnsIt() {
        val f = Fixture()
        f.start(3)
        f.approve()

        assertTrue(f.result!!.isSuccess)
        assertTrue(f.cancelledAuthorizations.isEmpty())
        val packet = checkNotNull(f.result!!.getOrThrow())
        val token = packet.copyOfRange(12, 44)
        assertTrue(token.all { it == 7.toByte() })
        token.fill(0)
        packet.fill(0)
    }
    @Test fun cancellationAfterDocumentCommitIsStorageFailureNotCancellation() {
        var cleanup: Result<Unit>? = null
        val f = Fixture()
        f.afterRead = { _, _ ->
            f.changed = true
            f.coordinator.cancel { cleanup = it }
        }
        f.start()
        f.approve()
        assertEquals(VaultFailureCode.STORAGE, (f.result!!.exceptionOrNull() as VaultFailure).code)
        assertEquals(1, f.invalidated)
        assertEquals(1, f.closed)
        assertTrue(cleanup!!.isFailure)
    }
    @Test fun revocationBeforeDocumentCommitPreventsTheWrite() {
        val f = Fixture()
        f.afterRead = { lifetime, ticket ->
            f.coordinator.cancel {}
            lifetime.commit(ticket) { f.changed = true }
        }
        f.start()
        f.approve()
        assertFalse(f.changed)
        assertEquals(VaultFailureCode.CANCELLED, (f.result!!.exceptionOrNull() as VaultFailure).code)
        assertEquals(0, f.invalidated)
        assertEquals(1, f.closed)
    }
    @Test
    fun cancelledOldPINWorkerRetiresLateAuthorizationBeforeNextAction() {
        var cleanup: Result<Unit>? = null
        val f = Fixture()
        f.afterRead = { _, _ ->
            f.coordinator.cancel { cleanup = it }
        }
        f.start(3)
        f.approve()
        assertEquals(1, f.cancelledAuthorizations.size)
        assertTrue(f.cancelledAuthorizations.single().all { it == 7.toByte() })
        assertFalse(f.changed)
        assertTrue(cleanup!!.isSuccess)
        assertEquals(
        VaultFailureCode.CANCELLED,
        (f.result!!.exceptionOrNull() as VaultFailure).code
        )
        f.result = null
        f.afterRead = { _, _ -> }
        f.start(5)
        f.approve()
        assertTrue(f.result!!.isSuccess)
        assertEquals(1, f.cancelledAuthorizations.size)
    }
}
