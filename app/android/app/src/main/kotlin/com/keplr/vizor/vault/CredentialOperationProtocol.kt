package com.keplr.vizor.vault

/** Closed security outcomes; these contain no route, layout or frame identity. */
internal enum class CredentialOperationFailure(val wire: String) {
    INVALID_REQUEST("invalidRequest"), STALE_OPERATION("staleOperation"), DENIED("denied"),
    UNAVAILABLE("unavailable"), CLEANUP_UNCERTAIN("cleanupUncertain"), BUSY("busy"),
    INACTIVE("inactive"), EXPIRED("expired"),
    CUSTODY_MISSING("custodyMissing"), CUSTODY_CORRUPT("custodyCorrupt"),
}

internal enum class AppPrivacyState(val wire: String) {
    OPEN("open"), LOCKED("locked"), EMPTY("empty"), LOCK_UNCONFIRMED("lockUnconfirmed"), UNAVAILABLE("unavailable"),
}

internal data class AppPrivacyTuple(val coverEpoch: Long, val selectionEpoch: Long, val state: AppPrivacyState) {
    init { require(coverEpoch > 0 && selectionEpoch > 0) }
    fun fields(): Map<String, Any> = mapOf("version" to 1, "coverEpoch" to coverEpoch,
        "selectionEpoch" to selectionEpoch, "state" to state.wire)
}

internal sealed interface CredentialOperationCommand {
    data object PrivacyAttach : CredentialOperationCommand
    class PrivacyReady(val tuple: AppPrivacyTuple) : CredentialOperationCommand
    class RetryBiometric(val operation: String, val token: ByteArray) : CredentialOperationCommand
    class Revoke(val operation: String, val changeBack: Boolean = false) : CredentialOperationCommand
    /** The channel wipes decoded buffers after synchronous adoption by the owner. */
    class Submit(val operation: String, val token: ByteArray, val method: WalletCredentialMethod,
        val primary: ByteArray, val confirmation: ByteArray?, val commit: Boolean) : CredentialOperationCommand
}

internal fun biometricRetryFeedback(code: Int): String? = when (code) {
    CredentialFeedback.BIOMETRIC_CANCELLED -> "biometricCancelled"
    CredentialFeedback.BIOMETRICS_UNAVAILABLE -> "biometricsUnavailable"
    CredentialFeedback.BIOMETRICS_LOCKED_OUT -> "biometricsLockedOut"
    else -> null
}

internal sealed class CredentialOperationStep(val operation: String) {
    init { require(CredentialOperationProtocol.operation(operation)) }
    protected fun fields(next: String): Map<String, Any?> = mapOf("version" to 1,
        "operation" to operation, "next" to next)
    abstract fun fields(): Map<String, Any?>

    class Need(operation: String, val purpose: String, val method: WalletCredentialMethod,
        val remainingDelayMs: Long, private val token: ByteArray, val feedback: String = "none") : CredentialOperationStep(operation) {
        init {
            require(purpose in CredentialOperationProtocol.purposes && feedback in CredentialOperationProtocol.feedback)
            require(purpose != "confirm" || method == WalletCredentialMethod.PIN)
            require(remainingDelayMs in 0..3_600_000 && CredentialOperationProtocol.token(token))
        }
        // The encoded reply gets its own copy; erasing it cannot erase the owner's capability.
        override fun fields() = fields("needCredential") + mapOf("purpose" to purpose,
            "method" to CredentialOperationProtocol.method(method), "remainingDelayMs" to remainingDelayMs,
            "token" to token.copyOf(), "feedback" to feedback)
    }

    class Done(operation: String, val outcome: String, val selectionSession: String? = null,
        val biometricEnrollmentRetired: Boolean = false, private val value: Map<String, Any?>? = null) : CredentialOperationStep(operation) {
        init {
            require(outcome in setOf("completed", "cancelled", "absent"))
            require(selectionSession == null || Regex("[0-9a-f]{16}").matches(selectionSession))
            require(!biometricEnrollmentRetired || outcome == "completed")
        }
        // Each purpose retains its existing closed payload producer/consumer.
        override fun fields() = fields("done") + ("result" to mapOf("outcome" to outcome,
            "selectionSession" to selectionSession, "biometricEnrollmentRetired" to biometricEnrollmentRetired,
            "value" to value))
    }

    class Failed(operation: String, val code: CredentialOperationFailure) : CredentialOperationStep(operation) {
        override fun fields() = fields("failed") + ("code" to code.wire)
    }
}

internal enum class AppPrivacyReadyStatus(val wire: String) { RELEASED("released"), UNSAFE("unsafe"), STALE("stale") }

internal sealed interface CredentialOperationReply {
    fun fields(): Map<String, Any?>
    class Step(val step: CredentialOperationStep) : CredentialOperationReply {
        override fun fields() = step.fields()
    }
    data object Attached : CredentialOperationReply {
        override fun fields() = mapOf("version" to 1, "attached" to true)
    }
    class Privacy(val status: AppPrivacyReadyStatus, val current: AppPrivacyTuple? = null) : CredentialOperationReply {
        init { require((status == AppPrivacyReadyStatus.STALE) == (current != null)) }
        override fun fields(): Map<String, Any?> =
            if (current == null) mapOf("version" to 1, "status" to status.wire)
            else current.fields() + ("status" to status.wire)
    }
}

