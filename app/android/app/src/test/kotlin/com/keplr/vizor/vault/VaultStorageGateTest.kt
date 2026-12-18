package com.keplr.vizor.vault

import java.nio.file.Path
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

private fun AndroidVaultStore.prepareRoundForTest(lease: ByteArray) =
    prepareRoundSigning(lease, ByteArray(32) { 0x55 }, onPublished = {})


class VaultStorageGateTest {
    @Test fun retirementJoinRequiresEachExactNativeReceiptAndActualRootChildDrain() {
        for (failEnd in listOf(false, true)) {
            val gate = AndroidVaultStorageGate(); val root = gate.reserveOwner(); val child = root.acquireUse()
            val work = TestPrivateWork(); val effects = PrivateWorkEffects { work }
            val parent = effects.bind(PrivateWorkCode.CREDENTIAL, root, { it() }, {}, { root.close() })!!
            val operation = effects.begin(PrivateWorkCode.CREDENTIAL) {}!!
            assertTrue(effects.ownsRoot(root)); assertTrue(effects.hasLiveWork)
            work.retirements[parent.ticket] = PrivateWorkRetirement.LOCK
            work.retirements[operation.ticket] = PrivateWorkRetirement.LOCK
            work.failEnd = failEnd
            var joined: Boolean? = null
            effects.applyRetirementsAndJoin { joined = it }
            assertNull(joined); assertFalse(effects.hasLiveWork)
            operation.end(confirmed = true)
            assertNull(joined)
            child.close()
            assertEquals(!failEnd, joined)
            assertFalse(effects.hasWork); assertFalse(effects.ownsRoot(root))
        }
    }

    @Test fun terminalReceiptWaitsForEveryExactChildAndIsDeliveredOnlyOnce() {
        val gate = AndroidVaultStorageGate()
        val owner = gate.reserveOwner()
        val first = owner.acquireUse(); val second = owner.acquireUse()
        val receipts = mutableListOf<Boolean>()
        owner.whenDrained(receipts::add)
        owner.close(); first.close(); owner.close()
        assertTrue(receipts.isEmpty())
        second.close(); second.close(); owner.close()
        assertEquals(listOf(true), receipts)
        var late: Boolean? = null
        owner.whenDrained { late = it }
        assertEquals(true, late)
        gate.reserveOwner().close()
    }

    @Test fun abandonedRootKeepsItsChildDebtAndReportsUncertainDrain() {
        val gate = AndroidVaultStorageGate()
        val owner = gate.reserveOwner(); val child = owner.acquireUse()
        var receipt: Boolean? = null
        owner.whenDrained { receipt = it }
        owner.abandon()
        assertNull(receipt)
        assertTrue(gate.hasCleanupFault)
        child.close()
        assertEquals(false, receipt)
    }

    @Test fun rustRetirementCannotEndWorkBeforeThePhysicalRootDrains() {
        val gate = AndroidVaultStorageGate()
        val owner = gate.reserveOwner(); val child = owner.acquireUse()
        val work = TestPrivateWork()
        val effects = PrivateWorkEffects { work }
        val registration = effects.bind(PrivateWorkCode.UNIFIED_SCAN, owner, { it() }, { fail("Clean drain") }) { owner.close() }!!
        assertSame(registration, owner.privateWork)
        assertEquals(PrivateWorkCode.UNIFIED_SCAN, registration.kind)
        assertNull(effects.bind(PrivateWorkCode.SIGNING_ROUND, owner, { it() }, {}, {}))
        work.retirements[registration.ticket] = PrivateWorkRetirement.BACKGROUND
        effects.applyRetirements()
        assertEquals(setOf(registration.ticket), work.pending)
        child.close()
        assertTrue(work.pending.isEmpty())
        assertFalse(work.faulted)
    }

