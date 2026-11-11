package com.chainapsis.seal

import java.nio.ByteBuffer
import java.nio.file.Path
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import javax.crypto.Cipher
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

private fun ByteBuffer.isZeroedDirectBuffer(): Boolean {
    if (!isDirect) return false
    val bytes = ByteArray(capacity())
    duplicate().apply { clear() }.get(bytes)
    return bytes.all { it == 0.toByte() }
}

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
    var rejectNextWorker = false
    override fun now() = clock
    private var isMain = true

    override fun requireMain() { check(isMain) }
    override fun worker(body: () -> Unit) {
        if (rejectNextWorker) { rejectNextWorker = false; throw IllegalStateException() }
        workers.addLast(body)
    }
    override fun main(body: () -> Unit) { mains.addLast(body) }
    override fun timeout(milliseconds: Long, body: () -> Unit): AutoCloseable = Timer(milliseconds, body).also { timers.add(it) }
    fun workerOne() {
        isMain = false
        try { workers.removeFirst().invoke() } finally { isMain = true }
    }
    fun takeWorker(): () -> Unit = workers.removeFirst()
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
        val cipher: Cipher, rawSuccess: (Cipher?) -> Unit, rawFailure: (VaultFailureCode) -> Unit,
        private val cancellationCallback: Boolean,
    ) : AutoCloseable {
        var cancelled = 0
        var throwOnClose = false
        var finished = false
        val queuedSuccess = rawSuccess
        val queuedFailure = rawFailure
        val success: (Cipher?) -> Unit = { value -> if (!finished) { finished = true; rawSuccess(value) } }
        val failure: (VaultFailureCode) -> Unit = { value -> if (!finished) { finished = true; rawFailure(value) } }
        override fun close() {
            if (cancelled == 0) {
                cancelled++
                if (throwOnClose) throw IllegalStateException("Synthetic prompt close failure")
                if (cancellationCallback) failure(VaultFailureCode.CANCELLED)
            }
        }
    }
    val prompts = mutableListOf<Prompt>()
    val reasons = mutableListOf<VaultAuthReason>()
    var cancelCallsBack = false
    var succeedSynchronously = false
    var throwAfterCallback = false
    override fun authenticate(
        cipher: Cipher, reason: VaultAuthReason, success: (Cipher?) -> Unit,
        failure: (VaultFailureCode) -> Unit,
    ): AutoCloseable = Prompt(cipher, success, failure, cancelCallsBack).also {
        reasons.add(reason)
        prompts.add(it)
        if (succeedSynchronously) success(cipher)
        if (throwAfterCallback) throw IllegalStateException("Synthetic prompt launch failure")
    }
}

private class RecordingAccountChannelResult : io.flutter.plugin.common.MethodChannel.Result {
    var successCalls = 0
    var serializedDisplay: ByteArray? = null
    var borrowedDisplay: ByteArray? = null
    var publishedId: String? = null
    var errorCode: String? = null
    var errorDetails: Any? = null

    override fun success(result: Any?) {
        successCalls++
        val value = result as Map<*, *>
        assertEquals(setOf("version", "id", "display", "lifetime"), value.keys)
        assertEquals(1, value["version"])
        assertTrue(AndroidQrLifetime.validatesChannelValue(value["lifetime"]))
        publishedId = value["id"] as String
        borrowedDisplay = value["display"] as ByteArray
        serializedDisplay = borrowedDisplay!!.copyOf()
    }

    override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
        this.errorCode = errorCode
        this.errorDetails = errorDetails
    }

    override fun notImplemented() = error("Unexpected notImplemented")
}

private class SyntheticVaultSessions : VaultNativeSessions {
    val passphraseToken = ByteArray(32) { 0x5a }
    var passphraseSubmitStatus = 0
    var passphraseCommitStatus = 0
    var passphraseCancelStatus = 0
    var passphraseBegins = 0
    var passphraseCommits = 0
    var passphraseCancels = 0
    var passphraseCloseBeginStatus = 15
    var passphraseCloseBeginPacketOverride: ByteArray? = null
    var beforePassphraseClose: () -> Unit = {}
    val passphraseClosePackets = mutableListOf<ByteArray>()
    var passphraseCloseCommitStatus = 0
    var passphraseCloseCommits = 0
    var passphraseKind = 1
    var passphraseStatusThrows = false
    var passphraseStatusQueries = 0
    val passphraseInputs = mutableListOf<Pair<ByteArray, ByteArray>>()
    override fun beginPassphrase(): ByteArray {
        passphraseBegins++
        return passphraseToken.copyOf()
    }
    override fun submitPassphrase(
        token: ByteArray,
        first: ByteBuffer,
        firstLength: Int,
        confirmation: ByteBuffer,
        confirmationLength: Int,
    ): Int {
        assertArrayEquals(passphraseToken, token)
        val firstCopy = ByteArray(firstLength).also { first.duplicate().get(it) }
        val confirmationCopy = ByteArray(confirmationLength).also { confirmation.duplicate().get(it) }
        passphraseInputs.add(firstCopy to confirmationCopy)
        return passphraseSubmitStatus
    }
    override fun commitPassphrase(token: ByteArray): Int {
        assertArrayEquals(passphraseToken, token)
        passphraseCommits++
        return passphraseCommitStatus
    }
    override fun cancelPassphrase(token: ByteArray): Int {
        passphraseCancels++
        return passphraseCancelStatus
    }
    override fun beginPassphraseClose(): ByteArray {
        beforePassphraseClose()
        return (passphraseCloseBeginPacketOverride?.copyOf()
        ?: ByteBuffer.allocate(36)
            .putInt(passphraseCloseBeginStatus)
            .apply { if (passphraseCloseBeginStatus == 0) put(passphraseToken) }
            .array()).also(passphraseClosePackets::add)
    }
    override fun commitPassphraseClose(token: ByteArray): Int {
        passphraseCloseCommits++
        return passphraseCloseCommitStatus
    }
    override fun passphraseStatus(): ByteArray {
        passphraseStatusQueries++
        if (passphraseStatusThrows) throw IllegalStateException()
        return ByteBuffer.allocate(8).putInt(0).putInt(passphraseKind).array()
    }
    var finishExport: (ByteArray) -> ByteArray = { throw VaultFailure(VaultFailureCode.NATIVE) }
    override fun finishAccountExport(token: ByteArray) = finishExport(token)
    val exportBegins = mutableListOf<Pair<Int, ByteArray>>()
    val exportTokens = mutableListOf<ByteArray>()
    val cancelledExports = mutableListOf<ByteArray>()
    val cancelledExportReferences = mutableListOf<ByteArray>()
    var exportBeginRejection: Int? = null
    var exportBeginThrows = false
    var exportCancelStatus = 0
    var exportLifetimeKind = AndroidQrLifetime.TIMED_TAG
    var exportRemainingMs = 120_000
    override fun beginAccountExport(kind: Int, intent: ByteArray): ByteArray {
        exportBegins.add(kind to intent.copyOf())
        exportBeginRejection?.let { throw VaultBeginRejection(it) }
        if (exportBeginThrows) throw VaultFailure(VaultFailureCode.NATIVE)
        val token = ByteArray(32) { index ->
            if (index == 0) kind.toByte() else (exportBegins.size + index).toByte()
        }.also { exportTokens.add(it) }
        return ByteBuffer.allocate(44).putInt(0).put(token)
            .putInt(exportLifetimeKind).putInt(exportRemainingMs).array()
    }
    override fun cancelAccountExport(token: ByteArray): Int {
        cancelledExportReferences.add(token)
        cancelledExports.add(token.copyOf())
        return exportCancelStatus
    }
    var phraseBegins = 0
    var phraseBeginRejection: Int? = null
    var phraseBeginThrows = false
    var phraseHandleOverride: ByteArray? = null
    override fun beginPhrase(): ByteArray {
        phraseBegins++
        phraseBeginRejection?.let { throw VaultBeginRejection(it) }
        if (phraseBeginThrows) throw VaultFailure(VaultFailureCode.NATIVE)
        return phraseHandleOverride?.copyOf() ?: ByteArray(32) { phraseBegins.toByte() }
    }
    var begins = 0
    var leaseStatus = 0
    var abortStatus = 0
    var abortThrows = false
    var resetSucceeds = true
    var resets = 0
    var beginThrows = false
    var beginRejection: Int? = null
    var hiddenOwner = false
    val abortedDrafts = mutableListOf<ByteArray>()
    val cancelledAddressHandles = mutableListOf<ByteArray>()
    var addressCancelStatus = 0
    var addressCancel: ((ByteArray) -> Int)? = null
    val abortedLeases = mutableListOf<ByteArray>()
    val admittedBindings = mutableListOf<ByteArray>()
    val renderedSources = mutableListOf<ByteArray>()
    val renderedLeases = mutableListOf<ByteArray>()
    val renderPackets = mutableListOf<ByteArray>()
    var beforeRender: (() -> Unit)? = null
    var renderStatus = 0
    var renderThrows = false
    var renderPacketOverride: ByteArray? = null
    override fun renderResponse(lease: ByteArray, response: ByteArray): ByteArray {
        renderedSources.add(response)
        renderedLeases.add(lease.copyOf())
        beforeRender?.invoke()
        if (renderThrows) throw IllegalStateException()
        val payload = if (renderStatus == 0) "{}".encodeToByteArray() else byteArrayOf()
        return (renderPacketOverride ?: ByteBuffer.allocate(4 + payload.size).putInt(renderStatus).put(payload).array())
            .also(renderPackets::add)
    }
    val pairingRenderedSources = mutableListOf<ByteArray>()
    val pairingRenderedCopies = mutableListOf<ByteArray>()
    var pairingRenderStatus = 0
    var beforePairingRender: (() -> Unit)? = null
    var pairingRenderThrows = false
    var pairingDisplay = "{\"ok\":true,\"kind\":\"account\",\"frames\":[]}".encodeToByteArray()
    override fun renderAccount(pairing: ByteArray): ByteArray {
        pairingRenderedSources.add(pairing)
        pairingRenderedCopies.add(pairing.copyOf())
        beforePairingRender?.invoke()
        if (pairingRenderThrows) throw IllegalStateException()
        val payload = if (pairingRenderStatus == 0) pairingDisplay.copyOf() else byteArrayOf()
        return ByteBuffer.allocate(12 + payload.size).putInt(pairingRenderStatus).putInt(0).putInt(0).put(payload).array()
    }
    override fun begin(binding: ByteArray): ByteArray {
        check(binding.size == 128)
        begins++
        admittedBindings.add(binding.copyOf())
        beginRejection?.let { throw VaultBeginRejection(it) }
        hiddenOwner = true
        if (beginThrows) throw VaultFailure(VaultFailureCode.NATIVE)
        return ByteArray(32) { begins.toByte() }
    }
    override fun beginIndependentBatch(binding: ByteArray): ByteArray {
        check(binding.size == 96)
        return begin(ByteArray(128).also { binding.copyInto(it, endIndex = binding.size) })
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
    override fun cancelHandle(handle: ByteArray): Int {
        cancelledAddressHandles.add(handle.copyOf())
        return if (addressCancelStatus != 0) addressCancelStatus else addressCancel?.invoke(handle) ?: 0
    }
    override fun reset(): Boolean {
        resets++
        if (resetSucceeds) hiddenOwner = false
        return resetSucceeds
    }
}

private class RecordingCredentialHandoff : CredentialHandoff {
    var rejection: VaultFailureCode? = null
    var acceptsLaunch = true
    var dartBegins = 0
    var nativeBegins = 0
    override fun begin(
        purpose: String,
        id: String?,
        remainingMs: Int,
        completion: (Result<CredentialHandoffTicket>) -> Unit,
    ) {
        dartBegins++
        rejection?.let { completion(Result.failure(VaultFailure(it))); return }
        completion(Result.success(CredentialHandoffTicket(purpose, id, "01".repeat(32))))
    }
    override fun beginNative(
        purpose: String,
        remainingMs: Int,
        completion: (Result<CredentialHandoffTicket>) -> Unit,
    ) {
        nativeBegins++
        rejection?.let { completion(Result.failure(VaultFailure(it))); return }
        completion(Result.success(CredentialHandoffTicket(purpose, null, "02".repeat(32))))
    }
    override fun launched(ticket: CredentialHandoffTicket) = acceptsLaunch
    override fun complete(ticket: CredentialHandoffTicket, delivery: () -> Unit) = delivery()
    override fun revoke(ticket: CredentialHandoffTicket) = Unit
}

class VaultCoordinatorTest {
    @Test fun typedLocalRefusalsRetainTheirCauseAcrossNativePackets() {
        val cases = mapOf(
            1 to VaultFailureCode.INVALID_INPUT, 3 to VaultFailureCode.BINDING_MISMATCH,
            8 to VaultFailureCode.SIGNING_FAILED, 11 to VaultFailureCode.NETWORK_MISMATCH,
            13 to VaultFailureCode.RESOURCE_LIMIT, 19 to VaultFailureCode.UNSUPPORTED_ADDRESS,
            20 to VaultFailureCode.CONSENSUS_BRANCH_EXPIRY,
            21 to VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED,
            22 to VaultFailureCode.UNSUPPORTED_REQUEST, 23 to VaultFailureCode.UNSUPPORTED_VERSION,
        )
        for ((status, code) in cases) {
            assertEquals(code, unifiedFailure(status))
            assertEquals(code, VaultBeginRejection(status).code)
            for (consume in listOf<(ByteArray) -> ByteArray>(
                    { consumeNativeProductPacket(it, 1024) }, ::consumeNativeDisplayPacket)) {
                val packet = ByteBuffer.allocate(4).putInt(status).array()
                val failure = runCatching { consume(packet) }.exceptionOrNull() as VaultFailure
                assertEquals(code, failure.code)
                assertTrue(packet.all { it == 0.toByte() })
            }
            val account = ByteBuffer.allocate(12).putInt(status).array()
            val failure = runCatching { consumeNativeAccountDisplayPacket(account) }.exceptionOrNull() as VaultFailure
            assertEquals(code, failure.code)
            assertTrue(account.all { it == 0.toByte() })
        }
    }

    @Test fun systemAuthenticationErrorsKeepCancellationConsistentWithCredentialOnlyIntents() {
        assertEquals(VaultFailureCode.CANCELLED,
            vaultAuthenticationError(android.hardware.biometrics.BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED))
        assertEquals(VaultFailureCode.CANCELLED,
            vaultAuthenticationError(android.hardware.biometrics.BiometricPrompt.BIOMETRIC_ERROR_CANCELED))
        for (case in authenticationErrorCases) {
            assertEquals("platform ${case.platformCode}", case.vault, vaultAuthenticationError(case.platformCode))
            assertEquals("credential ${case.platformCode}", case.credential,
                deviceCredentialAuthenticationError(case.platformCode))
        }
        assertEquals(VaultFailureCode.AUTHENTICATION_LOCKED,
            vaultAuthenticationError(android.hardware.biometrics.BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT))
        assertEquals(VaultFailureCode.AUTHENTICATION_LOCKED,
            vaultAuthenticationError(android.hardware.biometrics.BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT_PERMANENT))
        assertEquals(VaultFailureCode.AUTHENTICATION_TIMEOUT,
            vaultAuthenticationError(android.hardware.biometrics.BiometricPrompt.BIOMETRIC_ERROR_TIMEOUT))
        assertEquals(VaultFailureCode.AUTHENTICATION_FAILED,
            vaultAuthenticationError(android.hardware.biometrics.BiometricPrompt.BIOMETRIC_ERROR_UNABLE_TO_PROCESS))
    }

    @Test fun closedRoundContinuationSurvivesBeginAndReviewPacketsWithoutAnyAuthority() {
        val expected = VaultFailureCode.ROUND_CONTINUATION_UNAVAILABLE
        assertEquals(expected, VaultBeginRejection(26).code)
        val begin = ByteBuffer.allocate(36).putInt(26).array()
        assertEquals(expected, (runCatching { consumeNativeBeginPacket(begin) }
            .exceptionOrNull() as VaultBeginRejection).code)
        assertTrue(begin.all { it == 0.toByte() })
        for (consume in listOf<(ByteArray) -> ByteArray>(
            { consumeNativeProductPacket(it, 1024) }, ::consumeNativeDisplayPacket)) {
            val packet = ByteBuffer.allocate(4).putInt(26).array()
            assertEquals(expected, (runCatching { consume(packet) }.exceptionOrNull() as VaultFailure).code)
            assertTrue(packet.all { it == 0.toByte() })
        }
    }

    @Test fun credentialPromptUsesTheProductTitle() {
        assertEquals(R.string.native_auth_vault_title, VaultAuthPrompt.titleResource)
    }

    @get:Rule val temporary = TemporaryFolder()

    private class Fixture(
        path: Path,
        decrypt: (Cipher, ByteArray) -> ByteArray = { cipher, ciphertext -> cipher.doFinal(ciphertext) },
        realHandoff: Boolean = false,
    ) {
        val keys = SyntheticVaultKeys()
        val native = SyntheticVaultNative()
        val blobs = jvmVaultBlobs(path)
        val expectations = SyntheticVaultExpectations()
        val storageGate = AndroidVaultStorageGate()
        val owner = storageGate.reserveOwner()
        val store = AndroidVaultStore(
            keys, blobs, native, expectations, owner, decrypt = decrypt,
        )
        val scheduler = ManualVaultScheduler()
        val auth = ManualVaultAuthenticator()
        val sessions = SyntheticVaultSessions()
        val admission = AndroidRustAdmission()
        val cameras = CameraAdmissionRegistry()
        val handoff = RecordingCredentialHandoff()
        val handoffPhases = mutableListOf<String>()
        var retryableCreationFailures = 0
        var creationPrepareCount = 0
        private val exactHandoff: AndroidCredentialHandoff by lazy {
            AndroidCredentialHandoff(
                channel = { null }, foreground = { foreground }, now = scheduler::now,
                onRevoked = { coordinator.retireForInactivity() },
                transport = { packet, reply ->
                    handoffPhases += packet.getValue("phase") as String
                    reply?.success(mapOf("version" to 1, "accepted" to true))
                    true
                },
                timeout = scheduler::timeout,
            )
        }
        val sharedSpendAborts = mutableListOf<ByteArray>()
        val sharedSpendRollbacks = mutableListOf<ByteArray>()
        val coordinator: AndroidVaultCoordinator = AndroidVaultCoordinator(
            store = { exact ->
                check(exact === owner)
                val base = store.coordinatorFixture()
                object : VaultProtectedStore by base {
                    override fun prepareCreation(
                        profile: AndroidVaultProfile,
                        passcode: ByteArray
                    ): VaultProtectedCreation {
                        creationPrepareCount++
                        val prepared = base.prepareCreation(profile, passcode)
                        if (retryableCreationFailures == 0) return prepared
                        return object : VaultProtectedCreation by prepared {
                            private var retryable = false
                            override val retryableFailure get() = retryable

                            override fun confirmAndPersist(
                                authenticated: Cipher?,
                                token: ByteArray,
                                answers: ByteArray,
                                lifetime: AndroidVaultLifetime,
                                ticket: AndroidVaultLifetime.Ticket,
                                viewingToken: ByteArray?
                            ): ByteArray {
                                retryableCreationFailures--
                                retryable = true
                                throw VaultFailure(VaultFailureCode.STORAGE)
                            }

                            override fun completeRestoreAndPersist(
                                authenticated: Cipher?,
                                token: ByteArray,
                                lifetime: AndroidVaultLifetime,
                                ticket: AndroidVaultLifetime.Ticket,
                                viewingToken: ByteArray?
                            ): ByteArray = confirmAndPersist(
                                authenticated,
                                token,
                                ByteArray(0),
                                lifetime,
                                ticket,
                                viewingToken
                            )
                        }
                    }
                }
            },
            admission = admission,
            authenticator = auth,
            scheduler = scheduler,
            sessions = sessions,
            owner = { owner },
            onCustodyAdmission = { cameras.invalidate()?.invoke() },
            sharedSpendLeaseStatus = { _, _ -> 0 },
            sharedSpendLeaseAbort = { _, lease ->
                sharedSpendAborts.add(lease.copyOf())
                0
            },
            sharedSpendLeaseRollback = { _, lease ->
                sharedSpendRollbacks.add(lease.copyOf())
                ByteBuffer.allocate(12)
                    .putInt(0)
                    .putInt(AndroidQrLifetime.TIMED_TAG)
                    .putInt(120_000)
                    .array()
            },
            nativeAccess = native,
            credentialHandoff = if (realHandoff) exactHandoff else handoff,
        )
        var foreground = true
        var registerSucceeds = true
        var registerThrows = false
        var revocations = 0
        var addressBegins = 0
        var addressBeginOverride: ByteArray? = null
        val addressResults = mutableListOf<Result<Map<String, Any>>>()
        val addressScans = AndroidVaultAddressScan(coordinator, scheduler, { foreground }, { cameras.hasOwner }, {
            addressBegins++
            val token = ByteArray(32) { (64 + addressBegins).toByte() }
            native.activeScan = token.copyOf()
            addressBeginOverride?.copyOf() ?: ByteBuffer.allocate(44).putInt(0).put(token)
                .putInt(AndroidQrLifetime.TIMED_TAG).putInt(120_000).array()
        }, native::classifyAddressCandidate,
            { cameras.beginScan(it, CameraPurpose.RECEIVE_ADDRESS) },
            { cameras.clearHandle(it)?.invoke() }, native::cancelHandle, { revocations++ }, { 2 })
        val reviewScans = AndroidVaultReviewScan(coordinator, scheduler, { foreground }, { cameras.hasOwner }, { handle ->
            admission.transition {
                if (registerThrows) throw IllegalStateException()
                registerSucceeds && cameras.beginScan(handle, CameraPurpose.REQUEST_REVIEW)
            }
        }, { handle -> admission.transition { cameras.clearHandle(handle)?.invoke() } },
            { handle -> admission.transition { native.cancelHandle(handle) } }, { revocations++ })
        val results = mutableListOf<Result<ByteArray?>>()
        val creationRetries = mutableListOf<Pair<VaultFailureCode, () -> Boolean>>()
        fun creationRetry(code: VaultFailureCode, retry: () -> Boolean) { creationRetries.add(code to retry) }

        init { sessions.addressCancel = native::cancelHandle; sessions.finishExport = native::exportFinish; coordinator.resume() }

        fun create() {
            coordinator.createConfirmedDraft(AndroidVaultProfile.STRONGBOX, byteArrayOf(49,50,51,52,53,54), ByteArray(32) { 7 },
                ByteArray(6) { 2 }, scheduler.now() + 300_000, ::creationRetry) { results.add(it) }
        }
        fun existingVault() {
            val lifetime = AndroidVaultLifetime().also { it.resume() }
            val ticket = lifetime.reserve()
            store.prepareCreation(AndroidVaultProfile.STRONGBOX).use {
                it.confirmAndPersist(it.cipher, ByteArray(32), ByteArray(6), lifetime, ticket)
            }
            native.confirmations = 0
        }
        fun success() {
            auth.prompts.lastOrNull { !it.finished }?.let { it.success(it.cipher) }
            scheduler.drain()
        }
        fun failure() = (results.single().exceptionOrNull() as VaultFailure).code
    }

