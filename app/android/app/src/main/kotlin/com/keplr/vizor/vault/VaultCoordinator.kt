package com.keplr.vizor.vault

import android.app.Activity
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import java.nio.ByteBuffer
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import javax.crypto.Cipher

internal sealed interface WalletPinAuthorizationDetail {
    data object Phrase : WalletPinAuthorizationDetail
    data object Sign : WalletPinAuthorizationDetail
    data object Account : WalletPinAuthorizationDetail
    data object QuantumSafeAddress : WalletPinAuthorizationDetail
}

internal class WalletPasscodePresentationOwner(
    val deadline: Long,
    val operation: CredentialOperationOwner?,
    val cancel: ((Result<Unit>) -> Unit) -> Unit,
    val current: () -> Boolean,
)

internal interface WalletPasscodePresenter {
    fun present(
        authorizationDetail: WalletPinAuthorizationDetail,
        presentationOwner: WalletPasscodePresentationOwner,
        attempt: (ByteArray, (Result<ByteArray?>) -> Unit) -> Unit,
        completed: (Result<ByteArray?>) -> Unit,
    ): WalletCredentialHandle
}

internal class AndroidWalletPasscodePresenter : WalletPasscodePresenter {
    override fun present(
        authorizationDetail: WalletPinAuthorizationDetail,
        presentationOwner: WalletPasscodePresentationOwner,
        attempt: (ByteArray, (Result<ByteArray?>) -> Unit) -> Unit,
        completed: (Result<ByteArray?>) -> Unit,
    ): WalletCredentialHandle {
        val owner = presentationOwner.operation ?: throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        val binding = readSelectedCredentialBinding()
        val method = try { binding.method } finally { binding.close() }
        return owner.credential(CredentialSecurityRequest(
            owner.operation, WalletPasscodePurpose.REAUTHORIZE, method,
            deadline = { presentationOwner.deadline }, current = presentationOwner.current,
            attempt = attempt, cancel = presentationOwner.cancel, completed = completed,
        ))
    }
}

private object MissingWalletPasscodePresenter : WalletPasscodePresenter {
    override fun present(
        authorizationDetail: WalletPinAuthorizationDetail,
        presentationOwner: WalletPasscodePresentationOwner,
        attempt: (ByteArray, (Result<ByteArray?>) -> Unit) -> Unit,
        completed: (Result<ByteArray?>) -> Unit,
    ): WalletCredentialHandle {
        completed(Result.failure(VaultFailure(VaultFailureCode.UNAVAILABLE)))
        return object : WalletCredentialHandle {
            override fun close() = Unit
            override fun prepareBiometrics(ready: (Boolean) -> Unit) = ready(false)
        }
    }
}

internal class WalletSigningAuthorization(
    val binding: WalletCredentialBinding?,
    val policy: WalletSigningPolicy,
) : AutoCloseable {
    fun matches(current: WalletCredentialBinding?): Boolean = binding == null ||
        current != null && current.method == binding.method && current.walletId.contentEquals(binding.walletId)
    override fun close() { binding?.close() }
}

internal interface WalletBiometricPresenter {
    fun captureSigningAuthorization(): WalletSigningAuthorization
    val policyChangedFailureCode: VaultFailureCode
        get() = VaultFailureCode.BIOMETRIC_POLICY_CHANGED_BIOMETRICS
    fun isConfigured(binding: WalletCredentialBinding): Boolean
    fun present(
        binding: WalletCredentialBinding,
        completed: (AndroidVaultBiometrics.Outcome) -> Unit,
    ): AutoCloseable
}

internal fun biometricOutcomeFailure(outcome: AndroidVaultBiometrics.Outcome): VaultFailure? = when (outcome) {
    AndroidVaultBiometrics.Outcome.SUCCESS,
    AndroidVaultBiometrics.Outcome.INVALIDATED,
    AndroidVaultBiometrics.Outcome.NOT_CONFIGURED -> null
    AndroidVaultBiometrics.Outcome.CANCELLED -> VaultFailure(VaultFailureCode.CANCELLED)
    AndroidVaultBiometrics.Outcome.UNAVAILABLE -> VaultFailure(VaultFailureCode.UNAVAILABLE)
    AndroidVaultBiometrics.Outcome.STORAGE -> VaultFailure(VaultFailureCode.STORAGE)
}

private class AndroidWalletBiometricPresenter(private val activity: Activity) : WalletBiometricPresenter {
    override fun captureSigningAuthorization(): WalletSigningAuthorization {
        val binding = readSelectedCredentialBinding()
        try {
            val policy = AndroidVaultBiometrics.signingPolicy(activity, binding.walletId)
            readSelectedCredentialBinding().use { current ->
                if (current.method != binding.method || !current.walletId.contentEquals(binding.walletId))
                    throw VaultFailure(VaultFailureCode.CANCELLED)
            }
            return WalletSigningAuthorization(binding, policy)
        } catch (failure: Exception) { binding.close(); throw failure }
    }
    override val policyChangedFailureCode get() = AndroidVaultBiometrics.policyChangedFailureCode(activity)
    override fun isConfigured(binding: WalletCredentialBinding) =
        AndroidVaultBiometrics.isConfigured(activity, binding.walletId)

    override fun present(
        binding: WalletCredentialBinding,
        completed: (AndroidVaultBiometrics.Outcome) -> Unit,
    ): AutoCloseable {
        val signal = AndroidVaultBiometrics.authenticate(
            activity, binding, "Confirm the second step", completed)
        return AutoCloseable { signal?.cancel() }
    }
}

private object MissingWalletBiometricPresenter : WalletBiometricPresenter {
    override fun captureSigningAuthorization() = WalletSigningAuthorization(null, WalletSigningPolicy.CREDENTIAL)
    override fun isConfigured(binding: WalletCredentialBinding) = false
    override fun present(
        binding: WalletCredentialBinding,
        completed: (AndroidVaultBiometrics.Outcome) -> Unit,
    ) = AutoCloseable { }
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
    fun beginPhrase(): ByteArray
    fun renderAccount(account: ByteArray): ByteArray =
        NativeBridge.vaultRenderAccount(account)
    fun beginAccountExport(kind: Int, intent: ByteArray): ByteArray
    fun finishAccountExport(token: ByteArray): ByteArray = throw VaultFailure(VaultFailureCode.NATIVE)
    fun cancelAccountExport(token: ByteArray): Int
    fun qrLifetimePolicy(): ByteArray = NativeBridge.qrLifetimePolicy()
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
    fun abortDraft(token: ByteArray): Int
    fun cancelHandle(handle: ByteArray): Int
    fun reset(): Boolean
}

