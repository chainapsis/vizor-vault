package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.security.AlgorithmParameters
import java.security.Key
import java.security.Provider
import java.security.ProviderException
import java.security.SecureRandom
import java.security.Security
import java.security.spec.AlgorithmParameterSpec
import javax.crypto.Cipher
import javax.crypto.CipherSpi
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

private fun AndroidVaultStore.prepareRoundForTest(lease: ByteArray) =
    prepareRoundSigning(lease, ByteArray(32) { 0x55 }, onPublished = {})


// A public synthetic JCA ordering probe, not an Android Keystore substitute.
// Only the exact prepared Cipher can authorize its SPI; real AES/GCM still
// verifies that moving AAD leaves the encrypted storage format unchanged.
private class CipherAuthenticationGate {
    val events = mutableListOf<String>()
    val initialized = mutableListOf<AuthGatedVaultCipherSpi>()
    private val bindings = java.util.IdentityHashMap<Cipher, AuthGatedVaultCipherSpi>()
    var rejectAuthenticatedAad = false
    var rejectFinal = false
    var afterAad: (() -> Unit)? = null

    fun bind(cipher: Cipher) {
        val spi = initialized.last()
        check(!bindings.containsValue(spi))
        bindings[cipher] = spi
    }

    fun authenticate(cipher: Cipher) {
        val spi = checkNotNull(bindings[cipher])
        check(!spi.authenticated)
        events += "authenticate"
        spi.authenticated = true
    }

    fun requireAuthenticated(spi: AuthGatedVaultCipherSpi, event: String) {
        if (!spi.authenticated) {
            events += "blocked-$event"
            throw ProviderException("Synthetic operation requires authentication")
        }
        events += event
        if (event == "aad" && rejectAuthenticatedAad) throw ProviderException("Synthetic AAD rejection")
        if (event == "final" && rejectFinal) throw ProviderException("Synthetic final rejection")
    }

    companion object {
        val current = ThreadLocal<CipherAuthenticationGate>()
    }
}

// JCA constructs this public, test-source-only SPI reflectively.
class AuthGatedVaultCipherSpi : CipherSpi() {
    private val delegate = Cipher.getInstance("AES/GCM/NoPadding", "SunJCE")
    private val gate = checkNotNull(CipherAuthenticationGate.current.get())
    internal var authenticated = false

    private fun initialized() {
        authenticated = false
        gate.events += "init"
        gate.initialized += this
    }

    override fun engineSetMode(mode: String) { check(mode == "GCM") }
    override fun engineSetPadding(padding: String) { check(padding == "NoPadding") }
    override fun engineGetBlockSize() = delegate.blockSize
    override fun engineGetOutputSize(inputLen: Int) = delegate.getOutputSize(inputLen)
    override fun engineGetIV(): ByteArray = delegate.iv
    override fun engineGetParameters(): AlgorithmParameters = delegate.parameters
    override fun engineInit(opmode: Int, key: Key, random: SecureRandom?) {
        delegate.init(opmode, key, random)
        initialized()
    }
    override fun engineInit(opmode: Int, key: Key, params: AlgorithmParameterSpec?, random: SecureRandom?) {
        delegate.init(opmode, key, params, random)
        initialized()
    }
    override fun engineInit(opmode: Int, key: Key, params: AlgorithmParameters?, random: SecureRandom?) {
        delegate.init(opmode, key, params, random)
        initialized()
    }
    override fun engineUpdateAAD(input: ByteArray, offset: Int, length: Int) {
        gate.requireAuthenticated(this, "aad")
        delegate.updateAAD(input, offset, length)
        gate.afterAad?.invoke()
    }
    override fun engineUpdateAAD(input: ByteBuffer) {
        gate.requireAuthenticated(this, "aad")
        delegate.updateAAD(input)
        gate.afterAad?.invoke()
    }
    override fun engineUpdate(input: ByteArray, offset: Int, length: Int): ByteArray? {
        gate.requireAuthenticated(this, "update")
        return delegate.update(input, offset, length)
    }
    override fun engineUpdate(input: ByteArray, offset: Int, length: Int, output: ByteArray, outputOffset: Int): Int {
        gate.requireAuthenticated(this, "update")
        return delegate.update(input, offset, length, output, outputOffset)
    }
    override fun engineDoFinal(input: ByteArray?, offset: Int, length: Int): ByteArray {
        gate.requireAuthenticated(this, "final")
        return if (input == null) delegate.doFinal() else delegate.doFinal(input, offset, length)
    }
    override fun engineDoFinal(input: ByteArray?, offset: Int, length: Int, output: ByteArray, outputOffset: Int): Int {
        gate.requireAuthenticated(this, "final")
        return if (input == null) delegate.doFinal(output, outputOffset)
            else delegate.doFinal(input, offset, length, output, outputOffset)
    }
}

