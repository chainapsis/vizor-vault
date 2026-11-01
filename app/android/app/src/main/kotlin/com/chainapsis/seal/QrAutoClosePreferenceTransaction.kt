package com.chainapsis.seal

import android.app.Activity
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import java.lang.ref.WeakReference

internal const val QR_AUTO_CLOSE_AUTH_TIMEOUT_MS = 120_000L
internal val QR_AUTO_CLOSE_ALLOWED_AUTHENTICATORS =
    BiometricManager.Authenticators.DEVICE_CREDENTIAL

internal interface QrAutoClosePreferenceStore {
    fun readQrAutoClosePreference(): QrAutoClosePreferenceObservation
    fun enableQrAutoClose(): QrAutoClosePreferenceCommit
    fun disableQrAutoClose(): QrAutoClosePreferenceCommit
}

internal data class QrAutoClosePolicyPublication(
    val policy: QrAutoClosePolicy,
    val revision: Long,
    val retryRequired: Boolean,
) {
    init { require(revision >= 0) }
    val enabled: Boolean get() = policy == QrAutoClosePolicy.TIMED
}

internal data class QrAutoCloseDisableIntent(
    val id: String,
    val expectedRevision: Long,
    val foregroundEpoch: Long,
) {
    init {
        require(id.length == 64 && id.all { it in '0'..'9' || it in 'a'..'f' })
        require(expectedRevision >= 0 && foregroundEpoch >= 0)
    }
}

internal enum class QrAutoCloseCredentialResult { SUCCEEDED, CANCELLED, DENIED, UNAVAILABLE }

internal interface QrAutoCloseCredentialAuthenticator {
    fun authenticate(
        intent: QrAutoCloseDisableIntent,
        completion: (QrAutoCloseDisableIntent, QrAutoCloseCredentialResult) -> Unit,
    ): AutoCloseable
}

internal class AndroidQrAutoCloseCredentialAuthenticator(
    private val activity: Activity,
) : QrAutoCloseCredentialAuthenticator {
    override fun authenticate(
        intent: QrAutoCloseDisableIntent,
        completion: (QrAutoCloseDisableIntent, QrAutoCloseCredentialResult) -> Unit,
    ): AutoCloseable {
        return AndroidDeviceCredentialPrompt.authenticate(
            activity,
            activity.getString(R.string.native_auth_qr_timeout_title),
            activity.getString(R.string.native_auth_qr_timeout_subtitle),
        ) { completion(intent, it) }
    }
}

/** Fresh OS prompt only; each caller owns its typed intent and commit fence. */
internal object AndroidDeviceCredentialPrompt {
    fun authenticate(activity: Activity, title: String, subtitle: String,
        completion: (QrAutoCloseCredentialResult) -> Unit): AutoCloseable {
        val cancellation = CancellationSignal()
        val prompt = BiometricPrompt.Builder(activity)
            .setTitle(title)
            .setSubtitle(subtitle)
            .setAllowedAuthenticators(QR_AUTO_CLOSE_ALLOWED_AUTHENTICATORS)
            .build()
        prompt.authenticate(
            cancellation,
            activity.mainExecutor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    completion(QrAutoCloseCredentialResult.SUCCEEDED)
                }

                override fun onAuthenticationError(code: Int, message: CharSequence) {
                    val result = when (code) {
                        BiometricPrompt.BIOMETRIC_ERROR_CANCELED,
                        BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED ->
                            QrAutoCloseCredentialResult.CANCELLED
                        BiometricPrompt.BIOMETRIC_ERROR_HW_NOT_PRESENT,
                        BiometricPrompt.BIOMETRIC_ERROR_NO_BIOMETRICS,
                        BiometricPrompt.BIOMETRIC_ERROR_NO_DEVICE_CREDENTIAL,
                        BiometricPrompt.BIOMETRIC_ERROR_HW_UNAVAILABLE ->
                            QrAutoCloseCredentialResult.UNAVAILABLE
                        else -> QrAutoCloseCredentialResult.DENIED
                    }
                    completion(result)
                }

                // A failed attempt is not a terminal authentication result.
                override fun onAuthenticationFailed() = Unit
            },
        )
        return AutoCloseable { cancellation.cancel() }
    }
}

