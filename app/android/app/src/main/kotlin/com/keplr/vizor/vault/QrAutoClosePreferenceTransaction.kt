package com.keplr.vizor.vault

import android.os.Handler
import android.os.Looper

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

internal enum class QrAutoCloseTransactionOutcome {
    COMMITTED, UNCHANGED, UNRESOLVED, CANCELLED, DENIED, UNAVAILABLE,
}

internal data class QrAutoCloseTransactionResult(
    val outcome: QrAutoCloseTransactionOutcome,
    val publication: QrAutoClosePolicyPublication,
)

internal enum class QrAutoCloseCancelResult { CLOSED, ABSENT }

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

/** QR lifetime preference is a local setting. It never opens an OS authentication surface. */
internal class QrAutoClosePreferenceTransactionCoordinator(
    private val store: QrAutoClosePreferenceStore,
    private val main: QrAutoCloseMainExecutor,
    private val isIntentCurrent: (QrAutoCloseDisableIntent) -> Boolean,
    private val publish: (QrAutoClosePolicyPublication) -> Unit,
) {
    private var current: QrAutoClosePolicyPublication? = null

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
        if (!enabled) {
            val intent = runCatching {
                QrAutoCloseDisableIntent(id, expectedRevision, foregroundEpoch)
            }.getOrNull()
            if (intent == null || !isIntentCurrent(intent)) {
                completion(QrAutoCloseTransactionResult(QrAutoCloseTransactionOutcome.CANCELLED, publication))
                return
            }
        }
        if (enabled == publication.enabled && !publication.retryRequired) {
            completion(QrAutoCloseTransactionResult(QrAutoCloseTransactionOutcome.UNCHANGED, publication))
            return
        }
        finishStoreCommit(
            if (enabled) store.enableQrAutoClose() else store.disableQrAutoClose(),
            completion,
        )
    }

    fun cancel(@Suppress("UNUSED_PARAMETER") id: String): QrAutoCloseCancelResult {
        main.requireMain()
        return QrAutoCloseCancelResult.ABSENT
    }

    fun cancelAll() {
        main.requireMain()
    }

    private fun finishStoreCommit(
        commit: QrAutoClosePreferenceCommit,
        completion: (QrAutoCloseTransactionResult) -> Unit,
    ) {
        val publication = reconcile(commit.observation)
        val outcome = when (commit) {
            is QrAutoClosePreferenceCommit.Committed -> QrAutoCloseTransactionOutcome.COMMITTED
            is QrAutoClosePreferenceCommit.Unchanged -> QrAutoCloseTransactionOutcome.UNCHANGED
            is QrAutoClosePreferenceCommit.Unresolved -> QrAutoCloseTransactionOutcome.UNRESOLVED
        }
        completion(QrAutoCloseTransactionResult(outcome, publication))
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
