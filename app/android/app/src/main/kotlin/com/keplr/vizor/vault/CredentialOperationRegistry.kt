package com.keplr.vizor.vault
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
/** General exclusive participant sharing the single Rust credential registry slot (S6c, S6d). */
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
    private val setupCredentialEffects: SetupCredentialEffects? = null,
    private val setupCredentialBackend: CredentialChildBackend = RustCredentialChildBackend { it },
) : CredentialOperationEndpoint {
    private var native: NativeCredentialOperation? = null
    private var slot: CredentialRegistrySlot? = null
    private var setup: SetupCredentialChild? = null
    private var receipt: CredentialOperationStep.Done? = null
    // Settings receipts contain only status or failure fields, never a prompt or token.
    private val settingsReceipts = linkedMapOf<String, CredentialOperationStep>()
    private var detached = false
    val hasPrivateWork: Boolean
        get() = native?.hasPrivateWork == true || slot?.hasPrivateWork == true || setup?.hasPrivateWork == true
    // Keep the slot exclusive until the purpose reply has been delivered.
    fun ownsUnlockInspection(owner: NativeCredentialOperation): Boolean =
        !detached && native === owner && owner.awaitingUnlockInspection &&
            slot?.hasPrivateWork != true && setup?.hasPrivateWork != true

    private fun checkAdmission() {
        if (detached) throw VaultFailure(VaultFailureCode.INACTIVE)
        if (hasPrivateWork) throw VaultFailure(VaultFailureCode.BUSY)
    }
    private fun closeSettledOwners() {
        native?.close(); native = null
        slot?.close(); slot = null
        setup?.close(); setup = null
        receipt = null
    }
    /** Rust owns the credential flow; exactly one Rust operation may be live. */
    fun admitNative(operation: String, initialReply: (CredentialOperationStep) -> Unit,
        current: () -> Boolean, cancelParent: () -> Unit,
        sharedWork: PrivateWorkRegistration? = null): NativeCredentialOperation {
        checkAdmission()
        require(CredentialOperationProtocol.operation(operation))
        closeSettledOwners()
        val effects = nativeEffects ?: throw VaultFailure(VaultFailureCode.INACTIVE)
        lateinit var owner: NativeCredentialOperation
        owner = NativeCredentialOperation(workEffects, operation, initialReply,
            current = { !detached && native === owner && current() }, safe = safe,
            protect = protect, revoked = revoked, cancelParent = cancelParent,
            settled = { if (detached && native === it) { it.close(); native = null } },
            effects = effects, backend = nativeBackend, sharedWork = sharedWork)
        native = owner
        return owner
    }
    /** Rust-owned setup credential child. No Kotlin token, retry, deadline or outcome lives here. */
    fun admitSetup(operation: String, initialReply: (CredentialOperationStep) -> Unit,
        current: () -> Boolean, cancelParent: () -> Unit): SetupCredentialChild {
        checkAdmission()
        require(CredentialOperationProtocol.operation(operation))
        closeSettledOwners()
        val effects = setupCredentialEffects ?: throw VaultFailure(VaultFailureCode.INACTIVE)
        lateinit var owner: SetupCredentialChild
        owner = SetupCredentialChild(workEffects, operation, initialReply,
            current = { !detached && setup === owner && current() }, safe = safe,
            protect = protect, revoked = revoked, cancelParent = cancelParent,
            settled = { if (detached && setup === it) { it.close(); setup = null } },
            effects = effects, backend = setupCredentialBackend)
        setup = owner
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
        checkAdmission()
        closeSettledOwners()
        val effects = nativeEffects ?: throw VaultFailure(VaultFailureCode.INACTIVE)
        lateinit var owner: T
        owner = create(
            workEffects,
            effects,
            { !detached && slot === owner },
            { if (slot === it) slot = null },
        )
        owner.slotOperation?.let(settingsReceipts::remove)
        slot = owner
        return owner
    }
    fun settingsFinished(step: CredentialOperationStep, revokeReason: String?) {
        if (detached || slot?.slotOperation != step.operation) return
        require(step !is CredentialOperationStep.Need)
        settingsReceipts[step.operation] = step
        if (settingsReceipts.size > 8) settingsReceipts.remove(settingsReceipts.keys.first())
        // A synchronous revoke from the event handler must already see the receipt.
        if (revokeReason != null) revoked(step.operation, revokeReason)
    }
    /** Retain only a terminal transport receipt for a purpose that never requested input. */
    fun completed(operation: String, initialReply: (CredentialOperationStep) -> Unit,
        outcome: String, selectionSession: String?, value: Map<String, Any?>?) {
        require(CredentialOperationProtocol.operation(operation))
        val result = ownedCredentialDone(operation, outcome, selectionSession, false, value)
        try {
            if (detached) initialReply(CredentialOperationStep.Failed(operation, CredentialOperationFailure.STALE_OPERATION))
            else {
                receipt = result.step as CredentialOperationStep.Done
                initialReply(result.step)
            }
        } catch (error: Exception) {
            CredentialOperationProtocol.erase(result.owned)
            throw error
        }
    }
    override fun receive(command: CredentialOperationCommand, completed: (CredentialOperationReply) -> Unit) {
        when (command) {
            CredentialOperationCommand.PrivacyAttach -> attachPrivacy(completed)
            is CredentialOperationCommand.PrivacyReady -> completed(readyPrivacy(command.tuple))
            is CredentialOperationCommand.RetryBiometric -> {
                val owner = native?.takeIf { it.operation == command.operation }
                val settings = (slot as? NativeSettingsOperation)?.takeIf { it.operationId == command.operation }
                val reply = { step: CredentialOperationStep -> completed(CredentialOperationReply.Step(step)) }
                try {
                    when {
                        detached -> completed(stale(command.operation))
                        owner != null -> owner.retryBiometric(command.token, reply)
                        settings != null -> settings.retryBiometric(command.token, reply)
                        else -> completed(stale(command.operation))
                    }
                } finally { command.token.fill(0) }
            }
            is CredentialOperationCommand.Submit -> {
                val modern = native?.takeIf { it.operation == command.operation }
                val extra = slot?.takeIf { it.slotOperation == command.operation }
                val child = setup?.takeIf { it.operation == command.operation }
                when {
                    detached -> {
                        command.token.fill(0); command.primary.fill(0); command.confirmation?.fill(0)
                        completed(stale(command.operation))
                    }
                    modern != null -> modern.submit(command) { completed(CredentialOperationReply.Step(it)) }
                    extra != null -> extra.submit(command) { completed(CredentialOperationReply.Step(it)) }
                    child != null -> child.submit(command) { completed(CredentialOperationReply.Step(it)) }
                    else -> {
                        command.token.fill(0); command.primary.fill(0); command.confirmation?.fill(0)
                        completed(stale(command.operation))
                    }
                }
            }
            is CredentialOperationCommand.Revoke -> {
                val modern = native?.takeIf { it.operation == command.operation }
                val extra = slot?.takeIf { it.slotOperation == command.operation }
                val child = setup?.takeIf { it.operation == command.operation }
                val settings = settingsReceipts[command.operation]
                when {
                    detached -> completed(stale(command.operation))
                    command.changeBack -> if (modern is NativeCredentialOperation) {
                        modern.changeBack { completed(CredentialOperationReply.Step(it)) }
                    } else completed(stale(command.operation))
                    modern != null -> modern.revoke { completed(CredentialOperationReply.Step(it)) }
                    child != null -> child.revoke { completed(CredentialOperationReply.Step(it)) }
                    receipt?.operation == command.operation -> completed(CredentialOperationReply.Step(checkNotNull(receipt)))
                    settings != null -> completed(CredentialOperationReply.Step(settings))
                    extra != null -> extra.revoke { completed(CredentialOperationReply.Step(it)) }
                    else -> completed(stale(command.operation))
                }
            }
        }
    }
    fun retire(reason: String) {
        native?.takeIf { it.hasPrivateWork }?.retire(reason)
        slot?.takeIf { it.hasPrivateWork }?.retire(reason)
        setup?.takeIf { it.hasPrivateWork }?.retire(reason)
    }
    fun resume() {
        if (detached) return
        native?.resume()
        slot?.resume()
        setup?.resume()
    }
    fun nativeChanged() {
        if (detached) return
        native?.nativeChanged()
        setup?.nativeChanged()
    }
    fun slotChanged(owner: Int) {
        if (detached) return
        val active = slot
        when (owner) {
            DirtyOwner.SETTINGS -> (active as? NativeSettingsOperation)?.nativeChanged()
            DirtyOwner.PRESENTATION -> (active as? NativePresentationWriteOperation)?.nativeChanged()
        }
    }
    override fun engineDetached() {
        if (detached) return
        detached = true
        settingsReceipts.clear()
        receipt?.let { CredentialOperationProtocol.erase(it.fields()["result"]) }
        receipt = null
        native?.let { owner ->
            if (owner.hasPrivateWork) owner.retire("detached")
            else { owner.close(); native = null }
        }
        slot?.let { owner ->
            if (owner.hasPrivateWork) owner.retire("detached")
            else { owner.close(); slot = null }
        }
        setup?.let { owner ->
            if (owner.hasPrivateWork) owner.retire("detached")
            else { owner.close(); setup = null }
        }
    }
    override fun transportFailed() = engineDetached()
    private fun stale(operation: String) = CredentialOperationReply.Step(
        CredentialOperationStep.Failed(operation, CredentialOperationFailure.STALE_OPERATION))
}