    private fun fixture(
        decrypt: (Cipher, ByteArray) -> ByteArray = { cipher, ciphertext -> cipher.doFinal(ciphertext) },
    ) = Fixture(temporary.newFolder().toPath(), decrypt)

    @Test fun realHandoffBlocksSynchronousSuccessWhenAuthenticateThenThrows() {
        val f = Fixture(temporary.newFolder().toPath(), realHandoff = true)
        f.existingVault()
        f.auth.succeedSynchronously = true
        f.auth.throwAfterCallback = true
        f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000) { f.results.add(it.map { null }) }
        f.scheduler.drain()
        assertEquals(listOf("begin", "end"), f.handoffPhases)
        assertEquals(0, f.native.signatures)
        assertTrue(f.results.single().isFailure)
        assertEquals(1, f.sessions.passphraseClosePackets.size)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun realHandoffDeliversSynchronousSuccessOnlyAfterNormalAuthenticateReturn() {
        val f = Fixture(temporary.newFolder().toPath(), realHandoff = true)
        f.existingVault()
        f.auth.succeedSynchronously = true
        f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000) { f.results.add(it.map { null }) }
        f.scheduler.drain()
        assertEquals(listOf("begin", "launched", "end"), f.handoffPhases)
        assertEquals(1, f.native.signatures)
        assertTrue(f.results.single().isSuccess)
        assertTrue(f.sessions.passphraseClosePackets.isEmpty())
    }

    @Test fun coldViewingBootstrapRequiresOneCredentialReadAndThenServesMetadataOnly() {
        AndroidViewingBootstrapState.removed()
        val f = fixture()
        try {
            f.existingVault()
            assertEquals(VaultFailureCode.AUTHENTICATION_REQUIRED, f.coordinator.viewingInventoryFailure())

            var result: Result<Unit>? = null
            f.coordinator.bootstrapViewing { result = it }
            f.scheduler.drain()
            assertEquals(1, f.auth.prompts.size)
            assertNull(result)
            f.success()

            assertTrue(result!!.isSuccess)
            assertTrue(f.native.viewingReady)
            assertEquals(1, f.native.viewingPrepares)
            assertNull(f.coordinator.viewingInventoryFailure())
            assertEquals(1, f.auth.prompts.size)
        } finally {
            AndroidViewingBootstrapState.removed()
        }
    }

    @Test fun coldViewingBootstrapFailureSurvivesHostRecreationUntilExplicitRetry() {
        for (code in listOf(
            VaultFailureCode.CANCELLED,
            VaultFailureCode.DENIED,
            VaultFailureCode.EXPIRED,
            VaultFailureCode.AUTHENTICATION_FAILED,
            VaultFailureCode.AUTHENTICATION_LOCKED,
            VaultFailureCode.AUTHENTICATION_TIMEOUT,
            VaultFailureCode.AUTHENTICATION_UNAVAILABLE,
        )) {
            AndroidViewingBootstrapState.removed()
            val f = fixture()
            try {
                f.existingVault()
                var first: Result<Unit>? = null
                f.coordinator.bootstrapViewing { first = it }
                f.scheduler.drain()
                f.auth.prompts.single().failure(code)
                f.scheduler.drain()

                assertEquals(code, (first!!.exceptionOrNull() as VaultFailure).code)
                assertEquals(code, f.coordinator.viewingInventoryFailure())
                assertFalse(f.native.viewingReady)
                assertEquals(1, f.auth.prompts.size)

                // A recreated host reads only the fixed process state. It must
                // not convert the prior terminal result into a new cold prompt.
                assertEquals(code, f.coordinator.viewingInventoryFailure())
                assertEquals(1, f.auth.prompts.size)

                var retry: Result<Unit>? = null
                f.coordinator.bootstrapViewing { retry = it }
                f.scheduler.drain()
                assertEquals(2, f.auth.prompts.size)
                f.auth.prompts.last().success(f.auth.prompts.last().cipher)
                f.scheduler.drain()
                assertTrue(retry!!.isSuccess)
                assertTrue(f.native.viewingReady)
            } finally {
                AndroidViewingBootstrapState.removed()
            }
        }
    }

    @Test fun platformAuthenticationErrorMatrixPreservesEachIntentAndExplicitRetry() {
        for (intent in listOf("viewing", "phrase", "network", "shared", "round", "create", "restore")) {
            for (case in authenticationErrorCases) {
                AndroidViewingBootstrapState.removed()
                var decryptions = 0
                val f = fixture { cipher, ciphertext -> decryptions++; cipher.doFinal(ciphertext) }
                val creating = intent in setOf("create", "restore")
                val signing = intent in setOf("shared", "round")
                val context = "$intent/platform ${case.platformCode}"
                try {
                    if (!creating) f.existingVault()
                    if (intent == "network") f.native.networkPreparation = { token, payload ->
                        assertArrayEquals(ByteArray(32) { 9 }, token)
                        assertArrayEquals(f.native.expected, payload)
                        0
                    }
                    val deadline = f.scheduler.now() + if (creating) 300_000 else 120_000
                    val begin = {
                        when (intent) {
                            "viewing" -> f.coordinator.bootstrapViewing { f.results.add(it.map { null }) }
                            "phrase" -> f.coordinator.revealPhrase("ab".repeat(32), deadline, {}, f.results::add)
                            "network" -> f.coordinator.prepareNetworkEntry(ByteArray(32) { 9 }) { f.results.add(it.map { null }) }
                            "shared" -> f.coordinator.finish("ab".repeat(32), SharedSpendProfile.SHARED_SPEND,
                                ByteArray(32) { 8 }, deadline) { f.results.add(it.map { null }) }
                            "round" -> f.coordinator.finishRound("ab".repeat(32), ByteArray(32) { 7 },
                                ByteArray(32) { 8 }, ByteArray(32) { 9 }, deadline) { f.results.add(it.map { null }) }
                            "create" -> f.create()
                            "restore" -> f.coordinator.completeRestoredDraft(AndroidVaultProfile.STRONGBOX, byteArrayOf(49,50,51,52,53,54),
                                ByteArray(32) { 7 }, deadline, f::creationRetry, f.results::add)
                            else -> error("Unknown synthetic authentication intent")
                        }
                    }
                    begin()
                    f.scheduler.drain()
                    val prompt = f.auth.prompts.single()
                    assertEquals(context, 0, decryptions)
                    prompt.failure(vaultAuthenticationError(case.platformCode))
                    assertTrue(context, f.results.isEmpty())
                    f.scheduler.drain()
                    assertEquals(context, 0, decryptions)
                    assertEquals(context, 0, f.native.viewingInvalidates)
                    assertFalse(context, f.coordinator.hasCleanupFault)
                    val expected = if ((creating || signing) && case.vault == VaultFailureCode.CANCELLED)
                        VaultFailureCode.AUTHENTICATION_CANCELLED else case.vault
                    if (creating) {
                        assertTrue(context, f.results.isEmpty())
                        assertEquals(context, expected, f.creationRetries.single().first)
                        assertEquals(context, 0, f.native.confirmations + f.native.restores)
                        assertEquals(context, 0, f.keys.deleted)
                        assertEquals(context, deadline, f.scheduler.clock + f.scheduler.timers.single().milliseconds)
                        assertTrue(context, f.creationRetries.single().second())
                        assertSame(prompt.cipher, f.auth.prompts.last().cipher)
                        f.success()
                        assertTrue(context, f.results.single().isSuccess)
                    } else {
                        assertEquals(context, expected, f.failure())
                        assertFalse(context, f.coordinator.isBusy)
                        if (signing) {
                            assertEquals(context, 1, if (intent == "round") f.native.roundRollbacks.size
                                else f.sharedSpendRollbacks.size)
                        } else {
                            if (intent == "viewing") {
                                assertEquals(context, expected, f.coordinator.viewingInventoryFailure())
                                assertEquals(context, expected, f.coordinator.viewingInventoryFailure())
                            }
                            f.results.clear()
                            begin()
                            f.scheduler.drain()
                            assertEquals(context, 2, f.auth.prompts.size)
                            f.success()
                            assertTrue(context, f.results.single().isSuccess)
                        }
                    }
                    val completed = f.results.size
                    prompt.queuedSuccess(prompt.cipher)
                    prompt.queuedFailure(VaultFailureCode.CANCELLED)
                    f.scheduler.drain()
                    assertEquals(context, completed, f.results.size)
                } finally { AndroidViewingBootstrapState.removed() }
            }
        }
    }

    @Test fun handoffRefusalBeforePromptPreservesRetryableInventoryAndNeverReadsTheKey() {
        for (intent in listOf("viewing", "phrase", "network")) for (code in listOf(
            VaultFailureCode.INACTIVE, VaultFailureCode.BUSY, VaultFailureCode.CANCELLED, VaultFailureCode.EXPIRED)) {
            AndroidViewingBootstrapState.removed()
            val f = fixture { _, _ -> error("A refused prompt cannot decrypt") }
            try {
                f.existingVault()
                f.handoff.rejection = code
                val begin = {
                    when (intent) {
                        "viewing" -> f.coordinator.bootstrapViewing { f.results.add(it.map { null }) }
                        "phrase" -> f.coordinator.revealPhrase("ab".repeat(32), f.scheduler.now() + 120_000,
                            {}, f.results::add)
                        "network" -> f.coordinator.prepareNetworkEntry(ByteArray(32) { 9 }) { f.results.add(it.map { null }) }
                        else -> error("Unknown synthetic admission intent")
                    }
                }
                begin()
                f.scheduler.drain()
                val expected = if (code == VaultFailureCode.CANCELLED) VaultFailureCode.INACTIVE else code
                assertEquals(expected, f.failure())
                if (intent == "viewing") assertEquals(expected, f.coordinator.viewingInventoryFailure())
                assertTrue(f.auth.prompts.isEmpty())
                assertFalse(f.coordinator.hasCleanupFault)
                assertEquals(0, f.native.viewingInvalidates)
                f.results.clear()
                f.handoff.rejection = null
                begin()
                f.scheduler.drain()
                assertEquals(1, f.auth.prompts.size)
                assertTrue(f.results.isEmpty())
            } finally {
                f.coordinator.retireForInactivity(); f.scheduler.drain()
                AndroidViewingBootstrapState.removed()
            }
        }
    }

    @Test fun failedLaunchAcknowledgementAfterAuthenticatorInvocationIsTerminal() {
        AndroidViewingBootstrapState.removed()
        val f = fixture()
        try {
            f.existingVault(); f.handoff.acceptsLaunch = false
            f.coordinator.bootstrapViewing { f.results.add(it.map { null }) }
            f.scheduler.drain()
            assertEquals(VaultFailureCode.AUTHENTICATION_CANCELLED, f.failure())
            assertEquals(VaultFailureCode.AUTHENTICATION_CANCELLED, f.coordinator.viewingInventoryFailure())
            assertEquals(1, f.auth.prompts.single().cancelled)
            assertEquals(0, f.native.viewingPrepares + f.native.viewingInvalidates)
            f.results.clear(); f.handoff.acceptsLaunch = true
            f.coordinator.bootstrapViewing { f.results.add(it.map { null }) }
            f.scheduler.drain(); f.success()
            assertTrue(f.results.single().isSuccess)
        } finally { AndroidViewingBootstrapState.removed() }
    }

    @Test fun backgroundAfterAuthenticatorInvocationIsTerminalAndRequiresExplicitRetry() {
        AndroidViewingBootstrapState.removed()
        val f = fixture { _, _ -> error("Backgrounded authentication cannot decrypt") }
        try {
            f.existingVault()
            f.coordinator.bootstrapViewing { f.results.add(it.map { null }) }
            f.scheduler.drain()
            assertEquals(1, f.auth.prompts.size)
            assertTrue(f.results.isEmpty())

            f.coordinator.pause()
            f.scheduler.drain()
            assertEquals(VaultFailureCode.AUTHENTICATION_CANCELLED, f.failure())
            assertEquals(VaultFailureCode.AUTHENTICATION_CANCELLED,
                f.coordinator.viewingInventoryFailure())
            assertEquals(1, f.auth.prompts.single().cancelled)
            assertEquals(0, f.native.viewingPrepares + f.native.viewingInvalidates)
            assertFalse(f.coordinator.isBusy)

            f.coordinator.resume()
            f.scheduler.drain()
            assertEquals(1, f.auth.prompts.size)
            f.results.clear()
            f.coordinator.bootstrapViewing { f.results.add(it.map { null }) }
            f.scheduler.drain()
            assertEquals(2, f.auth.prompts.size)
            assertTrue(f.results.isEmpty())
        } finally {
            f.coordinator.retireForInactivity(); f.scheduler.drain()
            AndroidViewingBootstrapState.removed()
        }
    }

    @Test fun genuineBootstrapKeyInvalidationDoesNotBecomeAnAuthenticationRetry() {
        AndroidViewingBootstrapState.removed()
        val f = fixture { _, _ -> throw android.security.keystore.KeyPermanentlyInvalidatedException() }
        try {
            f.existingVault()
            f.coordinator.bootstrapViewing { f.results.add(it.map { null }) }
            f.scheduler.drain(); f.success()
            assertEquals(VaultFailureCode.CUSTODY_CORRUPT, f.failure())
            assertEquals(VaultFailureCode.UNAVAILABLE, f.coordinator.viewingInventoryFailure())
            assertEquals(1, f.native.viewingInvalidates)
            f.results.clear()
            f.coordinator.bootstrapViewing { f.results.add(it.map { null }) }
            assertEquals(VaultFailureCode.UNAVAILABLE, f.failure())
            assertEquals(1, f.auth.prompts.size)
        } finally { AndroidViewingBootstrapState.removed() }
    }

    @Test fun uncertainBootstrapCleanupRemainsStorageAndCannotOfferAnotherPrompt() {
        AndroidViewingBootstrapState.removed()
        val f = fixture()
        try {
            f.existingVault(); f.native.viewingCancelStatus = 9
            f.coordinator.bootstrapViewing { f.results.add(it.map { null }) }
            f.scheduler.drain()
            f.auth.prompts.single().failure(vaultAuthenticationError(5))
            f.scheduler.drain()
            assertEquals(VaultFailureCode.STORAGE, f.failure())
            assertTrue(f.coordinator.hasCleanupFault)
            assertEquals(VaultFailureCode.UNAVAILABLE, f.coordinator.viewingInventoryFailure())
            f.results.clear()
            f.coordinator.bootstrapViewing { f.results.add(it.map { null }) }
            assertEquals(VaultFailureCode.UNAVAILABLE, f.failure())
            assertEquals(1, f.auth.prompts.size)
        } finally { AndroidViewingBootstrapState.removed() }
    }

    @Test fun everyNonDartCredentialPromptUsesOneNativeLifecycleHandoff() {
        fun verify(start: (Fixture) -> Unit) {
            val f = fixture()
            f.existingVault()
            start(f)
            f.scheduler.drain()
            assertEquals(1, f.handoff.nativeBegins)
            assertEquals(0, f.handoff.dartBegins)
            assertEquals(1, f.auth.prompts.size)
            f.coordinator.cancel()
            f.scheduler.drain()
        }

        verify { f ->
            f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000) {}
        }
        verify { f ->
            f.coordinator.revealPhrase("ef".repeat(32), f.scheduler.now() + 120_000, {}) {}
        }