    @Test fun drainCallbackRunsOutsideTheGateAndCannotReleaseAReplacement() {
        val gate = AndroidVaultStorageGate()
        val original = gate.reserveOwner()
        val executor = java.util.concurrent.Executors.newSingleThreadExecutor()
        val done = java.util.concurrent.CountDownLatch(1)
        val successor = java.util.concurrent.atomic.AtomicReference<AndroidVaultStorageGate.Owner>()
        try {
            original.whenDrained {
                assertTrue(it)
                executor.execute { successor.set(gate.reserveOwner()); done.countDown() }
                assertTrue("Callback cannot hold the storage lock", done.await(2, java.util.concurrent.TimeUnit.SECONDS))
            }
            original.close()
            original.close()
            assertTrue(successor.get().isCurrent)
            successor.get().close()
        } finally { executor.shutdown() }
    }

    @get:Rule val temporary = TemporaryFolder()

    private class Fixture(path: Path) {
        val gate = AndroidVaultStorageGate()
        val keys = SyntheticVaultKeys()
        val native = SyntheticVaultNative()
        val expectations = SyntheticVaultExpectations()
        val blobs = jvmVaultBlobs(path)
        private var owner: AndroidVaultStorageGate.Owner? = null
        private fun root(): AndroidVaultStorageGate.Owner = owner?.takeIf { it.isCurrent }
            ?: gate.reserveOwner().also { owner = it }
        val first get() = AndroidVaultStore(keys, blobs, native, expectations, root())
        val second get() = AndroidVaultStore(keys, blobs, native, expectations, root())
        fun remove(): AndroidVaultStorageGate.Removal {
            owner?.close()
            owner = null
            return gate.reserveRemoval()
        }
        val lifetime = AndroidVaultLifetime().also { it.resume() }
        val ticket = lifetime.reserve()

        fun create() = first.prepareCreation(AndroidVaultProfile.STRONGBOX).use {
            it.confirmAndPersist(it.cipher, ByteArray(32), ByteArray(6), lifetime, ticket)
        }
    }

    private fun fixture() = Fixture(temporary.newFolder().toPath())
    private fun rejects(code: VaultFailureCode, body: () -> Unit) {
        try { body(); fail("Expected a stable custody rejection") }
        catch (failure: VaultFailure) { assertEquals(code, failure.code) }
    }

    @Test fun publicPresentationIdentitySurvivesCleanupFaultWithoutGrantingObservationOrCustody() {
        val gate = AndroidVaultStorageGate()
        val owner = gate.reserveOwner()
        val presentation = gate.presentationGeneration()
        assertNull(gate.observationTicket())
        owner.close()
        assertEquals(presentation, gate.presentationGeneration())
        val next = gate.reserveOwner()
        assertNotEquals(presentation, gate.presentationGeneration())
        val failurePresentation = gate.presentationGeneration()
        next.abandon()
        assertEquals(failurePresentation, gate.presentationGeneration())
        assertNull(gate.observationTicket())
        rejects(VaultFailureCode.STORAGE) { gate.acquireObservation() }
        rejects(VaultFailureCode.STORAGE) { gate.reserveOwner() }
    }

    @Test fun exactOwnerAloneCanAdmitProtectedChildren() {
        val gate = AndroidVaultStorageGate()
        val old = gate.reserveOwner()
        old.close()
        val current = gate.reserveOwner()
        rejects(VaultFailureCode.CANCELLED) { old.acquireUse() }
        rejects(VaultFailureCode.BUSY) { gate.reserveOwner() }
        rejects(VaultFailureCode.BUSY) { gate.acquireObservation() }
        rejects(VaultFailureCode.BUSY) { gate.reserveRemoval() }
        current.acquireUse().use { current.acquireUse().use { assertTrue(current.isCurrent) } }
        old.abandon()
        assertFalse(gate.hasCleanupFault)
        assertTrue(current.isCurrent)
        current.close()
        gate.reserveRemoval().close()
    }