class VaultCipherAuthenticationTest {
    @get:Rule val temporary = TemporaryFolder()

    private inner class Fixture {
        val keys = SyntheticVaultKeys().apply { observed = observed.copy(securityLevel = 1) }
        val native = SyntheticVaultNative()
        val blobs = jvmVaultBlobs(temporary.newFolder().toPath())
        val expectations = SyntheticVaultExpectations()
        val store = AndroidVaultStore(keys, blobs, native, expectations,
            AndroidVaultStorageGate().reserveOwner(), MemoryVaultPendingCreations())
        var now = 1L
        val lifetime = AndroidVaultLifetime { now }.also { it.resume() }
        val ticket = lifetime.reserve(100L)

        fun create() {
            store.prepareCreation(AndroidVaultProfile.TEE).use {
                it.confirmAndPersist(it.cipher, ByteArray(32), ByteArray(6), lifetime, ticket)
            }
        }
    }

    private fun withGate(body: (CipherAuthenticationGate) -> Unit) {
        val provider = object : Provider("VaultTestAuthGate", 1.0, "Synthetic authentication ordering probe") {
            init { put("Cipher.AES/GCM/NoPadding", AuthGatedVaultCipherSpi::class.java.name) }
        }
        val gate = CipherAuthenticationGate()
        CipherAuthenticationGate.current.set(gate)
        check(Security.insertProviderAt(provider, 1) == 1)
        try { body(gate) }
        catch (failure: Throwable) { throw AssertionError("Synthetic crypto event order: ${gate.events}", failure) }
        finally {
            Security.removeProvider(provider.name)
            CipherAuthenticationGate.current.remove()
        }
    }

    private fun fails(code: VaultFailureCode, body: () -> Unit): VaultFailure {
        try { body(); fail("Expected a fixed failure") }
        catch (failure: VaultFailure) { assertEquals(code, failure.code); return failure }
        error("Expected failure was not thrown")
    }

    @Test fun probeRejectsEveryDataOperationBeforeItsExactCipherIsAuthenticated() {
        withGate { gate ->
            for (operation in listOf("aad", "update", "final")) {
                val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                cipher.init(Cipher.ENCRYPT_MODE, javax.crypto.KeyGenerator.getInstance("AES").apply { init(256) }.generateKey())
                gate.bind(cipher)
                try {
                    when (operation) {
                        "aad" -> cipher.updateAAD(byteArrayOf(1))
                        "update" -> cipher.update(byteArrayOf(1))
                        else -> cipher.doFinal(byteArrayOf(1))
                    }
                    fail("Unauthenticated data operation accepted")
                } catch (_: ProviderException) {
                    assertEquals("blocked-$operation", gate.events.last())
                }
                gate.authenticate(cipher)
                cipher.updateAAD(byteArrayOf(1))
                assertEquals(17, cipher.doFinal(byteArrayOf(1)).size)
            }
        }
    }

