package com.keplr.vizor.vault

import java.io.InputStream
import java.io.OutputStream
import java.security.Key
import java.security.KeyStoreSpi
import java.security.Provider
import java.security.Security
import java.security.UnrecoverableKeyException
import java.security.cert.Certificate
import java.util.Collections
import java.util.Date
import java.util.Enumeration
import javax.crypto.spec.SecretKeySpec
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

// A real JCA provider boundary: metadata existence can collapse provider failure
// to false, while getKey preserves errors other than KEY_NOT_FOUND.
class FaultingMetadataKeyStoreSpi : KeyStoreSpi() {
    companion object {
        var unavailable = false
        var present = false
        var reads = 0
    }
    override fun engineGetKey(alias: String?, password: CharArray?): Key? {
        reads++
        if (unavailable) throw UnrecoverableKeyException("Public fixture provider unavailable")
        return if (present) SecretKeySpec(ByteArray(32), "AES") else null
    }
    override fun engineContainsAlias(alias: String?): Boolean = present && !unavailable
    override fun engineLoad(stream: InputStream?, password: CharArray?) = Unit
    override fun engineStore(stream: OutputStream?, password: CharArray?) = Unit
    override fun engineGetCertificateChain(alias: String?): Array<Certificate>? = null
    override fun engineGetCertificate(alias: String?): Certificate? = null
    override fun engineGetCreationDate(alias: String?): Date? = null
    override fun engineSetKeyEntry(alias: String?, key: Key?, password: CharArray?, chain: Array<out Certificate>?) = Unit
    override fun engineSetKeyEntry(alias: String?, key: ByteArray?, chain: Array<out Certificate>?) = Unit
    override fun engineSetCertificateEntry(alias: String?, cert: Certificate?) = Unit
    override fun engineDeleteEntry(alias: String?) = Unit
    override fun engineAliases(): Enumeration<String> = Collections.emptyEnumeration()
    override fun engineSize(): Int = if (present) 1 else 0
    override fun engineIsKeyEntry(alias: String?): Boolean = present
    override fun engineIsCertificateEntry(alias: String?): Boolean = false
    override fun engineGetCertificateAlias(cert: Certificate?): String? = null
}

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class RootKeyLookupTest {
    private val provider = object : Provider("Vault2104LookupFixture", 1.0, "Public lookup fault fixture") {
        init { put("KeyStore.AndroidKeyStore", FaultingMetadataKeyStoreSpi::class.java.name) }
    }
    @Before fun install() {
        FaultingMetadataKeyStoreSpi.unavailable = false
        FaultingMetadataKeyStoreSpi.present = false
        FaultingMetadataKeyStoreSpi.reads = 0
        check(Security.insertProviderAt(provider, 1) == 1)
    }
    @After fun remove() { Security.removeProvider(provider.name) }

    @Test fun providerFailureCannotBecomeConfirmedRootAbsence() {
        val keys = SystemVaultKeys(AndroidMultiWalletStore.ROOT_ALIAS)
        FaultingMetadataKeyStoreSpi.unavailable = true
        for (query in listOf<() -> Any?>({ keys.contains() }, { keys.requireAbsent() },
            { keys.load() }, { keys.observationForInventory() })) {
            try {
                query()
                fail("Provider failure must not be reported as confirmed absence")
            } catch (failure: Exception) {
                assertTrue(failure is VaultFailure)
                assertEquals(VaultFailureCode.UNAVAILABLE, (failure as VaultFailure).code)
            }
        }
        assertEquals(4, FaultingMetadataKeyStoreSpi.reads)
        FaultingMetadataKeyStoreSpi.unavailable = false
        FaultingMetadataKeyStoreSpi.present = true
        assertTrue("A later observation must retry instead of retaining the error", keys.contains())
    }

    @Test fun actualMissingKeyIsDistinctFromQueryFailure() {
        val keys = SystemVaultKeys(AndroidMultiWalletStore.ROOT_ALIAS)
        assertFalse(keys.contains())
        keys.requireAbsent()
        try {
            keys.load()
            fail("A missing wrapping key must not load")
        } catch (failure: VaultFailure) { assertEquals(VaultFailureCode.MISSING, failure.code) }
        FaultingMetadataKeyStoreSpi.present = true
        assertTrue(keys.contains())
    }
}