    @Test fun rootCloseDrainsChildrenBeforeGrantingAReplacementOrRemoval() {
        val gate = AndroidVaultStorageGate()
        val root = gate.reserveOwner()
        val first = root.acquireUse()
        val second = root.acquireUse()
        root.close()
        assertFalse(root.isCurrent)
        assertTrue(gate.hasForeignOwner(null))
        rejects(VaultFailureCode.CANCELLED) { root.acquireUse() }
        rejects(VaultFailureCode.BUSY) { gate.reserveOwner() }
        first.close()
        rejects(VaultFailureCode.BUSY) { gate.reserveRemoval() }
        second.close()
        assertFalse(gate.hasForeignOwner(null))
        gate.reserveRemoval().close()
    }

    @Test fun exactAbandonmentPoisonsBeforeTheLastChildCanDrain() {
        val gate = AndroidVaultStorageGate()
        val root = gate.reserveOwner()
        val child = root.acquireUse()
        root.abandon()
        assertTrue(gate.hasCleanupFault)
        assertTrue(gate.hasForeignOwner(null))
        rejects(VaultFailureCode.STORAGE) { gate.reserveRemoval() }
        child.close()
        assertFalse(gate.hasForeignOwner(null))
        rejects(VaultFailureCode.STORAGE) { gate.reserveOwner() }
    }

    @Test fun coldBootstrapAuthenticationFailuresReleaseForExplicitRetryWithoutFault() {
        for (code in listOf(
            VaultFailureCode.CANCELLED,
            VaultFailureCode.DENIED,
            VaultFailureCode.EXPIRED,
        )) {
            val gate = AndroidVaultStorageGate()
            val owner = gate.reserveOwner()
            val outcome = Result.failure<Unit>(VaultFailure(code))
            if (verifiedCustodyCleanup(outcome, cleanupFault = false)) owner.close()
            else owner.abandon()

            assertFalse("$code must not latch a storage fault", gate.hasCleanupFault)
            gate.reserveOwner().close()
        }
    }

    @Test fun coldBootstrapStorageOrUnknownCleanupFailurePoisonsTheGate() {
        for (outcome in listOf(
            Result.failure<Unit>(VaultFailure(VaultFailureCode.STORAGE)),
            Result.failure<Unit>(IllegalStateException("unknown cleanup")),
        )) {
            val gate = AndroidVaultStorageGate()
            val owner = gate.reserveOwner()
            if (verifiedCustodyCleanup(outcome, cleanupFault = false)) owner.close()
            else owner.abandon()

            assertTrue(gate.hasCleanupFault)
            rejects(VaultFailureCode.STORAGE) { gate.reserveOwner() }
        }
        assertFalse(verifiedCustodyCleanup(Result.success(Unit), cleanupFault = true))
    }

    @Test fun finishedChildrenCannotPoisonTheirReplacementRoot() {
        val gate = AndroidVaultStorageGate()
        val old = gate.reserveOwner()
        val child = old.acquireUse()
        child.close()
        old.close()
        val replacement = gate.reserveOwner()
        child.block()
        old.abandon()
        assertFalse(gate.hasCleanupFault)
        assertTrue(replacement.isCurrent)
        replacement.close()
    }

    @Test fun publicObservationAndRootReservationInvalidateQueuedMetadata() {
        val gate = AndroidVaultStorageGate()
        val ticket = gate.observationTicket()!!
        val inspection = gate.acquireObservation()
        rejects(VaultFailureCode.BUSY) { gate.reserveOwner() }
        inspection.close()
        gate.reserveOwner().use {
            assertNull(gate.observationTicket())
            assertFalse(gate.isObservationCurrent(ticket))
        }
        assertFalse(gate.isObservationCurrent(ticket))
        assertTrue(gate.isObservationCurrent(gate.observationTicket()!!))
    }

