package com.chainapsis.seal

import java.nio.file.Path
import javax.crypto.Cipher
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

private class ManualVaultScheduler : VaultScheduler {
    class Timer(val milliseconds: Long, val body: () -> Unit) : AutoCloseable {
        var cancelled = false
        override fun close() { cancelled = true }
        fun fire() { if (!cancelled) body() }
    }
    private val workers = ArrayDeque<() -> Unit>()
    private val mains = ArrayDeque<() -> Unit>()
    val timers = mutableListOf<Timer>()
    var clock = 100L
    override fun now() = clock
    private var isMain = true

    override fun requireMain() { check(isMain) }
    override fun worker(body: () -> Unit) { workers.addLast(body) }
    override fun main(body: () -> Unit) { mains.addLast(body) }
    override fun timeout(milliseconds: Long, body: () -> Unit): AutoCloseable = Timer(milliseconds, body).also { timers.add(it) }
    fun workerOne() {
        isMain = false
        try { workers.removeFirst().invoke() } finally { isMain = true }
    }
    fun mainOne() { mains.removeFirst().invoke() }
    fun mainNow(body: () -> Unit) {
        val previous = isMain
        isMain = true
        try { body() } finally { isMain = previous }
    }
    fun drain() {
        repeat(100) {
            if (workers.isEmpty() && mains.isEmpty()) return
            if (workers.isNotEmpty()) workerOne()
            if (mains.isNotEmpty()) mainOne()
        }
        error("Coordinator queues did not settle")
    }
}

// Test source only. The callback deliberately exposes race orderings that an
// OS prompt may create, without making any hardware-authentication claim.
private class ManualVaultAuthenticator : VaultAuthenticator {
    class Prompt(
        val cipher: Cipher, val success: (Cipher?) -> Unit, val failure: (VaultFailureCode) -> Unit,
        private val cancellationCallback: Boolean,
    ) : AutoCloseable {
        var cancelled = 0
        override fun close() {
            if (cancelled == 0) {
                cancelled++
                if (cancellationCallback) failure(VaultFailureCode.CANCELLED)
            }
        }
    }
    val prompts = mutableListOf<Prompt>()
    var cancelCallsBack = false
    var succeedSynchronously = false
    override fun authenticate(
        cipher: Cipher, reason: String, success: (Cipher?) -> Unit, failure: (VaultFailureCode) -> Unit,
    ): AutoCloseable = Prompt(cipher, success, failure, cancelCallsBack).also {
        prompts.add(it)
        if (succeedSynchronously) success(cipher)
    }
}

private class SyntheticVaultSessions : VaultNativeSessions {
    var begins = 0
    var leaseStatus = 0
    var abortStatus = 0
    var abortThrows = false
    var resetSucceeds = true
    var resets = 0
    var beginThrows = false
    var hiddenOwner = false
    val abortedDrafts = mutableListOf<ByteArray>()
    val abortedLeases = mutableListOf<ByteArray>()
    override fun begin(binding: ByteArray): ByteArray {
        check(binding.size == 128)
        begins++
        hiddenOwner = true
        if (beginThrows) throw VaultFailure(VaultFailureCode.NATIVE)
        return ByteArray(32) { begins.toByte() }
    }
    override fun status(lease: ByteArray) = leaseStatus
    override fun abortSigning(lease: ByteArray, reason: Int): Int {
        abortedLeases.add(lease.copyOf())
        if (abortThrows) throw IllegalStateException()
        return abortStatus
    }
    override fun abortDraft(token: ByteArray): Int {
        abortedDrafts.add(token.copyOf())
        if (abortThrows) throw IllegalStateException()
        return abortStatus
    }
    override fun reset(): Boolean {
        resets++
        if (resetSucceeds) hiddenOwner = false
        return resetSucceeds
    }
}

class VaultCoordinatorTest {
    @get:Rule val temporary = TemporaryFolder()

    private class Fixture(path: Path) {
        val keys = SyntheticVaultKeys()
        val native = SyntheticVaultNative()
        val blobs = FileVaultBlobs(path)
        val store = AndroidVaultStore(keys, blobs, native)
        val scheduler = ManualVaultScheduler()
        val auth = ManualVaultAuthenticator()
        val sessions = SyntheticVaultSessions()
        val admission = AndroidRustAdmission()
        val cameras = CameraAdmissionRegistry()
        val coordinator = AndroidVaultCoordinator({ store }, admission, auth, scheduler, sessions) {
            cameras.invalidate()?.invoke()
        }
        val results = mutableListOf<Result<ByteArray?>>()
        init { coordinator.resume() }

