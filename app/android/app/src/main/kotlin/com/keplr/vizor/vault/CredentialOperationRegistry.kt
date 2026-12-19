package com.keplr.vizor.vault

/** General exclusive participant sharing the S6a registry slot (S6c, S6d). */
internal interface CredentialRegistrySlot {
    val slotOperation: String? get() = null
    val hasPrivateWork: Boolean
    fun retire(reason: String)
    fun resume()
    fun nativeChanged()
    fun close()
    fun submit(command: CredentialOperationCommand.Submit, reply: (CredentialOperationStep) -> Unit) = Unit
    fun revoke(reply: (CredentialOperationStep) -> Unit) = Unit
}

/** One engine's admitted operation and latest terminal receipt, with no route or renderer. */
internal class CredentialOperationRegistry(
    private val workEffects: PrivateWorkEffects,
    private val safe: () -> Boolean,
    private val protect: () -> Unit,
    private val revoked: (String, String) -> Unit,
    private val attachPrivacy: ((CredentialOperationReply) -> Unit) -> Unit,
    private val readyPrivacy: (AppPrivacyTuple) -> CredentialOperationReply,
    private val nativeEffects: NativeCredentialEffects? = null,
    private val nativeBackend: NativeCredentialBackend = RustCredentialNative,
) : CredentialOperationEndpoint {
    private var active: CredentialOperationOwner? = null
    private var native: NativeCredentialOperation? = null
    private var slot: CredentialRegistrySlot? = null
    private var detached = false

    val hasPrivateWork: Boolean
        get() = active?.hasPrivateWork == true || native?.hasPrivateWork == true ||
            slot?.hasPrivateWork == true

    /** Legacy Kotlin owner for passcode change (S6b) and S6c callers only. */
    fun admit(operation: String, initialReply: (CredentialOperationStep) -> Unit,
        current: () -> Boolean, cancelParent: () -> Unit): CredentialOperationOwner {
        return create(operation, initialReply, current, cancelParent, workEffects)
    }

    /** Rust owns the S6a flow; exactly one legacy or Rust operation may be live. */
    fun admitNative(operation: String, initialReply: (CredentialOperationStep) -> Unit,
        current: () -> Boolean, cancelParent: () -> Unit): NativeCredentialOperation {
        if (detached) throw VaultFailure(VaultFailureCode.INACTIVE)
        if (hasPrivateWork) throw VaultFailure(VaultFailureCode.BUSY)
        require(CredentialOperationProtocol.operation(operation))
        active?.close(); active = null
        native?.close(); native = null
        slot?.close(); slot = null
        val effects = nativeEffects ?: throw VaultFailure(VaultFailureCode.INACTIVE)
        lateinit var owner: NativeCredentialOperation
        owner = NativeCredentialOperation(workEffects, operation, initialReply,
            current = { !detached && native === owner && current() }, safe = safe,
            protect = protect, revoked = revoked, cancelParent = cancelParent,
            settled = { if (detached && native === it) { it.close(); native = null } },
            effects = effects, backend = nativeBackend)
        native = owner
        return owner
    }

    /** Admits a general Rust-owned operation sharing the single exclusive slot. */
    fun <T : CredentialRegistrySlot> admitSlot(
        create: (
            workEffects: PrivateWorkEffects,
            effects: NativeCredentialEffects,
            current: () -> Boolean,
            settled: (T) -> Unit,
        ) -> T,
    ): T {
        if (detached) throw VaultFailure(VaultFailureCode.INACTIVE)
        if (hasPrivateWork) throw VaultFailure(VaultFailureCode.BUSY)
        active?.close(); active = null
        native?.close(); native = null
        slot?.close(); slot = null
        val effects = nativeEffects ?: throw VaultFailure(VaultFailureCode.INACTIVE)
        lateinit var owner: T
        owner = create(
            workEffects,
            effects,
            { !detached && slot === owner },
            { if (slot === it) slot = null },
        )
        slot = owner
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
        active?.close(); active = null
        native?.close(); native = null
        slot?.close(); slot = null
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
                val legacy = active?.takeIf { it.operation == command.operation }
                val modern = native?.takeIf { it.operation == command.operation }
                val extra = slot?.takeIf { it.slotOperation == command.operation }
                when {
                    detached -> {
                        command.token.fill(0); command.primary.fill(0); command.confirmation?.fill(0)
                        completed(stale(command.operation))
                    }
                    legacy != null -> legacy.submit(command) { completed(CredentialOperationReply.Step(it)) }
                    modern != null -> modern.submit(command) { completed(CredentialOperationReply.Step(it)) }
                    extra != null -> extra.submit(command) { completed(CredentialOperationReply.Step(it)) }
                    else -> {
                        command.token.fill(0); command.primary.fill(0); command.confirmation?.fill(0)
                        completed(stale(command.operation))
                    }
                }
            }
            is CredentialOperationCommand.Revoke -> {
                val legacy = active?.takeIf { it.operation == command.operation }
                val modern = native?.takeIf { it.operation == command.operation }
                val extra = slot?.takeIf { it.slotOperation == command.operation }
                when {
                    detached -> completed(stale(command.operation))
                    legacy != null -> legacy.revoke { completed(CredentialOperationReply.Step(it)) }
                    modern != null -> modern.revoke { completed(CredentialOperationReply.Step(it)) }
                    extra != null -> extra.revoke { completed(CredentialOperationReply.Step(it)) }
                    else -> completed(stale(command.operation))
                }
            }
        }
    }

    fun retire(reason: String) {
        active?.takeIf { it.hasPrivateWork }?.retire(reason)
        native?.takeIf { it.hasPrivateWork }?.retire(reason)
        slot?.takeIf { it.hasPrivateWork }?.retire(reason)
    }
    fun resume() {
        if (detached) return
        active?.resume()
        native?.resume()
        slot?.resume()
    }
    fun nativeChanged() {
        if (detached) return
        native?.nativeChanged()
        slot?.nativeChanged()
    }

    override fun engineDetached() {
        if (detached) return
        detached = true
        active?.let { owner ->
            if (owner.hasPrivateWork) owner.retire("detached")
            else { owner.close(); active = null }
        }
        native?.let { owner ->
            if (owner.hasPrivateWork) owner.retire("detached")
            else { owner.close(); native = null }
        }
        slot?.let { owner ->
            if (owner.hasPrivateWork) owner.retire("detached")
            else { owner.close(); slot = null }
        }
    }

    override fun transportFailed() = engineDetached()

    private fun stale(operation: String) = CredentialOperationReply.Step(
        CredentialOperationStep.Failed(operation, CredentialOperationFailure.STALE_OPERATION))
}