    @Test fun reservationExcludesEveryPreparedUseAndCannotBeReleasedByAnOldTicket() {
        val f = fixture()
        val old = f.remove()
        rejects(VaultFailureCode.BUSY) { f.first.prepareCreation(AndroidVaultProfile.STRONGBOX) }
        rejects(VaultFailureCode.BUSY) { f.second.prepareRoundForTest(ByteArray(32) { 1 }) }
        rejects(VaultFailureCode.BUSY) { f.remove() }
        assertNull(f.keys.current)
        assertEquals(0, f.native.confirmations)
        old.close()
        val current = f.remove()
        old.close()
        old.block()
        rejects(VaultFailureCode.CANCELLED) { old.requireCurrent() }
        current.requireCurrent()
        rejects(VaultFailureCode.BUSY) { f.second.prepareRoundForTest(ByteArray(32) { 1 }) }
        current.close()
        f.create()
    }

    @Test fun preparedCreationBlocksRemovalUntilCancellationOrConfirmedCommitDrains() {
        val f = fixture()
        val pending = f.first.prepareCreation(AndroidVaultProfile.STRONGBOX)
        rejects(VaultFailureCode.BUSY) { f.remove() }
        pending.close()
        pending.close()
        assertNull(f.keys.current)
        f.remove().close()
        f.create()
        f.remove().close()
        assertNotNull(f.keys.current)
    }

    @Test fun preparedReadFromEitherStoreBlocksRemovalThroughUseAndExactCleanup() {
        val f = fixture()
        f.create()
        val first = f.first.prepareRoundForTest(ByteArray(32) { 1 })
        val second = f.second.prepareRoundForTest(ByteArray(32) { 1 })
        rejects(VaultFailureCode.BUSY) { f.remove() }
        first.finish(first.cipher, f.lifetime, f.ticket).fill(0)
        first.close()
        rejects(VaultFailureCode.BUSY) { f.remove() }
        second.finish(second.cipher, f.lifetime, f.ticket).fill(0)
        rejects(VaultFailureCode.BUSY) { f.remove() }
        second.close()
        assertEquals(2, f.native.signatures)
        f.remove().use { it.requireCurrent() }
    }

    @Test fun cleanPreparationAndNativeFailuresReleaseTheirUseAfterCleanup() {
        val f = fixture()
        f.keys.observed = f.keys.observed.copy(hardwareAuthentication = true)
        rejects(VaultFailureCode.UNAVAILABLE) { f.first.prepareCreation(AndroidVaultProfile.STRONGBOX) }
        assertNull(f.keys.current)
        f.remove().close()
        f.keys.observed = SyntheticVaultKeys.observation()
        f.create()
        f.native.signingStatus = 9
        val read = f.second.prepareRoundForTest(ByteArray(32) { 1 })
        rejects(VaultFailureCode.STORAGE) { read.finish(read.cipher, f.lifetime, f.ticket) }
        rejects(VaultFailureCode.BUSY) { f.remove() }
        read.close()
        f.remove().close()
    }

    @Test fun staleUseCannotFaultOrReleaseAReplacement() {
        val gate = AndroidVaultStorageGate()
        val old = gate.acquireObservation()
        old.close()
        val current = gate.acquireObservation()
        old.close()
        old.block()
        rejects(VaultFailureCode.BUSY) { gate.reserveRemoval() }
        current.close()
        gate.reserveRemoval().use { it.requireCurrent() }
    }

    @Test fun completedOrCancelledRemovalInvalidatesQueuedPublicInventoryWithoutAnAbaGap() {
        val gate = AndroidVaultStorageGate()
        val ticket = gate.observationTicket()!!
        assertTrue(gate.isObservationCurrent(ticket))
        val inspection = gate.acquireObservation()
        rejects(VaultFailureCode.BUSY) { gate.reserveRemoval() }
        assertTrue(gate.isObservationCurrent(ticket))
        inspection.close()
        gate.reserveRemoval().use {
            assertNull(gate.observationTicket())
            assertFalse(gate.isObservationCurrent(ticket))
        }
        assertFalse(gate.isObservationCurrent(ticket))
        assertTrue(gate.isObservationCurrent(gate.observationTicket()!!))
    }