internal interface QrAutoCloseMainExecutor {
    fun requireMain()
    fun main(body: () -> Unit)
    fun timeout(milliseconds: Long, body: () -> Unit): AutoCloseable
}

internal class AndroidQrAutoCloseMainExecutor : QrAutoCloseMainExecutor {
    private val handler = Handler(Looper.getMainLooper())
    override fun requireMain() { check(Looper.myLooper() == Looper.getMainLooper()) }
    override fun main(body: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) body() else handler.post(body)
    }
    override fun timeout(milliseconds: Long, body: () -> Unit): AutoCloseable {
        val runnable = Runnable(body)
        handler.postDelayed(runnable, milliseconds)
        return AutoCloseable { handler.removeCallbacks(runnable) }
    }
}

internal enum class QrAutoCloseTransactionOutcome {
    COMMITTED, UNCHANGED, UNRESOLVED, CANCELLED, DENIED, UNAVAILABLE,
}

internal data class QrAutoCloseTransactionResult(
    val outcome: QrAutoCloseTransactionOutcome,
    val publication: QrAutoClosePolicyPublication,
)

internal enum class QrAutoCloseCancelResult { CLOSED, ABSENT }

internal interface QrAutoCloseCredentialHandoffSession {
    fun launched(): Boolean
    fun complete(delivery: () -> Unit)
    fun revoke()
}

