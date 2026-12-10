package com.keplr.vizor.vault

/** Closed, bounded identity on the existing secret channel. Bytes are borrowed
 * only during receive; the recovery session must copy them before it returns. */
internal data class RecoveryInputRequest(
    val method: String,
    val id: String,
    val generation: Long,
    val revision: Long,
    val operation: String,
    val token: ByteArray? = null,
    val indices: ByteArray? = null,
) {
    fun reply(status: String, extra: Map<String, Any?> = emptyMap()): Map<String, Any?> =
        mapOf("version" to 1, "id" to id, "generation" to generation,
            "revision" to revision, "operation" to operation, "status" to status) + extra
    companion object {
        private val identity = setOf("version", "id", "generation", "revision", "operation")
        private fun positive(value: Any?): Long? = when (value) {
            is Int -> value.toLong().takeIf { it > 0 }
            is Long -> value.takeIf { it > 0 }
            else -> null
        }
        fun parse(method: String, arguments: Any?): RecoveryInputRequest? {
            if (method !in setOf("recoveryInput.begin", "recoveryInput.submit", "recoveryInput.cancel")) return null
            val fields = arguments as? Map<*, *> ?: return null
            val submit = method == "recoveryInput.submit"
            if (fields.keys != (if (submit) identity + setOf("token", "indices") else identity) ||
                fields["version"] != 1 || !CredentialOperationProtocol.operation(fields["id"]) ||
                !CredentialOperationProtocol.operation(fields["operation"])) return null
            val generation = positive(fields["generation"]) ?: return null
            val revision = positive(fields["revision"]) ?: return null
            val token = fields["token"] as? ByteArray
            val indices = fields["indices"] as? ByteArray
            if (submit && (token?.size != 32 || indices?.size != 48 ||
                    indices.indices.any { it % 2 == 0 && (indices[it].toInt() and 255) >= 8 })) return null
            return RecoveryInputRequest(method, fields["id"] as String, generation, revision,
                fields["operation"] as String, token, indices)
        }
    }
}
