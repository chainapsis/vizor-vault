package com.keplr.vizor.vault

internal sealed interface WalletPinAuthorizationDetail {
    data object Phrase : WalletPinAuthorizationDetail
    data object Sign : WalletPinAuthorizationDetail
    data object Account : WalletPinAuthorizationDetail
    data object Network : WalletPinAuthorizationDetail
}

internal class WalletPasscodePresentationOwner(
    val deadline: Long,
    val operation: CredentialOperationOwner?,
    val cancel: ((Result<Unit>) -> Unit) -> Unit,
    val current: () -> Boolean,
)

internal interface WalletPasscodePresenter {
    fun present(
        authorizationDetail: WalletPinAuthorizationDetail,
        presentationOwner: WalletPasscodePresentationOwner,
        attempt: (ByteArray, (Result<ByteArray?>) -> Unit) -> Unit,
        completed: (Result<ByteArray?>) -> Unit,
    ): WalletCredentialHandle
}

internal class AndroidWalletPasscodePresenter : WalletPasscodePresenter {
    override fun present(
        authorizationDetail: WalletPinAuthorizationDetail,
        presentationOwner: WalletPasscodePresentationOwner,
        attempt: (ByteArray, (Result<ByteArray?>) -> Unit) -> Unit,
        completed: (Result<ByteArray?>) -> Unit,
    ): WalletCredentialHandle {
        val owner = presentationOwner.operation ?: throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        val binding = readSelectedCredentialBinding()
        val method = try { binding.method } finally { binding.close() }
        return owner.credential(CredentialSecurityRequest(
            owner.operation, WalletPasscodePurpose.REAUTHORIZE, method,
            deadline = { presentationOwner.deadline }, current = presentationOwner.current,
            attempt = attempt, cancel = presentationOwner.cancel, completed = completed,
        ))
    }
}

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
