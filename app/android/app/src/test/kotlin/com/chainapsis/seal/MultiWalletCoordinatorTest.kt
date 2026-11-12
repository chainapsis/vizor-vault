package com.chainapsis.seal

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
            override fun prepareSigning(operation: ByteArray, begin: () -> ByteArray): VaultProtectedRead = error("wrong operation")
            override fun prepareSharedSpendSigning(lease: ByteArray): VaultProtectedRead = error("wrong operation")
            override fun prepareIndependentBatchSigning(lease: ByteArray): VaultProtectedRead = error("wrong operation")
            override fun prepareFrozenIndependentBatchSigning(operation: ByteArray, begin: () -> ByteArray): VaultProtectedRead = error("wrong operation")
            override fun prepareRoundSigning(lease: ByteArray, terminal: ByteArray, onPublished: () -> Unit): VaultProtectedRead = error("wrong operation")
            override fun prepareNetworkEntry(token: ByteArray): VaultProtectedRead = error("wrong operation")
            override fun preparePassphraseOpen(token: ByteArray): VaultProtectedRead = error("wrong operation")
            override fun preparePresentation(name: ByteArray, avatar: Int, session: ByteArray): VaultProtectedRead = error("wrong operation")
        }
        private val sessions = Proxy.newProxyInstance(
            VaultNativeSessions::class.java.classLoader,
            arrayOf(VaultNativeSessions::class.java),
        ) { _, method, _ ->
            if (method.name == "reset") true else error("No signing session command expected")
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
            attempt: (ByteArray, (Result<ByteArray?>) -> Unit) -> Unit,
            completed: (Result<ByteArray?>) -> Unit,
        ): AutoCloseable {
            this.attempt = attempt
            this.completed = completed
            return AutoCloseable { closes++ }
        }

        fun submit(passcode: ByteArray = byteArrayOf(49, 50, 51, 52, 53, 54)) {
            checkNotNull(attempt)(passcode) { result ->
                if (result.isSuccess) checkNotNull(completed)(Result.success(result.getOrNull()))
            }
        }

        fun cancel() = checkNotNull(completed)(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
    }

    private class Fixture(private val independentBatch: Boolean = false) {
        val scheduler = RoundScheduler()
        val gate = AndroidVaultStorageGate()
        val owner = gate.reserveOwner()
        val presenter = ManualPasscodePresenter()
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        var finishCalls = 0
        var closeCalls = 0
        var receivedPasscode: ByteArray? = null
        var result: Result<Unit>? = null
        val binding = ByteArray(if (independentBatch) 96 else 128) { index -> (index + 1).toByte() }
        var ordinaryBegins = 0
        var independentBegins = 0
        var cancelledHandles = 0
        var receivedOperation: ByteArray? = null
        var beginSigning: (() -> ByteArray)? = null
        var finishBody: (ByteArray, AndroidVaultLifetime, AndroidVaultLifetime.Ticket) -> ByteArray =
            { passcode, _, _ ->
                receivedPasscode = passcode
                finishCalls++
                ByteArray(80) { 7 }
            }

        private val selectedRead = object : VaultSelectedRead {
            override val cipher = this@Fixture.cipher
            override fun finish(
                authenticated: Cipher?, lifetime: AndroidVaultLifetime,
                ticket: AndroidVaultLifetime.Ticket,
            ): ByteArray = error("selected reads require the wallet passcode")

            override fun finishWithPasscode(
                passcode: ByteArray, lifetime: AndroidVaultLifetime,
                ticket: AndroidVaultLifetime.Ticket,
            ): ByteArray {
                checkNotNull(beginSigning).invoke()
                return finishBody(passcode, lifetime, ticket)
            }

            override fun close() { closeCalls++ }
        }

        private val store = object : VaultProtectedStore {
            override fun prepareSigning(operation: ByteArray, begin: () -> ByteArray): VaultProtectedRead {
                receivedOperation = operation.copyOf()
                beginSigning = begin
                return selectedRead
            }
            override fun prepareCreation(profile: AndroidVaultProfile, passcode: ByteArray): VaultProtectedCreation = error("wrong operation")
            override fun preparePhraseReveal(handle: ByteArray): VaultProtectedRead = error("wrong operation")
            override fun prepareSharedSpendSigning(lease: ByteArray): VaultProtectedRead = error("wrong operation")
            override fun prepareIndependentBatchSigning(lease: ByteArray): VaultProtectedRead = error("wrong operation")
            override fun prepareFrozenIndependentBatchSigning(operation: ByteArray, begin: () -> ByteArray): VaultProtectedRead {
                receivedOperation = operation.copyOf()
                beginSigning = begin
                return selectedRead
            }
            override fun prepareRoundSigning(lease: ByteArray, terminal: ByteArray, onPublished: () -> Unit): VaultProtectedRead = error("wrong operation")
            override fun prepareNetworkEntry(token: ByteArray): VaultProtectedRead = error("wrong operation")
            override fun preparePassphraseOpen(token: ByteArray): VaultProtectedRead = error("wrong operation")
            override fun preparePresentation(name: ByteArray, avatar: Int, session: ByteArray): VaultProtectedRead = error("wrong operation")
            override fun prepareWalletAction(kind: Int, passcode: ByteArray, authorization: ByteArray): VaultProtectedRead = error("wrong operation")
        }

        private val sessions = object : VaultNativeSessions {
            override fun begin(binding: ByteArray): ByteArray {
                ordinaryBegins++
                return ByteArray(32) { 8 }
            }
            override fun beginIndependentBatch(binding: ByteArray): ByteArray {
                independentBegins++
                return ByteArray(32) { 9 }
            }
            override fun beginPhrase() = error("wrong operation")
            override fun renderResponse(lease: ByteArray, response: ByteArray) = error("wrong operation")
            override fun beginAccountExport(kind: Int, intent: ByteArray) = error("wrong operation")
            override fun cancelAccountExport(token: ByteArray) = 0
            override fun status(lease: ByteArray) = 0
            override fun abortSigning(lease: ByteArray, reason: Int) = 0
            override fun abortDraft(token: ByteArray) = 0
            override fun cancelHandle(handle: ByteArray): Int { cancelledHandles++; return 0 }
            override fun reset() = true
        }

        val coordinator = AndroidVaultCoordinator(
            store = { store },
            admission = AndroidRustAdmission(),
            scheduler = scheduler,
            sessions = sessions,
            owner = { owner },
            onCustodyAdmission = {},
            passcodePresenter = presenter,
        )

        init { coordinator.resume() }

        fun start() {
            if (independentBatch) {
                coordinator.finishIndependentBatch(binding.copyOf(), scheduler.now() + 120_000) { result = it }
            } else {
                coordinator.finishSigning(binding.copyOf(), scheduler.now() + 120_000) { result = it }
            }
            scheduler.drain()
        }
    }

    @Test fun selectedReadWaitsForSixDigitSubmit() {
        val f = Fixture()
        f.start()
        assertNotNull(f.presenter.attempt)
        assertEquals(0, f.finishCalls)
        assertNull(f.result)

        f.presenter.submit()
        f.scheduler.drain()

        assertTrue(f.result!!.isSuccess)
        assertEquals(1, f.finishCalls)
        assertEquals(1, f.closeCalls)
    }

    @Test fun submittedPasscodeIsErasedAfterSelectedRead() {
        val f = Fixture()
        f.start()
        f.presenter.submit()
        f.scheduler.drain()
        assertTrue(checkNotNull(f.receivedPasscode).all { it == 0.toByte() })
    }

    @Test fun cancellationBeforeSubmitNeverReadsSelectedSecret() {
        val f = Fixture()
        f.start()
        f.presenter.cancel()
        f.scheduler.drain()

        assertEquals(VaultFailureCode.CANCELLED, (f.result!!.exceptionOrNull() as VaultFailure).code)
        assertEquals(0, f.finishCalls)
        assertEquals(1, f.closeCalls)
    }

    @Test fun cancellingPinDoesNotConsumeFrozenReviewAndSameBindingCanRetry() {
        for (independent in listOf(false, true)) {
            val f = Fixture(independent)
            f.start()
            assertEquals(0, f.ordinaryBegins)
            assertEquals(0, f.independentBegins)
            assertEquals(0, f.cancelledHandles)
            assertArrayEquals(f.binding.copyOfRange(0, 32), f.receivedOperation)

            f.presenter.cancel()
            f.scheduler.drain()
            assertEquals(VaultFailureCode.CANCELLED, (f.result!!.exceptionOrNull() as VaultFailure).code)
            assertEquals(0, f.ordinaryBegins)
            assertEquals(0, f.independentBegins)

            f.result = null
            f.start()
            f.presenter.submit()
            f.scheduler.drain()

            assertTrue(f.result!!.isSuccess)
            assertEquals(if (independent) 0 else 1, f.ordinaryBegins)
            assertEquals(if (independent) 1 else 0, f.independentBegins)
        }
    }

    @Test fun realBackgroundBeforePinSubmitRetiresFrozenReviewWithoutSigning() {
        for (independent in listOf(false, true)) {
            val f = Fixture(independent)
            f.start()

            f.coordinator.pause()
            f.scheduler.drain()

            assertEquals(VaultFailureCode.CANCELLED, (f.result!!.exceptionOrNull() as VaultFailure).code)
            assertEquals(0, f.ordinaryBegins)
            assertEquals(0, f.independentBegins)
            assertEquals(1, f.cancelledHandles)
            assertEquals(0, f.finishCalls)
        }
    }

    @Test fun lifecycleCancellationWithholdsLateSelectedOutput() {
        val f = Fixture()
        f.finishBody = { passcode, lifetime, ticket ->
            f.receivedPasscode = passcode
            f.finishCalls++
            f.coordinator.cancel()
            lifetime.requireActive(ticket)
            ByteArray(80) { 7 }
        }
        f.start()
        f.presenter.submit()
        f.scheduler.drain()

        assertEquals(VaultFailureCode.CANCELLED, (f.result!!.exceptionOrNull() as VaultFailure).code)
        assertEquals(1, f.finishCalls)
        assertEquals(1, f.closeCalls)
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

    @Test fun originalSigningDeadlineExpiresWhileThePasscodeKeypadIsOpen() {
        val f = Fixture()
        val deadline = f.scheduler.now() + 50
        f.coordinator.finishSigning(f.binding.copyOf(), deadline) { f.result = it }
        f.scheduler.drain()
        assertTrue(f.presenter.attempt != null)

        f.scheduler.advance(50)
        f.presenter.submit()
        f.scheduler.drain()

        assertEquals(VaultFailureCode.EXPIRED, (f.result!!.exceptionOrNull() as VaultFailure).code)
        assertEquals(0, f.finishCalls)
        assertEquals(0, f.ordinaryBegins)
    }
}