    @Test fun creationAuthenticatesBeforeAadAndBeforeObtainingPlaintext() {
        val f = Fixture()
        withGate { gate ->
            f.store.prepareCreation(AndroidVaultProfile.TEE).use { creation ->
                assertEquals(listOf("init"), gate.events)
                assertEquals(0, f.native.confirmations)
                gate.bind(creation.cipher)
                gate.authenticate(creation.cipher)
                f.native.afterConfirmation = { assertEquals(listOf("init", "authenticate", "aad"), gate.events) }
                creation.confirmAndPersist(creation.cipher, ByteArray(32), ByteArray(6), f.lifetime, f.ticket)
                assertEquals(listOf("init", "authenticate", "aad", "final"), gate.events)
                assertTrue(f.blobs.contains())
                assertEquals(0, f.keys.deleted)
            }
        }
        f.store.prepareRoundForTest(ByteArray(32) { 1 }).use { read ->
            assertArrayEquals(syntheticRoundResponse(), read.finish(read.cipher, f.lifetime, f.ticket))
        }
        assertTrue(f.native.secretReferences.all { bytes -> bytes.all { it == 0.toByte() } })
    }

    @Test fun readAuthenticatesBeforeAadAndFinalWithoutReinitializingCipher() {
        val f = Fixture().also { it.create() }
        withGate { gate ->
            f.store.prepareRoundForTest(ByteArray(32) { 1 }).use { read ->
                assertEquals(listOf("init"), gate.events)
                gate.bind(read.cipher)
                gate.authenticate(read.cipher)
                assertArrayEquals(syntheticRoundResponse(), read.finish(read.cipher, f.lifetime, f.ticket))
                assertEquals(listOf("init", "authenticate", "aad", "final"), gate.events)
                fails(VaultFailureCode.CANCELLED) { read.finish(read.cipher, f.lifetime, f.ticket) }
                assertEquals(listOf("init", "authenticate", "aad", "final"), gate.events)
            }
        }
        assertEquals(1, f.native.signatures)
        assertTrue(f.native.secretReferences.all { bytes -> bytes.all { it == 0.toByte() } })
    }

    @Test fun creationDenialAndWrongCipherDoNotReachAadOrNativePlaintext() {
        for (wrongCipher in listOf(false, true)) {
            val f = Fixture()
            withGate { gate ->
                f.store.prepareCreation(AndroidVaultProfile.TEE).use { creation ->
                    gate.bind(creation.cipher)
                    gate.authenticate(creation.cipher)
                    val substituted = if (wrongCipher) Cipher.getInstance("AES/GCM/NoPadding", "SunJCE") else null
                    fails(VaultFailureCode.DENIED) {
                        creation.confirmAndPersist(substituted, ByteArray(32), ByteArray(6), f.lifetime, f.ticket)
                    }
                    assertEquals(listOf("init", "authenticate"), gate.events)
                }
                assertEquals(0, f.native.confirmations)
                assertFalse(f.blobs.contains())
                assertNull(f.keys.current)
                assertEquals(1, f.keys.deleted)
            }
        }
    }

    @Test fun readDenialAndWrongCipherDoNotReachAadOrSigning() {
        for (wrongCipher in listOf(false, true)) {
            val f = Fixture().also { it.create() }
            withGate { gate ->
                f.store.prepareRoundForTest(ByteArray(32) { 1 }).use { read ->
                    gate.bind(read.cipher)
                    gate.authenticate(read.cipher)
                    val substituted = if (wrongCipher) Cipher.getInstance("AES/GCM/NoPadding", "SunJCE") else null
                    fails(VaultFailureCode.DENIED) { read.finish(substituted, f.lifetime, f.ticket) }
                    assertEquals(listOf("init", "authenticate"), gate.events)
                }
                assertEquals(0, f.native.signatures)
                assertEquals(0, f.keys.deleted)
                assertTrue(f.blobs.contains())
            }
        }
    }

    @Test fun expiredOrBackgroundCreationNeverAddsAadOrObtainsPlaintext() {
        for (expired in listOf(true, false)) {
            val f = Fixture()
            withGate { gate ->
                f.store.prepareCreation(AndroidVaultProfile.TEE).use { creation ->
                    gate.bind(creation.cipher)
                    gate.authenticate(creation.cipher)
                    if (expired) f.now = 101 else f.lifetime.background()
                    fails(if (expired) VaultFailureCode.EXPIRED else VaultFailureCode.CANCELLED) {
                        creation.confirmAndPersist(creation.cipher, ByteArray(32), ByteArray(6), f.lifetime, f.ticket)
                    }
                    assertEquals(listOf("init", "authenticate"), gate.events)
                }
                assertEquals(0, f.native.confirmations)
                assertEquals(1, f.keys.deleted)
            }
        }
    }

