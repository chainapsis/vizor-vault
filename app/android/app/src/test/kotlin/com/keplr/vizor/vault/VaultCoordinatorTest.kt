package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.nio.file.Path
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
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
    var inlineWork = false
    override fun now() = clock
    private var isMain = true

    override fun requireMain() { check(isMain) }
    override fun worker(body: () -> Unit) {
        if (rejectNextWorker) { rejectNextWorker = false; throw IllegalStateException() }
        if (inlineWork) {
            val previous = isMain
            isMain = false
            try { body() } finally { isMain = previous }
        } else workers.addLast(body)
    }
    override fun main(body: () -> Unit) { if (inlineWork) mainNow(body) else mains.addLast(body) }
    override fun timeout(milliseconds: Long, body: () -> Unit): AutoCloseable = Timer(milliseconds, body).also { timers.add(it) }
    fun workerOne() {
        isMain = false
        try { workers.removeFirst().invoke() } finally { isMain = true }
    }
    fun takeWorker(): () -> Unit = workers.removeFirst()
    fun mainOne() { mains.removeFirst().invoke() }
    fun until(predicate: () -> Boolean) {
        repeat(100) {
            if (predicate()) return
            if (workers.isNotEmpty()) workerOne()
            else if (mains.isNotEmpty()) mainOne()
            else error("No queued work before expected boundary")
        }
        error("Expected coordinator boundary did not arrive")
    }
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

private class TestWalletPasscodePresenter : WalletPasscodePresenter {
    private var attempt: ((ByteArray, (Result<ByteArray?>) -> Unit) -> Unit)? = null
    private var completed: ((Result<ByteArray?>) -> Unit)? = null
    var automaticAccount = true
    val presentations = mutableListOf<WalletPinAuthorizationDetail>()

    override fun present(
        authorizationDetail: WalletPinAuthorizationDetail,
        presentationOwner: WalletPasscodePresentationOwner,
        attempt: (ByteArray, (Result<ByteArray?>) -> Unit) -> Unit,
        completed: (Result<ByteArray?>) -> Unit,
    ): WalletCredentialHandle {
        this.attempt = attempt
        this.completed = completed
        presentations += authorizationDetail
        if (authorizationDetail == WalletPinAuthorizationDetail.Account && automaticAccount) submit()
        return object : WalletCredentialHandle {
            override fun close() {
                this@TestWalletPasscodePresenter.attempt = null
                this@TestWalletPasscodePresenter.completed = null
            }
            override fun prepareBiometrics(ready: (Boolean) -> Unit) = ready(true)
        }
    }

    fun submit() {
        val currentAttempt = checkNotNull(attempt)
        val currentCompletion = checkNotNull(completed)
        currentAttempt(byteArrayOf(49, 50, 51, 52, 53, 54)) { result ->
            attempt = null
            completed = null
            currentCompletion(result)
        }
    }

    fun captureAttempt() = checkNotNull(attempt)

    fun fail(code: VaultFailureCode, cancelledByUser: Boolean = false) {
        val currentCompletion = checkNotNull(completed)
        attempt = null
        completed = null
        currentCompletion(Result.failure(VaultFailure(code, cancelledByUser = cancelledByUser)))
    }

    val pending get() = attempt != null
}

private class TestWalletBiometricPresenter : WalletBiometricPresenter {
    var policy = WalletSigningPolicy.CREDENTIAL
    override fun captureSigningAuthorization() = WalletSigningAuthorization(null, policy)
    private var completed: ((AndroidVaultBiometrics.Outcome) -> Unit)? = null
    override fun isConfigured(binding: WalletCredentialBinding) = true
    override fun present(
        binding: WalletCredentialBinding,
        completed: (AndroidVaultBiometrics.Outcome) -> Unit,
    ): AutoCloseable {
        this.completed = completed
        return AutoCloseable { this.completed = null }
    }

    fun complete(outcome: AndroidVaultBiometrics.Outcome) {
        val callback = checkNotNull(completed)
        completed = null
        callback(outcome)
    }

    val pending get() = completed != null
}

