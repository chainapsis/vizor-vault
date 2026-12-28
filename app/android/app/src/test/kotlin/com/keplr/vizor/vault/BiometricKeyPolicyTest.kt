package com.keplr.vizor.vault

import android.security.keystore.KeyProperties
import org.junit.Assert.*
import org.junit.Test

class BiometricKeyPolicyTest {
    @Test fun onlyHardwareBoundPerUseBiometricKeysQualify() {
        val key = BiometricKeyPolicy(KeyProperties.SECURITY_LEVEL_STRONGBOX, "AES", 256,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT, listOf("GCM"),
            listOf("NoPadding"), KeyProperties.ORIGIN_GENERATED, true, true,
            KeyProperties.AUTH_BIOMETRIC_STRONG, 0, true, true, false, false)
        assertTrue(key.accepted())
        assertTrue(key.copy(level = KeyProperties.SECURITY_LEVEL_TRUSTED_ENVIRONMENT).accepted())
        listOf(key.copy(level = 0), key.copy(algorithm = "RSA"), key.copy(bits = 128),
            key.copy(purposes = KeyProperties.PURPOSE_ENCRYPT), key.copy(modes = listOf("CBC")),
            key.copy(paddings = emptyList()), key.copy(origin = KeyProperties.ORIGIN_IMPORTED),
            key.copy(nonExportable = false), key.copy(authentication = false), key.copy(type = 0),
            key.copy(seconds = 1), key.copy(hardwareAuthentication = false),
            key.copy(invalidatedOnEnrollment = false), key.copy(onBody = true), key.copy(presence = true),
        ).forEach { assertFalse(it.accepted()) }
    }
}
