package com.chainapsis.seal

import android.app.Activity
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.CancellationSignal

/// App-entry authentication is deliberately keyless. Protected vault reads
/// continue to use VaultAuthenticator with their exact Cipher/CryptoObject.
internal interface EntryAuthenticator {
    fun authenticate(
        success: () -> Unit,
        failure: (VaultFailureCode) -> Unit,
    ): AutoCloseable
}

private class SystemEntryAuthenticator(private val activity: Activity) : EntryAuthenticator {
    override fun authenticate(
        success: () -> Unit,
        failure: (VaultFailureCode) -> Unit,
    ): AutoCloseable {
        val cancellation = CancellationSignal()
        val prompt = BiometricPrompt.Builder(activity)
            .setTitle("Unlock Vizor Vault")
            .setSubtitle("Open the app")
            .setAllowedAuthenticators(
                BiometricManager.Authenticators.BIOMETRIC_STRONG or
                    BiometricManager.Authenticators.DEVICE_CREDENTIAL,
            )
            .build()
        prompt.authenticate(cancellation, activity.mainExecutor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    success()
                }

                override fun onAuthenticationError(code: Int, message: CharSequence) {
                    // Framework text is intentionally neither forwarded nor logged.
                    failure(when (code) {
                        BiometricPrompt.BIOMETRIC_ERROR_CANCELED,
                        BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED -> VaultFailureCode.CANCELLED
                        BiometricPrompt.BIOMETRIC_ERROR_HW_NOT_PRESENT,
                        BiometricPrompt.BIOMETRIC_ERROR_NO_BIOMETRICS,
                        BiometricPrompt.BIOMETRIC_ERROR_NO_DEVICE_CREDENTIAL,
                        BiometricPrompt.BIOMETRIC_ERROR_HW_UNAVAILABLE -> VaultFailureCode.UNAVAILABLE
                        else -> VaultFailureCode.DENIED
                    })
                }
                // onAuthenticationFailed is a failed attempt, not completion.
            })
        return AutoCloseable { cancellation.cancel() }
    }
}

