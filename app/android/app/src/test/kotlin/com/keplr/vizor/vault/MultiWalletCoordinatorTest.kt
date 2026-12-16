package com.keplr.vizor.vault

import java.lang.reflect.Proxy
import java.nio.ByteBuffer
import javax.crypto.Cipher
import org.junit.Assert.*
import org.junit.Test

class MultiWalletCoordinatorTest {
    private class WalletActionFixture {
        val scheduler = RoundScheduler()
        val gate = AndroidVaultStorageGate()
        val owner = gate.reserveOwner()
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        var changed = false
        var finished = 0
        var closed = 0
        var invalidated = 0
        var afterRead: (AndroidVaultLifetime, AndroidVaultLifetime.Ticket) -> Unit = { _, _ -> }
        var receivedPasscode: ByteArray? = null
        var result: Result<ByteArray?>? = null
        var requestedKind = 0
        val cancelledAuthorizations = mutableListOf<ByteArray>()
        private val store = object : VaultProtectedStore {
            override fun prepareWalletAction(
                kind: Int,
                passcode: ByteArray,
                authorization: ByteArray,
            ): VaultProtectedRead {
                requestedKind = kind
                receivedPasscode = passcode
                return object : VaultProtectedRead {
                    override val cipher = this@WalletActionFixture.cipher
                    override val durableMutation get() = changed
                    override fun finish(
                        authenticated: Cipher?,
                        lifetime: AndroidVaultLifetime,
                        ticket: AndroidVaultLifetime.Ticket,
                    ): ByteArray {
                        assertNull(authenticated)
                        finished++
                        afterRead(lifetime, ticket)
                        val resultAuthorization =
                            if (kind == 3) ByteArray(32) { 7 } else ByteArray(32)
                        return ByteBuffer.allocate(44).putInt(0).putLong(0)
                            .put(resultAuthorization).array()
                    }

                    override fun close() { closed++ }
                }
            }

            override fun prepareCreation(profile: AndroidVaultProfile, passcode: ByteArray): VaultProtectedCreation = error("wrong operation")
            override fun preparePhraseReveal(handle: ByteArray): VaultProtectedRead = error("wrong operation")
            override fun prepareRoundSigning(lease: ByteArray, terminal: ByteArray, beforeFinish: () -> Unit, onPublished: () -> Unit): VaultProtectedRead = error("wrong operation")
            override fun prepareNetworkEntry(token: ByteArray): VaultProtectedRead = error("wrong operation")
            override fun preparePassphraseOpen(token: ByteArray): VaultProtectedRead = error("wrong operation")
            override fun preparePresentation(name: ByteArray, avatar: Int, session: ByteArray): VaultProtectedRead = error("wrong operation")
        }
        private val sessions = Proxy.newProxyInstance(
            VaultNativeSessions::class.java.classLoader,
            arrayOf(VaultNativeSessions::class.java),
        ) { _, method, arguments ->
            if (method.name == "sessionTransition") testSessionReply(arguments)
            else if (method.name == "reset") true else error("No signing session command expected")
        } as VaultNativeSessions
        private val native = Proxy.newProxyInstance(
            VaultNativeAccess::class.java.classLoader,
            arrayOf(VaultNativeAccess::class.java),
        ) { _, method, _ ->
            if (method.name == "viewingInvalidate") {
                invalidated++
                0
            } else error("No secret native command expected")
        } as VaultNativeAccess
        val coordinator = AndroidVaultCoordinator(
            store = { store },
            admission = AndroidRustAdmission(),
            scheduler = scheduler,
            sessions = sessions,
            owner = { owner },
            onCustodyAdmission = {},
            nativeAccess = native,
            walletAuthorizationCancel = { authorization ->
                cancelledAuthorizations += authorization.copyOf()
                true
            },
        )

        init { coordinator.resume() }

        fun start(kind: Int = 5) {
            val passcode = byteArrayOf(49, 50, 51, 52, 53, 54)
            assertTrue(coordinator.walletAction(kind, passcode) { result = it })
            passcode.fill(0)
            scheduler.drain()
        }
    }

