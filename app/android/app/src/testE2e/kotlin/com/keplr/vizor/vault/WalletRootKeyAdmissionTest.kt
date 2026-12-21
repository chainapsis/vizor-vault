package com.keplr.vizor.vault

import android.security.keystore.KeyProperties
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class WalletRootKeyAdmissionTest {
    @Test fun emulatorSoftwareKeysStillRequireTheStoragePolicy() {
        val software = SyntheticVaultKeys.observation().copy(securityLevel = KeyProperties.SECURITY_LEVEL_SOFTWARE)
        val profile = AndroidVaultProfile.TEE
        assertTrue(WalletRootKeyAdmission.accepts(profile, software))
        assertFalse(WalletRootKeyAdmission.accepts(profile, software.copy(nonExportable = false)))
        assertFalse(WalletRootKeyAdmission.accepts(profile, software.copy(authenticationRequired = true)))
        assertFalse(WalletRootKeyAdmission.accepts(profile, software.copy(keySize = 128)))
    }
}