internal class AndroidEntryAuthCoordinator(
    private val gate: AndroidVaultStorageGate,
    private val admission: AndroidRustAdmission,
    private val authenticator: EntryAuthenticator,
    private val scheduler: VaultScheduler,
    private val inventory: () -> AndroidVaultInventory,
    private val isForeground: () -> Boolean,
    private val foregroundEpoch: () -> Long,
) {
    private enum class Phase { PREPARING, PROMPTING, VERIFYING, FINISHED }

    private class Operation(
        val epoch: Long,
        val rustTicket: Long,
        val storageTicket: Long,
        val observation: AutoCloseable,
        var completion: ((Result<AndroidVaultInventory>) -> Unit)?,
    ) {
        var phase = Phase.PREPARING
        var preflight: AndroidVaultInventory? = null
        var prompt: AutoCloseable? = null
        var timer: AutoCloseable? = null
    }

    @Volatile private var operation: Operation? = null
    val isBusy: Boolean get() = operation != null

    fun inspect(completion: (Result<AndroidVaultInventory>) -> Unit) {
        scheduler.requireMain()
        if (operation != null) {
            completion(Result.failure(VaultFailure(VaultFailureCode.BUSY)))
            return
        }
        if (!isForeground()) {
            completion(Result.failure(VaultFailure(VaultFailureCode.INACTIVE)))
            return
        }
        val observation = try { gate.acquireObservation() }
        catch (failure: Exception) {
            completion(Result.failure(failure))
            return
        }
        val storageTicket = gate.observationTicket()
        if (storageTicket == null) {
            observation.close()
            completion(Result.failure(VaultFailure(VaultFailureCode.BUSY)))
            return
        }
        val current = Operation(
            foregroundEpoch(), admission.ticket(), storageTicket, observation, completion,
        )
        operation = current
        current.timer = scheduler.timeout(TIMEOUT_MILLIS) {
            if (operation === current) finish(current, Result.failure(VaultFailure(VaultFailureCode.EXPIRED)))
        }
        scheduler.worker {
            val observed = runCatching(inventory)
            scheduler.main { preflightReady(current, observed) }
        }
    }

    fun background() {
        scheduler.requireMain()
        operation?.let { finish(it, Result.failure(VaultFailure(VaultFailureCode.INACTIVE))) }
    }

    fun destroy() = background()

    private fun preflightReady(current: Operation, result: Result<AndroidVaultInventory>) {
        if (operation !== current) return
        if (!isCurrent(current)) {
            finish(current, Result.failure(VaultFailure(VaultFailureCode.INACTIVE)))
            return
        }
        val observed = result.getOrElse {
            val code = (it as? Exception)?.let(AndroidVaultStore::failureCode) ?: VaultFailureCode.NATIVE
            finish(current, Result.failure(VaultFailure(code)))
            return
        }
        if (observed.state != VaultInventoryState.LOCKED || observed.profile == null) {
            finish(current, Result.success(observed))
            return
        }
        current.preflight = observed
        current.phase = Phase.PROMPTING
        val prompt = try {
            authenticator.authenticate(
                success = { scheduler.main { authenticated(current) } },
                failure = { code -> scheduler.main { authenticationFailed(current, code) } },
            )
        } catch (failure: Exception) {
            finish(current, Result.failure(VaultFailure(VaultFailureCode.UNAVAILABLE)))
            return
        }
        if (operation === current && current.phase == Phase.PROMPTING) current.prompt = prompt
        else prompt.close()
    }

    private fun authenticated(current: Operation) {
        if (operation !== current || current.phase != Phase.PROMPTING) return
        if (!isCurrent(current)) {
            finish(current, Result.failure(VaultFailure(VaultFailureCode.INACTIVE)))
            return
        }
        current.phase = Phase.VERIFYING
        current.prompt?.close()
        current.prompt = null
        scheduler.worker {
            val observed = runCatching(inventory)
            scheduler.main { postflightReady(current, observed) }
        }
    }

    private fun authenticationFailed(current: Operation, code: VaultFailureCode) {
        if (operation !== current || current.phase != Phase.PROMPTING) return
        finish(current, Result.failure(VaultFailure(code)))
    }

    private fun postflightReady(current: Operation, result: Result<AndroidVaultInventory>) {
        if (operation !== current || current.phase != Phase.VERIFYING) return
        if (!isCurrent(current)) {
            finish(current, Result.failure(VaultFailure(VaultFailureCode.INACTIVE)))
            return
        }
        val observed = result.getOrElse {
            val code = (it as? Exception)?.let(AndroidVaultStore::failureCode) ?: VaultFailureCode.NATIVE
            finish(current, Result.failure(VaultFailure(code)))
            return
        }
        val preflight = current.preflight
        val verified = observed.state == VaultInventoryState.LOCKED &&
            observed.profile != null && observed == preflight
        finish(current, Result.success(if (verified || observed.state != VaultInventoryState.LOCKED) {
            observed
        } else {
            AndroidVaultInventory(VaultInventoryState.INCONSISTENT)
        }))
    }

    private fun isCurrent(candidate: Operation): Boolean =
        operation === candidate && isForeground() && foregroundEpoch() == candidate.epoch &&
            admission.isCurrent(candidate.rustTicket) && gate.isObservationCurrent(candidate.storageTicket)

    private fun finish(current: Operation, result: Result<AndroidVaultInventory>) {
        if (operation !== current || current.phase == Phase.FINISHED) return
        current.phase = Phase.FINISHED
        operation = null
        current.timer?.close()
        current.timer = null
        current.prompt?.close()
        current.prompt = null
        current.observation.close()
        val completion = current.completion
        current.completion = null
        runCatching { completion?.invoke(result) }
    }

    companion object {
        const val TIMEOUT_MILLIS = 120_000L

        fun forActivity(
            activity: Activity,
            gate: AndroidVaultStorageGate,
            admission: AndroidRustAdmission,
            scheduler: VaultScheduler,
            inventory: () -> AndroidVaultInventory,
            isForeground: () -> Boolean,
            foregroundEpoch: () -> Long,
        ) = AndroidEntryAuthCoordinator(
            gate, admission, SystemEntryAuthenticator(activity), scheduler, inventory,
            isForeground, foregroundEpoch,
        )
    }
}
