package com.keplr.vizor.vault

import java.nio.file.Files
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class QrAutoClosePreferenceTransactionTest {
    @get:Rule val temporary = TemporaryFolder()

    @Test fun preferenceDefaultsOffAndPersistsCanonicalOn() {
        val directory = temporary.root.toPath().resolve("presentation")
        val store = AndroidVaultPresentationStore(directory)
        assertEquals(QrAutoClosePreferenceObservation.OFF, store.readQrAutoClosePreference())

        val enabled = store.enableQrAutoClose()
        assertTrue(enabled is QrAutoClosePreferenceCommit.Committed)
        assertArrayEquals(
            "VZQRAUTO1".encodeToByteArray(),
            Files.readAllBytes(directory.resolve("qr-auto-close.v1")),
        )
        assertEquals(QrAutoClosePreferenceObservation.ON, store.readQrAutoClosePreference())
        assertFalse(Files.exists(directory.resolve("identity.v1")))
    }

    @Test fun malformedRecordRemainsConservativeAndRetryable() {
        val directory = temporary.root.toPath().resolve("presentation")
        Files.createDirectories(directory)
        Files.write(directory.resolve("qr-auto-close.v1"), "wrong".encodeToByteArray())
        val store = AndroidVaultPresentationStore(directory)

        assertEquals(QrAutoClosePreferenceObservation.UNAVAILABLE, store.readQrAutoClosePreference())
        assertTrue(store.disableQrAutoClose() is QrAutoClosePreferenceCommit.Unresolved)
    }

    @Test fun disableCommitsWithoutAnyAuthenticationHandoff() {
        val store = FakePreferenceStore(QrAutoClosePreferenceObservation.ON)
        val main = ImmediateMain()
        val published = mutableListOf<QrAutoClosePolicyPublication>()
        val coordinator = QrAutoClosePreferenceTransactionCoordinator(
            store = store,
            main = main,
            isIntentCurrent = { true },
            publish = published::add,
        )
        val initial = coordinator.read()
        var result: QrAutoCloseTransactionResult? = null

        coordinator.set(ID, false, initial.revision, 7) { result = it }

        assertEquals(QrAutoCloseTransactionOutcome.COMMITTED, result?.outcome)
        assertEquals(false, result?.publication?.enabled)
        assertEquals(1, store.disableCalls)
        assertEquals(2, published.size)
    }

    @Test fun staleDisableIntentCannotCommit() {
        val store = FakePreferenceStore(QrAutoClosePreferenceObservation.ON)
        val coordinator = QrAutoClosePreferenceTransactionCoordinator(
            store = store,
            main = ImmediateMain(),
            isIntentCurrent = { false },
            publish = {},
        )
        val initial = coordinator.read()
        var result: QrAutoCloseTransactionResult? = null

        coordinator.set(ID, false, initial.revision, 7) { result = it }

        assertEquals(QrAutoCloseTransactionOutcome.CANCELLED, result?.outcome)
        assertEquals(0, store.disableCalls)
    }

    private class ImmediateMain : QrAutoCloseMainExecutor {
        override fun requireMain() = Unit
        override fun main(body: () -> Unit) = body()
        override fun timeout(milliseconds: Long, body: () -> Unit) = AutoCloseable {}
    }

    private class FakePreferenceStore(
        var observation: QrAutoClosePreferenceObservation,
    ) : QrAutoClosePreferenceStore {
        var disableCalls = 0
        override fun readQrAutoClosePreference() = observation
        override fun enableQrAutoClose(): QrAutoClosePreferenceCommit {
            observation = QrAutoClosePreferenceObservation.ON
            return QrAutoClosePreferenceCommit.Committed(
                observation,
                QrAutoCloseCommitDurability.CONFIRMED,
            )
        }
        override fun disableQrAutoClose(): QrAutoClosePreferenceCommit {
            disableCalls++
            observation = QrAutoClosePreferenceObservation.OFF
            return QrAutoClosePreferenceCommit.Committed(
                observation,
                QrAutoCloseCommitDurability.CONFIRMED,
            )
        }
    }

    private companion object {
        const val ID = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    }
}
