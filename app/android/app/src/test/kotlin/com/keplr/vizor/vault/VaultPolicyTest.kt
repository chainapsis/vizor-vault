package com.keplr.vizor.vault

import android.security.keystore.KeyProperties
import javax.crypto.KeyGenerator
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class VaultPolicyTest {
    private fun fails(code: VaultFailureCode, body: () -> Unit) {
        try {
            body()
            fail("Expected stable failure $code")
        } catch (failure: VaultFailure) {
            assertEquals(code, failure.code)
        }
    }

    @Test fun exactMeasuredProfileRequiresHardwareStorageWithoutUserAuthentication() {
        val good = SyntheticVaultKeys.observation()
        assertTrue(AndroidVaultPolicy.accepts(AndroidVaultProfile.STRONGBOX, good))
        val rejected = listOf(
            "apiLevel" to good.copy(apiLevel = 30),
            "securityLevel zero" to good.copy(securityLevel = 0),
            "securityLevel negative" to good.copy(securityLevel = -1),
            "securityLevel TEE for StrongBox" to good.copy(securityLevel = 1),
            "keySize" to good.copy(keySize = 128),
            "purposes" to good.copy(purposes = 1),
            "blockModes" to good.copy(blockModes = setOf("CBC")),
            "encryptionPaddings" to good.copy(encryptionPaddings = setOf("PKCS7Padding")),
            "generated" to good.copy(generated = false),
            "nonExportable" to good.copy(nonExportable = false),
            "authenticationRequired" to good.copy(authenticationRequired = true),
            "authenticationTypes" to good.copy(authenticationTypes = 1),
            "hardwareAuthentication" to good.copy(hardwareAuthentication = true),
            "onBodyReuse" to good.copy(onBodyReuse = true),
        )
        for ((field, key) in rejected) {
            assertFalse("Rejected field: $field", AndroidVaultPolicy.accepts(AndroidVaultProfile.STRONGBOX, key))
        }
        val tee = good.copy(securityLevel = AndroidVaultProfile.TEE.keyLevel)
        assertTrue(AndroidVaultPolicy.accepts(AndroidVaultProfile.TEE, tee))
        assertFalse(AndroidVaultPolicy.accepts(AndroidVaultProfile.TEE, good))
        val software = good.copy(securityLevel = KeyProperties.SECURITY_LEVEL_SOFTWARE)
        assertFalse(AndroidVaultPolicy.accepts(AndroidVaultProfile.TEE, software))
        assertFalse(WalletRootKeyAdmission.accepts(AndroidVaultProfile.STRONGBOX, tee))
        assertTrue(WalletRootKeyAdmission.accepts(AndroidVaultProfile.TEE, tee))
    }

    @Test fun postGenerationInspectionFailureMustDeleteAndConfirmOwnedAlias() {
        val key = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
        var aliasPresent = true
        try {
            inspectNewVaultKey(key, { throw java.security.InvalidKeyException() }) {
                aliasPresent = false
                !aliasPresent
            }
            fail("Expected original inspection failure")
        } catch (_: java.security.InvalidKeyException) {
        }
        assertFalse(aliasPresent)
        fails(VaultFailureCode.STORAGE) {
            inspectNewVaultKey(key, { throw java.security.InvalidKeyException() }) { false }
        }
        fails(VaultFailureCode.STORAGE) {
            inspectNewVaultKey(key, { throw java.security.InvalidKeyException() }) { throw java.io.IOException() }
        }
    }

    @Test fun nativeAdmissionAndForegroundCommitRejectStaleOperations() {
        val admission = AndroidRustAdmission()
        val queued = admission.ticket()
        assertEquals(1, admission.dispatch(queued) { 1 })
        admission.transition {}
        assertFalse(admission.isCurrent(queued))
        var dispatched = false
        assertNull(admission.dispatch(queued) { dispatched = true })
        assertFalse(dispatched)
        val lifetime = AndroidVaultLifetime()
        fails(VaultFailureCode.INACTIVE) { lifetime.reserve() }
        lifetime.resume()
        val old = lifetime.reserve()
        fails(VaultFailureCode.BUSY) { lifetime.reserve() }
        lifetime.background()
        lifetime.resume()
        val current = lifetime.reserve()
        lifetime.cancel(old)
        assertTrue(lifetime.isActive(current))
        fails(VaultFailureCode.CANCELLED) { lifetime.commit(old) { fail("Stale commit executed") } }
        assertEquals(7, lifetime.commit(current) { 7 })
    }
}