        val creation = fixture()
        creation.create()
        creation.scheduler.drain()
        assertEquals(1, creation.handoff.nativeBegins)
        assertEquals(0, creation.handoff.dartBegins)
        assertEquals(1, creation.auth.prompts.size)
        creation.coordinator.cancel()
        creation.scheduler.drain()
    }

    @Test fun passphraseOpenSubmitsBeforeOneProtectedReadAndCommitsAfterCleanup() {
        val f = fixture()
        f.existingVault()
        val retries = mutableListOf<VaultFailureCode>()
        var final: Result<ByteArray?>? = null
        val id = "ab".repeat(32)

        assertTrue(f.coordinator.beginPassphrase(
            id,
            retries::add,
        ) { final = it })
        assertEquals(1, f.sessions.passphraseBegins)
        assertTrue(f.auth.prompts.isEmpty())
        assertEquals(0, f.native.passphrasePrepares)

        val first = ByteBuffer.allocateDirect(5).put("alpha".encodeToByteArray()).apply { flip() }
        val confirmation = ByteBuffer.allocateDirect(5).put("alpha".encodeToByteArray()).apply { flip() }
        var submitted: Result<AndroidPassphraseSubmitResult>? = null
        f.coordinator.submitPassphrase(id, first, 5, confirmation, 5) { submitted = it }

        assertEquals(AndroidPassphraseSubmitResult.ACCEPTED, submitted!!.getOrThrow())
        assertArrayEquals("alpha".encodeToByteArray(), f.sessions.passphraseInputs.single().first)
        assertTrue(f.auth.prompts.isEmpty())
        f.scheduler.drain()
        assertEquals(0, f.native.passphrasePrepares)
        assertEquals(1, f.auth.prompts.size)
        assertEquals(VaultAuthReason.PASSPHRASE_OPEN, f.auth.reasons.single())
        assertEquals(1, f.handoff.nativeBegins)
        assertNull(final)

        f.success()

        assertTrue(final!!.isSuccess)
        assertEquals(1, f.native.passphrasePrepares)
        assertTrue(f.native.passphraseBufferWasDirect)
        assertEquals(1, f.sessions.passphraseCommits)
        assertEquals(0, f.sessions.passphraseCancels)
        assertTrue(f.sessions.passphraseToken.all { it == 0x5a.toByte() })
        assertTrue(retries.isEmpty())
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun matchingSpacePassphrasesReachAuthenticationWithExactRawInput() {
        for (value in listOf(" ", " alpha ", "a\u00a0\u3000b")) {
            val f = fixture()
            f.existingVault()
            val id = "bc".repeat(32)
            assertTrue(hasPassphraseSpaceWarning(value))
            assertTrue(f.coordinator.beginPassphrase(id, {}) {})
            val expected = value.encodeToByteArray()
            val first = ByteBuffer.allocateDirect(expected.size).put(expected).apply { flip() }
            val second = ByteBuffer.allocateDirect(expected.size).put(expected).apply { flip() }
            var submitted: AndroidPassphraseSubmitResult? = null
            f.coordinator.submitPassphrase(id, first, expected.size, second, expected.size) {
                submitted = it.getOrThrow()
            }
            assertEquals(AndroidPassphraseSubmitResult.ACCEPTED, submitted)
            assertArrayEquals(expected, f.sessions.passphraseInputs.single().first)
            assertArrayEquals(expected, f.sessions.passphraseInputs.single().second)
            f.scheduler.drain()
            assertEquals(1, f.auth.prompts.size)
            assertEquals(VaultAuthReason.PASSPHRASE_OPEN, f.auth.reasons.single())
            f.coordinator.cancelPassphrase(id) {}
            f.scheduler.drain()
        }
    }

    @Test fun cancelledPassphraseCredentialRetriesTheSameAcceptedToken() {
        val f = fixture()
        f.existingVault()
        val retries = mutableListOf<VaultFailureCode>()
        var final: Result<ByteArray?>? = null
        val id = "cd".repeat(32)
        f.coordinator.beginPassphrase(id, retries::add) { final = it }
        val empty = ByteBuffer.allocateDirect(1).apply { limit(0) }
        f.coordinator.submitPassphrase(id, empty, 0, empty.duplicate(), 0) {}
        f.scheduler.drain()

        f.auth.prompts.single().failure(VaultFailureCode.CANCELLED)
        f.scheduler.drain()
        assertEquals(listOf(VaultFailureCode.CANCELLED), retries)
        assertNull(final)
        assertEquals(1, f.sessions.passphraseBegins)
        assertEquals(0, f.native.passphrasePrepares)

        assertTrue(f.coordinator.retryPassphraseAuthentication(id))
        assertEquals(2, f.auth.prompts.size)
        f.auth.prompts.last().success(f.auth.prompts.last().cipher)
        f.scheduler.drain()

        assertTrue(final!!.isSuccess)
        assertEquals(1, f.sessions.passphraseBegins)
        assertEquals(1, f.native.passphrasePrepares)
        assertEquals(1, f.sessions.passphraseCommits)
    }

    @Test fun passphraseCancellationWaitsForPreparedReadBeforeExactTokenRetirement() {
        val f = fixture()
        f.existingVault()
        var final: Result<ByteArray?>? = null
        val id = "ef".repeat(32)
        f.coordinator.beginPassphrase(id, {}) { final = it }
        val input = ByteBuffer.allocateDirect(1).put('x'.code.toByte()).apply { flip() }
        f.coordinator.submitPassphrase(id, input, 1, input.duplicate(), 1) {}
        f.scheduler.drain()

        var cleanup: Result<Unit>? = null
        f.coordinator.cancel { cleanup = it }
        assertEquals(0, f.sessions.passphraseCancels)
        f.scheduler.drain()

        assertTrue(cleanup!!.isSuccess)
        assertEquals(VaultFailureCode.AUTHENTICATION_CANCELLED, (final!!.exceptionOrNull() as VaultFailure).code)
        assertEquals(1, f.sessions.passphraseCancels)
        assertEquals(0, f.sessions.passphraseCommits)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun untimedPassphraseEditingHasNoAttemptTimerAndRemainsBusy() {
        val f = fixture(); f.existingVault()
        assertTrue(f.coordinator.beginPassphrase("ab".repeat(32), {}) {})
        assertTrue(f.coordinator.isBusy)
        assertTrue(f.scheduler.timers.isEmpty())
        f.scheduler.clock += 901_000
        assertTrue(f.coordinator.isBusy)
        f.coordinator.cancel {}
        f.scheduler.drain()
        assertEquals(1, f.sessions.passphraseCancels)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun explicitPassphraseSubmitAfterLongEditStartsFreshFiniteAttempt() {
        val f = fixture(); f.existingVault()
        val id = "ab".repeat(32)
        f.coordinator.beginPassphrase(id, {}) {}
        f.scheduler.clock += 901_000
        val empty = ByteBuffer.allocateDirect(1).apply { limit(0) }
        var submitted: Result<AndroidPassphraseSubmitResult>? = null
        f.coordinator.submitPassphrase(id, empty, 0, empty.duplicate(), 0) { submitted = it }
        assertEquals(AndroidPassphraseSubmitResult.ACCEPTED, submitted!!.getOrThrow())
        assertEquals(120_000, f.scheduler.timers.last().milliseconds)
        f.coordinator.cancel {}
        f.scheduler.drain()
        assertEquals(1, f.sessions.passphraseCancels)
    }

    @Test fun acceptedAuthenticationRetryGetsFreshAttemptWithoutResubmittingInput() {
        val f = fixture(); f.existingVault()
        val id = "cd".repeat(32)
        val retries = mutableListOf<VaultFailureCode>()
        f.coordinator.beginPassphrase(id, retries::add) {}
        val empty = ByteBuffer.allocateDirect(1).apply { limit(0) }
        f.coordinator.submitPassphrase(id, empty, 0, empty.duplicate(), 0) {}
        f.scheduler.drain()
        val oldTimer = f.scheduler.timers.last()
        f.auth.prompts.single().failure(VaultFailureCode.DENIED)
        f.scheduler.drain()
        f.scheduler.clock += 901_000
        assertEquals(listOf(VaultFailureCode.DENIED), retries)
        assertTrue(f.coordinator.retryPassphraseAuthentication(id))
        assertFalse(f.coordinator.retryPassphraseAuthentication(id))
        oldTimer.body() // Simulate an already-queued timeout after cancellation.
        assertTrue(f.coordinator.isBusy)
        assertEquals(120_000, f.scheduler.timers.last().milliseconds)
        f.auth.prompts.last().let { it.success(it.cipher) }
        f.scheduler.drain()
        assertEquals(1, f.sessions.passphraseBegins)
        assertEquals(1, f.sessions.passphraseInputs.size)
        assertEquals(1, f.native.passphrasePrepares)
        assertEquals(1, f.sessions.passphraseCommits)
    }

    @Test fun phraseDisplayIgnoresRetiredReadTimerButKeepsExactOwner() {
        val f = fixture(); f.existingVault()
        var concealed = false
        phrase(f) { concealed = true }
        f.scheduler.drain()
        f.success()
        val packet = f.results.single().getOrThrow()!!
        val words = AndroidPhraseWords(packet)
        val oldTimer = f.scheduler.timers.last()
        f.scheduler.clock += 901_000
        oldTimer.body()
        assertFalse(concealed)
        assertTrue(f.coordinator.isBusy)
        assertEquals(102, words.wordIndex(23))
        assertEquals(1, f.native.phraseReveals)
        assertEquals(1, f.auth.prompts.size)
        f.coordinator.closePhrase(phraseId) {}
        f.scheduler.drain()
        assertTrue(packet.all { it == 0.toByte() })
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun staleAuthenticationCallbacksCannotRetireTheNextExplicitAttempt() {
        val f = fixture(); f.existingVault()
        val id = "cd".repeat(32)
        val retries = mutableListOf<VaultFailureCode>()
        var final: Result<ByteArray?>? = null
        f.coordinator.beginPassphrase(id, retries::add) { final = it }
        val empty = ByteBuffer.allocateDirect(1).apply { limit(0) }
        f.coordinator.submitPassphrase(id, empty, 0, empty.duplicate(), 0) {}
        f.scheduler.drain()
        val first = f.auth.prompts.single()
        first.failure(VaultFailureCode.CANCELLED)
        f.scheduler.drain()
        assertTrue(f.coordinator.retryPassphraseAuthentication(id))
        first.queuedFailure(VaultFailureCode.DENIED)
        first.queuedSuccess(first.cipher)
        assertEquals(listOf(VaultFailureCode.CANCELLED), retries)
        assertNull(final)
        assertEquals(0, f.sessions.passphraseCancels)
        assertEquals(0, f.native.passphrasePrepares)
        f.auth.prompts.last().let { it.success(it.cipher) }
        f.scheduler.drain()
        assertTrue(final!!.isSuccess)
        assertEquals(1, f.sessions.passphraseCommits)
    }

    @Test fun untimedEditingAndAcceptedRetryAreBothDrainedBeforeCancelAcknowledgement() {
        for (accepted in listOf(false, true)) {
            val f = fixture(); f.existingVault()
            val id = "ab".repeat(32)
            f.coordinator.beginPassphrase(id, {}) {}
            if (accepted) {
                val empty = ByteBuffer.allocateDirect(1).apply { limit(0) }
                f.coordinator.submitPassphrase(id, empty, 0, empty.duplicate(), 0) {}
                f.scheduler.drain()
                f.auth.prompts.single().failure(VaultFailureCode.DENIED)
                f.scheduler.drain()
            }
            f.scheduler.clock += 901_000
            f.coordinator.cancel()
            var closed = false
            f.coordinator.cancelPassphrase(id) { closed = true }
            assertFalse(closed)
            assertTrue(f.coordinator.isBusy)
            assertEquals(0, f.sessions.passphraseCancels)
            f.scheduler.drain()
            assertTrue(closed)
            assertEquals(1, f.sessions.passphraseCancels)
            assertFalse(f.coordinator.isBusy)
        }
    }

    @Test fun authBudgetExpiryIsTerminalAndNeverOffersAuthenticationRetry() {
        val f = fixture(); f.existingVault()
        val id = "ab".repeat(32)
        val retries = mutableListOf<VaultFailureCode>()
        var final: Result<ByteArray?>? = null
        f.coordinator.beginPassphrase(id, retries::add) { final = it }
        val empty = ByteBuffer.allocateDirect(1).apply { limit(0) }
        f.coordinator.submitPassphrase(id, empty, 0, empty.duplicate(), 0) {}
        f.scheduler.drain()
        f.scheduler.clock += 120_000
        f.scheduler.timers.last().fire()
        f.scheduler.drain()
        assertEquals(VaultFailureCode.EXPIRED, (final!!.exceptionOrNull() as VaultFailure).code)
        assertTrue(retries.isEmpty())
        assertFalse(f.coordinator.retryPassphraseAuthentication(id))
        assertEquals(1, f.sessions.passphraseCancels)
        assertEquals(0, f.native.passphrasePrepares)
    }

    @Test fun explicitCredentialRetirementDrainsPendingBeforeSelectedContextClose() {
        val f = fixture(); f.existingVault()
        f.coordinator.beginPassphrase("ab".repeat(32), {}) {}
        f.sessions.beforePassphraseClose = { assertEquals(1, f.sessions.passphraseCancels) }
        f.coordinator.retireForInactivity()
        f.coordinator.retireForInactivity()
        assertTrue(f.coordinator.isBusy)
        assertTrue(f.sessions.passphraseClosePackets.isEmpty())
        f.scheduler.drain()
        assertEquals(1, f.sessions.passphraseCancels)
        assertEquals(1, f.sessions.passphraseClosePackets.size)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun inactivityWaitsForExactPendingCancelBeforeSelectedContextClose() {
        val f = fixture(); f.existingVault()
        val id = "ab".repeat(32)
        f.coordinator.beginPassphrase(id, {}) {}
        f.sessions.beforePassphraseClose = { assertEquals(1, f.sessions.passphraseCancels) }
        f.coordinator.pause()
        assertTrue(f.sessions.passphraseClosePackets.isEmpty())
        assertTrue(f.coordinator.isBusy)
        f.coordinator.stop()
        f.coordinator.resume()
        var rejected: Result<ByteArray?>? = null
        assertFalse(f.coordinator.beginPassphrase("cd".repeat(32), {}) { rejected = it })
        assertEquals(VaultFailureCode.BUSY, (rejected!!.exceptionOrNull() as VaultFailure).code)
        assertTrue(f.sessions.passphraseClosePackets.isEmpty())
        f.scheduler.workerOne()
        assertTrue(f.sessions.passphraseClosePackets.isEmpty())
        f.scheduler.mainOne()
        assertTrue(f.sessions.passphraseClosePackets.isEmpty())
        assertTrue(f.coordinator.isBusy)
        f.scheduler.drain()
        assertEquals(1, f.sessions.passphraseCancels)
        assertEquals(1, f.sessions.passphraseClosePackets.size)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun inactivityDrainCannotMintANewCleanupBudgetAfterOriginalDeadline() {
        val f = fixture(); f.existingVault()
        f.coordinator.beginPassphrase("ab".repeat(32), {}) {}
        f.coordinator.pause()
        f.scheduler.clock += 120_000
        f.coordinator.stop()
        f.coordinator.resume()
        f.scheduler.drain()
        assertTrue(f.coordinator.hasCleanupFault)
        assertTrue(f.sessions.passphraseClosePackets.isEmpty())
        assertFalse(f.coordinator.beginPassphrase("cd".repeat(32), {}) {})
    }

    @Test fun inactivityKeepsCleanupAcknowledgementsUntilSelectedCloseDrains() {
        val f = fixture(); f.existingVault()
        val id = "ab".repeat(32)
        f.coordinator.beginPassphrase(id, {}) {}
        f.sessions.passphraseCloseBeginStatus = 0
        f.coordinator.pause()
        var acknowledged = false
        f.coordinator.cancelPassphrase(id) { assertTrue(it.isSuccess); acknowledged = true }
        f.scheduler.workerOne()
        f.scheduler.mainOne()
        assertFalse(acknowledged)
        f.scheduler.mainOne()
        assertEquals(1, f.sessions.passphraseClosePackets.size)
        assertFalse(acknowledged)
        f.coordinator.stop()
        f.coordinator.resume()
        assertFalse(f.coordinator.beginPassphrase("cd".repeat(32), {}) {})
        f.scheduler.workerOne()
        assertFalse(acknowledged)
        f.scheduler.mainOne()
        assertTrue(acknowledged)
        assertEquals(1, f.sessions.passphraseCloseCommits)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun inactivitySelectedCloseUsesTheDeadlineFrozenBeforePendingDrain() {
        val f = fixture(); f.existingVault()
        f.coordinator.beginPassphrase("ab".repeat(32), {}) {}
        f.sessions.passphraseCloseBeginStatus = 0
        f.coordinator.pause()
        f.scheduler.clock += 80_000
        f.scheduler.workerOne(); f.scheduler.mainOne(); f.scheduler.mainOne()
        f.scheduler.clock += 40_000
        f.scheduler.drain()
        assertEquals(0, f.sessions.passphraseCloseCommits)
        assertTrue(f.coordinator.hasCleanupFault)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun inactivityJoinsEarlierSelectedCloseAndDoesNotCloseTwice() {
        for (status in listOf(0, 5)) {
            val f = fixture()
            f.sessions.passphraseCloseBeginStatus = 0
            f.sessions.passphraseCloseCommitStatus = status
            var original: Result<Boolean>? = null
            f.coordinator.closePassphraseContext(f.scheduler.now() + 120_000) { original = it }
            f.coordinator.pause(); f.coordinator.stop(); f.coordinator.resume()
            var acknowledged: Result<Unit>? = null
            f.coordinator.cancel { acknowledged = it }
            f.scheduler.mainOne() // Register the join before the earlier worker delivers.
            assertNull(acknowledged)
            f.scheduler.drain()
            assertNotNull(original)
            assertEquals(1, f.sessions.passphraseClosePackets.size)
            assertEquals(status == 0, acknowledged!!.isSuccess)
            assertEquals(status != 0, f.coordinator.hasCleanupFault)
            assertFalse(f.coordinator.isBusy)
        }
    }

    @Test fun earlierCloseCompletionQueuedBeforeInactivityDrainNeverClosesAgain() {
        val f = fixture()
        f.sessions.passphraseCloseBeginStatus = 0
        f.coordinator.closePassphraseContext(f.scheduler.now() + 120_000) {}
        f.scheduler.workerOne() // Its completion is queued before inactivity starts.
        f.coordinator.pause()
        f.scheduler.drain()
        assertEquals(1, f.sessions.passphraseClosePackets.size)
        assertEquals(1, f.sessions.passphraseCloseCommits)
        assertFalse(f.coordinator.isBusy)
        assertFalse(f.coordinator.hasCleanupFault)
    }

    @Test fun expiredInactivityStillWaitsForEarlierSelectedCloseWorkerAcknowledgement() {
        val f = fixture()
        f.sessions.passphraseCloseBeginStatus = 0
        f.coordinator.closePassphraseContext(f.scheduler.now() + 120_000) {}
        f.coordinator.pause()
        f.scheduler.clock += 120_000
        var acknowledged: Result<Unit>? = null
        f.coordinator.cancel { acknowledged = it }
        f.scheduler.mainOne()
        assertNull(acknowledged)
        assertTrue(f.coordinator.isBusy)
        f.scheduler.workerOne()
        assertNull(acknowledged)
        f.scheduler.drain()
        assertTrue(acknowledged!!.isFailure)
        assertTrue(f.coordinator.hasCleanupFault)
        assertEquals(1, f.sessions.passphraseClosePackets.size)
    }

    @Test fun failedPendingCancellationNeverStartsSelectedCloseOrAdmitsSuccessor() {
        val f = fixture(); f.existingVault()
        f.sessions.passphraseCancelStatus = 2
        f.coordinator.beginPassphrase("ab".repeat(32), {}) {}
        f.coordinator.pause()
        var result: Result<Unit>? = null
        f.coordinator.cancel { result = it }
        f.scheduler.drain()
        assertTrue(result!!.isFailure)
        assertTrue(f.coordinator.hasCleanupFault)
        assertTrue(f.sessions.passphraseClosePackets.isEmpty())
        f.coordinator.resume()
        assertFalse(f.coordinator.beginPassphrase("cd".repeat(32), {}) {})
    }

    @Test fun staleAttemptCallbacksCannotCloseASuccessorAfterInactivityDrain() {
        val f = fixture(); f.existingVault()
        val id = "ab".repeat(32)
        f.coordinator.beginPassphrase(id, {}) {}
        val empty = ByteBuffer.allocateDirect(1).apply { limit(0) }
        f.coordinator.submitPassphrase(id, empty, 0, empty.duplicate(), 0) {}
        f.scheduler.drain()
        val oldTimer = f.scheduler.timers.last()
        val oldPrompt = f.auth.prompts.single()
        f.coordinator.pause(); f.coordinator.resume(); f.scheduler.drain()
        assertTrue(f.coordinator.beginPassphrase("cd".repeat(32), {}) {})
        oldTimer.body()
        oldPrompt.queuedSuccess(oldPrompt.cipher)
        oldPrompt.queuedFailure(VaultFailureCode.DENIED)
        f.scheduler.drain()
        assertEquals(1, f.sessions.passphraseCancels)
        assertEquals(1, f.sessions.passphraseClosePackets.size)
        assertEquals(0, f.sessions.passphraseCommits)
        assertTrue(f.coordinator.isBusy)
        f.coordinator.cancelPassphrase("cd".repeat(32)) {}
        f.scheduler.drain()
        assertEquals(2, f.sessions.passphraseCancels)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun passphraseStatusAndCloseAcceptOnlyCanonicalNativePackets() {
        val f = fixture()
        f.sessions.passphraseKind = 1
        assertEquals(AndroidPassphraseContextKind.BASE, f.coordinator.passphraseContextKind())
        f.sessions.passphraseKind = 2
        assertEquals(AndroidPassphraseContextKind.PASSPHRASE, f.coordinator.passphraseContextKind())

        var absent: Result<Boolean>? = null
        f.coordinator.closePassphraseContext(f.scheduler.now() + 120_000) { absent = it }
        assertFalse(absent!!.getOrThrow())
        assertEquals(0, f.sessions.passphraseCloseCommits)

        f.sessions.passphraseCloseBeginStatus = 0
        var closed: Result<Boolean>? = null
        f.coordinator.closePassphraseContext(f.scheduler.now() + 120_000) { closed = it }
        assertNull(closed)
        f.scheduler.drain()
        assertTrue(closed!!.getOrThrow())
        assertEquals(1, f.sessions.passphraseCloseCommits)
    }

    @Test fun pendingPassphraseStatusWithRetiringBaseIsUnavailable() {
        val packet = ByteBuffer.allocate(8).putInt(4).putInt(1).array()
        assertEquals(AndroidPassphraseContextKind.UNAVAILABLE, consumePassphraseStatusPacket(packet))
        assertTrue(packet.all { it == 0.toByte() })
        assertThrows(VaultFailure::class.java) {
            consumePassphraseStatusPacket(ByteBuffer.allocate(8).putInt(5).putInt(1).array())
        }
    }

    @Test fun lostPassphraseCloseTokenFullyInvalidatesBeforeReportingStorageFault() {
        val f = fixture()
        f.sessions.passphraseCloseBeginPacketOverride = byteArrayOf()
        f.native.viewingReady = true
        f.native.viewingInvalidateStatuses.addAll(listOf(4, 4, 0))
        var result: Result<Boolean>? = null

        f.coordinator.closePassphraseContext(f.scheduler.now() + 120_000) { result = it }
        assertNull(result)
        assertTrue(f.coordinator.isBusy)
        f.scheduler.workerOne()
        assertNull(result)
        assertTrue(f.coordinator.isBusy)
        assertEquals(3, f.native.viewingInvalidates)
        f.scheduler.mainOne()

        assertFalse(f.native.viewingReady)
        assertTrue(f.sessions.passphraseClosePackets.single().all { it == 0.toByte() })
        assertEquals(VaultFailureCode.STORAGE, (result!!.exceptionOrNull() as VaultFailure).code)
        assertTrue(f.coordinator.hasCleanupFault)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun backgroundRetiresPassphraseWithoutDependingOnPublicStatusDelivery() {
        val f = fixture()
        f.sessions.passphraseStatusThrows = true
        f.sessions.passphraseCloseBeginStatus = 0
        f.native.viewingReady = true

        f.coordinator.stop()
        assertTrue(f.coordinator.isBusy)
        f.scheduler.drain()

        assertEquals(0, f.sessions.passphraseStatusQueries)
        assertEquals(1, f.sessions.passphraseCloseCommits)
        assertFalse(f.coordinator.hasCleanupFault)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun accountChannelSerializesIndependentPairingDisplayAfterNativeRetirement() {
        val f = fixture()
        f.existingVault()
        f.sessions.pairingDisplay = (
            "{\"ok\":true,\"kind\":\"account\",\"frames\":[\"ur:test-account/1-2/${"a".repeat(8000)}\"," +
                "\"ur:test-account/2-2/${"b".repeat(8000)}\"]}"
        ).encodeToByteArray()
        var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
        f.coordinator.exportAccount("09".repeat(32)) { result = it }
        f.scheduler.drain()
        assertEquals(0, f.auth.prompts.size)

        val exported = result!!.getOrThrow()
        val nativeDisplay = exported.first!!
        val expected = f.sessions.pairingDisplay
        assertArrayEquals(expected, nativeDisplay)
        assertEquals(1, f.native.exports)
        assertArrayEquals(byteArrayOf(0xa1.toByte(), 0x01), f.sessions.pairingRenderedCopies.single())
        assertTrue(f.sessions.pairingRenderedSources.single().all { it == 0.toByte() })
        assertTrue(f.coordinator.isBusy)

        val channel = RecordingAccountChannelResult()
        var published = 0
        var channelFailures = 0
        val failures = mutableListOf<VaultFailureCode>()
        val id = "ab".repeat(32)
        publishAccountDisplayAfterRetirement(
            nativeDisplay, id, exported.second, { f.scheduler.now() },
            f.coordinator::discardResponse, { null }, channel,
            { published++ }, { channelFailures++ }, failures::add,
        )
        assertNull(channel.serializedDisplay)
        f.scheduler.drain()

        assertArrayEquals(expected, channel.serializedDisplay)
        assertEquals(1, channel.successCalls)
        assertEquals(id, channel.publishedId)
        assertEquals(1, published)
        assertEquals(0, channelFailures)
        assertTrue(failures.isEmpty())
        assertTrue(nativeDisplay.all { it == 0.toByte() })
        assertTrue(channel.borrowedDisplay!!.all { it == 0.toByte() })
        assertFalse(f.coordinator.isBusy)

        var fresh: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
        f.coordinator.exportAccount("09".repeat(32)) { fresh = it }
        f.scheduler.drain()
        assertEquals(0, f.auth.prompts.size)
        f.scheduler.drain()
        assertArrayEquals(expected, fresh!!.getOrThrow().first)
        f.coordinator.discardResponse { assertTrue(it.isSuccess) }
        f.scheduler.drain()
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun accountExportUsesViewingLeaseWithoutProtectedReadOrCredentialHandoff() {
        val f = fixture()
        f.existingVault()
        val readsBefore = f.keys.loads
        val id = "09".repeat(32)
        var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null

        f.coordinator.exportAccount(id) { result = it }

        assertEquals(1, f.sessions.exportBegins.size)
        assertEquals(AndroidAccountExportKind.ACCOUNT.nativeValue, f.sessions.exportBegins.single().first)
        assertArrayEquals(ByteArray(32) { 9 }, f.sessions.exportBegins.single().second)
        assertEquals(0, f.native.exports)
        assertTrue(f.auth.prompts.isEmpty())

        f.scheduler.drain()
        assertTrue(f.auth.prompts.isEmpty())
        assertEquals(0, f.handoff.nativeBegins)
        assertEquals(0, f.handoff.dartBegins)
        assertEquals(readsBefore, f.keys.loads)

        assertTrue(result!!.isSuccess)
        assertEquals(1, f.native.exports)
        assertEquals(1, f.native.exportTokenReferences.size)
        assertTrue(f.coordinator.isBusy)

        f.sessions.exportCancelStatus = 6
        f.coordinator.discardResponse { assertTrue(it.isSuccess) }
        f.scheduler.drain()
        assertEquals(1, f.sessions.cancelledExports.size)
        assertEquals(AndroidAccountExportKind.ACCOUNT.nativeValue.toByte(),
            f.sessions.cancelledExports.single().first())
        assertTrue(f.native.exportTokenReferences.single().all { it == 0.toByte() })
        assertEquals(0, f.sessions.resets)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun accountDisclosureRejectsAdmissionReplacementBeforeFinishOrDuringRender() {
        for (duringRender in listOf(false, true)) {
            val f = fixture(); f.existingVault()
            val readsBefore = f.keys.loads
            var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
            if (duringRender) f.sessions.beforePairingRender = { f.admission.transition {} }
            f.coordinator.exportAccount("09".repeat(32)) { result = it }
            if (!duringRender) f.admission.transition {}
            f.scheduler.drain()
            assertEquals(VaultFailureCode.CANCELLED, (result!!.exceptionOrNull() as VaultFailure).code)
            assertEquals(readsBefore, f.keys.loads)
            assertTrue(f.auth.prompts.isEmpty())
            assertEquals(if (duringRender) 1 else 0, f.native.exports)
            assertTrue(f.sessions.pairingRenderedSources.all { bytes -> bytes.all { it == 0.toByte() } })
            assertFalse(f.coordinator.isBusy)
            assertEquals(0, f.sessions.resets)
        }
    }

    @Test fun accountExportRoutesOnlyTheStandardAccountKind() {
        val f = fixture()
        f.existingVault()
        val id = "01".repeat(32)
        f.coordinator.exportAccount(id) {}
        assertEquals(AndroidAccountExportKind.ACCOUNT.nativeValue, f.sessions.exportBegins.single().first)
        assertArrayEquals(decodeAccountExportIntent(id), f.sessions.exportBegins.single().second)
        f.coordinator.cancel()
        f.scheduler.drain()
        assertEquals(0, f.sessions.resets)
    }

    @Test fun accountExportRejectsUnboundIntentBeforeNativeBegin() {
        for (id in listOf("09".repeat(31), "ab".repeat(32).uppercase())) {
            val f = fixture()
            f.existingVault()
            var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
            f.coordinator.exportAccount(id) { result = it }
            assertTrue(result!!.isFailure)
            assertTrue(f.sessions.exportBegins.isEmpty())
            assertTrue(f.auth.prompts.isEmpty())
            assertFalse(f.coordinator.isBusy)
        }
    }

    @Test fun accountExportCancellationUsesOnlyItsExactTokenAndSuppressesLateFinish() {
        val f = fixture()
        f.existingVault()
        var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
        f.coordinator.exportAccount("01".repeat(32)) { result = it }
        val token = f.sessions.exportTokens.single().copyOf()

        var cleanup: Result<Unit>? = null
        f.coordinator.cancel { cleanup = it }
        f.scheduler.drain()

        assertTrue(cleanup!!.isSuccess)
        assertEquals(VaultFailureCode.CANCELLED, (result!!.exceptionOrNull() as VaultFailure).code)
        assertEquals(0, f.native.exports)
        assertArrayEquals(token, f.sessions.cancelledExports.single())
        assertTrue(f.sessions.cancelledExportReferences.single().all { it == 0.toByte() })
        assertEquals(0, f.sessions.resets)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun accountExportKnownBeginRejectionPreservesOwnerButAmbiguousResultsLatchFault() {
        for ((status, expected) in listOf(
            4 to VaultFailureCode.BUSY,
            5 to VaultFailureCode.EXPIRED,
            7 to VaultFailureCode.UNAVAILABLE,
        )) {
            val f = fixture()
            f.existingVault()
            f.sessions.exportBeginRejection = status
            var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
            f.coordinator.exportAccount("01".repeat(32)) { result = it }
            assertEquals(expected, (result!!.exceptionOrNull() as VaultFailure).code)
            assertFalse(f.coordinator.hasCleanupFault)
            assertTrue(f.sessions.cancelledExports.isEmpty())
            assertEquals(0, f.sessions.resets)
        }

        val ambiguous = fixture()
        ambiguous.existingVault()
        ambiguous.sessions.exportBeginThrows = true
        var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
        ambiguous.coordinator.exportAccount("01".repeat(32)) { result = it }
        assertEquals(VaultFailureCode.STORAGE, (result!!.exceptionOrNull() as VaultFailure).code)
        assertTrue(ambiguous.coordinator.hasCleanupFault)
        assertTrue(ambiguous.sessions.cancelledExports.isEmpty())
        assertEquals(0, ambiguous.sessions.resets)
    }

    @Test fun uncertainAccountExportCancellationBlocksReplacementWithoutGlobalReset() {
        val f = fixture()
        f.existingVault()
        f.coordinator.exportAccount("01".repeat(32)) { f.results.add(it.map { pair -> pair.first }) }
        f.sessions.exportCancelStatus = 9
        var cleanup: Result<Unit>? = null
        f.coordinator.cancel { cleanup = it }
        f.scheduler.drain()

        assertEquals(VaultFailureCode.STORAGE, (cleanup!!.exceptionOrNull() as VaultFailure).code)
        assertEquals(VaultFailureCode.STORAGE, f.failure())
        assertTrue(f.coordinator.hasCleanupFault)
        assertEquals(0, f.sessions.resets)
        var replacement: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
        f.coordinator.exportAccount("02".repeat(32)) { replacement = it }
        assertEquals(VaultFailureCode.STORAGE, (replacement!!.exceptionOrNull() as VaultFailure).code)
        assertEquals(1, f.sessions.exportBegins.size)
    }

    @Test fun staleSelectedAccountExportDoesNotInvalidateCurrentViewingContext() {
        val f = fixture()
        f.existingVault()
        f.native.viewingReady = true
        f.native.exportStatus = 15
        f.coordinator.exportAccount("01".repeat(32)) { f.results.add(it.map { pair -> pair.first }) }
        f.scheduler.drain()
        assertTrue(f.auth.prompts.isEmpty())

        assertEquals(VaultFailureCode.UNAVAILABLE, f.failure())
        assertTrue(f.native.viewingReady)
        assertEquals(0, f.sessions.resets)
    }

    @Test fun accountChannelPublishesNoDisplayAfterLifecycleInvalidationOrCleanupFailure() {
        for (cleanupFailure in listOf(false, true)) {
            val f = fixture()
            f.existingVault()
            var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
            f.coordinator.exportAccount("09".repeat(32)) { result = it }
            f.scheduler.drain()
            f.scheduler.drain()
            val exported = result!!.getOrThrow()
            val nativeDisplay = exported.first!!
            val channel = RecordingAccountChannelResult()
            val failures = mutableListOf<VaultFailureCode>()
            if (cleanupFailure) f.scheduler.rejectNextWorker = true

            publishAccountDisplayAfterRetirement(
                nativeDisplay,
                "cd".repeat(32),
                exported.second,
                { f.scheduler.now() },
                f.coordinator::discardResponse,
                { if (cleanupFailure) null else VaultFailureCode.CANCELLED },
                channel,
                { fail("Invalid display must not be published") },
                { fail("Channel was never called") },
                { code -> failures.add(code); channel.error("vault_${code.name.lowercase()}", null, null) },
            )
            f.scheduler.drain()

            assertNull(channel.serializedDisplay)
            assertNull(channel.borrowedDisplay)
            assertEquals(0, channel.successCalls)
            assertNull(channel.errorDetails)
            assertEquals(listOf(if (cleanupFailure) VaultFailureCode.STORAGE else VaultFailureCode.CANCELLED), failures)
            assertEquals("vault_${failures.single().name.lowercase()}", channel.errorCode)
            assertTrue(nativeDisplay.all { it == 0.toByte() })
            assertFalse(f.coordinator.isBusy)

            var fresh: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
            f.coordinator.exportAccount("09".repeat(32)) { fresh = it }
            if (cleanupFailure) {
                assertEquals(VaultFailureCode.STORAGE, (fresh!!.exceptionOrNull() as VaultFailure).code)
            } else {
                f.scheduler.drain()
                assertEquals(0, f.auth.prompts.size)
                f.scheduler.drain()
                assertTrue(fresh!!.isSuccess)
                f.coordinator.discardResponse { assertTrue(it.isSuccess) }
                f.scheduler.drain()
            }
        }
    }

    @Test fun cancelledQueuedPairingDisclosureCannotPublishOrRenderLateContext() {
        val f = fixture()
        f.existingVault()
        var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
        f.coordinator.exportAccount("09".repeat(32)) { result = it }
        var cleanup: Result<Unit>? = null
        f.coordinator.cancel { cleanup = it }
        f.scheduler.drain()

        assertEquals(VaultFailureCode.CANCELLED, (result!!.exceptionOrNull() as VaultFailure).code)
        assertTrue(cleanup!!.isSuccess)
        assertEquals(0, f.native.exports)
        assertTrue(f.sessions.pairingRenderedCopies.isEmpty())
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun roundSigningReleasesProtectedReadWithoutRetiringPublishedResponse() {
        val f = fixture()
        f.existingVault()
        val results = mutableListOf<Result<ByteArray>>()
        f.coordinator.finishRound("ab".repeat(32), ByteArray(32) { 7 }, ByteArray(32) { 8 },
            ByteArray(32) { 9 }, f.scheduler.now() + 120_000, results::add)
        f.scheduler.drain()
        assertEquals(1, f.auth.prompts.size)
        f.success()
        assertEquals(72, results.single().getOrThrow().size)
        assertEquals(1, f.native.roundFinishes)
        assertFalse(f.coordinator.isBusy)
        assertTrue(f.native.roundConceals.isEmpty())
        assertTrue(f.native.roundTerminations.isEmpty())
        assertTrue(f.native.spendBuffersWereDirect)
        assertTrue(f.native.spendBuffers.all { it.isZeroedDirectBuffer() })
        assertTrue(f.native.roundPackets.all { packet -> packet.all { it == 0.toByte() } })
    }

    @Test fun deniedRoundSigningRollsBackTheRequestBeforeNativeFinish() {
        val f = fixture()
        f.existingVault()
        val results = mutableListOf<Result<ByteArray>>()
        f.coordinator.finishRound("ab".repeat(32), ByteArray(32) { 7 }, ByteArray(32) { 8 },
            ByteArray(32) { 9 }, f.scheduler.now() + 120_000, results::add)
        f.scheduler.drain()
        f.auth.prompts.single().failure(VaultFailureCode.DENIED)
        f.scheduler.drain()
        assertEquals(
            VaultFailureCode.AUTHENTICATION_FAILED,
            (results.single().exceptionOrNull() as VaultFailure).code,
        )
        assertEquals(0, f.native.roundFinishes)
        assertArrayEquals(ByteArray(32) { 7 }, f.native.roundRollbacks.single())
        assertTrue(f.native.roundConceals.isEmpty())
        assertTrue(f.native.roundTerminations.isEmpty())
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun backgroundDuringRoundFinishClosesPublishedNativeTerminal() {
        roundFinishLifetimeRace(background = true)
    }

    @Test fun expiryDuringRoundFinishClosesPublishedNativeTerminal() {
        roundFinishLifetimeRace(background = false)
    }

    private fun roundFinishLifetimeRace(background: Boolean) {
        val f = fixture()
        f.existingVault()
        val results = mutableListOf<Result<ByteArray>>()
        val deadline = f.scheduler.now() + 120_000
        f.native.afterRoundFinish = {
            if (background) f.scheduler.mainNow { f.coordinator.stop() }
            else f.scheduler.clock = deadline
        }
        f.coordinator.finishRound("ab".repeat(32), ByteArray(32) { 7 }, ByteArray(32) { 8 },
            ByteArray(32) { 9 }, deadline, results::add)
        f.scheduler.drain()
        f.success()
        assertTrue(results.single().isFailure)
        assertEquals(if (background) VaultFailureCode.CANCELLED else VaultFailureCode.EXPIRED,
            (results.single().exceptionOrNull() as VaultFailure).code)
        assertEquals(1, f.native.roundFinishes)
        assertArrayEquals(ByteArray(32) { 9 }, f.native.roundTerminations.single())
        assertTrue(f.native.roundConceals.isEmpty())
        assertFalse(f.coordinator.isBusy)
        assertTrue(f.native.spendBuffers.all { it.isZeroedDirectBuffer() })
        assertTrue(f.native.roundPackets.all { packet -> packet.all { it == 0.toByte() } })
    }

    @Test fun sharedSpendReviewReleasesCustodyBeforeFreshSigningRead() {
        val f = fixture()
        f.existingVault()
        val reviewResults = mutableListOf<Result<ByteArray>>()
        f.coordinator.review(
            SharedSpendProfile.SHARED_SPEND,
            ByteArray(32) { 7 },
            f.scheduler.now() + 120_000,
            reviewResults::add,
        )
        f.scheduler.drain()
        assertTrue(f.auth.prompts.isEmpty())

        assertTrue(reviewResults.single().isSuccess)
        assertEquals(1, f.native.spendReviews)
        assertFalse(f.coordinator.isBusy)

        val signResults = mutableListOf<Result<ByteArray>>()
        f.coordinator.finish(
            "ab".repeat(32),
            SharedSpendProfile.SHARED_SPEND,
            ByteArray(32) { 8 },
            f.scheduler.now() + 120_000,
            signResults::add,
        )
        f.scheduler.drain()
        assertEquals(1, f.auth.prompts.size)
        f.auth.prompts.last().let { it.success(it.cipher) }
        f.scheduler.drain()

        assertTrue(signResults.single().isSuccess)
        assertEquals(1, f.native.spendSignatures)
        var discarded: Result<Unit>? = null
        f.coordinator.discardResponse { discarded = it }
        f.scheduler.drain()
        assertTrue(discarded!!.isSuccess)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun explicitSigningAuthenticationCancellationRollsBackForRetry() {
        val f = fixture()
        f.existingVault()
        val lease = ByteArray(32) { 8 }
        val first = mutableListOf<Result<ByteArray>>()
        f.coordinator.finish(
            "ab".repeat(32),
            SharedSpendProfile.SHARED_SPEND,
            lease.copyOf(),
            f.scheduler.now() + 120_000,
            first::add,
        )
        f.scheduler.drain()

        f.auth.prompts.single().failure(VaultFailureCode.CANCELLED)
        f.scheduler.drain()

        assertEquals(
            VaultFailureCode.AUTHENTICATION_CANCELLED,
            (first.single().exceptionOrNull() as VaultFailure).code,
        )
        assertArrayEquals(lease, f.sharedSpendRollbacks.single())
        assertTrue(f.sharedSpendAborts.isEmpty())
        assertEquals(0, f.native.spendSignatures)
        assertFalse(f.coordinator.isBusy)

        val retried = mutableListOf<Result<ByteArray>>()
        f.coordinator.finish(
            "ab".repeat(32),
            SharedSpendProfile.SHARED_SPEND,
            lease.copyOf(),
            f.scheduler.now() + 120_000,
            retried::add,
        )
        f.scheduler.drain()
        f.auth.prompts.last().let { it.success(it.cipher) }
        f.scheduler.drain()

        assertTrue(retried.single().isSuccess)
        assertEquals(1, f.native.spendSignatures)
    }

    @Test fun lifecycleCancellationRemainsTerminalDuringSigningAuthentication() {
        val f = fixture()
        f.existingVault()
        val lease = ByteArray(32) { 8 }
        val result = mutableListOf<Result<ByteArray>>()
        f.coordinator.finish(
            "ab".repeat(32),
            SharedSpendProfile.SHARED_SPEND,
            lease.copyOf(),
            f.scheduler.now() + 120_000,
            result::add,
        )
        f.scheduler.drain()

        f.coordinator.stop()
        f.scheduler.drain()

        assertEquals(
            VaultFailureCode.AUTHENTICATION_CANCELLED,
            (result.single().exceptionOrNull() as VaultFailure).code,
        )
        assertTrue(f.sharedSpendRollbacks.isEmpty())
        assertArrayEquals(lease, f.sharedSpendAborts.single())
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun sharedSpendReviewAcceptsTheNativeFiveMinuteReviewBudget() {
        val f = fixture()
        f.existingVault()
        val reviewResults = mutableListOf<Result<ByteArray>>()

        f.coordinator.review(
            SharedSpendProfile.INDEPENDENT_BATCH,
            ByteArray(32) { 7 },
            f.scheduler.now() + 300_000,
            reviewResults::add,
        )
        f.scheduler.drain()

        assertTrue(reviewResults.single().isSuccess)
        assertEquals(1, f.native.independentBatchReviews)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun keylessReviewAndAddressDeadlinesCannotExceedTheirNativePhaseBudgets() {
        val f = fixture()
        f.existingVault()
        val reviewResults = mutableListOf<Result<ByteArray>>()
        val addressResults = mutableListOf<Result<ByteArray?>>()

        f.coordinator.review(
            SharedSpendProfile.INDEPENDENT_BATCH,
            ByteArray(32) { 7 },
            f.scheduler.now() + 300_001,
            reviewResults::add,
        )
        f.coordinator.verifyAddress(
            ByteArray(32) { 8 },
            "u1test".encodeToByteArray(),
            2,
            f.scheduler.now() + 120_001,
            addressResults::add,
        )

        assertEquals(VaultFailureCode.EXPIRED,
            (reviewResults.single().exceptionOrNull() as VaultFailure).code)
        assertEquals(VaultFailureCode.EXPIRED,
            (addressResults.single().exceptionOrNull() as VaultFailure).code)
        assertEquals(0, f.native.independentBatchReviews)
        assertEquals(0, f.native.addressVerifications)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun permanentlyInvalidatedFreshCustodyReadInvalidatesReadyViewingContext() {
        AndroidViewingBootstrapState.ready()
        val f = fixture { _, _ ->
            throw android.security.keystore.KeyPermanentlyInvalidatedException()
        }
        try {
            f.existingVault()
            f.native.viewingReady = true
            f.native.enforceViewingForReviews = true

            f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000) {
                f.results.add(it.map { null })
            }
            f.scheduler.drain()
            assertEquals(1, f.auth.prompts.size)
            f.auth.prompts.single().let { it.success(it.cipher) }
            f.scheduler.drain()

            assertEquals(VaultFailureCode.CUSTODY_CORRUPT, f.failure())
            assertFalse(f.native.viewingReady)
            assertEquals(VaultFailureCode.UNAVAILABLE, f.coordinator.viewingInventoryFailure())

            val review = mutableListOf<Result<ByteArray>>()
            f.coordinator.review(
                SharedSpendProfile.SHARED_SPEND,
                ByteArray(32) { 7 },
                f.scheduler.now() + 120_000,
                review::add,
            )
            f.scheduler.drain()
            assertEquals(VaultFailureCode.UNAVAILABLE,
                (review.single().exceptionOrNull() as VaultFailure).code)
            assertEquals(1, f.auth.prompts.size)
        } finally {
            AndroidViewingBootstrapState.removed()
        }
    }

    @Test fun protectedReadFailureKeepsFixedCryptoDetailsThroughCleanupAndCallback() {
        val f = fixture { _, _ -> throw javax.crypto.AEADBadTagException("private provider canary") }
        f.existingVault()
        f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000) { f.results.add(it.map { null }) }
        f.scheduler.drain()
        assertEquals(1, f.auth.prompts.size)
        f.success()
        val failure = f.results.single().exceptionOrNull() as VaultFailure
        assertEquals(VaultFailureCode.CUSTODY_CORRUPT, failure.code)
        assertEquals(mapOf("version" to 1, "phase" to "android-decrypt-final", "reason" to "authentication-tag"),
            failure.diagnostic?.wire())
        assertNull(failure.cause)
        assertFalse(failure.toString().contains("private"))
        assertEquals(0, f.native.signatures)
        assertEquals(0, f.keys.deleted)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun independentBatchReviewUsesViewingContextAndSigningUsesOneFreshProtectedRead() {
        val f = fixture()
        f.existingVault()
        val reviewResults = mutableListOf<Result<ByteArray>>()
        f.coordinator.review(
            SharedSpendProfile.INDEPENDENT_BATCH,
            ByteArray(32) { 7 },
            f.scheduler.now() + 120_000,
            reviewResults::add,
        )
        f.scheduler.drain()
        assertTrue(f.auth.prompts.isEmpty())
        assertTrue(reviewResults.single().isSuccess)
        assertEquals(1, f.native.independentBatchReviews)
        assertFalse(f.coordinator.isBusy)

        val signResults = mutableListOf<Result<ByteArray>>()
        f.coordinator.finish(
            "ab".repeat(32),
            SharedSpendProfile.INDEPENDENT_BATCH,
            ByteArray(32) { 8 },
            f.scheduler.now() + 120_000,
            signResults::add,
        )
        f.scheduler.drain()
        assertEquals(1, f.auth.prompts.size)
        assertEquals(VaultAuthReason.SIGN_TRANSACTIONS, f.auth.reasons.last())
        f.auth.prompts.last().let { it.success(it.cipher) }
        f.scheduler.drain()
        assertTrue(signResults.single().isSuccess)
        assertEquals(1, f.native.independentBatchSignatures)
        f.coordinator.discardResponse { assertTrue(it.isSuccess) }
        f.scheduler.drain()
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun admissionCallbackFailureAbortsOnlyItsReservedDraftAndReleasesItsChild() {
        val f = fixture()
        val handle = "ab".repeat(32)
        assertTrue(f.cameras.beginScan(handle, CameraPurpose.REQUEST_REVIEW))
        val camera = f.cameras.reserve(12, handle)!!
        assertTrue(f.cameras.attach(camera) { throw IllegalStateException("Synthetic camera close failure") })
        f.create()
        f.scheduler.drain()
        assertTrue(f.results.single().isFailure)
        assertEquals(1, f.sessions.abortedDrafts.size)
        assertFalse(f.coordinator.isBusy)
        assertNull(f.keys.current)
        f.owner.close()
        f.storageGate.reserveRemoval().close()
    }

    @Test fun expiredRootCancelsAccountExportAndCannotBeginPhraseOrSigningOrQueueAStoreRead() {
        for (kind in 0..2) {
            val f = fixture(); f.existingVault(); f.owner.close()
            var result: Result<*>? = null
            when (kind) {
                0 -> f.coordinator.revealPhrase("ef".repeat(32), f.scheduler.now() + 120_000, {}) { result = it }
                1 -> f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000) { result = it }
                else -> f.coordinator.exportAccount("01".repeat(32)) { result = it }
            }
            f.scheduler.drain()
            assertEquals(VaultFailureCode.CANCELLED, (result!!.exceptionOrNull() as VaultFailure).code)
            assertEquals(0, f.sessions.phraseBegins)
            assertEquals(0, f.sessions.begins)
            if (kind == 2) {
                assertEquals(1, f.sessions.exportBegins.size)
                assertArrayEquals(f.sessions.exportTokens.single(), f.sessions.cancelledExports.single())
                assertTrue(f.sessions.cancelledExportReferences.single().all { it == 0.toByte() })
            } else {
                assertTrue(f.sessions.exportBegins.isEmpty())
            }
            assertTrue(f.auth.prompts.isEmpty())
            assertFalse(f.coordinator.isBusy)
            f.storageGate.reserveRemoval().close()
        }

        val uncertain = fixture(); uncertain.existingVault(); uncertain.owner.close()
        uncertain.sessions.exportCancelStatus = 9
        var result: Result<*>? = null
        uncertain.coordinator.exportAccount("01".repeat(32)) { result = it }
        uncertain.scheduler.drain()
        assertEquals(VaultFailureCode.STORAGE, (result!!.exceptionOrNull() as VaultFailure).code)
        assertTrue(uncertain.coordinator.hasCleanupFault)
        assertEquals(1, uncertain.sessions.cancelledExports.size)
        assertTrue(uncertain.sessions.cancelledExportReferences.single().all { it == 0.toByte() })
        assertFalse(uncertain.coordinator.isBusy)
        uncertain.storageGate.reserveRemoval().close()
    }

    @Test fun rejectedRetirementDispatchReportsUncertaintyWithoutRacingBorrowedInputs() {
        val f = fixture(); f.create()
        f.scheduler.rejectNextWorker = true
        var cleanup: Result<Unit>? = null
        f.coordinator.cancel { cleanup = it }
        assertEquals(VaultFailureCode.STORAGE, (cleanup!!.exceptionOrNull() as VaultFailure).code)
        assertTrue(f.coordinator.hasCleanupFault)
        assertTrue(f.storageGate.hasCleanupFault)
        f.scheduler.drain()
        assertEquals(1, f.results.size)
        assertEquals(VaultFailureCode.STORAGE, f.failure())
        assertFalse(f.coordinator.isBusy)
        assertEquals(0, f.native.confirmations)
    }

    @Test fun rejectedProtectedReadCleanupDoesNotPublishItsPrivateOutput() {
        val f = fixture(); f.existingVault()
        f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000) { f.results.add(it.map { null }) }
        f.scheduler.drain()
        f.auth.prompts.last().let { it.success(it.cipher) }
        f.scheduler.workerOne()
        f.scheduler.rejectNextWorker = true
        f.scheduler.mainOne()
        f.scheduler.drain()
        assertEquals(VaultFailureCode.STORAGE, f.failure())
        assertTrue(f.storageGate.hasCleanupFault)
        assertFalse(f.coordinator.isBusy)
        assertTrue(f.native.signPackets.all { packet -> packet.all { it == 0.toByte() } })
    }

    private val phraseId = "ef".repeat(32)
    private fun phrase(f: Fixture, conceal: (VaultFailureCode) -> Unit = {}) {
        f.coordinator.revealPhrase(phraseId, f.scheduler.now() + 120_000, conceal) { f.results.add(it) }
    }

    @Test fun phraseReadRequiresFreshCipherAndConcealsBeforeExactRetirement() {
        val f = fixture(); f.existingVault()
        val events = mutableListOf<String>()
        var displayed: AndroidPhraseWords? = null
        phrase(f) {
            assertEquals(102.toByte(), f.results.single().getOrThrow()!![51])
            events.add("concealed")
            displayed?.close()
        }
        assertEquals(1, f.sessions.phraseBegins)
        assertEquals(0, f.native.phraseReveals)
        f.scheduler.drain()
        assertEquals(VaultAuthReason.PHRASE_REVEAL, f.auth.reasons.single())
        f.success()
        val packet = f.results.single().getOrThrow()!!
        displayed = AndroidPhraseWords(packet)
        assertEquals(102, displayed.wordIndex(23))
        assertTrue(f.coordinator.isBusy)
        f.sessions.addressCancel = {
            assertEquals(listOf("concealed"), events)
            assertTrue(packet.all { it == 0.toByte() })
            0
        }
        var cleanup: Result<Unit>? = null
        f.coordinator.closePhrase(phraseId) { cleanup = it }
        assertNull(cleanup)
        assertTrue(f.coordinator.isBusy)
        f.scheduler.drain()
        assertTrue(cleanup!!.isSuccess)
        assertFalse(f.coordinator.isBusy)
        assertEquals(0, f.sessions.resets)
        assertTrue(f.native.secretReferences.all { bytes -> bytes.all { it == 0.toByte() } })
        assertTrue(f.native.phraseHandles.all { bytes -> bytes.all { it == 0.toByte() } })
    }

    @Test fun phraseDenialAndLateAuthenticationCannotRevealWords() {
        val f = fixture(); f.existingVault()
        phrase(f); f.scheduler.drain()
        val prompt = f.auth.prompts.single()
        prompt.failure(VaultFailureCode.DENIED)
        prompt.success(prompt.cipher)
        f.scheduler.drain()
        assertEquals(VaultFailureCode.DENIED, f.failure())
        assertEquals(0, f.native.phraseReveals)
        assertEquals(1, f.sessions.cancelledAddressHandles.size)
        assertEquals(0, f.sessions.resets)
    }

    @Test fun phraseCancellationWithholdsAWorkerResultAndDrainsBeforeReplacement() {
        val f = fixture(); f.existingVault()
        phrase(f); f.scheduler.drain()
        f.auth.prompts.single().let { it.success(it.cipher) }
        f.scheduler.workerOne()
        assertEquals(1, f.native.phraseReveals)
        var closed = false
        f.coordinator.closePhrase(phraseId) { closed = true }
        var rejected: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
        f.coordinator.exportAccount("01".repeat(32)) { rejected = it }
        assertEquals(VaultFailureCode.BUSY, (rejected!!.exceptionOrNull() as VaultFailure).code)
        assertFalse(closed)
        f.scheduler.drain()
        assertTrue(closed)
        assertEquals(VaultFailureCode.CANCELLED, f.failure())
        assertTrue(f.native.phrasePackets.single().all { it == 0.toByte() })
        assertEquals(0, f.native.exports)
    }

    @Test fun phraseWorkExpiryBeforePromptOrDuringDerivationDoesNotPublishWords() {
        for (stage in 0..1) {
            val f = fixture(); f.existingVault()
            val deadline = f.scheduler.now() + 120_000
            var concealed = false
            phrase(f) { concealed = true }
            if (stage == 0) {
                f.scheduler.clock = deadline
                f.scheduler.drain()
                assertTrue(f.auth.prompts.isEmpty())
            } else {
                f.scheduler.drain()
                if (stage == 1) f.native.afterPhrase = { f.scheduler.clock = deadline }
                f.success()
            }
            assertTrue(concealed)
            assertEquals(VaultFailureCode.EXPIRED, f.failure())
            assertFalse(f.coordinator.isBusy)
            assertEquals(0, f.sessions.resets)
        }
    }

    @Test fun phraseBackgroundAndThrowingReceiverEraseDeliveredWords() {
        for (throwing in listOf(false, true)) {
            val f = fixture(); f.existingVault()
            if (throwing) f.coordinator.revealPhrase(phraseId, f.scheduler.now() + 120_000, {}) { throw IllegalStateException() }
            else phrase(f)
            f.scheduler.drain(); f.success()
            if (!throwing) f.coordinator.stop()
            f.scheduler.drain()
            assertTrue(f.native.phrasePackets.single().all { it == 0.toByte() })
            assertFalse(f.coordinator.isBusy)
            assertEquals(0, f.sessions.resets)
            assertEquals(1, f.sessions.cancelledAddressHandles.size)
        }
    }

    @Test fun stalePhraseCloseCannotCancelAnotherPhraseOrAccountRead() {
        val f = fixture(); f.existingVault()
        phrase(f); f.scheduler.drain(); f.success()
        f.coordinator.closePhrase(phraseId) {}
        f.scheduler.drain()
        val other = "12".repeat(32)
        f.coordinator.revealPhrase(other, f.scheduler.now() + 120_000, {}) {}
        f.scheduler.drain()
        f.coordinator.closePhrase(phraseId) { assertTrue(it.isSuccess) }
        assertEquals(1, f.sessions.cancelledAddressHandles.size)
        assertTrue(f.coordinator.isBusy)
        f.coordinator.closePhrase(other) {}; f.scheduler.drain()
        f.coordinator.exportAccount("01".repeat(32)) {}
        f.scheduler.drain()
        f.coordinator.closePhrase(other) { assertTrue(it.isSuccess) }
        assertTrue(f.coordinator.isBusy)
        f.coordinator.cancel(); f.scheduler.drain()
    }

    @Test fun phraseKnownBeginRejectionDoesNotResetAndAmbiguousOwnershipBlocksCustody() {
        for (status in listOf(4, 7, null)) {
            val f = fixture(); f.existingVault()
            f.sessions.phraseBeginRejection = status
            f.sessions.phraseBeginThrows = status == null
            phrase(f); f.scheduler.drain()
            assertTrue(f.auth.prompts.isEmpty())
            assertEquals(0, f.native.phraseReveals)
            assertEquals(0, f.sessions.resets)
            assertEquals(status == null, f.coordinator.hasCleanupFault)
            assertEquals(if (status == 4) VaultFailureCode.BUSY else if (status == 7) VaultFailureCode.UNAVAILABLE else VaultFailureCode.STORAGE, f.failure())
        }
    }

    @Test fun malformedPhraseWordsFailClosedWithoutAResetOrSpendingPath() {
        for (malformed in listOf(ByteArray(51), ByteArray(52).also { it[4] = 8 }, ByteArray(52).also { it[3] = 9; it[51] = 1 })) {
            val f = fixture(); f.existingVault()
            f.native.phrasePacketOverride = malformed
            phrase(f); f.scheduler.drain(); f.success()
            assertEquals(VaultFailureCode.NATIVE, f.failure())
            assertTrue(f.native.phrasePackets.single().all { it == 0.toByte() })
            assertEquals(0, f.native.exports)
            assertEquals(0, f.native.signatures)
            assertEquals(0, f.sessions.resets)
            assertFalse(f.coordinator.isBusy)
        }
    }

    @Test fun uncertainPhraseRetirementLatchesFaultWithoutResetFallback() {
        val f = fixture(); f.existingVault()
        phrase(f); f.scheduler.drain(); f.success()
        f.sessions.addressCancelStatus = 9
        var cleanup: Result<Unit>? = null
        f.coordinator.closePhrase(phraseId) { cleanup = it }
        f.scheduler.drain()
        assertEquals(VaultFailureCode.STORAGE, (cleanup!!.exceptionOrNull() as VaultFailure).code)
        assertTrue(f.coordinator.hasCleanupFault)
        assertTrue(f.native.phrasePackets.single().all { it == 0.toByte() })
        assertEquals(0, f.sessions.resets)
        var rejected: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
        f.coordinator.exportAccount("01".repeat(32)) { rejected = it }
        assertEquals(VaultFailureCode.STORAGE, (rejected!!.exceptionOrNull() as VaultFailure).code)
    }

    private val addressId = "cd".repeat(32)
    private fun addressCandidate(f: Fixture): String {
        var handle: String? = null
        f.addressScans.start(addressId) { handle = it.getOrThrow().handle }
        assertEquals(0, f.auth.prompts.size)
        assertEquals(0, f.native.scans)
        val view = f.cameras.reserve(80, handle!!)!!
        assertEquals(CameraPurpose.RECEIVE_ADDRESS, view.purpose)
        assertTrue(f.cameras.attach(view) {})
        assertFalse(f.addressScans.acceptCandidate(handle!!, "zcash:invalid") { error("Invalid input cannot complete camera") })
        assertTrue(f.addressScans.allowsCamera(handle!!))
        assertTrue(f.addressScans.acceptCandidate(handle!!, syntheticReceiveAddress().decodeToString()) { f.cameras.complete(view) })
        assertFalse(f.cameras.hasOwner)
        assertFalse(f.addressScans.allowsCamera(handle!!))
        var early: Result<Map<String, Any>>? = null
        f.addressScans.verify(addressId) { early = it }
        assertEquals(VaultFailureCode.BUSY, (early!!.exceptionOrNull() as VaultFailure).code)
        assertEquals(0, f.auth.prompts.size)
        assertTrue(f.addressScans.cameraStopped(handle!!))
        return handle!!
    }

    @Test fun unifiedAddressAdoptionDoesNotBeginAgainOrReadProtectedCustodyAndJoinsHiddenCleanup() {
        val f = fixture(); f.existingVault()
        val token = ByteArray(32) { 88 }
        f.native.activeScan = token.copyOf()
        val bytes = syntheticReceiveAddress()
        val capture = CameraAdmission(1, 2, "cc".repeat(32), 0, CameraPurpose.UNIFIED)
        val stopped = UnifiedCaptureStop(capture.handle, capture).transfer(capture)
        val adopted = f.addressScans.adoptCandidate(addressId,
            AndroidQrLifetimeLease(token, AndroidQrLifetime.Untimed), bytes, stopped, 2).getOrThrow()
        bytes.fill(0); token.fill(0)
        assertEquals(0, f.addressBegins)
        assertFalse(f.addressScans.allowsCamera(adopted.handle))
        f.addressScans.verify(addressId) { f.addressResults.add(it) }
        f.scheduler.drain()
        assertTrue(f.addressResults.single().isSuccess)
        assertEquals(1, f.native.addressVerifications)
        assertTrue(f.auth.prompts.isEmpty())
        var drained: Result<Unit>? = null
        f.addressScans.cancelAndDrain(addressId) { drained = it }
        f.scheduler.drain()
        assertTrue(drained!!.isSuccess)
        assertTrue(f.addressScans.hasOwner)
        var hidden: Result<Boolean>? = null
        f.addressScans.acknowledgeHidden(addressId) { hidden = it }
        assertTrue(hidden!!.isSuccess)
        assertFalse(f.addressScans.hasOwner)
        assertEquals(0, f.addressBegins)
    }

    @Test fun `address check authenticates only a frozen candidate and distinguishes all ownership results`() {
        for ((verdict, expected) in listOf(1 to "ownedReceive", 2 to "ownedChange", 4 to "foreign")) {
            val f = fixture(); f.existingVault(); f.native.addressVerdict = verdict
            val handle = addressCandidate(f)
            f.addressScans.verify(addressId) { f.addressResults.add(it) }
            f.scheduler.drain()
            assertEquals(1, f.native.addressVerifications)
            assertTrue(f.auth.reasons.isEmpty())
            val result = f.addressResults.single().getOrThrow()
            assertEquals(setOf("handle", "accountIndex", "verdict", "addressKind", "activeNetwork",
                "detectedNetwork", "receiverMask", "orchardState", "transparentState", "unsupportedMask",
                "searchLimit", "address"), result.keys)
            assertEquals(handle, result["handle"])
            assertEquals("testnet", result["activeNetwork"])
            assertEquals(expected, result["verdict"])
            assertEquals(syntheticReceiveAddress().decodeToString(), result["address"])
            assertEquals(1, f.native.addressVerifications)
            assertEquals(0, f.native.exports + f.native.signatures + f.native.scans)
            assertEquals(0, f.sessions.resets)
            assertFalse(f.coordinator.isBusy)
            assertTrue(f.addressScans.hasOwner)
            assertTrue(f.native.secretReferences.all { bytes -> bytes.all { it == 0.toByte() } })
            assertTrue(f.native.addressReferences.all { bytes -> bytes.all { it == 0.toByte() } })
            var early: Result<Boolean>? = null
            f.addressScans.acknowledgeHidden(addressId) { early = it }
            assertEquals(VaultFailureCode.BUSY, (early!!.exceptionOrNull() as VaultFailure).code)
            assertTrue(f.addressScans.cancel(addressId))
            var hidden: Result<Boolean>? = null
            f.addressScans.acknowledgeHidden(addressId) { hidden = it }
            assertEquals(true, hidden!!.getOrThrow())
            assertFalse(f.addressScans.hasOwner)
        }
    }

    @Test fun `wrong and duplicate address verification calls preserve the accepted authentication`() {
        val f = fixture(); f.existingVault(); addressCandidate(f)
        var wrong: Result<Map<String, Any>>? = null
        f.addressScans.verify("ee".repeat(32)) { wrong = it }
        assertEquals(VaultFailureCode.CANCELLED, (wrong!!.exceptionOrNull() as VaultFailure).code)
        f.addressScans.verify(addressId) { f.addressResults.add(it) }
        f.scheduler.drain()
        var duplicate: Result<Map<String, Any>>? = null
        f.addressScans.verify(addressId) { duplicate = it }
        assertEquals(VaultFailureCode.BUSY, (duplicate!!.exceptionOrNull() as VaultFailure).code)
        f.scheduler.drain()
        assertTrue(f.addressResults.single().isSuccess)
        assertTrue(f.auth.prompts.isEmpty())
    }

    @Test fun `address cancellation keeps admission and acknowledgement blocked until native work drains`() {
        val f = fixture(); f.existingVault(); addressCandidate(f)
        val enteredNative = CountDownLatch(1)
        val releaseNative = CountDownLatch(1)
        var hidden: Result<Boolean>? = null
        f.native.afterAddress = {
            enteredNative.countDown()
            releaseNative.await()
        }
        f.addressScans.verify(addressId) { f.addressResults.add(it) }
        val worker = Thread(f.scheduler.takeWorker()).apply { isDaemon = true; start() }
        assertTrue(enteredNative.await(5, TimeUnit.SECONDS))
        try {
            assertTrue(f.addressScans.cancel(addressId))
            f.addressScans.acknowledgeHidden(addressId) { hidden = it }
            assertNull(hidden)
            assertTrue(f.addressScans.hasOwner)
            assertTrue(f.coordinator.isBusy)
            assertTrue(f.native.addressReferences.any { bytes -> bytes.any { it != 0.toByte() } })

            var blockedScan: Result<AndroidQrLifetimeLease?>? = null
            f.coordinator.beginReviewScan { blockedScan = it }
            assertEquals(VaultFailureCode.BUSY,
                (blockedScan!!.exceptionOrNull() as VaultFailure).code)

            var blockedNetwork: Result<Unit>? = null
            f.coordinator.prepareNetworkEntry(ByteArray(32) { 9 }) { blockedNetwork = it }
            assertEquals(VaultFailureCode.BUSY,
                (blockedNetwork!!.exceptionOrNull() as VaultFailure).code)

            var blockedPassphrase: Result<ByteArray?>? = null
            assertFalse(f.coordinator.beginPassphrase(
                "ef".repeat(32), {},
            ) { blockedPassphrase = it })
            assertEquals(VaultFailureCode.BUSY,
                (blockedPassphrase!!.exceptionOrNull() as VaultFailure).code)
        } finally {
            releaseNative.countDown()
            worker.join(5_000)
        }
        assertFalse(worker.isAlive)
        assertNull(hidden)
        assertTrue(f.coordinator.isBusy)
        assertTrue(f.native.addressReferences.all { bytes -> bytes.all { it == 0.toByte() } })

        f.scheduler.drain()
        assertTrue(f.addressResults.single().isFailure)
        assertEquals(VaultFailureCode.CANCELLED,
            (f.addressResults.single().exceptionOrNull() as VaultFailure).code)
        assertEquals(true, hidden!!.getOrThrow())
        assertFalse(f.addressScans.hasOwner)
        assertFalse(f.coordinator.isBusy)
        assertTrue(f.native.secretReferences.all { bytes -> bytes.all { it == 0.toByte() } })
        assertTrue(f.native.addressReferences.all { bytes -> bytes.all { it == 0.toByte() } })
        assertEquals(0, f.sessions.resets)

        var replacement: Result<AndroidVaultAddressScan.Adoption>? = null
        val replacementId = "ce".repeat(32)
        f.addressScans.start(replacementId) { replacement = it }
        assertTrue(replacement!!.isSuccess)
        assertTrue(f.addressScans.cancel(replacementId))
        var replacementHidden: Result<Boolean>? = null
        f.addressScans.acknowledgeHidden(replacementId) { replacementHidden = it }
        assertEquals(true, replacementHidden!!.getOrThrow())
    }

    @Test fun `address verification retains its original deadline through native result cleanup`() {
        val f = fixture(); f.existingVault(); addressCandidate(f)
        f.native.afterAddress = { f.scheduler.clock = 120_100 }
        f.addressScans.verify(addressId) { f.addressResults.add(it) }; f.scheduler.drain()
        assertEquals(VaultFailureCode.EXPIRED, (f.addressResults.single().exceptionOrNull() as VaultFailure).code)
        assertEquals(1, f.native.addressVerifications)
        assertEquals(0, f.auth.prompts.size)
        assertEquals(0, f.sessions.resets)
    }

    @Test fun `address camera completion reserves the phase before any reentrant callback`() {
        val f = fixture(); f.existingVault()
        var handle: String? = null; f.addressScans.start(addressId) { handle = it.getOrThrow().handle }
        assertFalse(f.addressScans.acceptCandidate(handle!!, syntheticReceiveAddress().decodeToString()) {
            assertFalse(f.addressScans.acceptCandidate(handle!!, syntheticReceiveAddress().decodeToString()) { true })
            f.addressScans.interrupt()
            true
        })
        assertFalse(f.addressScans.allowsCamera(handle!!))
        assertEquals(0, f.auth.prompts.size)
    }

    @Test fun `malformed address begin is a sticky fault without a broad reset`() {
        for (packet in listOf(ByteArray(36), ByteBuffer.allocate(36).putInt(1).array(), ByteArray(35))) {
            val f = fixture(); f.addressBeginOverride = packet
            var started: Result<String>? = null
            f.addressScans.start(addressId) { started = it.map { adoption -> adoption.handle } }
            assertEquals(VaultFailureCode.STORAGE, (started!!.exceptionOrNull() as VaultFailure).code)
            assertTrue(f.addressScans.hasCleanupFault)
            assertEquals(0, f.sessions.resets)
        }
    }

    @Test fun `address result rejects substituted address invalid ownership nonzero tail and unknown status`() {
        val expected = syntheticReceiveAddress()
        val valid = addressVerificationPacket(expected)
        val malformed = listOf(valid.copyOf().also { it[44] = (it[44].toInt() xor 1).toByte() },
            valid.copyOf().also { it[555] = 1 },
            valid.copyOf().also { ByteBuffer.wrap(it).putInt(4, 11) }, valid.copyOf(555),
            ByteBuffer.allocate(556).putInt(99).array(), ByteBuffer.allocate(556).putInt(5).putInt(1).array())
        for (packet in malformed) {
            val f = fixture(); f.existingVault(); addressCandidate(f); f.native.addressPacketOverride = packet
            f.addressScans.verify(addressId) { f.addressResults.add(it) }; f.scheduler.drain(); f.success()
            assertTrue(f.addressResults.single().isFailure)
            assertTrue(f.addressScans.hasCleanupFault)
            assertEquals(0, f.sessions.resets)
        }
    }

    @Test fun `address viewing failures remain typed and do not invalidate replacement viewing context`() {
        for (status in listOf(14, 15)) {
            AndroidViewingBootstrapState.ready()
            val f = fixture()
            try {
                f.existingVault()
                f.native.viewingReady = true
                addressCandidate(f)
                f.native.addressPacketOverride = ByteBuffer.allocate(556).putInt(status).array()
                f.addressScans.verify(addressId) { f.addressResults.add(it) }
                f.scheduler.drain()

                assertEquals(VaultFailureCode.UNAVAILABLE,
                    (f.addressResults.single().exceptionOrNull() as VaultFailure).code)
                assertFalse(f.addressScans.hasCleanupFault)
                assertNull(f.coordinator.viewingInventoryFailure())
                assertEquals(0, f.auth.prompts.size)
                assertEquals(0, f.sessions.resets)
            } finally {
                AndroidViewingBootstrapState.removed()
            }
        }
    }

    private fun reviewed(
        f: Fixture,
        id: String = "ab".repeat(32),
        profile: VaultReviewProfile = VaultReviewProfile.ORDINARY,
    ): Map<String, Any> {
        f.existingVault()
        var opened: String? = null
        f.reviewScans.start(id, profile) { opened = it.getOrThrow().handle }
        f.scheduler.drain()
        f.success()
        val handle = opened!!
        val camera = f.cameras.reserve(1, handle)!!
        assertTrue(f.reviewScans.completeReview(handle, reviewBinding(handle, profile)) { f.cameras.complete(camera) })
        return mapOf("version" to 1, "id" to id, "handle" to handle,
            "requestDigest" to "01".repeat(32), "reviewHash" to "02".repeat(32), "effectHash" to "03".repeat(32))
    }

    @Test fun transactionApprovalUsesTheStoredOrdinaryOrMultipleOwnerProfileOnly() {
        for (profile in listOf(VaultReviewProfile.ORDINARY, VaultReviewProfile.MULTIPLE_RECIPIENT_V1)) {
            val f = fixture()
            val fields = reviewed(f, profile = profile)
            assertNull(f.reviewScans.parseTransactionApproval(fields + ("handle" to "ee".repeat(32))))
            assertNull(f.reviewScans.parseTransactionApproval(fields + ("reviewHash" to "f".repeat(63))))
            f.reviewScans.parseTransactionApproval(fields + ("reviewHash" to "ee".repeat(32)))!!.also {
                assertEquals(profile, it.profile)
                it.close()
            }

            val staleId = f.reviewScans.parseTransactionApproval(fields + ("id" to "ee".repeat(32)))!!
            assertEquals(profile, staleId.profile)
            f.reviewScans.approve(staleId) {
                assertEquals(VaultFailureCode.CANCELLED, (it.exceptionOrNull() as VaultFailure).code)
            }
            assertTrue(f.reviewScans.hasOwner)

            val approval = f.reviewScans.parseTransactionApproval(fields)!!
            assertEquals(profile, approval.profile)
            f.reviewScans.approve(approval, f.results::add)
            f.scheduler.drain()
            f.success()
            assertTrue(f.results.single().isSuccess)
            assertTrue(f.reviewScans.cancel(fields["id"] as String))
            acknowledgeReview(f, fields["id"] as String)
        }

        val batch = fixture()
        batch.existingVault()
        val id = "ab".repeat(32)
        var handle: String? = null
        batch.reviewScans.start(id, VaultReviewProfile.INDEPENDENT_TRANSACTION_BATCH_V1) {
            handle = it.getOrThrow().handle
        }
        batch.scheduler.drain()
        batch.success()
        val generic = mapOf<String, Any>("version" to 1, "id" to id, "handle" to handle!!,
            "requestDigest" to "01".repeat(32), "reviewHash" to "02".repeat(32), "effectHash" to "03".repeat(32))
        assertNull(batch.reviewScans.parseTransactionApproval(generic))
        assertTrue(batch.reviewScans.cancel(id))
        acknowledgeReview(batch, id)
    }

    @Test fun approvalParserRequiresExactVersionIdentityAndBindings() {
        val fields = mapOf<String, Any>("version" to 1, "id" to "ab".repeat(32), "handle" to "cd".repeat(32),
            "requestDigest" to "01".repeat(32), "reviewHash" to "02".repeat(32), "effectHash" to "03".repeat(32))
        val parsed = VaultReviewApproval.parse(fields)!!
        parsed.close()
        assertNull(parsed.binding.withBytes { it.size })
        for ((key, value) in listOf("version" to true, "version" to 1L, "version" to 1.0, "id" to "AB".repeat(32),
            "handle" to "x".repeat(64), "requestDigest" to "a".repeat(63), "reviewHash" to "a".repeat(64) + "\n", "effectHash" to "AB".repeat(32))) {
            assertNull(VaultReviewApproval.parse(fields + (key to value)))
        }
        assertNull(VaultReviewApproval.parse(fields + ("extra" to true)))
        assertNull(VaultReviewApproval.parse(fields - "effectHash"))
    }

    @Test fun staleApprovalIdentityOrHandlePreservesReviewWithoutSecondRead() {
        val f = fixture()
        val fields = reviewed(f)
        for (changed in listOf(fields + ("id" to "ee".repeat(32)), fields + ("handle" to "ee".repeat(32)))) {
            f.reviewScans.approve(VaultReviewApproval.parse(changed)!!) {
                assertEquals(VaultFailureCode.CANCELLED, (it.exceptionOrNull() as VaultFailure).code)
            }
        }
        assertEquals(0, f.sessions.begins)
        assertEquals(0, f.auth.prompts.size)
        assertTrue(f.reviewScans.hasOwner)
        assertEquals(0, f.revocations)
        f.reviewScans.cancel(fields["id"] as String)
        acknowledgeReview(f, fields["id"] as String)
    }

    @Test fun eachCurrentApprovalBindingMismatchRetiresBeforeKeyAccess() {
        for (field in listOf("requestDigest", "reviewHash", "effectHash")) {
            val f = fixture()
            val fields = reviewed(f)
            val outcomes = mutableListOf<Result<ByteArray?>>()
            f.reviewScans.approve(VaultReviewApproval.parse(fields + (field to "ee".repeat(32)))!!, outcomes::add)
            f.scheduler.drain()
            assertEquals(VaultFailureCode.NATIVE, (outcomes.single().exceptionOrNull() as VaultFailure).code)
            assertEquals(0, f.sessions.begins)
            assertEquals(0, f.auth.prompts.size)
            assertEquals(1, f.revocations)
            acknowledgeReview(f, fields["id"] as String)
            assertEquals(0, f.sessions.resets)
        }
    }

    @Test fun approvedReviewUsesRetainedBindingFreshAuthAndOneResponseUntilHiddenAck() {
        val f = fixture()
        val fields = reviewed(f)
        val approved = VaultReviewApproval.parse(fields)!!
        var display: ByteArray? = null
        var completions = 0
        assertNull(f.reviewScans.responseLifetime(fields["id"] as String))
        assertNull(f.reviewScans.responseLifetime("ff".repeat(32)))
        f.reviewScans.approve(approved) { completions++; display = it.getOrThrow() }
        assertNull(approved.binding.withBytes { it.size })
        f.reviewScans.approve(VaultReviewApproval.parse(fields)!!) {
            assertEquals(VaultFailureCode.BUSY, (it.exceptionOrNull() as VaultFailure).code)
        }
        f.scheduler.drain()
        assertEquals(1, f.auth.prompts.size)
        assertNull(display)
        assertEquals(1, f.sessions.begins)
        assertArrayEquals(reviewBinding(fields["handle"] as String).withBytes { it.copyOf() }, f.sessions.admittedBindings.single())
        f.success()
        assertArrayEquals("{}".encodeToByteArray(), display)
        assertNotNull(f.reviewScans.responseLifetime(fields["id"] as String))
        assertNull(f.reviewScans.responseLifetime("ff".repeat(32)))
        f.reviewScans.approve(VaultReviewApproval.parse(fields)!!) {
            assertEquals(VaultFailureCode.BUSY, (it.exceptionOrNull() as VaultFailure).code)
        }
        f.reviewScans.acknowledgeHidden(fields["id"] as String) {
            assertEquals(VaultFailureCode.BUSY, (it.exceptionOrNull() as VaultFailure).code)
        }
        f.sessions.abortStatus = 6
        assertTrue(f.reviewScans.cancel(fields["id"] as String))
        assertNull(f.reviewScans.responseLifetime(fields["id"] as String))
        assertTrue(display!!.all { it == 0.toByte() })
        assertTrue(f.reviewScans.hasOwner)
        acknowledgeReview(f, fields["id"] as String)
        assertFalse(f.reviewScans.hasOwner)
        assertEquals(1, completions)
        assertEquals(1, f.native.signatures)
        assertEquals(1, f.sessions.renderedSources.size)
        assertEquals(0, f.sessions.resets)
    }

    @Test fun approvalDenialCancellationAndRenderInterruptionCompleteOnceWithoutOutput() {
        for (point in 0..2) {
            val f = fixture()
            val fields = reviewed(f)
            val outcomes = mutableListOf<Result<ByteArray?>>()
            if (point == 2) f.sessions.beforeRender = { f.scheduler.mainNow { f.reviewScans.interrupt() } }
            f.reviewScans.approve(VaultReviewApproval.parse(fields)!!, outcomes::add)
            f.scheduler.drain()
            when (point) {
                0 -> f.auth.prompts.last().failure(VaultFailureCode.DENIED)
                1 -> f.reviewScans.interrupt()
                2 -> f.success()
            }
            f.scheduler.drain()
            assertEquals(1, outcomes.size)
            assertEquals(if (point == 0) VaultFailureCode.DENIED else VaultFailureCode.CANCELLED,
                (outcomes.single().exceptionOrNull() as VaultFailure).code)
            assertEquals(if (point == 2) 1 else 0, f.native.signatures)
            assertTrue(f.sessions.renderedSources.all { raw -> raw.all { it == 0.toByte() } })
            acknowledgeReview(f, fields["id"] as String)
            assertEquals(0, f.sessions.resets)
        }
    }

    @Test fun approvalOriginalDeadlineIsNotRenewedDuringAuthOrRendering() {
        for (point in 0..2) {
            val f = fixture()
            val fields = reviewed(f)
            val outcomes = mutableListOf<Result<ByteArray?>>()
            if (point == 0) f.scheduler.clock += 120_000
            if (point == 2) f.sessions.beforeRender = { f.scheduler.clock += 120_000 }
            f.reviewScans.approve(VaultReviewApproval.parse(fields)!!, outcomes::add)
            f.scheduler.drain()
            if (point == 1) f.scheduler.clock += 120_000
            if (point != 0) f.success()
            f.scheduler.drain()
            assertEquals(VaultFailureCode.EXPIRED, (outcomes.single().exceptionOrNull() as VaultFailure).code)
            assertEquals(if (point == 0) 0 else 1, f.sessions.begins)
            acknowledgeReview(f, fields["id"] as String)
            assertEquals(0, f.sessions.resets)
        }
    }

    private fun signed(f: Fixture) {
        f.existingVault()
        f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000) { f.results.add(it.map { null }) }
        f.scheduler.drain()
        f.success()
        assertTrue(f.results.single().isSuccess)
        assertNull(f.results.single().getOrThrow())
    }

    @Test fun selectedContextStaleSigningDoesNotInvalidateHealthyBaseViewing() {
        val f = fixture()
        f.existingVault()
        f.native.viewingReady = true
        f.native.signingStatus = 15
        val before = f.native.viewingInvalidates

        f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000) {
            f.results.add(it.map { null })
        }
        f.scheduler.drain()
        f.success()
        f.scheduler.drain()

        assertEquals(VaultFailureCode.UNAVAILABLE, f.failure())
        assertEquals(before, f.native.viewingInvalidates)
        assertTrue(f.native.viewingReady)
        assertFalse(f.coordinator.hasCleanupFault)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun signReadyCallbackThrowAndReentrantRenderOrCancelCannotLeakResponse() {
        for (action in 0..4) {
            val f = fixture()
            f.existingVault()
            var ready = 0
            var display: ByteArray? = null
            f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000) {
                it.getOrThrow()
                ready++
                if (action == 1 || action == 3) f.coordinator.renderSigningResponse { outcome -> display = outcome.getOrNull() }
                if (action == 2 || action == 4) f.coordinator.cancel()
                if (action == 0 || action >= 3) throw IllegalStateException()
            }
            f.scheduler.drain()
            f.success()
            if (action == 1) assertNotNull(display)
            f.coordinator.cancel()
            f.scheduler.drain()
            assertEquals(1, ready)
            assertTrue(display == null || display!!.all { it == 0.toByte() })
            assertTrue(f.native.signPackets.single().all { it == 0.toByte() })
            assertEquals(1, f.sessions.abortedLeases.size)
            assertEquals(0, f.sessions.resets)
            assertFalse(f.coordinator.isBusy)
            assertFalse(f.coordinator.hasCleanupFault)
        }
    }

    @Test fun emptyOrOversizedSigningResponseCannotPublishReadiness() {
        for (size in listOf(0, 1537)) {
            val f = fixture()
            f.existingVault()
            f.native.signResponseOverride = ByteArray(size) { 1 }
            val outcomes = mutableListOf<Result<Unit>>()
            f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000, outcomes::add)
            f.scheduler.drain()
            f.success()
            assertEquals(1, outcomes.size)
            assertEquals(VaultFailureCode.NATIVE, (outcomes.single().exceptionOrNull() as VaultFailure).code)
            assertTrue(f.native.signPackets.single().all { it == 0.toByte() })
            assertEquals(1, f.sessions.abortedLeases.size)
            assertEquals(0, f.sessions.resets)
            assertTrue(f.sessions.renderedSources.isEmpty())
            assertFalse(f.coordinator.isBusy)
        }
    }

    @Test fun responseDisplayPacketRejectsMalformedShapesAndErasesEveryInput() {
        val success = ByteBuffer.allocate(6).putInt(0).put("{}".encodeToByteArray()).array()
        assertArrayEquals("{}".encodeToByteArray(), consumeNativeDisplayPacket(success))
        assertTrue(success.all { it == 0.toByte() })
        for (packet in listOf(byteArrayOf(1), ByteBuffer.allocate(4).putInt(0).array(),
            ByteBuffer.allocate(5).putInt(9).put(1).array(), ByteArray(4 + 96 * 1024 + 1))) {
            try { consumeNativeDisplayPacket(packet); fail("Malformed display packet") } catch (_: VaultFailure) { }
            assertTrue(packet.all { it == 0.toByte() })
        }
    }

    @Test fun nativeOnlyResponseConversionErasesRawAndRetainsOneDisplayUntilDiscard() {
        val f = fixture()
        signed(f)
        f.sessions.beforeRender = { assertArrayEquals(byteArrayOf(0xa1.toByte(), 2), f.sessions.renderedSources.single()) }
        var display: ByteArray? = null
        f.coordinator.renderSigningResponse { display = it.getOrThrow() }
        var duplicate: Result<ByteArray?>? = null
        f.coordinator.renderSigningResponse { duplicate = it }
        assertEquals(VaultFailureCode.BUSY, (duplicate!!.exceptionOrNull() as VaultFailure).code)
        f.scheduler.drain()
        assertArrayEquals("{}".encodeToByteArray(), display)
        assertTrue(f.sessions.renderedSources.single().all { it == 0.toByte() })
        assertTrue(f.sessions.renderPackets.single().all { it == 0.toByte() })
        assertTrue(f.coordinator.isBusy)
        f.coordinator.renderSigningResponse { duplicate = it }
        assertEquals(VaultFailureCode.BUSY, (duplicate.exceptionOrNull() as VaultFailure).code)
        f.coordinator.discardResponse { assertTrue(it.isSuccess) }
        f.scheduler.drain()
        assertTrue(display!!.all { it == 0.toByte() })
        assertFalse(f.coordinator.isBusy)
        assertEquals(1, f.native.signatures)
        assertEquals(1, f.sessions.begins)
        assertEquals(1, f.sessions.abortedLeases.size)
        assertEquals(0, f.sessions.resets)
    }

    @Test fun cancellationBeforeDuringAndAfterConversionSuppressesLateDisplayOnce() {
        for (point in 0..2) {
            val f = fixture()
            signed(f)
            val outcomes = mutableListOf<Result<ByteArray?>>()
            var cleaned = false
            if (point == 1) f.sessions.beforeRender = { f.scheduler.mainNow {
                f.coordinator.cancel { assertTrue(it.isSuccess); cleaned = true }
                assertTrue(f.coordinator.isBusy)
                assertFalse(cleaned)
            } }
            f.coordinator.renderSigningResponse(outcomes::add)
            if (point == 2) f.scheduler.workerOne()
            if (point != 1) f.coordinator.cancel { assertTrue(it.isSuccess); cleaned = true }
            f.scheduler.drain()
            assertTrue(cleaned)
            assertEquals(1, outcomes.size)
            assertEquals(VaultFailureCode.CANCELLED, (outcomes.single().exceptionOrNull() as VaultFailure).code)
            assertTrue(f.sessions.renderedSources.all { bytes -> bytes.all { it == 0.toByte() } })
            assertTrue(f.sessions.renderPackets.all { bytes -> bytes.all { it == 0.toByte() } })
            assertEquals(if (point == 0) 0 else 1, f.sessions.renderedSources.size)
            assertEquals(1, f.sessions.abortedLeases.size)
            assertEquals(0, f.sessions.resets)
            assertFalse(f.coordinator.isBusy)
            assertFalse(f.coordinator.hasCleanupFault)
        }
    }

    @Test fun originalDeadlineDuringConversionSuppressesDisplayWithoutUiTimer() {
        val f = fixture()
        signed(f)
        f.sessions.beforeRender = { f.scheduler.clock += 120_000 }
        var outcome: Result<ByteArray?>? = null
        f.coordinator.renderSigningResponse { outcome = it }
        f.scheduler.drain()
        assertEquals(VaultFailureCode.EXPIRED, (outcome!!.exceptionOrNull() as VaultFailure).code)
        assertTrue(f.sessions.renderedSources.single().all { it == 0.toByte() })
        assertEquals(1, f.sessions.abortedLeases.size)
        assertEquals(0, f.sessions.resets)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun failedConversionRequiresExactAbsentLeaseProofWithoutResetFallback() {
        for (abort in listOf(0, 5, 6, 9, 77)) {
            val f = fixture()
            signed(f)
            f.sessions.renderStatus = 9
            f.sessions.abortStatus = abort
            var outcome: Result<ByteArray?>? = null
            f.coordinator.renderSigningResponse { outcome = it }
            f.scheduler.drain()
            val uncertain = abort !in setOf(0, 5, 6)
            assertEquals(VaultFailureCode.STORAGE,
                (outcome!!.exceptionOrNull() as VaultFailure).code)
            assertEquals(uncertain, f.coordinator.hasCleanupFault)
            assertTrue(f.sessions.renderedSources.single().all { it == 0.toByte() })
            assertEquals(1, f.sessions.abortedLeases.size)
            assertEquals(0, f.sessions.resets)
            assertFalse(f.coordinator.isBusy)
        }
    }

    @Test fun conversionTransportAndDispatchFailuresDoNotReSignOrReset() {
        for (point in 0..2) {
            val f = fixture()
            signed(f)
            if (point == 0) f.sessions.renderThrows = true
            if (point == 1) f.sessions.renderPacketOverride = ByteBuffer.allocate(5).putInt(9).put(1).array()
            if (point == 2) f.scheduler.rejectNextWorker = true
            val outcomes = mutableListOf<Result<ByteArray?>>()
            f.coordinator.renderSigningResponse(outcomes::add)
            f.scheduler.drain()
            assertEquals(1, outcomes.size)
            assertTrue(outcomes.single().isFailure)
            assertTrue(f.sessions.renderedSources.all { bytes -> bytes.all { it == 0.toByte() } })
            assertEquals(1, f.native.signatures)
            assertEquals(1, f.sessions.abortedLeases.size)
            assertEquals(0, f.sessions.resets)
            assertFalse(f.coordinator.isBusy)
        }
    }

    @Test fun conversionPublicationReentrantCancellationAndThrowCannotRetainDisplay() {
        for (throwing in listOf(false, true)) {
            val f = fixture()
            signed(f)
            var callbacks = 0
            var display: ByteArray? = null
            f.coordinator.renderSigningResponse {
                callbacks++
                display = it.getOrThrow()
                if (throwing) throw IllegalStateException()
                f.coordinator.cancel()
            }
            f.scheduler.drain()
            assertEquals(1, callbacks)
            assertTrue(display!!.all { it == 0.toByte() })
            assertFalse(f.coordinator.isBusy)
            assertEquals(1, f.sessions.abortedLeases.size)
            assertEquals(0, f.sessions.resets)
        }
    }

    private fun reviewBinding(
        handle: String,
        profile: VaultReviewProfile = VaultReviewProfile.ORDINARY,
    ): VaultReviewBinding {
        val lifetime = mapOf("kind" to "timed", "remainingMs" to 120_000)
        val ordinary = mapOf<String, Any>("ok" to true, "handle" to handle, "review" to emptyMap<String, Any>(),
            "lifetime" to lifetime,
            "requestDigest" to "01".repeat(32), "reviewHash" to "02".repeat(32), "effectHash" to "03".repeat(32))
        val fields = when (profile) {
            VaultReviewProfile.ORDINARY -> ordinary
            VaultReviewProfile.MULTIPLE_RECIPIENT_V1 -> ordinary + ("profile" to profile.wireName)
            VaultReviewProfile.INDEPENDENT_TRANSACTION_BATCH_V1 -> mapOf(
                "ok" to true, "handle" to handle, "review" to emptyMap<String, Any>(),
                "lifetime" to lifetime,
                "profile" to profile.wireName, "batchDigest" to "01".repeat(32), "reviewHash" to "02".repeat(32),
            )
        }
        return VaultReviewBinding.fromCompleted(fields, handle, profile)!!
    }

    @Test fun reviewScanStartIdentityRemainsExactAndCarriesNoAuthority() {
        val id = "ab".repeat(32)
        assertEquals(id, VaultReviewScanRequest.parse(mapOf("version" to 1, "id" to id)))
        for (candidate in listOf(
            mapOf("version" to 1, "id" to id, "profile" to "multiple_recipient_v1"),
            mapOf("version" to 1, "id" to id, "profile" to "multiple_recipient_v1", "pczt" to "forbidden"),
        )) assertNull(VaultReviewScanRequest.parse(candidate))
    }

    @Test fun completedReviewBindingRequiresTheOwnedProfileShape() {
        val handle = "ab".repeat(32)
        val lifetime = mapOf("kind" to "timed", "remainingMs" to 120_000)
        val ordinary = mapOf<String, Any>("ok" to true, "handle" to handle, "review" to emptyMap<String, Any>(),
            "lifetime" to lifetime,
            "requestDigest" to "01".repeat(32), "reviewHash" to "02".repeat(32), "effectHash" to "03".repeat(32))
        val multiple = ordinary + ("profile" to "multiple_recipient_v1")
        val batch = mapOf<String, Any>("ok" to true, "handle" to handle, "review" to emptyMap<String, Any>(),
            "lifetime" to lifetime,
            "profile" to "independent_transaction_batch_v1", "batchDigest" to "04".repeat(32),
            "reviewHash" to "05".repeat(32))
        assertNotNull(VaultReviewBinding.fromCompleted(ordinary, handle, VaultReviewProfile.ORDINARY))
        assertNull(VaultReviewBinding.fromCompleted(multiple, handle, VaultReviewProfile.ORDINARY))
        assertNotNull(VaultReviewBinding.fromCompleted(multiple, handle, VaultReviewProfile.MULTIPLE_RECIPIENT_V1))
        assertNull(VaultReviewBinding.fromCompleted(ordinary, handle, VaultReviewProfile.MULTIPLE_RECIPIENT_V1))
        assertNotNull(VaultReviewBinding.fromCompleted(batch, handle, VaultReviewProfile.INDEPENDENT_TRANSACTION_BATCH_V1))
        assertNull(VaultReviewBinding.fromCompleted(multiple, handle, VaultReviewProfile.INDEPENDENT_TRANSACTION_BATCH_V1))
    }

    @Test fun independentBatchApprovalRequiresExactProfileAndParentBinding() {
        val id = "ab".repeat(32)
        val handle = "cd".repeat(32)
        val exact = mapOf<String, Any>("version" to 1, "id" to id, "handle" to handle,
            "profile" to "independent_transaction_batch_v1", "batchDigest" to "01".repeat(32),
            "reviewHash" to "02".repeat(32))
        assertNotNull(VaultReviewApproval.parse(exact, VaultReviewProfile.INDEPENDENT_TRANSACTION_BATCH_V1)?.also { it.close() })
        assertNull(VaultReviewApproval.parse(exact - "batchDigest", VaultReviewProfile.INDEPENDENT_TRANSACTION_BATCH_V1))
        assertNull(VaultReviewApproval.parse(exact + ("profile" to "multiple_recipient_v1"), VaultReviewProfile.INDEPENDENT_TRANSACTION_BATCH_V1))
        assertNull(VaultReviewApproval.parse(exact + ("effectHash" to "03".repeat(32)), VaultReviewProfile.INDEPENDENT_TRANSACTION_BATCH_V1))
    }

    @Test fun completedReviewBindingIsExactImmutableAndErasedOnClose() {
        val handle = "ab".repeat(32)
        val fields = mutableMapOf<String, Any>("ok" to true, "handle" to handle, "review" to emptyMap<String, Any>(),
            "lifetime" to mapOf("kind" to "timed", "remainingMs" to 120_000),
            "requestDigest" to "01".repeat(32), "reviewHash" to "02".repeat(32), "effectHash" to "03".repeat(32))
        val binding = VaultReviewBinding.fromCompleted(fields, handle)!!
        val borrowed = binding.withBytes { it }!!
        fields["requestDigest"] = "04".repeat(32)
        assertTrue(binding.matches(reviewBinding(handle)))
        assertFalse(binding.matches(VaultReviewBinding.fromCompleted(fields, handle)!!))
        assertArrayEquals(ByteArray(32) { 0xab.toByte() } + ByteArray(32) { 1 } + ByteArray(32) { 2 } + ByteArray(32) { 3 }, borrowed)
        binding.close()
        assertTrue(borrowed.all { it == 0.toByte() })
        assertNull(binding.withBytes { it.size })
        assertFalse(binding.matchesHandle(handle))
    }

    @Test fun malformedCompletedBindingCannotReachReview() {
        val handle = "ab".repeat(32)
        val source = mapOf<String, Any>("ok" to true, "handle" to handle, "review" to emptyMap<String, Any>(),
            "lifetime" to mapOf("kind" to "timed", "remainingMs" to 120_000),
            "requestDigest" to "01".repeat(32), "reviewHash" to "02".repeat(32), "effectHash" to "03".repeat(32))
        for ((key, value) in listOf("ok" to 1, "review" to "invalid", "handle" to handle.uppercase(),
            "requestDigest" to "a".repeat(63), "reviewHash" to "a".repeat(64) + "\n", "effectHash" to "AB".repeat(32))) {
            assertNull(VaultReviewBinding.fromCompleted(source + (key to value), handle))
        }
        assertNull(VaultReviewBinding.fromCompleted(source + ("extra" to true), handle))
        assertNull(VaultReviewBinding.fromCompleted(source - "effectHash", handle))
        assertNull(VaultReviewBinding.fromCompleted(source, "cd".repeat(32)))
    }

    @Test fun nativeBeginPacketCopiesOnlyAnExactSuccessAndErasesInput() {
        val lease = ByteArray(32) { (it + 1).toByte() }
        val packet = ByteBuffer.allocate(36).putInt(0).put(lease).array()
        assertArrayEquals(lease, consumeNativeBeginPacket(packet))
        assertTrue(packet.all { it == 0.toByte() })
        for (status in listOf(1, 2, 3, 4, 5, 7)) {
            val failure = ByteBuffer.allocate(36).putInt(status).put(ByteArray(32)).array()
            assertThrows(VaultBeginRejection::class.java) { consumeNativeBeginPacket(failure) }
            assertTrue(failure.all { it == 0.toByte() })
        }
    }

    @Test fun internalBeginAndDisplayFailuresRequireStorageRecoveryWithoutStableAdmission() {
        val packets = listOf(
            ByteBuffer.allocate(36).putInt(9).array() to
                { bytes: ByteArray -> consumeNativeBeginPacket(bytes) },
            ByteBuffer.allocate(44).putInt(9).array() to
                { bytes: ByteArray -> consumeQrLifetimeLeasePacket(bytes, 100L) },
            ByteBuffer.allocate(4).putInt(9).array() to
                { bytes: ByteArray -> consumeNativeDisplayPacket(bytes) },
            ByteBuffer.allocate(12).putInt(9).array() to
                { bytes: ByteArray -> consumeNativeAccountDisplayPacket(bytes) },
        )
        for ((packet, consume) in packets) {
            val failure = runCatching { consume(packet) }.exceptionOrNull()
            assertTrue(failure is VaultFailure)
            assertFalse(failure is VaultBeginRejection)
            assertEquals(VaultFailureCode.STORAGE, (failure as VaultFailure).code)
            assertTrue(packet.all { it == 0.toByte() })
        }
    }

    @Test fun malformedOrUnknownBeginPacketIsNeverAStableRejection() {
        val packets = listOf(ByteArray(0), ByteArray(4), ByteArray(35), ByteArray(36), ByteArray(37),
            ByteBuffer.allocate(36).putInt(2).put(ByteArray(32) { 1 }).array(),
            ByteBuffer.allocate(36).putInt(9).put(ByteArray(32)).array(),
            ByteBuffer.allocate(36).putInt(100).put(ByteArray(32)).array())
        for (packet in packets) {
            val failure = runCatching { consumeNativeBeginPacket(packet) }.exceptionOrNull()
            assertNotNull(failure)
            assertFalse(failure is VaultBeginRejection)
            assertTrue(packet.all { it == 0.toByte() })
        }
    }

    private fun acknowledgeReview(f: Fixture, id: String = "ab".repeat(32)) {
        var result: Result<Boolean>? = null
        f.reviewScans.acknowledgeHidden(id) { result = it }
        f.scheduler.drain()
        assertTrue(result!!.getOrThrow())
    }

    @Test fun hiddenScanAcknowledgementCannotPrecedeRevocationOrCloseReplacement() {
        val f = fixture()
        f.existingVault()
        val id = "ab".repeat(32)
        var first: Result<String>? = null
        f.reviewScans.start(id) { first = it.map { adoption -> adoption.handle } }
        f.scheduler.drain()
        f.success()
        var early: Result<Boolean>? = null
        f.reviewScans.acknowledgeHidden(id) { early = it }
        assertEquals(VaultFailureCode.BUSY, (early!!.exceptionOrNull() as VaultFailure).code)
        assertTrue(f.reviewScans.allowsCamera(first!!.getOrThrow()))
        assertTrue(f.reviewScans.cancel(id))
        assertTrue(f.reviewScans.hasOwner)
        assertNull(f.native.activeScan)
        assertEquals(1, f.revocations)
        var stale: Result<Boolean>? = null
        f.reviewScans.acknowledgeHidden("cd".repeat(32)) { stale = it }
        assertFalse(stale!!.getOrThrow())
        assertTrue(f.reviewScans.hasOwner)
        acknowledgeReview(f, id)
        var second: Result<String>? = null
        val next = "cd".repeat(32)
        f.reviewScans.start(next) { second = it.map { adoption -> adoption.handle } }
        f.scheduler.drain()
        f.success()
        assertFalse(f.reviewScans.cancel(id))
        f.reviewScans.acknowledgeHidden(id) { assertFalse(it.getOrThrow()) }
        assertTrue(f.reviewScans.allowsCamera(second!!.getOrThrow()))
        f.reviewScans.cancel(next)
        acknowledgeReview(f, next)
        assertEquals(0, f.sessions.resets)
    }

    @Test fun creationCompletionWaitsForPreparedCleanupBeforeInventoryAdmission() {
        val f = fixture()
        var delivered = false
        f.coordinator.createConfirmedDraft(AndroidVaultProfile.STRONGBOX, byteArrayOf(49,50,51,52,53,54), ByteArray(32) { 7 },
            ByteArray(6) { 2 }, f.scheduler.now() + 300_000, f::creationRetry) {
            assertFalse(f.coordinator.isBusy)
            assertTrue(f.blobs.contains())
            assertTrue(it.isSuccess)
            delivered = true
        }
        f.scheduler.drain()
        f.auth.prompts.single().let { it.success(it.cipher) }
        f.scheduler.workerOne()
        f.scheduler.mainOne()
        assertTrue(f.blobs.contains())
        assertTrue(f.coordinator.isBusy)
        assertFalse(delivered)
        f.scheduler.workerOne()
        assertFalse(delivered)
        f.scheduler.mainOne()
        assertTrue(delivered)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun cancellationDuringCommittedCreationCleanupWaitsWithoutAbortingConsumedDraft() {
        val f = fixture()
        f.create()
        f.scheduler.drain()
        f.auth.prompts.single().let { it.success(it.cipher) }
        f.scheduler.workerOne()
        f.scheduler.mainOne()
        var acknowledged = false
        f.coordinator.pause()
        f.coordinator.cancel { assertTrue(it.isSuccess); acknowledged = true }
        assertTrue(f.results.isEmpty())
        assertFalse(acknowledged)
        f.scheduler.drain()
        assertTrue(acknowledged)
        assertEquals(1, f.results.size)
        assertTrue(f.blobs.contains())
        assertTrue(f.sessions.abortedDrafts.isEmpty())
        assertEquals(0, f.sessions.resets)
    }

    @Test fun rejectedCreationCleanupDispatchReportsStorageFaultInsteadOfCompletion() {
        val f = fixture()
        f.create()
        f.scheduler.drain()
        f.auth.prompts.single().let { it.success(it.cipher) }
        f.scheduler.workerOne()
        f.scheduler.rejectNextWorker = true
        f.scheduler.mainOne()
        assertEquals(VaultFailureCode.STORAGE, f.failure())
        assertTrue(f.coordinator.hasCleanupFault)
        assertFalse(f.coordinator.isBusy)
        assertTrue(f.blobs.contains())
        f.coordinator.cancel { assertEquals(VaultFailureCode.STORAGE, (it.exceptionOrNull() as VaultFailure).code) }
        f.scheduler.drain()
        assertEquals(1, f.results.size)
    }

    @Test fun creationWaitsForExactCryptoObjectThenCompletesOnce() {
        val f = fixture()
        val previousAdmission = f.admission.ticket()
        f.create()
        f.scheduler.drain()
        assertTrue(f.coordinator.isBusy)
        assertFalse(f.admission.isCurrent(previousAdmission))
        assertFalse(f.blobs.contains())
        assertEquals(0, f.native.confirmations)
        assertEquals(listOf(VaultAuthReason.CREATE), f.auth.reasons)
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
        assertEquals(VaultFailureCode.AUTHENTICATION_CANCELLED, f.failure())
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
        assertEquals(VaultFailureCode.AUTHENTICATION_CANCELLED, f.failure())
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
        f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000) { f.results.add(it.map { null }) }
        f.scheduler.drain()
        f.success()
        assertNull(f.results.single().getOrThrow())
        var display: ByteArray? = null
        f.coordinator.renderSigningResponse { display = it.getOrThrow() }
        f.scheduler.drain()
        assertArrayEquals("{}".encodeToByteArray(), display)
        assertTrue(f.sessions.renderedSources.single().all { it == 0.toByte() })
        assertEquals(1, f.native.signatures)
        assertTrue(f.coordinator.isBusy)
        var rejected: Result<Unit>? = null
        f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000) { rejected = it }
        assertEquals(VaultFailureCode.BUSY, (rejected!!.exceptionOrNull() as VaultFailure).code)
        var discarded: Result<Unit>? = null
        f.coordinator.discardResponse { discarded = it }
        f.scheduler.drain()
        assertTrue(discarded!!.isSuccess)
        assertNull(f.results.single().getOrThrow())
        assertFalse(f.coordinator.isBusy)
        assertEquals(1, f.sessions.abortedLeases.size)
        assertEquals(1, f.results.size)
    }

    @Test fun timeoutDiscardsCompletedResponseAndNeverExportsTwice() {
        val f = fixture()
        f.existingVault()
        f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000) { f.results.add(it.map { null }) }
        f.scheduler.drain()
        f.success()
        f.scheduler.timers.single().fire()
        f.scheduler.drain()
        assertFalse(f.coordinator.isBusy)
        assertEquals(1, f.results.size)
        assertEquals(1, f.native.signatures)
        assertEquals(1, f.sessions.abortedLeases.size)
        assertNull(f.results.single().getOrThrow())
    }

    @Test fun expiredNativeLeaseNeverOpensAuthenticationPrompt() {
        val f = fixture()
        f.existingVault()
        f.sessions.leaseStatus = 5
        f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000) { f.results.add(it.map { null }) }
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
        var next: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
        f.coordinator.exportAccount("01".repeat(32)) { next = it }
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
        f.coordinator.exportAccount("01".repeat(32)) { f.results.add(it.map { pair -> pair.first }) }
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

    @Test fun reviewScanUsesViewingContextAndTransfersExactHandleWithoutSigning() {
        val f = fixture()
        f.existingVault()
        val scans = mutableListOf<Result<AndroidQrLifetimeLease?>>()
        f.coordinator.beginReviewScan(scans::add)
        f.scheduler.drain()
        assertTrue(f.auth.reasons.isEmpty())
        assertEquals(1, f.native.scans)
        val adoption = scans.single().getOrThrow()!!
        assertNull(adoption.lifetime.failure(f.scheduler.now()))
        val borrowed = adoption.lease
        val owned = borrowed.copyOf()
        val hex = owned.joinToString("") { "%02x".format(it) }
        assertEquals(32, borrowed.size)
        assertTrue(f.coordinator.isBusy)
        assertTrue(f.cameras.beginScan(hex, CameraPurpose.REQUEST_REVIEW))
        var transferred: Result<Unit>? = null
        f.coordinator.transferReviewScan(owned) { transferred = it }
        assertTrue(transferred!!.isSuccess)
        adoption.close()
        assertTrue(borrowed.all { it == 0.toByte() })
        assertFalse(f.coordinator.isBusy)
        assertArrayEquals(owned, f.native.activeScan)
        assertNotNull(f.cameras.reserve(1, hex))
        assertEquals(0, f.sessions.resets)
        assertEquals(0, f.sessions.begins)
        assertEquals(0, f.native.exports)
        assertEquals(0, f.native.signatures)
        assertTrue(f.native.cancelledHandles.isEmpty())
    }

    @Test fun failedScanRegistrationCanCancelTheRetainedOwnerBeforeRetry() {
        val f = fixture()
        f.existingVault()
        val scans = mutableListOf<Result<AndroidQrLifetimeLease?>>()
        f.coordinator.beginReviewScan(scans::add)
        f.scheduler.drain()
        f.success()
        val old = scans.single().getOrThrow()!!
        assertNull(old.lifetime.failure(f.scheduler.now()))
        var cleanup: Result<Unit>? = null
        f.coordinator.cancel { cleanup = it }
        assertTrue(cleanup!!.isSuccess)
        old.close()
        assertTrue(old.lease.all { it == 0.toByte() })
        assertNull(f.native.activeScan)
        f.coordinator.beginReviewScan(scans::add)
        f.scheduler.drain()
        f.success()
        val replacementOwner = scans.last().getOrThrow()!!
        assertNull(replacementOwner.lifetime.failure(f.scheduler.now()))
        val replacement = replacementOwner.lease.copyOf()
        replacementOwner.close()
        var stale: Result<Unit>? = null
        f.coordinator.transferReviewScan(ByteArray(32) { 1 }) { stale = it }
        assertEquals(VaultFailureCode.CANCELLED, (stale!!.exceptionOrNull() as VaultFailure).code)
        assertArrayEquals(replacement, f.native.activeScan)
        assertTrue(f.coordinator.isBusy)
    }

    @Test fun failedExactScanCleanupLatchesStorageFaultWithoutGlobalReset() {
        for (throws in listOf(false, true)) {
            val f = fixture()
            f.existingVault()
            val scans = mutableListOf<Result<AndroidQrLifetimeLease?>>()
            f.coordinator.beginReviewScan(scans::add)
            f.scheduler.drain()
            f.success()
            val adoption = scans.single().getOrThrow()!!
            assertNull(adoption.lifetime.failure(f.scheduler.now()))
            f.native.cancelStatus = 9
            f.native.cancelThrows = throws
            var cleanup: Result<Unit>? = null
            f.coordinator.cancel { cleanup = it }
            f.scheduler.drain()
            adoption.close()
            assertTrue(adoption.lease.all { it == 0.toByte() })
            assertEquals(VaultFailureCode.STORAGE, (cleanup!!.exceptionOrNull() as VaultFailure).code)
            assertTrue(f.coordinator.hasCleanupFault)
            f.coordinator.exportAccount("01".repeat(32)) { f.results.add(it.map { pair -> pair.first }) }
            assertEquals(VaultFailureCode.STORAGE, (f.results.last().exceptionOrNull() as VaultFailure).code)
            assertEquals(0, f.sessions.resets)
        }
    }

    @Test fun unknownScanDeliveryLatchesFaultBeforeReplacement() {
        val f = fixture()
        f.existingVault()
        f.native.scanThrows = true
        val scans = mutableListOf<Result<AndroidQrLifetimeLease?>>()
        f.coordinator.beginReviewScan(scans::add)
        f.scheduler.drain()
        f.success()
        assertEquals(VaultFailureCode.STORAGE,
            (scans.single().exceptionOrNull() as VaultFailure).code)
        assertTrue(f.coordinator.hasCleanupFault)
        assertEquals(0, f.sessions.resets)
        assertNotNull(f.native.activeScan)
    }

    @Test fun reviewScanChannelSchemaAcceptsOnlyExactVersionAndOpaqueId() {
        val id = "ab".repeat(32)
        assertEquals(id, VaultReviewScanRequest.parse(mapOf("version" to 1, "id" to id)))
        for (arguments in listOf(null, mapOf("version" to 1L, "id" to id),
            mapOf("version" to 2, "id" to id), mapOf("version" to 1, "id" to id.uppercase()),
            mapOf("version" to 1, "id" to "ab"), mapOf("version" to 1, "id" to id, "account" to ByteArray(80)))) {
            assertNull(VaultReviewScanRequest.parse(arguments))
        }
    }

    @Test fun nativeScanOwnerRetainsTheSameRequestAfterCameraCompletes() {
        val f = fixture()
        f.existingVault()
        val id = "ab".repeat(32)
        var result: Result<String>? = null
        f.reviewScans.start(id) { result = it.map { adoption -> adoption.handle } }
        f.scheduler.drain()
        f.success()
        val handle = result!!.getOrThrow()
        assertFalse(f.coordinator.isBusy)
        assertTrue(f.reviewScans.hasOwner)
        assertTrue(f.reviewScans.allowsCamera(handle))
        assertFalse(f.reviewScans.allowsCamera("ee".repeat(32)))
        val camera = f.cameras.reserve(1, handle)!!
        assertTrue(f.reviewScans.completeReview(handle, reviewBinding(handle)) { f.cameras.complete(camera) })
        assertFalse(f.reviewScans.allowsCamera(handle))
        assertTrue(f.reviewScans.hasOwner)
        var stale: Result<Boolean>? = null
        f.reviewScans.acknowledgeHidden("cd".repeat(32)) { stale = it }
        assertFalse(stale!!.getOrThrow())
        assertTrue(f.reviewScans.hasOwner)
        assertNotNull(f.native.activeScan)
        var closed: Result<Boolean>? = null
        assertTrue(f.reviewScans.cancel(id))
        f.reviewScans.acknowledgeHidden(id) { closed = it }
        assertTrue(closed!!.getOrThrow())
        assertFalse(f.reviewScans.hasOwner)
        assertNull(f.native.activeScan)
        assertEquals(1, f.revocations)
        assertEquals(0, f.sessions.resets)
        assertEquals(0, f.native.exports)
        assertEquals(0, f.native.signatures)
        assertEquals(1, f.native.cancelledHandles.size)
    }

    @Test fun completedReviewOwnsBindingAndRejectsReentrantHandoffUntilRetirement() {
        val f = fixture()
        f.existingVault()
        val id = "ab".repeat(32)
        var scan: Result<String>? = null
        f.reviewScans.start(id) { scan = it.map { adoption -> adoption.handle } }
        f.scheduler.drain()
        f.success()
        val handle = scan!!.getOrThrow()
        val camera = f.cameras.reserve(10, handle)!!
        assertTrue(f.cameras.attach(camera) {})
        val binding = reviewBinding(handle)
        val duplicate = reviewBinding(handle)
        assertTrue(f.reviewScans.completeReview(handle, binding) {
            assertFalse(f.reviewScans.completeReview(handle, duplicate) { fail("Reentrant completion"); false })
            f.cameras.complete(camera)
        })
        assertNull(duplicate.withBytes { it.size })
        assertNotNull(binding.withBytes { it.size })
        assertFalse(f.reviewScans.allowsCamera(handle))
        assertTrue(f.reviewScans.cancel(id))
        assertNull(binding.withBytes { it.size })
        acknowledgeReview(f, id)
        assertEquals(0, f.sessions.resets)
    }

    @Test fun scanOwnerRejectsAnotherStartAndPreservesCurrentRequestOnStaleId() {
        val f = fixture()
        f.existingVault()
        val id = "ab".repeat(32)
        var first: Result<String>? = null
        f.reviewScans.start(id) { first = it.map { adoption -> adoption.handle } }
        f.scheduler.drain()
        f.success()
        var second: Result<String>? = null
        f.reviewScans.start("cd".repeat(32)) { second = it.map { adoption -> adoption.handle } }
        assertEquals(VaultFailureCode.BUSY, (second!!.exceptionOrNull() as VaultFailure).code)
        assertTrue(f.reviewScans.allowsCamera(first!!.getOrThrow()))
        assertEquals(1, f.native.scans)
        assertTrue(f.native.cancelledHandles.isEmpty())
    }

    @Test fun failedCameraRegistrationCleansExactScanAndReportsOnce() {
        for (throws in listOf(false, true)) {
            val f = fixture()
            f.existingVault()
            f.registerSucceeds = false
            f.registerThrows = throws
            val replies = mutableListOf<Result<String>>()
            f.reviewScans.start("ab".repeat(32)) { replies.add(it.map { adoption -> adoption.handle }) }
            f.scheduler.drain()
            f.success()
            assertEquals(VaultFailureCode.NATIVE, (replies.single().exceptionOrNull() as VaultFailure).code)
            acknowledgeReview(f)
            assertFalse(f.reviewScans.hasOwner)
            assertNull(f.native.activeScan)
            assertFalse(f.coordinator.isBusy)
            assertFalse(f.reviewScans.hasCleanupFault)
            assertEquals(0, f.sessions.resets)
        }
    }

    @Test fun nativeTimerCancelsUnattachedScanAndReviewedRequestAtOriginalDeadline() {
        for (reviewed in listOf(false, true)) {
            val f = fixture()
            f.existingVault()
            var result: Result<String>? = null
            f.reviewScans.start("ab".repeat(32)) { result = it.map { adoption -> adoption.handle } }
            f.scheduler.drain()
            f.success()
            val handle = result!!.getOrThrow()
            if (reviewed) {
                val camera = f.cameras.reserve(1, handle)!!
                assertTrue(f.reviewScans.completeReview(handle, reviewBinding(handle)) { f.cameras.complete(camera) })
            }
            f.scheduler.clock += 120_000
            assertFalse(f.reviewScans.allowsCamera(handle))
            f.scheduler.timers.first().fire()
            f.scheduler.drain()
            acknowledgeReview(f)
            assertFalse(f.reviewScans.hasOwner)
            assertNull(f.native.activeScan)
            assertEquals(1, f.revocations)
        }
    }

    @Test fun failedHandleDeliveryCancelsTransferredOwnerAndCamera() {
        val f = fixture()
        f.existingVault()
        var callbackCount = 0
        f.reviewScans.start("ab".repeat(32)) { result ->
            result.getOrThrow()
            callbackCount++
            throw IllegalStateException()
        }
        f.scheduler.drain()
        f.success()
        assertEquals(1, callbackCount)
        assertNull(f.native.activeScan)
        acknowledgeReview(f)
        assertFalse(f.reviewScans.hasOwner)
        assertFalse(f.reviewScans.hasCleanupFault)
        assertEquals(1, f.revocations)
        assertEquals(0, f.sessions.resets)
    }

    @Test fun nativeScanCleanupFaultBlocksRetryAfterTransfer() {
        val f = fixture()
        f.existingVault()
        var started: Result<String>? = null
        val id = "ab".repeat(32)
        f.reviewScans.start(id) { started = it.map { adoption -> adoption.handle } }
        f.scheduler.drain()
        f.success()
        assertTrue(started!!.isSuccess)
        f.native.cancelStatus = 9
        var cleanup: Result<Boolean>? = null
        assertTrue(f.reviewScans.cancel(id))
        f.reviewScans.acknowledgeHidden(id) { cleanup = it }
        assertEquals(VaultFailureCode.STORAGE, (cleanup!!.exceptionOrNull() as VaultFailure).code)
        assertTrue(f.reviewScans.hasCleanupFault)
        var retry: Result<String>? = null
        f.reviewScans.start("cd".repeat(32)) { retry = it.map { adoption -> adoption.handle } }
        assertEquals(VaultFailureCode.STORAGE, (retry!!.exceptionOrNull() as VaultFailure).code)
        assertNotNull(f.native.activeScan)
        assertEquals(0, f.sessions.resets)
    }

    @Test fun existingCameraOwnerRejectsProtectedScanWithoutInvalidatingAnything() {
        val f = fixture()
        f.existingVault()
        val handle = "ee".repeat(32)
        assertTrue(f.cameras.beginScan(handle, CameraPurpose.REQUEST_REVIEW))
        val camera = f.cameras.reserve(1, handle)!!
        var closes = 0
        assertTrue(f.cameras.attach(camera) { closes++ })
        var result: Result<String>? = null
        f.reviewScans.start("ab".repeat(32)) { result = it.map { adoption -> adoption.handle } }
        assertEquals(VaultFailureCode.BUSY, (result!!.exceptionOrNull() as VaultFailure).code)
        assertTrue(f.cameras.isActive(camera))
        assertEquals(0, closes)
        assertTrue(f.auth.prompts.isEmpty())
        assertEquals(0, f.native.scans)
        assertFalse(f.reviewScans.hasOwner)
    }

    @Test fun finalCameraHandoffFailureImmediatelyRetiresTheExactRequest() {
        for (deadline in listOf(false, true)) {
            val f = fixture()
            f.existingVault()
            var result: Result<String>? = null
            f.reviewScans.start("ab".repeat(32)) { result = it.map { adoption -> adoption.handle } }
            f.scheduler.drain()
            f.success()
            val handle = result!!.getOrThrow()
            val camera = f.cameras.reserve(1, handle)!!
            val completed = f.reviewScans.completeReview(handle, reviewBinding(handle)) {
                if (!deadline) false else {
                    assertTrue(f.cameras.complete(camera))
                    f.scheduler.clock += 120_000
                    true
                }
            }
            assertFalse(completed)
            assertNull(f.native.activeScan)
            assertFalse(f.cameras.hasOwner)
            acknowledgeReview(f)
            assertFalse(f.reviewScans.hasOwner)
            assertEquals(1, f.revocations)
            assertEquals(1, f.native.cancelledHandles.size)
            assertEquals(0, f.sessions.resets)
        }
    }

    @Test fun signingDisplayIsErasedImmediatelyOnStop() {
        val f = fixture()
        f.existingVault()
        f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000) { f.results.add(it.map { null }) }
        f.scheduler.drain()
        f.success()
        var displayed: ByteArray? = null
        f.coordinator.renderSigningResponse { displayed = it.getOrThrow() }
        f.scheduler.drain()
        f.coordinator.stop()
        assertTrue(displayed!!.all { it == 0.toByte() })
        f.scheduler.drain()
        assertEquals(1, f.results.size)
    }

    @Test fun oldCameraCannotReactivateAfterCustodyCompletes() {
        val f = fixture()
        val handle = "ab".repeat(32)
        assertTrue(f.cameras.beginScan(handle, CameraPurpose.REQUEST_REVIEW))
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
        assertEquals(VaultFailureCode.AUTHENTICATION_CANCELLED, f.failure())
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
        f.coordinator.exportAccount("01".repeat(32)) { f.results.add(it.map { pair -> pair.first }) }
        assertEquals(VaultFailureCode.STORAGE, (f.results.last().exceptionOrNull() as VaultFailure).code)
    }

    @Test fun unconfirmedAuthorizingLeaseAbortIsNotReportedAsCleanDenial() {
        val f = fixture()
        f.existingVault()
        f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000) { f.results.add(it.map { null }) }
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
        f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000) { f.results.add(it.map { null }) }
        f.scheduler.drain()
        f.success()
        f.sessions.abortThrows = true
        f.sessions.resetSucceeds = false
        var discarded: Result<Unit>? = null
        f.coordinator.discardResponse { discarded = it }
        f.scheduler.drain()
        assertEquals(VaultFailureCode.STORAGE, (discarded!!.exceptionOrNull() as VaultFailure).code)
        assertNull(f.results.single().getOrThrow())
        assertEquals(1, f.results.size)
        f.coordinator.exportAccount("01".repeat(32)) { f.results.add(it.map { pair -> pair.first }) }
        assertEquals(VaultFailureCode.STORAGE, (f.results.last().exceptionOrNull() as VaultFailure).code)
    }

    @Test fun ambiguousBeginBlocksRetryWithoutResettingAnUnknownOwner() {
        val f = fixture()
        f.existingVault()
        f.sessions.beginThrows = true
        f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000) { f.results.add(it.map { null }) }
        assertEquals(VaultFailureCode.STORAGE, f.failure())
        assertEquals(0, f.sessions.resets)
        assertTrue(f.sessions.hiddenOwner)
        assertFalse(f.coordinator.isBusy)
        f.sessions.beginThrows = false
        f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000) { f.results.add(it.map { null }) }
        f.scheduler.drain()
        assertEquals(VaultFailureCode.STORAGE, (f.results.last().exceptionOrNull() as VaultFailure).code)
        assertTrue(f.auth.prompts.isEmpty())
        assertEquals(1, f.sessions.begins)
    }

    @Test fun unconfirmedFailedBeginReportsStorageFaultAndBlocksCustody() {
        val f = fixture()
        f.sessions.beginThrows = true
        f.sessions.resetSucceeds = false
        f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000) { f.results.add(it.map { null }) }
        assertEquals(VaultFailureCode.STORAGE, f.failure())
        assertTrue(f.sessions.hiddenOwner)
        f.coordinator.exportAccount("01".repeat(32)) { f.results.add(it.map { pair -> pair.first }) }
        assertEquals(VaultFailureCode.STORAGE, (f.results.last().exceptionOrNull() as VaultFailure).code)
        assertEquals(1, f.sessions.begins)
        assertEquals(0, f.sessions.resets)
    }

    @Test fun knownBeginRejectionsPreserveOtherNativeOwnershipAndReleaseTheTicket() {
        for ((status, code) in listOf(1 to VaultFailureCode.INVALID_INPUT, 2 to VaultFailureCode.NATIVE,
            3 to VaultFailureCode.BINDING_MISMATCH, 4 to VaultFailureCode.BUSY,
            5 to VaultFailureCode.EXPIRED, 7 to VaultFailureCode.UNAVAILABLE)) {
            val f = fixture()
            f.existingVault()
            f.sessions.hiddenOwner = true
            f.sessions.beginRejection = status
            f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000) { f.results.add(it.map { null }) }
            assertEquals(code, f.failure())
            assertEquals(0, f.sessions.resets)
            assertTrue(f.sessions.hiddenOwner)
            assertFalse(f.coordinator.hasCleanupFault)
            assertFalse(f.coordinator.isBusy)
            assertTrue(f.auth.prompts.isEmpty())
            f.sessions.beginRejection = null
            f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000) { f.results.add(it.map { null }) }
            f.scheduler.drain()
            f.success()
            assertTrue(f.results.last().isSuccess)
        }
    }

    @Test fun invalidSigningDeadlineOrBindingDoesNotBeginOrPrompt() {
        for (remaining in listOf(-1L, 0L, 120_001L, Long.MAX_VALUE - 100)) {
            val f = fixture()
            f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + remaining) { f.results.add(it.map { null }) }
            assertEquals(VaultFailureCode.EXPIRED, f.failure())
            assertEquals(0, f.sessions.begins)
            assertTrue(f.auth.prompts.isEmpty())
            assertFalse(f.coordinator.isBusy)
        }
        for (size in listOf(0, 127, 129)) {
            val f = fixture()
            f.coordinator.finishSigning(ByteArray(size), f.scheduler.now() + 50) { f.results.add(it.map { null }) }
            assertEquals(VaultFailureCode.NATIVE, f.failure())
            assertEquals(0, f.sessions.begins)
            assertEquals(0, f.sessions.resets)
        }
    }

    @Test fun originalSigningDeadlineExpiresDuringAuthenticationWithoutUiTimer() {
        val f = fixture()
        f.existingVault()
        val deadline = f.scheduler.now() + 50
        f.coordinator.finishSigning(ByteArray(128), deadline) { f.results.add(it.map { null }) }
        f.scheduler.drain()
        assertEquals(50L, f.scheduler.timers.single().milliseconds)
        f.scheduler.clock = deadline
        f.success()
        assertEquals(VaultFailureCode.EXPIRED, f.failure())
        assertEquals(0, f.native.signatures)
        assertEquals(1, f.sessions.abortedLeases.size)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun responseAfterOriginalSigningDeadlineIsWithheldWithoutUiTimer() {
        val f = fixture()
        f.existingVault()
        val deadline = f.scheduler.now() + 50
        f.coordinator.finishSigning(ByteArray(128), deadline) { f.results.add(it.map { null }) }
        f.scheduler.drain()
        f.auth.prompts.single().let { it.success(it.cipher) }
        f.scheduler.workerOne()
        assertEquals(1, f.native.signatures)
        assertTrue(f.results.isEmpty())
        f.scheduler.clock = deadline
        f.scheduler.drain()
        assertEquals(VaultFailureCode.EXPIRED, f.failure())
        assertEquals(1, f.sessions.abortedLeases.size)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun invalidNativeLeaseIsNotMisreportedAsExpiry() {
        val f = fixture()
        f.existingVault()
        f.sessions.leaseStatus = 6
        f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000) { f.results.add(it.map { null }) }
        f.scheduler.drain()
        assertEquals(VaultFailureCode.NATIVE, f.failure())
        assertTrue(f.auth.prompts.isEmpty())
    }

    @Test fun cancelledCreationAuthenticationRetainsTheExactBoundedPreAuthOwner() {
        for (restored in listOf(false, true)) for (code in listOf(VaultFailureCode.CANCELLED,
            VaultFailureCode.AUTHENTICATION_FAILED, VaultFailureCode.AUTHENTICATION_LOCKED,
            VaultFailureCode.AUTHENTICATION_TIMEOUT, VaultFailureCode.AUTHENTICATION_UNAVAILABLE)) {
            val f = fixture()
            val deadline = f.scheduler.now() + 300_000
            if (restored) f.coordinator.completeRestoredDraft(AndroidVaultProfile.STRONGBOX, byteArrayOf(49,50,51,52,53,54),
                ByteArray(32) { 7 }, deadline, f::creationRetry) { f.results.add(it) } else f.create()
            f.scheduler.drain()
            val timer = f.scheduler.timers.single()
            val first = f.auth.prompts.single()
            first.failure(code)
            f.scheduler.drain()
            assertTrue(f.results.isEmpty())
            assertTrue(f.coordinator.isBusy)
            assertEquals(code.authenticationOutcome(), f.creationRetries.single().first)
            assertEquals(0, f.native.confirmations)
            assertEquals(0, f.native.restores)
            assertEquals(0, f.keys.deleted)
            assertFalse(timer.cancelled)
            f.scheduler.clock += 1_000
            val retry = f.creationRetries.single().second
            assertTrue(retry())
            assertEquals(2, f.auth.prompts.size)
            assertSame(first.cipher, f.auth.prompts.last().cipher)
            assertSame(timer, f.scheduler.timers.single())
            first.queuedSuccess(first.cipher)
            first.queuedFailure(VaultFailureCode.CANCELLED)
            assertTrue(f.results.isEmpty())
            assertEquals(1, f.creationRetries.size)
            f.auth.prompts.last().let { it.success(it.cipher) }
            f.scheduler.drain()
            assertTrue(f.results.single().isSuccess)
            assertEquals(if (restored) 0 else 1, f.native.confirmations)
            assertEquals(if (restored) 1 else 0, f.native.restores)
            assertFalse(retry())
        }
    }

    @Test fun reconciledCreationPrecommitFailureRetainsDraftForFreshProtectedRetry() {
        val f = fixture()
        f.retryableCreationFailures = 1
        f.create()
        f.scheduler.drain()
        f.success()

        assertTrue(f.results.isEmpty())
        assertTrue(f.coordinator.isBusy)
        assertEquals(1, f.creationPrepareCount)
        assertEquals(VaultFailureCode.STORAGE, f.creationRetries.single().first)
        assertTrue(f.sessions.abortedDrafts.isEmpty())

        assertTrue(f.creationRetries.single().second())
        f.scheduler.drain()
        assertEquals(2, f.creationPrepareCount)
        assertEquals(2, f.auth.prompts.size)
        f.success()

        assertTrue(f.results.single().isSuccess)
        assertTrue(f.sessions.abortedDrafts.isEmpty())
        assertEquals(1, f.native.confirmations)
    }

    @Test fun creationRetryActionsAreBoundToTheirExactPromptAttempt() {
        val f = fixture(); f.create(); f.scheduler.drain()
        f.auth.prompts.single().failure(VaultFailureCode.CANCELLED)
        val oldRetry = f.creationRetries.single().second
        assertTrue(oldRetry())
        f.auth.prompts.last().failure(VaultFailureCode.AUTHENTICATION_FAILED)
        val currentRetry = f.creationRetries.last().second
        assertFalse(oldRetry())
        assertEquals(2, f.auth.prompts.size)
        assertTrue(currentRetry())
        assertEquals(3, f.auth.prompts.size)
        f.coordinator.cancel(); f.scheduler.drain()
        assertFalse(currentRetry())
        assertEquals(0, f.native.confirmations)
    }

    @Test fun creationRetryCannotExtendTheOriginalDeadlineOrReviveAfterBackground() {
        for (expired in listOf(false, true)) {
            val f = fixture(); f.create(); f.scheduler.drain()
            val first = f.auth.prompts.single()
            first.failure(VaultFailureCode.CANCELLED)
            f.scheduler.drain()
            val retry = f.creationRetries.single().second
            if (expired) f.scheduler.clock += 300_000 else f.coordinator.pause()
            assertFalse(retry())
            first.queuedSuccess(first.cipher)
            f.scheduler.drain()
            assertTrue(f.results.single().isFailure)
            if (expired) assertEquals(VaultFailureCode.EXPIRED, f.failure())
            assertEquals(0, f.native.confirmations)
            assertEquals(0, f.native.restores)
            assertFalse(f.blobs.contains())
            assertFalse(f.coordinator.isBusy)
            assertEquals(1, f.auth.prompts.size)
        }
    }

    @Test fun creationPromptCleanupUncertaintyBlocksRetryAndPersistence() {
        val f = fixture(); f.create(); f.scheduler.drain()
        val prompt = f.auth.prompts.single()
        prompt.throwOnClose = true
        prompt.failure(VaultFailureCode.CANCELLED)
        f.scheduler.drain()
        assertEquals(VaultFailureCode.STORAGE, f.failure())
        assertTrue(f.coordinator.hasCleanupFault)
        assertTrue(f.creationRetries.isEmpty())
        assertEquals(0, f.native.confirmations)
        prompt.queuedSuccess(prompt.cipher)
        assertEquals(0, f.native.confirmations)
    }

    @Test fun expiredSigningAuthenticationCannotReturnARecoverableReasonWithoutRollback() {
        for (round in listOf(false, true)) {
            val f = fixture(); f.existingVault()
            val results = mutableListOf<Result<ByteArray>>()
            val deadline = f.scheduler.now() + 120_000
            if (round) f.coordinator.finishRound("ab".repeat(32), ByteArray(32) { 7 }, ByteArray(32) { 8 },
                ByteArray(32) { 9 }, deadline, results::add)
            else f.coordinator.finish("ab".repeat(32), SharedSpendProfile.SHARED_SPEND,
                ByteArray(32) { 8 }, deadline, results::add)
            f.scheduler.drain()
            f.scheduler.clock = deadline
            f.auth.prompts.single().failure(VaultFailureCode.AUTHENTICATION_TIMEOUT)
            f.scheduler.drain()
            assertEquals(VaultFailureCode.EXPIRED, (results.single().exceptionOrNull() as VaultFailure).code)
            assertTrue(f.sharedSpendRollbacks.isEmpty())
            assertTrue(f.native.roundRollbacks.isEmpty())
            assertEquals(0, f.native.spendSignatures)
            assertEquals(0, f.native.roundFinishes)
        }
    }

    @Test fun signingAuthenticationReasonsAreReturnedOnlyAfterExactRollback() {
        for (code in listOf(VaultFailureCode.AUTHENTICATION_FAILED, VaultFailureCode.AUTHENTICATION_LOCKED,
            VaultFailureCode.AUTHENTICATION_TIMEOUT, VaultFailureCode.AUTHENTICATION_UNAVAILABLE)) {
            val f = fixture(); f.existingVault()
            val results = mutableListOf<Result<ByteArray>>()
            f.coordinator.finish("ab".repeat(32), SharedSpendProfile.SHARED_SPEND,
                ByteArray(32) { 8 }, f.scheduler.now() + 120_000, results::add)
            f.scheduler.drain()
            f.auth.prompts.single().failure(code)
            assertTrue(results.isEmpty())
            f.scheduler.drain()
            assertEquals(code, (results.single().exceptionOrNull() as VaultFailure).code)
            assertEquals(1, f.sharedSpendRollbacks.size)
            assertTrue(f.sharedSpendAborts.isEmpty())
            assertEquals(0, f.native.spendSignatures)
        }
    }

    @Test fun originalRecoveryDeadlineIsEnforcedWithoutWaitingForUiTimer() {
        val f = fixture()
        val deadline = f.scheduler.now() + 50
        assertTrue(f.coordinator.createConfirmedDraft(AndroidVaultProfile.STRONGBOX, byteArrayOf(49,50,51,52,53,54),
            ByteArray(32), ByteArray(6), deadline, f::creationRetry) { f.results.add(it) })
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
        f.coordinator.createConfirmedDraft(AndroidVaultProfile.STRONGBOX, byteArrayOf(49,50,51,52,53,54),
            ByteArray(32), ByteArray(6), deadline, f::creationRetry) { f.results.add(it) }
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
        f.coordinator.finishSigning(ByteArray(128), f.scheduler.now() + 120_000) { f.results.add(it.map { null }) }
        f.scheduler.drain()
        f.success()
        var displayed: ByteArray? = null
        f.coordinator.renderSigningResponse { displayed = it.getOrThrow() }
        f.scheduler.drain()
        val draft = SyntheticRecoveryNative()
        val recovery = AndroidRecoverySession(draft, { f.scheduler.now() }, AndroidRecoverySession.Mode.CREATE)
        recovery.beginConfirmation()
        repeat(3) { index -> draft.dictionaryWords[index].forEach(recovery::type); recovery.select(index) }
        assertEquals(AndroidRecoverySession.BackupCheck.MATCHED, recovery.checkConfirmation())
        val submission = AndroidRecoverySubmission(recovery, AndroidVaultProfile.STRONGBOX, f.coordinator, f::creationRetry)
        var result: Result<Unit>? = null
        submission.submit(byteArrayOf(49,50,51,52,53,54)) { result = it; submission.cancel { assertTrue(it.isSuccess) } }
        assertEquals(VaultFailureCode.BUSY, (result!!.exceptionOrNull() as VaultFailure).code)
        assertTrue(f.coordinator.isBusy)
        assertTrue(displayed!!.any { it != 0.toByte() })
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
        assertEquals(AndroidRecoverySession.BackupCheck.MATCHED, recovery.checkConfirmation())
        return AndroidRecoverySubmission(recovery, AndroidVaultProfile.STRONGBOX, f.coordinator, f::creationRetry)
    }

    @Test fun recoveryCancelWaitsForQueuedPreparationAndRejectsReplacementUntilClean() {
        val f = fixture()
        val submission = submission(f)
        val terminal = mutableListOf<Result<Unit>>()
        submission.submit(byteArrayOf(49,50,51,52,53,54)) { fail("Cancelled recovery must use its cleanup completion") }
        submission.cancel { terminal.add(it) }
        assertTrue(terminal.isEmpty())
        assertTrue(f.coordinator.isBusy)
        var rejected: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
        f.coordinator.exportAccount("01".repeat(32)) { rejected = it }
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
        submission.submit(byteArrayOf(49,50,51,52,53,54)) { fail("Cancelled recovery must use its cleanup completion") }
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
        f.coordinator.exportAccount("01".repeat(32)) { f.results.add(it.map { pair -> pair.first }) }
        assertEquals(VaultFailureCode.STORAGE, f.failure())
    }

    @Test fun recoveryAuthenticationCancelReportsUnconfirmedAbortAndResetOnce() {
        val f = fixture()
        val submission = submission(f)
        val terminal = mutableListOf<Result<Unit>>()
        submission.submit(byteArrayOf(49,50,51,52,53,54)) { fail("Cancelled recovery must use its cleanup completion") }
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
        f.coordinator.exportAccount("01".repeat(32)) { f.results.add(it.map { pair -> pair.first }) }
        assertEquals(VaultFailureCode.STORAGE, f.failure())
    }
}

/** Existing single-record storage fixtures exercise generic coordinator ownership only.
 * This adapter is excluded from the production APK; it cannot provide multi-wallet auth. */
private fun AndroidVaultStore.coordinatorFixture():VaultProtectedStore {
    val record=this
    return object:VaultProtectedStore {
        override fun prepareCreation(profile:AndroidVaultProfile,passcode:ByteArray)=record.prepareCreation(profile)
        override fun preparePhraseReveal(handle:ByteArray)=record.preparePhraseReveal(handle)
        override fun prepareSigning(lease:ByteArray)=record.prepareSigning(lease)
        override fun prepareSharedSpendSigning(lease:ByteArray)=record.prepareSharedSpendSigning(lease)
        override fun prepareIndependentBatchSigning(lease:ByteArray)=record.prepareIndependentBatchSigning(lease)
        override fun prepareRoundSigning(lease:ByteArray,terminal:ByteArray,onPublished:()->Unit)=record.prepareRoundSigning(lease,terminal,onPublished)
        override fun prepareNetworkEntry(token:ByteArray)=record.prepareNetworkEntry(token)
        override fun prepareViewingInstall(token:ByteArray)=record.prepareViewingInstall(token)
        override fun preparePassphraseOpen(token:ByteArray)=record.preparePassphraseOpen(token)
        override fun preparePresentation(name:ByteArray,avatar:Int,session:ByteArray):VaultProtectedRead=error("No multi-wallet operation in single-record fixture")
        override fun prepareWalletAction(kind:Int,passcode:ByteArray,authorization:ByteArray):VaultProtectedRead=error("No multi-wallet operation in single-record fixture")
    }
}