        fun create() {
            coordinator.createConfirmedDraft(AndroidVaultProfile.STRONGBOX, ByteArray(32) { 7 },
                ByteArray(6) { 2 }, scheduler.now() + 300_000) { results.add(it) }
        }
        fun existingVault() {
            val lifetime = AndroidVaultLifetime().also { it.resume() }
            val ticket = lifetime.reserve()
            store.prepareCreation(AndroidVaultProfile.STRONGBOX).use {
                it.confirmAndPersist(it.cipher, ByteArray(32), ByteArray(6), lifetime, ticket)
            }
            native.confirmations = 0
        }
        fun success() { auth.prompts.last().let { it.success(it.cipher) }; scheduler.drain() }
        fun failure() = (results.single().exceptionOrNull() as VaultFailure).code
    }

    private fun fixture() = Fixture(temporary.newFolder().toPath())

    @Test fun creationWaitsForExactCryptoObjectThenCompletesOnce() {
        val f = fixture()
        val previousAdmission = f.admission.ticket()
        f.create()
        f.scheduler.drain()
        assertTrue(f.coordinator.isBusy)
        assertFalse(f.admission.isCurrent(previousAdmission))
        assertFalse(f.blobs.contains())
        assertEquals(0, f.native.confirmations)
        f.success()
        assertTrue(f.results.single().isSuccess)
        assertFalse(f.coordinator.isBusy)
        assertTrue(f.blobs.contains())
        assertEquals(1, f.native.confirmations)
        f.auth.prompts.single().let { it.success(it.cipher); it.failure(VaultFailureCode.DENIED) }
        f.scheduler.drain()
        assertEquals(1, f.results.size)
        assertEquals(1, f.native.confirmations)
        assertTrue(f.native.secretReferences.all { bytes -> bytes.all { it == 0.toByte() } })
    }

    @Test fun mismatchedCipherCannotConfirmAndCleansOnlyOwnedKey() {
        val f = fixture()
        f.create()
        f.scheduler.drain()
        f.auth.prompts.single().success(Cipher.getInstance("AES/GCM/NoPadding"))
        f.scheduler.drain()
        assertEquals(VaultFailureCode.DENIED, f.failure())
        assertEquals(0, f.native.confirmations)
        assertEquals(1, f.keys.deleted)
        assertEquals(1, f.sessions.abortedDrafts.size)
        assertFalse(f.blobs.contains())
    }

