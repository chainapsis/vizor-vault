package com.chainapsis.seal

/// Records accepted custody ownership before delivering a synchronous rejection
/// callback. Closing a rejected recovery cannot cancel another vault operation.
internal class AndroidRecoverySubmission(
    private val session: AndroidRecoverySession,
    private val profile: AndroidVaultProfile,
    private val coordinator: AndroidVaultCoordinator,
) {
    private var ownsCustody = false
    private var closing = false
    private var closed: Result<Unit>? = null
    private val closeWaiters = mutableListOf<(Result<Unit>) -> Unit>()
    private var delivered = false

    fun submit(completion: (Result<Unit>) -> Unit) {
        if (closing || delivered || ownsCustody) throw VaultFailure(VaultFailureCode.CANCELLED)
        var admissionKnown = false
        var early: Result<ByteArray?>? = null
        fun deliver(result: Result<ByteArray?>) {
            result.getOrNull()?.fill(0)
            if (closing || delivered) return
            delivered = true
            ownsCustody = false
            completion(result.fold({ Result.success(Unit) }, { Result.failure(it) }))
        }
        fun callback(result: Result<ByteArray?>) {
            if (admissionKnown) deliver(result) else early = result
        }
        val accepted = session.commit({ token, answers ->
            coordinator.createConfirmedDraft(profile, token, answers, checkNotNull(session.workDeadline), ::callback)
        }, { token ->
            coordinator.completeRestoredDraft(profile, token, checkNotNull(session.workDeadline), ::callback)
        })
        ownsCustody = accepted
        admissionKnown = true
        early?.let(::deliver)
    }

    fun cancel(completion: (Result<Unit>) -> Unit) {
        closed?.let { completion(it); return }
        closeWaiters.add(completion)
        if (closing) return
        closing = true
        if (ownsCustody) {
            ownsCustody = false
            coordinator.cancel(::finishClose)
        } else finishClose(Result.success(Unit))
    }

    private fun finishClose(cleanup: Result<Unit>) {
        val erased = runCatching { session.close() }
        val result = if (cleanup.isSuccess && erased.isSuccess) Result.success(Unit)
            else Result.failure(VaultFailure(VaultFailureCode.STORAGE))
        closed = result
        val callbacks = closeWaiters.toList()
        closeWaiters.clear()
        callbacks.forEach { it(result) }
    }
}
