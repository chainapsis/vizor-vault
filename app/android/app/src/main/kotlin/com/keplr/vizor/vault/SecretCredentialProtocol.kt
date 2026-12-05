package com.keplr.vizor.vault

internal data class SecretCredentialIdentity(val id: Long, val generation: Long, val revision: Long) {
    init { require(id > 0 && generation > 0 && revision > 0) }
    fun fields(): Map<String, Any> = mapOf<String, Any>(
        "version" to 1, "id" to id, "generation" to generation, "revision" to revision,
    )
}

internal enum class SecretCredentialStatus(val wire: Int) {
    ACCEPTED(0), INVALID_REQUEST(1), STALE_ROUTE(2), DENIED(3), UNAVAILABLE(4),
    CLEANUP_UNCERTAIN(5), BUSY(6), INACTIVE(7), EXPIRED(8);

    /** StandardMethodCodec success envelope; never contains free-text errors. */
    fun envelope(): ByteArray = byteArrayOf(0, 8, 2, 1, wire.toByte())
}

internal sealed interface SecretCredentialRequest {
    data object Attach : SecretCredentialRequest
    data object Detach : SecretCredentialRequest
    data class Retire(val identity: SecretCredentialIdentity) : SecretCredentialRequest
    class Submit(
        val identity: SecretCredentialIdentity,
        val primary: ByteArray,
        val confirmation: ByteArray?,
    ) : SecretCredentialRequest
    data class Action(val identity: SecretCredentialIdentity, val action: String) : SecretCredentialRequest
}

/** Closed, current-only input schema. Raw envelope bounds precede this parser. */
internal object SecretCredentialProtocol {
    const val channel = "com.keplr.vizor.vault/secret"
    const val maxEnvelopeBytes = 4096
    private val identityKeys = setOf("version", "id", "generation", "revision")
    private val actions = setOf("back", "cancel", "switchToPin", "switchToPassword")

    private fun positive(value: Any?): Long? = when (value) {
        is Int -> value.toLong().takeIf { it > 0 }
        is Long -> value.takeIf { it > 0 }
        else -> null
    }

    fun identity(fields: Map<*, *>): SecretCredentialIdentity? {
        if (fields["version"] !is Int || fields["version"] != 1) return null
        return SecretCredentialIdentity(
            positive(fields["id"]) ?: return null,
            positive(fields["generation"]) ?: return null,
            positive(fields["revision"]) ?: return null,
        )
    }

    /** Null is malformed; false is the exact covered readiness NACK. */
    fun renderedReply(value: Any?, identity: SecretCredentialIdentity, surface: String): Boolean? {
        val fields = value as? Map<*, *> ?: return null
        if (fields.keys != identityKeys + setOf("surface", "rendered") ||
            this.identity(fields) != identity || fields["surface"] != surface) return null
        return fields["rendered"] as? Boolean
    }

    fun activationReply(value: Any?, identity: SecretCredentialIdentity): Boolean? {
        val fields = value as? Map<*, *> ?: return null
        if (fields.keys != identityKeys + "accepted" || this.identity(fields) != identity) return null
        return fields["accepted"] as? Boolean
    }

    fun parse(method: String, arguments: Any?): SecretCredentialRequest? {
        val fields = arguments as? Map<*, *> ?: return null
        if (method == "attach" || method == "detach") {
            if (fields.keys != setOf("version") || fields["version"] !is Int || fields["version"] != 1) return null
            return if (method == "attach") SecretCredentialRequest.Attach else SecretCredentialRequest.Detach
        }
        val identity = identity(fields) ?: return null
        return when (method) {
            "retireCredential" -> {
                if (fields.keys != identityKeys) return null
                SecretCredentialRequest.Retire(identity)
            }
            "submitCredential" -> {
                if (fields.keys != identityKeys + setOf("primary", "confirmation")) return null
                val primary = fields["primary"] as? ByteArray ?: return null
                val confirmation = fields["confirmation"]
                if (primary.size !in 6..64 || primary.size == 7 ||
                    confirmation != null && (confirmation !is ByteArray || confirmation.size !in 8..64)) return null
                SecretCredentialRequest.Submit(identity, primary, confirmation as ByteArray?)
            }
            "credentialAction" -> {
                if (fields.keys != identityKeys + "action") return null
                val action = fields["action"] as? String ?: return null
                if (action !in actions) return null
                SecretCredentialRequest.Action(identity, action)
            }
            else -> null
        }
    }

    /** Decoded typed arrays are ours; engine-owned raw message views are not. */
    fun eraseDecodedInputs(value: Any?) {
        when (value) {
            is ByteArray -> value.fill(0)
            is Map<*, *> -> value.forEach { (key, item) ->
                eraseDecodedInputs(key)
                eraseDecodedInputs(item)
            }
            is List<*> -> value.forEach(::eraseDecodedInputs)
        }
    }
}
