package com.keplr.vizor.vault

import android.app.Activity

internal class WalletSigningAuthorization(
    val binding: WalletCredentialBinding?,
    val policy: WalletSigningPolicy,
) : AutoCloseable {
    fun matches(current: WalletCredentialBinding?): Boolean = binding == null ||
        current != null && current.method == binding.method && current.walletId.contentEquals(binding.walletId)
    override fun close() { binding?.close() }
}

internal interface WalletBiometricPresenter {
    fun captureSigningAuthorization(): WalletSigningAuthorization
    val policyChangedFailureCode: VaultFailureCode
        get() = VaultFailureCode.BIOMETRIC_POLICY_CHANGED_BIOMETRICS
    fun isConfigured(binding: WalletCredentialBinding): Boolean
    fun present(
        binding: WalletCredentialBinding,
        completed: (AndroidVaultBiometrics.Outcome) -> Unit,
    ): AutoCloseable
}

internal fun allowsBiometricRemovalFallback(outcome: AndroidVaultBiometrics.Outcome): Boolean =
    outcome == AndroidVaultBiometrics.Outcome.UNAVAILABLE || outcome == AndroidVaultBiometrics.Outcome.INVALIDATED

internal fun biometricOutcomeFailure(outcome: AndroidVaultBiometrics.Outcome): VaultFailure? = when (outcome) {
    AndroidVaultBiometrics.Outcome.SUCCESS,
    AndroidVaultBiometrics.Outcome.INVALIDATED,
    AndroidVaultBiometrics.Outcome.NOT_CONFIGURED -> null
    AndroidVaultBiometrics.Outcome.CANCELLED -> VaultFailure(VaultFailureCode.CANCELLED)
    AndroidVaultBiometrics.Outcome.UNAVAILABLE,
    AndroidVaultBiometrics.Outcome.LOCKED_OUT -> VaultFailure(VaultFailureCode.UNAVAILABLE)
    AndroidVaultBiometrics.Outcome.STORAGE -> VaultFailure(VaultFailureCode.STORAGE)
}

internal class AndroidWalletBiometricPresenter(private val activity: Activity) : WalletBiometricPresenter {
    override fun captureSigningAuthorization(): WalletSigningAuthorization {
        val binding = readSelectedCredentialBinding()
        try {
            val policy = AndroidVaultBiometrics.signingPolicy(activity, binding.walletId)
            readSelectedCredentialBinding().use { current ->
                if (current.method != binding.method || !current.walletId.contentEquals(binding.walletId))
                    throw VaultFailure(VaultFailureCode.CANCELLED)
            }
            return WalletSigningAuthorization(binding, policy)
        } catch (failure: Exception) { binding.close(); throw failure }
    }
    override val policyChangedFailureCode get() = AndroidVaultBiometrics.policyChangedFailureCode(activity)
    override fun isConfigured(binding: WalletCredentialBinding) =
        AndroidVaultBiometrics.isConfigured(activity, binding.walletId)

    override fun present(
        binding: WalletCredentialBinding,
        completed: (AndroidVaultBiometrics.Outcome) -> Unit,
    ): AutoCloseable {
        val signal = AndroidVaultBiometrics.authenticate(
            activity, binding, "Confirm the second step", completed)
        return AutoCloseable { signal?.cancel() }
    }
}

internal object MissingWalletBiometricPresenter : WalletBiometricPresenter {
    override fun captureSigningAuthorization() = WalletSigningAuthorization(null, WalletSigningPolicy.CREDENTIAL)
    override fun isConfigured(binding: WalletCredentialBinding) = false
    override fun present(
        binding: WalletCredentialBinding,
        completed: (AndroidVaultBiometrics.Outcome) -> Unit,
    ) = AutoCloseable { }
}
