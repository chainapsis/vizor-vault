package com.keplr.vizor.vault

/** OS-effect adapter for Rust `vault_settings_*`. Holds no policy, deadline or fallback logic. */
internal class AndroidSettingsEffects(
    private val activity: MainActivity,
    private val binding: WalletCredentialBinding,
) : NativeSettingsEffects, AutoCloseable {
    private var pendingEnrollment: AndroidVaultBiometrics.PendingEnrollment? = null

    override fun writePolicy(identity: ByteArray, target: Int): Boolean {
        val walletId = walletId(identity) ?: return false
        val policy = WalletSigningPolicy.entries.firstOrNull { it.wire.toInt() == target } ?: return false
        return try {
            AndroidVaultBiometrics.configureSigningPolicy(activity, walletId, policy) { true }
            activity.biometricPromptDevice?.policyWritten()
            true
        } catch (_: Exception) {
            false
        } finally {
            walletId.fill(0)
        }
    }

    override fun bindBiometric(identity: ByteArray): Int {
        val pending = pendingEnrollment.also { pendingEnrollment = null } ?: return SettingsWorkResult.FAILED
        return when (AndroidVaultBiometrics.completeEnrollment(binding, pending) { true }) {
            AndroidVaultBiometrics.Outcome.SUCCESS -> SettingsWorkResult.OK
            AndroidVaultBiometrics.Outcome.STORAGE -> SettingsWorkResult.UNCERTAIN
            else -> SettingsWorkResult.FAILED
        }
    }

    override fun retireBiometric(identity: ByteArray): Boolean {
        discardPending()
        val walletId = walletId(identity) ?: return false
        return try {
            AndroidVaultBiometrics.disable(activity, walletId)
            true
        } catch (_: Exception) {
            false
        } finally {
            walletId.fill(0)
        }
    }

    override fun presentSettingsBiometric(
        operation: Int,
        identity: ByteArray,
        completed: (Int) -> Unit,
    ): AutoCloseable? {
        discardPending()
        if (operation == SettingsOperation.ENABLE) {
            val op = AndroidVaultBiometrics.beginEnrollment(activity, binding.method) { outcome, pending ->
                if (outcome == AndroidVaultBiometrics.Outcome.SUCCESS && pending != null) {
                    pendingEnrollment = pending
                } else {
                    runCatching { pending?.close() }
                }
                completed(settingsBiometricOutcome(outcome))
            }
            return op?.let { AutoCloseable { it.close() } }
        }
        val finish = { outcome: AndroidVaultBiometrics.Outcome -> completed(settingsBiometricOutcome(outcome)) }
        val signal = if (operation == SettingsOperation.POLICY) {
            AndroidVaultBiometrics.authenticateCredential(activity, binding, finish)
        } else AndroidVaultBiometrics.authenticateForRemoval(activity, binding, finish)
        return signal?.let { AutoCloseable { it.cancel() } }
    }

    override fun close() {
        discardPending()
        binding.close()
    }

    private fun discardPending() {
        runCatching { pendingEnrollment?.close() }
        pendingEnrollment = null
    }

    private fun walletId(identity: ByteArray): ByteArray? {
        if (identity.size != 17) return null
        val id = identity.copyOfRange(1, 17)
        return if (id.all { it == 0.toByte() }) { id.fill(0); null } else id
    }

    private fun settingsBiometricOutcome(outcome: AndroidVaultBiometrics.Outcome): Int = when (outcome) {
        AndroidVaultBiometrics.Outcome.SUCCESS -> SettingsBiometric.SUCCESS
        AndroidVaultBiometrics.Outcome.CANCELLED -> SettingsBiometric.CANCELLED
        AndroidVaultBiometrics.Outcome.UNAVAILABLE -> SettingsBiometric.UNAVAILABLE
        AndroidVaultBiometrics.Outcome.LOCKED_OUT -> SettingsBiometric.LOCKOUT
        AndroidVaultBiometrics.Outcome.INVALIDATED -> SettingsBiometric.INVALIDATED
        AndroidVaultBiometrics.Outcome.NOT_CONFIGURED -> SettingsBiometric.NOT_CONFIGURED
        AndroidVaultBiometrics.Outcome.STORAGE -> SettingsBiometric.STORAGE
    }
}
