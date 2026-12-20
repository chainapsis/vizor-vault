package com.keplr.vizor.vault

import android.security.keystore.KeyProperties

internal data class BiometricKeyPolicy(
    val level: Int, val algorithm: String, val bits: Int, val purposes: Int,
    val modes: List<String>, val paddings: List<String>, val origin: Int,
    val nonExportable: Boolean, val authentication: Boolean, val type: Int, val seconds: Int,
    val hardwareAuthentication: Boolean, val invalidatedOnEnrollment: Boolean,
    val onBody: Boolean, val presence: Boolean,
) {
    fun accepted(testProvider: Boolean = false): Boolean =
        (testProvider || level == KeyProperties.SECURITY_LEVEL_STRONGBOX ||
            level == KeyProperties.SECURITY_LEVEL_TRUSTED_ENVIRONMENT) &&
            algorithm == KeyProperties.KEY_ALGORITHM_AES && bits == 256 &&
            purposes == (KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT) &&
            modes.singleOrNull() == KeyProperties.BLOCK_MODE_GCM &&
            paddings.singleOrNull() == KeyProperties.ENCRYPTION_PADDING_NONE &&
            origin == KeyProperties.ORIGIN_GENERATED && nonExportable && authentication &&
            type == KeyProperties.AUTH_BIOMETRIC_STRONG && seconds == 0 &&
            (testProvider || hardwareAuthentication) && invalidatedOnEnrollment && !onBody && !presence
}