// Test source only. The callback deliberately exposes race orderings that an
// OS prompt may create, without making any hardware-authentication claim.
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
    val selectedCloseAttempts = mutableListOf<Unit>()
    var passphraseCloseCommitStatus = 0
    var passphraseCloseCommits = 0
    var closeReceiptStatus: Int? = null
    var passphraseKind = 1
    var passphraseStatusThrows = false
    var passphraseStatusQueries = 0
    val passphraseInputs = mutableListOf<Pair<ByteArray, ByteArray>>()
    val passphraseBorrows = mutableListOf<ByteBuffer>()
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
        passphraseBorrows.add(first.duplicate())
        passphraseBorrows.add(confirmation.duplicate())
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
    private var closeBegun = false
    private val transitions = TestSessionDriver().also { driver ->
        driver.closeHasContext = { passphraseCloseBeginStatus == 0 }
        driver.closeStep = {
            if (!closeBegun) {
                beforePassphraseClose()
                closeBegun = true
                selectedCloseAttempts.add(Unit)
            }
            when {
                passphraseCloseBeginPacketOverride != null -> 9
                passphraseCloseBeginStatus == 15 -> 0
                passphraseCloseBeginStatus != 0 -> 9
                else -> {
                    passphraseCloseCommits++
                    passphraseCloseCommitStatus
                }
            }
        }
    }
    override fun sessionTransition(command: Int, nowMs: Long, ticket: Long): SessionTransitionResult {
        if (command == SessionCommand.CLOSE_STEP) closeReceiptStatus?.let {
            return SessionTransitionResult(it, 0, ticket)
        }
        if (command == SessionCommand.CLOSE_REQUEST &&
            !transitions.call(SessionCommand.STATE, nowMs, 0).closePending) closeBegun = false
        return transitions.call(command, nowMs, ticket)
    }
    override fun passphraseStatus(): ByteArray {
        passphraseStatusQueries++
        if (passphraseStatusThrows) throw IllegalStateException()
        return ByteBuffer.allocate(16).putInt(0).putInt(passphraseKind).putLong(1).array()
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

class VaultCoordinatorTest {
    @Test fun extraWordFlutterOwnerConsumesCapabilitiesAndWipesDirectBorrowsOnRetry() {
        val f = fixture(); f.existingVault()
        f.sessions.passphraseSubmitStatus = 16
        val id = "ab".repeat(32)
        var terminal: Result<Unit>? = null
        val owner = ExtraWordInputOwner(id, f.coordinator, { true }) { terminal = it }
        var admitted: Map<String, Any?>? = null
        owner.begin { admitted = it }
        val firstToken = (admitted!!["token"] as ByteArray)
        var retry: Map<String, Any?>? = null
        val primary = " public café ".encodeToByteArray()
        val confirmation = "public".encodeToByteArray()
        val fields = mapOf("token" to firstToken, "primary" to primary, "confirmation" to confirmation)
        owner.submit(fields) { retry = it }
        f.scheduler.drain()
        assertEquals("mismatch", retry!!["feedback"])
        assertTrue(f.sessions.passphraseBorrows.all { it.isZeroedDirectBuffer() })
        assertArrayEquals(primary, f.sessions.passphraseInputs.single().first)
        assertArrayEquals(confirmation, f.sessions.passphraseInputs.single().second)
        var replay: Map<String, Any?>? = null
        owner.submit(fields) { replay = it }
        assertEquals("failed", replay!!["status"])
        assertEquals(1, f.sessions.passphraseInputs.size)
        assertFalse(firstToken.contentEquals(retry!!["token"] as ByteArray))
        firstToken.fill(0); (retry!!["token"] as ByteArray).fill(0)
        primary.fill(0); confirmation.fill(0)
        owner.close(); f.scheduler.drain()
        assertEquals(VaultFailureCode.CANCELLED, (terminal!!.exceptionOrNull() as VaultFailure).code)
        assertFalse(owner.hasWork)
        assertEquals(1, f.sessions.passphraseCancels)
    }

    @Test fun extraWordFlutterOwnerRejectsOversizeBeforeRustAndRetainsTerminalForAwait() {
        val f = fixture(); f.existingVault()
        val id = "bc".repeat(32)
        val owner = ExtraWordInputOwner(id, f.coordinator, { true }) {}
        var admitted: Map<String, Any?>? = null
        owner.begin { admitted = it }
        val capability = admitted!!["token"] as ByteArray
        var rejected: Map<String, Any?>? = null
        owner.submit(mapOf("token" to capability, "primary" to ByteArray(257), "confirmation" to ByteArray(1))) { rejected = it }
        f.scheduler.drain()
        assertEquals("failed", rejected!!["status"])
        assertTrue(f.sessions.passphraseInputs.isEmpty())
        assertEquals(0, f.sessions.passphraseBegins)
        assertEquals(0, f.sessions.passphraseCancels)
        var terminal: Map<String, Any?>? = null
        owner.awaitOpened { terminal = it }
        assertEquals("cancelled", terminal!!["status"])
        capability.fill(0)
    }

    @Test fun extraWordFlutterOwnerStartsRustOnlyAfterLongInputAndKeepsFiniteAction() {
        val f = fixture(); f.existingVault()
        val owner = ExtraWordInputOwner("ca".repeat(32), f.coordinator, { true }) {}
        var input: Map<String, Any?>? = null
        owner.begin { input = it }
        f.scheduler.clock += 901_000
        assertEquals(0, f.sessions.passphraseBegins)
        assertTrue(f.scheduler.timers.isEmpty())
        var submitted: Map<String, Any?>? = null
        owner.submit(mapOf("token" to input!!["token"], "primary" to byteArrayOf(97),
            "confirmation" to byteArrayOf(97))) { submitted = it }
        assertEquals("accepted", submitted!!["status"])
        assertEquals(1, f.sessions.passphraseBegins)
        assertEquals(120_000, f.scheduler.timers.single().milliseconds)
        f.scheduler.drain()
        var terminal: Map<String, Any?>? = null
        owner.awaitOpened { terminal = it }
        assertEquals("opened", terminal!!["status"])
        (input!!["token"] as ByteArray).fill(0)
    }

    @Test fun extraWordFlutterOwnerStillExpiresSubmittedWorkAndDrainsRust() {
        val f = fixture(); f.existingVault()
        val owner = ExtraWordInputOwner("da".repeat(32), f.coordinator, { true }) {}
        var input: Map<String, Any?>? = null
        owner.begin { input = it }
        owner.submit(mapOf("token" to input!!["token"], "primary" to byteArrayOf(97),
            "confirmation" to byteArrayOf(97))) {}
        f.scheduler.clock += 120_001
        f.scheduler.timers.single().fire()
        f.scheduler.drain()
        var terminal: Map<String, Any?>? = null
        owner.awaitOpened { terminal = it }
        assertEquals("vault_expired", terminal!!["code"])
        assertEquals(1, f.sessions.passphraseCancels)
        assertFalse(f.coordinator.isBusy)
        (input!!["token"] as ByteArray).fill(0)
    }

    @Test fun typedLocalRefusalsRetainTheirCauseAcrossNativePackets() {
        val cases = mapOf(
            1 to VaultFailureCode.INVALID_INPUT, 3 to VaultFailureCode.BINDING_MISMATCH,
            8 to VaultFailureCode.SIGNING_FAILED, 11 to VaultFailureCode.NETWORK_MISMATCH,
            13 to VaultFailureCode.RESOURCE_LIMIT, 19 to VaultFailureCode.UNSUPPORTED_ADDRESS,
            27 to VaultFailureCode.EXTERNAL_SAPLING_RECIPIENT,
            28 to VaultFailureCode.ORCHARD_INFLOW,
            29 to VaultFailureCode.SAPLING_NEW_FUNDS,
            31 to VaultFailureCode.EXPIRY_OUT_OF_RANGE,
            20 to VaultFailureCode.CONSENSUS_BRANCH_EXPIRY,
            21 to VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED,
            22 to VaultFailureCode.UNSUPPORTED_REQUEST, 23 to VaultFailureCode.UNSUPPORTED_VERSION,
        )
        for ((status, code) in cases) {
            assertEquals(code, unifiedFailure(status))
            assertEquals(code, VaultBeginRejection(status).code)
            val product = ByteBuffer.allocate(4).putInt(status).array()
            val productFailure = runCatching { consumeNativeProductPacket(product, 1024) }
                .exceptionOrNull() as VaultFailure
            assertEquals(code, productFailure.code)
            assertTrue(product.all { it == 0.toByte() })
            val account = ByteBuffer.allocate(12).putInt(status).array()
            val failure = runCatching { consumeNativeAccountDisplayPacket(account) }.exceptionOrNull() as VaultFailure
            assertEquals(code, failure.code)
            assertTrue(account.all { it == 0.toByte() })
        }
    }

    @Test fun closedRoundContinuationSurvivesBeginAndReviewPacketsWithoutAnyAuthority() {
        val expected = VaultFailureCode.ROUND_CONTINUATION_UNAVAILABLE
        assertEquals(expected, VaultBeginRejection(26).code)
        val begin = ByteBuffer.allocate(36).putInt(26).array()
        assertEquals(expected, (runCatching { consumeNativeBeginPacket(begin) }
            .exceptionOrNull() as VaultBeginRejection).code)
        assertTrue(begin.all { it == 0.toByte() })
        val packet = ByteBuffer.allocate(4).putInt(26).array()
        assertEquals(expected, (runCatching { consumeNativeProductPacket(packet, 1024) }
            .exceptionOrNull() as VaultFailure).code)
        assertTrue(packet.all { it == 0.toByte() })
    }

    @Test fun productPacketRequiresABoundedBodyAndErasesEveryInput() {
        val body = byteArrayOf(1, 2, 3)
        val valid = ByteBuffer.allocate(4 + body.size).putInt(0).put(body).array()
        val decoded = consumeNativeProductPacket(valid, 3)
        assertArrayEquals(body, decoded)
        assertTrue(valid.all { it == 0.toByte() })
        decoded.fill(0)

        for (invalid in listOf(
            byteArrayOf(),
            ByteBuffer.allocate(4).putInt(0).array(),
            ByteBuffer.allocate(8).putInt(0).putInt(1).array(),
            ByteBuffer.allocate(5).putInt(7).put(1).array(),
        )) {
            val failure = runCatching { consumeNativeProductPacket(invalid, 3) }
                .exceptionOrNull() as VaultFailure
            assertEquals(VaultFailureCode.NATIVE, failure.code)
            assertTrue(invalid.all { it == 0.toByte() })
        }
    }

    @get:Rule val temporary = TemporaryFolder()

    private class Fixture(
        path: Path,
        decrypt: (Cipher, ByteArray) -> ByteArray = { cipher, ciphertext -> cipher.doFinal(ciphertext) },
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
        val sessions = SyntheticVaultSessions()
        val passcodePresenter = TestWalletPasscodePresenter()
        val biometricPresenter = TestWalletBiometricPresenter()
        var accountCredentialComparisons = 0
        var accountAuthorizationCommits = 0
        var networkCredentialComparisons = 0
        var networkAuthorizationCommits = 0
        var roundAuthorization: VaultSelectedRead? = null
        var pqAddressRead: VaultSelectedAuthorization? = null
        val pqAddressOperations = mutableListOf<ByteArray>()
        var pqAccountRead: VaultSelectedAuthorization? = null
        val pqAccountOperations = mutableListOf<ByteArray>()
        var walletCredentialAction: VaultCredentialAction? = null
        var walletCredentialActionFactory: ((Int, ByteArray, ByteArray) -> VaultProtectedRead)? = null
        val admission = AndroidRustAdmission()
        val cameras = CameraAdmissionRegistry()
        var retryableCreationFailures = 0
        var reportDurableCreation = false
        var creationPrepareCount = 0
        var setupProbe: ((ByteArray) -> ByteArray)? = null
        var authorizedCreationOverride: ((ByteArray) -> VaultProtectedCreation)? = null
        val releasedSetupGrants = mutableListOf<ByteArray>()
        val sharedSpendAborts = mutableListOf<ByteArray>()
        val coordinator: AndroidVaultCoordinator = AndroidVaultCoordinator(
            store = { exact ->
                check(exact === owner)
                val base = store.coordinatorFixture()
                object : VaultProtectedStore by base {
                    override fun prepareNetworkSwitchAuthorization(token: ByteArray): VaultSelectedAuthorization {
                        check(token.size == 32 && token.any { it != 0.toByte() })
                        return object : VaultSelectedAuthorization {
                            override fun prepareWithCredential(credential: ByteArray,
                                lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket): VaultCredentialAttempt {
                                lifetime.requireActive(ticket)
                                networkCredentialComparisons++
                                return object : VaultCredentialAttempt {
                                    override val binding = WalletCredentialBinding(WalletCredentialMethod.PIN, ByteArray(16) { 3 })
                                    override fun commit(lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket): ByteArray {
                                        lifetime.requireActive(ticket)
                                        networkAuthorizationCommits++
                                        return ByteArray(0)
                                    }
                                    override fun close() = binding.close()
                                }
                            }
                            override fun close() = Unit
                        }
                    }
                    override fun prepareAccountDisclosureAuthorization(lease: ByteArray): VaultSelectedAuthorization {
                        check(lease.contentEquals(sessions.exportTokens.last()))
                        return object : VaultSelectedAuthorization {
                            override fun prepareWithCredential(
                                credential: ByteArray,
                                lifetime: AndroidVaultLifetime,
                                ticket: AndroidVaultLifetime.Ticket,
                            ): VaultCredentialAttempt {
                                lifetime.requireActive(ticket)
                                accountCredentialComparisons++
                                return object : VaultCredentialAttempt {
                                    override val binding = WalletCredentialBinding(WalletCredentialMethod.PIN, ByteArray(16) { 3 })
                                    override fun commit(lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket): ByteArray {
                                        lifetime.requireActive(ticket)
                                        accountAuthorizationCommits++
                                        return ByteArray(0)
                                    }
                                    override fun close() = binding.close()
                                }
                            }
                            override fun close() = Unit
                        }
                    }
                    override fun prepareRoundSigning(lease: ByteArray, terminal: ByteArray, onPublished: () -> Unit): VaultProtectedRead =
                        roundAuthorization ?: base.prepareRoundSigning(lease, terminal, onPublished)
                    override fun preparePqReceiveAddress(operation: ByteArray): VaultSelectedAuthorization {
                        pqAddressOperations.add(operation.copyOf())
                        return pqAddressRead ?: base.preparePqReceiveAddress(operation)
                    }
                    override fun preparePqAccountQr(operation: ByteArray): VaultSelectedAuthorization {
                        pqAccountOperations.add(operation.copyOf())
                        return pqAccountRead ?: base.preparePqAccountQr(operation)
                    }
                    override fun prepareAuthorizedCreation(authorization: ByteArray): VaultProtectedCreation =
                        authorizedCreationOverride?.invoke(authorization) ?: base.prepareAuthorizedCreation(authorization)

                    override fun prepareCreation(
                        profile: AndroidVaultProfile,
                        passcode: ByteArray
                    ): VaultProtectedCreation {
                        creationPrepareCount++
                        val original = base.prepareCreation(profile, passcode)
                        val prepared = object : VaultProtectedCreation by original {
                            override val durableMutation get() = original.durableMutation || reportDurableCreation && blobs.contains()
                        }
                        setupProbe?.let { probe ->
                            return object : VaultProtectedCreation by prepared {
                                override fun authorizeSetupPIN(
                                    lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket,
                                ): ByteArray {
                                    lifetime.requireActive(ticket)
                                    return probe(passcode)
                                }
                            }
                        }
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

                    override fun prepareWalletAction(
                        kind: Int,
                        passcode: ByteArray,
                        authorization: ByteArray,
                    ): VaultProtectedRead = walletCredentialActionFactory?.invoke(kind, passcode, authorization)
                        ?: walletCredentialAction
                        ?: base.prepareWalletAction(kind, passcode, authorization)
                }
            },
            admission = admission,
            scheduler = scheduler,
            sessions = sessions,
            owner = { owner },
            onCustodyAdmission = { cameras.invalidate()?.invoke() },
            nativeAccess = native,
            walletAuthorizationCancel = { token ->
                if (setupProbe == null) WalletNative.cancel(token)
                else { releasedSetupGrants.add(token.copyOf()); true }
            },
            passcodePresenter = passcodePresenter,
            biometricPresenter = biometricPresenter,
        )
        var foreground = true
        var registerSucceeds = true
        var registerThrows = false
        var revocations = 0
        var addressBegins = 0
        var addressBeginOverride: ByteArray? = null
        val addressResults = mutableListOf<Result<Map<String, Any>>>()
        val addressWork = TestPrivateWork()
        val addressScans = AndroidVaultAddressScan(coordinator, scheduler, { foreground }, { cameras.hasOwner }, {
            addressBegins++
            val token = ByteArray(32) { (64 + addressBegins).toByte() }
            native.activeScan = token.copyOf()
            addressBeginOverride?.copyOf() ?: ByteBuffer.allocate(44).putInt(0).put(token)
                .putInt(AndroidQrLifetime.TIMED_TAG).putInt(120_000).array()
        }, native::classifyAddressCandidate,
            { cameras.beginScan(it, CameraPurpose.RECEIVE_ADDRESS) },
            { cameras.clearHandle(it)?.invoke() }, native::cancelHandle, { _, _ -> revocations++ }, {}, { 2 }, addressWork, { _ -> null })
        val results = mutableListOf<Result<ByteArray?>>()
        val creationRetries = mutableListOf<Pair<VaultFailureCode, () -> Boolean>>()
        fun creationRetry(code: VaultFailureCode, retry: () -> Boolean) { creationRetries.add(code to retry) }

        init { sessions.addressCancel = native::cancelHandle; sessions.finishExport = native::exportFinish; coordinator.resume() }

        fun create() {
            coordinator.createConfirmedDraft(AndroidVaultProfile.STRONGBOX, byteArrayOf(49,50,51,52,53,54), ByteArray(32) { 7 },
                byteArrayOf(), scheduler.now() + 300_000, ::creationRetry) { results.add(it) }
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
            scheduler.drain()
            if (passcodePresenter.pending) {
                passcodePresenter.submit()
                scheduler.drain()
            }
        }
        fun failure() = (results.single().exceptionOrNull() as VaultFailure).code
    }

    private fun fixture(
        decrypt: (Cipher, ByteArray) -> ByteArray = { cipher, ciphertext -> cipher.doFinal(ciphertext) },
    ) = Fixture(temporary.newFolder().toPath(), decrypt)

    @Test fun biometricStorageOutcomeBlocksExactCustodyWithoutCommittingPreparedAction() {
        val f = fixture()
        var commits = 0
        f.walletCredentialAction = object : VaultCredentialAction {
            override val cipher: Cipher = Cipher.getInstance("AES/GCM/NoPadding")
            override fun prepareFirstFactor(
                authenticated: Cipher?,
                lifetime: AndroidVaultLifetime,
                ticket: AndroidVaultLifetime.Ticket,
            ): VaultCredentialAttempt {
                lifetime.requireActive(ticket)
                return object : VaultCredentialAttempt {
                    override val binding = WalletCredentialBinding(
                        WalletCredentialMethod.PASSWORD, ByteArray(16) { 3 })
                    override fun commit(
                        lifetime: AndroidVaultLifetime,
                        ticket: AndroidVaultLifetime.Ticket,
                    ): ByteArray {
                        commits++
                        return ByteArray(0)
                    }
                    override fun close() = binding.close()
                }
            }
            override fun finish(
                authenticated: Cipher?,
                lifetime: AndroidVaultLifetime,
                ticket: AndroidVaultLifetime.Ticket,
            ): ByteArray = error("Credential action must remain prepared")
            override fun close() = Unit
        }

        assertTrue(f.coordinator.walletAction(3, "PublicFixture1!".encodeToByteArray(),
            biometricPresented = { ready -> ready(true) }) {
            f.results.add(it)
        })
        f.scheduler.drain()
        assertTrue(f.biometricPresenter.pending)

        f.biometricPresenter.complete(AndroidVaultBiometrics.Outcome.STORAGE)
        f.scheduler.drain()

        assertEquals(0, commits)
        assertTrue(f.storageGate.hasCleanupFault)
        assertEquals(VaultFailureCode.STORAGE, f.failure())
    }

    @Test fun unlockBiometricsWaitForExactHiddenProofBeforeTheExistingNativeProviderAndCommit() {
        for (outcome in listOf(AndroidVaultBiometrics.Outcome.SUCCESS, AndroidVaultBiometrics.Outcome.INVALIDATED,
            AndroidVaultBiometrics.Outcome.LOCKED_OUT, AndroidVaultBiometrics.Outcome.UNAVAILABLE)) {
            val f = fixture()
            var presented = 0
            var commits = 0
            var enrollmentRetired = 0
            var hiddenReady: ((Boolean) -> Unit)? = null
            f.walletCredentialAction = object : VaultCredentialAction {
                override val cipher: Cipher = Cipher.getInstance("AES/GCM/NoPadding")
                override fun prepareFirstFactor(authenticated: Cipher?, lifetime: AndroidVaultLifetime,
                    ticket: AndroidVaultLifetime.Ticket): VaultCredentialAttempt = object : VaultCredentialAttempt {
                    override val binding = WalletCredentialBinding(WalletCredentialMethod.PASSWORD, ByteArray(16) { 3 })
                    override fun commit(lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket): ByteArray {
                        commits++
                        return ByteArray(44)
                    }
                    override fun close() = binding.close()
                }
                override fun finish(authenticated: Cipher?, lifetime: AndroidVaultLifetime,
                    ticket: AndroidVaultLifetime.Ticket): ByteArray = error("Prepared action only")
                override fun close() = Unit
            }
            assertTrue(f.coordinator.walletAction(1, "PublicFixture1!".encodeToByteArray(),
                biometricPresented = { ready -> presented++; hiddenReady = ready },
                biometricEnrollmentRetired = { enrollmentRetired++ }) { f.results.add(it) })
            f.scheduler.drain()
            assertEquals(1, presented)
            assertEquals(0, commits)
            assertFalse(f.biometricPresenter.pending)
            assertTrue(f.results.isEmpty())
            checkNotNull(hiddenReady).invoke(true)
            assertTrue(f.biometricPresenter.pending)
            f.biometricPresenter.complete(outcome)
            f.scheduler.drain()
            val accepted = outcome in setOf(AndroidVaultBiometrics.Outcome.SUCCESS, AndroidVaultBiometrics.Outcome.INVALIDATED)
            assertEquals(if (accepted) 1 else 0, commits)
            assertEquals(accepted, f.results.single().isSuccess)
            if (!accepted) assertEquals(if (outcome == AndroidVaultBiometrics.Outcome.LOCKED_OUT)
                VaultFailureCode.BIOMETRICS_LOCKED_OUT else VaultFailureCode.UNAVAILABLE, f.failure())
            assertEquals(if (outcome == AndroidVaultBiometrics.Outcome.INVALIDATED) 1 else 0, enrollmentRetired)
            f.coordinator.cancel { }
            f.scheduler.drain()
        }
    }

    @Test fun passcodeChangeExpiryAfterPreparationCancelsExactAuthorizationWithoutCommit() {
        val f = fixture()
        val deadline = f.scheduler.now() + 50
        val authorization = ByteArray(32) { 6 }
        var commits = 0
        var closes = 0
        var attemptCloses = 0
        var ownedAuthorization: ByteArray? = null
        f.walletCredentialActionFactory = { kind, _, owned ->
            assertEquals(4, kind)
            ownedAuthorization = owned
            object : VaultCredentialAction {
                override val cipher: Cipher = Cipher.getInstance("AES/GCM/NoPadding")
                override fun prepareFirstFactor(
                    authenticated: Cipher?,
                    lifetime: AndroidVaultLifetime,
                    ticket: AndroidVaultLifetime.Ticket,
                ): VaultCredentialAttempt {
                    lifetime.requireActive(ticket)
                    f.scheduler.clock = deadline
                    return object : VaultCredentialAttempt {
                        override val binding: WalletCredentialBinding? = null
                        override fun commit(
                            lifetime: AndroidVaultLifetime,
                            ticket: AndroidVaultLifetime.Ticket,
                        ): ByteArray {
                            commits++
                            return ByteArray(0)
                        }
                        override fun close() { attemptCloses++ }
                    }
                }
                override fun finish(
                    authenticated: Cipher?, lifetime: AndroidVaultLifetime,
                    ticket: AndroidVaultLifetime.Ticket,
                ): ByteArray = error("Credential action must use its prepared attempt")
                override fun close() {
                    closes++
                    owned.fill(0)
                }
            }
        }

        assertTrue(f.coordinator.walletAction(
            4, "Replacement1!".encodeToByteArray(), authorization, deadline = deadline,
        ) { f.results.add(it) })
        f.scheduler.drain()

        assertEquals(VaultFailureCode.EXPIRED, f.failure())
        assertEquals(0, commits)
        assertEquals(1, closes)
        assertEquals(1, attemptCloses)
        assertTrue(checkNotNull(ownedAuthorization).all { it == 0.toByte() })
        assertTrue(authorization.all { it == 6.toByte() })
    }

    @Test fun expiredPasscodeChangeDeadlineIsRejectedBeforeCustodyAdmission() {
        val f = fixture()
        var prepares = 0
        f.walletCredentialActionFactory = { _, _, _ ->
            prepares++
            error("Expired authorization must not prepare custody")
        }

        assertFalse(f.coordinator.walletAction(
            4, "Replacement1!".encodeToByteArray(), ByteArray(32) { 7 },
        ) { f.results.add(it) })
        assertEquals(VaultFailureCode.INVALID_INPUT, f.failure())
        f.results.clear()

        assertFalse(f.coordinator.walletAction(
            4, "Replacement1!".encodeToByteArray(), ByteArray(32) { 7 },
            deadline = f.scheduler.now(),
        ) { f.results.add(it) })

        assertEquals(VaultFailureCode.EXPIRED, f.failure())
        assertEquals(0, prepares)
        assertTrue(f.owner.isCurrent)
    }

    @Test fun busyCreateCancelsViewingInstallBeforeReportingRejection() {
        val f = fixture()
        assertTrue(f.coordinator.beginPassphrase("ab".repeat(32)) {})

        f.create()

        assertEquals(VaultFailureCode.BUSY, f.failure())
        assertFalse(f.native.viewingInstallPending)
        assertArrayEquals(ByteArray(32), f.native.viewingCancelReferences.single())
        assertTrue(f.sessions.abortedDrafts.isEmpty())
        assertTrue(f.coordinator.isBusy)
        f.coordinator.cancel {}
        f.scheduler.drain()
    }

    @Test fun inactiveRestoreCancelsViewingInstallWhenReservationThrows() {
        val f = fixture()
        f.coordinator.pause()

        assertFalse(f.coordinator.completeRestoredDraft(
            AndroidVaultProfile.STRONGBOX, byteArrayOf(49, 50, 51, 52, 53, 54),
            ByteArray(32) { 7 }, f.scheduler.now() + 300_000, f::creationRetry,
        ) { f.results.add(it) })

        assertEquals(VaultFailureCode.INACTIVE, f.failure())
        assertFalse(f.native.viewingInstallPending)
        assertArrayEquals(ByteArray(32), f.native.viewingCancelReferences.single())
        assertTrue(f.sessions.abortedDrafts.isEmpty())
    }

    @Test fun unconfirmedViewingInstallCancellationErasesTokenAndReportsStorage() {
        val f = fixture()
        f.coordinator.pause()
        f.native.viewingCancelStatus = 9

        f.create()

        assertEquals(VaultFailureCode.STORAGE, f.failure())
        assertTrue(f.coordinator.hasCleanupFault)
        assertArrayEquals(ByteArray(32), f.native.viewingCancelReferences.single())
    }

    @Test fun rejectedSetupReportsStorageWhenStagedBiometricCleanupIsUnconfirmed() {
        val f = fixture()
        val pending = AndroidVaultBiometrics.PendingEnrollment(
            null, WalletCredentialMethod.PASSWORD,
            ByteArray(16) { 4 }, ByteArray(12), ByteArray(48),
            cleanupMaterial = { _, _ -> throw java.io.IOException("injected staged cleanup failure") },
            blockCustody = { f.storageGate.block() },
        )

        assertFalse(f.coordinator.createConfirmedDraft(
            AndroidVaultProfile.STRONGBOX,
            byteArrayOf(1),
            ByteArray(32) { 7 },
            ByteArray(0),
            f.scheduler.now() + 300_000,
            f::creationRetry,
            setupBiometric = pending,
        ) { f.results.add(it) })

        assertEquals(VaultFailureCode.STORAGE, f.failure())
        assertTrue(f.storageGate.hasCleanupFault)
        try { pending.close(); fail("Failed cleanup must remain failed") }
        catch (failure: VaultFailure) { assertEquals(VaultFailureCode.STORAGE, failure.code) }
    }


    @Test fun matchingSpacePassphrasesReachAuthenticationWithExactRawInput() {
        for (value in listOf(" ", " alpha ", "a\u00a0\u3000b")) {
            val f = fixture()
            f.existingVault()
            val id = "bc".repeat(32)
            assertTrue(f.coordinator.beginPassphrase(id) {})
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
            f.coordinator.cancelPassphrase(id) {}
            f.scheduler.drain()
        }
    }



    @Test fun untimedPassphraseEditingHasNoAttemptTimerAndRemainsBusy() {
        val f = fixture(); f.existingVault()
        assertTrue(f.coordinator.beginPassphrase("ab".repeat(32)) {})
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
        f.coordinator.beginPassphrase(id) {}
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
        f.coordinator.closePhrase(phraseId) {}
        f.scheduler.drain()
        assertTrue(packet.all { it == 0.toByte() })
        assertFalse(f.coordinator.isBusy)
    }




    @Test fun pauseRetainsHiddenIdentityAndStopStillClosesIt() {
        val f = fixture()
        f.sessions.passphraseKind = 2
        f.sessions.passphraseCloseBeginStatus = 0
        repeat(2) { f.coordinator.pause(); f.scheduler.drain(); f.coordinator.resume() }
        assertEquals(AndroidPassphraseContextKind.PASSPHRASE, f.coordinator.passphraseContextKind())
        assertTrue(f.sessions.selectedCloseAttempts.isEmpty())
        assertFalse(f.coordinator.hasCleanupFault)
        f.coordinator.stop(); f.scheduler.drain()
        assertEquals(1, f.sessions.selectedCloseAttempts.size)
        assertEquals(1, f.sessions.passphraseCloseCommits)
        assertFalse(f.coordinator.hasCleanupFault)
    }

    @Test fun pauseCancelsPendingExtraWordWorkWithoutClosingSelectedIdentity() {
        val f = fixture(); f.existingVault()
        f.coordinator.beginPassphrase("ab".repeat(32)) {}
        f.coordinator.pause(); f.scheduler.drain(); f.coordinator.resume()
        assertEquals(1, f.sessions.passphraseCancels)
        assertTrue(f.sessions.selectedCloseAttempts.isEmpty())
        assertFalse(f.coordinator.isBusy)
        assertFalse(f.coordinator.hasCleanupFault)
    }

    @Test fun explicitCredentialRetirementDrainsPendingBeforeSelectedContextClose() {
        val f = fixture(); f.existingVault()
        f.coordinator.beginPassphrase("ab".repeat(32)) {}
        f.sessions.beforePassphraseClose = { assertEquals(1, f.sessions.passphraseCancels) }
        f.coordinator.retireForInactivity()
        f.coordinator.retireForInactivity()
        assertTrue(f.coordinator.isBusy)
        assertTrue(f.sessions.selectedCloseAttempts.isEmpty())
        f.scheduler.drain()
        assertEquals(1, f.sessions.passphraseCancels)
        assertEquals(1, f.sessions.selectedCloseAttempts.size)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun inactivityWaitsForExactPendingCancelBeforeSelectedContextClose() {
        val f = fixture(); f.existingVault()
        val id = "ab".repeat(32)
        f.coordinator.beginPassphrase(id) {}
        f.sessions.beforePassphraseClose = { assertEquals(1, f.sessions.passphraseCancels) }
        f.coordinator.pause()
        assertTrue(f.sessions.selectedCloseAttempts.isEmpty())
        assertTrue(f.coordinator.isBusy)
        f.coordinator.stop()
        f.coordinator.resume()
        var rejected: Result<ByteArray?>? = null
        assertFalse(f.coordinator.beginPassphrase("cd".repeat(32)) { rejected = it })
        assertEquals(VaultFailureCode.BUSY, (rejected!!.exceptionOrNull() as VaultFailure).code)
        assertTrue(f.sessions.selectedCloseAttempts.isEmpty())
        f.scheduler.workerOne()
        assertTrue(f.sessions.selectedCloseAttempts.isEmpty())
        f.scheduler.mainOne()
        assertTrue(f.sessions.selectedCloseAttempts.isEmpty())
        assertTrue(f.coordinator.isBusy)
        f.scheduler.drain()
        assertEquals(1, f.sessions.passphraseCancels)
        assertEquals(1, f.sessions.selectedCloseAttempts.size)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun inactivityDrainCannotMintANewCleanupBudgetAfterOriginalDeadline() {
        val f = fixture(); f.existingVault()
        f.coordinator.beginPassphrase("ab".repeat(32)) {}
        f.coordinator.stop()
        f.scheduler.clock += 120_000
        f.coordinator.stop()
        f.coordinator.resume()
        f.scheduler.drain()
        assertTrue(f.coordinator.hasCleanupFault)
        assertTrue(f.sessions.selectedCloseAttempts.isEmpty())
        assertFalse(f.coordinator.beginPassphrase("cd".repeat(32)) {})
    }

    @Test fun inactivityKeepsCleanupAcknowledgementsUntilSelectedCloseDrains() {
        val f = fixture(); f.existingVault()
        val id = "ab".repeat(32)
        f.coordinator.beginPassphrase(id) {}
        f.sessions.passphraseCloseBeginStatus = 0
        f.coordinator.stop()
        var acknowledged = false
        f.coordinator.cancelPassphrase(id) { assertTrue(it.isSuccess); acknowledged = true }
        f.scheduler.workerOne()
        f.scheduler.mainOne()
        assertFalse(acknowledged)
        f.scheduler.mainOne()
        assertTrue(f.sessions.selectedCloseAttempts.isEmpty())
        assertFalse(acknowledged)
        f.coordinator.stop()
        f.coordinator.resume()
        assertFalse(f.coordinator.beginPassphrase("cd".repeat(32)) {})
        f.scheduler.workerOne()
        assertFalse(acknowledged)
        f.scheduler.mainOne()
        assertTrue(acknowledged)
        assertEquals(1, f.sessions.passphraseCloseCommits)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun inactivitySelectedCloseUsesTheDeadlineFrozenBeforePendingDrain() {
        val f = fixture(); f.existingVault()
        f.coordinator.beginPassphrase("ab".repeat(32)) {}
        f.sessions.passphraseCloseBeginStatus = 0
        f.coordinator.stop()
        f.scheduler.clock += 80_000
        f.scheduler.workerOne(); f.scheduler.mainOne(); f.scheduler.mainOne()
        f.scheduler.clock += 40_000
        f.scheduler.drain()
        assertEquals(0, f.sessions.passphraseCloseCommits)
        assertTrue(f.coordinator.hasCleanupFault)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun inactivityJoinsEarlierSelectedCloseAndDoesNotCloseTwice() {
        for (status in listOf(0, 5, 8, 9, 15)) {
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
            assertEquals(1, f.sessions.selectedCloseAttempts.size)
            assertEquals(status in setOf(0, 15), acknowledged!!.isSuccess)
            assertEquals(status !in setOf(0, 15), f.coordinator.hasCleanupFault)
            assertFalse(f.coordinator.isBusy)
        }
    }

    @Test fun foregroundCloseJoinsBackgroundCloseUntilItsExactReceipt() {
        for (completionQueued in listOf(false, true)) {
            val f = fixture()
            f.sessions.passphraseCloseBeginStatus = 0
            f.coordinator.stop()
            f.scheduler.mainOne() // Begin selected hidden retirement after pending cleanup.
            if (completionQueued) f.scheduler.workerOne()
            f.coordinator.resume()
            var result: Result<Boolean>? = null
            var replies = 0
            f.coordinator.closePassphraseContext(f.scheduler.now() + 120_000) {
                replies++
                result = it
            }
            assertNull("A concurrent close must await the original receipt", result)
            assertTrue(f.coordinator.isBusy)
            assertEquals(if (completionQueued) 1 else 0, f.sessions.selectedCloseAttempts.size)
            f.scheduler.drain()
            assertTrue(result!!.getOrThrow())
            assertEquals(1, replies)
            assertEquals(1, f.sessions.passphraseCloseCommits)
            assertFalse(f.coordinator.hasCleanupFault)
            assertFalse(f.coordinator.isBusy)
            assertTrue(f.coordinator.beginPassphrase("cd".repeat(32)) {})
            f.coordinator.cancelPassphrase("cd".repeat(32)) {}
            f.scheduler.drain()
        }
    }

    @Test fun foregroundCloseJoinPreservesBackgroundFailureAndOriginalDeadline() {
        for (status in listOf(5, 6, 8, 15)) {
            val f = fixture()
            f.native.viewingReady = true
            f.sessions.passphraseCloseBeginStatus = 0
            f.sessions.passphraseCloseCommitStatus = status
            f.coordinator.stop()
            f.scheduler.mainOne()
            f.coordinator.resume()
            var result: Result<Boolean>? = null
            f.coordinator.closePassphraseContext(f.scheduler.now() + 120_000) { result = it }
            assertNull(result)
            f.scheduler.drain()
            assertTrue(result!!.isFailure)
            assertEquals(status != 15, f.coordinator.hasCleanupFault)
            assertEquals(if (status == 15) 0 else 1, f.native.viewingInvalidates)
            assertEquals(status == 15, f.native.viewingReady)
            assertEquals(1, f.sessions.selectedCloseAttempts.size)
            assertEquals(1, f.sessions.passphraseCloseCommits)
        }
        val f = fixture()
        f.sessions.passphraseCloseBeginStatus = 0
        f.coordinator.stop()
        f.scheduler.mainOne()
        f.scheduler.clock += 80_000
        f.coordinator.resume()
        var result: Result<Boolean>? = null
        f.coordinator.closePassphraseContext(f.scheduler.now() + 120_000) { result = it }
        assertNull(result)
        f.scheduler.clock += 40_000
        f.scheduler.drain()
        assertEquals(VaultFailureCode.STORAGE, (result!!.exceptionOrNull() as VaultFailure).code)
        assertEquals(0, f.sessions.passphraseCloseCommits)
        assertEquals(0, f.sessions.selectedCloseAttempts.size)
        assertTrue(f.coordinator.hasCleanupFault)
    }

    @Test fun standaloneCloseExpiresBeforeBeginAndInvalidatesViewing() = checkStandaloneExpiry(false)
    @Test fun standaloneCloseExpiresAfterBeginAndInvalidatesViewing() = checkStandaloneExpiry(true)

    private fun checkStandaloneExpiry(afterBegin: Boolean) {
        val f = fixture()
        f.native.viewingReady = true
        f.sessions.passphraseCloseBeginStatus = 0
        if (afterBegin) {
            f.sessions.passphraseCloseCommitStatus = 4
            f.sessions.beforePassphraseClose = { f.scheduler.clock += 120_000 }
        }
        var result: Result<Boolean>? = null
        var invalidationsAtReply = 0
        f.coordinator.closePassphraseContext(f.scheduler.now() + 120_000) {
            invalidationsAtReply = f.native.viewingInvalidates
            result = it
        }
        f.scheduler.mainOne()
        if (!afterBegin) f.scheduler.clock += 120_000
        f.scheduler.drain()
        assertEquals(if (afterBegin) 1 else 0, f.sessions.selectedCloseAttempts.size)
        assertEquals(VaultFailureCode.STORAGE, (result!!.exceptionOrNull() as VaultFailure).code)
        assertEquals(1, invalidationsAtReply)
        assertEquals(1, f.native.viewingInvalidates)
        assertFalse(f.native.viewingReady)
        assertTrue(f.coordinator.hasCleanupFault)
        assertFalse(f.coordinator.isBusy)
        assertFalse(f.coordinator.beginPassphrase("cd".repeat(32)) {})
    }

    @Test fun closeReceiptFaultInvalidatesViewingButStaleReceiptPreservesTheSuccessor() {
        for (status in listOf(15, 9)) {
            val f = fixture()
            f.sessions.passphraseCloseBeginStatus = 0
            var result: Result<Boolean>? = null
            f.coordinator.closePassphraseContext(f.scheduler.now() + 120_000) { result = it }
            f.scheduler.mainOne()
            f.scheduler.workerOne()
            assertNull(result)
            f.native.viewingReady = true
            f.sessions.closeReceiptStatus = status
            f.scheduler.drain()
            val stale = status == 15
            assertEquals(if (stale) VaultFailureCode.UNAVAILABLE else VaultFailureCode.STORAGE,
                (result!!.exceptionOrNull() as VaultFailure).code)
            assertEquals(!stale, f.coordinator.hasCleanupFault)
            assertEquals(if (stale) 0 else 1, f.native.viewingInvalidates)
            assertEquals(stale, f.native.viewingReady)
        }
    }

    @Test fun earlierCloseCompletionQueuedBeforeInactivityDrainNeverClosesAgain() {
        val f = fixture()
        f.sessions.passphraseCloseBeginStatus = 0
        f.coordinator.closePassphraseContext(f.scheduler.now() + 120_000) {}
        f.scheduler.mainOne()
        f.scheduler.workerOne() // Its completion is queued before inactivity starts.
        f.coordinator.pause()
        f.scheduler.drain()
        assertEquals(1, f.sessions.selectedCloseAttempts.size)
        assertEquals(1, f.sessions.passphraseCloseCommits)
        assertFalse(f.coordinator.isBusy)
        assertFalse(f.coordinator.hasCleanupFault)
    }

    @Test fun expiredInactivityStillWaitsForEarlierSelectedCloseWorkerAcknowledgement() {
        val f = fixture()
        f.sessions.passphraseCloseBeginStatus = 0
        f.coordinator.closePassphraseContext(f.scheduler.now() + 120_000) {}
        f.coordinator.stop()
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
        assertEquals(0, f.sessions.selectedCloseAttempts.size)
    }

    @Test fun failedPendingCancellationNeverStartsSelectedCloseOrAdmitsSuccessor() {
        val f = fixture(); f.existingVault()
        f.sessions.passphraseCancelStatus = 2
        f.coordinator.beginPassphrase("ab".repeat(32)) {}
        f.coordinator.pause()
        var result: Result<Unit>? = null
        f.coordinator.cancel { result = it }
        f.scheduler.drain()
        assertTrue(result!!.isFailure)
        assertTrue(f.coordinator.hasCleanupFault)
        assertTrue(f.sessions.selectedCloseAttempts.isEmpty())
        f.coordinator.resume()
        assertFalse(f.coordinator.beginPassphrase("cd".repeat(32)) {})
    }


    @Test fun passphraseStatusAndCloseAcceptOnlyCanonicalNativePackets() {
        val f = fixture()
        f.sessions.passphraseKind = 1
        assertEquals(AndroidPassphraseContextKind.BASE, f.coordinator.passphraseContextKind())
        f.sessions.passphraseKind = 2
        assertEquals(AndroidPassphraseContextKind.PASSPHRASE, f.coordinator.passphraseContextKind())

        var absent: Result<Boolean>? = null
        f.coordinator.closePassphraseContext(f.scheduler.now() + 120_000) { absent = it }
        f.scheduler.drain()
        assertFalse(absent!!.getOrThrow())
        assertEquals(0, f.sessions.passphraseCloseCommits)

        f.sessions.passphraseCloseBeginStatus = 0
        var closed: Result<Boolean>? = null
        f.coordinator.closePassphraseContext(f.scheduler.now() + 120_000) { closed = it }
        assertNull(closed)
        f.scheduler.drain()
        assertTrue(closed!!.getOrThrow())
        assertEquals(1, f.sessions.passphraseCloseCommits)
        assertEquals(0, f.native.viewingInvalidates)
    }

    @Test fun pendingPassphraseStatusWithRetiringBaseIsUnavailable() {
        val packet = ByteBuffer.allocate(16).putInt(4).putInt(1).putLong(0).array()
        assertNull(WalletContext.consume(packet))
        assertTrue(packet.all { it == 0.toByte() })
        assertThrows(IllegalArgumentException::class.java) {
            WalletContext.consume(ByteBuffer.allocate(16).putInt(5).putInt(1).putLong(0).array())
        }
    }

    @Test fun faultedCloseStaysBlockedEvenWhenViewingInvalidationFails() {
        val f = fixture()
        f.sessions.passphraseCloseBeginPacketOverride = byteArrayOf()
        f.native.viewingReady = true
        f.native.viewingInvalidateStatuses.add(9)
        var result: Result<Boolean>? = null
        f.coordinator.closePassphraseContext(f.scheduler.now() + 120_000) { result = it }
        assertNull(result)
        assertTrue(f.coordinator.isBusy)
        f.scheduler.drain()
        assertEquals(1, f.native.viewingInvalidates)
        assertTrue(f.native.viewingReady)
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
        f.scheduler.drain()
        assertArrayEquals(expected, fresh!!.getOrThrow().first)
        f.coordinator.discardResponse { assertTrue(it.isSuccess) }
        f.scheduler.drain()
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun accountExportRequiresCredentialVerificationWithoutProtectedRead() {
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

        f.scheduler.drain()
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

    @Test fun accountDisclosureWaitsForCredentialThenTheCapturedBiometricPolicy() {
        val f = fixture(); f.existingVault()
        f.passcodePresenter.automaticAccount = false
        f.biometricPresenter.policy = WalletSigningPolicy.CREDENTIAL_THEN_BIOMETRICS
        var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
        f.coordinator.exportAccount("09".repeat(32)) { result = it }
        f.scheduler.drain()
        assertTrue(f.passcodePresenter.pending)
        assertEquals(0, f.accountCredentialComparisons)
        assertEquals(0, f.native.exports)
        f.biometricPresenter.policy = WalletSigningPolicy.CREDENTIAL
        f.passcodePresenter.submit(); f.scheduler.drain()
        assertTrue(f.biometricPresenter.pending)
        assertEquals(1, f.accountCredentialComparisons)
        assertEquals(0, f.accountAuthorizationCommits)
        assertEquals(0, f.native.exports)
        f.biometricPresenter.complete(AndroidVaultBiometrics.Outcome.SUCCESS)
        f.scheduler.drain()
        assertTrue(result!!.isSuccess)
        assertEquals(1, f.accountAuthorizationCommits)
        assertEquals(1, f.native.exports)
    }

    @Test fun networkAuthorizationUsesCredentialThenTheCapturedSigningBiometricPolicy() {
        val f = fixture(); f.existingVault()
        f.biometricPresenter.policy = WalletSigningPolicy.CREDENTIAL_THEN_BIOMETRICS
        var result: Result<Unit>? = null
        f.coordinator.authorizeNetworkSwitch(ByteArray(32) { 9 }, 120_000) { result = it }
        f.scheduler.drain()
        assertEquals(listOf(WalletPinAuthorizationDetail.Network), f.passcodePresenter.presentations)
        assertTrue(f.passcodePresenter.pending)
        assertEquals(0, f.networkCredentialComparisons)
        f.biometricPresenter.policy = WalletSigningPolicy.CREDENTIAL
        f.passcodePresenter.submit(); f.scheduler.drain()
        assertEquals(1, f.networkCredentialComparisons)
        assertTrue(f.biometricPresenter.pending)
        assertNull(result)
        assertEquals(0, f.networkAuthorizationCommits)
        f.biometricPresenter.complete(AndroidVaultBiometrics.Outcome.SUCCESS)
        f.scheduler.drain()
        assertTrue(result!!.isSuccess)
        assertEquals(1, f.networkAuthorizationCommits)
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun rejectedNetworkBiometricsNeverPublishAuthorization() {
        for (outcome in listOf(AndroidVaultBiometrics.Outcome.CANCELLED,
            AndroidVaultBiometrics.Outcome.INVALIDATED, AndroidVaultBiometrics.Outcome.NOT_CONFIGURED)) {
            val f = fixture(); f.existingVault()
            f.biometricPresenter.policy = WalletSigningPolicy.CREDENTIAL_THEN_BIOMETRICS
            var result: Result<Unit>? = null
            f.coordinator.authorizeNetworkSwitch(ByteArray(32) { 9 }, 120_000) { result = it }
            f.scheduler.drain()
            f.passcodePresenter.submit(); f.scheduler.drain()
            f.biometricPresenter.complete(outcome); f.scheduler.drain()
            assertTrue(result!!.isFailure)
            assertEquals(0, f.networkAuthorizationCommits)
        }
    }

    @Test fun cancelledNetworkCredentialNeverPublishesAuthorization() {
        val f = fixture(); f.existingVault()
        var result: Result<Unit>? = null
        f.coordinator.authorizeNetworkSwitch(ByteArray(32) { 9 }, 120_000) { result = it }
        f.scheduler.drain()
        f.passcodePresenter.fail(VaultFailureCode.CANCELLED, cancelledByUser = true)
        f.scheduler.drain()
        assertEquals(VaultFailureCode.CANCELLED, (result!!.exceptionOrNull() as VaultFailure).code)
        assertEquals(0, f.networkAuthorizationCommits)
    }

    @Test fun cancelledAccountCredentialNeverFinishesOrRendersTheExport() {
        val f = fixture(); f.existingVault()
        f.passcodePresenter.automaticAccount = false
        var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
        f.coordinator.exportAccount("09".repeat(32)) { result = it }
        f.scheduler.drain()
        f.passcodePresenter.fail(VaultFailureCode.CANCELLED, cancelledByUser = true)
        f.scheduler.drain()
        assertEquals(VaultFailureCode.CANCELLED, (result!!.exceptionOrNull() as VaultFailure).code)
        assertEquals(0, f.accountAuthorizationCommits)
        assertEquals(0, f.native.exports)
        assertTrue(f.sessions.pairingRenderedCopies.isEmpty())
        assertEquals(1, f.sessions.cancelledExports.size)
    }

    @Test fun receiveAddressDoesNotAcquireTheAccountCredentialGate() {
        val f = fixture(); f.existingVault()
        f.passcodePresenter.automaticAccount = false
        f.coordinator.exportAccount("09".repeat(32), AndroidAccountExportKind.RECEIVE_ADDRESS) {}
        f.scheduler.drain()
        assertTrue(f.passcodePresenter.presentations.isEmpty())
        assertEquals(0, f.accountCredentialComparisons)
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

    /** A purpose-5 read whose commit stands in for the protected record and the JNI call. */
    private class PqAddressRead(
        private val derive: () -> ByteArray = { syntheticPqAddressDisplay() },
        private val onCommit: () -> Unit = {},
    ) : VaultSelectedAuthorization {
        var commits = 0
        var closes = 0
        val delivered = mutableListOf<ByteArray>()
        override fun prepareWithCredential(credential: ByteArray, lifetime: AndroidVaultLifetime,
            ticket: AndroidVaultLifetime.Ticket): VaultCredentialAttempt {
            lifetime.requireActive(ticket)
            return object : VaultCredentialAttempt {
                override val binding = WalletCredentialBinding(WalletCredentialMethod.PIN, ByteArray(16) { 3 })
                override fun commit(lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket): ByteArray {
                    lifetime.requireActive(ticket)
                    commits++
                    onCommit()
                    return derive().also(delivered::add)
                }
                override fun close() = binding.close()
            }
        }
        override fun close() { closes++ }
    }

    private fun Result<Pair<ByteArray?, AndroidQrLifetime>>?.failureCode() =
        (checkNotNull(this).exceptionOrNull() as VaultFailure).code

    @Test fun quantumSafeAddressWaitsForTheCredentialThenTheCapturedSigningPolicy() {
        for (policy in WalletSigningPolicy.entries) {
            val f = fixture(); f.existingVault()
            val read = PqAddressRead(); f.pqAddressRead = read
            f.biometricPresenter.policy = policy
            val id = "4e".repeat(32)
            var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
            f.coordinator.revealPqReceiveAddress(id) { result = it }
            f.scheduler.drain()
            assertTrue(f.passcodePresenter.pending)
            assertEquals(listOf(WalletPinAuthorizationDetail.QuantumSafeAddress), f.passcodePresenter.presentations)
            assertArrayEquals(decodeAccountExportIntent(id), f.pqAddressOperations.single())
            assertTrue("No Orchard export session is opened", f.sessions.exportBegins.isEmpty())
            assertEquals(0, read.commits)
            // The policy captured at admission applies, not a later change.
            f.biometricPresenter.policy = if (policy == WalletSigningPolicy.CREDENTIAL)
                WalletSigningPolicy.CREDENTIAL_THEN_BIOMETRICS else WalletSigningPolicy.CREDENTIAL
            f.passcodePresenter.submit(); f.scheduler.drain()
            if (policy == WalletSigningPolicy.CREDENTIAL_THEN_BIOMETRICS) {
                assertNull(result)
                assertEquals(0, read.commits)
                assertTrue(f.biometricPresenter.pending)
                f.biometricPresenter.complete(AndroidVaultBiometrics.Outcome.SUCCESS)
                f.scheduler.drain()
            } else assertFalse(f.biometricPresenter.pending)
            val (display, lifetime) = result!!.getOrThrow()
            assertEquals(1, read.commits)
            assertEquals(1, read.closes)
            assertArrayEquals(syntheticPqAddressDisplay(), display)
            assertEquals(AndroidQrLifetime.Untimed, lifetime)
            assertTrue(f.coordinator.isBusy)
            f.coordinator.discardResponse { assertTrue(it.isSuccess) }
            f.scheduler.drain()
            assertTrue(display!!.all { it == 0.toByte() })
            assertFalse(f.coordinator.isBusy)
        }
    }

    @Test fun quantumSafeAddressPublishesTheAccountRevealReplyAndErasesNativeCopies() {
        run {
            val f = fixture(); f.existingVault()
            f.pqAddressRead = PqAddressRead()
            val id = "4f".repeat(32)
            var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
            f.coordinator.revealPqReceiveAddress(id) { result = it }
            f.success()
            val exported = result!!.getOrThrow()
            // Like the account QR, the address display is untimed.
            assertEquals(AndroidQrLifetime.Untimed, exported.second)
            val channel = RecordingAccountChannelResult()
            publishAccountDisplayAfterRetirement(
                exported.first!!, id, exported.second, { f.scheduler.now() },
                f.coordinator::discardResponse, { null }, channel,
                {}, { fail("Channel accepted the reply") }, { fail("Publication failed: $it") },
            )
            f.scheduler.drain()
            assertEquals(1, channel.successCalls)
            assertEquals(id, channel.publishedId)
            assertArrayEquals(syntheticPqAddressDisplay(), channel.serializedDisplay)
            assertTrue(exported.first!!.all { it == 0.toByte() })
            assertTrue(channel.borrowedDisplay!!.all { it == 0.toByte() })
            assertFalse(f.coordinator.isBusy)
        }
    }

    @Test fun cancelledOrClosedQuantumSafeAddressNeverKeepsTheSeedReadOrTheDisplay() {
        for (step in listOf("credential", "cancel", "afterDerivation", "background")) {
            val f = fixture(); f.existingVault()
            val read = PqAddressRead(); f.pqAddressRead = read
            var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
            f.coordinator.revealPqReceiveAddress("50".repeat(32)) { result = it }
            f.scheduler.drain()
            var cleanup: Result<Unit>? = null
            when (step) {
                "credential" -> f.passcodePresenter.fail(VaultFailureCode.CANCELLED, cancelledByUser = true)
                "cancel" -> f.coordinator.cancel { cleanup = it }
                "afterDerivation" -> {
                    f.passcodePresenter.submit(); f.scheduler.drain()
                    assertTrue(result!!.isSuccess)
                    f.coordinator.cancel { cleanup = it }
                }
                "background" -> f.coordinator.stop()
            }
            f.scheduler.drain()
            if (step == "afterDerivation") {
                assertEquals(1, read.commits)
                assertTrue(result!!.getOrThrow().first!!.all { it == 0.toByte() })
            } else {
                assertEquals(VaultFailureCode.CANCELLED, result.failureCode())
                assertEquals(0, read.commits)
            }
            if (step == "cancel" || step == "afterDerivation") assertTrue(cleanup!!.isSuccess)
            assertEquals(1, read.closes)
            assertTrue(read.delivered.all { bytes -> bytes.all { it == 0.toByte() } })
            assertFalse(f.coordinator.isBusy)
            assertFalse(f.passcodePresenter.pending)
            assertEquals(0, f.sessions.resets)
        }
    }

    @Test fun quantumSafeRefusalsKeepTheirCodeAndOnlyCustodyFaultsInvalidateViewing() {
        for (code in listOf(VaultFailureCode.PQ_TRANSPARENT_SIGNING_DISABLED, VaultFailureCode.NETWORK_MISMATCH,
            VaultFailureCode.BINDING_MISMATCH, VaultFailureCode.UNAVAILABLE, VaultFailureCode.CUSTODY_CORRUPT)) {
            val f = fixture(); f.existingVault()
            f.native.viewingReady = true
            val read = PqAddressRead({ throw VaultFailure(code) }); f.pqAddressRead = read
            var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
            f.coordinator.revealPqReceiveAddress("51".repeat(32)) { result = it }
            f.success()
            assertEquals(code, result.failureCode())
            assertEquals(1, read.closes)
            // Rust reports Mainnet selected as unavailable. Like any fresh read, custody
            // faults and a record bound to another network (11) end viewing.
            assertEquals(code == VaultFailureCode.CUSTODY_CORRUPT || code == VaultFailureCode.NETWORK_MISMATCH,
                !f.native.viewingReady)
            assertFalse(f.coordinator.isBusy)
            assertFalse(f.coordinator.hasCleanupFault)
        }
    }

    @Test fun quantumSafeAddressRefusesADisplayDerivedAcrossARustTransition() {
        val f = fixture(); f.existingVault()
        val read = PqAddressRead(onCommit = { f.admission.transition {} }); f.pqAddressRead = read
        var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
        f.coordinator.revealPqReceiveAddress("52".repeat(32)) { result = it }
        f.success()
        assertEquals(VaultFailureCode.CANCELLED, result.failureCode())
        assertEquals(1, read.commits)
        assertTrue(read.delivered.single().all { it == 0.toByte() })
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun quantumSafeAddressRejectsAnUnboundIdBeforeAnyRead() {
        for (id in listOf("09".repeat(31), "ab".repeat(32).uppercase(), "00".repeat(32))) {
            val f = fixture(); f.existingVault()
            f.pqAddressRead = PqAddressRead()
            var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
            f.coordinator.revealPqReceiveAddress(id) { result = it }
            f.scheduler.drain()
            assertTrue(result!!.isFailure)
            assertTrue(f.pqAddressOperations.isEmpty())
            assertFalse(f.coordinator.isBusy)
        }
    }

    @Test fun quantumSafeCredentialExpiryEndsLikeOtherProtectedReads() {
        val f = fixture(); f.existingVault()
        val read = PqAddressRead(); f.pqAddressRead = read
        var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
        f.coordinator.revealPqReceiveAddress("53".repeat(32)) { result = it }
        f.scheduler.drain()
        assertTrue(f.passcodePresenter.pending)
        val timer = f.scheduler.timers.single { !it.cancelled }
        assertEquals(120_000L, timer.milliseconds)
        timer.fire()
        f.scheduler.drain()
        assertEquals(VaultFailureCode.EXPIRED, result.failureCode())
        assertEquals(0, read.commits)
        assertEquals(1, read.closes)
        // Like signing and phrase viewing, an expired protected read retires the hidden context.
        assertEquals(1, f.sessions.selectedCloseAttempts.size)
    }

    private fun pqAccountRead(
        derive: () -> ByteArray = { syntheticPqAccountQrDisplay() },
        onCommit: () -> Unit = {},
    ) = PqAddressRead(derive, onCommit)

    @Test fun quantumStorageAccountQrAsksAsTheAccountQrThenTheCapturedSigningPolicy() {
        for (policy in WalletSigningPolicy.entries) {
            val f = fixture(); f.existingVault()
            val read = pqAccountRead(); f.pqAccountRead = read
            f.passcodePresenter.automaticAccount = false
            f.biometricPresenter.policy = policy
            val id = "5e".repeat(32)
            var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
            f.coordinator.revealPqAccountQr(id) { result = it }
            f.scheduler.drain()
            assertTrue(f.passcodePresenter.pending)
            assertEquals(listOf(WalletPinAuthorizationDetail.Account), f.passcodePresenter.presentations)
            assertArrayEquals(decodeAccountExportIntent(id), f.pqAccountOperations.single())
            assertTrue("Never the address read", f.pqAddressOperations.isEmpty())
            assertTrue("No verification-only export session is opened", f.sessions.exportBegins.isEmpty())
            assertEquals(0, f.accountCredentialComparisons)
            assertEquals(0, read.commits)
            // The policy captured at admission applies, not a later change.
            f.biometricPresenter.policy = if (policy == WalletSigningPolicy.CREDENTIAL)
                WalletSigningPolicy.CREDENTIAL_THEN_BIOMETRICS else WalletSigningPolicy.CREDENTIAL
            f.passcodePresenter.submit(); f.scheduler.drain()
            if (policy == WalletSigningPolicy.CREDENTIAL_THEN_BIOMETRICS) {
                assertNull(result)
                assertEquals(0, read.commits)
                assertTrue(f.biometricPresenter.pending)
                f.biometricPresenter.complete(AndroidVaultBiometrics.Outcome.SUCCESS)
                f.scheduler.drain()
            } else assertFalse(f.biometricPresenter.pending)
            val (display, lifetime) = result!!.getOrThrow()
            assertEquals(1, read.commits)
            assertEquals(1, read.closes)
            assertArrayEquals(syntheticPqAccountQrDisplay(), display)
            assertEquals(AndroidQrLifetime.Untimed, lifetime)
            assertTrue(f.coordinator.isBusy)
            f.coordinator.discardResponse { assertTrue(it.isSuccess) }
            f.scheduler.drain()
            assertTrue(display!!.all { it == 0.toByte() })
            assertFalse(f.coordinator.isBusy)
        }
    }

    @Test fun quantumStorageAccountQrPublishesTheAccountRevealReplyAndErasesNativeCopies() {
        val f = fixture(); f.existingVault()
        f.pqAccountRead = pqAccountRead()
        val id = "5f".repeat(32)
        var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
        f.coordinator.revealPqAccountQr(id) { result = it }
        f.success()
        val exported = result!!.getOrThrow()
        assertEquals(AndroidQrLifetime.Untimed, exported.second)
        val channel = RecordingAccountChannelResult()
        publishAccountDisplayAfterRetirement(
            exported.first!!, id, exported.second, { f.scheduler.now() },
            f.coordinator::discardResponse, { null }, channel,
            {}, { fail("Channel accepted the reply") }, { fail("Publication failed: $it") },
        )
        f.scheduler.drain()
        assertEquals(1, channel.successCalls)
        assertEquals(id, channel.publishedId)
        assertArrayEquals(syntheticPqAccountQrDisplay(), channel.serializedDisplay)
        assertTrue(exported.first!!.all { it == 0.toByte() })
        assertTrue(channel.borrowedDisplay!!.all { it == 0.toByte() })
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun cancelledOrClosedQuantumStorageAccountQrNeverKeepsTheSeedReadOrTheDisplay() {
        for (step in listOf("credential", "cancel", "afterDerivation", "background")) {
            val f = fixture(); f.existingVault()
            val read = pqAccountRead(); f.pqAccountRead = read
            f.passcodePresenter.automaticAccount = false
            var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
            f.coordinator.revealPqAccountQr("60".repeat(32)) { result = it }
            f.scheduler.drain()
            var cleanup: Result<Unit>? = null
            when (step) {
                "credential" -> f.passcodePresenter.fail(VaultFailureCode.CANCELLED, cancelledByUser = true)
                "cancel" -> f.coordinator.cancel { cleanup = it }
                "afterDerivation" -> {
                    f.passcodePresenter.submit(); f.scheduler.drain()
                    assertTrue(result!!.isSuccess)
                    f.coordinator.cancel { cleanup = it }
                }
                "background" -> f.coordinator.stop()
            }
            f.scheduler.drain()
            if (step == "afterDerivation") {
                assertEquals(1, read.commits)
                assertTrue(result!!.getOrThrow().first!!.all { it == 0.toByte() })
            } else {
                assertEquals(VaultFailureCode.CANCELLED, result.failureCode())
                assertEquals(0, read.commits)
            }
            if (step == "cancel" || step == "afterDerivation") assertTrue(cleanup!!.isSuccess)
            assertEquals(1, read.closes)
            assertTrue(read.delivered.all { bytes -> bytes.all { it == 0.toByte() } })
            assertFalse(f.coordinator.isBusy)
            assertFalse(f.passcodePresenter.pending)
            assertEquals(0, f.sessions.resets)
        }
    }

    @Test fun quantumStorageAccountQrRefusalsKeepTheirCodeAndOnlyCustodyFaultsInvalidateViewing() {
        for (code in listOf(VaultFailureCode.PQ_TRANSPARENT_SIGNING_DISABLED, VaultFailureCode.NETWORK_MISMATCH,
            VaultFailureCode.BINDING_MISMATCH, VaultFailureCode.UNAVAILABLE, VaultFailureCode.CUSTODY_MISSING,
            VaultFailureCode.CUSTODY_CORRUPT)) {
            val f = fixture(); f.existingVault()
            f.native.viewingReady = true
            val read = pqAccountRead({ throw VaultFailure(code) }); f.pqAccountRead = read
            var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
            f.coordinator.revealPqAccountQr("61".repeat(32)) { result = it }
            f.success()
            assertEquals(code, result.failureCode())
            assertEquals(1, read.closes)
            // Rust reports Mainnet selected as unavailable. Like any fresh read, custody
            // faults and a record bound to another network (11) end viewing.
            assertEquals(code == VaultFailureCode.CUSTODY_CORRUPT || code == VaultFailureCode.CUSTODY_MISSING ||
                code == VaultFailureCode.NETWORK_MISMATCH, !f.native.viewingReady)
            assertFalse(f.coordinator.isBusy)
            assertFalse(f.coordinator.hasCleanupFault)
        }
    }

    @Test fun quantumStorageAccountQrRefusesADisplayDerivedAcrossARustTransition() {
        val f = fixture(); f.existingVault()
        val read = pqAccountRead(onCommit = { f.admission.transition {} }); f.pqAccountRead = read
        var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
        f.coordinator.revealPqAccountQr("62".repeat(32)) { result = it }
        f.success()
        assertEquals(VaultFailureCode.CANCELLED, result.failureCode())
        assertEquals(1, read.commits)
        assertTrue(read.delivered.single().all { it == 0.toByte() })
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun quantumStorageAccountQrRejectsAnUnboundIdBeforeAnyRead() {
        for (id in listOf("09".repeat(31), "ab".repeat(32).uppercase(), "00".repeat(32))) {
            val f = fixture(); f.existingVault()
            f.pqAccountRead = pqAccountRead()
            var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
            f.coordinator.revealPqAccountQr(id) { result = it }
            f.scheduler.drain()
            assertTrue(result!!.isFailure)
            assertTrue(f.pqAccountOperations.isEmpty())
            assertFalse(f.coordinator.isBusy)
        }
    }

    @Test fun quantumStorageAccountQrCredentialExpiryEndsLikeOtherProtectedReads() {
        val f = fixture(); f.existingVault()
        val read = pqAccountRead(); f.pqAccountRead = read
        f.passcodePresenter.automaticAccount = false
        var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
        f.coordinator.revealPqAccountQr("63".repeat(32)) { result = it }
        f.scheduler.drain()
        assertTrue(f.passcodePresenter.pending)
        val timer = f.scheduler.timers.single { !it.cancelled }
        assertEquals(120_000L, timer.milliseconds)
        timer.fire()
        f.scheduler.drain()
        assertEquals(VaultFailureCode.EXPIRED, result.failureCode())
        assertEquals(0, read.commits)
        assertEquals(1, read.closes)
        assertEquals(1, f.sessions.selectedCloseAttempts.size)
    }

    /** "Shielded only instead" keeps today's path: kind 8 verifies, no seed is read. */
    @Test fun shieldedOnlyAccountQrTakesNoProtectedReadAndPassesTheExportThroughUnchanged() {
        val f = fixture(); f.existingVault()
        f.pqAccountRead = pqAccountRead(); f.pqAddressRead = PqAddressRead()
        val readsBefore = f.keys.loads
        var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
        f.coordinator.exportAccount("64".repeat(32)) { result = it }
        f.success()
        val (display, _) = result!!.getOrThrow()
        assertArrayEquals(f.sessions.pairingDisplay, display)
        assertEquals(listOf(WalletPinAuthorizationDetail.Account), f.passcodePresenter.presentations)
        assertEquals(1, f.accountAuthorizationCommits)
        assertEquals(AndroidAccountExportKind.ACCOUNT.nativeValue, f.sessions.exportBegins.single().first)
        // The export bytes reach the renderer exactly as native finished them.
        assertArrayEquals(byteArrayOf(0xa1.toByte(), 0x01), f.sessions.pairingRenderedCopies.single())
        assertEquals(readsBefore, f.keys.loads)
        assertTrue(f.pqAccountOperations.isEmpty())
        assertTrue(f.pqAddressOperations.isEmpty())
        f.coordinator.discardResponse { assertTrue(it.isSuccess) }
        f.scheduler.drain()
        assertFalse(f.coordinator.isBusy)
    }

    private fun credentialRoundRead(onCommit: () -> Unit): VaultSelectedRead = object : VaultSelectedRead {
        override val cipher: Cipher get() = error("Selected authorization has no OS cipher")
        override fun finish(authenticated: Cipher?, lifetime: AndroidVaultLifetime,
            ticket: AndroidVaultLifetime.Ticket): ByteArray = error("No generic read")
        override fun finishWithPasscode(passcode: ByteArray, lifetime: AndroidVaultLifetime,
            ticket: AndroidVaultLifetime.Ticket): ByteArray = error("No bypass of prepared credential")
        override fun prepareWithCredential(credential: ByteArray, lifetime: AndroidVaultLifetime,
            ticket: AndroidVaultLifetime.Ticket): VaultCredentialAttempt {
            lifetime.requireActive(ticket)
            return object : VaultCredentialAttempt {
                override val binding = WalletCredentialBinding(WalletCredentialMethod.PIN, ByteArray(16) { 3 })
                override fun commit(lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket): ByteArray {
                    lifetime.requireActive(ticket)
                    onCommit()
                    return ByteArray(72) { 5 }
                }
                override fun close() = binding.close()
            }
        }
        override fun close() = Unit
    }

    @Test fun roundSigningUsesItsCapturedPolicyAndNeverCommitsBeforeRequiredBiometrics() {
        for (policy in WalletSigningPolicy.entries) {
            val f = fixture(); f.existingVault()
            var commits = 0
            f.roundAuthorization = credentialRoundRead { commits++ }
            f.biometricPresenter.policy = policy
            val results = mutableListOf<Result<ByteArray>>()
            f.coordinator.finishRound("ab".repeat(32), ByteArray(32) { 7 }, ByteArray(32) { 8 },
                ByteArray(32) { 9 }, f.scheduler.now() + 120_000, completion = results::add)
            f.scheduler.drain()
            assertTrue(f.passcodePresenter.pending)
            assertEquals(0, commits)
            f.biometricPresenter.policy = if (policy == WalletSigningPolicy.CREDENTIAL)
                WalletSigningPolicy.CREDENTIAL_THEN_BIOMETRICS else WalletSigningPolicy.CREDENTIAL
            f.passcodePresenter.submit(); f.scheduler.drain()
            if (policy == WalletSigningPolicy.CREDENTIAL_THEN_BIOMETRICS) {
                assertTrue(results.isEmpty())
                assertEquals(0, commits)
                assertTrue(f.biometricPresenter.pending)
                f.biometricPresenter.complete(AndroidVaultBiometrics.Outcome.SUCCESS)
                f.scheduler.drain()
            } else assertFalse(f.biometricPresenter.pending)
            assertEquals(1, commits)
            assertEquals(72, results.single().getOrThrow().size)
        }
    }

    @Test fun accountBiometricCancellationCannotDowngradeOrPublish() {
        for (outcome in listOf(AndroidVaultBiometrics.Outcome.CANCELLED,
            AndroidVaultBiometrics.Outcome.UNAVAILABLE, AndroidVaultBiometrics.Outcome.LOCKED_OUT,
            AndroidVaultBiometrics.Outcome.NOT_CONFIGURED, AndroidVaultBiometrics.Outcome.INVALIDATED)) {
            val f = fixture(); f.existingVault()
            f.passcodePresenter.automaticAccount = false
            f.biometricPresenter.policy = WalletSigningPolicy.CREDENTIAL_THEN_BIOMETRICS
            var result: Result<Pair<ByteArray?, AndroidQrLifetime>>? = null
            f.coordinator.exportAccount("09".repeat(32)) { result = it }
            f.scheduler.drain(); f.passcodePresenter.submit(); f.scheduler.drain()
            f.biometricPresenter.complete(outcome); f.scheduler.drain()
            assertTrue(result!!.isFailure)
            assertEquals(when (outcome) {
                AndroidVaultBiometrics.Outcome.NOT_CONFIGURED -> VaultFailureCode.STORAGE
                AndroidVaultBiometrics.Outcome.INVALIDATED -> VaultFailureCode.BIOMETRIC_POLICY_CHANGED_BIOMETRICS
                AndroidVaultBiometrics.Outcome.UNAVAILABLE, AndroidVaultBiometrics.Outcome.LOCKED_OUT -> VaultFailureCode.UNAVAILABLE
                else -> VaultFailureCode.CANCELLED
            }, (result!!.exceptionOrNull() as VaultFailure).code)
            assertEquals(0, f.accountAuthorizationCommits)
            assertEquals(0, f.native.exports)
            assertTrue(f.sessions.pairingRenderedCopies.isEmpty())
            assertEquals(1, f.sessions.cancelledExports.size)
            assertFalse(f.coordinator.isBusy)
            assertFalse(f.passcodePresenter.pending)
            assertFalse(f.biometricPresenter.pending)
            if (outcome == AndroidVaultBiometrics.Outcome.INVALIDATED) {
                // Confirmed marker retirement defines the next admission's policy.
                f.biometricPresenter.policy = WalletSigningPolicy.CREDENTIAL
                result = null
                f.coordinator.exportAccount("0a".repeat(32)) { result = it }
                f.scheduler.drain()
                assertTrue(f.passcodePresenter.pending)
                assertEquals(0, f.native.exports)
                f.passcodePresenter.submit(); f.scheduler.drain()
                assertTrue(result!!.isSuccess)
                assertEquals(1, f.accountAuthorizationCommits)
                assertEquals(1, f.native.exports)
                assertFalse(f.biometricPresenter.pending)
                f.coordinator.discardResponse { assertTrue(it.isSuccess) }
                f.scheduler.drain()
            }
        }
    }

    @Test fun invalidatedCapturedPolicyEndsSigningAndOnlyAFreshCredentialActionCanProceed() {
        val f = fixture(); f.existingVault()
        var commits = 0
        f.roundAuthorization = credentialRoundRead { commits++ }
        f.biometricPresenter.policy = WalletSigningPolicy.CREDENTIAL_THEN_BIOMETRICS
        val results = mutableListOf<Result<ByteArray>>()
        fun start() = f.coordinator.finishRound("ab".repeat(32), ByteArray(32) { 7 }, ByteArray(32) { 8 },
            ByteArray(32) { 9 }, f.scheduler.now() + 120_000, completion = results::add)
        start(); f.scheduler.drain(); f.passcodePresenter.submit(); f.scheduler.drain()
        f.biometricPresenter.complete(AndroidVaultBiometrics.Outcome.INVALIDATED); f.scheduler.drain()
        assertEquals(VaultFailureCode.BIOMETRIC_POLICY_CHANGED_BIOMETRICS,
            (results.single().exceptionOrNull() as VaultFailure).code)
        assertEquals(0, commits)
        assertEquals(0, f.native.roundFinishes)
        assertFalse(f.coordinator.isBusy)
        assertFalse(f.passcodePresenter.pending)
        assertFalse(f.biometricPresenter.pending)
        assertTrue(f.native.roundTerminations.isEmpty())
        assertArrayEquals(ByteArray(32) { 8 }, f.native.roundConceals.single())
        // The real marker-retirement/absence mapping is tested in WalletSigningPolicyTest.
        f.biometricPresenter.policy = WalletSigningPolicy.CREDENTIAL
        start(); f.scheduler.drain(); f.passcodePresenter.submit(); f.scheduler.drain()
        assertEquals(1, commits)
        assertTrue(results.last().isSuccess)
        assertFalse(f.biometricPresenter.pending)
    }

    @Test fun aFinishBindingMismatchThatEndsViewingKeepsItsCause() {
        for (invalidates in listOf(false, true)) {
            val f = fixture(); f.existingVault()
            f.native.viewingReady = true
            f.roundAuthorization = credentialRoundRead {
                throw VaultFailure(VaultFailureCode.BINDING_MISMATCH, invalidatesViewing = invalidates)
            }
            val results = mutableListOf<Result<ByteArray>>()
            f.coordinator.finishRound("ab".repeat(32), ByteArray(32) { 7 }, ByteArray(32) { 8 },
                ByteArray(32) { 9 }, f.scheduler.now() + 120_000, completion = results::add)
            f.scheduler.drain(); f.passcodePresenter.submit(); f.scheduler.drain()
            assertEquals(VaultFailureCode.BINDING_MISMATCH,
                (results.single().exceptionOrNull() as VaultFailure).code)
            assertEquals(invalidates, !f.native.viewingReady)
            assertFalse(f.coordinator.isBusy)
            assertFalse(f.coordinator.hasCleanupFault)
        }
    }

    @Test fun roundSigningReleasesProtectedReadWithoutRetiringPublishedResponse() {
        val f = fixture()
        f.existingVault()
        val results = mutableListOf<Result<ByteArray>>()
        f.coordinator.finishRound("ab".repeat(32), ByteArray(32) { 7 }, ByteArray(32) { 8 },
            ByteArray(32) { 9 }, f.scheduler.now() + 120_000, completion = results::add)
        f.scheduler.drain()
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


    @Test fun backgroundDuringRoundFinishClosesPublishedNativeTerminal() {
        roundFinishLifetimeRace(background = true)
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
            ByteArray(32) { 9 }, deadline, completion = results::add)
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


    private val phraseId = "ef".repeat(32)
    private fun phrase(f: Fixture, conceal: (VaultFailure) -> Unit = {}) {
        f.coordinator.revealPhrase(phraseId, f.scheduler.now() + 120_000, conceal, { it() }) { authorization ->
            if (authorization.isFailure) f.results.add(authorization)
            else f.coordinator.consumePhrase(phraseId, f.results::add)
        }
    }

    @Test fun phraseAuthorizationContainsNoWordsAndOnlyTheExactLaterConsumeReadsOnce() {
        val f = fixture(); f.existingVault()
        var authorized: Result<ByteArray?>? = null
        f.coordinator.revealPhrase(phraseId, f.scheduler.now() + 120_000, {}, { it() }) { authorized = it }
        f.scheduler.drain(); f.success()
        assertTrue(authorized!!.isSuccess)
        assertNull(authorized!!.getOrThrow())
        assertEquals(0, f.native.phraseReveals)
        assertTrue(f.coordinator.isBusy)
        var wrong: Result<ByteArray?>? = null
        f.coordinator.consumePhrase("01".repeat(32)) { wrong = it }
        assertEquals(VaultFailureCode.CANCELLED, (wrong!!.exceptionOrNull() as VaultFailure).code)
        var words: Result<ByteArray?>? = null
        f.coordinator.consumePhrase(phraseId) { words = it }
        f.scheduler.drain()
        assertEquals(52, words!!.getOrThrow()!!.size)
        assertEquals(1, f.native.phraseReveals)
        f.coordinator.consumePhrase(phraseId) { wrong = it }
        assertEquals(VaultFailureCode.CANCELLED, (wrong!!.exceptionOrNull() as VaultFailure).code)
        assertEquals(1, f.native.phraseReveals)
        f.coordinator.closePhrase(phraseId) {}; f.scheduler.drain()
        assertTrue(words!!.getOrThrow()!!.all { it == 0.toByte() })
        assertFalse(f.coordinator.isBusy)
    }

    @Test fun authorizedButUnconsumedPhraseRetainsItsOriginalDeadlineAndDrainsWithoutWords() {
        val f = fixture(); f.existingVault()
        val deadline = f.scheduler.now() + 120_000
        var authorized = false
        f.coordinator.revealPhrase(phraseId, deadline, {}, { it() }) { authorized = it.isSuccess }
        f.scheduler.drain(); f.success()
        assertTrue(authorized)
        assertEquals(0, f.native.phraseReveals)
        f.scheduler.clock = deadline + 1
        var failure: VaultFailureCode? = null
        f.coordinator.consumePhrase(phraseId) { failure = (it.exceptionOrNull() as VaultFailure).code }
        f.scheduler.drain()
        assertEquals(VaultFailureCode.EXPIRED, failure)
        assertEquals(0, f.native.phraseReveals)
        assertFalse(f.coordinator.isBusy)
        assertEquals(1, f.sessions.cancelledAddressHandles.size)
    }

    @Test fun phraseAuthorizationWaitsForExistingPrivacyWithoutReauthOrRenewingTheGrantDeadline() {
        val f = fixture(); f.existingVault()
        val deadline = f.scheduler.now() + 120_000
        var release: (() -> Unit)? = null
        var authorized: Result<ByteArray?>? = null
        f.coordinator.revealPhrase(phraseId, deadline, {}, { release = it }) { authorized = it }
        f.success()
        assertNotNull(release)
        assertNull(authorized)
        assertEquals(0, f.native.phraseReveals)
        assertEquals(1, f.sessions.phraseBegins)
        val originalTimer = f.scheduler.timers.single()
        assertFalse(originalTimer.cancelled)
        f.scheduler.clock = deadline - 1
        checkNotNull(release)()
        assertTrue(checkNotNull(authorized).isSuccess)
        assertNull(checkNotNull(authorized).getOrThrow())
        assertEquals(listOf(originalTimer), f.scheduler.timers)
        assertEquals(1, f.sessions.phraseBegins)
        var words: Result<ByteArray?>? = null
        f.coordinator.consumePhrase(phraseId) { words = it }
        f.scheduler.drain()
        assertEquals(1, f.native.phraseReveals)
        assertEquals(52, checkNotNull(words).getOrThrow()!!.size)
        f.coordinator.closePhrase(phraseId) {}; f.scheduler.drain()
    }

    @Test fun waitingPhraseAuthorizationExpiresOnTheOriginalTimerAndLateReadyCannotReviveIt() {
        for (timerFires in listOf(false, true)) {
            val f = fixture(); f.existingVault()
            val deadline = f.scheduler.now() + 120_000
            var release: (() -> Unit)? = null
            var failure: VaultFailureCode? = null
            f.coordinator.revealPhrase(phraseId, deadline, {}, { release = it }) {
                failure = (it.exceptionOrNull() as? VaultFailure)?.code
            }
            f.success()
            assertNull(failure)
            assertEquals(0, f.native.phraseReveals)
            f.scheduler.clock = deadline + 1
            if (timerFires) f.scheduler.timers.single().fire() else checkNotNull(release)()
            f.scheduler.drain()
            assertEquals(VaultFailureCode.EXPIRED, failure)
            assertEquals(0, f.native.phraseReveals)
            assertFalse(f.coordinator.isBusy)
            assertEquals(1, f.sessions.cancelledAddressHandles.size)
            checkNotNull(release)(); f.scheduler.drain()
            assertFalse(f.coordinator.isBusy)
            assertEquals(0, f.native.phraseReveals)
        }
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

    @Test fun phrasePasscodeDenialAndItsLateAttemptCannotRevealWords() {
        val f = fixture(); f.existingVault()
        phrase(f); f.scheduler.drain()
        val lateAttempt = f.passcodePresenter.captureAttempt()

        f.passcodePresenter.fail(VaultFailureCode.DENIED)
        f.scheduler.drain()
        var lateResult: Result<ByteArray?>? = null
        lateAttempt(byteArrayOf(49, 50, 51, 52, 53, 54)) { lateResult = it }
        f.scheduler.drain()

        assertEquals(VaultFailureCode.DENIED, f.failure())
        assertEquals(VaultFailureCode.CANCELLED,
            (lateResult!!.exceptionOrNull() as VaultFailure).code)
        assertEquals(0, f.native.phraseReveals)
        assertEquals(1, f.sessions.cancelledAddressHandles.size)
        assertEquals(0, f.sessions.resets)
    }

    @Test fun phrasePinCancellationOriginSurvivesCoordinatorRetirement() {
        for (user in listOf(false, true)) {
            val f = fixture(); f.existingVault()
            phrase(f); f.scheduler.drain()
            f.passcodePresenter.fail(VaultFailureCode.CANCELLED, cancelledByUser = user)
            f.scheduler.drain()
            val failure = f.results.single().exceptionOrNull() as VaultFailure
            assertEquals(VaultFailureCode.CANCELLED, failure.code)
            assertEquals(user, failure.cancelledByUser)
            assertFalse(f.coordinator.isBusy)
            assertTrue(f.native.phrasePackets.isEmpty())
        }
    }

    @Test fun phraseBackgroundAndThrowingReceiverEraseDeliveredWords() {
        for (throwing in listOf(false, true)) {
            val f = fixture(); f.existingVault()
            if (throwing) f.coordinator.revealPhrase(phraseId, f.scheduler.now() + 120_000, {}, { it() }) {
                f.coordinator.consumePhrase(phraseId) { throw IllegalStateException() }
            }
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
        f.coordinator.revealPhrase(other, f.scheduler.now() + 120_000, {}, { it() }) {}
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
            assertEquals(0, f.native.phraseReveals)
            assertEquals(0, f.sessions.resets)
            assertEquals(status == null, f.coordinator.hasCleanupFault)
            assertEquals(if (status == 4) VaultFailureCode.BUSY else if (status == 7) VaultFailureCode.UNAVAILABLE else VaultFailureCode.STORAGE, f.failure())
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
    @Test fun addressScanAliasHidesLeaseAndStaysBoundUntilHiddenCleanup() {
        val f = fixture(); f.existingVault()
        var handle = ""
        f.addressScans.start(addressId) { handle = it.getOrThrow().handle }
        val leaseHex = f.native.activeScan!!.joinToString("") { "%02x".format(it) }
        assertNotEquals(leaseHex, handle)
        assertTrue(handle.matches(Regex("[0-9a-f]{64}")))
        assertFalse(f.addressScans.ownsHandle(leaseHex))
        f.addressScans.cancelHandle(leaseHex)
        assertTrue(f.addressScans.allowsCamera(handle))
        f.addressScans.cancelHandle(handle)
        f.scheduler.drain()
        assertTrue(f.addressScans.ownsHandle(handle))
        assertFalse(f.addressScans.allowsCamera(handle))
        f.addressScans.acknowledgeHidden(addressId) { assertTrue(it.isSuccess) }
        assertFalse(f.addressScans.ownsHandle(handle))
        val retired = handle
        f.addressScans.start(addressId) { handle = it.getOrThrow().handle }
        assertNotEquals(retired, handle)
        f.addressScans.cancelHandle(retired)
        assertTrue(f.addressScans.allowsCamera(handle))
        f.addressScans.cancelHandle(handle); f.scheduler.drain()
        f.addressScans.acknowledgeHidden(addressId) { assertTrue(it.isSuccess) }
    }

    private fun addressCandidate(f: Fixture): String {
        var handle: String? = null
        f.addressScans.start(addressId) { handle = it.getOrThrow().handle }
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
            AndroidQrLifetimeLease(token, AndroidQrLifetime.Untimed), bytes, stopped, 2,
            PrivateWorkEffects { TestPrivateWork() }.begin(RustPrivateWork.UNIFIED_SCAN) {}!!).getOrThrow()
        assertNotEquals("58".repeat(32), adopted.handle)
        assertNotEquals(capture.handle, adopted.handle)
        bytes.fill(0); token.fill(0)
        assertEquals(0, f.addressBegins)
        assertFalse(f.addressScans.allowsCamera(adopted.handle))
        f.addressScans.verify(addressId) { f.addressResults.add(it) }
        f.scheduler.drain()
        assertTrue(f.addressResults.single().isSuccess)
        assertEquals(1, f.native.addressVerifications)
        var drained: Result<Unit>? = null
        f.addressScans.cancelAndDrain(addressId) { drained = it }
        f.scheduler.drain()
        assertTrue(drained!!.isSuccess)
        assertTrue(f.addressScans.hasOwner)
        assertTrue(f.addressScans.ownsHandle(adopted.handle))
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
            val result = f.addressResults.single().getOrThrow()
            assertEquals(setOf("handle", "accountIndex", "verdict", "addressKind", "activeNetwork",
                "detectedNetwork", "receiverMask", "orchardState", "saplingState", "transparentState", "unsupportedMask",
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

            var blockedNetwork: Result<Unit>? = null
            f.coordinator.prepareNetworkEntry(ByteArray(32) { 9 }) { blockedNetwork = it }
            assertEquals(VaultFailureCode.BUSY,
                (blockedNetwork!!.exceptionOrNull() as VaultFailure).code)

            var blockedPassphrase: Result<ByteArray?>? = null
            assertFalse(f.coordinator.beginPassphrase(
                "ef".repeat(32),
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
        val malformed = listOf(valid.copyOf().also { it[48] = (it[48].toInt() xor 1).toByte() },
            valid.copyOf().also { it[559] = 1 },
            valid.copyOf().also { ByteBuffer.wrap(it).putInt(4, 11) }, valid.copyOf(559),
            ByteBuffer.allocate(560).putInt(99).array(), ByteBuffer.allocate(560).putInt(5).putInt(1).array())
        for (packet in malformed) {
            val f = fixture(); f.existingVault(); addressCandidate(f); f.native.addressPacketOverride = packet
            f.addressScans.verify(addressId) { f.addressResults.add(it) }; f.scheduler.drain(); f.success()
            assertTrue(f.addressResults.single().isFailure)
            assertTrue(f.addressScans.hasCleanupFault)
            assertTrue(f.addressWork.faulted)
            assertEquals(0, f.sessions.resets)
        }
    }

    @Test fun `address work stays registered until exact cleanup and a reported fault outlives it`() {
        val f = fixture(); f.existingVault()
        var handle: String? = null; f.addressScans.start(addressId) { handle = it.getOrThrow().handle }
        assertNotNull(handle); assertEquals(1, f.addressWork.pending.size)
        assertTrue(f.addressScans.cancel(addressId)); f.scheduler.drain(); f.success()
        assertEquals("Hidden acknowledgement still owns the exact work", 1, f.addressWork.pending.size)
        var hidden: Result<Boolean>? = null; f.addressScans.acknowledgeHidden(addressId) { hidden = it }
        assertEquals(true, hidden!!.getOrThrow())
        assertTrue(f.addressWork.pending.isEmpty()); assertFalse(f.addressWork.faulted)

        f.addressWork.fault()
        var refused: Result<String>? = null
        f.addressScans.start(addressId) { refused = it.map { adoption -> adoption.handle } }
        assertEquals(VaultFailureCode.STORAGE, (refused!!.exceptionOrNull() as VaultFailure).code)
        assertTrue(f.addressWork.pending.isEmpty())
    }

    @Test fun `address registration end failure reaches the exact hidden cleanup receipt`() {
        val f = fixture(); f.existingVault()
        f.addressScans.start(addressId) { assertTrue(it.isSuccess) }
        f.addressWork.failEnd = true
        assertTrue(f.addressScans.cancel(addressId)); f.scheduler.drain(); f.success()
        var hidden: Result<Boolean>? = null
        f.addressScans.acknowledgeHidden(addressId) { hidden = it }
        assertEquals(VaultFailureCode.STORAGE, (hidden!!.exceptionOrNull() as VaultFailure).code)
        assertTrue(f.addressScans.hasCleanupFault)
        assertTrue(f.addressWork.pending.isEmpty())
    }

    @Test fun `address result carries exact Sapling ownership without unsupported fallback`() {
        val expected = "ztestsapling1synthetic".encodeToByteArray()
        for ((state, verdict) in listOf(1 to 1, 2 to 2, 3 to 4)) {
            val result = VaultAddressVerification.parse(
                addressVerificationPacket(
                    address = expected,
                    verdict = verdict,
                    kind = 5,
                    receiverMask = 4,
                    orchardState = 0,
                    saplingState = state,
                ),
                expected,
                2,
            )
            val presentation = result.presentation("11".repeat(32))
            assertEquals(listOf("ownedReceive", "ownedChange", "foreign")[state - 1], presentation["verdict"])
            assertEquals(listOf("ownedReceive", "ownedChange", "foreign")[state - 1], presentation["saplingState"])
            assertEquals(0, presentation["unsupportedMask"])
            result.close()
        }
    }

    @Test fun `address viewing failures remain typed and do not invalidate replacement viewing context`() {
        for (status in listOf(14, 15)) {
            val f = fixture()
            f.existingVault()
            f.native.viewingReady = true
            addressCandidate(f)
            f.native.addressPacketOverride = ByteBuffer.allocate(560).putInt(status).array()
            f.addressScans.verify(addressId) { f.addressResults.add(it) }
            f.scheduler.drain()

            assertEquals(VaultFailureCode.UNAVAILABLE,
                (f.addressResults.single().exceptionOrNull() as VaultFailure).code)
            assertFalse(f.addressScans.hasCleanupFault)
            assertNull(f.coordinator.viewingInventoryFailure())
            assertEquals(0, f.sessions.resets)
        }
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

    @Test fun synchronousPromptCallbackAndCancellationReentryCannotDoubleComplete() {
        val f = fixture()
        f.create()
        f.scheduler.drain()
        assertTrue(f.results.single().isSuccess)
        assertEquals(1, f.native.confirmations)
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
        f.success()

        assertTrue(f.results.single().isSuccess)
        assertTrue(f.sessions.abortedDrafts.isEmpty())
        assertEquals(1, f.native.confirmations)
        assertTrue(f.native.viewingReady)
        assertFalse(f.native.viewingInstallPending)
        assertTrue(f.native.viewingCancelReferences.isEmpty())
    }


    @Test fun creationRetryCannotExtendTheOriginalDeadlineOrReviveAfterBackground() {
        for (expired in listOf(false, true)) {
            val f = fixture()
            f.retryableCreationFailures = 1
            f.create()
            f.scheduler.drain()
            f.success()
            assertTrue(f.results.isEmpty())
            val retry = f.creationRetries.single().second
            if (expired) f.scheduler.clock += 300_000 else f.coordinator.pause()
            assertFalse(retry())
            f.scheduler.drain()
            assertTrue(f.results.single().isFailure)
            if (expired) assertEquals(VaultFailureCode.EXPIRED, f.failure())
            assertEquals(0, f.native.confirmations)
            assertEquals(0, f.native.restores)
            assertFalse(f.native.viewingInstallPending)
            assertArrayEquals(ByteArray(32), f.native.viewingCancelReferences.single())
            assertFalse(f.blobs.contains())
            assertFalse(f.coordinator.isBusy)
        }
    }





    @Test fun confirmationCannotPersistAfterOriginalRecoveryDeadline() {
        val f = fixture()
        val deadline = f.scheduler.now() + 50
        f.native.afterConfirmation = { f.scheduler.clock = deadline }
        f.coordinator.createConfirmedDraft(AndroidVaultProfile.STRONGBOX, byteArrayOf(49,50,51,52,53,54),
            ByteArray(32), byteArrayOf(), deadline, f::creationRetry) { f.results.add(it) }
        f.scheduler.drain()
        f.success()
        assertEquals(VaultFailureCode.EXPIRED, f.failure())
        assertFalse(f.blobs.contains())
        assertEquals(1, f.keys.deleted)
        assertTrue(f.native.secretReferences.all { bytes -> bytes.all { it == 0.toByte() } })
    }

    @Test fun setupPinCancellationBeforeWorkerCannotIssueAuthorization() {
        val f = fixture()
        var probes = 0
        f.setupProbe = { probes++; ByteArray(32) { 9 } }
        var terminal: Result<ByteArray>? = null
        val cancel = f.coordinator.checkRecoveryPIN(AndroidVaultProfile.STRONGBOX,
            byteArrayOf(49, 50, 51, 52, 53, 54)) { terminal = it }
        cancel()
        assertNull(terminal)
        assertTrue(f.coordinator.isBusy)
        f.scheduler.drain()
        assertEquals(0, probes)
        assertTrue(f.releasedSetupGrants.isEmpty())
        assertEquals(VaultFailureCode.CANCELLED, (terminal!!.exceptionOrNull() as VaultFailure).code)
        assertFalse(f.coordinator.isBusy)
        assertFalse(f.coordinator.hasCleanupFault)
    }

    @Test fun setupPinWorkerFailureSurvivesCancellationAndDrainsWithoutAGrant() {
        val f = fixture()
        var terminal: Result<ByteArray>? = null
        lateinit var cancel: () -> Unit
        f.setupProbe = {
            cancel()
            assertNull(terminal)
            throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        }
        cancel = f.coordinator.checkRecoveryPIN(AndroidVaultProfile.STRONGBOX,
            byteArrayOf(49, 50, 51, 52, 53, 54)) { terminal = it }
        f.scheduler.workerOne()
        assertNull(terminal)
        f.scheduler.drain()
        assertEquals(VaultFailureCode.UNAVAILABLE, (terminal!!.exceptionOrNull() as VaultFailure).code)
        assertTrue(f.releasedSetupGrants.isEmpty())
        assertFalse(f.coordinator.isBusy)
        assertFalse(f.coordinator.hasCleanupFault)
    }

    @Test fun setupPinRetirementRejectsAQueuedGrantAndErasesBothBuffers() {
        for (background in listOf(false, true)) {
            val f = fixture()
            val digits = byteArrayOf(49, 50, 51, 52, 53, 54)
            val grant = ByteArray(32) { 9 }
            var borrowedDigits: ByteArray? = null
            f.setupProbe = { checked ->
                assertArrayEquals(byteArrayOf(49, 50, 51, 52, 53, 54), checked)
                borrowedDigits = checked
                grant
            }
            var terminal: Result<ByteArray>? = null
            val cancel = f.coordinator.checkRecoveryPIN(AndroidVaultProfile.STRONGBOX, digits) {
                terminal = it
            }
            assertArrayEquals(ByteArray(6), digits)
            f.scheduler.workerOne()
            assertArrayEquals(ByteArray(6), checkNotNull(borrowedDigits))
            assertNull(terminal)

            if (background) f.coordinator.pause() else cancel()
            f.scheduler.drain()

            assertArrayEquals(ByteArray(32) { 9 }, f.releasedSetupGrants.single())
            assertArrayEquals(ByteArray(32), grant)
            assertEquals(VaultFailureCode.CANCELLED, (terminal!!.exceptionOrNull() as VaultFailure).code)
            assertFalse(f.coordinator.isBusy)
            assertFalse(f.coordinator.hasCleanupFault)
            assertFalse(f.blobs.contains())
        }
    }

    @Test fun checkedSetupCommitFailuresTerminateWithoutRetryAndReleaseExactOwners() {
        for (mode in AndroidRecoverySession.Mode.entries) {
            for (code in listOf(VaultFailureCode.STORAGE, VaultFailureCode.PASSCODE_UNAVAILABLE,
                VaultFailureCode.PASSCODE_DELAYED)) {
                val f = fixture()
                val grant = ByteArray(32) { 9 }
                f.setupProbe = { grant }
                var checked: Result<ByteArray>? = null
                f.coordinator.checkRecoveryPIN(AndroidVaultProfile.STRONGBOX,
                    "123456".encodeToByteArray()) { checked = it }
                f.scheduler.drain()
                val authorization = checkNotNull(checked).getOrThrow()
                var preparedClosed = 0
                var attempts = 0
                var borrowedAuthorization: ByteArray? = null
                var borrowedDraft: ByteArray? = null
                var expectedDraft: ByteArray? = null
                f.authorizedCreationOverride = { token ->
                    assertArrayEquals(grant, token)
                    borrowedAuthorization = token
                    object : VaultProtectedCreation {
                        override val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                        override val commitsViewing = false
                        override val retryableFailure = true
                        private fun reject(lifetime: AndroidVaultLifetime,
                            ticket: AndroidVaultLifetime.Ticket, draft: ByteArray): ByteArray {
                            lifetime.requireActive(ticket)
                            borrowedDraft = draft
                            expectedDraft = draft.copyOf()
                            attempts++
                            throw VaultFailure(code, waitMs = 5_000)
                        }
                        override fun confirmAndPersist(authenticated: Cipher?, token: ByteArray, answers: ByteArray,
                            lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket,
                            viewingToken: ByteArray?): ByteArray = reject(lifetime, ticket, token)
                        override fun completeRestoreAndPersist(authenticated: Cipher?, token: ByteArray,
                            lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket,
                            viewingToken: ByteArray?): ByteArray = reject(lifetime, ticket, token)
                        override fun close() { preparedClosed++ }
                    }
                }
                val native = SyntheticRecoveryNative()
                val recovery = AndroidRecoverySession(native, { f.scheduler.now() }, mode)
                if (mode == AndroidRecoverySession.Mode.CREATE) {
                    recovery.startQuiz()
                    repeat(24) { recovery.chooseQuiz(recovery.quizGeneration, 0) }
                } else {
                    repeat(24) { recovery.replacePrefix(native.dictionaryWords[0]); recovery.select(0) }
                    recovery.beginConfirmation()
                }
                val submission = AndroidRecoverySubmission(recovery, AndroidVaultProfile.STRONGBOX,
                    f.coordinator, f::creationRetry)
                val terminal = mutableListOf<Result<Unit>>()
                submission.submit(ByteArray(0), authorization) { terminal.add(it) }
                assertTrue(submission.hasAcceptedWork)
                f.scheduler.drain()
                assertEquals(1, attempts)
                assertEquals(1, preparedClosed)
                assertEquals(code, (terminal.single().exceptionOrNull() as VaultFailure).code)
                assertTrue(f.creationRetries.isEmpty())
                assertFalse(submission.hasAcceptedWork)
                assertFalse(f.coordinator.isBusy)
                assertFalse(f.coordinator.hasCleanupFault)
                assertFalse(f.blobs.contains())
                assertTrue(checkNotNull(borrowedAuthorization).all { it == 0.toByte() })
                var cleanup: Result<Unit>? = null
                submission.cancel { cleanup = it }
                assertTrue(checkNotNull(cleanup).isSuccess)
                assertEquals(AndroidRecoverySession.Phase.CLOSED, recovery.phase)
                assertEquals("The accepted session must not abort its transferred token twice", 0, native.aborts)
                assertArrayEquals(checkNotNull(expectedDraft), f.sessions.abortedDrafts.single())
                assertTrue(checkNotNull(borrowedDraft).all { it == 0.toByte() })
                f.coordinator.releaseRecoveryPIN(authorization) { assertTrue(it.isSuccess) }
                f.scheduler.drain()
                assertEquals(1, f.releasedSetupGrants.size)
                assertArrayEquals(ByteArray(32) { 9 }, f.releasedSetupGrants.single())
                assertTrue(authorization.all { it == 0.toByte() })
                f.owner.close()
                assertNotNull(f.storageGate.observationTicket())
            }
        }
    }

    private fun submission(f: Fixture): AndroidRecoverySubmission {
        val native = SyntheticRecoveryNative()
        val recovery = AndroidRecoverySession(native, { f.scheduler.now() }, AndroidRecoverySession.Mode.CREATE)
        recovery.startQuiz()
        repeat(24) { recovery.chooseQuiz(recovery.quizGeneration, 0) }
        assertTrue(recovery.quizVerified)
        return AndroidRecoverySubmission(recovery, AndroidVaultProfile.STRONGBOX, f.coordinator, f::creationRetry)
    }

    @Test fun immediateAcceptedRecoveryRecordsAcceptanceBeforeItsTerminalCallback() {
        val f = fixture()
        f.scheduler.inlineWork = true
        val submission = submission(f)
        var terminal: Result<Unit>? = null
        submission.submit(byteArrayOf(49,50,51,52,53,54)) {
            assertTrue(submission.wasAccepted)
            terminal = it
        }
        assertTrue(checkNotNull(terminal).isSuccess)
        assertTrue(submission.wasAccepted)
        assertFalse(submission.hasAcceptedWork)
        assertTrue(f.blobs.contains())
    }

    @Test fun synchronousRecoveryRefusalNeverRecordsAcceptedSaveWork() {
        val f = fixture()
        f.coordinator.pause()
        val submission = submission(f)
        var terminal: Result<Unit>? = null
        submission.submit(byteArrayOf(49,50,51,52,53,54)) {
            assertFalse(submission.wasAccepted)
            terminal = it
        }
        assertTrue(checkNotNull(terminal).isFailure)
        assertFalse(submission.wasAccepted)
        assertFalse(f.blobs.contains())
    }

    @Test fun heldSaveWithoutAFlutterFrameCannotCancelCommitOrReleaseItsRoot() {
        val f = fixture()
        val submission = submission(f)
        var cancellations = 0
        lateinit var owner: SetupFlowOwner
        owner = SetupFlowOwner(testSetupPrivateWork(), "ab".repeat(32), "Biometrics", AndroidVaultBiometrics.Availability.NO_HARDWARE,
            { _, _ -> }, {
                cancellations++
                submission.cancel { cleanup -> owner.finish(if (cleanup.isSuccess)
                    submission.terminalOutcome ?: Result.failure(VaultFailure(VaultFailureCode.CANCELLED)) else cleanup) }
            })
        val lock = SetupFlowRequest(owner.id, owner.generation, 1, method = WalletCredentialMethod.PIN)
        owner.continueFlow(lock) {}
        submission.submit(byteArrayOf(49,50,51,52,53,54)) { owner.finish(it) }
        assertTrue(submission.hasAcceptedWork)
        owner.publishPublic(SetupBackupPhase.SAVING)
        val saving = SetupFlowRequest(owner.id, owner.generation, 3)
        var completed: Map<String, Any>? = null
        owner.awaitCompletion(saving) { completed = it }
        f.scheduler.clock += 10_001
        assertEquals(0, cancellations)
        assertTrue(f.owner.isCurrent)
        assertNull(f.storageGate.observationTicket())
        assertTrue(f.coordinator.isBusy)
        assertFalse(f.blobs.contains())
        assertNull(completed)
        f.scheduler.drain()
        assertTrue(f.blobs.contains())
        assertEquals("completed", completed!!["phase"])
        assertEquals(0, cancellations)
        assertFalse(f.coordinator.hasCleanupFault)
        try { owner.continueFlow(saving) {}; fail("Old request cannot restart a terminal parent") }
        catch (failure: VaultFailure) { assertEquals(VaultFailureCode.CANCELLED, failure.code) }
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
        f.coordinator.exportAccount("01".repeat(32)) { f.results.add(it.map { pair -> pair.first }) }
        assertEquals(VaultFailureCode.STORAGE, f.failure())
    }

    @Test fun recoveryCancelJoinsQueuedCompletedPublicationAndRetainsActualSuccess() {
        val f = fixture()
        val submission = submission(f)
        var ordinaryReplies = 0
        var cleanup: Result<Unit>? = null
        submission.submit(byteArrayOf(49,50,51,52,53,54)) { ordinaryReplies++ }
        val operation = AndroidVaultCoordinator::class.java.getDeclaredField("operation").apply { isAccessible = true }
        f.scheduler.until { operation.get(f.coordinator) == null }
        assertTrue(f.blobs.contains())
        assertNull(submission.terminalOutcome)
        submission.cancel { cleanup = it }
        assertNull(cleanup)
        f.scheduler.drain()
        assertTrue(checkNotNull(cleanup).isSuccess)
        assertTrue(checkNotNull(submission.terminalOutcome).isSuccess)
        assertEquals(0, ordinaryReplies)
        assertFalse(f.coordinator.hasCleanupFault)
    }

    @Test fun recoveryCancelDuringUnsettledDurableMutationRetainsStorageUncertainty() {
        val f = fixture()
        f.reportDurableCreation = true
        val submission = submission(f)
        var cleanup: Result<Unit>? = null
        submission.submit(byteArrayOf(49,50,51,52,53,54)) { fail("Cancellation owns delivery") }
        f.scheduler.until { f.blobs.contains() }
        submission.cancel { cleanup = it }
        f.scheduler.drain()
        assertEquals(VaultFailureCode.STORAGE, (checkNotNull(cleanup).exceptionOrNull() as VaultFailure).code)
        assertEquals(VaultFailureCode.STORAGE,
            (checkNotNull(submission.terminalOutcome).exceptionOrNull() as VaultFailure).code)
        assertTrue(f.coordinator.hasCleanupFault)
    }

}

/** Existing single-record storage fixtures exercise generic coordinator ownership only.
 * This adapter is excluded from the production APK; it cannot provide multi-wallet auth. */
private fun AndroidVaultStore.coordinatorFixture():VaultProtectedStore {
    val record=this
    fun creation(prepared: VaultProtectedCreation) = object : VaultProtectedCreation by prepared {
        override fun confirmAndPersist(
            authenticated: Cipher?,
            token: ByteArray,
            answers: ByteArray,
            lifetime: AndroidVaultLifetime,
            ticket: AndroidVaultLifetime.Ticket,
            viewingToken: ByteArray?,
        ): ByteArray = prepared.confirmAndPersist(
            prepared.cipher, token, answers, lifetime, ticket, viewingToken,
        )

        override fun completeRestoreAndPersist(
            authenticated: Cipher?,
            token: ByteArray,
            lifetime: AndroidVaultLifetime,
            ticket: AndroidVaultLifetime.Ticket,
            viewingToken: ByteArray?,
        ): ByteArray = prepared.completeRestoreAndPersist(
            prepared.cipher, token, lifetime, ticket, viewingToken,
        )
    }
    fun plain(read: VaultProtectedRead) = object : VaultProtectedRead by read {
        override fun finish(
            authenticated: Cipher?,
            lifetime: AndroidVaultLifetime,
            ticket: AndroidVaultLifetime.Ticket,
        ): ByteArray = read.finish(read.cipher, lifetime, ticket)
    }
    fun selected(read: VaultProtectedRead) = object : VaultSelectedRead {
        override val cipher = read.cipher
        override fun finish(
            authenticated: Cipher?,
            lifetime: AndroidVaultLifetime,
            ticket: AndroidVaultLifetime.Ticket,
        ): ByteArray = throw VaultFailure(VaultFailureCode.INVALID_INPUT)

        override fun finishWithPasscode(
            passcode: ByteArray,
            lifetime: AndroidVaultLifetime,
            ticket: AndroidVaultLifetime.Ticket,
        ): ByteArray = read.finish(read.cipher, lifetime, ticket)

        override fun close() = read.close()
    }
    fun words(read: VaultProtectedRead) = object : VaultWordRead {
        override val cipher = read.cipher
        private var authorized = false
        private var consumed = false
        override fun finish(authenticated: Cipher?, lifetime: AndroidVaultLifetime,
            ticket: AndroidVaultLifetime.Ticket): ByteArray = error("No generic word read")
        override fun finishWithPasscode(passcode: ByteArray, lifetime: AndroidVaultLifetime,
            ticket: AndroidVaultLifetime.Ticket): ByteArray = error("Word authorization and consumption are separate")
        override fun prepareWithCredential(credential: ByteArray, lifetime: AndroidVaultLifetime,
            ticket: AndroidVaultLifetime.Ticket): VaultCredentialAttempt {
            lifetime.requireActive(ticket)
            return object : VaultCredentialAttempt {
                override val binding: WalletCredentialBinding? = null
                override fun commit(lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket): ByteArray {
                    lifetime.requireActive(ticket)
                    authorized = true
                    return ByteArray(0)
                }
                override fun close() = Unit
            }
        }
        override fun consumeWords(lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket): ByteArray {
            lifetime.requireActive(ticket)
            check(authorized && !consumed)
            consumed = true
            return read.finish(read.cipher, lifetime, ticket)
        }
        override fun close() = read.close()
    }
    fun lazySelected(
        begin: () -> ByteArray,
        prepare: (ByteArray) -> VaultProtectedRead,
    ) = object : VaultSelectedRead {
        override val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        private val prepared = AtomicReference<VaultProtectedRead?>()

        override fun finish(
            authenticated: Cipher?,
            lifetime: AndroidVaultLifetime,
            ticket: AndroidVaultLifetime.Ticket,
        ): ByteArray = throw VaultFailure(VaultFailureCode.INVALID_INPUT)

        override fun finishWithPasscode(
            passcode: ByteArray,
            lifetime: AndroidVaultLifetime,
            ticket: AndroidVaultLifetime.Ticket,
        ): ByteArray {
            val read = prepare(begin())
            if (!prepared.compareAndSet(null, read)) {
                read.close()
                throw VaultFailure(VaultFailureCode.CANCELLED)
            }
            return read.finish(read.cipher, lifetime, ticket)
        }

        override fun close() { prepared.getAndSet(null)?.close() }
    }
    return object:VaultProtectedStore {
        override fun prepareCreation(profile:AndroidVaultProfile,passcode:ByteArray)=creation(record.prepareCreation(profile))
        override fun preparePhraseReveal(handle:ByteArray)=words(record.preparePhraseReveal(handle))
        override fun prepareRoundSigning(lease:ByteArray,terminal:ByteArray,onPublished:()->Unit)=selected(record.prepareRoundSigning(lease,terminal,onPublished))
        override fun prepareNetworkEntry(token:ByteArray)=plain(record.prepareNetworkEntry(token))
        override fun preparePassphraseOpen(token:ByteArray)=plain(record.preparePassphraseOpen(token))
        override fun preparePresentation(name:ByteArray,avatar:Int,session:ByteArray):VaultProtectedRead=error("No multi-wallet operation in single-record fixture")
        override fun prepareWalletAction(kind:Int,passcode:ByteArray,authorization:ByteArray):VaultProtectedRead=error("No multi-wallet operation in single-record fixture")
    }
}
