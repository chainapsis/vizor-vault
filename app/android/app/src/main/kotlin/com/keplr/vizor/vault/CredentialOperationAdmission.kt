package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodChannel

/** A start reply becomes operation-scoped only when its native owner is actually admitted. */
internal class CredentialOperationAdmission(
    val operation: String,
    private val registry: CredentialOperationRegistry,
    private val reply: MethodChannel.Result,
    private val selectionSession: (Map<String, Any?>?) -> String? = { null },
    private val nativeFailure: (String) -> Unit = {},
    observeCompletion: (MethodChannel.Result) -> MethodChannel.Result = { it },
) : MethodChannel.Result {
    var nativeOwner: NativeCredentialOperation? = null
        private set
    var slotOwner: CredentialRegistrySlot? = null
        private set
    var setupOwner: SetupCredentialChild? = null
        private set
    val hasAdmittedOwner: Boolean get() = nativeOwner != null || slotOwner != null || setupOwner != null
    private var finished = false
    // Observe native purpose results before step encoding; challenges and resumed replies bypass this observer.
    private val completion = observeCompletion(object : MethodChannel.Result {
        override fun success(result: Any?) = completeSuccess(result)
        override fun error(code: String, message: String?, details: Any?) = completeError(code, message, details)
        override fun notImplemented() = completeNotImplemented()
    })

    init { require(CredentialOperationProtocol.operation(operation)) }

    /** Rust-owned credential operation; no Kotlin state-machine decisions. */
    fun admitNative(current: () -> Boolean, cancelParent: () -> Unit,
        sharedWork: PrivateWorkRegistration? = null): NativeCredentialOperation {
        check(nativeOwner == null && slotOwner == null && setupOwner == null && !finished)
        return registry.admitNative(operation, ::step, current, cancelParent, sharedWork).also { nativeOwner = it }
    }

    /** Rust-owned setup credential child. */
    fun admitSetup(current: () -> Boolean, cancelParent: () -> Unit): SetupCredentialChild {
        check(nativeOwner == null && slotOwner == null && setupOwner == null && !finished)
        return registry.admitSetup(operation, ::step, current, cancelParent).also { setupOwner = it }
    }

    fun admitSettings(
        create: (
            workEffects: PrivateWorkEffects,
            effects: NativeCredentialEffects,
            current: () -> Boolean,
            settled: (NativeSettingsOperation) -> Unit,
            reply: (CredentialOperationStep) -> Unit,
            settingsFinished: (CredentialOperationStep, String?) -> Unit,
        ) -> NativeSettingsOperation,
    ): NativeSettingsOperation {
        check(nativeOwner == null && slotOwner == null && setupOwner == null && !finished)
        return registry.admitSlot<NativeSettingsOperation> { workEffects, effects, current, settled ->
            create(workEffects, effects, current, settled, ::step, registry::settingsFinished)
        }.also { slotOwner = it }
    }

    private var slotReplied = false
    private fun step(value: CredentialOperationStep) {
        // Purpose completion still runs its observers after a prompt consumed the start reply.
        if (slotOwner != null) {
            if (slotReplied) return
            slotReplied = true
        }
        val fields = value.fields()
        try { reply.success(fields) } finally {
            // The normal work messenger also wipes its own encoded response after JNI copies it.
            if (value is CredentialOperationStep.Need) (fields["token"] as? ByteArray)?.fill(0)
        }
    }

    override fun success(result: Any?) = completion.success(result)
    override fun error(code: String, message: String?, details: Any?) = completion.error(code, message, details)
    override fun notImplemented() = completion.notImplemented()

    private fun completeSuccess(result: Any?) {
        if (finished) return
        val fields = result as? Map<*, *>
        // Shared-spend's existing pre-admission refusal is a typed purpose reply.
        if (!hasAdmittedOwner && fields?.get("kind") == "sharedSpend" && fields["phase"] == "error") {
            finished = true
            reply.success(result)
            return
        }
        val value = fields?.entries?.associate { (key, item) -> checkNotNull(key as? String) to item }
        val outcome = when (value?.get("status") ?: value?.get("phase")) {
            "cancelled", "cancelledAfterBackupExhaustion", "rewound", "lockChoice" -> "cancelled"
            "absent" -> "absent"
            else -> "completed"
        }
        val admittedNative = nativeOwner
        val admittedSlot = slotOwner
        val admittedSetup = setupOwner
        finished = true
        try {
            val selection = if (outcome == "completed") selectionSession(value) else null
            if (admittedNative != null) admittedNative.completed(outcome, selection, value = value)
            else if (admittedSlot != null) {
                step(CredentialOperationStep.Done(operation, outcome, selection, false, value))
            } else if (admittedSetup != null) {
                admittedSetup.completed(outcome, selection, false, value)
            } else registry.completed(operation, ::step, outcome, selection, value)
        } catch (_: Exception) {
            CredentialOperationProtocol.erase(value)
            runCatching { nativeFailure("vault_storage") }
            if (admittedNative != null) admittedNative.settledFailure(CredentialOperationFailure.CLEANUP_UNCERTAIN)
            else if (admittedSlot != null) step(CredentialOperationStep.Failed(operation, CredentialOperationFailure.CLEANUP_UNCERTAIN))
            else if (admittedSetup != null) admittedSetup.settledFailure(CredentialOperationFailure.CLEANUP_UNCERTAIN)
            else reply.error("vault_storage", null, null)
        }
    }

    private fun completeError(code: String, message: String?, details: Any?) {
        if (finished) return
        finished = true
        runCatching { nativeFailure(code) }
        val admittedNative = nativeOwner
        val admittedSlot = slotOwner
        val admittedSetup = setupOwner
        if (admittedNative == null && admittedSlot == null && admittedSetup == null)
            reply.error(code, message, details)
        else if (code == "vault_cancelled") {
            if (admittedNative != null) admittedNative.completed("cancelled")
            else if (admittedSetup != null) admittedSetup.completed("cancelled", null, false, null)
            else step(CredentialOperationStep.Done(operation, "cancelled"))
        } else {
            val failure = when (code) {
                "invalid_argument", "vault_invalid_input" -> CredentialOperationFailure.INVALID_REQUEST
                "vault_busy" -> CredentialOperationFailure.BUSY
                "vault_inactive" -> CredentialOperationFailure.INACTIVE
                "vault_expired" -> CredentialOperationFailure.EXPIRED
                "vault_custody_missing" -> CredentialOperationFailure.CUSTODY_MISSING
                "vault_custody_corrupt" -> CredentialOperationFailure.CUSTODY_CORRUPT
                "vault_storage" -> CredentialOperationFailure.CLEANUP_UNCERTAIN
                "vault_denied", "vault_binding_mismatch" -> CredentialOperationFailure.DENIED
                else -> CredentialOperationFailure.UNAVAILABLE
            }
            if (admittedNative != null) admittedNative.settledFailure(failure)
            else if (admittedSetup != null) admittedSetup.settledFailure(failure)
            else step(CredentialOperationStep.Failed(operation, failure))
        }
    }

    private fun completeNotImplemented() {
        if (!hasAdmittedOwner) {
            if (!finished) { finished = true; reply.notImplemented() }
        } else error("invalid_argument", null, null)
    }
}