    @Test fun authenticationSuccessWhilePausedIsDiscardedRatherThanResumed() {
        val f = fixture()
        f.create()
        f.scheduler.drain()
        f.coordinator.pause()
        f.auth.prompts.single().let { it.success(it.cipher) }
        f.scheduler.drain()
        f.coordinator.resume()
        f.scheduler.drain()
        assertEquals(VaultFailureCode.CANCELLED, f.failure())
        assertEquals(0, f.native.confirmations)
        assertFalse(f.blobs.contains())
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun authenticationQueuedDuringPauseCannotSucceedAfterResume() {
        val f = fixture()
        f.create()
        f.scheduler.drain()
        val prompt = f.auth.prompts.single()
        f.coordinator.pause()
        f.scheduler.main { prompt.success(prompt.cipher) }
        f.coordinator.resume()
        f.scheduler.drain()
        assertEquals(1, prompt.cancelled)
        assertFalse(f.coordinator.isBusy)
        prompt.success(prompt.cipher)
        f.scheduler.drain()
        assertEquals(VaultFailureCode.CANCELLED, f.failure())
        assertEquals(0, f.native.confirmations)
    }

    @Test fun stoppedWorkerResultCleansOwnedPreparedKeyBeforeReplacementStarts() {
        val f = fixture()
        f.create()
        f.scheduler.workerOne() // Key exists; result delivery is still queued.
        assertNotNull(f.keys.current)
        f.coordinator.stop()
        f.coordinator.resume()
        assertTrue(f.coordinator.isBusy)
        f.scheduler.drain()
        f.create()
        f.scheduler.drain()
        assertEquals(1, f.keys.deleted)
        assertEquals(1, f.auth.prompts.size)
        assertTrue(f.coordinator.isBusy)
        f.success()
        assertEquals(2, f.results.size)
        assertTrue(f.results.last().isSuccess)
        assertTrue(f.blobs.contains())
    }

    @Test fun oldPromptCallbackCannotCancelOrAuthorizeReplacement() {
        val f = fixture()
        f.create()
        f.scheduler.drain()
        val old = f.auth.prompts.single()
        f.coordinator.stop()
        f.coordinator.resume()
        f.scheduler.drain()
        f.create()
        f.scheduler.drain()
        val replacementKey = f.keys.current
        old.success(old.cipher)
        old.failure(VaultFailureCode.DENIED)
        f.scheduler.drain()
        assertSame(replacementKey, f.keys.current)
        assertTrue(f.coordinator.isBusy)
        f.success()
        assertEquals(2, f.results.size)
        assertTrue(f.results.last().isSuccess)
        assertEquals(1, f.native.confirmations)
    }

    @Test fun backgroundDuringConfirmationCannotCommitAndReturnsExactlyOneCancellation() {
        val f = fixture()
        f.native.afterConfirmation = { f.scheduler.mainNow { f.coordinator.stop() } }
        f.create()
        f.scheduler.drain()
        f.success()
        assertEquals(VaultFailureCode.CANCELLED, f.failure())
        assertFalse(f.blobs.contains())
        assertEquals(1, f.keys.deleted)
        assertTrue(f.native.secretReferences.all { bytes -> bytes.all { it == 0.toByte() } })
    }

    @Test fun signedResponseRetainsOwnerUntilExplicitDiscardWithoutSecondCompletion() {
        val f = fixture()
        f.existingVault()
        f.coordinator.finishSigning(ByteArray(128)) { f.results.add(it) }
        f.scheduler.drain()
        f.success()
        assertArrayEquals(byteArrayOf(0xa1.toByte(), 0x02), f.results.single().getOrThrow())
        assertEquals(1, f.native.signatures)
        assertTrue(f.coordinator.isBusy)
        var rejected: Result<ByteArray?>? = null
        f.coordinator.finishSigning(ByteArray(128)) { rejected = it }
        assertEquals(VaultFailureCode.BUSY, (rejected!!.exceptionOrNull() as VaultFailure).code)
        var discarded: Result<Unit>? = null
        f.coordinator.discardResponse { discarded = it }
        f.scheduler.drain()
        assertTrue(discarded!!.isSuccess)
        assertTrue(f.results.single().getOrThrow()!!.all { it == 0.toByte() })
        assertFalse(f.coordinator.isBusy)
        assertEquals(1, f.sessions.abortedLeases.size)
        assertEquals(1, f.results.size)
    }

    @Test fun timeoutDiscardsCompletedResponseAndNeverExportsTwice() {
        val f = fixture()
        f.existingVault()
        f.coordinator.finishSigning(ByteArray(128)) { f.results.add(it) }
        f.scheduler.drain()
        f.success()
        f.scheduler.timers.single().fire()
        f.scheduler.drain()
        assertFalse(f.coordinator.isBusy)
        assertEquals(1, f.results.size)
        assertEquals(1, f.native.signatures)
        assertEquals(1, f.sessions.abortedLeases.size)
        assertTrue(f.results.single().getOrThrow()!!.all { it == 0.toByte() })
    }

    @Test fun expiredNativeLeaseNeverOpensAuthenticationPrompt() {
        val f = fixture()
        f.existingVault()
        f.sessions.leaseStatus = 5
        f.coordinator.finishSigning(ByteArray(128)) { f.results.add(it) }
        f.scheduler.drain()
        assertEquals(VaultFailureCode.EXPIRED, f.failure())
        assertTrue(f.auth.prompts.isEmpty())
        assertEquals(0, f.native.signatures)
        assertEquals(1, f.sessions.abortedLeases.size)
    }

    @Test fun cleanupFailureIsVisibleAndBlocksSubsequentCustody() {
        val f = fixture()
        f.create()
        f.scheduler.drain()
        f.keys.cleanupNoop = true
        f.coordinator.cancel()
        f.scheduler.drain()
        assertEquals(VaultFailureCode.STORAGE, f.failure())
        var next: Result<ByteArray?>? = null
        f.coordinator.exportAccount { next = it }
        assertEquals(VaultFailureCode.STORAGE, (next!!.exceptionOrNull() as VaultFailure).code)
        assertEquals(1, f.auth.prompts.size)
    }

    @Test fun synchronousPromptCallbackAndCancellationReentryCannotDoubleComplete() {
        val f = fixture()
        f.auth.succeedSynchronously = true
        f.auth.cancelCallsBack = true
        f.create()
        f.scheduler.drain()
        assertTrue(f.results.single().isSuccess)
        assertEquals(1, f.native.confirmations)
        assertEquals(1, f.auth.prompts.single().cancelled)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun exportDisplayIsOwnedAndErasedOnPauseWithoutAnotherCompletion() {
        val f = fixture()
        f.existingVault()
        f.coordinator.exportAccount { f.results.add(it) }
        f.scheduler.drain()
        f.success()
        val displayed = f.results.single().getOrThrow()!!
        assertTrue(displayed.any { it != 0.toByte() })
        assertTrue(f.coordinator.isBusy)
        f.coordinator.pause()
        assertTrue(displayed.all { it == 0.toByte() })
        f.scheduler.drain()
        assertFalse(f.coordinator.isBusy)
        assertEquals(1, f.results.size)
    }

    @Test fun signingDisplayIsErasedImmediatelyOnStop() {
        val f = fixture()
        f.existingVault()
        f.coordinator.finishSigning(ByteArray(128)) { f.results.add(it) }
        f.scheduler.drain()
        f.success()
        val displayed = f.results.single().getOrThrow()!!
        f.coordinator.stop()
        assertTrue(displayed.all { it == 0.toByte() })
        f.scheduler.drain()
        assertEquals(1, f.results.size)
    }

    @Test fun oldCameraCannotReactivateAfterCustodyCompletes() {
        val f = fixture()
        val handle = "ab".repeat(32)
        assertTrue(f.cameras.beginScan(handle))
        val camera = f.cameras.reserve(7, handle)!!
        var closed = 0
        assertTrue(f.cameras.attach(camera) { closed++ })
        f.create()
        assertEquals(1, closed)
        assertFalse(f.cameras.isActive(camera))
        f.scheduler.drain()
        f.success()
        assertFalse(f.coordinator.isBusy)
        assertFalse(f.cameras.isActive(camera))
        assertFalse(f.cameras.attach(camera) { fail() })
        assertNull(f.cameras.reserve(7, handle))
    }

    @Test fun nonzeroDraftAbortRequiresConfirmedResetBeforeCleanCancellation() {
        val f = fixture()
        f.create()
        f.scheduler.drain()
        f.sessions.abortStatus = 6
        f.coordinator.cancel()
        f.scheduler.drain()
        assertEquals(1, f.sessions.resets)
        assertEquals(VaultFailureCode.CANCELLED, f.failure())
        f.create()
        f.scheduler.drain()
        assertTrue(f.coordinator.isBusy)
        f.success()
        assertTrue(f.results.last().isSuccess)
    }

    @Test fun throwingDraftAbortAndFailedResetBlocksFurtherCustody() {
        val f = fixture()
        f.create()
        f.scheduler.drain()
        f.sessions.abortThrows = true
        f.sessions.resetSucceeds = false
        f.coordinator.cancel()
        f.scheduler.drain()
        assertEquals(VaultFailureCode.STORAGE, f.failure())
        f.coordinator.exportAccount { f.results.add(it) }
        assertEquals(VaultFailureCode.STORAGE, (f.results.last().exceptionOrNull() as VaultFailure).code)
    }

    @Test fun unconfirmedAuthorizingLeaseAbortIsNotReportedAsCleanDenial() {
        val f = fixture()
        f.existingVault()
        f.coordinator.finishSigning(ByteArray(128)) { f.results.add(it) }
        f.scheduler.drain()
        f.sessions.abortStatus = 9
        f.sessions.resetSucceeds = false
        f.auth.prompts.single().failure(VaultFailureCode.DENIED)
        f.scheduler.drain()
        assertEquals(1, f.sessions.abortedLeases.size)
        assertEquals(VaultFailureCode.STORAGE, f.failure())
    }

    @Test fun respondedLeaseCleanupFailureIsReportedAndDisplayErased() {
        val f = fixture()
        f.existingVault()
        f.coordinator.finishSigning(ByteArray(128)) { f.results.add(it) }
        f.scheduler.drain()
        f.success()
        f.sessions.abortThrows = true
        f.sessions.resetSucceeds = false
        var discarded: Result<Unit>? = null
        f.coordinator.discardResponse { discarded = it }
        f.scheduler.drain()
        assertEquals(VaultFailureCode.STORAGE, (discarded!!.exceptionOrNull() as VaultFailure).code)
        assertTrue(f.results.single().getOrThrow()!!.all { it == 0.toByte() })
        assertEquals(1, f.results.size)
        f.coordinator.exportAccount { f.results.add(it) }
        assertEquals(VaultFailureCode.STORAGE, (f.results.last().exceptionOrNull() as VaultFailure).code)
    }

    @Test fun failedBeginAfterNativeTransitionRequiresResetBeforeRetry() {
        val f = fixture()
        f.existingVault()
        f.sessions.beginThrows = true
        f.coordinator.finishSigning(ByteArray(128)) { f.results.add(it) }
        assertEquals(VaultFailureCode.NATIVE, f.failure())
        assertEquals(1, f.sessions.resets)
        assertFalse(f.sessions.hiddenOwner)
        assertFalse(f.coordinator.isBusy)
        f.sessions.beginThrows = false
        f.coordinator.finishSigning(ByteArray(128)) { f.results.add(it) }
        f.scheduler.drain()
        f.success()
        assertTrue(f.results.last().isSuccess)
    }

    @Test fun unconfirmedFailedBeginReportsStorageFaultAndBlocksCustody() {
        val f = fixture()
        f.sessions.beginThrows = true
        f.sessions.resetSucceeds = false
        f.coordinator.finishSigning(ByteArray(128)) { f.results.add(it) }
        assertEquals(VaultFailureCode.STORAGE, f.failure())
        assertTrue(f.sessions.hiddenOwner)
        f.coordinator.exportAccount { f.results.add(it) }
        assertEquals(VaultFailureCode.STORAGE, (f.results.last().exceptionOrNull() as VaultFailure).code)
        assertEquals(1, f.sessions.begins)
        assertEquals(1, f.sessions.resets)
    }

    @Test fun invalidNativeLeaseIsNotMisreportedAsExpiry() {
        val f = fixture()
        f.existingVault()
        f.sessions.leaseStatus = 6
        f.coordinator.finishSigning(ByteArray(128)) { f.results.add(it) }
        f.scheduler.drain()
        assertEquals(VaultFailureCode.NATIVE, f.failure())
        assertTrue(f.auth.prompts.isEmpty())
    }

    @Test fun originalRecoveryDeadlineIsEnforcedWithoutWaitingForUiTimer() {
        val f = fixture()
        val deadline = f.scheduler.now() + 50
        assertTrue(f.coordinator.createConfirmedDraft(AndroidVaultProfile.STRONGBOX,
            ByteArray(32), ByteArray(6), deadline) { f.results.add(it) })
        f.scheduler.drain()
        assertEquals(50L, f.scheduler.timers.single().milliseconds)
        f.scheduler.clock = deadline
        f.success() // Deliberately do not fire the UI timeout runnable.
        assertEquals(VaultFailureCode.EXPIRED, f.failure())
        assertFalse(f.blobs.contains())
        assertEquals(0, f.native.confirmations)
    }

    @Test fun confirmationCannotPersistAfterOriginalRecoveryDeadline() {
        val f = fixture()
        val deadline = f.scheduler.now() + 50
        f.native.afterConfirmation = { f.scheduler.clock = deadline }
        f.coordinator.createConfirmedDraft(AndroidVaultProfile.STRONGBOX,
            ByteArray(32), ByteArray(6), deadline) { f.results.add(it) }
        f.scheduler.drain()
        f.success()
        assertEquals(VaultFailureCode.EXPIRED, f.failure())
        assertFalse(f.blobs.contains())
        assertEquals(1, f.keys.deleted)
        assertTrue(f.native.secretReferences.all { bytes -> bytes.all { it == 0.toByte() } })
    }

    @Test fun rejectedRecoverySubmissionDoesNotCancelPreexistingResponse() {
        val f = fixture()
        f.existingVault()
        f.coordinator.finishSigning(ByteArray(128)) { f.results.add(it) }
        f.scheduler.drain()
        f.success()
        val displayed = f.results.single().getOrThrow()!!
        val draft = SyntheticRecoveryNative()
        val recovery = AndroidRecoverySession(draft, { f.scheduler.now() }, AndroidRecoverySession.Mode.CREATE)
        recovery.beginConfirmation()
        repeat(3) { index -> draft.dictionaryWords[index].forEach(recovery::type); recovery.select(index) }
        val submission = AndroidRecoverySubmission(recovery, AndroidVaultProfile.STRONGBOX, f.coordinator)
        var result: Result<Unit>? = null
        submission.submit { result = it; submission.cancel { assertTrue(it.isSuccess) } }
        assertEquals(VaultFailureCode.BUSY, (result!!.exceptionOrNull() as VaultFailure).code)
        assertTrue(f.coordinator.isBusy)
        assertTrue(displayed.any { it != 0.toByte() })
        assertEquals(0, f.sessions.abortedLeases.size)
        assertEquals(1, draft.aborts)
        assertFalse(draft.owned)
        f.coordinator.discardResponse { assertTrue(it.isSuccess) }
        f.scheduler.drain()
    }

    private fun submission(f: Fixture): AndroidRecoverySubmission {
        val native = SyntheticRecoveryNative()
        val recovery = AndroidRecoverySession(native, { f.scheduler.now() }, AndroidRecoverySession.Mode.CREATE)
        recovery.beginConfirmation()
        repeat(3) { index -> native.dictionaryWords[index].forEach(recovery::type); recovery.select(index) }
        return AndroidRecoverySubmission(recovery, AndroidVaultProfile.STRONGBOX, f.coordinator)
    }

    @Test fun recoveryCancelWaitsForQueuedPreparationAndRejectsReplacementUntilClean() {
        val f = fixture()
        val submission = submission(f)
        val terminal = mutableListOf<Result<Unit>>()
        submission.submit { fail("Cancelled recovery must use its cleanup completion") }
        submission.cancel { terminal.add(it) }
        assertTrue(terminal.isEmpty())
        assertTrue(f.coordinator.isBusy)
        var rejected: Result<ByteArray?>? = null
        f.coordinator.exportAccount { rejected = it }
        assertEquals(VaultFailureCode.BUSY, (rejected!!.exceptionOrNull() as VaultFailure).code)
        f.scheduler.drain()
        assertTrue(terminal.single().isSuccess)
        assertFalse(f.coordinator.isBusy)
        assertNull(f.keys.current)
        assertTrue(f.auth.prompts.isEmpty())
        f.create()
        f.scheduler.drain()
        f.success()
        assertTrue(f.results.single().isSuccess)
    }

    @Test fun recoveryBackgroundDuringPreparedDeliveryReportsFailedKeyCleanupOnce() {
        val f = fixture()
        val submission = submission(f)
        val terminal = mutableListOf<Result<Unit>>()
        submission.submit { fail("Cancelled recovery must use its cleanup completion") }
        f.scheduler.workerOne()
        assertNotNull(f.keys.current)
        f.keys.cleanupNoop = true
        f.coordinator.pause()
        submission.cancel { terminal.add(it) }
        assertTrue(terminal.isEmpty())
        assertTrue(f.coordinator.isBusy)
        f.coordinator.resume()
        f.scheduler.drain()
        assertEquals(VaultFailureCode.STORAGE, (terminal.single().exceptionOrNull() as VaultFailure).code)
        assertTrue(f.coordinator.hasCleanupFault)
        assertTrue(f.auth.prompts.isEmpty())
        f.coordinator.exportAccount { f.results.add(it) }
        assertEquals(VaultFailureCode.STORAGE, f.failure())
    }

    @Test fun recoveryAuthenticationCancelReportsUnconfirmedAbortAndResetOnce() {
        val f = fixture()
        val submission = submission(f)
        val terminal = mutableListOf<Result<Unit>>()
        submission.submit { fail("Cancelled recovery must use its cleanup completion") }
        f.scheduler.drain()
        val prompt = f.auth.prompts.single()
        f.sessions.abortThrows = true
        f.sessions.resetSucceeds = false
        submission.cancel { terminal.add(it) }
        assertTrue(terminal.isEmpty())
        prompt.success(prompt.cipher)
        prompt.failure(VaultFailureCode.DENIED)
        f.scheduler.drain()
        assertEquals(VaultFailureCode.STORAGE, (terminal.single().exceptionOrNull() as VaultFailure).code)
        assertTrue(f.coordinator.hasCleanupFault)
        assertEquals(0, f.native.confirmations)
        assertNull(f.keys.current)
        f.coordinator.exportAccount { f.results.add(it) }
        assertEquals(VaultFailureCode.STORAGE, f.failure())
    }
}