internal class VaultBeginRejection(status: Int) : Exception("native_begin_rejected") {
    val code = when (status) {
        11 -> VaultFailureCode.NETWORK_MISMATCH
        13 -> VaultFailureCode.RESOURCE_LIMIT
        19 -> VaultFailureCode.UNSUPPORTED_ADDRESS
        27 -> VaultFailureCode.EXTERNAL_SAPLING_RECIPIENT
        28 -> VaultFailureCode.ORCHARD_INFLOW
        29 -> VaultFailureCode.SAPLING_NEW_FUNDS
        20 -> VaultFailureCode.CONSENSUS_BRANCH_EXPIRY
        30 -> VaultFailureCode.EXPIRY_OUT_OF_RANGE
        21 -> VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED
        31 -> VaultFailureCode.PQ_TRANSPARENT_SIGNING_DISABLED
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
    override fun renderAccount(account: ByteArray) =
        NativeBridge.vaultRenderAccount(account)
    override fun beginAccountExport(kind: Int, intent: ByteArray) =
        NativeBridge.vaultExportBegin(kind, intent)
    override fun finishAccountExport(token: ByteArray) = NativeBridge.vaultExportFinish(token)
    override fun cancelAccountExport(token: ByteArray) = NativeBridge.vaultExportCancel(token)
    override fun qrLifetimePolicy() = NativeBridge.qrLifetimePolicy()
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

/** The native session length an account export captures (Rust SESSION_TIMEOUT). */
internal const val ACCOUNT_REVEAL_SESSION_MILLIS = 120_000

/** The lifetime an account export would capture now, for a display with no native lease. */
internal fun consumeQrLifetimePolicyPacket(packet: ByteArray, now: Long): AndroidQrLifetime {
    try {
        if (packet.size != 16) throw VaultFailure(VaultFailureCode.NATIVE)
        val fields = ByteBuffer.wrap(packet)
        if (fields.int != 0) throw VaultFailure(VaultFailureCode.NATIVE)
        val kind = fields.int
        val remainingMs = if (kind == AndroidQrLifetime.TIMED_TAG) ACCOUNT_REVEAL_SESSION_MILLIS else 0
        return AndroidQrLifetime.capture(kind, remainingMs, now) ?: throw VaultFailure(VaultFailureCode.NATIVE)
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
                27 -> VaultFailureCode.EXTERNAL_SAPLING_RECIPIENT
                28 -> VaultFailureCode.ORCHARD_INFLOW
                29 -> VaultFailureCode.SAPLING_NEW_FUNDS
                20 -> VaultFailureCode.CONSENSUS_BRANCH_EXPIRY
                30 -> VaultFailureCode.EXPIRY_OUT_OF_RANGE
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
    RECEIVE_ADDRESS(2),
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
                27 -> VaultFailureCode.EXTERNAL_SAPLING_RECIPIENT
                28 -> VaultFailureCode.ORCHARD_INFLOW
                29 -> VaultFailureCode.SAPLING_NEW_FUNDS
                20 -> VaultFailureCode.CONSENSUS_BRANCH_EXPIRY
                30 -> VaultFailureCode.EXPIRY_OUT_OF_RANGE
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
    enum class State { UNATTEMPTED, READY, INVALIDATED }
    private var state = State.UNATTEMPTED

    @Synchronized fun classify(nativeStatus: Int): VaultFailureCode? {
        if (nativeStatus == 0) {
            ready()
            return null
        }
        return when (state) {
            State.UNATTEMPTED -> VaultFailureCode.UNAVAILABLE
            State.READY, State.INVALIDATED -> VaultFailureCode.UNAVAILABLE
        }
    }
    @Synchronized fun ready() { state = State.READY }
    @Synchronized fun invalidated() { state = State.INVALIDATED }
    @Synchronized fun removed() { state = State.UNATTEMPTED }
}

/// Native product UI owns this coordinator. Flutter can never supply a secret,
/// passcode-verification result, or initialized custody Cipher through a channel.
internal class AndroidVaultCoordinator(
    private val store: (AndroidVaultStorageGate.Owner) -> VaultProtectedStore,
    private val admission: AndroidRustAdmission,
    private val scheduler: VaultScheduler,
    private val sessions: VaultNativeSessions,
    private val owner: () -> AndroidVaultStorageGate.Owner,
    private val onCustodyAdmission: () -> Unit,
    private val nativeAccess: VaultNativeAccess = DirectVaultNativeAccess,
    private val walletAuthorizationCancel: (ByteArray) -> Boolean = WalletNative::cancel,
    private val passcodePresenter: WalletPasscodePresenter = MissingWalletPasscodePresenter,
    private val biometricPresenter: WalletBiometricPresenter = MissingWalletBiometricPresenter,
    private val credentialOwner: (AndroidVaultStorageGate.Owner) -> CredentialOperationOwner? = { null },
) : SharedSpendProtectedAccess {
    private enum class Phase {
        INPUT,
        PREPARING,
        READY_TO_AUTHENTICATE,
        AUTHENTICATING,
        AUTH_RETRY_READY,
        WORDS_AUTHORIZED,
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
            val passcodeRetry: (VaultFailureCode, () -> Boolean) -> Unit,
            val setupAuthorization: ByteArray?,
            val setupBiometric: AndroidVaultBiometrics.PendingEnrollment?,
        ) : Intent
        class Presentation(val name:ByteArray,val avatar:Int,val session:ByteArray):Intent
        class Wallet(
            val kind: Int,
            val passcode: ByteArray,
            val authorization: ByteArray,
            val concealExpired: () -> Unit,
            val biometricPresented: ((Boolean) -> Unit) -> Unit,
            val biometricRemoval: WalletCredentialBinding? = null,
        ) : Intent
        class NetworkEntry(val token: ByteArray) : Intent
        class AccountExport(
            val id: String,
            val kind: AndroidAccountExportKind,
            val token: ByteArray,
            val admissionTicket: Long,
        ) : Intent
        class RoundSign(
            val id: String, val lease: ByteArray, val requestRetire: ByteArray,
            val terminal: ByteArray,
        ) : Intent {
            val published = AtomicBoolean(false)
        }
        class PhraseReveal(val id: String, val handle: ByteArray, val conceal: (VaultFailure) -> Unit,
            val whenDisplaySafe: (() -> Unit) -> Unit) : Intent
        /** No Rust session: the purpose-5 read grant is bound to [operation], the reveal id. */
        class PqReceiveAddress(val operation: ByteArray, val admissionTicket: Long) : Intent
        class PassphraseOpen(
            val id: String,
            val token: ByteArray,
        ) : Intent
        fun erase() {
            when (this) {
                is Create -> {
                    passcode.fill(0); draft.fill(0); answers.fill(0); setupAuthorization?.fill(0)
                    setupBiometric?.close()
                }
                is Wallet -> {passcode.fill(0);authorization.fill(0);biometricRemoval?.close()}
                is Presentation -> { name.fill(0); session.fill(0) }
                is NetworkEntry -> token.fill(0)
                is RoundSign -> { lease.fill(0); requestRetire.fill(0); terminal.fill(0) }
                is PhraseReveal -> handle.fill(0)
                is AccountExport -> token.fill(0)
                is PqReceiveAddress -> operation.fill(0)
                is PassphraseOpen -> token.fill(0)
            }
        }
    }
    private class Reservation(val ticket: AndroidVaultLifetime.Ticket,
        val owner: AndroidVaultStorageGate.Owner, val use: AndroidVaultStorageGate.Use,
        val credential: CredentialOperationOwner? = null)
    private class UntimedCustody(
        val owner: AndroidVaultStorageGate.Owner, val use: AndroidVaultStorageGate.Use,
    )
    private enum class PassphrasePhase { EDITING, OPENING, CLOSING, CLOSED }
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
        val signingAuthorization: WalletSigningAuthorization? = null,
    ) {
        val ticket get() = reservation.ticket
        var phase = Phase.PREPARING
        var timer: AutoCloseable? = null
        var prompt: AutoCloseable? = null
        var credentialPresentation: WalletCredentialHandle? = null
        var biometricPrompt: AutoCloseable? = null
        // The native display borrows this exact array. Discard/inactivity also
        // erases bytes already delivered to its completion callback.
        var response: ByteArray? = null
        val prepared = AtomicReference<AutoCloseable?>()
        val credentialAttempt = AtomicReference<VaultCredentialAttempt?>()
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
            current != null -> retire(current, VaultFailure(VaultFailureCode.CANCELLED))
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

    fun checkRecoveryPIN(
        profile: AndroidVaultProfile,
        digits: ByteArray,
        completion: (Result<ByteArray>) -> Unit,
    ): () -> Unit {
        scheduler.requireMain()
        val pin = digits.copyOf()
        digits.fill(0)
        val reservation = try { reserve(scheduler.now() + 120_000) }
        catch (failure: Exception) {
            pin.fill(0)
            completion(Result.failure(stableFailure(failure)))
            return {}
        }
        cleanupsPending++
        try {
            scheduler.worker {
                var authorization: ByteArray? = null
                val result = runCatching {
                    lifetime.requireActive(reservation.ticket)
                    store(reservation.owner).prepareCreation(profile, pin).use {
                        authorization = it.authorizeSetupPIN(lifetime, reservation.ticket)
                    }
                    lifetime.requireActive(reservation.ticket)
                    checkNotNull(authorization).also { value ->
                        if (value.size != 32 || value.all { it == 0.toByte() }) {
                            throw VaultFailure(VaultFailureCode.STORAGE)
                        }
                    }
                }
                pin.fill(0)
                if (result.isFailure) {
                    authorization?.let {
                        try { if (!walletAuthorizationCancel(it)) cleanupFault = true }
                        catch (_: Exception) { cleanupFault = true }
                        finally { it.fill(0) }
                    }
                }
                scheduler.main {
                    val current = lifetime.isActive(reservation.ticket) && reservation.owner.isCurrent
                    lifetime.cancel(reservation.ticket)
                    closeReservation(reservation)
                    cleanupsPending--
                    if (!current && result.isSuccess) {
                        releaseRecoveryPIN(result.getOrThrow()) { cleanup ->
                            completion(Result.failure(cleanup.exceptionOrNull()
                                ?: VaultFailure(VaultFailureCode.CANCELLED)))
                        }
                    } else completion(result.fold({ Result.success(it) }, { Result.failure(stableFailure(it)) }))
                    notifyCleanupWaiters()
                }
            }
        } catch (failure: Exception) {
            pin.fill(0)
            lifetime.cancel(reservation.ticket)
            closeReservation(reservation)
            cleanupsPending--
            completion(Result.failure(stableFailure(failure)))
            notifyCleanupWaiters()
        }
        return { lifetime.cancel(reservation.ticket) }
    }

    fun releaseRecoveryPIN(authorization: ByteArray, completion: (Result<Unit>) -> Unit) {
        scheduler.requireMain()
        val exactOwner = runCatching(owner).getOrNull()
        cleanupsPending++
        fun finish() {
            cleanupsPending--
            completion(cleanupResult())
            notifyCleanupWaiters()
        }
        try {
            scheduler.worker {
                try { if (!walletAuthorizationCancel(authorization)) cleanupFault = true }
                catch (_: Exception) { cleanupFault = true }
                finally { authorization.fill(0) }
                if (cleanupFault) exactOwner?.block()
                scheduler.main(::finish)
            }
        } catch (_: Exception) {
            authorization.fill(0)
            cleanupFault = true
            exactOwner?.block()
            finish()
        }
    }

    fun createConfirmedDraft(
        profile: AndroidVaultProfile, passcode:ByteArray, token: ByteArray, answers: ByteArray, deadline: Long,
        passcodeRetry: (VaultFailureCode, () -> Boolean) -> Unit,
        setupAuthorization: ByteArray? = null,
        setupBiometric: AndroidVaultBiometrics.PendingEnrollment? = null,
        completion: (Result<ByteArray?>) -> Unit,
    ): Boolean {
        scheduler.requireMain()
        if ((setupAuthorization == null && walletCredentialMethod(passcode) == null) || token.size != 32 || answers.isNotEmpty()) {
            val clean = closeRejectedSetupBiometric(setupBiometric)
            completion(Result.failure(VaultFailure(if (clean) VaultFailureCode.CORRUPT else VaultFailureCode.STORAGE)))
            return false
        }
        if (deadline <= scheduler.now() || deadline - scheduler.now() > 300_000) {
            val clean = closeRejectedSetupBiometric(setupBiometric)
            completion(Result.failure(VaultFailure(if (clean) VaultFailureCode.EXPIRED else VaultFailureCode.STORAGE)))
            return false
        }
        val viewing = try { beginViewingInstall() }
        catch (failure: Exception) {
            val clean = closeRejectedSetupBiometric(setupBiometric)
            completion(Result.failure(if (clean) stableFailure(failure)
                else VaultFailure(VaultFailureCode.STORAGE)))
            return false
        }
        val intent = Intent.Create(
            profile, passcode.copyOf(), token.copyOf(), answers.copyOf(), false,
            viewing, passcodeRetry, setupAuthorization?.copyOf(), setupBiometric,
        )
        return start(intent, completion, deadline = deadline)
    }

    fun completeRestoredDraft(
        profile: AndroidVaultProfile, passcode:ByteArray, token: ByteArray,
        deadline: Long,
        passcodeRetry: (VaultFailureCode, () -> Boolean) -> Unit,
        setupAuthorization: ByteArray? = null,
        setupBiometric: AndroidVaultBiometrics.PendingEnrollment? = null,
        completion: (Result<ByteArray?>) -> Unit,
    ): Boolean {
        scheduler.requireMain()
        if ((setupAuthorization == null && walletCredentialMethod(passcode) == null) || token.size != 32) {
            val clean = closeRejectedSetupBiometric(setupBiometric)
            completion(Result.failure(VaultFailure(if (clean) VaultFailureCode.CORRUPT else VaultFailureCode.STORAGE)))
            return false
        }
        if (deadline <= scheduler.now() || deadline - scheduler.now() > 300_000) {
            val clean = closeRejectedSetupBiometric(setupBiometric)
            completion(Result.failure(VaultFailure(if (clean) VaultFailureCode.EXPIRED else VaultFailureCode.STORAGE)))
            return false
        }
        val viewing = try { beginViewingInstall() }
        catch (failure: Exception) {
            val clean = closeRejectedSetupBiometric(setupBiometric)
            completion(Result.failure(if (clean) stableFailure(failure)
                else VaultFailure(VaultFailureCode.STORAGE)))
            return false
        }
        return start(Intent.Create(
            profile, passcode.copyOf(), token.copyOf(), ByteArray(0), true,
            viewing, passcodeRetry, setupAuthorization?.copyOf(), setupBiometric,
        ),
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
    fun walletAction(
        kind: Int,
        passcode: ByteArray,
        authorization: ByteArray = ByteArray(0),
        concealExpired: () -> Unit = {},
        deadline: Long? = null,
        biometricPresented: ((Boolean) -> Unit) -> Unit = { ready -> ready(false) },
        completion: (Result<ByteArray?>) -> Unit,
    ): Boolean {
        return startWalletAction(kind, passcode, authorization, concealExpired, deadline,
            biometricPresented, null, completion)
    }

    /** Only an unavailable enrolled factor permits this selected-vault removal fallback. */
    fun authorizeBiometricRemovalFallback(
        binding: WalletCredentialBinding,
        unavailable: AndroidVaultBiometrics.Outcome,
        passcode: ByteArray,
        deadline: Long,
        completion: (Result<ByteArray?>) -> Unit,
    ): Boolean {
        scheduler.requireMain()
        if (unavailable !in setOf(AndroidVaultBiometrics.Outcome.UNAVAILABLE,
                AndroidVaultBiometrics.Outcome.INVALIDATED)) {
            completion(Result.failure(VaultFailure(VaultFailureCode.INVALID_INPUT)))
            return false
        }
        return startWalletAction(3, passcode, ByteArray(0), {}, deadline, { ready -> ready(false) }, binding, completion)
    }

    private fun startWalletAction(
        kind: Int, passcode: ByteArray, authorization: ByteArray, concealExpired: () -> Unit,
        deadline: Long?, biometricPresented: ((Boolean) -> Unit) -> Unit, biometricRemoval: WalletCredentialBinding?,
        completion: (Result<ByteArray?>) -> Unit,
    ): Boolean {
        scheduler.requireMain()
        if(kind !in setOf(1,3,4,5) || walletCredentialMethod(passcode)==null || kind == 4 && deadline == null){
            completion(Result.failure(VaultFailure(VaultFailureCode.INVALID_INPUT)));return false
        }
        val now = scheduler.now()
        if (deadline != null && (deadline <= now || deadline - now > 120_000)) {
            completion(Result.failure(VaultFailure(
                if (deadline <= now) VaultFailureCode.EXPIRED else VaultFailureCode.INVALID_INPUT
            )))
            return false
        }
        return start(
            Intent.Wallet(kind,passcode.copyOf(),authorization.copyOf(),concealExpired,biometricPresented,
                biometricRemoval?.let { WalletCredentialBinding(it.method, it.walletId.copyOf()) }),
            completion,
            deadline = deadline ?: now + 120_000,
        )
    }

    fun viewingInventoryFailure(): VaultFailureCode? =
        if (nativeAccess.viewingStatus() == 0) null else VaultFailureCode.UNAVAILABLE

    private fun beginViewingInstall(): AndroidViewingInstallOwner {
        val token = consumeNativeBeginPacket(nativeAccess.viewingInstallBegin())
        return AndroidViewingInstallOwner(token, nativeAccess)
    }

    fun exportAccount(
        id: String,
        kind: AndroidAccountExportKind = AndroidAccountExportKind.ACCOUNT,
        completion: (Result<Pair<ByteArray?, AndroidQrLifetime>>) -> Unit,
    ) {
        beginAccountExport(id, kind, { result ->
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

    /**
     * The Quantum-Safe receive address: the account reveal's owner, id and lifetime, but a
     * fresh purpose-5 protected read under the signing credential policy. Nothing is stored.
     */
    fun revealPqReceiveAddress(
        id: String,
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
        val operationBytes = try { decodeAccountExportIntent(id) }
        catch (failure: VaultFailure) { completion(Result.failure(failure)); return }
        if (operationBytes.all { it == 0.toByte() }) {
            completion(Result.failure(VaultFailure(VaultFailureCode.INVALID_INPUT)))
            return
        }
        var reservation: Reservation? = null
        var capturedLifetime: AndroidQrLifetime? = null
        val intent = try {
            admission.transition {
                val begun = consumeQrLifetimePolicyPacket(sessions.qrLifetimePolicy(), scheduler.now())
                val actionDeadline = begun.protectedActionDeadline(scheduler.now())
                    ?: throw VaultFailure(VaultFailureCode.EXPIRED)
                val currentReservation = reserve(actionDeadline)
                reservation = currentReservation
                onCustodyAdmission()
                lifetime.requireActive(currentReservation.ticket)
                capturedLifetime = begun
                Intent.PqReceiveAddress(operationBytes.copyOf(), admission.ticket())
            }
        } catch (error: Exception) {
            reservation?.let { lifetime.cancel(it.ticket); closeReservation(it) }
            completion(Result.failure(stableFailure(error)))
            return
        } finally { operationBytes.fill(0) }
        val qrLifetime = checkNotNull(capturedLifetime)
        start(intent, { result -> completion(result.map { it to qrLifetime }) }, reservation)
    }

    fun revealPhrase(id: String, deadline: Long, conceal: (VaultFailure) -> Unit,
        whenDisplaySafe: (() -> Unit) -> Unit,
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
                Intent.PhraseReveal(id, handle, conceal, whenDisplaySafe)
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

    fun consumePhrase(id: String, completion: (Result<ByteArray?>) -> Unit) {
        scheduler.requireMain()
        val current = operation
        if (current == null || (current.intent as? Intent.PhraseReveal)?.id != id ||
            current.phase != Phase.WORDS_AUTHORIZED) {
            completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED))); return
        }
        activeFailure(current.ticket)?.let { failure ->
            retire(current, failure); completion(Result.failure(failure)); return
        }
        val prepared = current.prepared.get() as? VaultWordRead
            ?: run { completion(Result.failure(VaultFailure(VaultFailureCode.NATIVE))); return }
        current.phase = Phase.RUNNING
        current.completion = completion
        scheduler.worker {
            val result = runCatching { prepared.consumeWords(lifetime, current.ticket) }
            scheduler.main { handleRunResult(current, prepared, result) }
        }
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
                val intent = Intent.PassphraseOpen(id, sessions.beginPassphrase())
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
                    27 -> VaultFailureCode.EXTERNAL_SAPLING_RECIPIENT
                    28 -> VaultFailureCode.ORCHARD_INFLOW
                    29 -> VaultFailureCode.SAPLING_NEW_FUNDS
                    20 -> VaultFailureCode.CONSENSUS_BRANCH_EXPIRY
                    30 -> VaultFailureCode.EXPIRY_OUT_OF_RANGE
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
        val current = Operation(Reservation(ticket, custody.owner, custody.use, credentialOwner(custody.owner)), parent.intent,
            { deliverPassphrase(parent, it) }, parent)
        // A single counted use moves between the untimed parent and exact attempt.
        parent.custody = null
        parent.phase = PassphrasePhase.OPENING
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

    private fun creationPasscodeRetry(current:Operation, failure:VaultFailure) {
        val intent=current.intent as? Intent.Create?:return
        if(operation!==current || current.phase!=Phase.RUNNING)return
        current.phase=Phase.AUTH_RETRY_READY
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
                try{intent.passcodeRetry(failure.code,retry)}catch(error:Exception){retire(current,stableFailure(error))}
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
                    intent.passcodeRetry(failure.code, retry)
                } catch (error: Exception) {
                    retire(current, stableFailure(error))
                }
            }
        }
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
        if (runCatching { display.intent.conceal(VaultFailure(VaultFailureCode.CANCELLED)) }.isFailure) cleanupFault = true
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

    private fun renderAccount(completion: (Result<ByteArray?>) -> Unit) {
        scheduler.requireMain()
        val current = operation
        if (current == null || current.intent !is Intent.AccountExport ||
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
                        when (intent.kind) {
                            AndroidAccountExportKind.ACCOUNT ->
                                consumeNativeAccountDisplayPacket(sessions.renderAccount(raw))
                            AndroidAccountExportKind.RECEIVE_ADDRESS ->
                                AccountReveal.validateOwnedDisplay(raw.copyOf(), "receiveAddress")
                        }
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
            eraseIntent(intent, reserved?.owner)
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
                eraseIntent(intent, pending?.owner)
                completion(Result.failure(if (cleanupFault) VaultFailure(VaultFailureCode.STORAGE) else stableFailure(failure)))
                return false
            }
        val ticket = reservation.ticket
        val signingAuthorization = try {
            if (intent is Intent.RoundSign || intent is Intent.PqReceiveAddress ||
                intent is Intent.AccountExport && intent.kind == AndroidAccountExportKind.ACCOUNT)
                biometricPresenter.captureSigningAuthorization() else null
        } catch (failure: Exception) {
            lifetime.cancel(ticket)
            if (!releaseNative(intent)) cleanupFault = true
            closeReservation(reservation)
            eraseIntent(intent, reservation.owner)
            completion(Result.failure(stableFailure(failure)))
            return false
        }
        val current = Operation(reservation, intent, completion, signingAuthorization = signingAuthorization)
        operation = current
        current.timer = scheduler.timeout(maxOf(0, ticket.deadline - scheduler.now())) {
            expire(current)
        }
        if (intent is Intent.AccountExport && intent.kind == AndroidAccountExportKind.RECEIVE_ADDRESS)
            runAccountDisclosure(current) else prepare(current)
        return true
    }

    private fun expire(current: Operation) {
        if (operation !== current) return
        val protectedAction = current.intent !is Intent.AccountExport
        retire(current, VaultFailure(VaultFailureCode.EXPIRED))
        // Revoke first. Conceal on main even if the exact worker and its
        // custody cleanup cannot drain yet; never release that custody early.
        (current.intent as? Intent.Wallet)?.let { intent ->
            if (runCatching(intent.concealExpired).isFailure) cleanupFault = true
        }
        if (protectedAction) retireForInactivity()
    }

    private fun runAccountDisclosure(current: Operation) {
        val intent = current.intent as Intent.AccountExport
        current.phase = Phase.RUNNING
        try {
            scheduler.worker {
                val authorization = current.prepared.getAndSet(null)
                var packet: ByteArray? = null
                val result = runCatching {
                    try {
                        lifetime.requireActive(current.ticket)
                        if (cleanupFault) throw VaultFailure(VaultFailureCode.STORAGE)
                        if (!admission.isCurrent(intent.admissionTicket)) throw VaultFailure(VaultFailureCode.CANCELLED)
                        val maximumBytes = if (intent.kind == AndroidAccountExportKind.ACCOUNT) 1536 else 96 * 1024
                        val output = consumeNativeProductPacket(sessions.finishAccountExport(intent.token), maximumBytes)
                        packet = output
                        if (!admission.isCurrent(intent.admissionTicket)) {
                            output.fill(0); throw VaultFailure(VaultFailureCode.CANCELLED)
                        }
                        output
                    } finally {
                        if (runCatching { authorization?.close() }.isFailure) {
                            packet?.fill(0)
                            cleanupFault = true
                            throw VaultFailure(VaultFailureCode.STORAGE)
                        }
                    }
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
                    is Intent.Create -> intent.setupAuthorization?.let(store::prepareAuthorizedCreation)
                        ?: store.prepareCreation(intent.profile, intent.passcode)
                    is Intent.Presentation -> store.preparePresentation(intent.name,intent.avatar,intent.session)
                    is Intent.Wallet -> store.prepareWalletAction(intent.kind,intent.passcode,intent.authorization)
                    is Intent.NetworkEntry -> store.prepareNetworkEntry(intent.token)
                    is Intent.RoundSign -> store.prepareRoundSigning(intent.lease, intent.terminal) {
                        intent.published.set(true)
                    }
                    is Intent.AccountExport -> store.prepareAccountDisclosureAuthorization(intent.token)
                    is Intent.PqReceiveAddress -> store.preparePqReceiveAddress(intent.operation)
                    is Intent.PhraseReveal -> store.preparePhraseReveal(intent.handle)
                    is Intent.PassphraseOpen -> store.preparePassphraseOpen(intent.token)
                }
                current.prepared.set(prepared)
                if (intent is Intent.Create && intent.setupBiometric != null) {
                    (prepared as? VaultProtectedCreation)?.attachSetupBiometric(intent.setupBiometric)
                        ?: throw VaultFailure(VaultFailureCode.NATIVE)
                }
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
        if (current.intent is Intent.RoundSign || current.intent is Intent.PhraseReveal ||
            current.intent is Intent.AccountExport || current.intent is Intent.PqReceiveAddress) {
            requestSelectedPasscode(current)
            return
        }
        current.phase = Phase.RUNNING
        runAuthenticated(current, null)
    }

    private fun requestSelectedPasscode(current: Operation) {
        val prepared = current.prepared.get() as? VaultSelectedAuthorization
            ?: run { retire(current, VaultFailure(VaultFailureCode.NATIVE)); return }
        current.phase = Phase.AUTHENTICATING
        try {
            val authorizationDetail = when (current.intent) {
                is Intent.PhraseReveal -> WalletPinAuthorizationDetail.Phrase
                is Intent.RoundSign -> WalletPinAuthorizationDetail.Sign
                is Intent.AccountExport -> WalletPinAuthorizationDetail.Account
                is Intent.PqReceiveAddress -> WalletPinAuthorizationDetail.QuantumSafeAddress
                else -> throw VaultFailure(VaultFailureCode.NATIVE)
            }
            current.prompt = passcodePresenter.present(authorizationDetail,
                WalletPasscodePresentationOwner(current.ticket.deadline, current.reservation.credential,
                    cancel = { done ->
                        if (operation === current) {
                            val preserveFrozenReview = current.intent is Intent.RoundSign &&
                                current.phase == Phase.AUTHENTICATING &&
                                current.reservation.credential?.isExplicitRevoke == true &&
                                current.reservation.owner.isCurrent && activeFailure(current.ticket) == null
                            retire(current, VaultFailure(VaultFailureCode.CANCELLED), done,
                                preserveNative = preserveFrozenReview)
                        }
                        else if (cleanupsPending != 0) cleanupWaiters += done
                        else done(cleanupResult())
                    }) {
                    operation === current && current.phase == Phase.AUTHENTICATING &&
                        activeFailure(current.ticket) == null && current.reservation.owner.isCurrent
                }, { passcode, reply ->
                scheduler.requireMain()
                if (operation !== current || current.phase != Phase.AUTHENTICATING) {
                    passcode.fill(0)
                    reply(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
                    return@present
                }
                activeFailure(current.ticket)?.let {
                    passcode.fill(0)
                    reply(Result.failure(it))
                    return@present
                }
                val owned = passcode.copyOf()
                passcode.fill(0)
                scheduler.worker {
                    val result = runCatching {
                        prepared.prepareWithCredential(owned, lifetime, current.ticket)
                    }
                    owned.fill(0)
                    scheduler.main {
                        if (operation !== current || current.phase != Phase.AUTHENTICATING) {
                            result.getOrNull()?.let { closeLater(it, current.reservation.owner) }
                            reply(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
                            return@main
                        }
                        val stable = result.exceptionOrNull()?.let(::stableFailure)
                        if (stable != null) {
                            reply(Result.failure(stable))
                        } else {
                            val attempt = result.getOrThrow()
                            current.credentialAttempt.set(attempt)
                            val binding = attempt.binding
                            val authorization = current.signingAuthorization
                            if (authorization != null && !authorization.matches(binding)) {
                                reply(Result.failure(VaultFailure(VaultFailureCode.BINDING_MISMATCH)))
                                return@main
                            }
                            val needsBiometric = if (authorization != null)
                                authorization.policy == WalletSigningPolicy.CREDENTIAL_THEN_BIOMETRICS
                            else binding != null && biometricPresenter.isConfigured(binding)
                            if (!needsBiometric) {
                                commitSelectedCredential(current, attempt, reply)
                            } else {
                                if (binding == null) {
                                    reply(Result.failure(VaultFailure(VaultFailureCode.BINDING_MISMATCH)))
                                    return@main
                                }
                                beginSelectedBiometric(current, binding) { outcome ->
                                        scheduler.requireMain()
                                        if (operation !== current || current.phase != Phase.AUTHENTICATING) return@beginSelectedBiometric
                                        current.biometricPrompt = null
                                        if (outcome == AndroidVaultBiometrics.Outcome.STORAGE)
                                            latchBiometricStorage(current)
                                        val failure = when {
                                            authorization != null && outcome == AndroidVaultBiometrics.Outcome.NOT_CONFIGURED ->
                                                VaultFailure(VaultFailureCode.STORAGE)
                                            authorization != null && outcome == AndroidVaultBiometrics.Outcome.INVALIDATED ->
                                                VaultFailure(biometricPresenter.policyChangedFailureCode)
                                            else -> biometricOutcomeFailure(outcome)
                                        }
                                        if (failure == null) commitSelectedCredential(current, attempt, reply)
                                        else reply(Result.failure(failure))
                                }
                            }
                        }
                    }
                }
            }, { completed ->
                scheduler.requireMain()
                if (operation !== current || current.phase != Phase.AUTHENTICATING) {
                    current.response?.fill(0)
                    current.response = null
                    return@present
                }
                current.prompt = null
                val failure = completed.exceptionOrNull()
                if (failure != null) {
                    val stable = stableFailure(failure)
                    val signingIntent = current.intent is Intent.RoundSign
                    val preserveFrozenReview = stable.code == VaultFailureCode.CANCELLED &&
                        activeFailure(current.ticket) == null && signingIntent
                    retire(current, stable, preserveNative = preserveFrozenReview)
                } else {
                    if (current.intent is Intent.PhraseReveal) {
                        current.response?.fill(0)
                        current.response = null
                        if (prepared !is VaultWordRead) {
                            retire(current, VaultFailure(VaultFailureCode.NATIVE)); return@present
                        }
                        current.phase = Phase.WORDS_AUTHORIZED
                        try { current.intent.whenDisplaySafe publish@{
                            scheduler.requireMain()
                            if (operation !== current || current.phase != Phase.WORDS_AUTHORIZED) return@publish
                            activeFailure(current.ticket)?.let { retire(current, it); return@publish }
                            val callback = current.completion
                            current.completion = null
                            current.reservation.credential?.completed("completed", value = mapOf(
                                "version" to 1, "id" to current.intent.id, "status" to "readAuthorized"))
                            if (runCatching { callback?.invoke(Result.success(null)) }.isFailure)
                                retire(current, VaultFailure(VaultFailureCode.NATIVE))
                        } } catch (error: Exception) { retire(current, stableFailure(error)) }
                        return@present
                    }
                    val response = current.response
                    current.response = null
                    current.phase = Phase.RUNNING
                    if (current.intent is Intent.AccountExport) {
                        response?.fill(0)
                        runAccountDisclosure(current)
                    } else handleRunResult(current, prepared as? VaultProtectedRead, Result.success(response))
                }
            }).also { current.credentialPresentation = it }
        } catch (failure: Exception) {
            retire(current, stableFailure(failure))
        }
    }

    private fun commitSelectedCredential(
        current: Operation,
        attempt: VaultCredentialAttempt,
        reply: (Result<ByteArray?>) -> Unit,
    ) {
        scheduler.worker {
            val result = runCatching { attempt.commit(lifetime, current.ticket) }
            current.credentialAttempt.compareAndSet(attempt, null)
            scheduler.main {
                if (operation !== current || current.phase != Phase.AUTHENTICATING) {
                    result.getOrNull()?.fill(0)
                    reply(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
                    return@main
                }
                val stable = result.exceptionOrNull()?.let(::stableFailure)
                if (stable != null) reply(Result.failure(stable))
                else {
                    current.response?.fill(0)
                    current.response = result.getOrNull()
                    reply(Result.success(null))
                }
            }
        }
    }

    private fun beginSelectedBiometric(
        current: Operation,
        binding: WalletCredentialBinding,
        completed: (AndroidVaultBiometrics.Outcome) -> Unit,
    ) {
        val presentation = current.credentialPresentation
            ?: run { retire(current, VaultFailure(VaultFailureCode.UNAVAILABLE)); return }
        presentation.prepareBiometrics { hidden ->
            scheduler.requireMain()
            if (operation !== current || current.phase != Phase.AUTHENTICATING) return@prepareBiometrics
            val failure = activeFailure(current.ticket)
                ?: if (!hidden) VaultFailure(VaultFailureCode.UNAVAILABLE) else null
            if (failure != null) { retire(current, failure); return@prepareBiometrics }
            current.biometricPrompt = try { biometricPresenter.present(binding, completed) }
            catch (error: Exception) { retire(current, stableFailure(error)); null }
        }
    }

    private fun runAuthenticated(current: Operation, cipher: Cipher?) {
        val credentialAction = current.prepared.get() as? VaultCredentialAction
        if (credentialAction != null) {
            prepareCredentialAction(current, credentialAction, cipher)
            return
        }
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
                    is VaultSelectedRead -> throw VaultFailure(VaultFailureCode.INVALID_INPUT)
                    is VaultProtectedRead -> prepared.finish(cipher, lifetime, current.ticket)
                    else -> throw VaultFailure(VaultFailureCode.CANCELLED)
                }
            }
            captureWalletAuthorization(current, result.getOrNull())
            scheduler.main {
                handleRunResult(current, ownedPrepared, result)
            }
        }
    }

    private fun prepareCredentialAction(
        current: Operation,
        action: VaultCredentialAction,
        cipher: Cipher?,
    ) {
        current.phase = Phase.RUNNING
        scheduler.worker {
            val result = runCatching {
                action.prepareFirstFactor(cipher, lifetime, current.ticket)
            }
            scheduler.main {
                if (operation !== current) {
                    result.getOrNull()?.let { closeLater(it, current.reservation.owner) }
                    return@main
                }
                result.getOrNull()?.let(current.credentialAttempt::set)
                val failure = activeFailure(current.ticket)
                    ?: result.exceptionOrNull()?.let(::stableFailure)
                if (failure != null) { retire(current, failure); return@main }
                val attempt = result.getOrThrow()
                val binding = attempt.binding
                val removal = (current.intent as? Intent.Wallet)?.biometricRemoval
                if (removal != null) {
                    if (binding == null || binding.method != removal.method ||
                        !binding.walletId.contentEquals(removal.walletId)) {
                        retire(current, VaultFailure(VaultFailureCode.CANCELLED))
                    } else commitCredentialAction(current, attempt)
                    return@main
                }
                if (binding == null || !biometricPresenter.isConfigured(binding)) {
                    commitCredentialAction(current, attempt)
                    return@main
                }
                current.phase = Phase.AUTHENTICATING
                val intent = current.intent as? Intent.Wallet
                    ?: run { retire(current, VaultFailure(VaultFailureCode.NATIVE)); return@main }
                intent.biometricPresented biometricReady@{ hidden ->
                    scheduler.requireMain()
                    if (operation !== current || current.phase != Phase.AUTHENTICATING) return@biometricReady
                    val inactive = activeFailure(current.ticket)
                        ?: if (!hidden) VaultFailure(VaultFailureCode.UNAVAILABLE) else null
                    if (inactive != null) { retire(current, inactive); return@biometricReady }
                    current.prompt = try {
                        biometricPresenter.present(binding) { outcome ->
                        scheduler.requireMain()
                        if (operation !== current || current.phase != Phase.AUTHENTICATING) return@present
                        current.prompt = null
                        if (outcome == AndroidVaultBiometrics.Outcome.STORAGE)
                            latchBiometricStorage(current)
                        val failure = biometricOutcomeFailure(outcome)
                        if (failure == null) commitCredentialAction(current, attempt)
                        else retire(current, failure)
                        }
                    } catch (failure: Exception) {
                        retire(current, stableFailure(failure)); null
                    }
                }
            }
        }
    }

    private fun commitCredentialAction(current: Operation, attempt: VaultCredentialAttempt) {
        if (operation !== current) return
        current.phase = Phase.RUNNING
        scheduler.worker {
            val result = runCatching { attempt.commit(lifetime, current.ticket) }
            current.credentialAttempt.compareAndSet(attempt, null)
            captureWalletAuthorization(current, result.getOrNull())
            scheduler.main { handleRunResult(current, current.prepared.get(), result) }
        }
    }

    private fun latchBiometricStorage(current: Operation) {
        cleanupFault = true
        current.reservation.use.block()
        current.reservation.owner.block()
    }

    private fun handleRunResult(
        current: Operation,
        ownedPrepared: AutoCloseable?,
        result: Result<ByteArray?>,
    ) {
                if (operation !== current) { result.getOrNull()?.fill(0); return }
                val inactive = activeFailure(current.ticket)
                if (inactive != null) {
                    result.getOrNull()?.fill(0)
                    retire(current, inactive); return
                }
                val failure = result.exceptionOrNull()
                if (failure != null) {
                    val stable=stableFailure(failure)
                    if (current.intent is Intent.Create && current.intent.setupAuthorization == null &&
                        ownedPrepared is VaultProtectedCreation && stable.code == VaultFailureCode.STORAGE && ownedPrepared.retryableFailure &&
                        !ownedPrepared.durableMutation
                    ) creationStorageRetry(current, stable)
                    else if(current.intent is Intent.Create && current.intent.setupAuthorization == null && stable.code in setOf(VaultFailureCode.PASSCODE_UNAVAILABLE,VaultFailureCode.PASSCODE_DELAYED) &&
                        ownedPrepared is VaultProtectedCreation && !ownedPrepared.durableMutation)creationPasscodeRetry(current,stable)
                    else retire(current,stable)
                    return
                }
                if (current.intent is Intent.PassphraseOpen) {
                    result.getOrNull()?.fill(0)
                    finishPassphraseOpen(current)
                    return
                }
                if(current.intent is Intent.Wallet || current.intent is Intent.Presentation){ complete(current,result);return }
                if (current.intent is Intent.NetworkEntry) {
                    result.getOrNull()?.fill(0)
                    complete(current, result.map { null })
                    return
                }
                if (current.intent is Intent.RoundSign) {
                    // The round owner retains the response. Release only the
                    // exact protected read before handing its descriptor back.
                    complete(current, result)
                    return
                }
                // Like the account reveal, any Rust transition after admission
                // refuses the derived display.
                if (current.intent is Intent.PqReceiveAddress &&
                    !admission.isCurrent(current.intent.admissionTicket)) {
                    result.getOrNull()?.fill(0)
                    retire(current, VaultFailure(VaultFailureCode.CANCELLED))
                    return
                }
                // A shared-spend review has copied all public review data out
                // of the protected read. Release this Android custody before
                // the final, freshly authenticated signing read. The Rust
                // request handle remains owned by AndroidSharedSpendCoordinator.
                if(current.intent is Intent.Create && ownedPrepared is VaultProtectedCreation && ownedPrepared.commitsViewing){
                    result.getOrNull()?.fill(0)
                    if(!current.intent.viewing.cancel() || nativeAccess.viewingStatus()!=0){
                        nativeAccess.viewingInvalidate();retire(current,VaultFailure(VaultFailureCode.STORAGE));return
                    }
                    AndroidViewingBootstrapState.ready();complete(current,Result.success(null));return
                }
                if (current.intent is Intent.Create) {
                    val token = result.getOrNull() ?: run {
                        retire(current, VaultFailure(VaultFailureCode.STORAGE)); return
                    }
                    token.fill(0)
                    completeViewingInstall(current)
                } else if (current.intent is Intent.PhraseReveal && result.getOrNull() != null) {
                    publishPhraseDisplay(current, result.getOrThrow()!!)
                } else if (result.getOrNull() != null) {
                    current.phase = Phase.RESPONDED
                    current.response = result.getOrNull()
                    current.prepared.getAndSet(null)?.let { closeLater(it, current.reservation.owner) }
                    if (cleanupFault) { retire(current, VaultFailure(VaultFailureCode.STORAGE)); return }
                    val callback = current.completion
                    current.completion = null
                    callback?.invoke(result)
                } else {
                    complete(current, result)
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
                            27 -> VaultFailureCode.EXTERNAL_SAPLING_RECIPIENT
                            28 -> VaultFailureCode.ORCHARD_INFLOW
                            29 -> VaultFailureCode.SAPLING_NEW_FUNDS
                            20 -> VaultFailureCode.CONSENSUS_BRANCH_EXPIRY
                            30 -> VaultFailureCode.EXPIRY_OUT_OF_RANGE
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
                    eraseIntent(current.intent, current.reservation.owner)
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
        val viewing = (current.intent as? Intent.Create)?.viewing
            ?: error("Viewing completion requires a viewing owner")
        cleanupsPending++
        try {
            scheduler.worker {
                var closed = true
                if (runCatching { prepared?.close() }.isFailure) closed = false
                if (!eraseIntent(current.intent, current.reservation.owner)) closed = false
                closeReservation(current.reservation)
                val committed = closed && admission.transition { viewing.commit() }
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
            eraseIntent(current.intent, current.reservation.owner)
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
        val credentialAttempt = current.credentialAttempt.getAndSet(null)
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
                current.signingAuthorization?.close()
                if (runCatching { credentialAttempt?.close() }.isFailure) cleanupFault = true
                if (runCatching { prepared?.close() }.isFailure) cleanupFault = true
                eraseIntent(current.intent, current.reservation.owner)
                closeReservation(current.reservation)
                scheduler.main { finished() }
            }
        } catch (_: Exception) {
            retainUnverified(current, current.reservation.owner)
            credentialAttempt?.let(unverifiedCleanup::add)
            prepared?.let(unverifiedCleanup::add)
            closeReservation(current.reservation)
            finished()
        }
    }

    private fun retire(
        current: Operation, failure: VaultFailure?, cleanupCompletion: ((Result<Unit>) -> Unit)? = null,
        preserveNative: Boolean = false,
    ) {
        if (operation !== current) return
        cleanupsPending++
        // Serialize revocation with every native file commit before reading its mutation flag.
        lifetime.cancel(current.ticket)
        val uncertainCreation=(current.prepared.get() as? VaultProtectedCreation)?.durableMutation==true || (current.prepared.get() as? VaultProtectedRead)?.durableMutation==true
        val terminalFailure = if (uncertainCreation) VaultFailure(VaultFailureCode.STORAGE) else failure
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
        runCatching { current.biometricPrompt?.close() }
        current.biometricPrompt = null
        if (uncertainCreation || failure != null && protectedCustodyFault(current.intent, failure.code)) {
            val invalidated = runCatching { admission.transition { nativeAccess.viewingInvalidate() == 0 } }
                .getOrDefault(false)
            AndroidViewingBootstrapState.invalidated()
            if (!invalidated) cleanupFault = true
        }
        (current.intent as? Intent.PhraseReveal)?.let { intent ->
            if (runCatching { intent.conceal(failure ?: VaultFailure(VaultFailureCode.CANCELLED)) }.isFailure) cleanupFault = true
        }
        current.response?.fill(0)
        current.response = null
        val reason = when (failure?.code) {
            VaultFailureCode.DENIED -> 2
            VaultFailureCode.UNAVAILABLE -> 3
            else -> 1
        }
        val released = if (preserveNative || current.intent is Intent.PassphraseOpen || current.intent is Intent.RoundSign) true
        else releaseNative(current.intent, reason)
        if (!released) cleanupFault = true
        // The serial worker owns any already-running derivation and its answers.
        // Queue erasure after that worker, never race zeroization with JNI.
        val prepared = current.prepared.getAndSet(null)
        val credentialAttempt = current.credentialAttempt.getAndSet(null)
        val callback = current.completion
        current.completion = null
        try { scheduler.worker {
            var cleaned = true
            current.signingAuthorization?.close()
            if (runCatching { credentialAttempt?.close() }.isFailure) cleaned = false
            if (runCatching { prepared?.close() }.isFailure) cleaned = false
            current.walletAuthorization.getAndSet(null)?.let { authorization ->
                try {
                    if (runCatching { walletAuthorizationCancel(authorization) }.getOrDefault(false).not())
                        cleaned = false
                } finally { authorization.fill(0) }
            }
            if (!preserveNative && current.intent is Intent.RoundSign && !releaseNative(current.intent, reason))
                cleaned = false
            val passphrase = current.intent as? Intent.PassphraseOpen
            if (passphrase != null && runCatching {
                    admission.transition { sessions.cancelPassphrase(passphrase.token) }
                }.getOrNull() !in setOf(0, 5, 6, 15)) cleaned = false
            if (!eraseIntent(current.intent, current.reservation.owner)) cleaned = false
            if (!cleaned) cleanupFault = true
            closeReservation(current.reservation)
            scheduler.main {
                cleanupsPending--
                // Cancellation cannot report a harmless close once a document may have changed.
                if(uncertainCreation)cleanupFault=true
                val cleanup = cleanupResult()
                cleanupCompletion?.invoke(cleanup)
                notifyCleanupWaiters()
                if (failure != null) callback?.invoke(Result.failure(
                    if (cleanup.isFailure) VaultFailure(VaultFailureCode.STORAGE, failure.diagnostic)
                    else checkNotNull(terminalFailure),
                ))
            }
        } } catch (_: Exception) {
            retainUnverified(current, current.reservation.owner)
            credentialAttempt?.let(unverifiedCleanup::add)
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

    private fun releaseNative(intent: Intent, reason: Int = 1): Boolean = admission.transition {
        // Review adoption can still be running on the serial worker. Its Read
        // retains the handle and cancels it after derivation drains in retire.
        if (intent is Intent.AccountExport) {
            return@transition runCatching {
                sessions.cancelAccountExport(intent.token) in setOf(0, 5, 6)
            }.getOrDefault(false)
        }
        if (intent is Intent.NetworkEntry) return@transition true
        // No Rust session exists; its prepared read cancels any unused grant on close.
        if (intent is Intent.PqReceiveAddress) return@transition true
        if (intent is Intent.PhraseReveal) {
            return@transition runCatching { sessions.cancelHandle(intent.handle) in setOf(0, 2, 5) }.getOrDefault(false)
        }
        if (intent is Intent.PassphraseOpen) {
            return@transition false
        }
        if (intent is Intent.RoundSign) {
            return@transition runCatching {
                if (intent.published.get()) nativeAccess.roundTerminate(intent.terminal) in setOf(0, 2, 5)
                else nativeAccess.roundConceal(intent.requestRetire) in setOf(0, 2, 5)
            }.getOrDefault(false)
        }
        // Expired means the native owner has already removed its state. Other
        // nonzero statuses are not proof of cleanup, including a consumed draft.
        val released = runCatching {
            val status = when (intent) {
                is Intent.RoundSign -> error("Round signing uses exact cleanup")
                is Intent.PhraseReveal -> error("Phrase viewing uses exact cleanup")
                is Intent.Create -> {
                    val draft = sessions.abortDraft(intent.draft)
                    if (!intent.viewing.cancel()) return@transition false
                    draft
                }
                is Intent.Wallet, is Intent.Presentation -> 0
                is Intent.NetworkEntry -> error("Network entry uses exact cleanup")
                is Intent.AccountExport -> error("Account exports use exact cleanup")
                is Intent.PqReceiveAddress -> error("The Quantum-Safe address has no native session")
                is Intent.PassphraseOpen -> error("Passphrase opening uses exact cleanup")
            }
            status == 0 || status == 5
        }.getOrDefault(false)
        released || runCatching { sessions.reset() }.getOrDefault(false)
    }

    private fun protectedCustodyFault(intent: Intent, code: VaultFailureCode): Boolean {
        // Its fresh read shares custody faults, but its 11 means "not Testnet", not custody.
        if (intent is Intent.PqReceiveAddress) {
            return code == VaultFailureCode.CUSTODY_MISSING || code == VaultFailureCode.CUSTODY_CORRUPT
        }
        val freshRead = intent is Intent.RoundSign || intent is Intent.PhraseReveal ||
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

    private fun closeRejectedSetupBiometric(
        enrollment: AndroidVaultBiometrics.PendingEnrollment?,
    ): Boolean = try {
        enrollment?.close()
        true
    } catch (_: Exception) {
        cleanupFault = true
        false
    }

    private fun eraseIntent(intent: Intent, owner: AndroidVaultStorageGate.Owner?): Boolean = try {
        intent.erase()
        true
    } catch (_: Exception) {
        cleanupFault = true
        owner?.block()
        false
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
            return Reservation(ticket, exactOwner, use, credentialOwner(exactOwner))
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

    private fun stableFailure(failure: Throwable): VaultFailure =
        if(failure is VaultFailure) failure else VaultFailure(AndroidVaultStore.failureCode(failure as? Exception ?: Exception()))

    private fun activeFailure(ticket: AndroidVaultLifetime.Ticket): VaultFailure? =
        runCatching { lifetime.requireActive(ticket) }.exceptionOrNull()?.let(::stableFailure)

    companion object {
        fun forActivity(
            activity: Activity, admission: AndroidRustAdmission,
            owner: () -> AndroidVaultStorageGate.Owner, onCustodyAdmission: () -> Unit,
        ): AndroidVaultCoordinator =
            AndroidVaultCoordinator({ AndroidMultiWalletStore(activity.applicationContext, it) }, admission,
                SystemVaultScheduler(), DirectVaultNativeSessions,
                owner, onCustodyAdmission,
                passcodePresenter = AndroidWalletPasscodePresenter(),
                biometricPresenter = AndroidWalletBiometricPresenter(activity),
                credentialOwner = { (activity as? MainActivity)?.credentialForNativeOwner(it) })
    }
}
