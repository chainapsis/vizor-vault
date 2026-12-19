package com.keplr.vizor.vault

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
    private var settings: NativeSettingsOperation? = null
    private var presentationWrite: NativePresentationWriteOperation? = null
    private var detached = false

    val hasPrivateWork: Boolean
        get() = active?.hasPrivateWork == true || native?.hasPrivateWork == true ||
            settings?.hasPrivateWork == true || presentationWrite?.hasPrivateWork == true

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

    /** Rust owns biometric/signing settings; shares the single exclusive registry slot. */
    fun admitSettings(
        operationId: String,
        initialReply: (CredentialOperationStep) -> Unit,
        current: () -> Boolean,
        cancelParent: () -> Unit,
        settingsEffects: NativeSettingsEffects,
        onTerminal: (Int) -> Unit,
        settingsBackend: NativeSettingsBackend = RustSettingsNative,
    ): NativeSettingsOperation {
        if (detached) throw VaultFailure(VaultFailureCode.INACTIVE)
        if (hasPrivateWork) throw VaultFailure(VaultFailureCode.BUSY)
        require(CredentialOperationProtocol.operation(operationId))
        val effects = nativeEffects ?: throw VaultFailure(VaultFailureCode.INACTIVE)
        lateinit var owner: NativeSettingsOperation
        owner = NativeSettingsOperation(
            workEffects, operationId, initialReply,
            current = { !detached && settings === owner && current() }, safe = safe,
            protect = protect, revoked = revoked, cancelParent = cancelParent,
            settled = { if (settings === it) settings = null },
            effects = effects, settingsEffects = settingsEffects,
            backend = settingsBackend, onTerminal = onTerminal,
        )
        settings = owner
        return owner
    }

    /** Rust owns presentation writes; shares the single exclusive registry slot. */
    fun admitPresentationWrite(
        onTerminal: (Int) -> Unit,
        writeBackend: NativePresentationWriteBackend = RustPresentationWriteNative,
    ): NativePresentationWriteOperation {
        if (detached) throw VaultFailure(VaultFailureCode.INACTIVE)
        if (hasPrivateWork) throw VaultFailure(VaultFailureCode.BUSY)
        val effects = nativeEffects ?: throw VaultFailure(VaultFailureCode.INACTIVE)
        lateinit var owner: NativePresentationWriteOperation
        owner = NativePresentationWriteOperation(
            workEffects = workEffects,
            effects = effects,
            backend = writeBackend,
            onTerminal = { outcome ->
                if (presentationWrite === owner) presentationWrite = null
                onTerminal(outcome)
            },
        )
        presentationWrite = owner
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
        native?.close()
        native = null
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
                val settingsOp = settings?.takeIf { it.operationId == command.operation }
                when {
                    detached -> {
                        command.token.fill(0); command.primary.fill(0); command.confirmation?.fill(0)
                        completed(stale(command.operation))
                    }
                    legacy != null -> legacy.submit(command) { completed(CredentialOperationReply.Step(it)) }
                    modern != null -> modern.submit(command) { completed(CredentialOperationReply.Step(it)) }
                    settingsOp != null -> settingsOp.submit(command) { completed(CredentialOperationReply.Step(it)) }
                    else -> {
                        command.token.fill(0); command.primary.fill(0); command.confirmation?.fill(0)
                        completed(stale(command.operation))
                    }
                }
            }
            is CredentialOperationCommand.Revoke -> {
                val legacy = active?.takeIf { it.operation == command.operation }
                val modern = native?.takeIf { it.operation == command.operation }
                val settingsOp = settings?.takeIf { it.operationId == command.operation }
                when {
                    detached -> completed(stale(command.operation))
                    legacy != null -> legacy.revoke { completed(CredentialOperationReply.Step(it)) }
                    modern != null -> modern.revoke { completed(CredentialOperationReply.Step(it)) }
                    settingsOp != null -> settingsOp.revoke { completed(CredentialOperationReply.Step(it)) }
                    else -> completed(stale(command.operation))
                }
            }
        }
    }

    fun retire(reason: String) {
        active?.takeIf { it.hasPrivateWork }?.retire(reason)
        native?.takeIf { it.hasPrivateWork }?.retire(reason)
        settings?.takeIf { it.hasPrivateWork }?.retire(reason)
        presentationWrite?.takeIf { it.hasPrivateWork }?.retire(reason)
    }
    fun resume() {
        if (detached) return
        active?.resume()
        native?.resume()
        settings?.resume()
        presentationWrite?.resume()
    }
    fun nativeChanged() {
        if (detached) return
        native?.nativeChanged()
        settings?.nativeChanged()
        presentationWrite?.nativeChanged()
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
        settings?.let { owner ->
            if (owner.hasPrivateWork) owner.retire("detached")
            else { owner.close(); settings = null }
        }
        presentationWrite?.let { owner ->
            if (owner.hasPrivateWork) owner.retire("detached")
            else { owner.close(); presentationWrite = null }
        }
    }

    override fun transportFailed() = engineDetached()

    private fun stale(operation: String) = CredentialOperationReply.Step(
        CredentialOperationStep.Failed(operation, CredentialOperationFailure.STALE_OPERATION))
}
