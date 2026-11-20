package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodChannel
import java.util.Locale

internal fun deliverPhraseViewResult(id: String, outcome: Result<Unit>, reply: MethodChannel.Result) {
    val failure = outcome.exceptionOrNull() as? VaultFailure
    when {
        outcome.isSuccess -> reply.success(mapOf("version" to 1, "id" to id, "status" to "closed"))
        failure?.code == VaultFailureCode.CANCELLED && failure.cancelledByUser ->
            reply.success(mapOf("version" to 1, "id" to id, "status" to "cancelled"))
        else -> reply.error("vault_${(failure?.code ?: VaultFailureCode.NATIVE).name.lowercase(Locale.ROOT)}",
            "Phrase viewing did not complete.", null)
    }
}
