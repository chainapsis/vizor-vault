package com.keplr.vizor.vault

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.atomic.AtomicBoolean

/** The native operation/selection binding excludes temporary OS inactivity. */
internal class CredentialSecurityRequest(
    val operation: String,
    val purpose: WalletPasscodePurpose,
    val method: WalletCredentialMethod,
    val current: () -> Boolean,
    val deadline: () -> Long?,
    /** Existing native ingress synchronously copies/adopts before returning. */
    val attempt: (ByteArray, (Result<ByteArray?>) -> Unit) -> Unit,
    val cancel: ((Result<Unit>) -> Unit) -> Unit,
    val currentAccepted: (() -> Unit)? = null,
    /** Parent retains its original grant/draft, deadline and expiry cleanup across this child. */
    val rewound: ((Long?) -> Unit)? = null,
    /** Native result ownership transfers here; this never returns a grant to Dart. */
    val completed: (Result<ByteArray?>) -> Unit,
)

/** Await one bounded submission under the existing native security flow, without a view or paint ACK. */
internal class CredentialSecurityOwner(
    private val request: CredentialSecurityRequest,
    private val safe: () -> Boolean,
    private val challenge: (CredentialOperationStep.Need) -> Unit,
    /** Exact operation host covers/revokes first for native expiry/lifecycle facts. */
    private val protectRevocation: (VaultFailure) -> Unit,
    private val main: Handler = Handler(Looper.getMainLooper()),
    private val now: () -> Long = SystemClock::elapsedRealtime,
    private val random: (ByteArray) -> Unit = SecureRandom()::nextBytes,
) : WalletCredentialHandle {
    private val input = WalletCredentialEntry(request.purpose, request.method)
    private var originalDeadline = request.deadline()
    private var deadlineScheduled = false
    private var token: ByteArray? = null
    private var waitUntil = 0L
    private var feedback = "none"
    private var waitingForSafety = false
    private var ending = false
    private var delivered = false
    private var biometricWasPresented = false
    private val expire = Runnable { interrupt(VaultFailure(VaultFailureCode.EXPIRED)) }
    val hasPrivateWork: Boolean get() = !delivered && (token != null || input.isPending || waitingForSafety)

    init { require(CredentialOperationProtocol.operation(request.operation)) }

    fun start() { requireMain(); next() }

    /** A safe OS return may issue a pending challenge, never repeat a comparison. */
    fun resume() {
        requireMain()
        if (!ending && waitingForSafety) next()
    }

    private fun live(): Boolean {
        val candidate = request.deadline()
        if (originalDeadline != null && candidate != originalDeadline) return false
        if (originalDeadline == null && candidate != null) originalDeadline = candidate
        if (!deadlineScheduled) originalDeadline?.let {
            deadlineScheduled = true
            main.postDelayed(expire, (it - now()).coerceAtLeast(0))
        }
        return request.current() && (originalDeadline == null || now() < checkNotNull(originalDeadline))
    }

    private fun next() {
        if (ending) return
        if (!live()) { interrupt(VaultFailure(VaultFailureCode.EXPIRED)); return }
        if (!safe()) { waitingForSafety = true; return }
        waitingForSafety = false
        token?.fill(0)
        val issued = ByteArray(32)
        try {
            random(issued)
            if (!CredentialOperationProtocol.token(issued)) {
                interrupt(VaultFailure(VaultFailureCode.NATIVE))
                return
            }
            token = issued
        } finally {
            if (token !== issued) issued.fill(0)
        }
        val purpose = when (input.purpose) {
            WalletPasscodePurpose.UNLOCK -> "unlock"
            WalletPasscodePurpose.OLD_PASSCODE -> "current"
            WalletPasscodePurpose.SET -> if (input.confirmingPin) "confirm" else "set"
            WalletPasscodePurpose.DELETE -> "delete"
            WalletPasscodePurpose.REAUTHORIZE -> "authorize"
        }
        challenge(CredentialOperationStep.Need(request.operation, purpose, input.method,
            (waitUntil - now()).coerceIn(0L, 3_600_000L), issued, feedback))
    }

    /** Null means adopted. A refused replay cannot replace this owner's pending reply. */
    fun submit(value: CredentialOperationCommand.Submit): CredentialOperationFailure? {
        requireMain()
        try {
            if (value.operation != request.operation || ending) return CredentialOperationFailure.STALE_OPERATION
            if (input.isPending) return CredentialOperationFailure.BUSY
            val issued = token ?: return CredentialOperationFailure.STALE_OPERATION
            if (!MessageDigest.isEqual(issued, value.token)) return CredentialOperationFailure.STALE_OPERATION
            issued.fill(0); token = null
            if (!live()) { interrupt(VaultFailure(VaultFailureCode.EXPIRED)); return null }
            if (value.commit != (input.purpose == WalletPasscodePurpose.SET) ||
                value.method != input.method && !input.switchTo(value.method)) {
                interrupt(VaultFailure(VaultFailureCode.DENIED)); return null
            }
            // A raced inactive/backoff submission costs no comparison and retains no input.
            // Its next reply waits for safe issuance, never for a Flutter frame.
            if (!safe() || now() < waitUntil) { next(); return null }
            when (val received = input.consume(value.primary, value.confirmation)) {
                WalletCredentialEntry.Input.ConfirmPin -> { feedback = "none"; next() }
                WalletCredentialEntry.Input.ConfirmationMismatch -> { feedback = "confirmationMismatch"; next() }
                is WalletCredentialEntry.Input.Submit -> runAttempt(received.credential)
                else -> interrupt(VaultFailure(VaultFailureCode.INVALID_INPUT))
            }
            return null
        } finally {
            value.token.fill(0); value.primary.fill(0); value.confirmation?.fill(0)
        }
    }

    private fun runAttempt(bytes: ByteArray) {
        val settled = AtomicBoolean(false)
        try {
            request.attempt(bytes) { outcome ->
                if (!settled.compareAndSet(false, true)) { outcome.getOrNull()?.fill(0); return@attempt }
                // The first callback owns its result independently of duplicate aliases.
                val owned = try { outcome.map { it?.copyOf() } }
                    finally { outcome.getOrNull()?.fill(0) }
                owned.getOrNull().eraseUnlessQueued { main.post { finishAttempt(owned) } }
            }
        } catch (_: Exception) {
            interrupt(VaultFailure(VaultFailureCode.NATIVE))
        } finally {
            bytes.fill(0)
            if (!ending && !live()) interrupt(VaultFailure(VaultFailureCode.EXPIRED))
        }
    }

    private fun finishAttempt(outcome: Result<ByteArray?>) {
        if (ending) { outcome.getOrNull()?.fill(0); return }
        val failure = outcome.exceptionOrNull() as? VaultFailure
        val biometricRetry = biometricWasPresented && input.purpose == WalletPasscodePurpose.UNLOCK &&
            failure?.code in setOf(VaultFailureCode.CANCELLED, VaultFailureCode.UNAVAILABLE,
                VaultFailureCode.BIOMETRICS_LOCKED_OUT)
        biometricWasPresented = false
        val advance = input.settled(outcome.isSuccess)
        when {
            !live() -> { outcome.getOrNull()?.fill(0); interrupt(VaultFailure(VaultFailureCode.EXPIRED)) }
            biometricRetry -> {
                outcome.getOrNull()?.fill(0)
                feedback = when (failure!!.code) {
                    VaultFailureCode.BIOMETRICS_LOCKED_OUT -> "biometricsLockedOut"
                    VaultFailureCode.UNAVAILABLE -> "biometricsUnavailable"
                    else -> "biometricCancelled"
                }
                waitUntil = 0; next()
            }
            advance -> {
                outcome.getOrNull()?.fill(0)
                request.currentAccepted?.invoke()
                feedback = "none"; waitUntil = 0; next()
            }
            failure?.code in setOf(VaultFailureCode.PASSCODE_MISMATCH,
                VaultFailureCode.PASSCODE_UNAVAILABLE, VaultFailureCode.PASSCODE_DELAYED) -> {
                outcome.getOrNull()?.fill(0)
                if (failure!!.waitMs !in 0..3_600_000L) {
                    interrupt(VaultFailure(VaultFailureCode.INVALID_INPUT)); return
                }
                feedback = if (failure.code == VaultFailureCode.PASSCODE_UNAVAILABLE) "duplicate" else "mismatch"
                waitUntil = if (failure.waitMs == 0L) 0 else Math.addExact(now(), failure.waitMs)
                next()
            }
            else -> {
                ending = true
                main.removeCallbacks(expire)
                input.close()
                deliver(outcome)
            }
        }
    }

    override fun prepareBiometrics(ready: (Boolean) -> Unit) {
        requireMain()
        val accepted = !ending && input.isPending && live() && safe()
        if (accepted) biometricWasPresented = true
        ready(accepted)
    }

    /** Explicit child revoke at Confirm erases only its candidate, not the parent's authority. */
    fun rewindCandidate(): Boolean {
        requireMain()
        val rewind = request.rewound ?: return false
        if (ending || input.isPending || !live() || !input.backToSet()) return false
        ending = true
        token?.fill(0); token = null
        waitingForSafety = false
        main.removeCallbacks(expire)
        input.close()
        try {
            rewind(originalDeadline)
            delivered = true
        } catch (_: Exception) {
            ending = false
            interrupt(VaultFailure(VaultFailureCode.STORAGE))
        }
        return true
    }

    fun interrupt(failure: VaultFailure) {
        requireMain()
        if (ending) return
        ending = true
        var refusal = failure
        try { protectRevocation(failure) } catch (_: Exception) { refusal = VaultFailure(VaultFailureCode.STORAGE) }
        token?.fill(0); token = null
        waitingForSafety = false
        main.removeCallbacks(expire)
        input.close() // Never erase a separate coordinator's live worker borrow.
        try {
            request.cancel { cleanup -> main.post {
                deliver(Result.failure(if (cleanup.isSuccess) refusal else VaultFailure(VaultFailureCode.STORAGE)))
            } }
        } catch (_: Exception) { deliver(Result.failure(VaultFailure(VaultFailureCode.STORAGE))) }
    }

    private fun deliver(result: Result<ByteArray?>) {
        if (delivered) { result.getOrNull()?.fill(0); return }
        delivered = true
        request.completed(result)
    }

    override fun close() = interrupt(VaultFailure(VaultFailureCode.CANCELLED))
    private fun requireMain() = check(Looper.myLooper() == Looper.getMainLooper())
}
