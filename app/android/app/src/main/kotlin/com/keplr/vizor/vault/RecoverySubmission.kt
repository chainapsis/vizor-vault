package com.keplr.vizor.vault

/// Records accepted custody ownership before delivering a synchronous rejection
/// callback. Closing a rejected recovery cannot cancel another vault operation.
internal class AndroidRecoverySubmission(
    private val session: AndroidRecoverySession,
    private val profile: AndroidVaultProfile,
    private val coordinator: AndroidVaultCoordinator,
    private val retryHandler: (VaultFailureCode, () -> Boolean) -> Unit,
) {
    private var ownsCustody = false
    val hasAcceptedWork get() = ownsCustody
    var wasAccepted = false
        private set
    private var closing = false
    private var closed: Result<Unit>? = null
    private val closeWaiters = mutableListOf<(Result<Unit>) -> Unit>()
    private var delivered = false
    // A committed result may arrive while cancellation joins queued cleanup.
    // Keep the actual outcome even when its ordinary UI callback is revoked.
    var terminalOutcome: Result<Unit>? = null
        private set

    fun submit(
        passcode: ByteArray,
        authorization: ByteArray? = null,
        setupBiometric: AndroidVaultBiometrics.PendingEnrollment? = null,
        completion: (Result<Unit>) -> Unit,
    ) {
        if (closing || delivered || ownsCustody) throw VaultFailure(VaultFailureCode.CANCELLED)
        var admissionKnown = false
        var early: Result<ByteArray?>? = null
        fun deliver(result: Result<ByteArray?>) {
            result.getOrNull()?.fill(0)
            if (terminalOutcome == null) terminalOutcome = result.map { Unit }
            if (closing || delivered) return
            delivered = true
            ownsCustody = false
            completion(result.fold({ Result.success(Unit) }, { Result.failure(it) }))
        }
        fun callback(result: Result<ByteArray?>) {
            if (admissionKnown) deliver(result) else early = result
        }
        val retry: (VaultFailureCode, () -> Boolean) -> Unit = { code, action ->
            if (!closing && !delivered) retryHandler(code) {
                if (closing || delivered || !ownsCustody) false else action()
            }
        }
        val accepted = try {
            session.commit({ token, answers ->
                coordinator.createConfirmedDraft(profile, passcode, token, answers, checkNotNull(session.workDeadline),
                    retry, authorization, setupBiometric, ::callback)
            }, { token ->
                coordinator.completeRestoredDraft(
                    profile, passcode, token, checkNotNull(session.workDeadline), retry, authorization,
                    setupBiometric, ::callback,
                )
            })
        } catch (failure: Exception) {
            try { setupBiometric?.close() }
            catch (_: Exception) {
                AndroidVaultStorageGate.process.block()
                throw VaultFailure(VaultFailureCode.STORAGE)
            }
            throw failure
        }
        ownsCustody = accepted
        // An accepted operation can complete before submit returns. Receipt
        // eligibility must survive that early delivery and later cleanup.
        wasAccepted = accepted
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