internal class QrAutoClosePreferenceTransactionCoordinator(
    private val store: QrAutoClosePreferenceStore,
    private val authenticator: QrAutoCloseCredentialAuthenticator,
    private val main: QrAutoCloseMainExecutor,
    private val isIntentCurrent: (QrAutoCloseDisableIntent) -> Boolean,
    private val publish: (QrAutoClosePolicyPublication) -> Unit,
    private val beginCredentialHandoff: (
        QrAutoCloseDisableIntent,
        (Boolean) -> Unit,
    ) -> QrAutoCloseCredentialHandoffSession,
) {
    private class Pending(
        val intent: QrAutoCloseDisableIntent,
        val completions: MutableList<(QrAutoCloseTransactionResult) -> Unit>,
    ) {
        var prompt: AutoCloseable? = null
        var timeout: AutoCloseable? = null
        var handoffSession: QrAutoCloseCredentialHandoffSession? = null
        var earlyHandoffAcknowledgement: Boolean? = null
        var beginResolved = false
        var handoffAccepted = false
        var handoffEnded = false
        var handoffCompletionRequested = false
        var authenticationTerminal = false
    }

    private var current: QrAutoClosePolicyPublication? = null
    private var pending: Pending? = null

    fun read(): QrAutoClosePolicyPublication {
        main.requireMain()
        return reconcile(store.readQrAutoClosePreference())
    }

    fun set(
        id: String,
        enabled: Boolean,
        expectedRevision: Long,
        foregroundEpoch: Long,
        completion: (QrAutoCloseTransactionResult) -> Unit,
    ) {
        main.requireMain()
        val publication = read()
        if (expectedRevision != publication.revision) {
            completion(QrAutoCloseTransactionResult(QrAutoCloseTransactionOutcome.UNCHANGED, publication))
            return
        }
        if (enabled) {
            cancelPending(QrAutoCloseTransactionOutcome.CANCELLED)
            if (publication.enabled && !publication.retryRequired) {
                completion(QrAutoCloseTransactionResult(QrAutoCloseTransactionOutcome.UNCHANGED, publication))
                return
            }
            finishStoreCommit(store.enableQrAutoClose(), completion)
            return
        }
        if (!publication.enabled) {
            completion(QrAutoCloseTransactionResult(QrAutoCloseTransactionOutcome.UNCHANGED, publication))
            return
        }
        val intent = QrAutoCloseDisableIntent(id, expectedRevision, foregroundEpoch)
        val active = pending
        if (active != null) {
            if (active.intent == intent) active.completions += completion
            else completion(QrAutoCloseTransactionResult(QrAutoCloseTransactionOutcome.UNCHANGED, publication))
            return
        }
        val request = Pending(intent, mutableListOf(completion))
        pending = request
        request.timeout = main.timeout(QR_AUTO_CLOSE_AUTH_TIMEOUT_MS) {
            main.requireMain()
            if (pending === request) settle(request, QrAutoCloseTransactionOutcome.CANCELLED)
        }
        try {
            val requestRef = WeakReference(request)
            val session = beginCredentialHandoff(intent) { accepted ->
                requestRef.get()?.let { receiveHandoffAcknowledgement(it, accepted) }
            }
            if (pending === request) {
                request.handoffSession = session
                request.earlyHandoffAcknowledgement?.let { accepted ->
                    request.earlyHandoffAcknowledgement = null
                    receiveHandoffAcknowledgement(request, accepted)
                }
            } else {
                session.revoke()
            }
        } catch (_: Exception) {
            if (pending === request) settle(request, QrAutoCloseTransactionOutcome.CANCELLED)
        }
    }

    fun cancel(id: String): QrAutoCloseCancelResult {
        main.requireMain()
        val active = pending ?: return QrAutoCloseCancelResult.ABSENT
        if (active.intent.id != id) return QrAutoCloseCancelResult.ABSENT
        settle(active, QrAutoCloseTransactionOutcome.CANCELLED)
        return QrAutoCloseCancelResult.CLOSED
    }

    fun cancelAll() {
        main.requireMain()
        cancelPending(QrAutoCloseTransactionOutcome.CANCELLED)
    }

    private fun receiveCredential(
        request: Pending,
        intent: QrAutoCloseDisableIntent,
        result: QrAutoCloseCredentialResult,
    ) {
        main.main {
            main.requireMain()
            val active = pending ?: return@main
            if (active !== request || active.intent != intent) return@main
            if (active.authenticationTerminal) return@main
            active.authenticationTerminal = true
            active.prompt?.close()
            active.prompt = null
            when (result) {
                QrAutoCloseCredentialResult.SUCCEEDED -> {
                    if (!isIntentCurrent(intent) || current?.revision != intent.expectedRevision) {
                        settle(active, QrAutoCloseTransactionOutcome.CANCELLED)
                    } else {
                        completeHandoff(active) {
                            if (pending !== active || !isIntentCurrent(intent) ||
                                current?.revision != intent.expectedRevision) {
                                if (pending === active) {
                                    settle(active, QrAutoCloseTransactionOutcome.CANCELLED)
                                }
                            } else {
                                closePending(active, revokeHandoff = false)
                                finishStoreCommit(store.disableQrAutoClose(), active.completions)
                            }
                        }
                    }
                }
                QrAutoCloseCredentialResult.CANCELLED ->
                    completeHandoff(active) {
                        if (pending === active) settle(
                            active,
                            QrAutoCloseTransactionOutcome.CANCELLED,
                            revokeHandoff = false,
                        )
                    }
                QrAutoCloseCredentialResult.DENIED ->
                    completeHandoff(active) {
                        if (pending === active) settle(
                            active,
                            QrAutoCloseTransactionOutcome.DENIED,
                            revokeHandoff = false,
                        )
                    }
                QrAutoCloseCredentialResult.UNAVAILABLE ->
                    completeHandoff(active) {
                        if (pending === active) settle(
                            active,
                            QrAutoCloseTransactionOutcome.UNAVAILABLE,
                            revokeHandoff = false,
                        )
                    }
            }
        }
    }

    private fun receiveHandoffAcknowledgement(request: Pending, accepted: Boolean) {
        main.main {
            main.requireMain()
            val session = request.handoffSession
            if (session == null) {
                if (request.earlyHandoffAcknowledgement == null) {
                    request.earlyHandoffAcknowledgement = accepted
                }
                return@main
            }
            if (request.beginResolved) return@main
            request.beginResolved = true
            if (!accepted) {
                if (pending === request) settle(request, QrAutoCloseTransactionOutcome.CANCELLED)
                return@main
            }
            request.handoffAccepted = true
            if (pending !== request) {
                session.revoke()
                request.handoffEnded = true
                return@main
            }
            if (!isIntentCurrent(request.intent) || current?.revision != request.intent.expectedRevision) {
                settle(request, QrAutoCloseTransactionOutcome.CANCELLED)
                return@main
            }
            try {
                val requestRef = WeakReference(request)
                val prompt = authenticator.authenticate(request.intent) { intent, result ->
                    requestRef.get()?.let { receiveCredential(it, intent, result) }
                }
                if (pending === request) {
                    request.prompt = prompt
                    if (request.handoffSession?.launched() != true) {
                        settle(request, QrAutoCloseTransactionOutcome.CANCELLED)
                    }
                } else prompt.close()
            } catch (_: Exception) {
                if (pending === request) {
                    settle(request, QrAutoCloseTransactionOutcome.UNAVAILABLE)
                }
            }
        }
    }

    private fun finishStoreCommit(
        commit: QrAutoClosePreferenceCommit,
        completion: (QrAutoCloseTransactionResult) -> Unit,
    ) = finishStoreCommit(commit, listOf(completion))

    private fun finishStoreCommit(
        commit: QrAutoClosePreferenceCommit,
        completions: List<(QrAutoCloseTransactionResult) -> Unit>,
    ) {
        main.requireMain()
        val publication = reconcile(commit.observation)
        val outcome = when (commit) {
            is QrAutoClosePreferenceCommit.Committed -> QrAutoCloseTransactionOutcome.COMMITTED
            is QrAutoClosePreferenceCommit.Unchanged -> QrAutoCloseTransactionOutcome.UNCHANGED
            is QrAutoClosePreferenceCommit.Unresolved -> QrAutoCloseTransactionOutcome.UNRESOLVED
        }
        val result = QrAutoCloseTransactionResult(outcome, publication)
        completions.forEach { it(result) }
    }

    private fun settle(
        active: Pending,
        outcome: QrAutoCloseTransactionOutcome,
        revokeHandoff: Boolean = true,
    ) {
        main.requireMain()
        closePending(active, revokeHandoff)
        val publication = current ?: read()
        val result = QrAutoCloseTransactionResult(outcome, publication)
        active.completions.forEach { it(result) }
    }

    private fun closePending(
        active: Pending,
        revokeHandoff: Boolean,
    ) {
        if (pending !== active) return
        pending = null
        active.timeout?.close()
        active.prompt?.close()
        if (revokeHandoff) revokeHandoff(active)
    }

    private fun completeHandoff(active: Pending, delivery: () -> Unit) {
        if (!active.handoffAccepted || active.handoffEnded || active.handoffCompletionRequested) return
        active.handoffCompletionRequested = true
        val session = active.handoffSession ?: return
        session.complete {
            main.main {
                main.requireMain()
                if (active.handoffEnded) return@main
                active.handoffEnded = true
                delivery()
            }
        }
    }

    private fun revokeHandoff(
        active: Pending,
    ) {
        if (active.handoffEnded) return
        active.handoffEnded = true
        active.handoffSession?.revoke()
    }

    private fun cancelPending(outcome: QrAutoCloseTransactionOutcome) {
        pending?.let { settle(it, outcome) }
    }

    private fun reconcile(observation: QrAutoClosePreferenceObservation): QrAutoClosePolicyPublication {
        val previous = current
        if (previous != null && previous.policy == observation.policy &&
            previous.retryRequired == observation.retryRequired) return previous
        val revision = if (previous == null) 0 else Math.addExact(previous.revision, 1)
        return QrAutoClosePolicyPublication(observation.policy, revision, observation.retryRequired).also {
            current = it
            publish(it)
        }
    }
}
