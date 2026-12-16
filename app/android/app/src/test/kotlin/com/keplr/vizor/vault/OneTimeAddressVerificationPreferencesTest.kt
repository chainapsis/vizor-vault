package com.keplr.vizor.vault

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
    private val preference = ExperimentalPreference.ONE_TIME_ADDRESS_VERIFICATION

    private fun path(): Path = temporary.root.toPath().resolve("presentation")
    private fun store(): AndroidVaultPresentationStore = AndroidVaultPresentationStore(path())

    @Test fun missingPreferenceDefaultsOff() {
        val store = store()
        assertFalse(store.readExperimental(preference))
        assertStorageFailure { store.writeExperimental(preference, true) }
        assertStorageFailure { store.commitExperimentalMutation(preference) }
        assertFalse(Files.exists(path()))
    }

    @Test fun trueAndFalsePersistAcrossFreshStoreInstances() {
        val initial = store()
        initial.beginExperimentalMutation(preference)
        assertTrue(initial.writeExperimental(preference, true))
        assertEquals(
            PresentationCommitDurability.CONFIRMED,
            initial.commitExperimentalMutation(preference),
        )
        assertTrue(store().readExperimental(preference))

        val disabling = store()
        disabling.beginExperimentalMutation(preference)
        assertFalse(disabling.writeExperimental(preference, false))
        assertEquals(
            PresentationCommitDurability.CONFIRMED,
            disabling.commitExperimentalMutation(preference),
        )
        assertFalse(store().readExperimental(preference))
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
            assertStorageFailure { store().readExperimental(preference) }
            assertFalse(readForAdmission(store()))
        }
    }

    @Test fun linksDirectoriesAndStorageFailuresFailClosedWithoutOverwritingTargets() {
        Files.createDirectories(path())
        val record = path().resolve("one-time-address-verification")
        val outside = temporary.root.toPath().resolve("outside")
        Files.write(outside, "VZOTAV1\u0001".encodeToByteArray())
        Files.createSymbolicLink(record, outside)
        assertStorageFailure { store().readExperimental(preference) }
        store().beginExperimentalMutation(preference)
        assertStorageFailure { store().writeExperimental(preference, false) }
        assertArrayEquals("VZOTAV1\u0001".encodeToByteArray(), Files.readAllBytes(outside))
        assertFalse(readForAdmission(store()))

        Files.delete(path().resolve("one-time-address-verification.pending"))
        Files.delete(record)
        Files.createDirectory(record)
        assertStorageFailure { store().readExperimental(preference) }
        store().beginExperimentalMutation(preference)
        assertStorageFailure { store().writeExperimental(preference, true) }
        assertFalse(readForAdmission(store()))

        val blockedRoot = temporary.root.toPath().resolve("blocked-presentation")
        Files.write(blockedRoot, byteArrayOf(1))
        val blocked = AndroidVaultPresentationStore(blockedRoot)
        assertStorageFailure { blocked.readExperimental(preference) }
        assertStorageFailure { blocked.beginExperimentalMutation(preference) }
        assertStorageFailure { blocked.writeExperimental(preference, true) }
        assertFalse(readForAdmission(blocked))
    }

    @Test fun pendingMutationAlwaysMakesColdReadsFailClosedOff() {
        val store = store()
        store.beginExperimentalMutation(preference)
        assertTrue(store.writeExperimental(preference, true))
        assertStorageFailure { store.readExperimental(preference) }
        assertFalse(readForAdmission(store()))
        assertFalse(readForAdmission(this.store()))

        // A user-initiated retry may replace the pending transaction.
        store.beginExperimentalMutation(preference)
        assertFalse(store.writeExperimental(preference, false))
        assertEquals(
            PresentationCommitDurability.CONFIRMED,
            store.commitExperimentalMutation(preference),
        )
        assertFalse(this.store().readExperimental(preference))
    }

    @Test fun writeMustReadBackTheExactValueBeforePublication() {
        for ((requested, replacement) in listOf(
            false to null, true to null, true to byteArrayOf(),
            true to (preference.magic + 0.toByte()), true to (preference.magic + 2.toByte()),
        )) {
            val directory = temporary.newFolder().toPath().resolve("presentation")
            val record = directory.resolve(preference.fileName)
            val store = AndroidVaultPresentationStore(directory, experimentalFault = { point ->
                if (point == ExperimentalPreferenceFaultPoint.BEFORE_VALUE_DIRECTORY_SYNC) {
                    if (replacement == null) Files.delete(record) else Files.write(record, replacement)
                }
            })
            store.beginExperimentalMutation(preference)
            assertStorageFailure { store.writeExperimental(preference, requested) }
            assertTrue(Files.exists(directory.resolve("${preference.fileName}.pending")))
            assertStorageFailure { AndroidVaultPresentationStore(directory).readExperimental(preference) }
        }
    }

    @Test fun valueSyncFailureAndFailedRollbackKeepColdReadsOff() {
        store().run {
            beginExperimentalMutation(preference)
            writeExperimental(preference, false)
            commitExperimentalMutation(preference)
        }
        var fault: ExperimentalPreferenceFaultPoint? =
            ExperimentalPreferenceFaultPoint.BEFORE_VALUE_DIRECTORY_SYNC
        val failing = AndroidVaultPresentationStore(path(), experimentalFault = {
            if (it == fault) error("controlled $it")
        })
        failing.beginExperimentalMutation(preference)
        assertStorageFailure { failing.writeExperimental(preference, true) }

        fault = ExperimentalPreferenceFaultPoint.BEFORE_VALUE_RENAME
        assertStorageFailure { failing.writeExperimental(preference, false) }
        assertFalse(readForAdmission(failing))
        assertFalse(readForAdmission(store()))
    }

    @Test fun pendingWriteFailureAndNativePublicationFailureRemainOffUntilExplicitRetry() {
        var fault: ExperimentalPreferenceFaultPoint? =
            ExperimentalPreferenceFaultPoint.BEFORE_PENDING_DIRECTORY_SYNC
        val failing = AndroidVaultPresentationStore(path(), experimentalFault = {
            if (it == fault) error("controlled $it")
        })
        assertStorageFailure { failing.beginExperimentalMutation(preference) }
        assertFalse(readForAdmission(store()))

        fault = null
        failing.beginExperimentalMutation(preference)
        failing.writeExperimental(preference, true)
        // Simulate requested native policy publication failing before commit.
        assertFalse(readForAdmission(store()))

        failing.beginExperimentalMutation(preference)
        failing.writeExperimental(preference, false)
        assertEquals(
            PresentationCommitDurability.CONFIRMED,
            failing.commitExperimentalMutation(preference),
        )
        assertFalse(store().readExperimental(preference))
    }

    @Test fun pendingUnlinkFailureIsUncommittedButPostUnlinkFailureIsUncertain() {
        for (point in listOf(
            ExperimentalPreferenceFaultPoint.BEFORE_PENDING_UNLINK,
            ExperimentalPreferenceFaultPoint.AFTER_PENDING_UNLINK,
            ExperimentalPreferenceFaultPoint.BEFORE_COMMIT_DIRECTORY_SYNC,
        )) {
            val directory = temporary.newFolder().toPath().resolve("presentation")
            var fault = true
            val failing = AndroidVaultPresentationStore(
                directory,
                experimentalFault = {
                    if (fault && it == point) error("controlled $it")
                },
            )
            failing.beginExperimentalMutation(preference)
            failing.writeExperimental(preference, true)

            if (point == ExperimentalPreferenceFaultPoint.BEFORE_PENDING_UNLINK) {
                assertStorageFailure { failing.commitExperimentalMutation(preference) }
                assertTrue(Files.exists(directory.resolve("one-time-address-verification.pending")))
                assertFalse(readForAdmission(AndroidVaultPresentationStore(directory)))
            } else {
                assertEquals(
                    PresentationCommitDurability.UNCERTAIN,
                    failing.commitExperimentalMutation(preference),
                )
                assertFalse(Files.exists(directory.resolve("one-time-address-verification.pending")))
                assertTrue(AndroidVaultPresentationStore(directory).readExperimental(preference))
            }
            fault = false
        }
    }

    @Test fun writesPreserveUnrelatedPresentationMetadata() {
        val initial = store()
        val sentinel = Files.createDirectories(path()).resolve("unrelated-public-fixture")
        Files.write(sentinel, byteArrayOf(1, 2, 3))
        initial.writeAutoLockDelay(60)
        val unrelated = listOf(
            "unrelated-public-fixture",
            "auto-lock.v1",
        ).associateWith { Files.readAllBytes(path().resolve(it)) }

        initial.beginExperimentalMutation(preference)
        assertTrue(initial.writeExperimental(preference, true))
        assertEquals(
            PresentationCommitDurability.CONFIRMED,
            initial.commitExperimentalMutation(preference),
        )
        initial.beginExperimentalMutation(preference)
        assertFalse(initial.writeExperimental(preference, false))
        assertEquals(
            PresentationCommitDurability.CONFIRMED,
            initial.commitExperimentalMutation(preference),
        )

        unrelated.forEach { (name, bytes) ->
            assertArrayEquals(bytes, Files.readAllBytes(path().resolve(name)))
        }
        val reopened = store()
        assertFalse(reopened.readExperimental(preference))
        assertArrayEquals(byteArrayOf(1, 2, 3), Files.readAllBytes(sentinel))
    }

    private fun readForAdmission(store: AndroidVaultPresentationStore): Boolean = try {
        store.readExperimental(preference)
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
