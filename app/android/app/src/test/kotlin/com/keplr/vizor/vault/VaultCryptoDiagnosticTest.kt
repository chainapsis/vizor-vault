package com.keplr.vizor.vault

import java.security.InvalidKeyException
import java.security.ProviderException
import javax.crypto.AEADBadTagException
import org.junit.Assert.*
import org.junit.Test

class VaultCryptoDiagnosticTest {
    @Test fun onlyFixedPhasesAndTypedReasonsReachTheWireWithoutExceptionData() {
        val cases = listOf(
            ProviderException("private provider canary") to "crypto",
            InvalidKeyException("private key canary") to "invalid-key",
            android.security.keystore.UserNotAuthenticatedException() to "user-not-authenticated",
            AEADBadTagException("private tag canary") to "authentication-tag",
        )
        assertEquals(setOf("android-encrypt-init", "android-encrypt-aad", "android-encrypt-final",
            "android-decrypt-init", "android-decrypt-aad", "android-decrypt-final"), VaultCryptoPhase.entries.map { it.wire }.toSet())
        for (phase in VaultCryptoPhase.entries) for ((failure, reason) in cases) {
            val diagnostic = VaultCryptoDiagnostic.capture(phase, failure).wire()
            assertEquals(mapOf("version" to 1, "phase" to phase.wire, "reason" to reason), diagnostic)
            assertFalse(diagnostic.toString().contains("private"))
            assertFalse(diagnostic.containsKey("nativeStatus"))
            assertFalse(diagnostic.containsKey("osStatus"))
            assertFalse(diagnostic.containsKey("keystoreStatus"))
        }
    }

    @Test fun nestedTypedCauseSuppliesOnlyFixedReason() {
        val failure = ProviderException("private wrapper canary", AEADBadTagException("private tag canary"))
        assertEquals(mapOf("version" to 1, "phase" to "android-decrypt-final", "reason" to "authentication-tag"),
            VaultCryptoDiagnostic.capture(VaultCryptoPhase.DECRYPT_FINAL, failure).wire())
    }

    @Test fun cyclicCausesAndMessagesAreNeverUsedToDeriveSupportDetails() {
        val failure = object : ProviderException() {
            override val message: String get() = error("Provider text must not be read")
            override val cause: Throwable get() = this
        }
        val diagnostic = VaultCryptoDiagnostic.capture(VaultCryptoPhase.ENCRYPT_AAD, failure).wire()
        assertEquals(mapOf("version" to 1, "phase" to "android-encrypt-aad", "reason" to "crypto"), diagnostic)
        val stable = VaultFailure(VaultFailureCode.UNAVAILABLE, VaultCryptoDiagnostic.capture(VaultCryptoPhase.ENCRYPT_AAD, failure))
        assertNull(stable.cause)
        assertEquals("UNAVAILABLE", stable.message)
    }
}
