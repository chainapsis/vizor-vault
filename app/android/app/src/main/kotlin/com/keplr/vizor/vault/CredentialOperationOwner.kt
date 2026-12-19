package com.keplr.vizor.vault


import java.util.concurrent.atomic.AtomicBoolean

/** One admitted secret-channel purpose. The transport owns no decision of its own. */
internal interface CredentialOperationSession : AutoCloseable {
    val operation: String
    val hasPrivateWork: Boolean
    val completedSuccessfully: Boolean
    fun submit(command: CredentialOperationCommand.Submit, reply: (CredentialOperationStep) -> Unit)
    fun revoke(reply: (CredentialOperationStep) -> Unit)
    fun retire(reason: String, interruptCredential: Boolean = true)
    fun resume()
    fun completed(outcome: String, selectionSession: String? = null,
        biometricEnrollmentRetired: Boolean = false, value: Map<String, Any?>? = null)
    fun settledFailure(code: CredentialOperationFailure)
}

/** Main-thread admitted native purpose. Its terminal receipt survives a late revoke observer. */
internal class CredentialOperationOwner(
    workEffects: PrivateWorkEffects?,
    override val operation: String,
    initialReply: (CredentialOperationStep) -> Unit,
    private val current: () -> Boolean,
    private val safe: () -> Boolean,
    private val protect: () -> Unit,
    private val revoked: (String, String) -> Unit,
    private val cancelParent: () -> Unit,
    private val settled: (CredentialOperationOwner) -> Unit = {},
) : CredentialOperationSession {
    private var pending: ((CredentialOperationStep) -> Unit)? = initialReply
    private var cancellationReply: ((CredentialOperationStep) -> Unit)? = null
    private var credential: CredentialSecurityOwner? = null
    private var terminal: CredentialOperationStep? = null
    private var ownedValue: Map<String, Any?>? = null
    // Only explicit Back competes with the final Rust call. Native retirement
    // still interrupts a running finish and never relies on this fence.
    private val roundFinishClaimed = AtomicBoolean(false)
    private var retiring = false
    private var disposed = false
    private var completedFact = false
    private var enrollmentRetired = false
    private var nativeRevocationReason: String? = null

    init { require(CredentialOperationProtocol.operation(operation)) }
    // A completion-only receipt has no admitted input or pending native work.
    // It must not acquire a new registration after the purpose already settled.
    private val work = workEffects?.let { effects -> effects.begin(PrivateWorkCode.CREDENTIAL) { reason ->
        retire(when (reason) {
            PrivateWorkRetirement.LOCK -> "lock"
            PrivateWorkRetirement.BACKGROUND, PrivateWorkRetirement.INACTIVE -> "background"
            else -> "selectionReplaced"
        })
    } ?: throw VaultFailure(VaultFailureCode.BUSY) }

    override val hasPrivateWork: Boolean get() = terminal == null && !disposed
    /** Nonsecret native settlement fact; disposing transport bytes cannot rewrite the parent history. */
    override val completedSuccessfully: Boolean get() = completedFact
    private val cleanupConfirmed: Boolean get() = terminal != null &&
        (terminal as? CredentialOperationStep.Failed)?.code != CredentialOperationFailure.CLEANUP_UNCERTAIN &&
        ownedValue?.get("code") != "vault_storage" &&
        (ownedValue?.get("result") as? Map<*, *>)?.get("code") != "storage"
    val approvalExpired: Boolean get() = nativeRevocationReason == "expired"
    val isExplicitRevoke: Boolean get() = retiring && nativeRevocationReason == null

    /** Call only with a request captured from this exact admitted parent, never a current route. */
    fun credential(request: CredentialSecurityRequest): CredentialSecurityOwner {
        check(work != null) { "A settled receipt cannot admit credential input" }
        if (disposed || retiring || terminal != null || !current()) throw VaultFailure(VaultFailureCode.EXPIRED)
        check(request.operation == operation && credential?.hasPrivateWork != true)
        val bound = CredentialSecurityRequest(operation, request.purpose, request.method,
            current = { !disposed && terminal == null && current() && request.current() },
            deadline = request.deadline, attempt = request.attempt, cancel = request.cancel,
            currentAccepted = request.currentAccepted, rewound = request.rewound,
            completed = request.completed)
        return CredentialSecurityOwner(bound, safe, ::challenge,
            protectRevocation = { failure ->
                if (failure.code == VaultFailureCode.EXPIRED || !current())
                    retire(reason(failure), interruptCredential = false)
            })
            .also { credential = it; it.start() }
    }

    private fun challenge(step: CredentialOperationStep.Need) {
        if (disposed || terminal != null || retiring) return
        val reply = pending
        if (reply == null) {
            // Issuance without a registered observer cannot create an orphan capability.
            retire("detached")
            return
        }
        pending = null
        reply(step)
    }

    override fun submit(command: CredentialOperationCommand.Submit, reply: (CredentialOperationStep) -> Unit) {
        try {
            if (disposed || command.operation != operation || retiring || terminal != null || !current()) {
                reply(failed(CredentialOperationFailure.STALE_OPERATION)); return
            }
            if (pending != null) { reply(failed(CredentialOperationFailure.BUSY)); return }
            val owner = credential
            if (owner == null) { reply(failed(CredentialOperationFailure.STALE_OPERATION)); return }
            pending = reply
            val refusal = owner.submit(command)
            if (refusal != null) {
                if (pending === reply) pending = null
                reply(failed(refusal))
            }
        } finally {
            command.token.fill(0); command.primary.fill(0); command.confirmation?.fill(0)
        }
    }

    /** Called on the signing worker immediately before entering Rust. */
    fun beginRoundFinish() {
        if (!roundFinishClaimed.compareAndSet(false, true)) throw VaultFailure(VaultFailureCode.CANCELLED)
    }

    /** Ordinary Back is not an OS privacy transition. The parent supplies the exact rewind receipt. */
    override fun revoke(reply: (CredentialOperationStep) -> Unit) {
        terminal?.let { reply(it); return }
        if (disposed) { reply(failed(CredentialOperationFailure.STALE_OPERATION)); return }
        if (cancellationReply != null) { reply(failed(CredentialOperationFailure.BUSY)); return }
        cancellationReply = reply
        if (retiring) return
        if (credential?.rewindCandidate() == true) return
        // Once finish has entered Rust, both observers await its real receipt.
        if (!roundFinishClaimed.compareAndSet(false, true)) return
        retiring = true
        val child = credential
        if (child?.hasPrivateWork == true) child.close() else cancelParent()
    }

    /** Native protection precedes notification and actual cancellation/drain. */
    override fun retire(reason: String, interruptCredential: Boolean) {
        require(reason in CredentialOperationProtocol.revocationReasons)
        if (disposed || terminal != null || retiring) return
        nativeRevocationReason = reason
        retiring = true
        try { protect() } finally {
            try { revoked(operation, reason) } finally {
                if (interruptCredential) {
                    val child = credential
                    if (child?.hasPrivateWork == true) child.interrupt(VaultFailure(
                        if (reason == "expired") VaultFailureCode.EXPIRED else VaultFailureCode.CANCELLED))
                    else cancelParent()
                }
            }
        }
    }

    override fun resume() { if (!disposed && !retiring && terminal == null) credential?.resume() }

    fun recordBiometricEnrollmentRetired() {
        if (!disposed && terminal == null) enrollmentRetired = true
    }

    /** Invoke only after the purpose's real native completion/cleanup callback. */
    override fun completed(outcome: String, selectionSession: String?,
        biometricEnrollmentRetired: Boolean, value: Map<String, Any?>?) {
        if (disposed || terminal != null) return
        val owned = value?.let(::copyValue)
        val result = try {
            CredentialOperationStep.Done(operation, outcome, selectionSession,
                biometricEnrollmentRetired || outcome == "completed" && enrollmentRetired, owned)
        } catch (error: Exception) {
            CredentialOperationProtocol.erase(owned)
            throw error
        }
        ownedValue = owned
        completedFact = outcome == "completed"
        finish(result)
    }

    fun failed(code: CredentialOperationFailure) = CredentialOperationStep.Failed(operation, code)

    /** A failed terminal is also published only after the admitted purpose has settled. */
    override fun settledFailure(code: CredentialOperationFailure) {
        if (!disposed && terminal == null) finish(failed(code))
    }

    private fun finish(result: CredentialOperationStep) {
        terminal = result
        // End only at the purpose's exact native cleanup callback, before any
        // result or replacement operation can escape a failed registry receipt.
        if (work?.end(confirmed = cleanupConfirmed) == false) {
            CredentialOperationProtocol.erase(ownedValue)
            ownedValue = null
            terminal = failed(CredentialOperationFailure.CLEANUP_UNCERTAIN)
        }
        val delivered = checkNotNull(terminal)
        val observers = listOfNotNull(pending, cancellationReply)
        pending = null; cancellationReply = null
        // Clear observers first: reentrant/late subscriptions see the same settled receipt.
        observers.forEach { observer -> runCatching { observer(delivered) } }
        settled(this)
    }

    /** Only the engine's bounded receipt retention calls this after native settlement. */
    override fun close() {
        check(terminal != null) { "Native purpose has not settled" }
        disposed = true
        CredentialOperationProtocol.erase(ownedValue)
        ownedValue = null; terminal = null; credential = null
        pending = null; cancellationReply = null
    }

    private fun reason(failure: VaultFailure): String =
        if (failure.code == VaultFailureCode.EXPIRED) "expired" else "selectionReplaced"

    private fun copyValue(value: Map<String, Any?>): Map<String, Any?> = value.mapValues { (_, item) -> copyItem(item) }
    private fun copyItem(item: Any?): Any? = when (item) {
        is ByteArray -> item.copyOf()
        is Map<*, *> -> item.entries.associate { (key, value) -> checkNotNull(key as? String) to copyItem(value) }
        is List<*> -> item.map(::copyItem)
        else -> item
    }
}
