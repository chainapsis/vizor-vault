package com.chainapsis.seal

import android.app.Activity
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import java.nio.ByteBuffer
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import javax.crypto.Cipher

internal enum class VaultAuthReason(val resourceId: Int) {
    CREATE(R.string.native_auth_create),
    VIEWING_INSTALL(R.string.native_auth_viewing_install),
    NETWORK_ENTRY(R.string.native_auth_network_entry),
    SIGN_TRANSACTION(R.string.native_auth_sign_transaction),
    SIGN_TRANSACTIONS(R.string.native_auth_sign_transactions),
    PHRASE_REVEAL(R.string.native_auth_phrase_reveal),
    PASSPHRASE_OPEN(R.string.native_auth_passphrase_open),
    WALLET_CHANGE(R.string.native_auth_network_entry),
    WALLET_REMOVAL(R.string.native_auth_retirement),
}

internal object VaultAuthPrompt {
    val titleResource = R.string.native_auth_vault_title
    fun retryMessage(code: VaultFailureCode): Int = when (code.authenticationOutcome()) {
        VaultFailureCode.AUTHENTICATION_CANCELLED -> R.string.native_auth_cancelled
        VaultFailureCode.AUTHENTICATION_FAILED -> R.string.native_auth_failed
        VaultFailureCode.AUTHENTICATION_LOCKED -> R.string.native_auth_locked
        VaultFailureCode.AUTHENTICATION_TIMEOUT -> R.string.native_auth_timeout
        else -> R.string.native_auth_unavailable
    }
}

internal interface VaultAuthenticator {
    fun authenticate(
        cipher: Cipher, reason: VaultAuthReason,
        success: (Cipher?) -> Unit, failure: (VaultFailureCode) -> Unit,
    ): AutoCloseable
}

internal fun vaultAuthenticationError(code: Int): VaultFailureCode = when (code) {
    BiometricPrompt.BIOMETRIC_ERROR_CANCELED,
    BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED -> VaultFailureCode.CANCELLED
    BiometricPrompt.BIOMETRIC_ERROR_TIMEOUT -> VaultFailureCode.AUTHENTICATION_TIMEOUT
    BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT,
    BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT_PERMANENT -> VaultFailureCode.AUTHENTICATION_LOCKED
    BiometricPrompt.BIOMETRIC_ERROR_HW_NOT_PRESENT,
    BiometricPrompt.BIOMETRIC_ERROR_NO_BIOMETRICS,
    BiometricPrompt.BIOMETRIC_ERROR_NO_DEVICE_CREDENTIAL,
    BiometricPrompt.BIOMETRIC_ERROR_SECURITY_UPDATE_REQUIRED,
    BiometricPrompt.BIOMETRIC_ERROR_HW_UNAVAILABLE -> VaultFailureCode.AUTHENTICATION_UNAVAILABLE
    else -> VaultFailureCode.AUTHENTICATION_FAILED
}

private class SystemVaultAuthenticator(private val activity: Activity) : VaultAuthenticator {
    override fun authenticate(
        cipher: Cipher, reason: VaultAuthReason,
        success: (Cipher?) -> Unit, failure: (VaultFailureCode) -> Unit,
    ): AutoCloseable {
        val cancellation = CancellationSignal()
        val prompt = BiometricPrompt.Builder(activity)
            .setTitle(activity.getString(VaultAuthPrompt.titleResource))
            .setSubtitle(activity.getString(reason.resourceId))
            .setAllowedAuthenticators(
                BiometricManager.Authenticators.DEVICE_CREDENTIAL,
            ).build()
        prompt.authenticate(BiometricPrompt.CryptoObject(cipher), cancellation, activity.mainExecutor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    success(result.cryptoObject?.cipher)
                }
                override fun onAuthenticationError(code: Int, message: CharSequence) {
                    // The framework message is intentionally not forwarded/logged.
                    failure(vaultAuthenticationError(code))
                }
                // onAuthenticationFailed is a failed attempt, not completion.
            })
        return AutoCloseable { cancellation.cancel() }
    }
}

internal interface VaultScheduler {
    fun now(): Long
    fun requireMain()
    fun worker(body: () -> Unit)
    fun main(body: () -> Unit)
    fun timeout(milliseconds: Long, body: () -> Unit): AutoCloseable
}

internal class SystemVaultScheduler : VaultScheduler {
    private val main = Handler(Looper.getMainLooper())
    override fun now() = SystemClock.elapsedRealtime()
    override fun requireMain() { check(Looper.myLooper() == Looper.getMainLooper()) }
    override fun worker(body: () -> Unit) { worker.execute(body) }
    override fun main(body: () -> Unit) { main.post(body) }
    override fun timeout(milliseconds: Long, body: () -> Unit): AutoCloseable {
        val runnable = Runnable(body)
        main.postDelayed(runnable, milliseconds)
        return AutoCloseable { main.removeCallbacks(runnable) }
    }
    private companion object { val worker = Executors.newSingleThreadExecutor() }
}

internal interface VaultNativeSessions {
    fun begin(binding: ByteArray): ByteArray
    fun beginIndependentBatch(binding: ByteArray): ByteArray
    fun beginPhrase(): ByteArray
    fun renderResponse(lease: ByteArray, response: ByteArray): ByteArray
    fun renderAccount(account: ByteArray): ByteArray =
        NativeBridge.vaultRenderAccount(account)
    fun beginAccountExport(kind: Int, intent: ByteArray): ByteArray
    fun finishAccountExport(token: ByteArray): ByteArray = throw VaultFailure(VaultFailureCode.NATIVE)
    fun cancelAccountExport(token: ByteArray): Int
    fun beginPassphrase(): ByteArray = throw VaultFailure(VaultFailureCode.NATIVE)
    fun submitPassphrase(
        token: ByteArray,
        first: ByteBuffer,
        firstLength: Int,
        confirmation: ByteBuffer,
        confirmationLength: Int,
    ): Int = throw VaultFailure(VaultFailureCode.NATIVE)
    fun commitPassphrase(token: ByteArray): Int = throw VaultFailure(VaultFailureCode.NATIVE)
    fun cancelPassphrase(token: ByteArray): Int = throw VaultFailure(VaultFailureCode.NATIVE)
    fun beginPassphraseClose(): ByteArray = ByteBuffer.allocate(36).putInt(15).array()
    fun commitPassphraseClose(token: ByteArray): Int = throw VaultFailure(VaultFailureCode.NATIVE)
    fun passphraseStatus(): ByteArray = ByteBuffer.allocate(8).putInt(14).putInt(0).array()
    fun status(lease: ByteArray): Int
    fun abortSigning(lease: ByteArray, reason: Int): Int
    fun abortDraft(token: ByteArray): Int
    fun cancelHandle(handle: ByteArray): Int
    fun reset(): Boolean
}

internal class VaultBeginRejection(status: Int) : Exception("native_begin_rejected") {
    val code = when (status) {
        11 -> VaultFailureCode.NETWORK_MISMATCH
        13 -> VaultFailureCode.RESOURCE_LIMIT
        19 -> VaultFailureCode.UNSUPPORTED_ADDRESS
        20 -> VaultFailureCode.CONSENSUS_BRANCH_EXPIRY
        21 -> VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED
        1 -> VaultFailureCode.INVALID_INPUT
        2 -> VaultFailureCode.NATIVE
        3 -> VaultFailureCode.BINDING_MISMATCH
        8 -> VaultFailureCode.SIGNING_FAILED
        4 -> VaultFailureCode.BUSY
        5 -> VaultFailureCode.EXPIRED
        7, 14, 15 -> VaultFailureCode.UNAVAILABLE
        22 -> VaultFailureCode.UNSUPPORTED_REQUEST
        23 -> VaultFailureCode.UNSUPPORTED_VERSION
        26 -> VaultFailureCode.ROUND_CONTINUATION_UNAVAILABLE
        else -> throw IllegalArgumentException("Unknown native begin status")
    }
}

private object DirectVaultNativeSessions : VaultNativeSessions {
    override fun beginPhrase() = consumeNativeBeginPacket(NativeBridge.beginPhraseReveal())
    override fun begin(binding: ByteArray): ByteArray {
        if (binding.size != 128) throw VaultBeginRejection(1)
        return consumeNativeBeginPacket(NativeBridge.beginNativeOperation(binding))
    }
    override fun beginIndependentBatch(binding: ByteArray): ByteArray {
        if (binding.size != 96) throw VaultBeginRejection(1)
        return consumeNativeBeginPacket(NativeBridge.beginIndependentBatchOperation(binding))
    }
    override fun status(lease: ByteArray) = NativeBridge.nativeOperationStatus(lease)
    override fun renderResponse(lease: ByteArray, response: ByteArray) = NativeBridge.renderNativeResponse(lease, response)
    override fun renderAccount(account: ByteArray) =
        NativeBridge.vaultRenderAccount(account)
    override fun beginAccountExport(kind: Int, intent: ByteArray) =
        NativeBridge.vaultExportBegin(kind, intent)
    override fun finishAccountExport(token: ByteArray) = NativeBridge.vaultExportFinish(token)
    override fun cancelAccountExport(token: ByteArray) = NativeBridge.vaultExportCancel(token)
    override fun beginPassphrase() = consumeNativeBeginPacket(NativeBridge.passphraseBegin())
    override fun submitPassphrase(
        token: ByteArray,
        first: ByteBuffer,
        firstLength: Int,
        confirmation: ByteBuffer,
        confirmationLength: Int,
    ) = NativeBridge.passphraseSubmit(token, first, firstLength, confirmation, confirmationLength)
    override fun commitPassphrase(token: ByteArray) = NativeBridge.passphraseCommit(token)
    override fun cancelPassphrase(token: ByteArray) = NativeBridge.passphraseCancel(token)
    override fun beginPassphraseClose() = NativeBridge.passphraseCloseBegin()
    override fun commitPassphraseClose(token: ByteArray) = NativeBridge.passphraseCloseCommit(token)
    override fun passphraseStatus() = NativeBridge.passphraseStatus()
    override fun abortSigning(lease: ByteArray, reason: Int) = NativeBridge.abortNativeOperation(lease, reason)
    override fun abortDraft(token: ByteArray) = NativeBridge.vaultAbort(token)
    override fun cancelHandle(handle: ByteArray) = NativeBridge.cancelNativeHandle(handle)
    override fun reset() = NativeBridge.resetOwner()
}

