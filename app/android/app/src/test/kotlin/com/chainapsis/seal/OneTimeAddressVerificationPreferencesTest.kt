package com.chainapsis.seal

import java.nio.file.Files
import java.nio.file.Path
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class OneTimeAddressVerificationPreferencesTest {
    @get:Rule val temporary = TemporaryFolder()

    private fun path(): Path = temporary.root.toPath().resolve("presentation")
    private fun store(): AndroidVaultPresentationStore = AndroidVaultPresentationStore(path())

    @Test fun missingPreferenceDefaultsOff() {
        assertFalse(store().readOneTimeAddressVerification())
        assertFalse(Files.exists(path()))
    }

    @Test fun trueAndFalsePersistAcrossFreshStoreInstancesAndWalletClear() {
        val initial = store()
        assertTrue(initial.writeOneTimeAddressVerification(true))
        assertTrue(store().readOneTimeAddressVerification())

        initial.bindFresh()
        initial.clear()
        assertTrue(store().readOneTimeAddressVerification())

        assertFalse(store().writeOneTimeAddressVerification(false))
        assertFalse(store().readOneTimeAddressVerification())
        assertArrayEquals(
            "VZOTAV1\u0000".encodeToByteArray(),
            Files.readAllBytes(path().resolve("one-time-address-verification")),
        )
        assertFalse(Files.list(path()).use { files -> files.anyMatch { it.fileName.toString().endsWith(".tmp") } })
    }

    @Test fun malformedAndTruncatedRecordsFailClosed() {
        Files.createDirectories(path())
        val record = path().resolve("one-time-address-verification")
        for (bytes in listOf(
            byteArrayOf(),
            "VZOTAV1".encodeToByteArray(),
            "VZOTAV1\u0002".encodeToByteArray(),
            "WRONG!!\u0001".encodeToByteArray(),
            "VZOTAV1\u0001extra".encodeToByteArray(),
        )) {
            Files.write(record, bytes)
            assertStorageFailure { store().readOneTimeAddressVerification() }
            assertFalse(readForAdmission(store()))
        }
    }

    @Test fun linksDirectoriesAndStorageFailuresFailClosedWithoutOverwritingTargets() {
        Files.createDirectories(path())
        val record = path().resolve("one-time-address-verification")
        val outside = temporary.root.toPath().resolve("outside")
        Files.write(outside, "VZOTAV1\u0001".encodeToByteArray())
        Files.createSymbolicLink(record, outside)
        assertStorageFailure { store().readOneTimeAddressVerification() }
        assertStorageFailure { store().writeOneTimeAddressVerification(false) }
        assertArrayEquals("VZOTAV1\u0001".encodeToByteArray(), Files.readAllBytes(outside))
        assertFalse(readForAdmission(store()))

        Files.delete(record)
        Files.createDirectory(record)
        assertStorageFailure { store().readOneTimeAddressVerification() }
        assertStorageFailure { store().writeOneTimeAddressVerification(true) }
        assertFalse(readForAdmission(store()))

        val blockedRoot = temporary.root.toPath().resolve("blocked-presentation")
        Files.write(blockedRoot, byteArrayOf(1))
        val blocked = AndroidVaultPresentationStore(blockedRoot)
        assertStorageFailure { blocked.readOneTimeAddressVerification() }
        assertStorageFailure { blocked.writeOneTimeAddressVerification(true) }
        assertFalse(readForAdmission(blocked))
    }

    @Test fun writesPreserveUnrelatedPresentationMetadata() {
        val initial = store()
        val identity = initial.bindFresh(VaultSetupMetadata(VaultSetupOrigin.CREATED, "2026-10"))
        initial.writeName(identity, "My account")
        initial.writeAvatar(identity, "03")
        initial.enableQrAutoClose()
        val unrelated = listOf(
            "identity.v1",
            "account-name.v1",
            "setup-metadata.v1",
            "account-avatar",
            "qr-auto-close.v1",
        ).associateWith { Files.readAllBytes(path().resolve(it)) }

        assertTrue(initial.writeOneTimeAddressVerification(true))
        assertFalse(initial.writeOneTimeAddressVerification(false))

        unrelated.forEach { (name, bytes) ->
            assertArrayEquals(bytes, Files.readAllBytes(path().resolve(name)))
        }
        val reopened = store()
        assertFalse(reopened.readOneTimeAddressVerification())
        assertEquals("My account", reopened.readName(reopened.openExisting()!!))
    }

    private fun readForAdmission(store: AndroidVaultPresentationStore): Boolean = try {
        store.readOneTimeAddressVerification()
    } catch (_: VaultPresentationStorageException) {
        false
    }

    private fun assertStorageFailure(body: () -> Unit) {
        try {
            body()
            fail("Expected presentation storage failure")
        } catch (_: VaultPresentationStorageException) { }
    }
}
