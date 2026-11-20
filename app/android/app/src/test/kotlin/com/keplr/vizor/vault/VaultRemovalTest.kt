package com.keplr.vizor.vault

import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import org.junit.Assert.*
import org.junit.Test

class VaultRemovalTest {
    private class Fixture {
        val gate = AndroidVaultStorageGate()
        val events = mutableListOf<String>()
        var failure: String? = null
        var marker = true
        var ciphertext = true
        var key = true
        var deleteNoop = false
        var beforeCiphertext: (() -> Unit)? = null
        fun step(name: String) { events.add(name); if (failure == name) throw java.io.IOException() }
        val removal get() = removalFor(gate)
        fun removalFor(ownerGate: AndroidVaultStorageGate,
            finalize: () -> Boolean = { true }) = AndroidVaultRemoval(ownerGate, object : VaultRemovalKeys {
            override fun deleteFixed() { step("key-delete"); if (!deleteNoop) key = false }
            override fun requireAbsent() { step("key-absence"); if (key) throw java.io.IOException() }
        }, finalize) {
            step("files-open")
            object : VaultRemovalFiles {
                override fun removeCiphertext() { beforeCiphertext?.invoke(); step("ciphertext-delete"); check(marker); ciphertext = false }
                override fun requireCiphertextAbsent() { step("ciphertext-absence"); check(!ciphertext && marker) }
                override fun removeMarker() { step("marker-delete"); check(!ciphertext && !key && marker); marker = false }
                override fun requireEmpty() { step("files-absence"); check(!marker && !ciphertext) }
                override fun close() { step("files-close") }
            }
        }
        fun perform() { gate.reserveRemoval().use { removal.perform(it) } }
    }
    private fun rejects(code: VaultFailureCode, body: () -> Unit) {
        try { body(); fail("Expected a stable removal rejection") }
        catch (failure: VaultFailure) { assertEquals(code, failure.code) }
    }

    @Test fun fixedCustodyIsRemovedAndVerifiedBeforeExpectationAndFinalAbsence() {
        val f = Fixture()
        f.perform()
        assertEquals(listOf("files-open", "ciphertext-delete", "key-delete", "key-absence", "ciphertext-absence", "marker-delete", "files-absence", "key-absence", "files-close"), f.events)
        assertFalse(f.marker || f.key || f.ciphertext)
        assertFalse(f.gate.hasCleanupFault)
        f.gate.acquireObservation().close()
    }

    @Test fun everyFailureCutBlocksFutureUseAndNeverRemovesExpectationEarly() {
        for (cut in listOf("files-open", "ciphertext-delete", "key-delete", "key-absence", "ciphertext-absence", "marker-delete", "files-absence", "files-close")) {
            val f = Fixture()
            f.failure = cut
            rejects(VaultFailureCode.STORAGE) { f.perform() }
            assertTrue(f.gate.hasCleanupFault)
            assertEquals(cut !in listOf("files-absence", "files-close"), f.marker)
            rejects(VaultFailureCode.STORAGE) { f.gate.acquireObservation() }
            rejects(VaultFailureCode.STORAGE) { f.gate.reserveRemoval() }
            if (cut != "files-open") assertEquals("files-close", f.events.last())
        }
    }

    @Test fun deletionApiSuccessCannotSubstituteForVerifiedKeyAbsence() {
        val f = Fixture()
        f.deleteNoop = true
        rejects(VaultFailureCode.STORAGE) { f.perform() }
        assertTrue(f.key && f.marker)
        assertFalse(f.events.contains("marker-delete"))
    }

    @Test fun selectionFinalizesOnceOnlyAfterVerifiedRemovalAndSuccessfulFirstClose() {
        for (cut in listOf(null, "files-absence", "files-close")) {
            val f = Fixture()
            f.failure = cut
            var finalizations = 0
            val removal = f.removalFor(f.gate) {
                assertEquals("files-close", f.events.last())
                assertFalse(f.marker || f.ciphertext || f.key)
                finalizations += 1
                true
            }
            f.gate.reserveRemoval().use { reservation ->
                if (cut == null) {
                    removal.perform(reservation)
                    rejects(VaultFailureCode.STORAGE) { removal.perform(reservation) }
                } else {
                    rejects(VaultFailureCode.STORAGE) { removal.perform(reservation) }
                    assertTrue(f.gate.hasCleanupFault)
                }
            }
            assertEquals(if (cut == null) 1 else 0, finalizations)
        }
    }

