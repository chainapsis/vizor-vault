package com.keplr.vizor.vault

import org.junit.Assert.assertEquals
import org.junit.Test

class VaultFailureMappingTest {
    @Test fun unusableKeyAndProviderErrorsAreNotAuthenticationDenials() {
        for (failure in listOf(
            java.security.UnrecoverableKeyException(), java.security.InvalidKeyException(),
            java.security.InvalidAlgorithmParameterException(), java.security.NoSuchAlgorithmException(),
            java.security.ProviderException(),
        )) assertEquals(VaultFailureCode.UNAVAILABLE, AndroidVaultStore.failureCode(failure))
        assertEquals(VaultFailureCode.STORAGE, AndroidVaultStore.failureCode(java.io.IOException()))
        assertEquals(VaultFailureCode.DENIED, AndroidVaultStore.failureCode(VaultFailure(VaultFailureCode.DENIED)))
        assertEquals(
            VaultFailureCode.CUSTODY_CORRUPT,
            protectedCustodyFailureCode(android.security.keystore.KeyPermanentlyInvalidatedException()),
        )
        assertEquals(
            VaultFailureCode.CUSTODY_CORRUPT,
            protectedCustodyFailureCode(javax.crypto.AEADBadTagException()),
        )
        assertEquals(
            VaultFailureCode.UNAVAILABLE,
            protectedCustodyFailureCode(java.security.InvalidKeyException()),
        )
    }
}