    @Test fun expiredOrBackgroundReadNeverAddsAadOrSigns() {
        for (expired in listOf(true, false)) {
            val f = Fixture().also { it.create() }
            withGate { gate ->
                f.store.prepareRoundForTest(ByteArray(32) { 1 }).use { read ->
                    gate.bind(read.cipher)
                    gate.authenticate(read.cipher)
                    if (expired) f.now = 101 else f.lifetime.background()
                    fails(if (expired) VaultFailureCode.EXPIRED else VaultFailureCode.CANCELLED) {
                        read.finish(read.cipher, f.lifetime, f.ticket)
                    }
                    assertEquals(listOf("init", "authenticate"), gate.events)
                }
                assertEquals(0, f.native.signatures)
                assertEquals(0, f.keys.deleted)
            }
        }
    }

    @Test fun authenticatedAadFailureRollsBackCreationWithoutObtainingPlaintext() {
        val f = Fixture()
        withGate { gate ->
            f.store.prepareCreation(AndroidVaultProfile.TEE).use { creation ->
                gate.bind(creation.cipher)
                gate.authenticate(creation.cipher)
                gate.rejectAuthenticatedAad = true
                val failure = fails(VaultFailureCode.UNAVAILABLE) {
                    creation.confirmAndPersist(creation.cipher, ByteArray(32), ByteArray(6), f.lifetime, f.ticket)
                }
                assertEquals(mapOf("version" to 1, "phase" to "android-encrypt-aad", "reason" to "crypto"), failure.diagnostic?.wire())
                assertEquals(listOf("init", "authenticate", "aad"), gate.events)
            }
            assertEquals(0, f.native.confirmations)
            assertNull(f.keys.current)
            assertEquals(1, f.keys.deleted)
            assertFalse(f.blobs.contains())
        }
    }

    @Test fun authenticatedAadFailurePreservesCommittedCustodyWithoutSigning() {
        val f = Fixture().also { it.create() }
        val original = f.blobs.read()
        withGate { gate ->
            f.store.prepareRoundForTest(ByteArray(32) { 1 }).use { read ->
                gate.bind(read.cipher)
                gate.authenticate(read.cipher)
                gate.rejectAuthenticatedAad = true
                val failure = fails(VaultFailureCode.UNAVAILABLE) { read.finish(read.cipher, f.lifetime, f.ticket) }
                assertEquals(mapOf("version" to 1, "phase" to "android-decrypt-aad", "reason" to "crypto"), failure.diagnostic?.wire())
                assertEquals(listOf("init", "authenticate", "aad"), gate.events)
            }
            assertEquals(0, f.native.signatures)
            assertEquals(0, f.keys.deleted)
            assertArrayEquals(original, f.blobs.read())
        }
    }

    @Test fun failedCreationCleanupKeepsTheFirstCryptoStageAndStillFailsClosed() {
        val f = Fixture()
        withGate { gate ->
            val creation = f.store.prepareCreation(AndroidVaultProfile.TEE)
            gate.bind(creation.cipher)
            gate.authenticate(creation.cipher)
            gate.rejectAuthenticatedAad = true
            f.keys.cleanupFails = true
            val failure = fails(VaultFailureCode.STORAGE) {
                creation.confirmAndPersist(creation.cipher, ByteArray(32), ByteArray(6), f.lifetime, f.ticket)
            }
            assertEquals(mapOf("version" to 1, "phase" to "android-encrypt-aad", "reason" to "crypto"), failure.diagnostic?.wire())
            assertEquals(0, f.native.confirmations)
            assertNotNull(f.keys.current)
            assertFalse(f.blobs.contains())
            fails(VaultFailureCode.STORAGE) { f.store.prepareCreation(AndroidVaultProfile.TEE) }
        }
    }

