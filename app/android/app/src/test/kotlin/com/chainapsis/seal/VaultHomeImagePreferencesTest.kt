package com.chainapsis.seal

import java.nio.file.Files
import java.security.MessageDigest
import java.security.SecureRandom
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class VaultHomeImagePreferencesTest {
    @get:Rule val temporary = TemporaryFolder()
    private fun path() = temporary.root.toPath().resolve("presentation")
    private fun store() = AndroidVaultPresentationStore(path())
    private fun fails(body: () -> Unit) {
        try { body(); fail("Expected presentation rejection") } catch (_: VaultPresentationStorageException) { }
    }

    @Test fun everyChoiceSurvivesReopenWithoutChangingOtherPreferences() {
        val store = store()
        val identity = store.bindFresh(VaultSetupMetadata(VaultSetupOrigin.CREATED, "2026-10"))
        store.writeName(identity, "Public account"); store.writeAvatar(identity, "03"); store.enableQrAutoClose()
        val otherRecords = Files.list(path()).use { files -> files.toList() }
            .associateWith(Files::readAllBytes)
        assertEquals("letter", store.readHomeImage(identity))
        assertEquals(listOf("letter", "ronin", "dragon", "warden", "seer", "camp"), VaultHomeImageId.entries.map { it.wire })
        for (id in VaultHomeImageId.entries.map { it.wire }) {
            assertEquals(id, store.writeHomeImage(identity, id))
            val reopened = store()
            assertEquals(id, reopened.readHomeImage(reopened.openExisting()!!))
            assertEquals((72 + id.length).toLong(), Files.size(path().resolve("home-image")))
            otherRecords.forEach { (file, bytes) -> assertArrayEquals(bytes, Files.readAllBytes(file)) }
        }
        assertEquals(otherRecords.size + 1L, Files.list(path()).use { it.count() })
        assertFalse(Files.list(path()).use { files -> files.anyMatch { it.fileName.toString().endsWith(".tmp") } })
    }

    @Test fun freshCreatedRestoredAndReplacementGenerationsDefaultToLetter() {
        val store = store()
        var prior = store.bootstrapExisting()
        assertEquals("letter", store.readHomeImage(prior))
        for (origin in VaultSetupOrigin.entries) {
            store.writeHomeImage(prior, "dragon")
            val next = store.bindFresh(VaultSetupMetadata(origin, "2026-10"))
            assertEquals("letter", store.readHomeImage(next))
            fails { store.readHomeImage(prior) }; fails { store.writeHomeImage(prior, "camp") }
            prior = next
        }
        store.clear()
        assertNull(store.openExisting())
        assertEquals(0L, Files.list(path()).use { it.count() })
        assertEquals("letter", store.readHomeImage(store.bootstrapExisting()))
    }

    @Test fun failedUnlinkDoesNotReattachOrBlockNewGeneration() {
        for (throwFailure in listOf(false, true)) {
            val directory = temporary.newFolder().toPath().resolve("presentation")
            val store = AndroidVaultPresentationStore(directory)
            val first = store.bindFresh(); store.writeHomeImage(first, "ronin")
            val file = directory.resolve("home-image")
            val failing = AndroidVaultPresentationStore(directory, SecureRandom()) { entry ->
                if (entry == file) {
                    if (throwFailure) throw java.io.IOException("Controlled unlink failure")
                    false
                } else Files.deleteIfExists(entry)
            }
            val next = failing.bindFresh()
            assertTrue(Files.exists(file)); assertEquals("letter", failing.readHomeImage(next))
            fails { failing.readHomeImage(first) }; fails { failing.writeHomeImage(first, "seer") }
            failing.clear(); assertNull(failing.openExisting()); assertTrue(Files.exists(file))
            val restored = failing.bindFresh(VaultSetupMetadata(VaultSetupOrigin.RESTORED, "2026-10"))
            assertEquals("letter", failing.readHomeImage(restored))
            assertEquals("camp", failing.writeHomeImage(restored, "camp"))
            assertEquals("camp", failing.readHomeImage(restored))
        }
    }

    @Test fun unknownWritesCannotCreateOrReplaceAndUnknownRecordsFailClosed() {
        val store = store(); val identity = store.bindFresh()
        for (id in listOf("", "Letter", "next", "../ronin", "letter\u0000", "https://example.com/letter")) {
            try { store.writeHomeImage(identity, id); fail("Unknown ID accepted") } catch (_: IllegalArgumentException) { }
            assertEquals("letter", store.readHomeImage(identity))
        }
        store.writeHomeImage(identity, "seer")
        try { store.writeHomeImage(identity, "next"); fail("Unknown ID replaced selection") } catch (_: IllegalArgumentException) { }
        assertEquals("seer", store.readHomeImage(identity))
        val body = "VZHOMEI1".encodeToByteArray() + identity.generation + "future".encodeToByteArray()
        Files.write(path().resolve("home-image"), body + MessageDigest.getInstance("SHA-256").digest(body))
        fails { store.readHomeImage(identity) }
    }

    @Test fun malformedOversizedAndTamperedRecordsAreNotSilentlyDefaulted() {
        val store = store(); val identity = store.bindFresh(); store.writeHomeImage(identity, "warden")
        val file = path().resolve("home-image"); val valid = Files.readAllBytes(file)
        for (bytes in listOf(byteArrayOf(), ByteArray(75), ByteArray(79), ByteArray(1024 * 1024))) {
            Files.write(file, bytes)
            fails { store.readHomeImage(identity) }; fails { store.writeHomeImage(identity, "camp") }
            assertNotNull(store.openExisting())
        }
        Files.write(file, valid.copyOf().also { it[42] = (it[42].toInt() xor 1).toByte() })
        fails { store.readHomeImage(identity) }
        // As for avatar metadata, an explicit valid save may repair a bounded record.
        assertEquals("camp", store.writeHomeImage(identity, "camp"))
        assertEquals("camp", store.readHomeImage(identity))
    }

    @Test fun symbolicLinksDirectoriesAndLinkedRootCannotBeReadOrOverwritten() {
        val store = store(); val identity = store.bindFresh()
        val file = path().resolve("home-image"); val outside = temporary.root.toPath().resolve("unowned")
        Files.write(outside, byteArrayOf(7))
        for (target in listOf(outside, outside.resolveSibling("absent"))) {
            Files.createSymbolicLink(file, target)
            fails { store.readHomeImage(identity) }; fails { store.writeHomeImage(identity, "letter") }
            Files.delete(file)
        }
        assertArrayEquals(byteArrayOf(7), Files.readAllBytes(outside))
        Files.createDirectory(file)
        fails { store.readHomeImage(identity) }; fails { store.writeHomeImage(identity, "letter") }
        Files.delete(file)
        store.writeHomeImage(identity, "camp")
        val linked = temporary.root.toPath().resolve("linked")
        Files.createSymbolicLink(linked, path())
        val linkedStore = AndroidVaultPresentationStore(linked)
        fails { linkedStore.readHomeImage(identity) }; fails { linkedStore.writeHomeImage(identity, "seer") }
        assertEquals("camp", store.readHomeImage(identity))
    }
}
