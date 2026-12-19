package com.keplr.vizor.vault

import java.util.concurrent.atomic.AtomicLong

internal enum class SetupBackupPhase(val wire: String, val action: String?) {
    RESTORE_INPUT("restoreInput", null),
    INTRODUCTION("backupIntroduction", "revealWords"),
    WORDS_READY("wordsReady", "beginQuiz"),
    QUIZ_READY("quizReady", null),
    EXHAUSTED("backupExhausted", "showWordsAgain"),
    CONFIRMED("backupConfirmed", "save"),
    SAVING("saving", null),
}

/** Public correlation only. No native authority or secret material is serialized here. */
internal data class SetupFlowRequest(
    val id: String,
    val generation: Long? = null,
    val revision: Long? = null,
    val launch: RecoveryLaunch? = null,
    val method: WalletCredentialMethod? = null,
    val useBiometrics: Boolean = false,
    val action: String? = null,
) {
    companion object {
        val commands = setOf("beginSetupFlow", "continueSetupFlow", "readSetupFlow",
            "cancelSetupFlow", "awaitSetupCompletion", "awaitSetupTermination")

        fun parse(command: String, arguments: Any?): SetupFlowRequest? {
            val fields = arguments as? Map<*, *> ?: return null
            val keys = when (command) {
                "beginSetupFlow" -> setOf("version", "id", "mode", "profile")
                "continueSetupFlow" -> if ("action" in fields) setOf("version", "id", "generation", "revision", "action")
                    else setOf("version", "id", "generation", "revision", "method", "useBiometrics")
                "awaitSetupCompletion" -> setOf("version", "id", "generation", "revision")
                "readSetupFlow", "cancelSetupFlow", "awaitSetupTermination" -> setOf("version", "id", "generation")
                else -> return null
            }
            if (fields.keys != keys || positiveInteger(fields["version"]) != 1L) return null
            val id = fields["id"] as? String ?: return null
            if (id.length != 64 || id.any { it !in '0'..'9' && it !in 'a'..'f' }) return null
            if (command == "beginSetupFlow") {
                val launch = RecoveryLaunch.parse(mapOf("version" to 1,
                    "mode" to fields["mode"], "profile" to fields["profile"])) ?: return null
                return SetupFlowRequest(id, launch = launch)
            }
            val generation = positiveInteger(fields["generation"]) ?: return null
            val revision = if ("revision" in keys) positiveInteger(fields["revision"]) ?: return null else null
            if (command != "continueSetupFlow") return SetupFlowRequest(id, generation, revision)
            if ("action" in keys) {
                val action = fields["action"] as? String ?: return null
                if (action != "resumeDisplay" && SetupBackupPhase.entries.none { it.action == action }) return null
                return SetupFlowRequest(id, generation, revision, action = action)
            }
            val method = when (fields["method"]) {
                "pin" -> WalletCredentialMethod.PIN
                "password" -> WalletCredentialMethod.PASSWORD
                else -> return null
            }
            val biometrics = fields["useBiometrics"] as? Boolean ?: return null
            return SetupFlowRequest(id, generation, revision, method = method, useBiometrics = biometrics)
        }

        private fun positiveInteger(value: Any?): Long? = when (value) {
            is Int -> value.toLong().takeIf { it > 0 }
            is Long -> value.takeIf { it > 0 }
            else -> null
        }

        fun absent(request: SetupFlowRequest): Map<String, Any> = mapOf(
            "version" to 1, "id" to request.id, "generation" to checkNotNull(request.generation), "phase" to "absent")
    }
}