    @Test fun failedSelectionFinalizationCannotConfirmRemovalOrReopenCustody() {
        val f = Fixture()
        val removal = f.removalFor(f.gate) { false }
        f.gate.reserveRemoval().use { reservation ->
            rejects(VaultFailureCode.STORAGE) { removal.perform(reservation) }
        }
        assertFalse(f.marker || f.ciphertext || f.key)
        assertTrue(f.gate.hasCleanupFault)
        rejects(VaultFailureCode.STORAGE) { f.gate.acquireObservation() }
    }

    @Test fun partialRemovalNeedsANewReservationAndExplicitRetryAfterProcessRestart() {
        val f = Fixture()
        f.failure = "ciphertext-absence"
        rejects(VaultFailureCode.STORAGE) { f.perform() }
        assertFalse(f.ciphertext || f.key)
        assertTrue(f.marker)
        f.failure = null
        rejects(VaultFailureCode.STORAGE) { f.perform() }
        val restarted = AndroidVaultStorageGate()
        restarted.reserveRemoval().use { f.removalFor(restarted).perform(it) }
        assertFalse(f.marker || f.ciphertext || f.key)
    }

    @Test fun cancellationBeforeCommitCannotOpenFilesOrFaultAReplacement() {
        val f = Fixture()
        val old = f.gate.reserveRemoval()
        old.close()
        val replacement = f.gate.reserveRemoval()
        rejects(VaultFailureCode.STORAGE) { f.removal.perform(old) }
        assertTrue(f.events.isEmpty())
        assertFalse(f.gate.hasCleanupFault)
        replacement.requireCurrent()
        replacement.close()
    }

    @Test fun lifecycleCloseCannotReleaseRemovalWhileIrreversibleWorkIsRunning() {
        val f = Fixture()
        val entered = CountDownLatch(1)
        val drain = CountDownLatch(1)
        f.beforeCiphertext = { entered.countDown(); check(drain.await(5, TimeUnit.SECONDS)) }
        val reservation = f.gate.reserveRemoval()
        val worker = Executors.newSingleThreadExecutor()
        try {
            val running = worker.submit { f.removal.perform(reservation) }
            assertTrue(entered.await(5, TimeUnit.SECONDS))
            reservation.close()
            assertTrue(f.gate.removalPending)
            rejects(VaultFailureCode.BUSY) { f.gate.acquireObservation() }
            rejects(VaultFailureCode.BUSY) { f.gate.reserveRemoval() }
            drain.countDown()
            running.get(5, TimeUnit.SECONDS)
            assertFalse(f.gate.removalPending)
            f.gate.acquireObservation().close()
        } finally { drain.countDown(); worker.shutdownNow() }
    }

    @Test fun irreversibleReservationIsOneUseEvenAfterSuccessfulWork() {
        val f = Fixture()
        val reservation = f.gate.reserveRemoval()
        f.removal.perform(reservation)
        val events = f.events.toList()
        rejects(VaultFailureCode.STORAGE) { f.removal.perform(reservation) }
        assertEquals(events, f.events)
        assertFalse(f.gate.hasCleanupFault)
        reservation.close()
    }

    @Test fun reservationFromAnotherGateCannotBypassProcessExclusion() {
        val f = Fixture()
        val activeUse = f.gate.acquireObservation()
        AndroidVaultStorageGate().reserveRemoval().use { other ->
            rejects(VaultFailureCode.STORAGE) { f.removal.perform(other) }
            other.requireCurrent()
        }
        assertTrue(f.events.isEmpty())
        assertTrue(f.key && f.marker && f.ciphertext)
        assertFalse(f.gate.hasCleanupFault)
        activeUse.close()
        f.perform()
    }
}
