package com.chainapsis.seal

/// Non-secret launch policy. Recovery indices and draft tokens never cross it.
internal data class RecoveryLaunch(
    val mode: AndroidRecoverySession.Mode, val profile: AndroidVaultProfile,
) {
    companion object {
        fun parse(arguments: Any?): RecoveryLaunch? {
            val source = arguments as? Map<*, *> ?: return null
            if (source.keys != setOf("version", "mode", "profile") || source["version"] !is Int || source["version"] != 1) return null
            val mode = when (source["mode"]) {
                "create" -> AndroidRecoverySession.Mode.CREATE
                "createDice" -> AndroidRecoverySession.Mode.CREATE_DICE
                "restore" -> AndroidRecoverySession.Mode.RESTORE
                else -> return null
            }
            val profile = AndroidVaultProfile.entries.singleOrNull { it.wireId == source["profile"] } ?: return null
            return RecoveryLaunch(mode, profile)
        }

        fun isCreation(mode: AndroidRecoverySession.Mode): Boolean =
            mode == AndroidRecoverySession.Mode.CREATE || mode == AndroidRecoverySession.Mode.CREATE_DICE

        fun completed(result: Result<Unit>): Map<String, Any>? = when {
            result.isSuccess -> mapOf("version" to 1, "status" to "completed")
            (result.exceptionOrNull() as? VaultFailure)?.code == VaultFailureCode.CANCELLED ->
                mapOf("version" to 1, "status" to "cancelled")
            else -> null
        }
    }
}
