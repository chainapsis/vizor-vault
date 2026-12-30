package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** Settings calls reach this handler after credential operation fields have been consumed. */
internal class WalletSettingsChannel(
    private val readable: () -> Boolean,
    private val enabled: (ByteArray) -> Boolean,
    private val signing: (ByteArray) -> Pair<WalletSigningPolicy, Boolean>,
    private val biometricName: () -> String,
    private val biometricAvailable: () -> Boolean,
    private val configure: (MethodChannel.Result, WalletSigningPolicy?) -> Unit,
    private val selected: () -> WalletCredentialBinding = ::readSelectedCredentialBinding,
) {
    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "readVaultUnlockSettings" -> read(call, result, signingSettings = false)
            "readVaultSigningSettings" -> read(call, result, signingSettings = true)
            "configureVaultSigningSettings" -> {
                val policy = WalletSigningPolicy.fromRequest(call.arguments)
                if (policy == null) result.error("invalid_argument", "Invalid signing settings.", null)
                else configure(result, policy)
            }
            "configureVaultBiometrics" -> {
                if (call.arguments != emptyMap<String, Any?>() && call.arguments != mapOf("version" to 1)) {
                    result.error("invalid_argument", "Biometric configuration takes no arguments.", null)
                } else configure(result, null)
            }
            else -> return false
        }
        return true
    }

    private fun read(call: MethodCall, result: MethodChannel.Result, signingSettings: Boolean) {
        if (call.arguments != null || !readable()) {
            val message = if (signingSettings) "Signing settings are unavailable now."
                else "Unlock settings are unavailable now."
            result.error("vault_busy", message, null)
            return
        }
        try {
            selected().use { binding ->
                val settings = if (signingSettings) signing(binding.walletId) else null
                val biometricEnabled = settings?.second ?: enabled(binding.walletId)
                selected().use { current ->
                    if (current.method != binding.method || !current.walletId.contentEquals(binding.walletId)) {
                        throw VaultFailure(VaultFailureCode.CANCELLED)
                    }
                }
                val reply = linkedMapOf<String, Any>(
                    "version" to 1,
                    "method" to if (binding.method == WalletCredentialMethod.PIN) "pin" else "password",
                    "biometricName" to biometricName(),
                    "biometricEnabled" to biometricEnabled,
                    "biometricAvailable" to biometricAvailable(),
                )
                if (settings != null) reply["policy"] = settings.first.channelValue
                result.success(reply)
            }
        } catch (error: Exception) {
            if (signingSettings) {
                val code = (error as? VaultFailure)?.code ?: VaultFailureCode.STORAGE
                result.error(androidVaultChannelCode(code), "Signing settings could not be read.", null)
            } else result.error("vault_unavailable", "The selected vault is unavailable.", null)
        }
    }

    /** The caller takes ownership of the binding only on success. */
    class Prepared(val binding: WalletCredentialBinding, val configured: Boolean)

    fun prepare(
        result: MethodChannel.Result,
        policy: WalletSigningPolicy?,
        configuredForToggle: (ByteArray) -> Boolean,
    ): Prepared? {
        val binding = try { selected() }
        catch (_: Exception) {
            result.error("vault_unavailable", "The selected vault is unavailable.", null)
            return null
        }
        val configured = try {
            if (policy == null) configuredForToggle(binding.walletId)
            else signing(binding.walletId).second
        } catch (_: Exception) {
            binding.close()
            result.error("vault_storage", "Signing settings could not be read.", null)
            return null
        }
        if (policy == WalletSigningPolicy.CREDENTIAL_THEN_BIOMETRICS && !configured) {
            binding.close()
            result.error("vault_unavailable", "Extra security is off for this vault.", null)
            return null
        }
        return Prepared(binding, configured)
    }
}
