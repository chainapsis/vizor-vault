package com.keplr.vizor.vault

/** One engine's admitted operation and latest terminal receipt, with no route or renderer. */
internal class CredentialOperationRegistry(
    private val workEffects: PrivateWorkEffects,
    private val safe: () -> Boolean,
    private val protect: () -> Unit,
    private val revoked: (String, String) -> Unit,
    private val attachPrivacy: ((CredentialOperationReply) -> Unit) -> Unit,
    private val readyPrivacy: (AppPrivacyTuple) -> CredentialOperationReply,
    private val setupCredentialEffects: SetupCredentialEffects? = null,
    private val setupCredentialBackend: CredentialChildBackend = RustCredentialChildBackend { it },
) : CredentialOperationEndpoint {
    private var active: CredentialOperationSession? = null
    private var detached = false

    val hasPrivateWork: Boolean get() = active?.hasPrivateWork == true

    fun admit(operation: String, initialReply: (CredentialOperationStep) -> Unit,
        current: () -> Boolean, cancelParent: () -> Unit): CredentialOperationOwner {
        return create(operation, initialReply, current, cancelParent, workEffects)
    }

    /** Rust-owned setup credential child. No Kotlin token, retry, deadline or outcome lives here. */
    fun admitSetup(operation: String, initialReply: (CredentialOperationStep) -> Unit,
        current: () -> Boolean, cancelParent: () -> Unit): SetupCredentialChild {
        if (detached) throw VaultFailure(VaultFailureCode.INACTIVE)
        if (hasPrivateWork) throw VaultFailure(VaultFailureCode.BUSY)
        require(CredentialOperationProtocol.operation(operation))
        active?.close(); active = null
        val effects = setupCredentialEffects ?: throw VaultFailure(VaultFailureCode.INACTIVE)
        lateinit var owner: SetupCredentialChild
        owner = SetupCredentialChild(workEffects, operation, initialReply,
            current = { !detached && active === owner && current() }, safe = safe,
            protect = protect, revoked = revoked, cancelParent = cancelParent,
            settled = { if (detached && active === it) { it.close(); active = null } },
            effects = effects, backend = setupCredentialBackend)
        active = owner
        return owner
    }

    /** Retain only a terminal transport receipt for a purpose that never requested input. */
    fun completed(operation: String, initialReply: (CredentialOperationStep) -> Unit,
        outcome: String, selectionSession: String?, value: Map<String, Any?>?) {
        val owner = create(operation, initialReply, { false }, {}, null)
        owner.completed(outcome, selectionSession, value = value)
    }

    private fun create(operation: String, initialReply: (CredentialOperationStep) -> Unit,
        current: () -> Boolean, cancelParent: () -> Unit, work: PrivateWorkEffects?): CredentialOperationOwner {
        if (detached) throw VaultFailure(VaultFailureCode.INACTIVE)
        if (hasPrivateWork) throw VaultFailure(VaultFailureCode.BUSY)
        require(CredentialOperationProtocol.operation(operation))
        active?.close()
        active = null
        lateinit var owner: CredentialOperationOwner
        owner = CredentialOperationOwner(work, operation, initialReply,
            current = { !detached && active === owner && current() }, safe = safe,
            protect = protect, revoked = revoked, cancelParent = cancelParent,
            settled = { if (detached && active === it) { it.close(); active = null } })
        active = owner
        return owner
    }

    override fun receive(command: CredentialOperationCommand, completed: (CredentialOperationReply) -> Unit) {
        when (command) {
            CredentialOperationCommand.PrivacyAttach -> attachPrivacy(completed)
            is CredentialOperationCommand.PrivacyReady -> completed(readyPrivacy(command.tuple))
            is CredentialOperationCommand.Submit -> {
                val owner = active?.takeIf { it.operation == command.operation }
                if (owner == null || detached) {
                    command.token.fill(0); command.primary.fill(0); command.confirmation?.fill(0)
                    completed(stale(command.operation))
                } else owner.submit(command) { completed(CredentialOperationReply.Step(it)) }
            }
            is CredentialOperationCommand.Revoke -> {
                val owner = active?.takeIf { it.operation == command.operation }
                if (owner == null || detached) completed(stale(command.operation))
                else owner.revoke { completed(CredentialOperationReply.Step(it)) }
            }
        }
    }

    fun retire(reason: String) {
        active?.takeIf { it.hasPrivateWork }?.retire(reason)
    }
    fun resume() {
        if (!detached) active?.resume()
    }
    fun nativeChanged() {
        if (detached) return
        (active as? SetupCredentialChild)?.nativeChanged()
    }

    override fun engineDetached() {
        if (detached) return
        detached = true
        val owner = active ?: return
        if (owner.hasPrivateWork) owner.retire("detached")
        else { owner.close(); active = null }
    }

    override fun transportFailed() = engineDetached()

    private fun stale(operation: String) = CredentialOperationReply.Step(
        CredentialOperationStep.Failed(operation, CredentialOperationFailure.STALE_OPERATION))
}
