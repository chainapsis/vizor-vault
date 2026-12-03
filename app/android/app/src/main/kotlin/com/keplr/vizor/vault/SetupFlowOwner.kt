package com.keplr.vizor.vault

import java.util.concurrent.atomic.AtomicLong

/** Public correlation only. No native authority or secret material is serialized here. */
internal data class SetupFlowRequest(
    val id: String,
    val generation: Long? = null,
    val revision: Long? = null,
    val launch: RecoveryLaunch? = null,
    val method: WalletCredentialMethod? = null,
    val useBiometrics: Boolean = false,
) {
    companion object {
        val commands = setOf("beginSetupFlow", "continueSetupFlow", "readSetupFlow",
            "cancelSetupFlow", "acknowledgeSetupFrame")

        fun parse(command: String, arguments: Any?): SetupFlowRequest? {
            val fields = arguments as? Map<*, *> ?: return null
            val keys = when (command) {
                "beginSetupFlow" -> setOf("version", "id", "mode", "profile")
                "continueSetupFlow" -> setOf("version", "id", "generation", "revision", "method", "useBiometrics")
                "acknowledgeSetupFrame" -> setOf("version", "id", "generation", "revision")
                "readSetupFlow", "cancelSetupFlow" -> setOf("version", "id", "generation")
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

/** Main-thread owner. Terminal delivery follows the driver's exact storage/UI cleanup. */
internal class SetupFlowOwner(
    val id: String,
    val biometricName: String,
    val biometricAvailability: AndroidVaultBiometrics.Availability,
    private var acknowledgeFrame: (() -> Boolean)?,
    private var startNative: ((WalletCredentialMethod, Boolean) -> Unit)?,
    private var cancelNative: ((VaultFailureCode) -> Unit)?,
) {
    val generation: Long = generations.updateAndGet { previous ->
        check(previous < Long.MAX_VALUE)
        previous + 1
    }
    private var revision = 1L
    private var phase = "lockChoice"
    private var acknowledged = false
    private var retiring = false
    private var terminalCode: String? = null
    private val waiters = mutableListOf<(Map<String, Any>) -> Unit>()
    val isTerminal get() = phase !in setOf("lockChoice", "nativeFlow")
    val awaitingFrame get() = phase == "lockChoice" && !acknowledged && !retiring

    fun matches(request: SetupFlowRequest): Boolean = request.id == id && request.generation == generation

    fun snapshot(): Map<String, Any> = buildMap {
        put("version", 1); put("id", id); put("generation", generation); put("revision", revision); put("phase", phase)
        if (phase == "lockChoice") {
            put("method", "pin"); put("useBiometrics", false); put("biometricName", biometricName)
            put("biometricAvailability", when (biometricAvailability) {
                AndroidVaultBiometrics.Availability.AVAILABLE -> "available"
                AndroidVaultBiometrics.Availability.NOT_ENROLLED -> "notEnrolled"
                AndroidVaultBiometrics.Availability.LOCKED_OUT -> "lockedOut"
                AndroidVaultBiometrics.Availability.UNAVAILABLE -> "unavailable"
                AndroidVaultBiometrics.Availability.NO_HARDWARE -> "noHardware"
            })
        }
        terminalCode?.let { put("code", it) }
    }

    fun acknowledge(request: SetupFlowRequest): Map<String, Any> {
        requireLock(request)
        if (!acknowledged) {
            if (acknowledgeFrame?.invoke() != true) throw VaultFailure(VaultFailureCode.BUSY)
            acknowledged = true
        }
        return mapOf("version" to 1, "id" to id, "generation" to generation,
            "revision" to revision, "acknowledged" to true)
    }

    fun continueFlow(request: SetupFlowRequest, completion: (Map<String, Any>) -> Unit) {
        requireLock(request)
        if (!acknowledged) throw VaultFailure(VaultFailureCode.BUSY)
        if (request.useBiometrics && biometricAvailability != AndroidVaultBiometrics.Availability.AVAILABLE)
            throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        val method = request.method ?: throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        waiters.add(completion)
        phase = "nativeFlow"
        revision++
        startNative?.invoke(method, request.useBiometrics)
    }

    fun cancel(reason: VaultFailureCode, completion: ((Map<String, Any>) -> Unit)? = null) {
        if (isTerminal) { completion?.invoke(snapshot()); return }
        completion?.let(waiters::add)
        if (retiring) return
        retiring = true
        cancelNative?.invoke(reason)
    }

    fun finish(outcome: Result<Unit>, publish: (Map<String, Any>) -> Unit = {}): Map<String, Any> {
        if (isTerminal) return snapshot()
        phase = when ((outcome.exceptionOrNull() as? VaultFailure)?.code) {
            null -> if (outcome.isSuccess) "completed" else "failed"
            VaultFailureCode.CANCELLED -> "cancelled"
            VaultFailureCode.BACKUP_EXHAUSTED -> "cancelledAfterBackupExhaustion"
            else -> "failed"
        }
        if (phase == "failed") {
            val code = (outcome.exceptionOrNull() as? VaultFailure)?.code
            terminalCode = if (code in allowedFailures) "vault_${code!!.name.lowercase(java.util.Locale.ROOT)}"
                else "vault_native"
        }
        revision++
        acknowledgeFrame = null; startNative = null; cancelNative = null
        val value = snapshot()
        val callbacks = waiters.toList()
        waiters.clear()
        publish(value)
        callbacks.forEach { callback -> runCatching { callback(value) } }
        return value
    }

    private fun requireLock(request: SetupFlowRequest) {
        if (!matches(request) || request.revision != revision || phase != "lockChoice" || retiring)
            throw VaultFailure(VaultFailureCode.CANCELLED)
    }

    companion object {
        private val generations = AtomicLong()
        private val allowedFailures = setOf(VaultFailureCode.INACTIVE, VaultFailureCode.BUSY,
            VaultFailureCode.EXPIRED, VaultFailureCode.DENIED, VaultFailureCode.UNAVAILABLE,
            VaultFailureCode.ALREADY_EXISTS, VaultFailureCode.MISSING, VaultFailureCode.CORRUPT,
            VaultFailureCode.STORAGE, VaultFailureCode.NATIVE, VaultFailureCode.WALLET_FULL,
            VaultFailureCode.RECOVERY_INTERRUPTED)
    }
}
