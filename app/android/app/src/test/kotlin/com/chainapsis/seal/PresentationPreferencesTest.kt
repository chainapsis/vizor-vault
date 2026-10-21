package com.chainapsis.seal

import java.nio.file.Files
import java.security.SecureRandom
import java.time.Clock
import java.time.Instant
import java.time.ZoneId
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class PresentationPreferencesTest {
    @get:Rule val temporary = TemporaryFolder()

    @Test fun testnetContainerPrecedesItsVaultDirectoryAndRejectsSymlinks() {
        val root = temporary.newFolder("network-container").toPath()
        VaultNamespace.prepareContainer(root, VaultNetwork.MAINNET)
        assertFalse(Files.exists(root.resolve("testnet")))
        VaultNamespace.prepareContainer(root, VaultNetwork.TESTNET)
        VaultNamespace.prepareContainer(root, VaultNetwork.TESTNET)
        val child = VaultNamespace.directory(root, "vault-v1", VaultNetwork.TESTNET)
        Files.createDirectory(child)
        assertTrue(Files.isDirectory(child))
        val other = temporary.newFolder("network-symlink").toPath()
        val outside = temporary.newFolder("outside").toPath()
        Files.createSymbolicLink(other.resolve("testnet"), outside)
        try {
            VaultNamespace.prepareContainer(other, VaultNetwork.TESTNET)
            fail("A symlink cannot become the namespace container")
        } catch (failure: VaultFailure) { assertEquals(VaultFailureCode.STORAGE, failure.code) }
        assertFalse(Files.exists(outside.resolve("vault-v1")))
    }

    @Test fun networkNamespacesKeepMainnetPathsAndIsolateMetadataRemoval() {
        val root = temporary.newFolder("network-presentation").toPath()
        val mainPath = VaultNamespace.directory(root, "vault-presentation-v1", VaultNetwork.MAINNET)
        val testPath = VaultNamespace.directory(root, "vault-presentation-v1", VaultNetwork.TESTNET)
        assertEquals(root.resolve("vault-presentation-v1"), mainPath)
        assertEquals(root.resolve("testnet/vault-presentation-v1"), testPath)
        val main = AndroidVaultPresentationStore(mainPath)
        val test = AndroidVaultPresentationStore(testPath)
        val mainIdentity = main.bindFresh(VaultNetwork.MAINNET, VaultSetupMetadata(VaultSetupOrigin.CREATED, "2026-10"))
        val testIdentity = test.bindFresh(VaultNetwork.TESTNET, VaultSetupMetadata(VaultSetupOrigin.RESTORED, "2026-09"))
        main.writeName(mainIdentity, "Main wallet")
        test.writeName(testIdentity, "Test wallet")
        test.clear()
        assertEquals("Main wallet", main.readName(mainIdentity))
        assertEquals("2026-10", main.readSetup(mainIdentity)?.month)
        assertNull(test.openExisting(VaultNetwork.TESTNET))
    }


    @Test fun accountNameAcceptsBoundedVisibleNfcAndEmptyClear() {
        assertEquals("Vault One", VaultAccountName.canonical("Vault One"))
        assertEquals("", VaultAccountName.canonical(""))
        assertNull(VaultAccountName.canonical(" padded "))
        assertNull(VaultAccountName.canonical("line\nbreak"))
        assertNull(VaultAccountName.canonical("left\u202Eright"))
        assertNull(VaultAccountName.canonical("e\u0301"))
        assertNull(VaultAccountName.canonical("a".repeat(129)))
    }

    @Test fun channelRequestsRequireExactKeysAndRuntimeTypes() {
        val id = "a".repeat(64)
        assertTrue(PresentationRequest.read(mapOf("version" to 1)))
        assertFalse(PresentationRequest.read(mapOf("version" to true)))
        assertFalse(PresentationRequest.read(mapOf("version" to 1, "extra" to 1)))
        assertEquals("Local", PresentationRequest.write(mapOf("version" to 1, "name" to "Local")))
        assertNull(PresentationRequest.write(mapOf("version" to 1, "name" to "Local", "approved" to true)))
        assertEquals(id to true, PresentationRequest.beginQr(mapOf("version" to 1, "id" to id, "boostBrightness" to true)))
        assertNull(PresentationRequest.beginQr(mapOf("version" to 1, "id" to id, "boostBrightness" to 1)))
    }

    @Test fun freshBindingMakesInterruptedOldAliasUnusable() {
        val store = AndroidVaultPresentationStore(temporary.root.toPath().resolve("presentation"), seededRandom())
        val first = store.bindFresh(VaultNetwork.TESTNET)
        assertEquals("First", store.writeName(first, "First"))
        val second = store.bindFresh(VaultNetwork.TESTNET)
        assertNull(store.readName(second))
        assertFails { store.readName(first) }
    }

    @Test fun restoredSetupSurvivesRestartWithoutChangingNetwork() {
        val root = temporary.root.toPath().resolve("presentation")
        val store = AndroidVaultPresentationStore(root, seededRandom())
        val testnet = store.bindFresh(
            VaultNetwork.TESTNET,
            VaultSetupMetadata(VaultSetupOrigin.RESTORED, "2026-09"),
        )
        val reopened = AndroidVaultPresentationStore(root, seededRandom())
        val existing = reopened.openExisting(VaultNetwork.TESTNET)!!
        assertArrayEquals(testnet.generation, existing.generation)
        assertEquals(VaultSetupMetadata(VaultSetupOrigin.RESTORED, "2026-09"), reopened.readSetup(existing))
        assertNull(reopened.openExisting(VaultNetwork.MAINNET))
        assertEquals(VaultSetupMetadata(VaultSetupOrigin.RESTORED, "2026-09"), reopened.readSetup(existing))
    }

    @Test fun freshBindingWithoutMetadataIsUnknownAndClearRemovesAllRecords() {
        val root = temporary.root.toPath().resolve("presentation")
        val store = AndroidVaultPresentationStore(root, seededRandom())
        val identity = store.bindFresh(VaultNetwork.TESTNET)
        assertNull(store.readSetup(identity))
        store.writeName(identity, "Temporary")
        store.clear()
        assertNull(store.openExisting(VaultNetwork.TESTNET))
        assertEquals(0, Files.list(root).use { it.count() })
    }

    @Test fun setupUnlinkFailureCannotBlockClearOrReattachToFreshIdentity() {
        val root = temporary.root.toPath().resolve("presentation")
        val random = seededRandom()
        val initial = AndroidVaultPresentationStore(root, random)
        val previous = initial.bindFresh(
            VaultNetwork.TESTNET,
            VaultSetupMetadata(VaultSetupOrigin.RESTORED, "2026-09"),
        )
        assertEquals("Previous", initial.writeName(previous, "Previous"))
        val setup = root.resolve("setup-metadata.v1")
        val alias = root.resolve("account-name.v1")
        val failing = AndroidVaultPresentationStore(root, random) { path ->
            if (path == setup) throw java.io.IOException("controlled setup unlink failure")
            Files.deleteIfExists(path)
        }

        failing.clear()
        assertNull(failing.openExisting(VaultNetwork.TESTNET))
        assertFalse(Files.exists(alias))
        assertTrue(Files.exists(setup))

        val current = failing.bindFresh(VaultNetwork.TESTNET)
        assertFails { failing.readSetup(current) }
        assertFails { failing.readSetup(previous) }
        val replacement = failing.bindFresh(
            VaultNetwork.TESTNET,
            VaultSetupMetadata(VaultSetupOrigin.CREATED, "2026-10"),
        )
        assertEquals(
            VaultSetupMetadata(VaultSetupOrigin.CREATED, "2026-10"),
            failing.readSetup(replacement),
        )
    }

    @Test fun requiredIdentityAndAliasUnlinkFailuresRemainFatal() {
        for (blockedName in listOf("identity.v1", "account-name.v1")) {
            val root = temporary.newFolder().toPath().resolve("presentation")
            val initial = AndroidVaultPresentationStore(root, seededRandom())
            val identity = initial.bindFresh(
                VaultNetwork.TESTNET,
                VaultSetupMetadata(VaultSetupOrigin.CREATED, "2026-10"),
            )
            assertEquals("Bound", initial.writeName(identity, "Bound"))
            val blocked = root.resolve(blockedName)
            val failing = AndroidVaultPresentationStore(root, seededRandom()) { path ->
                if (path == blocked) throw java.io.IOException("controlled required unlink failure")
                Files.deleteIfExists(path)
            }

            try { failing.clear(); fail("Expected required $blockedName failure") }
            catch (_: java.io.IOException) { }
            if (blockedName == "identity.v1") {
                assertArrayEquals(identity.generation, failing.openExisting(VaultNetwork.TESTNET)!!.generation)
                assertEquals(
                    VaultSetupMetadata(VaultSetupOrigin.CREATED, "2026-10"),
                    failing.readSetup(identity),
                )
            } else {
                assertNull(failing.openExisting(VaultNetwork.TESTNET))
                assertTrue(Files.exists(blocked))
            }
        }
    }

    @Test fun setupMonthUsesLocalZoneAndRejectsInvalidValues() {
        val clock = Clock.fixed(Instant.parse("2025-12-31T15:30:00Z"), ZoneId.of("Asia/Seoul"))
        assertEquals("2026-01", VaultSetupMonth.local(clock))
        assertTrue(VaultSetupMonth.isCanonical("2026-01"))
        assertFalse(VaultSetupMonth.isCanonical("2026-13"))
        try { VaultSetupMetadata(VaultSetupOrigin.CREATED, "2026-1"); fail("Expected invalid month") }
        catch (_: IllegalArgumentException) {}
    }

    @Test fun optionalSetupWriteFailureDoesNotInvalidateCommittedIdentity() {
        val root = temporary.root.toPath().resolve("presentation")
        Files.createDirectories(root.resolve("setup-metadata.v1"))
        Files.write(root.resolve("setup-metadata.v1/blocked"), byteArrayOf(1))
        val store = AndroidVaultPresentationStore(root, seededRandom())

        try {
            store.bindFresh(
                VaultNetwork.TESTNET,
                VaultSetupMetadata(VaultSetupOrigin.CREATED, "2026-10"),
            )
            fail("Expected optional metadata write failure")
        } catch (_: Exception) {}

        assertNotNull(store.openExisting(VaultNetwork.TESTNET))
    }

    @Test fun clearRemovesIdentityAndAlias() {
        val root = temporary.root.toPath().resolve("presentation")
        val store = AndroidVaultPresentationStore(root, seededRandom())
        val identity = store.bindFresh(VaultNetwork.TESTNET)
        store.writeName(identity, "Temporary")
        store.clear()
        assertNull(store.openExisting(VaultNetwork.TESTNET))
        assertEquals(0, Files.list(root).use { it.count() })
    }

    @Test fun tamperedAliasFailsClosed() {
        val root = temporary.root.toPath().resolve("presentation")
        val store = AndroidVaultPresentationStore(root, seededRandom())
        val identity = store.bindFresh(VaultNetwork.TESTNET)
        store.writeName(identity, "Bound")
        val alias = root.resolve("account-name.v1")
        val bytes = Files.readAllBytes(alias).also { it[20] = (it[20].toInt() xor 1).toByte() }
        Files.write(alias, bytes)
        assertFails { store.readName(identity) }
    }

    @Test fun qrLeaseIsExactIdempotentAndStaleEndCannotRestoreReplacement() {
        val effects = FakeEffects()
        val controller = QrPresentationController(effects)
        val first = "a".repeat(64)
        val second = "b".repeat(64)
        assertTrue(controller.begin(first, true) { it == first })
        assertTrue(controller.begin(first, false) { it == first })
        assertEquals(1, effects.begins)
        assertFalse(controller.begin(second, true) { true })
        assertFalse(controller.end(second))
        assertEquals(0, effects.ends)
        assertTrue(controller.end(first))
        assertEquals(1, effects.ends)
        assertTrue(controller.begin(second, false) { true })
        assertFalse(controller.end(first))
        assertEquals(1, effects.ends)
        controller.revokeAll()
        assertEquals(2, effects.ends)
    }

    private class FakeEffects : QrPresentationEffects {
        var begins = 0
        var ends = 0
        override fun begin(boostBrightness: Boolean): QrPresentationEffects.Snapshot {
            begins++
            return QrPresentationEffects.Snapshot(false, -1f, if (boostBrightness) 1f else null)
        }
        override fun end(snapshot: QrPresentationEffects.Snapshot) { ends++ }
    }

    private fun seededRandom() = SecureRandom.getInstance("SHA1PRNG").apply { setSeed(byteArrayOf(1, 2, 3)) }
    private fun assertFails(block: () -> Unit) {
        try { block(); fail("Expected failure") } catch (_: VaultPresentationStorageException) {}
    }
}
