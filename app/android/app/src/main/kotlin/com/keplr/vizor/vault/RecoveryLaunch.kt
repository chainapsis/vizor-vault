package com.keplr.vizor.vault

/// Non-secret launch policy. Recovery indices and draft tokens never cross it.
internal data class RecoveryLaunch(
    val mode: RecoveryMode, val profile: AndroidVaultProfile,
) {
    companion object {
        fun parse(arguments: Any?): RecoveryLaunch? {
            val source = arguments as? Map<*, *> ?: return null
            if (source.keys != setOf("version", "mode", "profile") || source["version"] !is Int || source["version"] != 1) return null
            val mode = when (source["mode"]) {
                "create" -> RecoveryMode.CREATE
                "restore" -> RecoveryMode.RESTORE
                else -> return null
            }
            val profile = AndroidVaultProfile.entries.singleOrNull { it.wireId == source["profile"] } ?: return null
            return RecoveryLaunch(mode, profile)
        }

        fun isCreation(mode: RecoveryMode): Boolean =
            mode == RecoveryMode.CREATE


    }
}

internal enum class RecoveryMode { CREATE, RESTORE }

/** Only a drained, unsaved creation outcome can cross Activity configuration recreation. */
internal enum class RecoverySetupInterruption(val wireCode: String) {
    INTERRUPTED("vault_recovery_interrupted");

    companion object {
        fun confirmed(mode: RecoveryMode, outcome: Result<Unit>, released: Boolean): RecoverySetupInterruption? =
            if (released && RecoveryLaunch.isCreation(mode) &&
                (outcome.exceptionOrNull() as? VaultFailure)?.code == VaultFailureCode.RECOVERY_INTERRUPTED) INTERRUPTED
            else null
    }
}
