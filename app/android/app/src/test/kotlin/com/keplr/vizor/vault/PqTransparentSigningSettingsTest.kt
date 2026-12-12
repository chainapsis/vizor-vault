package com.keplr.vizor.vault

import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.assertThrows
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** Only what differs from the one-time setting; the shared contract is covered by its suites. */
class PqTransparentSigningSettingsTest {
    @get:Rule val temporary = TemporaryFolder()
    private val pq = ExperimentalPreference.PQ_TRANSPARENT_SIGNING
    private val oneTime = ExperimentalPreference.ONE_TIME_ADDRESS_VERIFICATION
    private val directory by lazy { temporary.root.toPath().resolve("presentation") }
    private val presentation by lazy { AndroidVaultPresentationStore(directory) }
    private val publications = mutableListOf<Int>()

    private fun settings() = ExperimentalSettings(
        object : ExperimentalPreferenceStore {
            override fun read() = presentation.readExperimental(pq)
            override fun begin() = presentation.beginExperimentalMutation(pq)
            override fun write(enabled: Boolean) = presentation.writeExperimental(pq, enabled)
            override fun commit() = presentation.commitExperimentalMutation(pq)
        },
        AndroidRustAdmission(), { true }, VaultFailureCode.PQ_TRANSPARENT_SIGNING_SETTING_UNAVAILABLE,
    ) { publications += it; 0 }

    @Test fun defaultsOffAndPersistsOnlyItsOwnRecord() {
        val settings = settings()
        assertFalse(settings.read())
        assertTrue(settings.set(true))
        assertEquals(listOf(0, 0, 1), publications)
        assertEquals("VZPQSG1\u0001", Files.readAllBytes(directory.resolve("pq-transparent-signing")).decodeToString())
        assertEquals(listOf("pq-transparent-signing"), Files.list(directory).use { files ->
            files.map { it.fileName.toString() }.toArray().toList()
        })
        assertFalse(presentation.readExperimental(oneTime))
    }

    @Test fun aFailedStartupPublicationIsRetriedBeforeTheNextRequest() {
        var nativeStatus = 9
        val stored = object : ExperimentalPreferenceStore {
            override fun read() = true
            override fun begin() = Unit
            override fun write(enabled: Boolean) = true
            override fun commit() = PresentationCommitDurability.CONFIRMED
        }
        val postQuantum = ExperimentalSettings(stored, AndroidRustAdmission(), { true },
            VaultFailureCode.PQ_TRANSPARENT_SIGNING_SETTING_UNAVAILABLE) { publications += it; nativeStatus }
        val oneTime = ExperimentalSettings(stored, AndroidRustAdmission(), { true },
            VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_SETTING_UNAVAILABLE) { 0 }
        // Startup: the stored ON cannot reach Rust, so Rust stays OFF.
        assertFalse(postQuantum.bootstrap())
        assertEquals(listOf(1), publications)
        // The next request publishes it again instead of waiting for a settings read.
        nativeStatus = 0
        assertTrue(experimentalSettingsAdmitStart(oneTime, postQuantum))
        assertEquals(listOf(1, 1), publications)
        assertTrue(postQuantum.read())
    }

    @Test fun eachPendingMarkerBlocksOnlyItsOwnSetting() {
        presentation.beginExperimentalMutation(pq)
        assertEquals("VZPQSGP1", Files.readAllBytes(directory.resolve("pq-transparent-signing.pending")).decodeToString())
        assertFalse(presentation.readExperimental(oneTime))
        val failure = assertThrows(VaultFailure::class.java) { settings().read() }
        assertEquals(VaultFailureCode.PQ_TRANSPARENT_SIGNING_SETTING_UNAVAILABLE, failure.code)

        presentation.commitExperimentalMutation(pq)
        presentation.beginExperimentalMutation(oneTime)
        assertFalse(settings().read())
        assertThrows(VaultPresentationStorageException::class.java) { presentation.readExperimental(oneTime) }
    }
}
