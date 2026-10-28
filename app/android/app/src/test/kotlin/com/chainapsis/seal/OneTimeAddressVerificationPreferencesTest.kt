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
        val store = store()
        assertFalse(store.readOneTimeAddressVerification())
        assertStorageFailure { store.writeOneTimeAddressVerification(true) }
        assertStorageFailure { store.commitOneTimeAddressVerificationMutation() }
        assertFalse(Files.exists(path()))
    }

    @Test fun trueAndFalsePersistAcrossFreshStoreInstancesAndWalletClear() {
        val initial = store()
        initial.beginOneTimeAddressVerificationMutation()
        assertTrue(initial.writeOneTimeAddressVerification(true))
        assertEquals(
            QrAutoCloseCommitDurability.CONFIRMED,
            initial.commitOneTimeAddressVerificationMutation(),
        )
        assertTrue(store().readOneTimeAddressVerification())

        initial.bindFresh()
        initial.clear()
        assertTrue(store().readOneTimeAddressVerification())

        val disabling = store()
        disabling.beginOneTimeAddressVerificationMutation()
        assertFalse(disabling.writeOneTimeAddressVerification(false))
        assertEquals(
            QrAutoCloseCommitDurability.CONFIRMED,
            disabling.commitOneTimeAddressVerificationMutation(),
        )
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
        store().beginOneTimeAddressVerificationMutation()
        assertStorageFailure { store().writeOneTimeAddressVerification(false) }
        assertArrayEquals("VZOTAV1\u0001".encodeToByteArray(), Files.readAllBytes(outside))
        assertFalse(readForAdmission(store()))

        Files.delete(path().resolve("one-time-address-verification.pending"))
        Files.delete(record)
        Files.createDirectory(record)
        assertStorageFailure { store().readOneTimeAddressVerification() }
        store().beginOneTimeAddressVerificationMutation()
        assertStorageFailure { store().writeOneTimeAddressVerification(true) }
        assertFalse(readForAdmission(store()))

        val blockedRoot = temporary.root.toPath().resolve("blocked-presentation")
        Files.write(blockedRoot, byteArrayOf(1))
        val blocked = AndroidVaultPresentationStore(blockedRoot)
        assertStorageFailure { blocked.readOneTimeAddressVerification() }
        assertStorageFailure { blocked.beginOneTimeAddressVerificationMutation() }
        assertStorageFailure { blocked.writeOneTimeAddressVerification(true) }
        assertFalse(readForAdmission(blocked))
    }

    @Test fun pendingMutationAlwaysMakesColdReadsFailClosedOff() {
        val store = store()
        store.beginOneTimeAddressVerificationMutation()
        assertTrue(store.writeOneTimeAddressVerification(true))
        assertStorageFailure { store.readOneTimeAddressVerification() }
        assertFalse(readForAdmission(store()))
        assertFalse(readForAdmission(this.store()))

        // A user-initiated retry may replace the pending transaction.
        store.beginOneTimeAddressVerificationMutation()
        assertFalse(store.writeOneTimeAddressVerification(false))
        assertEquals(
            QrAutoCloseCommitDurability.CONFIRMED,
            store.commitOneTimeAddressVerificationMutation(),
        )
        assertFalse(this.store().readOneTimeAddressVerification())
    }

    @Test fun valueSyncFailureAndFailedRollbackKeepColdReadsOff() {
        store().run {
            beginOneTimeAddressVerificationMutation()
            writeOneTimeAddressVerification(false)
            commitOneTimeAddressVerificationMutation()
        }
        var fault: OneTimeAddressVerificationStoreFaultPoint? =
            OneTimeAddressVerificationStoreFaultPoint.BEFORE_VALUE_DIRECTORY_SYNC
        val failing = AndroidVaultPresentationStore(path(), oneTimeAddressVerificationFault = {
            if (it == fault) error("controlled $it")
        })
        failing.beginOneTimeAddressVerificationMutation()
        assertStorageFailure { failing.writeOneTimeAddressVerification(true) }

        fault = OneTimeAddressVerificationStoreFaultPoint.BEFORE_VALUE_RENAME
        assertStorageFailure { failing.writeOneTimeAddressVerification(false) }
        assertFalse(readForAdmission(failing))
        assertFalse(readForAdmission(store()))
    }

    @Test fun pendingWriteFailureAndNativePublicationFailureRemainOffUntilExplicitRetry() {
        var fault: OneTimeAddressVerificationStoreFaultPoint? =
            OneTimeAddressVerificationStoreFaultPoint.BEFORE_PENDING_DIRECTORY_SYNC
        val failing = AndroidVaultPresentationStore(path(), oneTimeAddressVerificationFault = {
            if (it == fault) error("controlled $it")
        })
        assertStorageFailure { failing.beginOneTimeAddressVerificationMutation() }
        assertFalse(readForAdmission(store()))

        fault = null
        failing.beginOneTimeAddressVerificationMutation()
        failing.writeOneTimeAddressVerification(true)
        // Simulate requested native policy publication failing before commit.
        assertFalse(readForAdmission(store()))

        failing.beginOneTimeAddressVerificationMutation()
        failing.writeOneTimeAddressVerification(false)
        assertEquals(
            QrAutoCloseCommitDurability.CONFIRMED,
            failing.commitOneTimeAddressVerificationMutation(),
        )
        assertFalse(store().readOneTimeAddressVerification())
    }

    @Test fun pendingUnlinkFailureIsUncommittedButPostUnlinkFailureIsUncertain() {
        for (point in listOf(
            OneTimeAddressVerificationStoreFaultPoint.BEFORE_PENDING_UNLINK,
            OneTimeAddressVerificationStoreFaultPoint.AFTER_PENDING_UNLINK,
            OneTimeAddressVerificationStoreFaultPoint.BEFORE_COMMIT_DIRECTORY_SYNC,
        )) {
            val directory = temporary.newFolder().toPath().resolve("presentation")
            var fault = true
            val failing = AndroidVaultPresentationStore(
                directory,
                oneTimeAddressVerificationFault = {
                    if (fault && it == point) error("controlled $it")
                },
            )
            failing.beginOneTimeAddressVerificationMutation()
            failing.writeOneTimeAddressVerification(true)

            if (point == OneTimeAddressVerificationStoreFaultPoint.BEFORE_PENDING_UNLINK) {
                assertStorageFailure { failing.commitOneTimeAddressVerificationMutation() }
                assertTrue(Files.exists(directory.resolve("one-time-address-verification.pending")))
                assertFalse(readForAdmission(AndroidVaultPresentationStore(directory)))
            } else {
                assertEquals(
                    QrAutoCloseCommitDurability.UNCERTAIN,
                    failing.commitOneTimeAddressVerificationMutation(),
                )
                assertFalse(Files.exists(directory.resolve("one-time-address-verification.pending")))
                assertTrue(AndroidVaultPresentationStore(directory).readOneTimeAddressVerification())
            }
            fault = false
        }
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

        initial.beginOneTimeAddressVerificationMutation()
        assertTrue(initial.writeOneTimeAddressVerification(true))
        assertEquals(
            QrAutoCloseCommitDurability.CONFIRMED,
            initial.commitOneTimeAddressVerificationMutation(),
        )
        initial.beginOneTimeAddressVerificationMutation()
        assertFalse(initial.writeOneTimeAddressVerification(false))
        assertEquals(
            QrAutoCloseCommitDurability.CONFIRMED,
            initial.commitOneTimeAddressVerificationMutation(),
        )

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