    @Test fun concurrentLastCloseUseAndRemovalNeverAdmitOverlappingOwners() {
        val worker = Executors.newFixedThreadPool(2)
        try {
            repeat(80) {
                val gate = AndroidVaultStorageGate()
                val old = gate.acquireObservation()
                val start = CountDownLatch(1)
                val reserved = CountDownLatch(1)
                val release = CountDownLatch(1)
                val removal = worker.submit<Boolean> {
                    check(start.await(5, TimeUnit.SECONDS))
                    try {
                        gate.reserveRemoval().use {
                            reserved.countDown()
                            check(release.await(5, TimeUnit.SECONDS))
                        }
                        true
                    } catch (failure: VaultFailure) {
                        assertEquals(VaultFailureCode.BUSY, failure.code)
                        reserved.countDown()
                        false
                    }
                }
                start.countDown()
                old.close()
                assertTrue(reserved.await(5, TimeUnit.SECONDS))
                var admitted: AndroidVaultStorageGate.Use? = null
                var rejected = false
                try { admitted = gate.acquireObservation() }
                catch (failure: VaultFailure) { assertEquals(VaultFailureCode.BUSY, failure.code); rejected = true }
                release.countDown()
                val removalAdmitted = removal.get(5, TimeUnit.SECONDS)
                assertEquals(removalAdmitted, rejected)
                admitted?.close()
                gate.reserveRemoval().close()
            }
        } finally { worker.shutdownNow() }
    }

    @Test fun failedPreparationAndAuthenticationDenialReleaseOnlyTheirOwnUse() {
        val f = fixture()
        rejects(VaultFailureCode.CUSTODY_MISSING) { f.first.prepareRoundForTest(ByteArray(32) { 1 }) }
        f.remove().close()
        f.create()
        val read = f.second.prepareRoundForTest(ByteArray(32) { 1 })
        rejects(VaultFailureCode.DENIED) { read.finish(null, f.lifetime, f.ticket) }
        rejects(VaultFailureCode.BUSY) { f.remove() }
        read.close()
        read.close()
        f.remove().close()
        assertEquals(0, f.native.signatures)
    }

    @Test fun removalWaitsForRunningNativeUseEvenWhenCloseRacesIt() {
        val f = fixture()
        f.create()
        val entered = CountDownLatch(1)
        val drain = CountDownLatch(1)
        val closing = CountDownLatch(1)
        val worker = Executors.newFixedThreadPool(2)
        val read = f.first.prepareRoundForTest(ByteArray(32) { 1 })
        f.native.afterSigning = { entered.countDown(); check(drain.await(5, TimeUnit.SECONDS)) }
        try {
            val use = worker.submit { read.finish(read.cipher, f.lifetime, f.ticket).fill(0) }
            assertTrue(entered.await(5, TimeUnit.SECONDS))
            val close = worker.submit { closing.countDown(); read.close() }
            assertTrue(closing.await(5, TimeUnit.SECONDS))
            rejects(VaultFailureCode.BUSY) { f.remove() }
            assertFalse(close.isDone)
            drain.countDown()
            use.get(5, TimeUnit.SECONDS)
            close.get(5, TimeUnit.SECONDS)
            assertEquals(1, f.native.signatures)
            f.remove().close()
        } finally { drain.countDown(); worker.shutdownNow() }
    }

    @Test fun uncertainCreationCleanupBlocksOtherStoresInsteadOfGrantingRemoval() {
        val f = fixture()
        val creation = f.first.prepareCreation(AndroidVaultProfile.STRONGBOX)
        f.keys.cleanupNoop = true
        rejects(VaultFailureCode.STORAGE) { creation.close() }
        rejects(VaultFailureCode.STORAGE) { f.remove() }
        rejects(VaultFailureCode.STORAGE) { f.second.prepareRoundForTest(ByteArray(32) { 1 }) }
        assertNotNull(f.keys.current)
    }
}
