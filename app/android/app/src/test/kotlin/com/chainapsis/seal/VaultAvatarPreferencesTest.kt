package com.chainapsis.seal

import java.nio.file.Files
import java.security.MessageDigest
import java.security.SecureRandom
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class VaultAvatarPreferencesTest {
    @get:Rule val temporary = TemporaryFolder()
    private fun path() = temporary.root.toPath().resolve("presentation")
    private fun store() = AndroidVaultPresentationStore(path())
    private fun fails(body: () -> Unit) {
        try { body(); fail("Expected presentation rejection") } catch (_: VaultPresentationStorageException) { }
    }

    @Test fun allBundledChoicesSurviveReopenWithoutChangingOtherRecords() {
        val store = store()
        val identity = store.bindFresh(VaultSetupMetadata(VaultSetupOrigin.CREATED, "2026-10"))
        store.writeName(identity, "My account")
        store.enableQrAutoClose()
        val originals = listOf("identity.v1", "account-name.v1", "setup-metadata.v1", "qr-auto-close.v1")
            .associateWith { Files.readAllBytes(path().resolve(it)) }
        assertNull(store.readAvatar(identity))
        for (id in VaultAvatarId.entries.map { it.wire }) {
            assertEquals(id, store.writeAvatar(identity, id))
            val reopened = store()
            assertEquals(id, reopened.readAvatar(reopened.openExisting()!!))
            assertEquals(74, Files.size(path().resolve("account-avatar")))
            originals.forEach { (name, bytes) -> assertArrayEquals(bytes, Files.readAllBytes(path().resolve(name))) }
        }
        assertFalse(Files.exists(path().resolve("account-avatar.v1")))
        assertFalse(Files.exists(path().resolve("testnet")))
        assertFalse(Files.list(path()).use { files -> files.anyMatch { it.fileName.toString().endsWith(".tmp") } })
    }

    @Test fun unknownIdCannotCreateOrReplaceAnAvatar() {
        val store = store(); val identity = store.bindFresh()
        for (id in listOf("", "00", "16", "pine", "../01", "https://example.com/01", "01\u0000")) {
            try { store.writeAvatar(identity, id); fail("Invalid ID accepted") } catch (_: IllegalArgumentException) { }
            assertNull(store.readAvatar(identity))
        }
    }

    @Test fun unlistedBoundedIdsAreAbsentWithoutRewritingUntilExplicitSave() {
        val store = store(); val identity = store.bindFresh()
        store.writeName(identity, "Public account")
        val name = Files.readAllBytes(path().resolve("account-name.v1"))
        val avatar = path().resolve("account-avatar")
        for (raw in listOf("x", "16", "next", "future-x")) {
            val body = "VZAVATR1".encodeToByteArray() + identity.generation + raw.encodeToByteArray()
            val record = body + MessageDigest.getInstance("SHA-256").digest(body)
            Files.write(avatar, record)
            assertNull(store.readAvatar(identity))
            assertNull(store().readAvatar(identity))
            assertArrayEquals(record, Files.readAllBytes(avatar))
            assertArrayEquals(name, Files.readAllBytes(path().resolve("account-name.v1")))
            assertEquals("15", store.writeAvatar(identity, "15"))
            assertEquals("15", store.readAvatar(identity))
            assertEquals(74, Files.size(avatar))
        }
    }

    @Test fun replacementRevokesOldIdentityBeforeAnyAvatarAccess() {
        val store = store(); val first = store.bindFresh(); store.writeAvatar(first, "01")
        val second = store.bindFresh()
        assertNull(store.readAvatar(second))
        fails { store.readAvatar(first) }
        fails { store.writeAvatar(first, "03") }
        assertNull(store.readAvatar(second))
        store.writeAvatar(second, "06")
        assertEquals("06", store.readAvatar(second))
    }

    @Test fun failedAvatarUnlinkCannotBlockFreshBindingOrClearOrReattach() {
        for (throwFailure in listOf(false, true)) {
            val directory = temporary.newFolder().toPath().resolve("presentation")
            val initial = AndroidVaultPresentationStore(directory)
            val first = initial.bindFresh(); initial.writeAvatar(first, "03")
            val avatar = directory.resolve("account-avatar")
            val failing = AndroidVaultPresentationStore(directory, SecureRandom()) { entry ->
                if (entry == avatar) {
                    if (throwFailure) throw java.io.IOException("Controlled avatar unlink failure")
                    false
                } else Files.deleteIfExists(entry)
            }
            val second = failing.bindFresh()
            assertTrue(Files.exists(avatar))
            assertNull(failing.readAvatar(second))
            fails { failing.readAvatar(first) }
            failing.clear()
            assertNull(failing.openExisting())
            assertTrue(Files.exists(avatar))
            fails { failing.writeAvatar(second, "06") }
            val third = failing.bindFresh()
            assertNull(failing.readAvatar(third))
            assertEquals("05", failing.writeAvatar(third, "05"))
        }
    }

    @Test fun ordinaryClearRemovesAvatar() {
        val store = store(); val identity = store.bindFresh(); store.writeAvatar(identity, "04")
        store.clear()
        assertNull(store.openExisting())
        assertEquals(0L, Files.list(path()).use { it.count() })
    }

    @Test fun malformedAndOversizedFilesStayPresentationFailures() {
        val store = store(); val identity = store.bindFresh()
        val avatar = path().resolve("account-avatar")
        for (bytes in listOf(byteArrayOf(), ByteArray(75), ByteArray(81), ByteArray(1024 * 1024))) {
            Files.write(avatar, bytes)
            fails { store.readAvatar(identity) }
        }
        fails { store.writeAvatar(identity, "01") }
        assertNotNull(store.openExisting())
    }

    @Test fun tamperingAndNonAsciiIdsAreRejected() {
        val store = store(); val identity = store.bindFresh(); store.writeAvatar(identity, "01")
        val avatar = path().resolve("account-avatar")
        val valid = Files.readAllBytes(avatar)
        Files.write(avatar, valid.copyOf().also { it[44] = (it[44].toInt() xor 1).toByte() })
        fails { store.readAvatar(identity) }
        val body = valid.copyOfRange(0, valid.size - 32)
        body[40] = 0xff.toByte()
        Files.write(avatar, body + MessageDigest.getInstance("SHA-256").digest(body))
        fails { store.readAvatar(identity) }
        assertEquals("15", store.writeAvatar(identity, "15"))
    }

    @Test fun linksAndDirectoriesCannotBeReadOrOverwritten() {
        val store = store(); val identity = store.bindFresh()
        val avatar = path().resolve("account-avatar")
        val target = temporary.root.toPath().resolve("unowned")
        Files.write(target, byteArrayOf(7))
        Files.createSymbolicLink(avatar, target)
        fails { store.readAvatar(identity) }; fails { store.writeAvatar(identity, "01") }
        assertArrayEquals(byteArrayOf(7), Files.readAllBytes(target))
        Files.delete(avatar); Files.createSymbolicLink(avatar, target.resolveSibling("absent"))
        fails { store.readAvatar(identity) }; fails { store.writeAvatar(identity, "01") }
        Files.delete(avatar); Files.createDirectory(avatar)
        fails { store.readAvatar(identity) }; fails { store.writeAvatar(identity, "01") }
        assertTrue(Files.isDirectory(avatar))
    }

    @Test fun symlinkedPresentationRootCannotExposeAvatar() {
        val outside = temporary.newFolder().toPath()
        val store = AndroidVaultPresentationStore(outside)
        val identity = store.bindFresh(); store.writeAvatar(identity, "01")
        Files.createSymbolicLink(path(), outside)
        fails { store().readAvatar(identity) }; fails { store().writeAvatar(identity, "03") }
        assertEquals("01", store.readAvatar(identity))
    }
}
