package com.chainapsis.seal

import android.content.Context
import android.content.pm.PackageManager
import android.hardware.biometrics.BiometricManager
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyProperties
import android.security.keystore.StrongBoxUnavailableException
import java.security.KeyStore
import javax.crypto.KeyGenerator
import javax.crypto.SecretKeyFactory

internal class CapabilityProbe(private val context: Context) {
    fun probe(): Map<String, Any> {
        val apiLevel = Build.VERSION.SDK_INT
        val biometricManager = context.getSystemService(BiometricManager::class.java)
        val authentication =
            AuthenticationAvailability(
                strongBiometric =
                    biometricManager.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG) ==
                        BiometricManager.BIOMETRIC_SUCCESS,
                deviceCredential =
                    biometricManager.canAuthenticate(BiometricManager.Authenticators.DEVICE_CREDENTIAL) ==
                        BiometricManager.BIOMETRIC_SUCCESS,
                combined =
                    biometricManager.canAuthenticate(
                        BiometricManager.Authenticators.BIOMETRIC_STRONG or
                            BiometricManager.Authenticators.DEVICE_CREDENTIAL,
                    ) == BiometricManager.BIOMETRIC_SUCCESS,
            )
        val hasStrongBox =
            context.packageManager.hasSystemFeature(PackageManager.FEATURE_STRONGBOX_KEYSTORE)

        // API 30 cannot distinguish TEE from StrongBox with KeyInfo. Do not
        // infer a profile from the feature flag or from a requested key spec.
        val strongBoxProbe =
            if (Build.VERSION.SDK_INT >= 31 && hasStrongBox && authentication.deviceCredential) {
                probeDisposableKey(requireStrongBox = true)
            } else {
                null
            }
        val teeProbe =
            if (Build.VERSION.SDK_INT >= 31 && authentication.deviceCredential) {
                probeDisposableKey(requireStrongBox = false)
            } else {
                null
            }
        val (status, profiles) =
            CapabilityClassifier.classify(
                apiLevel = apiLevel,
                hasStrongBoxFeature = hasStrongBox,
                authentication = authentication,
                strongBoxProbe = strongBoxProbe,
                teeProbe = teeProbe,
            )
        return linkedMapOf(
            "platform" to "android",
            "status" to status.wireValue,
            "physicalValidation" to false,
            "details" to
                capabilityObservationDetails(
                    apiLevel = apiLevel,
                    authentication = authentication,
                    hasStrongBox = hasStrongBox,
                    strongBoxProbe = strongBoxProbe,
                    teeProbe = teeProbe,
                ),
            "profiles" to profiles.map(ProfileResult::toMap),
        )
    }

    @androidx.annotation.RequiresApi(31)
    private fun probeDisposableKey(requireStrongBox: Boolean): RawKeyProbe {
        val profile = if (requireStrongBox) "strongbox" else "tee"
        val alias = "seal_capability_probe_v1_$profile"
        val keyStore =
            runCatching { KeyStore.getInstance(ANDROID_KEY_STORE).apply { load(null) } }
                .getOrElse { return RawKeyProbe(failure = ProbeFailure.KEY_GENERATION_FAILED) }
        if (!deleteAndConfirmAbsent(keyStore, alias)) {
            return RawKeyProbe(failure = ProbeFailure.CLEANUP_FAILED)
        }
        var result = try {
            val spec =
                KeyGenParameterSpec.Builder(
                    alias,
                    KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
                ).setKeySize(256)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setRandomizedEncryptionRequired(true)
                    .setUserAuthenticationRequired(true)
                    .setUserAuthenticationParameters(
                        0,
                        KeyProperties.AUTH_DEVICE_CREDENTIAL,
                    ).setIsStrongBoxBacked(requireStrongBox)
                    .build()
            val key =
                KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEY_STORE)
                    .apply { init(spec) }
                    .generateKey()
            val keyInfo =
                SecretKeyFactory.getInstance(key.algorithm, ANDROID_KEY_STORE)
                    .getKeySpec(key, KeyInfo::class.java) as KeyInfo
            RawKeyProbe(
                securityLevel = securityLevel(keyInfo.securityLevel),
                hardwareAuthentication =
                    keyInfo.isUserAuthenticationRequirementEnforcedBySecureHardware,
                userAuthenticationRequired = keyInfo.isUserAuthenticationRequired,
                authenticationTypesMatch =
                    keyInfo.userAuthenticationType == REQUESTED_AUTHENTICATION_TYPES,
                authenticationValiditySeconds =
                    keyInfo.userAuthenticationValidityDurationSeconds,
            )
        } catch (_: StrongBoxUnavailableException) {
            RawKeyProbe(failure = ProbeFailure.STRONGBOX_UNAVAILABLE)
        } catch (_: java.security.GeneralSecurityException) {
            RawKeyProbe(failure = ProbeFailure.KEY_GENERATION_FAILED)
        } catch (_: RuntimeException) {
            RawKeyProbe(failure = ProbeFailure.KEY_INSPECTION_FAILED)
        }
        if (!deleteAndConfirmAbsent(keyStore, alias)) {
            result = RawKeyProbe(failure = ProbeFailure.CLEANUP_FAILED)
        }
        return result
    }

    private fun deleteAndConfirmAbsent(keyStore: KeyStore, alias: String): Boolean =
        runCatching {
            if (keyStore.containsAlias(alias)) {
                keyStore.deleteEntry(alias)
            }
            !keyStore.containsAlias(alias)
        }.getOrDefault(false)

    private fun securityLevel(level: Int): SecurityLevel =
        when (level) {
            KeyProperties.SECURITY_LEVEL_STRONGBOX -> SecurityLevel.STRONGBOX
            KeyProperties.SECURITY_LEVEL_TRUSTED_ENVIRONMENT -> SecurityLevel.TRUSTED_ENVIRONMENT
            KeyProperties.SECURITY_LEVEL_SOFTWARE -> SecurityLevel.SOFTWARE
            KeyProperties.SECURITY_LEVEL_UNKNOWN_SECURE -> SecurityLevel.UNKNOWN_SECURE
            else -> SecurityLevel.UNKNOWN
        }

    private companion object {
        const val ANDROID_KEY_STORE = "AndroidKeyStore"
        const val REQUESTED_AUTHENTICATION_TYPES = KeyProperties.AUTH_DEVICE_CREDENTIAL
    }
}

internal fun capabilityObservationDetails(
    apiLevel: Int,
    authentication: AuthenticationAvailability,
    hasStrongBox: Boolean,
    strongBoxProbe: RawKeyProbe?,
    teeProbe: RawKeyProbe?,
): List<String> =
    listOf(
        "Android API level: $apiLevel",
        "Strong biometric: ${availability(authentication.strongBiometric)}",
        "Device credential: ${availability(authentication.deviceCredential)}",
        "Device credential auth-per-use policy: ${availability(authentication.deviceCredential)}",
        "StrongBox feature: ${availability(hasStrongBox)}",
        "StrongBox measured authentication validity seconds: ${measuredValidity(strongBoxProbe)}",
        "TEE measured authentication validity seconds: ${measuredValidity(teeProbe)}",
        "Capability probes do not establish supported custody.",
    )

private fun measuredValidity(probe: RawKeyProbe?): String =
    probe?.authenticationValiditySeconds?.toString() ?: "not measured"

private fun availability(value: Boolean) = if (value) "available" else "unavailable"
