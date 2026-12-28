package com.keplr.vizor.vault

import android.security.keystore.KeyProperties
import org.junit.Assert.assertFalse
import org.junit.Test

class WalletRootKeyAdmissionTest {
    @Test fun productAdmissionRejectsSoftwareKeys() {
        val software = SyntheticVaultKeys.observation().copy(securityLevel = KeyProperties.SECURITY_LEVEL_SOFTWARE)
        for (profile in AndroidVaultProfile.entries) {
            assertFalse(WalletRootKeyAdmission.accepts(profile, software))
        }
    }
}