internal fun consumeNativeBeginPacket(packet: ByteArray): ByteArray {
    try {
        if (packet.size != 36) throw VaultFailure(VaultFailureCode.NATIVE)
        val status = ByteBuffer.wrap(packet).int
        if (status != 0) {
            if ((4 until packet.size).any { packet[it] != 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
            if (status == 9) throw VaultFailure(VaultFailureCode.STORAGE)
            throw VaultBeginRejection(status)
        }
        if ((4 until packet.size).all { packet[it] == 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
        return packet.copyOfRange(4, 36)
    } finally { packet.fill(0) }
}

internal fun consumeQrLifetimeLeasePacket(packet: ByteArray, now: Long): AndroidQrLifetimeLease {
    try {
        if (packet.size != 44) throw VaultFailure(VaultFailureCode.NATIVE)
        val fields = ByteBuffer.wrap(packet)
        val status = fields.int
        val lease = ByteArray(32).also(fields::get)
        val kind = fields.int
        val remainingMs = fields.int
        val nonzero = lease.any { it != 0.toByte() }
        if (status != 0) {
            lease.fill(0)
            if (nonzero || kind != 0 || remainingMs != 0) throw VaultFailure(VaultFailureCode.NATIVE)
            if (status == 9) throw VaultFailure(VaultFailureCode.STORAGE)
            throw VaultBeginRejection(status)
        }
        val lifetime = AndroidQrLifetime.capture(kind, remainingMs, now)
        if (!nonzero || lifetime == null) {
            lease.fill(0)
            throw VaultFailure(VaultFailureCode.NATIVE)
        }
        return AndroidQrLifetimeLease(lease, lifetime)
    } finally { packet.fill(0) }
}

internal fun consumePassphraseStatusPacket(packet: ByteArray): AndroidPassphraseContextKind {
    try {
        if (packet.size != 8) throw VaultFailure(VaultFailureCode.NATIVE)
        val source = ByteBuffer.wrap(packet)
        val status = source.int
        val kind = source.int
        if (status != 0) {
            if (status == 4 && kind in 0..1) return AndroidPassphraseContextKind.UNAVAILABLE
            if (kind != 0) throw VaultFailure(VaultFailureCode.NATIVE)
            return AndroidPassphraseContextKind.UNAVAILABLE
        }
        return when (kind) {
            1 -> AndroidPassphraseContextKind.BASE
            2 -> AndroidPassphraseContextKind.PASSPHRASE
            else -> throw VaultFailure(VaultFailureCode.NATIVE)
        }
    } finally { packet.fill(0) }
}

private sealed interface PassphraseCloseBegin {
    data object Absent : PassphraseCloseBegin
    class Owned(val token: ByteArray) : PassphraseCloseBegin
}

private fun consumePassphraseCloseBeginPacket(packet: ByteArray): PassphraseCloseBegin {
    try {
        if (packet.size != 36) throw VaultFailure(VaultFailureCode.STORAGE)
        val status = ByteBuffer.wrap(packet).int
        val zeroTail = (4 until packet.size).all { packet[it] == 0.toByte() }
        if (status == 15 && zeroTail) return PassphraseCloseBegin.Absent
        if (status != 0 || zeroTail) throw VaultFailure(VaultFailureCode.STORAGE)
        return PassphraseCloseBegin.Owned(packet.copyOfRange(4, 36))
    } finally { packet.fill(0) }
}

internal fun consumeNativeDisplayPacket(packet: ByteArray): ByteArray {
    try {
        if (packet.size !in 4..(4 + 96 * 1024)) throw VaultFailure(VaultFailureCode.NATIVE)
        val status = ByteBuffer.wrap(packet).int
        if (status != 0) {
            if (packet.size != 4) throw VaultFailure(VaultFailureCode.NATIVE)
            throw VaultFailure(when (status) {
                11 -> VaultFailureCode.NETWORK_MISMATCH
                13 -> VaultFailureCode.RESOURCE_LIMIT
                19 -> VaultFailureCode.UNSUPPORTED_ADDRESS
                20 -> VaultFailureCode.CONSENSUS_BRANCH_EXPIRY
                21 -> VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED
                1 -> VaultFailureCode.INVALID_INPUT
                3 -> VaultFailureCode.BINDING_MISMATCH
                8 -> VaultFailureCode.SIGNING_FAILED
                9 -> VaultFailureCode.STORAGE
                5 -> VaultFailureCode.EXPIRED
                22 -> VaultFailureCode.UNSUPPORTED_REQUEST
                23 -> VaultFailureCode.UNSUPPORTED_VERSION
                26 -> VaultFailureCode.ROUND_CONTINUATION_UNAVAILABLE
                else -> VaultFailureCode.NATIVE
            })
        }
        if (packet.size == 4) throw VaultFailure(VaultFailureCode.NATIVE)
        return packet.copyOfRange(4, packet.size)
    } finally { packet.fill(0) }
}

/** Account renderer metadata is unbound; the export owner retains its captured lifetime. */
internal fun consumeNativeAccountDisplayPacket(packet: ByteArray): ByteArray {
    try {
        if (packet.size !in 12..(12 + 96 * 1024)) throw VaultFailure(VaultFailureCode.NATIVE)
        val fields = ByteBuffer.wrap(packet)
        val status = fields.int
        val kind = fields.int
        val remainingMs = fields.int
        if (kind != 0 || remainingMs != 0) throw VaultFailure(VaultFailureCode.NATIVE)
        if (status != 0) {
            if (packet.size != 12) throw VaultFailure(VaultFailureCode.NATIVE)
            throw VaultFailure(when (status) {
                11 -> VaultFailureCode.NETWORK_MISMATCH
                13 -> VaultFailureCode.RESOURCE_LIMIT
                19 -> VaultFailureCode.UNSUPPORTED_ADDRESS
                20 -> VaultFailureCode.CONSENSUS_BRANCH_EXPIRY
                21 -> VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED
                1 -> VaultFailureCode.INVALID_INPUT
                3 -> VaultFailureCode.BINDING_MISMATCH
                8 -> VaultFailureCode.SIGNING_FAILED
                9 -> VaultFailureCode.STORAGE
                5 -> VaultFailureCode.EXPIRED
                22 -> VaultFailureCode.UNSUPPORTED_REQUEST
                23 -> VaultFailureCode.UNSUPPORTED_VERSION
                else -> VaultFailureCode.NATIVE
            })
        }
        return AccountReveal.validateOwnedDisplay(packet.copyOfRange(12, packet.size))
    } finally { packet.fill(0) }
}

internal enum class AndroidAccountExportKind(val nativeValue: Int) {
    ACCOUNT(1),
}

internal enum class AndroidPassphraseSubmitResult {
    ACCEPTED,
    INVALID_INPUT,
    RESOURCE_LIMIT,
    MISMATCH,
}

internal enum class AndroidPassphraseContextKind {
    BASE,
    PASSPHRASE,
    UNAVAILABLE,
}

internal fun decodeAccountExportIntent(id: String): ByteArray {
    if (id.length != 64 || id.any { it !in '0'..'9' && it !in 'a'..'f' }) {
        throw VaultFailure(VaultFailureCode.NATIVE)
    }
    return ByteArray(32) { index ->
        val high = id[index * 2].digitToInt(16)
        val low = id[index * 2 + 1].digitToInt(16)
        ((high shl 4) or low).toByte()
    }
}

internal fun consumeNativeProductPacket(packet: ByteArray, maximumSize: Int): ByteArray {
    try {
        if (packet.size !in 4..(4 + maximumSize)) throw VaultFailure(VaultFailureCode.NATIVE)
        val status = ByteBuffer.wrap(packet).int
        if (status != 0) {
            if (packet.size != 4) throw VaultFailure(VaultFailureCode.NATIVE)
            throw VaultFailure(when (status) {
                11 -> VaultFailureCode.NETWORK_MISMATCH
                13 -> VaultFailureCode.RESOURCE_LIMIT
                19 -> VaultFailureCode.UNSUPPORTED_ADDRESS
                20 -> VaultFailureCode.CONSENSUS_BRANCH_EXPIRY
                1 -> VaultFailureCode.INVALID_INPUT
                3 -> VaultFailureCode.BINDING_MISMATCH
                8 -> VaultFailureCode.SIGNING_FAILED
                9 -> VaultFailureCode.STORAGE
                4 -> VaultFailureCode.BUSY
                5 -> VaultFailureCode.EXPIRED
                21 -> VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED
                22 -> VaultFailureCode.UNSUPPORTED_REQUEST
                23 -> VaultFailureCode.UNSUPPORTED_VERSION
                7, 14, 15 -> VaultFailureCode.UNAVAILABLE
                26 -> VaultFailureCode.ROUND_CONTINUATION_UNAVAILABLE
                else -> VaultFailureCode.NATIVE
            })
        }
        if (packet.size == 4) throw VaultFailure(VaultFailureCode.NATIVE)
        return packet.copyOfRange(4, packet.size)
    } finally { packet.fill(0) }
}

internal class AndroidViewingInstallOwner(
    token: ByteArray,
    private val native: VaultNativeAccess,
) {
    private var owned: ByteArray? = token.copyOf()

    init { token.fill(0) }

    @Synchronized fun copyToken(): ByteArray = owned?.copyOf()
        ?: throw VaultFailure(VaultFailureCode.CANCELLED)

    @Synchronized fun commit(): Boolean {
        val token = owned ?: return false
        owned = null
        return try {
            if (native.viewingInstallCommit(token) == 0) true
            else {
                native.viewingInstallCancel(token)
                false
            }
        } finally { token.fill(0) }
    }

    @Synchronized fun cancel(): Boolean {
        val token = owned ?: return true
        owned = null
        return try { native.viewingInstallCancel(token) in setOf(0, 2, 5, 15) }
        finally { token.fill(0) }
    }
}

internal object AndroidViewingBootstrapState {
    enum class State { UNATTEMPTED, RETRY_REQUIRED, READY, INVALIDATED }
    private var state = State.UNATTEMPTED
    private var retryReason: VaultFailureCode? = null

    fun retryable(reason: VaultFailureCode): Boolean = reason.isAuthenticationRetryable() ||
        reason in setOf(VaultFailureCode.EXPIRED, VaultFailureCode.INACTIVE, VaultFailureCode.BUSY)

    @Synchronized fun classify(nativeStatus: Int): VaultFailureCode? {
        if (nativeStatus == 0) {
            ready()
            return null
        }
        return when (state) {
            State.UNATTEMPTED -> VaultFailureCode.AUTHENTICATION_REQUIRED
            State.RETRY_REQUIRED -> retryReason ?: VaultFailureCode.UNAVAILABLE
            State.READY, State.INVALIDATED -> VaultFailureCode.UNAVAILABLE
        }
    }

    @Synchronized fun retryRequired(reason: VaultFailureCode) {
        require(retryable(reason))
        retryReason = reason
        state = State.RETRY_REQUIRED
    }
    @Synchronized fun ready() { retryReason = null; state = State.READY }
    @Synchronized fun invalidated() { retryReason = null; state = State.INVALIDATED }
    @Synchronized fun removed() { retryReason = null; state = State.UNATTEMPTED }
}

/// Native product UI owns this coordinator. Flutter can never supply a secret,
/// authentication-success boolean, or CryptoObject through a channel.
internal class AndroidVaultCoordinator(
    private val store: (AndroidVaultStorageGate.Owner) -> VaultProtectedStore,
    private val admission: AndroidRustAdmission,
    private val authenticator: VaultAuthenticator,
    private val scheduler: VaultScheduler,
    private val sessions: VaultNativeSessions,
    private val owner: () -> AndroidVaultStorageGate.Owner,
    private val onCustodyAdmission: () -> Unit,
    private val sharedSpendLeaseStatus: (SharedSpendProfile, ByteArray) -> Int = { profile, lease ->
        DirectSharedSpendNative.status(profile, lease)
    },
    private val sharedSpendLeaseAbort: (SharedSpendProfile, ByteArray) -> Int = { profile, lease ->
        DirectSharedSpendNative.abort(profile, lease)
    },
    private val sharedSpendLeaseRollback: (SharedSpendProfile, ByteArray) -> ByteArray = { profile, lease ->
        DirectSharedSpendNative.rollback(profile, lease)
    },
    private val nativeAccess: VaultNativeAccess = DirectVaultNativeAccess,
    private val credentialHandoff: CredentialHandoff = NoCredentialHandoff,
    private val walletAuthorizationCancel: (ByteArray) -> Boolean = WalletNative::cancel,
) : SharedSpendProtectedAccess {
    private enum class Phase {
        INPUT,
        PREPARING,
        READY_TO_AUTHENTICATE,
        AUTHENTICATING,
        AUTH_RETRY_READY,
        RUNNING,
        RESPONDED,
        RENDERING,
        DISPLAY_READY,
        FINISHED,
    }
    private sealed interface Intent {
        class Create(
            val profile: AndroidVaultProfile,
            var passcode: ByteArray,
            val draft: ByteArray,
            val answers: ByteArray,
            val restored: Boolean,
            val viewing: AndroidViewingInstallOwner,
            val authenticationRetry: (VaultFailureCode, () -> Boolean) -> Unit,
        ) : Intent
        class Presentation(val name:ByteArray,val avatar:Int,val session:ByteArray):Intent
        class Wallet(val kind:Int,val passcode:ByteArray,val authorization:ByteArray):Intent
        class ViewingInstall(val viewing: AndroidViewingInstallOwner) : Intent
        class NetworkEntry(val token: ByteArray) : Intent
        class AccountExport(
            val id: String,
            val kind: AndroidAccountExportKind,
            val token: ByteArray,
            val admissionTicket: Long,
        ) : Intent
        class SharedSpendSign(val id: String, val profile: SharedSpendProfile, val lease: ByteArray) : Intent
        class RoundSign(val id: String, val lease: ByteArray, val requestRetire: ByteArray, val terminal: ByteArray) : Intent {
            val published = AtomicBoolean(false)
        }
        class Sign(val lease: ByteArray) : Intent
        class PhraseReveal(val id: String, val handle: ByteArray, val conceal: (VaultFailureCode) -> Unit) : Intent
        class PassphraseOpen(
            val id: String,
            val token: ByteArray,
            val authenticationRetry: (VaultFailureCode) -> Unit,
        ) : Intent
        fun erase() {
            when (this) {
                is Create -> { passcode.fill(0);draft.fill(0); answers.fill(0) }
                is Wallet -> {passcode.fill(0);authorization.fill(0)}
                is Presentation -> { name.fill(0); session.fill(0) }
                is ViewingInstall -> Unit
                is NetworkEntry -> token.fill(0)
                is Sign -> lease.fill(0)
                is SharedSpendSign -> lease.fill(0)
                is RoundSign -> { lease.fill(0); requestRetire.fill(0); terminal.fill(0) }
                is PhraseReveal -> handle.fill(0)
                is AccountExport -> token.fill(0)
                is PassphraseOpen -> token.fill(0)
            }
        }
    }
    private class Reservation(val ticket: AndroidVaultLifetime.Ticket,
        val owner: AndroidVaultStorageGate.Owner, val use: AndroidVaultStorageGate.Use)
    private class UntimedCustody(
        val owner: AndroidVaultStorageGate.Owner, val use: AndroidVaultStorageGate.Use,
    )
    private enum class PassphrasePhase { EDITING, AUTH_ACTIVE, AUTH_RETRY_READY, CLOSING, CLOSED }
    private class PassphraseOwner(
        val intent: Intent.PassphraseOpen,
        var custody: UntimedCustody?,
        var completion: ((Result<ByteArray?>) -> Unit)?,
    ) {
        var phase = PassphrasePhase.EDITING
        var prepared: AutoCloseable? = null
    }
    private class PhraseDisplay(
        val intent: Intent.PhraseReveal, val packet: ByteArray, val custody: UntimedCustody,
    )
    private class InactivityRetirement(var deadline: Long) {
        var closeScheduled = false
        var joinedEarlierClose = false
        var earlierCloseResult: Result<Boolean>? = null
    }
    private class Operation(
        val reservation: Reservation, val intent: Intent,
        var completion: ((Result<ByteArray?>) -> Unit)?,
        val passphrase: PassphraseOwner? = null,
    ) {
        val ticket get() = reservation.ticket
        var phase = Phase.PREPARING
        var timer: AutoCloseable? = null
        var prompt: AutoCloseable? = null
        var handoff: CredentialHandoffTicket? = null
        var authenticationAttempt = 0L
        var authenticatorInvokedAttempt: Long? = null
        // The native display borrows this exact array. Discard/inactivity also
        // erases bytes already delivered to its completion callback.
        var response: ByteArray? = null
        val prepared = AtomicReference<AutoCloseable?>()
        val walletAuthorization = AtomicReference<ByteArray?>()
    }

    private val lifetime = AndroidVaultLifetime { scheduler.now() }
    private var operation: Operation? = null
    private var passphraseOwner: PassphraseOwner? = null
    private var retiringPassphrase: PassphraseOwner? = null
    private var phraseDisplay: PhraseDisplay? = null
    private var pendingReviewScan: ByteArray? = null
    private var keylessWork = false
    private var keylessGeneration = 0L
    private var passphraseClosePending = false
    private var passphraseCloseDeadline: Long? = null
    private val passphraseCloseWaiters = mutableListOf<(Result<Boolean>) -> Unit>()
    private var inactivityRetirement: InactivityRetirement? = null
    @Volatile private var cleanupFault = false
    @Volatile private var cleanupsPending = 0
    private val cleanupWaiters = mutableListOf<(Result<Unit>) -> Unit>()
    // Rejected cleanup cannot prove that a worker's borrowed resources drained.
    // Retain them behind a process fault; never erase their input concurrently.
    private val unverifiedCleanup = mutableListOf<Any>()
    val hasCleanupFault: Boolean get() = cleanupFault
    val isBusy: Boolean get() = passphraseOwner != null || phraseDisplay != null ||
        lifetime.hasPending() || cleanupsPending != 0 || keylessWork ||
        passphraseClosePending || inactivityRetirement != null || pendingReviewScan != null

    fun prepareNetworkEntry(token: ByteArray, completion: (Result<Unit>) -> Unit) {
        scheduler.requireMain()
        if (token.size != 32 || token.all { it == 0.toByte() }) {
            completion(Result.failure(VaultFailure(VaultFailureCode.NATIVE))); return
        }
        start(Intent.NetworkEntry(token.copyOf()), { completion(it.map { Unit }) })
    }

    fun resume() { scheduler.requireMain(); lifetime.resume() }
    fun pause() {
        scheduler.requireMain()
        lifetime.pause()
        retireForInactivity()
    }

    fun stop() {
        scheduler.requireMain()
        lifetime.background()
        retireForInactivity()
    }

    internal fun retireForInactivity() {
        scheduler.requireMain()
        if (inactivityRetirement == null) {
            val retirement = InactivityRetirement(scheduler.now() + 120_000)
            inactivityRetirement = retirement
            if (passphraseClosePending) {
                retirement.joinedEarlierClose = true
                retirement.deadline = minOf(retirement.deadline, checkNotNull(passphraseCloseDeadline))
                passphraseCloseWaiters.add { result ->
                    if (inactivityRetirement === retirement) {
                        retirement.earlierCloseResult = result
                        if (retirement.closeScheduled) scheduler.main { closeAfterInactivityDrain(retirement) }
                    }
                }
            }
        }
        cancelKeyless()
        cancel()
    }

    private fun closeAfterInactivityDrain(retirement: InactivityRetirement) {
        if (inactivityRetirement !== retirement) return
        fun finished(result: Result<Boolean>) {
            if (inactivityRetirement !== retirement) return
            if (result.isFailure || scheduler.now() >= retirement.deadline) cleanupFault = true
            inactivityRetirement = null
            notifyCleanupWaiters()
        }
        if (retirement.joinedEarlierClose) {
            retirement.earlierCloseResult?.let(::finished)
        } else if (passphraseClosePending) {
            // Join an earlier close rather than replacing its finite budget.
            retirement.deadline = minOf(retirement.deadline, checkNotNull(passphraseCloseDeadline))
            passphraseCloseWaiters.add(::finished)
        } else if (cleanupFault || scheduler.now() >= retirement.deadline) {
            finished(Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
        } else {
            closePassphraseContext(retirement.deadline, ::finished)
        }
    }

    private fun completePassphraseClose(result: Result<Boolean>, completion: (Result<Boolean>) -> Unit) {
        passphraseCloseDeadline = null
        val callbacks = passphraseCloseWaiters.toList()
        passphraseCloseWaiters.clear()
        try { completion(result) }
        finally { callbacks.forEach { callback -> runCatching { callback(result) } } }
    }

    override fun cancel(completion: ((Result<Unit>) -> Unit)?) {
        scheduler.requireMain()
        completion?.let(cleanupWaiters::add)
        if (keylessWork || pendingReviewScan != null) cancelKeyless()
        val current = operation
        when {
            current != null -> retire(current, terminalAuthenticationFailure(
                current, VaultFailure(VaultFailureCode.CANCELLED)))
            passphraseOwner != null -> closePassphraseInput(checkNotNull(passphraseOwner),
                VaultFailure(VaultFailureCode.CANCELLED))
            phraseDisplay != null -> retirePhraseDisplay(checkNotNull(phraseDisplay))
            else -> notifyCleanupWaiters()
        }
    }

    fun discardResponse(completion: (Result<Unit>) -> Unit) {
        scheduler.requireMain()
        val current = operation?.takeIf { it.phase == Phase.RESPONDED || it.phase == Phase.DISPLAY_READY }
        if (current == null) {
            completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
        } else retire(current, null, completion)
    }

    fun beginReviewScan(completion: (Result<AndroidQrLifetimeLease?>) -> Unit) {
        scheduler.requireMain()
        beginKeylessReviewScan(nativeAccess::beginReviewScan, completion)
    }

    /// Native product admission only. No Flutter channel calls this method.
    fun beginMultipleRecipientReviewScan(completion: (Result<AndroidQrLifetimeLease?>) -> Unit) {
        scheduler.requireMain()
        beginKeylessReviewScan(nativeAccess::beginMultipleRecipientReviewScan, completion)
    }

    fun beginIndependentBatchReviewScan(completion: (Result<AndroidQrLifetimeLease?>) -> Unit) {
        scheduler.requireMain()
        beginKeylessReviewScan(nativeAccess::beginIndependentBatchReviewScan, completion)
    }

    override fun review(
        profile: SharedSpendProfile,
        handle: ByteArray,
        deadline: Long,
        completion: (Result<ByteArray>) -> Unit,
    ) {
        scheduler.requireMain()
        if (handle.size != 32 || handle.all { it == 0.toByte() }) {
            completion(Result.failure(VaultFailure(VaultFailureCode.NATIVE)))
            return
        }
        val ownedHandle = handle.copyOf()
        startKeyless(deadline, 300_000, {
            val packet = when (profile) {
                SharedSpendProfile.SHARED_SPEND -> nativeAccess.spendReview(ownedHandle)
                SharedSpendProfile.INDEPENDENT_BATCH -> nativeAccess.independentBatchReview(ownedHandle)
                SharedSpendProfile.LINKED_TEX_V1,
                SharedSpendProfile.TRANSPARENT_OPERATION_V1 ->
                    throw VaultFailure(VaultFailureCode.UNSUPPORTED_REQUEST)
            }
            consumeNativeProductPacket(packet, 128 * 1024 + 224)
        }, { ownedHandle.fill(0) }, completion)
    }

    override fun finish(
        id: String,
        profile: SharedSpendProfile,
        lease: ByteArray,
        deadline: Long,
        completion: (Result<ByteArray>) -> Unit,
    ) {
        scheduler.requireMain()
        if (lease.size != 32 || lease.all { it == 0.toByte() }) {
            completion(Result.failure(VaultFailure(VaultFailureCode.NATIVE)))
            return
        }
        if (!id.matches(Regex("^[0-9a-f]{64}$"))) {
            completion(Result.failure(VaultFailure(VaultFailureCode.NATIVE)))
            return
        }
        start(Intent.SharedSpendSign(id, profile, lease.copyOf()), { result ->
            completion(result.mapCatching { it ?: throw VaultFailure(VaultFailureCode.NATIVE) })
        }, deadline = deadline)
    }

    override fun finishRound(
        id: String, lease: ByteArray, requestRetire: ByteArray, terminal: ByteArray, deadline: Long,
        completion: (Result<ByteArray>) -> Unit,
    ) {
        scheduler.requireMain()
        if (!id.matches(Regex("^[0-9a-f]{64}$")) ||
            lease.size != 32 || lease.all { it == 0.toByte() } ||
            requestRetire.size != 32 || requestRetire.all { it == 0.toByte() } ||
            terminal.size != 32 || terminal.all { it == 0.toByte() }) {
            completion(Result.failure(VaultFailure(VaultFailureCode.NATIVE))); return
        }
        start(Intent.RoundSign(id, lease.copyOf(), requestRetire.copyOf(), terminal.copyOf()), { result ->
            completion(result.mapCatching { it ?: throw VaultFailure(VaultFailureCode.NATIVE) })
        }, deadline = deadline)
    }

    fun verifyAddress(handle: ByteArray, address: ByteArray, expectedNetwork: Int, deadline: Long, completion: (Result<ByteArray?>) -> Unit) {
        scheduler.requireMain()
        val now = scheduler.now()
        val failure = when {
            cleanupFault -> VaultFailureCode.STORAGE
            isBusy -> VaultFailureCode.BUSY
            deadline <= now || deadline - now > 120_000 -> VaultFailureCode.EXPIRED
            handle.size != 32 || handle.all { it == 0.toByte() } || address.size !in 1..512 || expectedNetwork !in 1..2 -> VaultFailureCode.NATIVE
            else -> null
        }
        if (failure != null) { completion(Result.failure(VaultFailure(failure))); return }
        val ownedHandle = handle.copyOf()
        val ownedAddress = address.copyOf()
        startKeyless(deadline, 120_000, {
            val packet = nativeAccess.verifyAddress(ownedHandle, ownedAddress)
            VaultAddressVerification.validate(packet, ownedAddress, expectedNetwork)
            packet
        }, { ownedHandle.fill(0); ownedAddress.fill(0) }, completion)
    }

    // Called only after the native camera/review owner retains this exact
    // handle. Protected-read cleanup must not reset the adopted Rust scan.
    fun transferReviewScan(handle: ByteArray, completion: (Result<Unit>) -> Unit) {
        scheduler.requireMain()
        val pending = pendingReviewScan
        if (pending != null && pending.contentEquals(handle)) {
            pending.fill(0)
            pendingReviewScan = null
            completion(Result.success(Unit))
            return
        }
        completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
    }

    fun createConfirmedDraft(
        profile: AndroidVaultProfile, passcode:ByteArray, token: ByteArray, answers: ByteArray, deadline: Long,
        authenticationRetry: (VaultFailureCode, () -> Boolean) -> Unit,
        completion: (Result<ByteArray?>) -> Unit,
    ): Boolean {
        scheduler.requireMain()
        if (passcode.size!=6 || passcode.any{it.toInt() !in 48..57} || token.size != 32 || answers.size != 6) {
            completion(Result.failure(VaultFailure(VaultFailureCode.CORRUPT)))
            return false
        }
        if (deadline <= scheduler.now() || deadline - scheduler.now() > 300_000) {
            completion(Result.failure(VaultFailure(VaultFailureCode.EXPIRED)))
            return false
        }
        val viewing = try { beginViewingInstall() }
        catch (failure: Exception) {
            completion(Result.failure(stableFailure(failure)))
            return false
        }
        val intent = Intent.Create(profile, passcode.copyOf(), token.copyOf(), answers.copyOf(), false, viewing, authenticationRetry)
        return start(intent, completion, deadline = deadline)
    }

    fun completeRestoredDraft(
        profile: AndroidVaultProfile, passcode:ByteArray, token: ByteArray, deadline: Long,
        authenticationRetry: (VaultFailureCode, () -> Boolean) -> Unit,
        completion: (Result<ByteArray?>) -> Unit,
    ): Boolean {
        scheduler.requireMain()
        if (passcode.size!=6 || passcode.any{it.toInt() !in 48..57} || token.size != 32) {
            completion(Result.failure(VaultFailure(VaultFailureCode.CORRUPT)))
            return false
        }
        if (deadline <= scheduler.now() || deadline - scheduler.now() > 300_000) {
            completion(Result.failure(VaultFailure(VaultFailureCode.EXPIRED)))
            return false
        }
        val viewing = try { beginViewingInstall() }
        catch (failure: Exception) {
            completion(Result.failure(stableFailure(failure)))
            return false
        }
        return start(Intent.Create(profile, passcode.copyOf(), token.copyOf(), ByteArray(0), true, viewing, authenticationRetry),
            completion, deadline = deadline)
    }

    fun writeWalletPresentation(
        name: ByteArray,
        avatar: Int,
        session: ByteArray,
        completion: (Result<ByteArray?>) -> Unit,
    ):Boolean {
        scheduler.requireMain()
        if(name.size>128||avatar !in 0..15||session.size!=8){completion(Result.failure(VaultFailure(VaultFailureCode.INVALID_INPUT)));return false}
        return start(Intent.Presentation(name.copyOf(),avatar,session.copyOf()),completion)
    }
    fun walletAction(kind:Int,passcode:ByteArray,authorization:ByteArray=ByteArray(0),completion:(Result<ByteArray?>)->Unit):Boolean {
        scheduler.requireMain()
        if(kind !in setOf(1,3,4,5) || passcode.size!=6 || passcode.any{it.toInt() !in 48..57}){
            completion(Result.failure(VaultFailure(VaultFailureCode.INVALID_INPUT)));return false
        }
        return start(Intent.Wallet(kind,passcode.copyOf(),authorization.copyOf()),completion)
    }

    fun bootstrapViewing(completion: (Result<Unit>) -> Unit) {
        scheduler.requireMain()
        when (val failure = AndroidViewingBootstrapState.classify(nativeAccess.viewingStatus())) {
            null -> { completion(Result.success(Unit)); return }
            else -> if (failure != VaultFailureCode.AUTHENTICATION_REQUIRED &&
                !AndroidViewingBootstrapState.retryable(failure)) {
                completion(Result.failure(VaultFailure(failure))); return
            }
        }
        val viewing = try { beginViewingInstall() }
        catch (failure: Exception) {
            val stable = keylessFailure(failure)
            if (AndroidViewingBootstrapState.retryable(stable.code)) AndroidViewingBootstrapState.retryRequired(stable.code)
            else AndroidViewingBootstrapState.invalidated()
            completion(Result.failure(stable))
            return
        }
        start(Intent.ViewingInstall(viewing), { result -> completion(result.map { Unit }) })
    }

    fun viewingInventoryFailure(): VaultFailureCode? =
        AndroidViewingBootstrapState.classify(nativeAccess.viewingStatus())

    private fun beginViewingInstall(): AndroidViewingInstallOwner {
        val token = consumeNativeBeginPacket(nativeAccess.viewingInstallBegin())
        return AndroidViewingInstallOwner(token, nativeAccess)
    }

    fun exportAccount(
        id: String,
        completion: (Result<Pair<ByteArray?, AndroidQrLifetime>>) -> Unit,
    ) {
        beginAccountExport(id, AndroidAccountExportKind.ACCOUNT, { result ->
            val failure = result.exceptionOrNull()
            if (failure != null) completion(Result.failure(failure))
            else {
                val lifetime = result.getOrThrow().second
                renderAccount { rendered -> completion(rendered.map { it to lifetime }) }
            }
        })
    }

    private fun beginAccountExport(
        id: String,
        kind: AndroidAccountExportKind,
        completion: (Result<Pair<ByteArray?, AndroidQrLifetime>>) -> Unit,
    ) {
        scheduler.requireMain()
        val failure = when {
            cleanupFault -> VaultFailureCode.STORAGE
            isBusy -> VaultFailureCode.BUSY
            else -> null
        }
        if (failure != null) {
            completion(Result.failure(VaultFailure(failure)))
            return
        }
        val intentBytes = try { decodeAccountExportIntent(id) }
        catch (failure: VaultFailure) { completion(Result.failure(failure)); return }
        var reservation: Reservation? = null
        var beginAttempted = false
        var begunLeaseReleased = false
        var capturedLifetime: AndroidQrLifetime? = null
        val intent = try {
            admission.transition {
                beginAttempted = true
                val begun = consumeQrLifetimeLeasePacket(
                    sessions.beginAccountExport(kind.nativeValue, intentBytes), scheduler.now(),
                )
                capturedLifetime = begun.lifetime
                val actionDeadline = begun.lifetime.protectedActionDeadline(scheduler.now())
                    ?: throw VaultFailure(VaultFailureCode.EXPIRED)
                val currentReservation = try {
                    reserve(actionDeadline)
                } catch (failure: Throwable) {
                    begunLeaseReleased = runCatching {
                        sessions.cancelAccountExport(begun.lease) in setOf(0, 5, 6)
                    }.getOrDefault(false)
                    begun.close()
                    throw failure
                }
                reservation = currentReservation
                onCustodyAdmission()
                lifetime.requireActive(currentReservation.ticket)
                Intent.AccountExport(kind = kind, id = id,
                    token = begun.lease,
                    admissionTicket = admission.ticket())
            }
        } catch (error: Exception) {
            // A known rejection grants no token. An ambiguous JNI result cannot
            // justify resetting another selected-context export owner.
            if (beginAttempted && error !is VaultBeginRejection && !begunLeaseReleased) {
                cleanupFault = true
            }
            reservation?.let { lifetime.cancel(it.ticket); closeReservation(it) }
            completion(Result.failure(when {
                cleanupFault -> VaultFailure(VaultFailureCode.STORAGE)
                error is VaultBeginRejection -> VaultFailure(error.code)
                else -> stableFailure(error)
            }))
            return
        } finally { intentBytes.fill(0) }
        val qrLifetime = capturedLifetime ?: run {
            cleanupFault = true
            completion(Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
            return
        }
        start(intent, { result -> completion(result.map { it to qrLifetime }) }, reservation)
    }

    fun revealPhrase(id: String, deadline: Long, conceal: (VaultFailureCode) -> Unit,
        completion: (Result<ByteArray?>) -> Unit) {
        scheduler.requireMain()
        val now = scheduler.now()
        val failure = when {
            cleanupFault -> VaultFailureCode.STORAGE
            isBusy -> VaultFailureCode.BUSY
            id.length != 64 || id.any { it !in '0'..'9' && it !in 'a'..'f' } -> VaultFailureCode.NATIVE
            deadline <= now || deadline - now > 120_000 -> VaultFailureCode.EXPIRED
            else -> null
        }
        if (failure != null) { completion(Result.failure(VaultFailure(failure))); return }
        var reservation: Reservation? = null
        var beginAttempted = false
        val intent = try {
            admission.transition {
                reservation = reserve(deadline)
                onCustodyAdmission()
                lifetime.requireActive(reservation!!.ticket)
                beginAttempted = true
                val handle = sessions.beginPhrase()
                if (handle.size != 32 || handle.all { it == 0.toByte() }) {
                    handle.fill(0)
                    throw VaultFailure(VaultFailureCode.STORAGE)
                }
                Intent.PhraseReveal(id, handle, conceal)
            }
        } catch (error: Exception) {
            if (beginAttempted && error !is VaultBeginRejection) cleanupFault = true
            reservation?.let { lifetime.cancel(it.ticket); closeReservation(it) }
            completion(Result.failure(when {
                cleanupFault -> VaultFailure(VaultFailureCode.STORAGE)
                error is VaultBeginRejection -> VaultFailure(error.code)
                else -> stableFailure(error)
            }))
            return
        }
        start(intent, completion, reservation)
    }

    fun closePhrase(id: String, completion: (Result<Unit>) -> Unit) {
        scheduler.requireMain()
        val current = operation
        if (current != null && (current.intent as? Intent.PhraseReveal)?.id == id) {
            retire(current, VaultFailure(VaultFailureCode.CANCELLED), completion)
        } else if (phraseDisplay?.intent?.id == id) {
            cleanupWaiters.add(completion)
            retirePhraseDisplay(checkNotNull(phraseDisplay))
        } else if (cleanupsPending != 0 || inactivityRetirement != null) {
            cleanupWaiters.add(completion)
        } else completion(cleanupResult())
    }

    fun passphraseContextKind(): AndroidPassphraseContextKind = try {
        consumePassphraseStatusPacket(sessions.passphraseStatus())
    } catch (_: Exception) {
        AndroidPassphraseContextKind.UNAVAILABLE
    }

    fun closePassphraseContext(deadline: Long, completion: (Result<Boolean>) -> Unit) {
        scheduler.requireMain()
        val now = scheduler.now()
        if (deadline <= now || deadline - now > 120_000 || passphraseClosePending) {
            completion(Result.failure(VaultFailure(VaultFailureCode.EXPIRED)))
            return
        }
        val begun = try {
            admission.transition { consumePassphraseCloseBeginPacket(sessions.beginPassphraseClose()) }
        } catch (_: Exception) {
            passphraseCloseDeadline = deadline
            drainLostPassphraseClose(deadline) { completePassphraseClose(it, completion) }
            return
        }
        if (begun is PassphraseCloseBegin.Absent) {
            completion(Result.success(false))
            return
        }
        val token = (begun as PassphraseCloseBegin.Owned).token
        passphraseCloseDeadline = deadline
        passphraseClosePending = true
        try {
            scheduler.worker {
                val result = runCatching<Boolean> {
                    var closed = false
                    while (!closed) {
                        if (scheduler.now() >= deadline) throw VaultFailure(VaultFailureCode.EXPIRED)
                        when (val status = admission.transition { sessions.commitPassphraseClose(token) }) {
                            0 -> closed = true
                            4 -> Thread.sleep(10)
                            5 -> throw VaultFailure(VaultFailureCode.EXPIRED)
                            15 -> throw VaultFailure(VaultFailureCode.UNAVAILABLE)
                            else -> throw VaultFailure(if (status == 6) {
                                VaultFailureCode.CANCELLED
                            } else VaultFailureCode.NATIVE)
                        }
                    }
                    true
                }
                token.fill(0)
                scheduler.main {
                    passphraseClosePending = false
                    completePassphraseClose(result, completion)
                }
            }
        } catch (_: Exception) {
            token.fill(0)
            passphraseClosePending = false
            cleanupFault = true
            completePassphraseClose(Result.failure(VaultFailure(VaultFailureCode.STORAGE)), completion)
        }
    }

    private fun drainLostPassphraseClose(deadline: Long, completion: (Result<Boolean>) -> Unit) {
        passphraseClosePending = true
        try {
            scheduler.worker {
                while (scheduler.now() < deadline) {
                    when (admission.transition { nativeAccess.viewingInvalidate() }) {
                        0 -> break
                        4 -> Thread.sleep(10)
                        else -> break
                    }
                }
                scheduler.main {
                    passphraseClosePending = false
                    cleanupFault = true
                    AndroidViewingBootstrapState.invalidated()
                    completion(Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
                }
            }
        } catch (_: Exception) {
            passphraseClosePending = false
            cleanupFault = true
            AndroidViewingBootstrapState.invalidated()
            completion(Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
        }
    }

    fun beginPassphrase(
        id: String,
        authenticationRetry: (VaultFailureCode) -> Unit,
        completion: (Result<ByteArray?>) -> Unit,
    ): Boolean {
        scheduler.requireMain()
        val failure = when {
            cleanupFault -> VaultFailureCode.STORAGE
            isBusy -> VaultFailureCode.BUSY
            id.length != 64 || id.any { it !in '0'..'9' && it !in 'a'..'f' } -> VaultFailureCode.NATIVE
            else -> null
        }
        if (failure != null) { completion(Result.failure(VaultFailure(failure))); return false }
        var custody: UntimedCustody? = null
        var beginAttempted = false
        try {
            val parent = admission.transition {
                lifetime.requireForeground()
                val root = owner()
                custody = UntimedCustody(root, root.acquireUse())
                onCustodyAdmission()
                beginAttempted = true
                val intent = Intent.PassphraseOpen(id, sessions.beginPassphrase(), authenticationRetry)
                PassphraseOwner(intent, custody, completion)
            }
            passphraseOwner = parent
            return true
        } catch (error: Exception) {
            if (beginAttempted && error !is VaultBeginRejection) cleanupFault = true
            custody?.let(::closeUntimedCustody)
            completion(Result.failure(when {
                cleanupFault -> VaultFailure(VaultFailureCode.STORAGE)
                error is VaultBeginRejection -> VaultFailure(error.code)
                else -> stableFailure(error)
            }))
            return false
        }
    }

    fun submitPassphrase(
        id: String, first: ByteBuffer, firstLength: Int,
        confirmation: ByteBuffer, confirmationLength: Int,
        completion: (Result<AndroidPassphraseSubmitResult>) -> Unit,
    ) {
        scheduler.requireMain()
        val parent = passphraseOwner
        if (parent == null || parent.intent.id != id || parent.phase != PassphrasePhase.EDITING ||
            !first.isDirect || !confirmation.isDirect || firstLength !in 0..first.capacity() ||
            confirmationLength !in 0..confirmation.capacity()) {
            completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED))); return
        }
        var submitAttempted = false
        val status = try {
            lifetime.requireForeground()
            admission.transition {
                submitAttempted = true
                sessions.submitPassphrase(parent.intent.token, first, firstLength, confirmation, confirmationLength)
            }
        } catch (failure: Exception) {
            if (submitAttempted) cleanupFault = true
            val stable = if (submitAttempted) VaultFailure(VaultFailureCode.STORAGE) else stableFailure(failure)
            completion(Result.failure(stable))
            closePassphraseInput(parent, stable)
            return
        }
        when (status) {
            0 -> {
                val current = try { passphraseAttempt(parent) }
                catch (failure: Exception) {
                    val stable = stableFailure(failure)
                    completion(Result.failure(stable))
                    closePassphraseInput(parent, stable)
                    return
                }
                completion(Result.success(AndroidPassphraseSubmitResult.ACCEPTED))
                if (operation === current && passphraseOwner === parent) prepare(current)
            }
            1 -> completion(Result.success(AndroidPassphraseSubmitResult.INVALID_INPUT))
            13 -> completion(Result.success(AndroidPassphraseSubmitResult.RESOURCE_LIMIT))
            16 -> completion(Result.success(AndroidPassphraseSubmitResult.MISMATCH))
            4 -> completion(Result.failure(VaultFailure(VaultFailureCode.BUSY)))
            else -> {
                val failure = VaultFailure(when (status) {
                    11 -> VaultFailureCode.NETWORK_MISMATCH
                    13 -> VaultFailureCode.RESOURCE_LIMIT
                    19 -> VaultFailureCode.UNSUPPORTED_ADDRESS
                    20 -> VaultFailureCode.CONSENSUS_BRANCH_EXPIRY
                    21 -> VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED
                    22 -> VaultFailureCode.UNSUPPORTED_REQUEST
                    23 -> VaultFailureCode.UNSUPPORTED_VERSION
                    1 -> VaultFailureCode.INVALID_INPUT
                    3 -> VaultFailureCode.BINDING_MISMATCH
                    8 -> VaultFailureCode.SIGNING_FAILED
                    9 -> VaultFailureCode.STORAGE
                    5 -> VaultFailureCode.EXPIRED
                    7, 14, 15 -> VaultFailureCode.UNAVAILABLE
                    else -> VaultFailureCode.NATIVE
                })
                completion(Result.failure(failure))
                closePassphraseInput(parent, failure)
            }
        }
    }

    private fun passphraseAttempt(parent: PassphraseOwner): Operation {
        check(passphraseOwner === parent && operation == null)
        val custody = checkNotNull(parent.custody)
        val ticket = lifetime.reserve(scheduler.now() + 120_000)
        val current = Operation(Reservation(ticket, custody.owner, custody.use), parent.intent,
            { deliverPassphrase(parent, it) }, parent)
        // A single counted use moves between the untimed parent and exact attempt.
        parent.custody = null
        parent.phase = PassphrasePhase.AUTH_ACTIVE
        current.prepared.set(parent.prepared)
        parent.prepared = null
        operation = current
        try {
            current.timer = scheduler.timeout(maxOf(0, ticket.deadline - scheduler.now())) {
                if (operation === current && passphraseOwner === parent) {
                    expire(current)
                }
            }
        } catch (failure: Exception) {
            retire(current, stableFailure(failure))
            throw failure
        }
        return current
    }

    fun retryPassphraseAuthentication(id: String): Boolean {
        scheduler.requireMain()
        val parent = passphraseOwner ?: return false
        if (parent.intent.id != id || parent.phase != PassphrasePhase.AUTH_RETRY_READY || operation != null) return false
        val current = try { passphraseAttempt(parent) }
        catch (failure: Exception) { closePassphraseInput(parent, stableFailure(failure)); return false }
        current.phase = Phase.READY_TO_AUTHENTICATE
        authenticate(current)
        return operation === current
    }

    fun cancelPassphrase(id: String, completion: (Result<Unit>) -> Unit) {
        scheduler.requireMain()
        val parent = passphraseOwner
        if (parent?.intent?.id != id) {
            if (inactivityRetirement != null ||
                (retiringPassphrase?.intent?.id == id && cleanupsPending != 0)) cleanupWaiters.add(completion)
            else completion(cleanupResult())
            return
        }
        cleanupWaiters.add(completion)
        closePassphraseInput(parent, VaultFailure(VaultFailureCode.CANCELLED))
    }

    private fun deliverPassphrase(parent: PassphraseOwner, result: Result<ByteArray?>) {
        parent.phase = PassphrasePhase.CLOSED
        if (retiringPassphrase === parent) retiringPassphrase = null
        val callback = parent.completion
        parent.completion = null
        callback?.invoke(result)
    }

    private fun closeUntimedCustody(custody: UntimedCustody) {
        if (cleanupFault) custody.use.block()
        custody.use.close()
    }

    private fun closePassphraseInput(parent: PassphraseOwner, failure: VaultFailure) {
        if (passphraseOwner !== parent) return
        operation?.takeIf { it.passphrase === parent }?.let { retire(it, failure); return }
        cleanupsPending++
        passphraseOwner = null
        retiringPassphrase = parent
        parent.phase = PassphrasePhase.CLOSING
        val custody = checkNotNull(parent.custody)
        parent.custody = null
        val prepared = parent.prepared
        parent.prepared = null
        fun finished() {
            cleanupsPending--
            try { deliverPassphrase(parent, Result.failure(if (cleanupFault)
                VaultFailure(VaultFailureCode.STORAGE) else failure)) }
            finally { notifyCleanupWaiters() }
        }
        try {
            scheduler.worker {
                if (runCatching {
                    prepared?.close()
                    val status = admission.transition { sessions.cancelPassphrase(parent.intent.token) }
                    check(status in setOf(0, 5, 6, 15))
                }.isFailure) cleanupFault = true
                parent.intent.erase()
                closeUntimedCustody(custody)
                scheduler.main { finished() }
            }
        } catch (_: Exception) {
            retainUnverified(parent, custody.owner)
            prepared?.let(unverifiedCleanup::add)
            closeUntimedCustody(custody)
            finished()
        }
    }

    private fun passphraseAuthenticationRetry(current: Operation, failure: VaultFailureCode) {
        val parent = current.passphrase ?: return
        if (operation !== current || passphraseOwner !== parent) return
        activeFailure(current.ticket)?.let { retire(current, it); return }
        operation = null
        lifetime.cancel(current.ticket)
        current.phase = Phase.FINISHED
        val timer = current.timer
        current.timer = null
        val prompt = current.prompt
        current.prompt = null
        current.handoff = null
        current.completion = null
        // Restore complete untimed ownership before any external close/callback.
        parent.custody = UntimedCustody(current.reservation.owner, current.reservation.use)
        parent.prepared = current.prepared.getAndSet(null)
        parent.phase = PassphrasePhase.AUTH_RETRY_READY
        timer?.close()
        prompt?.close()
        if (passphraseOwner === parent && parent.phase == PassphrasePhase.AUTH_RETRY_READY) {
            parent.intent.authenticationRetry(failure)
        }
    }

    private var creationDelayMs=0L
    fun creationPasscodeDelayMs():Long=creationDelayMs
    fun replaceCreationPasscode(passcode:ByteArray):Boolean {
        scheduler.requireMain()
        val current=operation?:return false
        val intent=current.intent as? Intent.Create?:return false
        if(current.phase!=Phase.AUTH_RETRY_READY || current.prepared.get()!=null ||
            passcode.size!=6 || passcode.any{it.toInt() !in 48..57})return false
        intent.passcode.fill(0);intent.passcode=passcode.copyOf();return true
    }

    private fun creationPasscodeRetry(current:Operation, failure:VaultFailure) {
        val intent=current.intent as? Intent.Create?:return
        if(operation!==current || current.phase!=Phase.RUNNING)return
        current.phase=Phase.AUTH_RETRY_READY
        creationDelayMs=failure.waitMs
        val prepared=current.prepared.getAndSet(null)
        scheduler.worker {
            val closed=runCatching{prepared?.close()}
            scheduler.main {
                if(operation!==current)return@main
                if(closed.isFailure){retire(current,VaultFailure(VaultFailureCode.STORAGE));return@main}
                intent.passcode.fill(0)
                val retry=retry@{
                    scheduler.requireMain()
                    if(operation!==current || current.phase!=Phase.AUTH_RETRY_READY || intent.passcode.all{it==0.toByte()})return@retry false
                    activeFailure(current.ticket)?.let{retire(current,it);return@retry false}
                    current.phase=Phase.PREPARING
                    prepare(current);true
                }
                // The draft is still in Rust. No confirmed material was returned.
                try{intent.authenticationRetry(failure.code,retry)}catch(error:Exception){retire(current,stableFailure(error))}
            }
        }
    }

    private fun creationStorageRetry(current: Operation, failure: VaultFailure) {
        val intent = current.intent as? Intent.Create ?: return
        if (operation !== current || current.phase != Phase.RUNNING) return
        current.phase = Phase.AUTH_RETRY_READY
        val prepared = current.prepared.getAndSet(null)
        scheduler.worker {
            val closed = runCatching { prepared?.close() }
            scheduler.main {
                if (operation !== current) return@main
                if (closed.isFailure) {
                    retire(current, VaultFailure(VaultFailureCode.STORAGE))
                    return@main
                }
                val retry = retry@{
                    scheduler.requireMain()
                    if (operation !== current || current.phase != Phase.AUTH_RETRY_READY) {
                        return@retry false
                    }
                    activeFailure(current.ticket)?.let {
                        retire(current, it)
                        return@retry false
                    }
                    current.phase = Phase.PREPARING
                    prepare(current)
                    true
                }
                try {
                    intent.authenticationRetry(failure.code, retry)
                } catch (error: Exception) {
                    retire(current, stableFailure(error))
                }
            }
        }
    }

    private fun creationAuthenticationRetry(current: Operation, failure: VaultFailureCode) {
        val intent = current.intent as? Intent.Create ?: return
        if (operation !== current || current.phase != Phase.AUTHENTICATING) return
        activeFailure(current.ticket)?.let { retire(current, it); return }
        // Keep the exact pre-auth draft, cipher, reservation and original timer.
        // No confirmed payload exists and no native confirm has run yet.
        current.phase = Phase.AUTH_RETRY_READY
        val retryAttempt = current.authenticationAttempt
        val prompt = current.prompt
        current.prompt = null
        try { prompt?.close() } catch (_: Exception) {
            cleanupFault = true
            retire(current, VaultFailure(VaultFailureCode.STORAGE))
            return
        }
        val retry = retry@{
            scheduler.requireMain()
            if (operation !== current || current.phase != Phase.AUTH_RETRY_READY ||
                current.authenticationAttempt != retryAttempt) return@retry false
            activeFailure(current.ticket)?.let { retire(current, it); return@retry false }
            if (cipher(current) == null) { retire(current, VaultFailure(VaultFailureCode.NATIVE)); return@retry false }
            current.phase = Phase.READY_TO_AUTHENTICATE
            authenticate(current)
            operation === current
        }
        try { intent.authenticationRetry(failure.authenticationOutcome(), retry) }
        catch (error: Exception) { retire(current, stableFailure(error)) }
    }

    private fun publishPhraseDisplay(current: Operation, packet: ByteArray) {
        if (operation !== current) { packet.fill(0); return }
        current.response = packet
        val prepared = current.prepared.getAndSet(null)
        cleanupsPending++
        try {
            scheduler.worker {
                val cleanup = runCatching { prepared?.close() }
                scheduler.main {
                    cleanupsPending--
                    if (cleanup.isFailure) cleanupFault = true
                    if (operation !== current) {
                        packet.fill(0)
                        notifyCleanupWaiters()
                        return@main
                    }
                    val failure = if (cleanupFault) VaultFailure(VaultFailureCode.STORAGE)
                        else activeFailure(current.ticket)
                    if (failure != null) { retire(current, failure); notifyCleanupWaiters(); return@main }
                    val intent = current.intent as Intent.PhraseReveal
                    val display = PhraseDisplay(intent, packet,
                        UntimedCustody(current.reservation.owner, current.reservation.use))
                    // Move the same handle, packet and use after the protected read drains.
                    phraseDisplay = display
                    operation = null
                    lifetime.cancel(current.ticket)
                    current.phase = Phase.FINISHED
                    current.timer?.close()
                    current.response = null
                    val callback = current.completion
                    current.completion = null
                    if (phraseDisplay === display &&
                        runCatching { callback?.invoke(Result.success(packet)) }.isFailure) {
                        retirePhraseDisplay(display)
                    }
                    notifyCleanupWaiters()
                }
            }
        } catch (_: Exception) {
            cleanupsPending--
            retainUnverified(current, current.reservation.owner)
            prepared?.let(unverifiedCleanup::add)
            retire(current, VaultFailure(VaultFailureCode.STORAGE))
            notifyCleanupWaiters()
        }
    }

    private fun retirePhraseDisplay(display: PhraseDisplay) {
        if (phraseDisplay !== display) return
        cleanupsPending++
        phraseDisplay = null
        if (runCatching { display.intent.conceal(VaultFailureCode.CANCELLED) }.isFailure) cleanupFault = true
        display.packet.fill(0)
        fun finished() { cleanupsPending--; notifyCleanupWaiters() }
        try {
            scheduler.worker {
                if (runCatching {
                    admission.transition { check(sessions.cancelHandle(display.intent.handle) in setOf(0, 2, 5)) }
                }.isFailure) cleanupFault = true
                display.intent.erase()
                closeUntimedCustody(display.custody)
                scheduler.main { finished() }
            }
        } catch (_: Exception) {
            retainUnverified(display, display.custody.owner)
            closeUntimedCustody(display.custody)
            finished()
        }
    }

    fun finishSigning(binding: ByteArray, deadline: Long, completion: (Result<Unit>) -> Unit) =
        finishSigning(binding, deadline, false, completion)

    fun finishIndependentBatch(binding: ByteArray, deadline: Long,
        completion: (Result<Unit>) -> Unit) =
        finishSigning(binding, deadline, true, completion)

    private fun finishSigning(binding: ByteArray, deadline: Long, independentBatch: Boolean,
        completion: (Result<Unit>) -> Unit) {
        scheduler.requireMain()
        if (cleanupFault) { completion(Result.failure(VaultFailure(VaultFailureCode.STORAGE))); return }
        if (isBusy) { completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return }
        if (binding.size != if (independentBatch) 96 else 128) {
            completion(Result.failure(VaultFailure(VaultFailureCode.NATIVE))); return
        }
        val now = scheduler.now()
        if (deadline <= now || deadline - now > 120_000) {
            completion(Result.failure(VaultFailure(VaultFailureCode.EXPIRED))); return
        }
        var reservation: Reservation? = null
        var beginAttempted = false
        val intent = try {
            admission.transition {
                reservation = reserve(deadline)
                onCustodyAdmission()
                lifetime.requireActive(reservation!!.ticket)
                beginAttempted = true
                Intent.Sign(if (independentBatch) sessions.beginIndependentBatch(binding) else sessions.begin(binding))
            }
        } catch (failure: Exception) {
            // A known rejection grants no lease. An ambiguous JNI result has no
            // exact abort identity; block custody rather than reset another owner.
            if (beginAttempted && failure !is VaultBeginRejection) cleanupFault = true
            reservation?.let { lifetime.cancel(it.ticket); closeReservation(it) }
            completion(Result.failure(when {
                cleanupFault -> VaultFailure(VaultFailureCode.STORAGE)
                failure is VaultBeginRejection -> VaultFailure(failure.code)
                else -> stableFailure(failure)
            }))
            return
        }
        start(intent, { completion(it.map { Unit }) }, reservation)
    }

    // The coordinator alone owns raw CBOR. Neither the caller nor Flutter can
    // supply response bytes or a lease, or borrow the moved source allocation.
    fun renderSigningResponse(completion: (Result<ByteArray?>) -> Unit) {
        scheduler.requireMain()
        val current = operation
        val intent = current?.intent as? Intent.Sign
        if (current == null || intent == null || current.phase != Phase.RESPONDED || current.response == null) {
            completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return
        }
        current.completion = completion
        activeFailure(current.ticket)?.let { retire(current, it); return }
        val raw = current.response!!
        current.response = null
        current.phase = Phase.RENDERING
        try {
            scheduler.worker {
                val result = try {
                    runCatching {
                        lifetime.requireActive(current.ticket)
                        consumeNativeDisplayPacket(sessions.renderResponse(intent.lease, raw))
                    }
                } finally { raw.fill(0) }
                scheduler.main {
                    if (operation !== current || current.phase != Phase.RENDERING) {
                        result.getOrNull()?.fill(0); return@main
                    }
                    val failure = activeFailure(current.ticket) ?: result.exceptionOrNull()?.let(::stableFailure)
                    if (failure != null) {
                        result.getOrNull()?.fill(0)
                        retire(current, failure); return@main
                    }
                    current.phase = Phase.DISPLAY_READY
                    current.response = result.getOrThrow()
                    val callback = current.completion
                    current.completion = null
                    if (runCatching { callback?.invoke(result) }.isFailure) retire(current, VaultFailure(VaultFailureCode.NATIVE))
                }
            }
        } catch (failure: Exception) {
            raw.fill(0)
            retire(current, stableFailure(failure))
        }
    }

    private fun renderAccount(completion: (Result<ByteArray?>) -> Unit) {
        scheduler.requireMain()
        val current = operation
        if (current == null || (current.intent as? Intent.AccountExport)?.kind !=
            AndroidAccountExportKind.ACCOUNT ||
            current.phase != Phase.RESPONDED || current.response == null) {
            completion(Result.failure(VaultFailure(VaultFailureCode.BUSY)))
            return
        }
        current.completion = completion
        activeFailure(current.ticket)?.let { retire(current, it); return }
        val raw = current.response!!
        current.response = null
        current.phase = Phase.RENDERING
        try {
            scheduler.worker {
                val result = try {
                    runCatching {
                        lifetime.requireActive(current.ticket)
                        val intent = current.intent as Intent.AccountExport
                        if (!admission.isCurrent(intent.admissionTicket)) throw VaultFailure(VaultFailureCode.CANCELLED)
                        consumeNativeAccountDisplayPacket(sessions.renderAccount(raw))
                    }
                } finally { raw.fill(0) }
                scheduler.main {
                    if (operation !== current || current.phase != Phase.RENDERING) {
                        result.getOrNull()?.fill(0)
                        return@main
                    }
                    val intent = current.intent as Intent.AccountExport
                    val failure = activeFailure(current.ticket)
                        ?: if (!admission.isCurrent(intent.admissionTicket)) VaultFailure(VaultFailureCode.CANCELLED)
                        else result.exceptionOrNull()?.let(::stableFailure)
                    if (failure != null) {
                        result.getOrNull()?.fill(0)
                        retire(current, failure)
                        return@main
                    }
                    current.phase = Phase.DISPLAY_READY
                    current.response = result.getOrThrow()
                    val callback = current.completion
                    current.completion = null
                    if (runCatching { callback?.invoke(result) }.isFailure) {
                        retire(current, VaultFailure(VaultFailureCode.NATIVE))
                    }
                }
            }
        } catch (failure: Exception) {
            raw.fill(0)
            retire(current, stableFailure(failure))
        }
    }

    private fun beginKeylessReviewScan(
        begin: () -> ByteArray,
        completion: (Result<AndroidQrLifetimeLease?>) -> Unit,
    ) {
        if (cleanupFault || isBusy) {
            completion(Result.failure(VaultFailure(if (cleanupFault) VaultFailureCode.STORAGE else VaultFailureCode.BUSY)))
            return
        }
        val result = runCatching {
            admission.transition {
                onCustodyAdmission()
                consumeQrLifetimeLeasePacket(begin(), scheduler.now())
            }
        }
        val begun = result.getOrNull()
        if (begun == null) {
            if (result.exceptionOrNull() !is VaultBeginRejection) cleanupFault = true
            completion(Result.failure(result.exceptionOrNull()?.let(::keylessFailure)
                ?.takeUnless { cleanupFault } ?: VaultFailure(
                    if (cleanupFault) VaultFailureCode.STORAGE else VaultFailureCode.NATIVE,
                )))
            return
        }
        pendingReviewScan = begun.lease.copyOf()
        completion(Result.success(begun))
    }

    private fun startKeyless(
        deadline: Long,
        maximumBudgetMs: Long,
        body: () -> ByteArray,
        cleanup: () -> Unit,
        completion: (Result<ByteArray>) -> Unit,
    ) {
        val now = scheduler.now()
        if (cleanupFault || isBusy || deadline <= now || deadline - now > maximumBudgetMs) {
            cleanup()
            completion(Result.failure(VaultFailure(when {
                cleanupFault -> VaultFailureCode.STORAGE
                isBusy -> VaultFailureCode.BUSY
                else -> VaultFailureCode.EXPIRED
            })))
            return
        }
        keylessWork = true
        val generation = ++keylessGeneration
        try { scheduler.worker {
            val result = runCatching(body)
            cleanup()
            scheduler.main {
                if (generation != keylessGeneration) {
                    result.getOrNull()?.fill(0)
                    keylessWork = false
                    try { completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED))) }
                    finally { notifyCleanupWaiters() }
                    return@main
                }
                keylessWork = false
                try {
                    completion(if (result.isSuccess) Result.success(result.getOrThrow())
                        else Result.failure(keylessFailure(result.exceptionOrNull()!!)))
                } finally { notifyCleanupWaiters() }
            }
        } } catch (_: Exception) {
            cleanup()
            keylessWork = false
            try { completion(Result.failure(VaultFailure(VaultFailureCode.STORAGE))) }
            finally { notifyCleanupWaiters() }
        }
    }

    private fun cancelKeyless() {
        keylessGeneration++
        pendingReviewScan?.let { handle ->
            if (runCatching { nativeAccess.cancelHandle(handle) }.getOrNull() !in setOf(0, 2, 5)) {
                cleanupFault = true
            }
            handle.fill(0)
        }
        pendingReviewScan = null
    }

    private fun keylessFailure(failure: Throwable): VaultFailure = when (failure) {
        is VaultBeginRejection -> VaultFailure(failure.code)
        else -> stableFailure(failure)
    }

    private fun start(
        intent: Intent, completion: (Result<ByteArray?>) -> Unit,
        reserved: Reservation? = null,
        deadline: Long = scheduler.now() + 120_000,
    ): Boolean {
        if (cleanupFault || cleanupsPending != 0 || keylessWork || passphraseOwner != null ||
            phraseDisplay != null || inactivityRetirement != null) {
            reserved?.let { lifetime.cancel(it.ticket) }
            if (reserved != null && !releaseNative(intent)) cleanupFault = true
            reserved?.let(::closeReservation)
            intent.erase()
            completion(Result.failure(VaultFailure(if (cleanupFault) VaultFailureCode.STORAGE else VaultFailureCode.BUSY)))
            return false
        }
        var pending: Reservation? = null
        val reservation = try { reserved ?: admission.transition {
            reserve(deadline).also { pending = it; onCustodyAdmission() }
        } }
            catch (failure: Exception) {
                pending?.let {
                    lifetime.cancel(it.ticket)
                    if (!releaseNative(intent)) cleanupFault = true
                    closeReservation(it)
                }
                intent.erase()
                completion(Result.failure(if (cleanupFault) VaultFailure(VaultFailureCode.STORAGE) else stableFailure(failure)))
                return false
            }
        val ticket = reservation.ticket
        val current = Operation(reservation, intent, completion)
        operation = current
        current.timer = scheduler.timeout(maxOf(0, ticket.deadline - scheduler.now())) {
            expire(current)
        }
        if (intent is Intent.AccountExport) runAccountDisclosure(current) else prepare(current)
        return true
    }

    private fun expire(current: Operation) {
        if (operation !== current) return
        val protectedAction = current.intent !is Intent.AccountExport
        retire(current, VaultFailure(VaultFailureCode.EXPIRED))
        if (protectedAction) retireForInactivity()
    }

    private fun runAccountDisclosure(current: Operation) {
        val intent = current.intent as Intent.AccountExport
        current.phase = Phase.RUNNING
        try {
            scheduler.worker {
                val result = runCatching {
                    lifetime.requireActive(current.ticket)
                    if (cleanupFault) throw VaultFailure(VaultFailureCode.STORAGE)
                    if (!admission.isCurrent(intent.admissionTicket)) throw VaultFailure(VaultFailureCode.CANCELLED)
                    val output = consumeNativeProductPacket(sessions.finishAccountExport(intent.token), 1536)
                    if (!admission.isCurrent(intent.admissionTicket)) {
                        output.fill(0); throw VaultFailure(VaultFailureCode.CANCELLED)
                    }
                    output
                }
                scheduler.main {
                    if (operation !== current) { result.getOrNull()?.fill(0); return@main }
                    val failure = activeFailure(current.ticket)
                        ?: if (!admission.isCurrent(intent.admissionTicket)) VaultFailure(VaultFailureCode.CANCELLED)
                        else result.exceptionOrNull()?.let(::stableFailure)
                    if (failure != null) {
                        result.getOrNull()?.fill(0); retire(current, failure); return@main
                    }
                    current.phase = Phase.RESPONDED
                    current.response = result.getOrThrow()
                    val callback = current.completion
                    current.completion = null
                    if (runCatching { callback?.invoke(result) }.isFailure)
                        retire(current, VaultFailure(VaultFailureCode.NATIVE))
                }
            }
        } catch (failure: Exception) { retire(current, stableFailure(failure)) }
    }

    private fun prepare(current: Operation) {
        val ticket = current.ticket
        val intent = current.intent
        val reservation = current.reservation
        scheduler.worker {
            val result = runCatching {
                lifetime.requireActive(ticket)
                if (cleanupFault) throw VaultFailure(VaultFailureCode.STORAGE)
                val store = store(reservation.owner)
                val prepared = when (intent) {
                    is Intent.Create -> store.prepareCreation(intent.profile,intent.passcode)
                    is Intent.Presentation -> store.preparePresentation(intent.name,intent.avatar,intent.session)
                    is Intent.Wallet -> store.prepareWalletAction(intent.kind,intent.passcode,intent.authorization)
                    is Intent.ViewingInstall -> store.prepareViewingInstall(intent.viewing.copyToken())
                    is Intent.NetworkEntry -> store.prepareNetworkEntry(intent.token)
                    is Intent.Sign -> store.prepareSigning(intent.lease)
                    is Intent.RoundSign -> store.prepareRoundSigning(intent.lease, intent.terminal) {
                        intent.published.set(true)
                    }
                    is Intent.SharedSpendSign -> when (intent.profile) {
                        SharedSpendProfile.SHARED_SPEND -> store.prepareSharedSpendSigning(intent.lease)
                        SharedSpendProfile.INDEPENDENT_BATCH -> store.prepareIndependentBatchSigning(intent.lease)
                        SharedSpendProfile.LINKED_TEX_V1,
                        SharedSpendProfile.TRANSPARENT_OPERATION_V1 ->
                            throw VaultFailure(VaultFailureCode.UNSUPPORTED_REQUEST)
                    }
                    is Intent.AccountExport -> error("Account disclosure cannot read protected custody")
                    is Intent.PhraseReveal -> store.preparePhraseReveal(intent.handle)
                    is Intent.PassphraseOpen -> store.preparePassphraseOpen(intent.token)
                }
                current.prepared.set(prepared)
                if (!lifetime.isCurrent(ticket)) {
                    if (runCatching { current.prepared.getAndSet(null)?.close() }.isFailure) cleanupFault = true
                    throw VaultFailure(VaultFailureCode.CANCELLED)
                }
                Unit
            }
            scheduler.main {
                if (operation !== current) { current.prepared.getAndSet(null)?.let { closeLater(it, current.reservation.owner) }; return@main }
                val failure = result.exceptionOrNull()
                if (failure != null) { retire(current, stableFailure(failure)); return@main }
                activeFailure(ticket)?.let { retire(current, it); return@main }
                current.phase = Phase.READY_TO_AUTHENTICATE
                authenticate(current)
            }
        }
    }

    private fun authenticate(current: Operation) {
        val leaseStatus = try {
            when (val intent = current.intent) {
                is Intent.Sign -> sessions.status(intent.lease)
                is Intent.SharedSpendSign -> sharedSpendLeaseStatus(intent.profile, intent.lease)
                else -> null
            }
        }
            catch (failure: Exception) { retire(current, stableFailure(failure)); return }
        if (leaseStatus != null && leaseStatus != 0) {
            retire(current, VaultFailure(if (leaseStatus == 5) VaultFailureCode.EXPIRED else VaultFailureCode.NATIVE)); return
        }
        val cipher = cipher(current) ?: run { retire(current, VaultFailure(VaultFailureCode.NATIVE)); return }
        current.phase = Phase.AUTHENTICATING
        val attempt = ++current.authenticationAttempt
        current.authenticatorInvokedAttempt = null
        val handoffPurpose = when (current.intent) {
            is Intent.Wallet -> if(current.intent.kind==1) "entry" else null
            is Intent.ViewingInstall, is Intent.NetworkEntry -> "entry"
            is Intent.SharedSpendSign, is Intent.RoundSign -> "signing"
            else -> null
        }
        val nativeHandoffPurpose = when (val intent = current.intent) {
            is Intent.Wallet -> when(intent.kind){5->"retirement";3,4->"walletChange";else->null}
            is Intent.Presentation -> "walletChange"
            is Intent.Create -> "creation"
            is Intent.Sign -> "legacySigning"
            is Intent.AccountExport -> error("Account disclosure cannot authenticate")
            is Intent.PhraseReveal -> "phraseReveal"
            is Intent.PassphraseOpen -> "passphraseOpen"
            is Intent.ViewingInstall, is Intent.NetworkEntry, is Intent.SharedSpendSign, is Intent.RoundSign -> null
        }
        run {
            val id = when (val intent = current.intent) {
                is Intent.SharedSpendSign -> intent.id
                is Intent.RoundSign -> intent.id
                else -> null
            }
            val remaining = (current.ticket.deadline - scheduler.now()).coerceIn(1, 120_000).toInt()
            val accepted: (Result<CredentialHandoffTicket>) -> Unit = accepted@{ result ->
                scheduler.requireMain()
                if (operation !== current || current.phase != Phase.AUTHENTICATING || current.authenticationAttempt != attempt) return@accepted
                val ticket = result.getOrNull()
                if (ticket == null) {
                    val rejection = result.exceptionOrNull() as? VaultFailure ?: VaultFailure(VaultFailureCode.INACTIVE)
                    retire(current, activeFailure(current.ticket) ?: if (rejection.code == VaultFailureCode.CANCELLED)
                        VaultFailure(VaultFailureCode.INACTIVE) else rejection)
                }
                else {
                    val failure = activeFailure(current.ticket)
                    if (failure != null || cipher(current) !== cipher) {
                        credentialHandoff.revoke(ticket)
                        retire(current, failure ?: VaultFailure(VaultFailureCode.NATIVE))
                        return@accepted
                    }
                    current.handoff = ticket
                    launchAuthentication(current, cipher, attempt)
                }
            }
            if (handoffPurpose != null) credentialHandoff.begin(handoffPurpose, id, remaining, accepted)
            else credentialHandoff.beginNative(checkNotNull(nativeHandoffPurpose), remaining, accepted)
            return
        }
    }

    private fun launchAuthentication(current: Operation, cipher: Cipher, attempt: Long) {
        activeFailure(current.ticket)?.let { retire(current, it); return }
        if (operation !== current || current.phase != Phase.AUTHENTICATING || current.authenticationAttempt != attempt || cipher(current) !== cipher) {
            retire(current, VaultFailure(if (cipher(current) !== cipher) VaultFailureCode.NATIVE else VaultFailureCode.INACTIVE))
            return
        }
        try {
            current.authenticatorInvokedAttempt = attempt
            val prompt = authenticator.authenticate(cipher, reason(current.intent), success@{ authenticated ->
                scheduler.requireMain()
                if (operation !== current || current.phase != Phase.AUTHENTICATING || current.authenticationAttempt != attempt) return@success
                if (authenticated !== cipher) {
                    retire(current, VaultFailure(VaultFailureCode.DENIED))
                    return@success
                }
                activeFailure(current.ticket)?.let {
                    retire(current, terminalAuthenticationFailure(current, it)); return@success
                }
                val deliver = {
                    if (operation === current && current.phase == Phase.AUTHENTICATING && current.authenticationAttempt == attempt) {
                        current.handoff = null
                        current.phase = Phase.RUNNING
                        current.prompt?.close()
                        current.prompt = null
                        runAuthenticated(current, authenticated)
                    }
                }
                current.handoff?.let { credentialHandoff.complete(it, deliver) } ?: deliver()
            }, { failure ->
                scheduler.requireMain()
                if (operation === current && current.phase == Phase.AUTHENTICATING && current.authenticationAttempt == attempt) {
                    val deliver = {
                        if (operation === current && current.phase == Phase.AUTHENTICATING && current.authenticationAttempt == attempt) {
                            current.handoff = null
                            when {
                                current.intent is Intent.Create && failure.isAuthenticationRetryable() ->
                                    creationAuthenticationRetry(current, failure)
                                current.intent is Intent.PassphraseOpen && failure.isAuthenticationRetryable() ->
                                    passphraseAuthenticationRetry(current, failure)
                                else -> retire(current, VaultFailure(failure), authorizationRollback = true)
                            }
                        }
                    }
                    current.handoff?.let { credentialHandoff.complete(it, deliver) } ?: deliver()
                }
            })
            if (operation === current && current.phase == Phase.AUTHENTICATING && current.authenticationAttempt == attempt) {
                current.prompt = prompt
                val ticket = current.handoff
                if (ticket == null || !credentialHandoff.launched(ticket)) {
                    retire(current, terminalAuthenticationFailure(current,
                        activeFailure(current.ticket) ?: VaultFailure(VaultFailureCode.INACTIVE)))
                }
            } else prompt.close()
        } catch (failure: Exception) { retire(current, stableFailure(failure)) }
    }

    private fun runAuthenticated(current: Operation, cipher: Cipher) {
        // Cancellation, background and expiry can invalidate the ticket while
        // derivation/signing runs. Neither a late seed nor result is published.
        val ownedPrepared = current.prepared.get()
        scheduler.worker {
            val result: Result<ByteArray?> = runCatching {
                when (val prepared = ownedPrepared) {
                    is VaultProtectedCreation -> {
                        val intent = current.intent as Intent.Create
                        if (intent.restored) prepared.completeRestoreAndPersist(cipher, intent.draft,
                            lifetime, current.ticket, if(prepared.commitsViewing)null else intent.viewing.copyToken())
                        else prepared.confirmAndPersist(cipher, intent.draft, intent.answers,
                            lifetime, current.ticket, if(prepared.commitsViewing)null else intent.viewing.copyToken())
                    }
                    is VaultProtectedRead -> prepared.finish(cipher, lifetime, current.ticket)
                    else -> throw VaultFailure(VaultFailureCode.CANCELLED)
                }
            }
            captureWalletAuthorization(current, result.getOrNull())
            scheduler.main {
                if (operation !== current) { result.getOrNull()?.fill(0); return@main }
                val inactive = activeFailure(current.ticket)
                if (inactive != null) {
                    result.getOrNull()?.fill(0)
                    retire(current, inactive); return@main
                }
                val failure = result.exceptionOrNull()
                if (failure != null) {
                    val stable=stableFailure(failure)
                    if (current.intent is Intent.Create && ownedPrepared is VaultProtectedCreation &&
                        stable.code == VaultFailureCode.STORAGE && ownedPrepared.retryableFailure &&
                        !ownedPrepared.durableMutation
                    ) creationStorageRetry(current, stable)
                    else if(current.intent is Intent.Create && stable.code in setOf(VaultFailureCode.PASSCODE_UNAVAILABLE,VaultFailureCode.PASSCODE_DELAYED) &&
                        ownedPrepared is VaultProtectedCreation && !ownedPrepared.durableMutation)creationPasscodeRetry(current,stable)
                    else retire(current,stable)
                    return@main
                }
                if (current.intent is Intent.PassphraseOpen) {
                    result.getOrNull()?.fill(0)
                    finishPassphraseOpen(current)
                    return@main
                }
                if(current.intent is Intent.Wallet || current.intent is Intent.Presentation){ complete(current,result);return@main }
                if (current.intent is Intent.NetworkEntry) {
                    result.getOrNull()?.fill(0)
                    complete(current, result.map { null })
                    return@main
                }
                if (current.intent is Intent.RoundSign) {
                    // The round owner retains the response. Release only the
                    // exact protected read before handing its descriptor back.
                    complete(current, result)
                    return@main
                }
                // A shared-spend review has copied all public review data out
                // of the protected read. Release this Android custody before
                // the final, freshly authenticated signing read. The Rust
                // request handle remains owned by AndroidSharedSpendCoordinator.
                if(current.intent is Intent.Create && ownedPrepared is VaultProtectedCreation && ownedPrepared.commitsViewing){
                    result.getOrNull()?.fill(0)
                    if(!current.intent.viewing.cancel() || nativeAccess.viewingStatus()!=0){
                        nativeAccess.viewingInvalidate();retire(current,VaultFailure(VaultFailureCode.STORAGE));return@main
                    }
                    AndroidViewingBootstrapState.ready();complete(current,Result.success(null));return@main
                }
                if (current.intent is Intent.Create || current.intent is Intent.ViewingInstall) {
                    val token = result.getOrNull() ?: run {
                        retire(current, VaultFailure(VaultFailureCode.STORAGE)); return@main
                    }
                    token.fill(0)
                    completeViewingInstall(current)
                } else if (current.intent is Intent.PhraseReveal && result.getOrNull() != null) {
                    publishPhraseDisplay(current, result.getOrThrow()!!)
                } else if (result.getOrNull() != null) {
                    current.phase = Phase.RESPONDED
                    current.response = result.getOrNull()
                    current.prepared.getAndSet(null)?.let { closeLater(it, current.reservation.owner) }
                    if (cleanupFault) { retire(current, VaultFailure(VaultFailureCode.STORAGE)); return@main }
                    val callback = current.completion
                    current.completion = null
                    if (current.intent is Intent.Sign) {
                        if (runCatching { callback?.invoke(Result.success(null)) }.isFailure) {
                            retire(current, VaultFailure(VaultFailureCode.NATIVE))
                        }

                    } else callback?.invoke(result)
                } else {
                    complete(current, result)
                }
            }
        }
    }

    private fun finishPassphraseOpen(current: Operation) {
        val intent = current.intent as? Intent.PassphraseOpen ?: return
        val prepared = current.prepared.getAndSet(null)
        cleanupsPending++
        try {
            scheduler.worker {
                val cleanup = runCatching { prepared?.close() }
                scheduler.main {
                    cleanupsPending--
                    if (operation !== current) {
                        if (cleanup.isFailure) cleanupFault = true
                        notifyCleanupWaiters()
                        return@main
                    }
                    if (cleanup.isFailure) {
                        cleanupFault = true
                        retire(current, VaultFailure(VaultFailureCode.STORAGE))
                        notifyCleanupWaiters()
                        return@main
                    }
                    activeFailure(current.ticket)?.let {
                        retire(current, it)
                        notifyCleanupWaiters()
                        return@main
                    }
                    val status = try { admission.transition { sessions.commitPassphrase(intent.token) } }
                    catch (_: Exception) { -1 }
                    if (status != 0) {
                        val failure = when (status) {
                            1 -> VaultFailureCode.INVALID_INPUT
                            3 -> VaultFailureCode.BINDING_MISMATCH
                            8 -> VaultFailureCode.SIGNING_FAILED
                            9 -> VaultFailureCode.STORAGE
                            11 -> VaultFailureCode.NETWORK_MISMATCH
                            13 -> VaultFailureCode.RESOURCE_LIMIT
                            19 -> VaultFailureCode.UNSUPPORTED_ADDRESS
                            20 -> VaultFailureCode.CONSENSUS_BRANCH_EXPIRY
                            21 -> VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED
                            22 -> VaultFailureCode.UNSUPPORTED_REQUEST
                            23 -> VaultFailureCode.UNSUPPORTED_VERSION
                            4 -> VaultFailureCode.BUSY
                            5 -> VaultFailureCode.EXPIRED
                            7, 14, 15 -> VaultFailureCode.UNAVAILABLE
                            else -> VaultFailureCode.NATIVE
                        }
                        retire(current, VaultFailure(failure))
                        notifyCleanupWaiters()
                        return@main
                    }
                    current.passphrase?.let { parent ->
                        check(passphraseOwner === parent)
                        passphraseOwner = null
                    }
                    operation = null
                    lifetime.cancel(current.ticket)
                    current.phase = Phase.FINISHED
                    current.timer?.close()
                    current.prompt?.close()
                    current.prompt = null
                    val callback = current.completion
                    current.completion = null
                    current.intent.erase()
                    closeReservation(current.reservation)
                    callback?.invoke(Result.success(null))
                    notifyCleanupWaiters()
                }
            }
        } catch (_: Exception) {
            cleanupsPending--
            retainUnverified(current, current.reservation.owner)
            prepared?.let(unverifiedCleanup::add)
            retire(current, VaultFailure(VaultFailureCode.STORAGE))
            notifyCleanupWaiters()
        }
    }

    private fun completeViewingInstall(current: Operation) {
        operation = null
        lifetime.cancel(current.ticket)
        current.phase = Phase.FINISHED
        current.timer?.close()
        val prepared = current.prepared.getAndSet(null)
        val callback = current.completion
        current.completion = null
        val viewing = when (val intent = current.intent) {
            is Intent.Create -> intent.viewing
            is Intent.ViewingInstall -> intent.viewing
            else -> error("Viewing completion requires a viewing owner")
        }
        cleanupsPending++
        try {
            scheduler.worker {
                val closed = runCatching {
                    prepared?.close()
                    current.intent.erase()
                    closeReservation(current.reservation)
                }
                val committed = closed.isSuccess && admission.transition { viewing.commit() }
                if (!committed) {
                    viewing.cancel()
                    cleanupFault = true
                    AndroidViewingBootstrapState.invalidated()
                } else AndroidViewingBootstrapState.ready()
                scheduler.main {
                    cleanupsPending--
                    callback?.invoke(if (committed) Result.success(null)
                        else Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
                    notifyCleanupWaiters()
                }
            }
        } catch (_: Exception) {
            retainUnverified(current, current.reservation.owner)
            prepared?.let(unverifiedCleanup::add)
            current.intent.erase()
            closeReservation(current.reservation)
            if (!runCatching { viewing.cancel() }.getOrDefault(false)) cleanupFault = true
            cleanupFault = true
            AndroidViewingBootstrapState.invalidated()
            cleanupsPending--
            callback?.invoke(Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
            notifyCleanupWaiters()
        }
    }

    private fun complete(current: Operation, result: Result<ByteArray?>) {
        operation = null
        lifetime.cancel(current.ticket)
        current.phase = Phase.FINISHED
        current.timer?.close()
        val prepared = current.prepared.getAndSet(null)
        val callback = current.completion
        current.completion = null
        // A completed creation may be followed immediately by inventory. Keep
        // custody busy until its exact prepared resources have left the worker.
        cleanupsPending++
        fun finished() {
            cleanupsPending--
            val authorization = current.walletAuthorization.getAndSet(null)
            try {
                callback?.invoke(if (cleanupFault) Result.failure(VaultFailure(VaultFailureCode.STORAGE)) else result)
            } finally {
                authorization?.fill(0)
                notifyCleanupWaiters()
            }
        }
        try {
            scheduler.worker {
                if (runCatching { prepared?.close() }.isFailure) cleanupFault = true
                current.intent.erase()
                closeReservation(current.reservation)
                scheduler.main { finished() }
            }
        } catch (_: Exception) {
            retainUnverified(current, current.reservation.owner)
            prepared?.let(unverifiedCleanup::add)
            closeReservation(current.reservation)
            finished()
        }
    }

    private fun retire(
        current: Operation, failure: VaultFailure?, cleanupCompletion: ((Result<Unit>) -> Unit)? = null,
        authorizationRollback: Boolean = false,
    ) {
        if (operation !== current) return
        cleanupsPending++
        val activeAtRetirement=activeFailure(current.ticket)
        val rollbackAuthentication = authorizationRollback &&
            current.phase == Phase.AUTHENTICATING &&
            activeAtRetirement == null &&
            failure?.code?.isAuthenticationRetryable() == true &&
            (current.intent is Intent.SharedSpendSign || current.intent is Intent.RoundSign)
        // Serialize revocation with every native file commit before reading its mutation flag.
        lifetime.cancel(current.ticket)
        val uncertainCreation=(current.prepared.get() as? VaultProtectedCreation)?.durableMutation==true || (current.prepared.get() as? VaultProtectedRead)?.durableMutation==true
        val terminalFailure = if(uncertainCreation) VaultFailure(VaultFailureCode.STORAGE) else if (authorizationRollback && !rollbackAuthentication &&
            failure?.code?.isAuthenticationRetryable() == true &&
            (current.intent is Intent.SharedSpendSign || current.intent is Intent.RoundSign)) {
            activeAtRetirement ?: VaultFailure(VaultFailureCode.NATIVE)
        } else failure
        current.passphrase?.let { parent ->
            if (passphraseOwner === parent) {
                parent.phase = PassphrasePhase.CLOSING
                passphraseOwner = null
                retiringPassphrase = parent
            }
        }
        operation = null
        current.phase = Phase.FINISHED
        current.timer?.close()
        runCatching { current.prompt?.close() }
        current.prompt = null
        current.handoff?.let(credentialHandoff::revoke)
        current.handoff = null
        if (current.intent is Intent.ViewingInstall) {
            if (failure != null && AndroidViewingBootstrapState.retryable(failure.code)) {
                AndroidViewingBootstrapState.retryRequired(checkNotNull(failure).code)
            } else AndroidViewingBootstrapState.invalidated()
        }
        if (uncertainCreation || failure != null && protectedCustodyFault(current.intent, failure.code)) {
            val invalidated = runCatching { admission.transition { nativeAccess.viewingInvalidate() == 0 } }
                .getOrDefault(false)
            AndroidViewingBootstrapState.invalidated()
            if (!invalidated) cleanupFault = true
        }
        (current.intent as? Intent.PhraseReveal)?.let { intent ->
            if (runCatching { intent.conceal(failure?.code ?: VaultFailureCode.CANCELLED) }.isFailure) cleanupFault = true
        }
        current.response?.fill(0)
        current.response = null
        val reason = when (failure?.code) {
            VaultFailureCode.DENIED -> 2
            VaultFailureCode.UNAVAILABLE -> 3
            else -> 1
        }
        val released = if (rollbackAuthentication || current.intent is Intent.PassphraseOpen || current.intent is Intent.RoundSign) true
        else releaseNative(current.intent, reason)
        if (!released) cleanupFault = true
        // The serial worker owns any already-running derivation and its answers.
        // Queue erasure after that worker, never race zeroization with JNI.
        val prepared = current.prepared.getAndSet(null)
        val callback = current.completion
        current.completion = null
        try { scheduler.worker {
            val cleanup = runCatching {
                prepared?.close()
                current.walletAuthorization.getAndSet(null)?.let { authorization ->
                    try {
                        if (!walletAuthorizationCancel(authorization)) {
                            throw VaultFailure(VaultFailureCode.STORAGE)
                        }
                    } finally {
                        authorization.fill(0)
                    }
                }
                if (rollbackAuthentication && !rollbackNativeAuthorization(current.intent)) {
                    throw VaultFailure(VaultFailureCode.STORAGE)
                }
                if (!rollbackAuthentication && current.intent is Intent.RoundSign && !releaseNative(current.intent, reason)) {
                    throw VaultFailure(VaultFailureCode.STORAGE)
                }
                val passphrase = current.intent as? Intent.PassphraseOpen
                if (passphrase != null) {
                    val status = admission.transition { sessions.cancelPassphrase(passphrase.token) }
                    if (status !in setOf(0, 5, 6, 15)) throw VaultFailure(VaultFailureCode.STORAGE)
                }
            }
            current.intent.erase()
            if (cleanup.isFailure) cleanupFault = true
            closeReservation(current.reservation)
            scheduler.main {
                cleanupsPending--
                // Cancellation cannot report a harmless close once a document may have changed.
                if(uncertainCreation)cleanupFault=true
                val cleaned = cleanupResult()
                if (current.intent is Intent.ViewingInstall && cleaned.isFailure) AndroidViewingBootstrapState.invalidated()
                cleanupCompletion?.invoke(cleaned)
                notifyCleanupWaiters()
                if (failure != null) callback?.invoke(Result.failure(
                    if (cleaned.isFailure) VaultFailure(VaultFailureCode.STORAGE, failure.diagnostic)
                    else if (rollbackAuthentication) VaultFailure(failure.code.authenticationOutcome())
                    else checkNotNull(terminalFailure),
                ))
            }
        } } catch (_: Exception) {
            if (current.intent is Intent.ViewingInstall) AndroidViewingBootstrapState.invalidated()
            retainUnverified(current, current.reservation.owner)
            prepared?.let(unverifiedCleanup::add)
            closeReservation(current.reservation)
            cleanupsPending--
            runCatching { cleanupCompletion?.invoke(cleanupResult()) }
            notifyCleanupWaiters()
            runCatching { callback?.invoke(Result.failure(VaultFailure(VaultFailureCode.STORAGE, failure?.diagnostic))) }
        }
    }

    private fun captureWalletAuthorization(current: Operation, packet: ByteArray?) {
        val intent = current.intent as? Intent.Wallet ?: return
        if (intent.kind != 3 || packet == null || packet.size != 44) return
        val source = ByteBuffer.wrap(packet)
        if (source.int != 0) return
        source.long
        val authorization = ByteArray(32).also(source::get)
        if (authorization.all { it == 0.toByte() } ||
            !current.walletAuthorization.compareAndSet(null, authorization)
        ) {
            authorization.fill(0)
        }
    }

    private fun rollbackNativeAuthorization(intent: Intent): Boolean = admission.transition {
        val packet = when (intent) {
            is Intent.SharedSpendSign -> sharedSpendLeaseRollback(intent.profile, intent.lease)
            is Intent.RoundSign -> nativeAccess.roundRollback(intent.lease)
            else -> return@transition false
        }
        try {
            if (packet.size != 12) return@transition false
            val value = ByteBuffer.wrap(packet)
            value.int == 0 && AndroidQrLifetime.capture(value.int, value.int, scheduler.now()) != null
        } finally { packet.fill(0) }
    }

    private fun releaseNative(intent: Intent, reason: Int = 1): Boolean = admission.transition {
        // Review adoption can still be running on the serial worker. Its Read
        // retains the handle and cancels it after derivation drains in retire.
        if (intent is Intent.AccountExport) {
            return@transition runCatching {
                sessions.cancelAccountExport(intent.token) in setOf(0, 5, 6)
            }.getOrDefault(false)
        }
        if (intent is Intent.NetworkEntry) return@transition true
        if (intent is Intent.ViewingInstall) {
            return@transition intent.viewing.cancel()
        }
        if (intent is Intent.PhraseReveal) {
            return@transition runCatching { sessions.cancelHandle(intent.handle) in setOf(0, 2, 5) }.getOrDefault(false)
        }
        if (intent is Intent.PassphraseOpen) {
            return@transition false
        }
        if (intent is Intent.Sign) {
            // This nonzero lease came from a verified successful begin. An
            // exact abort's InvalidLease proves this old lease is already absent
            // and preserves any replacement; an unknown status is not proof.
            return@transition runCatching { sessions.abortSigning(intent.lease, reason) in setOf(0, 5, 6) }.getOrDefault(false)
        }
        if (intent is Intent.RoundSign) {
            return@transition runCatching {
                if (intent.published.get()) nativeAccess.roundTerminate(intent.terminal) in setOf(0, 2, 5)
                else nativeAccess.roundConceal(intent.requestRetire) in setOf(0, 2, 5)
            }.getOrDefault(false)
        }
        if (intent is Intent.SharedSpendSign) {
            return@transition runCatching {
                sharedSpendLeaseAbort(intent.profile, intent.lease) in setOf(0, 2, 5, 6)
            }.getOrDefault(false)
        }
        // Expired means the native owner has already removed its state. Other
        // nonzero statuses are not proof of cleanup, including a consumed draft.
        val released = runCatching {
            val status = when (intent) {
                is Intent.Sign -> error("Signing uses exact cleanup")
                is Intent.SharedSpendSign -> error("Shared signing uses exact cleanup")
                is Intent.RoundSign -> error("Round signing uses exact cleanup")
                is Intent.PhraseReveal -> error("Phrase viewing uses exact cleanup")
                is Intent.Create -> {
                    val draft = sessions.abortDraft(intent.draft)
                    if (!intent.viewing.cancel()) return@transition false
                    draft
                }
                is Intent.Wallet, is Intent.Presentation -> 0
                is Intent.NetworkEntry -> error("Network entry uses exact cleanup")
                is Intent.ViewingInstall -> error("Viewing install uses exact cleanup")
                is Intent.AccountExport -> error("Account exports use exact cleanup")
                is Intent.PassphraseOpen -> error("Passphrase opening uses exact cleanup")
            }
            status == 0 || status == 5
        }.getOrDefault(false)
        released || runCatching { sessions.reset() }.getOrDefault(false)
    }

    private fun protectedCustodyFault(intent: Intent, code: VaultFailureCode): Boolean {
        val freshRead = intent is Intent.Sign || intent is Intent.SharedSpendSign || intent is Intent.RoundSign ||
            intent is Intent.ViewingInstall || intent is Intent.PhraseReveal ||
            intent is Intent.PassphraseOpen
        return freshRead && code in setOf(
            VaultFailureCode.CUSTODY_MISSING,
            VaultFailureCode.CUSTODY_CORRUPT,
            VaultFailureCode.NETWORK_MISMATCH,
        )
    }

    private fun closeLater(prepared: AutoCloseable, owner: AndroidVaultStorageGate.Owner) {
        cleanupsPending++
        try { scheduler.worker {
            if (runCatching { prepared.close() }.isFailure) cleanupFault = true
            scheduler.main { cleanupsPending--; notifyCleanupWaiters() }
        } } catch (_: Exception) {
            retainUnverified(prepared, owner)
            cleanupsPending--
            notifyCleanupWaiters()
        }
    }

    private fun retainUnverified(resource: Any, owner: AndroidVaultStorageGate.Owner) {
        cleanupFault = true
        owner.block()
        unverifiedCleanup.add(resource)
    }

    private fun cleanupResult(): Result<Unit> = if (cleanupFault) {
        Result.failure(VaultFailure(VaultFailureCode.STORAGE))
    } else Result.success(Unit)

    private fun reserve(deadline: Long): Reservation {
        val exactOwner = owner()
        val use = exactOwner.acquireUse()
        var ticket: AndroidVaultLifetime.Ticket? = null
        try {
            ticket = lifetime.reserve(deadline)
            return Reservation(ticket, exactOwner, use)
        } catch (failure: Throwable) {
            ticket?.let { lifetime.cancel(it) }
            use.close()
            throw failure
        }
    }

    private fun closeReservation(reservation: Reservation) {
        if (cleanupFault) reservation.use.block()
        reservation.use.close()
    }

    private fun notifyCleanupWaiters() {
        if (cleanupsPending != 0 || keylessWork) return
        inactivityRetirement?.let { retirement ->
            if (!retirement.closeScheduled) {
                retirement.closeScheduled = true
                // Keep admission closed through terminal callbacks from the exact
                // pending owner before beginning selected-context retirement.
                scheduler.main { closeAfterInactivityDrain(retirement) }
            }
            return
        }
        if (cleanupWaiters.isEmpty()) return
        val callbacks = cleanupWaiters.toList()
        cleanupWaiters.clear()
        val result = cleanupResult()
        callbacks.forEach { runCatching { it(result) } }
    }

    private fun cipher(current: Operation): Cipher? = when (val prepared = current.prepared.get()) {
        is VaultProtectedCreation -> prepared.cipher
        is VaultProtectedRead -> prepared.cipher
        else -> null
    }

    private fun reason(intent: Intent): VaultAuthReason = when (intent) {
        is Intent.Wallet -> when (intent.kind) {
            3, 4 -> VaultAuthReason.WALLET_CHANGE
            5 -> VaultAuthReason.WALLET_REMOVAL
            else -> VaultAuthReason.VIEWING_INSTALL
        }
        is Intent.Presentation -> VaultAuthReason.WALLET_CHANGE
        is Intent.Create -> VaultAuthReason.CREATE
        is Intent.ViewingInstall -> VaultAuthReason.VIEWING_INSTALL
        is Intent.NetworkEntry -> VaultAuthReason.NETWORK_ENTRY
        is Intent.Sign -> VaultAuthReason.SIGN_TRANSACTION
        is Intent.RoundSign -> VaultAuthReason.SIGN_TRANSACTIONS
        is Intent.SharedSpendSign -> when (intent.profile) {
            SharedSpendProfile.SHARED_SPEND -> VaultAuthReason.SIGN_TRANSACTION
            SharedSpendProfile.INDEPENDENT_BATCH -> VaultAuthReason.SIGN_TRANSACTIONS
            SharedSpendProfile.LINKED_TEX_V1,
            SharedSpendProfile.TRANSPARENT_OPERATION_V1 ->
                throw VaultFailure(VaultFailureCode.UNSUPPORTED_REQUEST)
        }
        is Intent.AccountExport -> error("Account disclosure cannot authenticate")
        is Intent.PhraseReveal -> VaultAuthReason.PHRASE_REVEAL
        is Intent.PassphraseOpen -> VaultAuthReason.PASSPHRASE_OPEN
    }

    private fun stableFailure(failure: Throwable): VaultFailure =
        if(failure is VaultFailure) failure else VaultFailure(AndroidVaultStore.failureCode(failure as? Exception ?: Exception()))

    private fun activeFailure(ticket: AndroidVaultLifetime.Ticket): VaultFailure? =
        runCatching { lifetime.requireActive(ticket) }.exceptionOrNull()?.let(::stableFailure)

    private fun terminalAuthenticationFailure(
        current: Operation,
        failure: VaultFailure,
    ): VaultFailure {
        if (current.phase != Phase.AUTHENTICATING ||
            current.authenticatorInvokedAttempt != current.authenticationAttempt) return failure
        val code = when (failure.code) {
            VaultFailureCode.INACTIVE, VaultFailureCode.BUSY ->
                VaultFailureCode.AUTHENTICATION_CANCELLED
            else -> failure.code.authenticationOutcome()
        }
        return if (code == failure.code) failure else VaultFailure(code, failure.diagnostic)
    }

    companion object {
        fun forActivity(
            activity: Activity, admission: AndroidRustAdmission,
            owner: () -> AndroidVaultStorageGate.Owner, onCustodyAdmission: () -> Unit,
            credentialHandoff: CredentialHandoff = NoCredentialHandoff,
        ): AndroidVaultCoordinator =
            AndroidVaultCoordinator({ AndroidMultiWalletStore(activity.applicationContext, it) }, admission,
                SystemVaultAuthenticator(activity), SystemVaultScheduler(), DirectVaultNativeSessions,
                owner, onCustodyAdmission, credentialHandoff = credentialHandoff)
    }
}