    private class ManualPasscodePresenter : WalletPasscodePresenter {
        var attempt: ((ByteArray, (Result<ByteArray?>) -> Unit) -> Unit)? = null
        var completed: ((Result<ByteArray?>) -> Unit)? = null
        var closes = 0

        override fun present(
            authorizationDetail: WalletPinAuthorizationDetail,
            presentationOwner: WalletPasscodePresentationOwner,
            attempt: (ByteArray, (Result<ByteArray?>) -> Unit) -> Unit,
            completed: (Result<ByteArray?>) -> Unit,
        ): WalletCredentialHandle {
            this.attempt = attempt
            this.completed = completed
            return object : WalletCredentialHandle {
                override fun close() { closes++ }
                override fun prepareBiometrics(ready: (Boolean) -> Unit) = ready(true)
            }
        }

        fun submit(passcode: ByteArray = byteArrayOf(49, 50, 51, 52, 53, 54)) {
            checkNotNull(attempt)(passcode) { result ->
                if (result.isSuccess) checkNotNull(completed)(Result.success(result.getOrNull()))
            }
        }

        fun cancel() = checkNotNull(completed)(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
    }

    @Test fun walletActionCopiesAndErasesTheSubmittedPasscodeAfterItsRead() {
        val f = WalletActionFixture()
        f.start()
        assertTrue(f.result!!.isSuccess)
        assertEquals(1, f.finished)
        assertEquals(1, f.closed)
        assertTrue(checkNotNull(f.receivedPasscode).all { it == 0.toByte() })
    }

    @Test fun walletActionDeliversOldPasscodeAuthorizationWithoutCancellingItEarly() {
        val f = WalletActionFixture()
        f.start(3)

        assertTrue(f.result!!.isSuccess)
        assertTrue(f.cancelledAuthorizations.isEmpty())
        val packet = checkNotNull(f.result!!.getOrThrow())
        try {
            assertTrue(packet.copyOfRange(12, 44).all { it == 7.toByte() })
        } finally { packet.fill(0) }
    }

    @Test fun walletActionCancellationAfterDocumentCommitIsAStorageFailure() {
        var cleanup: Result<Unit>? = null
        val f = WalletActionFixture()
        f.afterRead = { _, _ ->
            f.changed = true
            f.coordinator.cancel { cleanup = it }
        }
        f.start()

        assertEquals(VaultFailureCode.STORAGE, (f.result!!.exceptionOrNull() as VaultFailure).code)
        assertEquals(1, f.invalidated)
        assertEquals(1, f.closed)
        assertTrue(cleanup!!.isFailure)
    }

    @Test fun walletActionRevocationBeforeDocumentCommitPreventsTheWrite() {
        val f = WalletActionFixture()
        f.afterRead = { lifetime, ticket ->
            f.coordinator.cancel()
            lifetime.commit(ticket) { f.changed = true }
        }
        f.start()

        assertFalse(f.changed)
        assertEquals(VaultFailureCode.CANCELLED, (f.result!!.exceptionOrNull() as VaultFailure).code)
        assertEquals(0, f.invalidated)
        assertEquals(1, f.closed)
    }

    @Test fun cancelledOldPasscodeWorkerRetiresItsLateAuthorizationBeforeNextAction() {
        var cleanup: Result<Unit>? = null
        val f = WalletActionFixture()
        f.afterRead = { _, _ -> f.coordinator.cancel { cleanup = it } }
        f.start(3)

        assertEquals(1, f.cancelledAuthorizations.size)
        assertTrue(f.cancelledAuthorizations.single().all { it == 7.toByte() })
        assertTrue(cleanup!!.isSuccess)
        assertEquals(VaultFailureCode.CANCELLED, (f.result!!.exceptionOrNull() as VaultFailure).code)

        f.result = null
        f.afterRead = { _, _ -> }
        f.start(5)
        assertTrue(f.result!!.isSuccess)
        assertEquals(1, f.cancelledAuthorizations.size)
    }

}