/** Canonical schema: the shared Dart contract and credential_operation_v1 fixture. */
internal object CredentialOperationProtocol {
    const val channel = "com.keplr.vizor.vault/secret"
    const val maxEnvelopeBytes = 4096
    val purposes = setOf("unlock", "current", "set", "confirm", "delete", "authorize")
    val feedback = setOf("none", "mismatch", "confirmationMismatch", "duplicate", "biometricCancelled",
        "biometricsUnavailable", "biometricsLockedOut")
    val revocationReasons = setOf("user", "background", "capture", "lock", "expired", "selectionReplaced", "detached")
    private val operationPattern = Regex("[0-9a-f]{64}")
    private val submissionKeys = setOf("version", "operation", "token", "method", "primary", "confirmation")
    private val privacyKeys = setOf("version", "coverEpoch", "selectionEpoch", "state")
    fun operation(value: Any?): Boolean = value is String && operationPattern.matches(value)
    fun token(value: Any?): Boolean = value is ByteArray && value.size == 32 && value.any { it != 0.toByte() }
    fun method(value: WalletCredentialMethod): String = if (value == WalletCredentialMethod.PIN) "pin" else "password"
    private fun positive(value: Any?): Long? = when (value) {
        is Int -> value.toLong().takeIf { it > 0 }
        is Long -> value.takeIf { it > 0 }
        else -> null
    }

    fun privacy(value: Any?): AppPrivacyTuple? {
        val fields = value as? Map<*, *> ?: return null
        if (fields.keys != privacyKeys || fields["version"] !is Int || fields["version"] != 1) return null
        val state = AppPrivacyState.entries.singleOrNull { it.wire == fields["state"] } ?: return null
        return AppPrivacyTuple(positive(fields["coverEpoch"]) ?: return null,
            positive(fields["selectionEpoch"]) ?: return null, state)
    }

    fun parse(method: String, arguments: Any?): CredentialOperationCommand? {
        val fields = arguments as? Map<*, *> ?: return null
        if (fields["version"] !is Int || fields["version"] != 1) return null
        if (method == "privacyAttach") return if (fields.keys == setOf("version")) CredentialOperationCommand.PrivacyAttach else null
        if (method == "privacyReady") return privacy(fields)?.let { CredentialOperationCommand.PrivacyReady(it) }
        if (!operation(fields["operation"])) return null
        val operation = fields["operation"] as String
        if (method == "retryBiometric") return if (fields.keys == setOf("version", "operation", "token") &&
            token(fields["token"])) CredentialOperationCommand.RetryBiometric(operation, fields["token"] as ByteArray) else null
        if (method == "revoke" || method == "changeBack") return if (fields.keys == setOf("version", "operation")) CredentialOperationCommand.Revoke(operation, method == "changeBack") else null
        if (method !in setOf("verify", "commit") || fields.keys != submissionKeys || !token(fields["token"])) return null
        val credentialMethod = when (fields["method"]) {
            "pin" -> WalletCredentialMethod.PIN
            "password" -> WalletCredentialMethod.PASSWORD
            else -> return null
        }
        val primary = fields["primary"] as? ByteArray ?: return null
        if (walletCredentialMethod(primary) != credentialMethod) return null
        val confirmation = fields["confirmation"]
        val combinedPassword = method == "commit" && credentialMethod == WalletCredentialMethod.PASSWORD
        if (combinedPassword) {
            if (confirmation !is ByteArray) return null
        } else if (confirmation != null) return null
        return CredentialOperationCommand.Submit(operation, fields["token"] as ByteArray, credentialMethod,
            primary, confirmation as ByteArray?, method == "commit")
    }

    /** Only owned decoded/copied typed buffers; never the engine's borrowed view. */
    fun erase(value: Any?) {
        when (value) {
            is ByteArray -> value.fill(0)
            is Map<*, *> -> value.forEach { (key, item) -> erase(key); erase(item) }
            is List<*> -> value.forEach(::erase)
        }
    }
}

internal fun copyCredentialValue(value: Map<String, Any?>): Map<String, Any?> =
    value.mapValues { (_, item) -> copyCredentialItem(item) }

private fun copyCredentialItem(item: Any?): Any? = when (item) {
    is ByteArray -> item.copyOf()
    is Map<*, *> -> item.entries.associate { (key, value) -> checkNotNull(key as? String) to copyCredentialItem(value) }
    is List<*> -> item.map(::copyCredentialItem)
    else -> item
}

/** Fixed mapping from Rust private-work retirement to the one credential revocation reason. */
internal fun credentialRevocation(reason: PrivateWorkRetirement): String = when (reason) {
    PrivateWorkRetirement.LOCK -> "lock"
    PrivateWorkRetirement.BACKGROUND, PrivateWorkRetirement.INACTIVE -> "background"
    else -> "selectionReplaced"
}

internal class OwnedCredentialStep(
    val owned: Map<String, Any?>?,
    val step: CredentialOperationStep,
) : AutoCloseable {
    override fun close() = CredentialOperationProtocol.erase(owned)
}

/** One owned terminal receipt for the Rust relay and the legacy passcode-change owner. */
internal fun ownedCredentialDone(
    operation: String,
    outcome: String,
    selectionSession: String?,
    biometricEnrollmentRetired: Boolean,
    value: Map<String, Any?>?,
): OwnedCredentialStep {
    val owned = value?.let(::copyCredentialValue)
    return try {
        OwnedCredentialStep(owned, CredentialOperationStep.Done(
            operation, outcome, selectionSession, biometricEnrollmentRetired, owned,
        ))
    } catch (error: Exception) {
        CredentialOperationProtocol.erase(owned)
        throw error
    }
}