    @Test fun expiryDuringAuthenticatedAadCannotObtainOrDecryptPlaintext() {
        val creating = Fixture()
        withGate { gate ->
            creating.store.prepareCreation(AndroidVaultProfile.TEE).use { creation ->
                gate.bind(creation.cipher)
                gate.authenticate(creation.cipher)
                gate.afterAad = { creating.now = 101 }
                fails(VaultFailureCode.EXPIRED) {
                    creation.confirmAndPersist(creation.cipher, ByteArray(32), ByteArray(6), creating.lifetime, creating.ticket)
                }
                assertEquals(listOf("init", "authenticate", "aad"), gate.events)
                assertEquals(0, creating.native.confirmations)
            }
        }
        val reading = Fixture().also { it.create() }
        withGate { gate ->
            reading.store.prepareRoundForTest(ByteArray(32) { 1 }).use { read ->
                gate.bind(read.cipher)
                gate.authenticate(read.cipher)
                gate.afterAad = { reading.now = 101 }
                fails(VaultFailureCode.EXPIRED) { read.finish(read.cipher, reading.lifetime, reading.ticket) }
                assertEquals(listOf("init", "authenticate", "aad"), gate.events)
                assertEquals(0, reading.native.signatures)
            }
        }
    }

    @Test fun initializationFailureHasItsOwnPhaseAndRollsBackOnlyNewCustody() {
        val creating = Fixture()
        creating.keys.beforeGenerate = { throw ProviderException("Synthetic key generation rejection") }
        withGate { gate ->
            val failure = fails(VaultFailureCode.UNAVAILABLE) { creating.store.prepareCreation(AndroidVaultProfile.TEE) }
            assertEquals("android-encrypt-init", failure.diagnostic?.wire()?.get("phase"))
            assertEquals(0, creating.native.confirmations)
            assertNull(creating.keys.current)
            assertEquals(0, creating.keys.deleted)
            assertTrue(gate.events.isEmpty())
        }
        val reading = Fixture().also { it.create() }
        val original = reading.blobs.read()
        reading.keys.beforeLoad = { throw ProviderException("Synthetic key loading rejection") }
        withGate { gate ->
            val failure = fails(VaultFailureCode.UNAVAILABLE) { reading.store.prepareRoundForTest(ByteArray(32) { 1 }) }
            assertEquals("android-decrypt-init", failure.diagnostic?.wire()?.get("phase"))
            assertEquals(0, reading.native.signatures)
            assertEquals(0, reading.keys.deleted)
            assertArrayEquals(original, reading.blobs.read())
            assertTrue(gate.events.isEmpty())
        }
    }

    @Test fun finalFailureKeepsItsPhaseWipesPlaintextAndNeverPublishes() {
        val f = Fixture()
        withGate { gate ->
            f.store.prepareCreation(AndroidVaultProfile.TEE).use { creation ->
                gate.bind(creation.cipher)
                gate.authenticate(creation.cipher)
                gate.rejectFinal = true
                val failure = fails(VaultFailureCode.UNAVAILABLE) {
                    creation.confirmAndPersist(creation.cipher, ByteArray(32), ByteArray(6), f.lifetime, f.ticket)
                }
                assertEquals("android-encrypt-final", failure.diagnostic?.wire()?.get("phase"))
                assertEquals(listOf("init", "authenticate", "aad", "final"), gate.events)
            }
        }
        assertEquals(1, f.native.confirmations)
        assertTrue(f.native.secretReferences.all { bytes -> bytes.all { it == 0.toByte() } })
        assertFalse(f.blobs.contains())
        assertEquals(1, f.keys.deleted)

        val reading = Fixture().also { it.create() }
        withGate { gate ->
            reading.store.prepareRoundForTest(ByteArray(32) { 1 }).use { read ->
                gate.bind(read.cipher)
                gate.authenticate(read.cipher)
                gate.rejectFinal = true
                val failure = fails(VaultFailureCode.UNAVAILABLE) { read.finish(read.cipher, reading.lifetime, reading.ticket) }
                assertEquals("android-decrypt-final", failure.diagnostic?.wire()?.get("phase"))
            }
        }
        assertEquals(0, reading.native.signatures)
        assertEquals(0, reading.keys.deleted)
    }
}
