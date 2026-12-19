package com.keplr.vizor.vault

import android.app.Activity
import android.os.Build
import android.security.keystore.KeyProperties
import java.lang.reflect.Proxy
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.StandardOpenOption.READ
import java.nio.file.attribute.PosixFilePermissions
import javax.crypto.Cipher
import javax.crypto.spec.SecretKeySpec
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class AndroidMultiWalletStoreTest {
    private lateinit var activityController: ActivityController<Activity>
    private lateinit var activity: Activity

    @Before
    fun setUp() {
        activityController = Robolectric.buildActivity(Activity::class.java).setup()
        activity = activityController.get()
    }

    @After
    fun tearDown() {
        activityController.pause().stop().destroy()
    }

    @Test
    fun startupRemovesOnlyAbandonedWalletTemporaryFilesWithoutChangingCommittedRecords() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        val document = fixture.files.document()!!
        val root = fixture.files.rootRecord()!!
        val directory = fixture.files.directory
        val temporary = directory.resolve(".wallet-12345678-1234-1234-1234-123456789abc.tmp")
        val unrelated = directory.resolve(".wallet-not-a-uuid.tmp")
        Files.write(unrelated, byteArrayOf(0x56))
        for (size in listOf(0, 1, 128, 1652)) {
            Files.write(temporary, ByteArray(size) { 0x5a })
            Files.setPosixFilePermissions(temporary, PosixFilePermissions.fromString("rw-------"))
            assertEquals(VaultInventoryState.LOCKED, fixture.cleanupInventory().state)
            assertFalse(Files.exists(temporary))
            assertArrayEquals(document, fixture.files.document())
            assertArrayEquals(root, fixture.files.rootRecord())
            assertArrayEquals(byteArrayOf(0x56), Files.readAllBytes(unrelated))
        }
        fixture.close()
    }

    @Test
    fun abandonedTemporaryCleanupFailureIsReadOnlyAndRetryable() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        val document = fixture.files.document()!!
        val temporary = fixture.files.directory.resolve(".wallet-12345678-1234-1234-1234-123456789abc.tmp")
        Files.write(temporary, byteArrayOf(0x56))
        Files.setPosixFilePermissions(temporary, PosixFilePermissions.fromString("rw-------"))
        fixture.replaceFiles(delete = { path ->
            if (path == temporary) throw java.io.IOException("Public fixture cleanup unavailable")
            Files.delete(path)
        })
        assertEquals(VaultInventoryState.UNAVAILABLE, fixture.cleanupInventory().state)
        assertTrue(Files.exists(temporary))
        assertArrayEquals(document, fixture.files.document())
        fixture.replaceFiles()
        assertEquals(VaultInventoryState.LOCKED, fixture.cleanupInventory().state)
        assertFalse(Files.exists(temporary))
        fixture.close()
    }

    @Test
    fun abandonedTemporaryLinksNeverFollowOrRemoveCommittedWalletData() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        val directory = fixture.files.directory
        val current = directory.resolve("wallets.bin")
        val document = Files.readAllBytes(current)
        val temporary = directory.resolve(".wallet-12345678-1234-1234-1234-123456789abc.tmp")
        Files.createSymbolicLink(temporary, current)
        assertEquals(VaultInventoryState.UNAVAILABLE, fixture.cleanupInventory().state)
        assertTrue(Files.isSymbolicLink(temporary))
        assertArrayEquals(document, Files.readAllBytes(current))
        Files.delete(temporary)
        Files.createLink(temporary, current)
        assertEquals(VaultInventoryState.UNAVAILABLE, fixture.cleanupInventory().state)
        assertTrue(Files.exists(temporary))
        assertArrayEquals(document, Files.readAllBytes(current))
        Files.delete(temporary)
        fixture.close()
    }

    @Test
    fun publicCapacityReadDistinguishesEmptyPartialAndFullStores() {
        val fixture = fixture()
        assertFalse(fixture.capacityReached())
        fixture.installRootAndDocument()

        fixture.wallet.capacityFull = false
        assertFalse(fixture.capacityReached())
        fixture.wallet.capacityFull = true
        assertTrue(fixture.capacityReached())

        assertEquals(2, fixture.wallet.capacityHintCalls)
        fixture.close()
    }

    @Test
    fun capacityUsesTheCurrentOwnerOnlyUntilRetirement() {
        fixture().use { fixture ->
            fixture.installRootAndDocument()
            fixture.wallet.capacityFull = true
            expect(VaultFailureCode.BUSY) { fixture.publicCapacityOnSameGate() }
            assertTrue(fixture.ownedCapacity())
            fixture.retireOwner()
            expect(VaultFailureCode.CANCELLED) { fixture.ownedCapacity() }
            assertTrue(fixture.publicCapacityOnSameGate())
            assertEquals(2, fixture.wallet.capacityHintCalls)
            fixture.assertReplacementOwnerAvailable()
        }
    }

    @Test
    fun additionTransferPollsItsDrainThenClaimIsSingleUse() {
        val fixture = fixture()
        fixture.wallet.additionBeginOutcomes.addAll(listOf(7, 0))
        fixture.wallet.beginAdditionTransfer(
            current = { true },
            now = { 1_000L },
            pause = {},
        )

        assertEquals(2, fixture.wallet.additionBeginCalls)
        fixture.wallet.claimAdditionRecovery()
        assertEquals(1, fixture.wallet.additionClaimCalls)
        expect(VaultFailureCode.CANCELLED) {
            fixture.wallet.claimAdditionRecovery()
        }
        assertEquals(2, fixture.wallet.additionClaimCalls)
        fixture.close()
    }

    @Test
    fun genericLockRevokesClaimedAdditionBeforeARecoveryRetry() {
        val fixture = fixture()
        fixture.wallet.beginAdditionTransfer(current = { true }, pause = {})
        fixture.wallet.claimAdditionRecovery()

        fixture.wallet.lockUntilSettled(current = { true }, pause = {})

        expect(VaultFailureCode.CANCELLED) {
            fixture.wallet.claimAdditionRecovery()
        }
        assertEquals(1, fixture.wallet.lockCount)
        fixture.close()
    }

    @Test
    fun checkpointFailureCancelsTheProductionReservationAndTheNextAttemptIsNotBusy() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        var failCheckpoint = true
        fixture.replaceFiles {
            if (failCheckpoint && it == WalletWriteStage.WRITTEN) {
                failCheckpoint = false
                throw java.io.IOException("checkpoint fault")
            }
        }

        expectAnyFailure { fixture.finishAction(kind = 1) }

        assertEquals(1, fixture.wallet.cancelCount)
        assertFalse(fixture.wallet.busy)
        val packet = fixture.finishAction(kind = 1)
        assertEquals(0, ByteBuffer.wrap(packet).int)
        packet.fill(0)
        fixture.close()
    }

    @Test
    fun counterOnlyReplacementUncertaintyUsesExactDocumentProofWithoutCustodyFault() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        val original = fixture.files.document()!!.copyOf()
        fixture.wallet.requireProofForCancel = true
        var failCounterReplacement = true
        fixture.replaceFiles {
            if (failCounterReplacement && it == WalletWriteStage.REPLACED) {
                failCounterReplacement = false
                throw java.io.IOException("counter replacement uncertainty")
            }
        }

        expectAnyFailure { fixture.finishAction(kind = 1) }

        assertArrayEquals(original, fixture.wallet.lastCancelProof)
        assertFalse(fixture.files.hasCustodyUncertainty())
        assertEquals(0, fixture.wallet.lockCount)
        val packet = fixture.finishAction(kind = 1)
        assertEquals(0, ByteBuffer.wrap(packet).int)
        packet.fill(0)
        fixture.close()
    }

    @Test
    fun counterOnlyLifecycleCancellationUsesExactProofWithoutProcessStorageFault() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        val original = fixture.files.document()!!.copyOf()
        fixture.wallet.requireProofForCancel = true
        val lifetime = activeLifetime()
        var counterReplacements = 0
        fixture.replaceFiles { stage ->
            if (stage == WalletWriteStage.REPLACED && ++counterReplacements == 2) {
                lifetime.background()
                fixture.retireOwner()
            }
        }
        val prepared = fixture.store.prepareWalletAction(1, PIN.copyOf(), ByteArray(0))
        val ticket = lifetime.reserve()

        try {
            expect(VaultFailureCode.CANCELLED) {
                prepared.finish(prepared.cipher, lifetime, ticket)
            }
        } finally {
            prepared.close()
        }

        assertArrayEquals(original, fixture.wallet.lastCancelProof)
        assertArrayEquals(original, fixture.files.document())
        assertFalse(fixture.files.hasCustodyUncertainty())
        assertEquals(0, fixture.wallet.lockCount)
        assertFalse(fixture.wallet.busy)
        fixture.assertReplacementOwnerAvailable()
        fixture.close()
    }

    @Test
    fun delayedProductionAttemptPersistsItsSealedCounterBeforeReportingTheWait() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        fixture.wallet.nextReserveOutcome = 4
        fixture.wallet.nextWaitMs = 60_000
        val expected = fixture.wallet.nextCounter.copyOf()

        fixture.expectActionFailure(VaultFailureCode.PASSCODE_DELAYED, kind = 1)

        assertArrayEquals(expected, fixture.files.snapshot().counter)
        assertEquals(0, fixture.wallet.cancelCount)
        assertFalse(fixture.wallet.busy)
        fixture.close()
    }

    @Test
    fun unreadableCounterIsAuthenticatedAsMissingAndReplacedBeforeReportingMaximumDelay() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        val originalDocument = fixture.files.document()!!.copyOf()
        Files.write(fixture.files.directory.resolve("attempts.bin"), byteArrayOf(1, 2, 3))
        fixture.wallet.nextReserveOutcome = 4
        fixture.wallet.nextWaitMs = 3_600_000
        val expected = fixture.wallet.nextCounter.copyOf()

        fixture.expectActionFailure(VaultFailureCode.PASSCODE_DELAYED, kind = 1)

        assertTrue(fixture.wallet.lastReserveCounter!!.isEmpty())
        assertArrayEquals(expected, fixture.files.snapshot().counter)
        assertArrayEquals(originalDocument, fixture.files.document())
        fixture.close()
    }

    @Test
    fun removalRetiresOnlyTheAuthenticatedBiometricIdentityBeforeAcknowledgement() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        fixture.wallet.changeDocument = true
        val expected = fixture.wallet.credentialIdentity.copyOf()
        var retired = false
        fixture.onRetireBiometricEnrollment = { binding ->
            assertEquals(WalletCredentialMethod.PIN, binding.method)
            assertArrayEquals(expected.copyOfRange(1, 17), binding.walletId)
            assertEquals(0, fixture.wallet.acknowledgeCalls)
            retired = true
        }
        fixture.wallet.afterAck = { assertTrue(retired) }

        val packet = fixture.finishAction(kind = 5)

        assertEquals(0, ByteBuffer.wrap(packet).int)
        assertTrue(retired)
        assertEquals(1, fixture.wallet.acknowledgeCalls)
        assertFalse(fixture.files.hasCustodyUncertainty())
        packet.fill(0)
        fixture.close()
    }

    @Test
    fun biometricRetirementFailureBlocksRemovalWithoutAcknowledgingIt() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        fixture.wallet.changeDocument = true
        fixture.onRetireBiometricEnrollment = {
            throw java.io.IOException("Public fixture biometric cleanup unavailable")
        }

        fixture.expectActionFailure(VaultFailureCode.STORAGE, kind = 5)

        assertEquals(0, fixture.wallet.acknowledgeCalls)
        assertTrue(fixture.files.hasCustodyUncertainty())
        assertTrue(fixture.wallet.lockCount > 0)
        assertEquals(VaultInventoryState.UNAVAILABLE, fixture.cleanupInventory().state)
        fixture.close()
    }

    @Test
    fun removalWithoutAuthenticatedIdentityFailsClosedBeforeAcknowledgement() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        val originalDocument = fixture.files.document()!!.copyOf()
        fixture.wallet.changeDocument = true
        fixture.wallet.credentialIdentity = ByteArray(0)
        fixture.onRetireBiometricEnrollment = { fail("Removal must carry its authenticated identity") }

        fixture.expectActionFailure(VaultFailureCode.STORAGE, kind = 5)

        assertEquals(0, fixture.wallet.acknowledgeCalls)
        assertArrayEquals(originalDocument, fixture.files.document())
        assertFalse(fixture.files.hasCustodyUncertainty())
        assertEquals(1, fixture.wallet.cancelCount)
        fixture.close()
    }

    @Test
    fun refusedRemovalPreservesItsBiometricEnrollment() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        fixture.wallet.ackOutcome = 1
        fixture.onRetireBiometricEnrollment = { fail("A refused removal cannot retire biometrics") }

        val packet = fixture.finishAction(kind = 5)

        assertEquals(1, ByteBuffer.wrap(packet).int)
        assertFalse(fixture.files.hasCustodyUncertainty())
        packet.fill(0)
        fixture.close()
    }

    @Test fun successfulCredentialAuthorizationWithoutIdentityBlocksCustody() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        fixture.wallet.credentialIdentity = ByteArray(0)

        fixture.expectActionFailure(VaultFailureCode.STORAGE, kind = 3)

        assertEquals(1, fixture.wallet.acknowledgeCalls)
        assertTrue(fixture.hasCleanupFault)
        assertTrue(fixture.wallet.lockCount > 0)
        fixture.close()
    }

    @Test fun successfulReadAuthorizationWithoutIdentityCannotReadOrSign() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        fixture.wallet.credentialIdentity = ByteArray(0)
        val prepared = fixture.store.prepareRoundSigning(ByteArray(32) { 0x42 })
        val lifetime = activeLifetime()
        val ticket = lifetime.reserve()
        try {
            expect(VaultFailureCode.STORAGE) {
                prepared.finishWithPasscode(PIN.copyOf(), lifetime, ticket)
            }
            assertTrue(fixture.hasCleanupFault)
            assertTrue(fixture.wallet.lockCount > 0)
            assertEquals(0, fixture.wallet.authorizedSelectedReads)
            assertEquals(0, fixture.native.roundFinishes)
        } finally {
            lifetime.cancel(ticket)
            prepared.close()
            fixture.close()
        }
    }

    @Test
    fun documentCommitFollowedByAStaleAckIsStorageUncertaintyNotCancellation() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        fixture.wallet.changeDocument = true
        fixture.wallet.ackOutcome = 6

        val prepared = fixture.store.prepareWalletAction(5, PIN.copyOf(), ByteArray(0))
        val lifetime = activeLifetime()
        val ticket = lifetime.reserve()
        try {
            expect(VaultFailureCode.STORAGE) {
                prepared.finish(prepared.cipher, lifetime, ticket)
            }
            assertTrue(prepared.durableMutation)
            assertEquals(1, fixture.wallet.lockCount)
            assertEquals(1, fixture.files.snapshot().document!![64].toInt())
        } finally {
            lifetime.cancel(ticket)
            prepared.close()
            fixture.close()
        }
    }

    @Test
    fun temporaryDocumentWriteFailureCancelsWithExactOldDocumentAndRemainsRetryable() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        val original = fixture.files.document()!!.copyOf()
        fixture.wallet.changeDocument = true
        fixture.wallet.requireProofForCancel = true
        var writes = 0
        fixture.replaceFiles {
            if (it == WalletWriteStage.WRITTEN && ++writes == 3) {
                throw java.io.IOException("document temporary write fault")
            }
        }

        expectAnyFailure { fixture.finishAction(kind = 5) }

        assertArrayEquals(original, fixture.wallet.lastCancelProof)
        assertArrayEquals(original, fixture.files.document())
        assertFalse(fixture.files.hasCustodyUncertainty())
        assertEquals(0, fixture.wallet.lockCount)
        fixture.replaceFiles {}
        val packet = fixture.finishAction(kind = 5)
        assertEquals(0, ByteBuffer.wrap(packet).int)
        packet.fill(0)
        fixture.close()
    }

    @Test
    fun possibleDocumentReplacementWithoutExactOldProofRemainsStorageFault() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        fixture.wallet.changeDocument = true
        fixture.wallet.requireProofForCancel = true
        var replacements = 0
        fixture.replaceFiles {
            // The prepared attempt counter is checkpointed before biometrics, so the
            // document replacement is now the fourth durable replacement.
            if (it == WalletWriteStage.REPLACED && ++replacements == 4) {
                throw java.io.IOException("document replacement uncertainty")
            }
        }

        fixture.expectActionFailure(VaultFailureCode.STORAGE, kind = 5)

        assertEquals(null, fixture.wallet.lastCancelProof)
        assertTrue(fixture.files.hasCustodyUncertainty())
        assertEquals(1, fixture.wallet.lockCount)
        fixture.close()
    }

    @Test
    fun definitiveAckRemainsSuccessWhenLifecycleCancellationArrivesAfterTheAckCall() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        fixture.wallet.changeDocument = true
        val lifetime = activeLifetime()
        fixture.wallet.afterAck = { lifetime.background() }
        val prepared = fixture.store.prepareWalletAction(5, PIN.copyOf(), ByteArray(0))
        val ticket = lifetime.reserve()

        val packet = try {
            prepared.finish(prepared.cipher, lifetime, ticket)
        } finally {
            prepared.close()
        }

        assertEquals(0, ByteBuffer.wrap(packet).int)
        assertEquals(0, fixture.wallet.lockCount)
        packet.fill(0)
        fixture.close()
    }

    @Test
    fun invalidRootIsNotDeletedOnSetupFailureWithOrWithoutDocument() {
        for (hasDocument in listOf(false, true)) {
            fixture().use { fixture ->
                if (hasDocument) fixture.installRootAndDocument() else fixture.installRootOnly()
                val root = fixture.files.rootRecord()!!
                val document = fixture.files.document()
                fixture.wallet.validationOutcome = 5
                val lifetime = activeLifetime()
                val ticket = lifetime.reserve()
                try {
                    fixture.store.prepareCreation(AndroidVaultProfile.TEE, PIN.copyOf()).use { creation ->
                        expect(VaultFailureCode.STORAGE) {
                            creation.completeRestoreAndPersist(
                                creation.cipher, ByteArray(32) { 9 }, lifetime, ticket,
                            )
                        }
                    }
                    assertTrue(fixture.keys.contains())
                    assertArrayEquals(root, fixture.files.rootRecord())
                    assertArrayEquals(document, fixture.files.document())
                    assertEquals(0, fixture.keys.deleteCalls)
                } finally {
                    lifetime.cancel(ticket)
                    root.fill(0)
                    document?.fill(0)
                }
            }
        }
    }

    @Test
    fun restoredWalletWritesExactSetupMetadataWithoutReissuingAdditionTicket() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        fixture.wallet.beginAdditionTransfer(current = { true }, pause = {})
        fixture.wallet.claimAdditionRecovery()
        val creation = fixture.store.prepareCreation(AndroidVaultProfile.TEE, PIN.copyOf())
        val lifetime = activeLifetime()
        val ticket = lifetime.reserve()

        try {
            creation.completeRestoreAndPersist(
                creation.cipher,
                ByteArray(32) { 9 },
                lifetime,
                ticket,
            ).fill(0)
        } finally {
            creation.close()
        }

        assertEquals(1, fixture.wallet.additionBeginCalls)
        assertEquals(1, fixture.wallet.additionClaimCalls)
        assertArrayEquals(
            byteArrayOf(2) + VaultSetupMonth.local().toByteArray(),
            fixture.wallet.lastSetupMetadata,
        )
        fixture.close()
    }

    @Test
    fun creationClosePropagatesStagedBiometricCleanupFailureAndBlocksItsUse() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        val pending = AndroidVaultBiometrics.PendingEnrollment(
            activity, WalletCredentialMethod.PASSWORD,
            ByteArray(16) { 21 }, ByteArray(12), ByteArray(48),
            cleanupMaterial = { _, _ -> throw java.io.IOException("injected staged cleanup failure") },
            blockCustody = { fixture.blockGate() },
        )
        val creation = fixture.store.prepareCreation(AndroidVaultProfile.TEE, PIN.copyOf())
        creation.attachSetupBiometric(pending)

        expect(VaultFailureCode.STORAGE) { creation.close() }

        assertTrue(fixture.hasCleanupFault)
        fixture.close()
    }

    @Test
    fun failedSetupAcknowledgementPreservesItsBoundBiometricDuringClose() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        var cleanupWallet: ByteArray? = null
        val pending = AndroidVaultBiometrics.PendingEnrollment(
            activity, WalletCredentialMethod.PIN,
            ByteArray(16) { 22 }, ByteArray(12), ByteArray(48),
            cleanupMaterial = { _, wallet -> cleanupWallet = wallet?.copyOf() },
            writeBinding = { _, _, _, _ -> },
        )
        val lifetime = activeLifetime()
        val ticket = lifetime.reserve()
        val authorization = fixture.store.prepareCreation(AndroidVaultProfile.TEE, PIN.copyOf()).use {
            it.authorizeSetupPIN(lifetime, ticket)
        }
        fixture.wallet.ackOutcome = 1
        fixture.wallet.changeDocument = true
        val creation = fixture.store.prepareAuthorizedCreation(authorization)
        authorization.fill(0)
        creation.attachSetupBiometric(pending)

        try {
            expect(VaultFailureCode.STORAGE) {
                creation.confirmAndPersist(
                    creation.cipher, ByteArray(32) { 9 }, ByteArray(0), lifetime, ticket)
            }
        } finally {
            lifetime.cancel(ticket)
            creation.close()
        }

        assertNull(cleanupWallet)
        assertTrue(fixture.files.hasCustodyUncertainty())
        assertTrue(fixture.hasCleanupFault)
        cleanupWallet?.fill(0)
        fixture.close()
    }

    @Test fun setupPublicationRetainsFactorUnlessTheDocumentIsKnownUnpublished() {
        for (failureStage in listOf(null, WalletWriteStage.WRITTEN, WalletWriteStage.REPLACED)) {
            val fixture = fixture()
            fixture.installRootAndDocument()
            val lifetime = activeLifetime()
            val ticket = lifetime.reserve()
            val authorization = fixture.store.prepareCreation(AndroidVaultProfile.TEE, PIN.copyOf()).use {
                it.authorizeSetupPIN(lifetime, ticket)
            }
            val original = fixture.files.document()!!.copyOf()
            fixture.wallet.changeDocument = true
            var stages = 0
            fixture.replaceFiles(stage = {
                // Settlement counter is first; the second write/replacement is
                // the new wallet document before/after its atomic publication.
                if (it == failureStage && ++stages == 2) throw VaultFailure(VaultFailureCode.STORAGE)
            })
            var retired = false
            val aliasId = ByteArray(16) { 27 }
            val iv = ByteArray(12) { 28 }
            val encrypted = ByteArray(48) { 29 }
            val pending = AndroidVaultBiometrics.PendingEnrollment(
                activity, WalletCredentialMethod.PIN, aliasId, iv, encrypted,
                cleanupMaterial = { _, _ -> retired = true },
                writeBinding = { _, _, _, _ -> },
            )
            val creation = fixture.store.prepareAuthorizedCreation(authorization)
            authorization.fill(0)
            creation.attachSetupBiometric(pending)
            try {
                val publish = {
                    creation.confirmAndPersist(
                        creation.cipher, ByteArray(32) { 9 }, ByteArray(0), lifetime, ticket)
                }
                if (failureStage == null) publish().fill(0)
                else expect(VaultFailureCode.STORAGE) { publish().fill(0) }
            } finally {
                lifetime.cancel(ticket)
                creation.close()
            }
            assertEquals(failureStage == WalletWriteStage.WRITTEN, retired)
            assertEquals(failureStage == WalletWriteStage.REPLACED, fixture.hasCleanupFault)
            if (failureStage == WalletWriteStage.WRITTEN) assertArrayEquals(original, fixture.files.document())
            assertTrue(aliasId.all { it == 0.toByte() })
            assertTrue(iv.all { it == 0.toByte() })
            assertTrue(encrypted.all { it == 0.toByte() })
            original.fill(0)
            fixture.close()
        }
    }

    @Test
    fun firstWriterFailureCanBeReconciledAndRetriedInTheSameProcess() {
        val fixture = fixture()
        var failFirstWrite = true
        fixture.replaceFiles {
            if (failFirstWrite && it == WalletWriteStage.WRITTEN) {
                failFirstWrite = false
                throw java.io.IOException("first write fault")
            }
        }

        expectAnyFailure {
            fixture.store.prepareCreation(AndroidVaultProfile.TEE, PIN.copyOf())
        }

        fixture.store.prepareCreation(AndroidVaultProfile.TEE, PIN.copyOf()).use {
            assertNotNull(it.cipher)
        }
        assertFalse(fixture.keys.contains())
        assertEquals(WalletOrphanState.ABSENT, fixture.files.classify(false))
        fixture.close()
    }

    @Test
    fun inventoryPreservesMalformedUnclaimedRootInsteadOfAdmittingSetup() {
        val fixture = fixture()
        val unusableRoot = ByteArray(103) { 0x41 }
        fixture.files.createRootRecord(unusableRoot)
        Files.write(fixture.files.directory.resolve("attempts.bin"), byteArrayOf(1, 2, 3))

        val inventory = fixture.cleanupInventory()

        assertEquals(VaultInventoryState.CORRUPT, inventory.state)
        assertArrayEquals(unusableRoot, fixture.files.rootRecord())
        fixture.close()
    }

    @Test
    fun anUnauthenticatedEmptyHintNeverRetiresAUsableRootOrOverwritesItsDocument() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        val root = fixture.files.rootRecord()!!.copyOf()
        val document = fixture.files.document()!!.copyOf()
        fixture.wallet.startupOccupied = false

        assertEquals(VaultInventoryState.EMPTY, fixture.cleanupInventory().state)

        assertArrayEquals(root, fixture.files.rootRecord())
        assertArrayEquals(document, fixture.files.document())
        assertTrue(fixture.keys.contains())
        assertEquals(0, fixture.keys.deleteCalls)
        fixture.close()
    }

    @Test
    fun inventoryRetriesATransientKeyObservationForAnOccupiedWalletWithoutDeletingIt() {
        for (code in listOf(VaultFailureCode.STORAGE, VaultFailureCode.UNAVAILABLE, VaultFailureCode.MISSING)) {
            val fixture = fixture()
            fixture.installRootAndDocument()
            val root = fixture.files.rootRecord()!!.copyOf()
            val document = fixture.files.document()!!.copyOf()
            fixture.keys.inventoryFailures = 1
            fixture.keys.inventoryFailureCode = code

            assertEquals(if (code == VaultFailureCode.MISSING) VaultInventoryState.MISSING
                else VaultInventoryState.UNAVAILABLE, fixture.cleanupInventory().state)
            assertEquals(VaultInventoryState.LOCKED, fixture.cleanupInventory().state)

            assertArrayEquals(root, fixture.files.rootRecord())
            assertArrayEquals(document, fixture.files.document())
            assertEquals(0, fixture.keys.deleteCalls)
            assertEquals(2, fixture.keys.metadataReads)
            fixture.close()
        }
    }

    @Test
    fun inventoryNeverDeletesAnUnclaimedRootAfterATransientKeyObservationFailure() {
        val fixture = fixture()
        fixture.installRootOnly()
        val root = fixture.files.rootRecord()!!.copyOf()
        fixture.keys.inventoryFailures = 1

        assertEquals(VaultInventoryState.UNAVAILABLE, fixture.cleanupInventory().state)
        assertTrue(fixture.keys.contains())
        assertArrayEquals(root, fixture.files.rootRecord())
        assertEquals(VaultInventoryState.EMPTY, fixture.cleanupInventory().state)
        assertTrue(fixture.keys.contains())
        assertEquals(0, fixture.keys.deleteCalls)
        fixture.close()
    }

    @Test
    fun inventoryDuringAnActiveCreatorNeverDeletesItsPreparedKey() {
        val fixture = fixture()
        val creation = fixture.store.prepareCreation(AndroidVaultProfile.TEE, PIN.copyOf())
        try {
            assertTrue(fixture.keys.contains())
            assertEquals(null, fixture.files.rootRecord())

            assertEquals(VaultInventoryState.UNAVAILABLE, fixture.ordinaryInventory().state)
            assertEquals(VaultInventoryState.EMPTY, fixture.ownedInventory().state)

            assertTrue(fixture.keys.contains())
            assertEquals(0, fixture.keys.deleteCalls)
            assertEquals(null, fixture.files.rootRecord())
        } finally {
            creation.close()
            fixture.close()
        }
    }

    @Test
    fun validZeroSlotDocumentReturnsTheCanonicalEmptyInventoryWithoutChangingStorage() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        fixture.wallet.startupOccupied = false
        val document = fixture.files.document()!!.copyOf()
        val root = fixture.files.rootRecord()!!.copyOf()
        try {
            val inventory = fixture.cleanupInventory()
            assertEquals(VaultInventoryState.EMPTY, inventory.state)
            assertEquals(mapOf("version" to 1, "state" to "empty", "recoveryEligible" to false), inventory.wire())
            assertEquals(null, inventory.profile)
            assertFalse(inventory.recoveryEligible)
            assertEquals(inventory.wire(), fixture.ownedInventory().wire())
            assertArrayEquals(document, fixture.files.document())
            assertArrayEquals(root, fixture.files.rootRecord())
            assertTrue(fixture.keys.contains())
            assertEquals(0, fixture.keys.deleteCalls)
        } finally {
            document.fill(0)
            root.fill(0)
            fixture.close()
        }
    }

    @Test
    fun inventoryPreservesADocumentWithoutItsRootRegardlessOfOccupancy() {
        for (occupied in listOf(false, true)) {
            fixture().use { fixture ->
                fixture.installRootAndDocument()
                fixture.wallet.startupOccupied = occupied
                val expectedDocument = fixture.files.document()!!
                Files.delete(fixture.files.directory.resolve("root.bin"))

                repeat(2) {
                    assertEquals(VaultInventoryState.MISSING, fixture.cleanupInventory().state)
                }
                expect(VaultFailureCode.CUSTODY_MISSING) {
                    fixture.store.prepareCreation(AndroidVaultProfile.TEE, PIN.copyOf()).close()
                }
                assertTrue(fixture.keys.contains())
                assertArrayEquals(expectedDocument, fixture.files.document())
                assertEquals(0, fixture.wallet.startupHintCalls)
                assertEquals(0, fixture.keys.deleteCalls)
            }
        }
    }

    @Test fun inventoryWithDocumentButNeitherRootRecordNorKeyIsMissing() {
        fixture().use { fixture ->
            fixture.installRootAndDocument()
            val document = fixture.files.document()!!
            Files.delete(fixture.files.directory.resolve("root.bin"))
            fixture.keys.removeWithoutObservation()
            assertEquals(VaultInventoryState.MISSING, fixture.cleanupInventory().state)
            assertArrayEquals(document, fixture.files.document())
            assertEquals(0, fixture.wallet.startupHintCalls)
            assertEquals(0, fixture.keys.deleteCalls)
            document.fill(0)
        }
    }

    @Test
    fun onlyACurrentPreparationJournalPermitsRetryWithAnUnclaimedKey() {
        for (journal in listOf(false, true)) {
            fixture().use { fixture ->
                if (journal) fixture.files.prepareRoot(ByteArray(16) { 0x22 })
                fixture.keys.install()

                val idleInventory = fixture.cleanupInventory()
                assertEquals(if (journal) VaultInventoryState.EMPTY else VaultInventoryState.UNAVAILABLE,
                    idleInventory.state)
                assertEquals("Create and Import must admit the same interrupted first setup as Welcome",
                    idleInventory.state, fixture.ownedInventory().state)
                assertEquals(0, fixture.keys.deleteCalls)
                if (journal) {
                    fixture.store.prepareCreation(AndroidVaultProfile.TEE, PIN.copyOf()).use {
                        assertNotNull(it.cipher)
                    }
                    assertEquals(1, fixture.keys.deleteCalls)
                } else {
                    expect(VaultFailureCode.STORAGE) {
                        fixture.store.prepareCreation(AndroidVaultProfile.TEE, PIN.copyOf()).close()
                    }
                    assertTrue(fixture.keys.contains())
                    assertEquals(0, fixture.keys.deleteCalls)
                }
            }
        }
    }

    @Test
    fun invalidPreparationEvidenceNeverAdmitsOrDeletesAnUnclaimedKey() {
        for (evidence in listOf("committed", "malformed", "counter")) {
            fixture().use { fixture ->
                val storeID = ByteArray(16) { 0x22 }
                fixture.files.prepareRoot(storeID)
                fixture.keys.install()
                when (evidence) {
                    "committed" -> fixture.files.finishRoot(storeID)
                    "malformed" -> Files.write(fixture.files.directory.resolve("root.prepare"), ByteArray(25))
                    "counter" -> Files.write(fixture.files.directory.resolve("attempts.bin"), ByteArray(128))
                }
                val preparation = Files.readAllBytes(fixture.files.directory.resolve("root.prepare"))
                val expected = if (evidence == "malformed") VaultInventoryState.CORRUPT else VaultInventoryState.UNAVAILABLE
                assertEquals(expected, fixture.cleanupInventory().state)
                assertEquals(expected, fixture.ownedInventory().state)
                expectAnyFailure { fixture.store.prepareCreation(AndroidVaultProfile.TEE, PIN.copyOf()).close() }
                assertTrue(fixture.keys.contains())
                assertEquals(0, fixture.keys.deleteCalls)
                assertArrayEquals(preparation, Files.readAllBytes(fixture.files.directory.resolve("root.prepare")))
            }
        }
    }

    @Test
    fun inventoryRejectsUnsupportedRootPolicyWithoutDeletingEmptyStorage() {
        fixture().use { fixture ->
            fixture.installRootAndDocument()
            fixture.wallet.startupOccupied = false
            fixture.keys.useUnknownUnusablePolicy = true
            val document = fixture.files.document()!!
            val root = fixture.files.rootRecord()!!
            assertEquals(VaultInventoryState.UNAVAILABLE, fixture.cleanupInventory().state)
            assertTrue(fixture.keys.contains())
            assertArrayEquals(root, fixture.files.rootRecord())
            assertArrayEquals(document, fixture.files.document())
            assertEquals(0, fixture.keys.deleteCalls)
            assertEquals(0, fixture.wallet.startupHintCalls)
        }
    }

    @Test
    fun inventoryPreservesAMalformedDocumentWhenItsRootIsMissing() {
        val fixture = fixture()
        fixture.keys.install()
        val malformed = byteArrayOf(1, 2, 3)
        Files.createDirectories(fixture.files.directory)
        Files.write(fixture.files.directory.resolve("wallets.bin"), malformed)
        Files.setPosixFilePermissions(
            fixture.files.directory.resolve("wallets.bin"),
            PosixFilePermissions.fromString("rw-------"),
        )

        repeat(2) {
            val inventory = fixture.cleanupInventory()
            assertEquals(VaultInventoryState.UNAVAILABLE, inventory.state)
        }

        assertTrue(fixture.keys.contains())
        assertArrayEquals(malformed, Files.readAllBytes(fixture.files.directory.resolve("wallets.bin")))
        assertEquals(0, fixture.keys.deleteCalls)
        assertEquals(0, fixture.wallet.startupHintCalls)
        fixture.close()
    }

    @Test
    fun badGcmTagOnRootRecordThroughProductRootReadReportsCustodyCorrupt() {
        fixture().use { fixture ->
            fixture.installRootAndDocument()
            val rootPath = fixture.files.directory.resolve("root.bin")
            val root = fixture.files.rootRecord()!!
            val document = fixture.files.document()!!
            try {
                root[root.lastIndex] = (root[root.lastIndex].toInt() xor 1).toByte()
                Files.write(rootPath, root)
                Files.setPosixFilePermissions(rootPath, PosixFilePermissions.fromString("rw-------"))
                expect(VaultFailureCode.CUSTODY_CORRUPT) {
                    fixture.finishRead(fixture.store.prepareNetworkEntry(ByteArray(32) { 0x24 }))
                }
                assertArrayEquals(document, fixture.files.document())
                assertTrue(fixture.keys.contains())
                assertEquals(0, fixture.keys.deleteCalls)
            } finally {
                root.fill(0)
                document.fill(0)
            }
        }
    }

    @Test
    fun inventoryNeverTreatsAnOccupiedStoreWithAnUnusableRootAsSetupEligible() {
        val fixture = fixture()
        val unusableRoot = ByteArray(103) { 0x41 }
        fixture.files.createRootRecord(unusableRoot)
        val storeId = ByteArray(16) { 0x22 }
        fixture.files.createDocument(ByteArray(1652).also { storeId.copyInto(it, 12) }, storeId)

        val inventory = fixture.cleanupInventory()

        assertEquals(VaultInventoryState.CORRUPT, inventory.state)
        assertArrayEquals(unusableRoot, fixture.files.rootRecord())
        assertNotNull(fixture.files.document())
        fixture.close()
    }

    @Test
    fun networkEntryForwardsOnlyItsExactTokenToTheSelectedWalletRead() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        val networkToken = ByteArray(32) { 0x24 }
        fixture.native.networkPreparation = { token, payload ->
            assertArrayEquals(networkToken, token)
            assertArrayEquals(fixture.native.expected, payload)
            0
        }

        fixture.finishRead(fixture.store.prepareNetworkEntry(networkToken)).fill(0)

        assertEquals(1, fixture.wallet.selectedReadNetworkTokens.size)
        assertArrayEquals(networkToken, fixture.wallet.selectedReadNetworkTokens[0])
        fixture.close()
    }

    @Test fun phraseCredentialSettlementDefersTheProtectedReadAndCannotBeConsumedTwice() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        val lifetime = activeLifetime(); val ticket = lifetime.reserve()
        val read = fixture.store.preparePhraseReveal(ByteArray(32) { 0x31 })
        try {
            read.prepareWithCredential(PIN.copyOf(), lifetime, ticket).use { attempt ->
                assertTrue(attempt.commit(lifetime, ticket).isEmpty())
            }
            assertEquals(0, fixture.wallet.selectedReadCalls)
            assertTrue(fixture.native.phrasePackets.isEmpty())
            val packet = read.consumeWords(lifetime, ticket)
            try {
                assertEquals(1, fixture.wallet.selectedReadCalls)
                assertEquals(1, fixture.native.phrasePackets.size)
                expect(VaultFailureCode.CANCELLED) { read.consumeWords(lifetime, ticket) }
                assertEquals(1, fixture.wallet.selectedReadCalls)
            } finally { packet.fill(0) }
        } finally { read.close(); lifetime.cancel(ticket); fixture.close() }
    }

    @Test fun cancellingAnAuthorizedUnconsumedPhraseErasesAndRevokesItsUnusedReadGrant() {
        for (beforeRead in listOf(false, true)) {
            val fixture = fixture(); fixture.installRootAndDocument()
            val lifetime = activeLifetime(); val ticket = lifetime.reserve()
            val read = fixture.store.preparePhraseReveal(ByteArray(32) { 0x31 })
            try {
                read.prepareWithCredential(PIN.copyOf(), lifetime, ticket).use { attempt ->
                    assertTrue(attempt.commit(lifetime, ticket).isEmpty())
                }
                val cancelled = fixture.wallet.cancelCount
                if (beforeRead) {
                    lifetime.cancel(ticket)
                    expect(VaultFailureCode.CANCELLED) { read.consumeWords(lifetime, ticket) }
                } else read.close()
                assertEquals(cancelled + 1, fixture.wallet.cancelCount)
                assertEquals(0, fixture.wallet.selectedReadCalls)
                assertTrue(fixture.native.phrasePackets.isEmpty())
            } finally { read.close(); lifetime.cancel(ticket); fixture.close() }
        }
    }

    @Test
    fun phraseReadPreservesTheNativePacketForTheWordDecoderUntilClose() {
        val fixture = fixture()
        try {
            fixture.installRootAndDocument()
            val packet = fixture.authorizeAndConsumeWords(
                fixture.store.preparePhraseReveal(ByteArray(32) { 0x31 }),
            )
            try {
                assertEquals(52, packet.size)
                assertTrue(packet === fixture.native.phrasePackets.single())
                val words = AndroidPhraseWords(packet)
                try {
                    assertEquals(0, words.wordIndex(0))
                    assertEquals(102, words.wordIndex(23))
                    assertFalse(packet.all { it == 0.toByte() })
                    assertTrue(fixture.native.secretReferences.all { value ->
                        value.all { it == 0.toByte() }
                    })
                } finally {
                    words.close()
                }
                assertTrue(packet.all { it == 0.toByte() })
                assertTrue(fixture.native.phrasePackets.single().all { it == 0.toByte() })
            } finally {
                packet.fill(0)
            }
        } finally {
            fixture.close()
        }
    }

    @Test
    fun phraseReadRejectsMalformedWordPacketsAndErasesTheNativeBuffer() {
        val packets = listOf(
            ByteArray(48),
            ByteArray(51),
            ByteArray(53),
        )
        for (packet in packets) {
            val fixture = fixture()
            try {
                fixture.installRootAndDocument()
                fixture.native.phrasePacketOverride = packet
                expect(VaultFailureCode.NATIVE) {
                    fixture.authorizeAndConsumeWords(
                        fixture.store.preparePhraseReveal(ByteArray(32) { 0x31 }),
                    ).fill(0)
                }
                assertTrue(fixture.native.phrasePackets.single().all { it == 0.toByte() })
            } finally {
                fixture.close()
            }
        }
    }

    @Test
    fun phraseReadRetainsNativeExpiryAndCancellationFailuresAndErasesTheirPackets() {
        for ((status, code) in listOf(5 to VaultFailureCode.EXPIRED, 6 to VaultFailureCode.CANCELLED)) {
            val fixture = fixture()
            try {
                fixture.installRootAndDocument()
                fixture.native.phrasePacketOverride = ByteBuffer.allocate(52).putInt(status).array()
                expect(code) {
                    fixture.authorizeAndConsumeWords(
                        fixture.store.preparePhraseReveal(ByteArray(32) { 0x31 }),
                    ).fill(0)
                }
                assertTrue(fixture.native.phrasePackets.single().all { it == 0.toByte() })
            } finally {
                fixture.close()
            }
        }
    }

    @Test
    fun passphraseReadForwardsItsNativeIntentButOrdinarySelectedReadsDoNot() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        val token = ByteArray(32) { 0x26 }
        fixture.finishRead(fixture.store.preparePassphraseOpen(token)).fill(0)
        val phrase = fixture.store.preparePhraseReveal(ByteArray(32) { 0x31 })
        val lifetime = activeLifetime()
        val ticket = lifetime.reserve()
        try {
            phrase.prepareWithCredential(PIN.copyOf(), lifetime, ticket).use { attempt ->
                assertTrue(attempt.commit(lifetime, ticket).isEmpty())
            }
            phrase.consumeWords(lifetime, ticket).fill(0)
        } finally {
            lifetime.cancel(ticket)
            phrase.close()
        }
        assertEquals(2, fixture.wallet.selectedReadNetworkTokens.size)
        assertArrayEquals(token, fixture.wallet.selectedReadNetworkTokens[0])
        assertTrue(fixture.wallet.selectedReadNetworkTokens[1].isEmpty())
        fixture.close()
    }

    @Test
    fun publicInventoryUsesMetadataWithoutLoadingTheProtectedRootKey() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        val reads = fixture.keys.protectedLoads
        val observed = fixture.cleanupInventory()
        assertEquals(VaultInventoryState.LOCKED, observed.state)
        assertEquals(reads, fixture.keys.protectedLoads)
        assertEquals(1, fixture.keys.metadataReads)
        fixture.close()
    }

    @Test fun missingDeviceCredentialDoesNotBlockHardwareRootRead() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        val reads = fixture.keys.protectedLoads
        fixture.setDeviceSecure(false)

        fixture.finishAction(kind = 1).fill(0)

        assertEquals(reads + 1, fixture.keys.protectedLoads)
        fixture.close()
    }

    @Test fun rootReadDoesNotRequireAnAuthenticatedCryptoObject() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        val prepared = fixture.store.prepareWalletAction(1, PIN.copyOf(), ByteArray(0))
        val lifetime = activeLifetime()
        val ticket = lifetime.reserve()

        val packet = try {
            prepared.finish(null, lifetime, ticket)
        } finally {
            lifetime.cancel(ticket)
            prepared.close()
        }

        assertEquals(0, ByteBuffer.wrap(packet).int)
        packet.fill(0)
        fixture.close()
    }

    @Test fun rejectedSelectedSessionReadReleasesTheStorageOwner() {
        fixture().use { fixture ->
            fixture.installRootAndDocument()
            fixture.wallet.selectionSessionOutcome = 6
            val reads = fixture.keys.protectedLoads

            expect(VaultFailureCode.CANCELLED) {
                fixture.store.prepareRoundSigning(ByteArray(32) { 0x41 })
            }

            assertEquals(reads, fixture.keys.protectedLoads)
            assertEquals(0, fixture.wallet.selectedAuthorizationReservations)
            assertEquals(0, fixture.native.roundFinishes)
            fixture.retireOwner()
            fixture.assertReplacementOwnerAvailable()
        }
    }

    @Test fun roundSigningCannotBypassTheSelectedWalletPasscodePath() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        val prepared = fixture.store.prepareRoundSigning(ByteArray(32) { 0x41 })
        val lifetime = activeLifetime()
        val ticket = lifetime.reserve()
        expect(VaultFailureCode.INVALID_INPUT) { prepared.finish(null, lifetime, ticket) }
        assertEquals(0, fixture.wallet.selectedAuthorizationReservations)
        assertEquals(0, fixture.native.roundFinishes)
        prepared.close()
        fixture.close()
    }

    @Test fun staleViewingAtRoundFinishIsUnavailableWithoutPublishing() {
        fixture().use { fixture ->
            fixture.installRootAndDocument()
            fixture.native.signingStatus = 15
            val lifetime = activeLifetime()
            val ticket = lifetime.reserve()
            fixture.store.prepareRoundSigning(ByteArray(32) { 0x42 }).use { prepared ->
                expect(VaultFailureCode.UNAVAILABLE) {
                    prepared.finishWithPasscode(PIN.copyOf(), lifetime, ticket)
                }
            }
            lifetime.cancel(ticket)
            assertEquals(1, fixture.native.roundFinishes)
            assertTrue(fixture.native.roundPackets.single().all { it == 0.toByte() })
        }
    }

    @Test fun wrongWalletPasscodeIsChargedAndCannotAuthorizeRoundSigning() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        val operation = ByteArray(32) { 0x42 }
        val prepared = fixture.store.prepareRoundSigning(operation)
        val lifetime = activeLifetime()
        val ticket = lifetime.reserve()
        expect(VaultFailureCode.PASSCODE_MISMATCH) {
            prepared.finishWithPasscode(byteArrayOf(57, 57, 57, 57, 57, 57), lifetime, ticket)
        }
        assertEquals(1, fixture.wallet.selectedAuthorizationReservations)
        assertEquals(0, fixture.wallet.authorizedSelectedReads)
        assertEquals(0, fixture.native.roundFinishes)
        fixture.wallet.call(5, ByteArray(0), checkNotNull(fixture.files.document()),
            ByteArray(0), ByteArray(0), byteArrayOf(3) + operation, ByteArray(0),
            ByteArray(0), ByteArray(0)).use { unauthorized ->
            assertEquals(6, unauthorized.outcome)
            assertTrue(unauthorized.extra.isEmpty())
        }
        val response = prepared.finishWithPasscode(PIN.copyOf(), lifetime, ticket)
        assertArrayEquals(syntheticRoundResponse(), response)
        assertEquals(2, fixture.wallet.selectedAuthorizationReservations)
        assertEquals(1, fixture.wallet.authorizedSelectedReads)
        assertEquals(1, fixture.native.roundFinishes)
        assertArrayEquals(byteArrayOf(3) + operation, fixture.wallet.lastSelectedIntent)
        response.fill(0)
        lifetime.cancel(ticket)
        prepared.close()
        fixture.close()
    }

    @Test fun roundFinishNetworkMismatchInvalidatesViewingBeforeReportingNumericRefusal() {
        for (status in listOf(32, 33, 11)) {
            fixture().use { fixture ->
                fixture.installRootAndDocument()
                fixture.native.viewingReady = true
                fixture.native.signingStatus = status
                val scheduler = RoundScheduler()
                var submit: (() -> Unit)? = null
                val presenter = object : WalletPasscodePresenter {
                    override fun present(
                        authorizationDetail: WalletPinAuthorizationDetail,
                        presentationOwner: WalletPasscodePresentationOwner,
                        attempt: (ByteArray, (Result<ByteArray?>) -> Unit) -> Unit,
                        completed: (Result<ByteArray?>) -> Unit,
                    ): WalletCredentialHandle {
                        assertEquals(WalletPinAuthorizationDetail.Sign, authorizationDetail)
                        submit = { attempt(PIN.copyOf(), completed) }
                        return object : WalletCredentialHandle {
                            override fun close() { submit = null }
                            override fun prepareBiometrics(ready: (Boolean) -> Unit) = ready(false)
                        }
                    }
                }
                val sessions = Proxy.newProxyInstance(
                    VaultNativeSessions::class.java.classLoader,
                    arrayOf(VaultNativeSessions::class.java),
                ) { _, method, arguments ->
                    if (method.name in sessionMethods) testSessionReply(arguments)
                    else error("No native session command expected at refused round finish")
                } as VaultNativeSessions
                val coordinator = AndroidVaultCoordinator(
                    store = { exact -> check(exact === fixture.owner); fixture.store },
                    admission = AndroidRustAdmission(), scheduler = scheduler, sessions = sessions,
                    owner = { fixture.owner }, onCustodyAdmission = {}, nativeAccess = fixture.native,
                    passcodePresenter = presenter,
                    biometricPresenter = object : WalletBiometricPresenter {
                        override fun captureSigningAuthorization() =
                            WalletSigningAuthorization(null, WalletSigningPolicy.CREDENTIAL)
                        override fun isConfigured(binding: WalletCredentialBinding) = false
                        override fun present(binding: WalletCredentialBinding,
                            completed: (AndroidVaultBiometrics.Outcome) -> Unit): AutoCloseable =
                            error("Credential-only signing must not request biometrics")
                    },
                )
                coordinator.resume()
                val results = mutableListOf<Result<ByteArray>>()
                val invalidationsAtReply = mutableListOf<Int>()
                coordinator.finishRound("ab".repeat(32), ByteArray(32) { 7 }) {
                    invalidationsAtReply += fixture.native.viewingInvalidates
                    results += it
                }
                scheduler.drain()
                assertEquals(0, fixture.native.roundFinishes)
                checkNotNull(submit).invoke()
                scheduler.drain()
                val failure = results.single().exceptionOrNull() as VaultFailure
                assertEquals(VaultFailureCode.NATIVE, failure.code)
                if (status == 32) {
                    // Unassigned statuses must not cross the typed refusal boundary.
                    assertNull(failure.nativeStatus)
                    assertEquals(mapOf("code" to "native"), failure.signingErrorResult())
                } else {
                    assertEquals(status.toLong(), failure.nativeStatus)
                    assertEquals(mapOf("nativeStatus" to status.toLong()), failure.signingErrorResult())
                }
                val expectedInvalidations = if (status == 11) 1 else 0
                assertEquals("status $status", listOf(expectedInvalidations), invalidationsAtReply)
                assertEquals(expectedInvalidations, fixture.native.viewingInvalidates)
                assertEquals(status != 11, fixture.native.viewingReady)
                assertEquals(1, fixture.native.roundFinishes)
                assertTrue(fixture.native.roundPackets.single().all { it == 0.toByte() })
                assertFalse(coordinator.isBusy)
                assertFalse(coordinator.hasCleanupFault)
            }
        }
    }

    @Test fun everyRequestRefusalKeepsItsCauseAtSigning() {
        // The round reports the cause to Flutter only if the finish keeps it.
        for (status in vaultRequestRefusalStatuses) {
            val fixture = fixture()
            fixture.installRootAndDocument()
            fixture.native.signingStatus = status
            val prepared = fixture.store.prepareRoundSigning(ByteArray(32) { 0x44 })
            val lifetime = activeLifetime()
            val ticket = lifetime.reserve()
            try {
                prepared.finishWithPasscode(PIN.copyOf(), lifetime, ticket)
                fail("Expected native refusal for status $status")
            } catch (failure: VaultFailure) {
                assertEquals("status $status", status.toLong(), failure.nativeStatus)
                assertEquals("status $status", VaultFailureCode.NATIVE, failure.code)
                // Identity and network mismatches both end viewing at this fresh read.
                assertEquals("status $status", status == 3 || status == 11, failure.invalidatesViewing)
            }
            assertEquals(1, fixture.native.roundFinishes)
            lifetime.cancel(ticket)
            prepared.close()
            fixture.close()
        }
        assertEquals("vault_pq_transparent_not_owned",
            androidVaultChannelCode(VaultFailureCode.PQ_TRANSPARENT_NOT_OWNED))
    }

    @Test fun accountVerificationUsesKindEightAndTheExactLeaseWithoutReadingSecretMaterial() {
        val fixture = fixture(); fixture.installRootAndDocument()
        val lease = ByteArray(32) { 0x43 }
        val rootLoads = fixture.keys.protectedLoads
        val lifetime = activeLifetime(); val ticket = lifetime.reserve()
        fixture.store.prepareAccountDisclosureAuthorization(lease).use { authorization ->
            assertEquals(rootLoads + 1, fixture.keys.protectedLoads)
            authorization.prepareWithCredential(PIN.copyOf(), lifetime, ticket).use { attempt ->
                assertEquals(0, fixture.wallet.accountVerificationAcks)
                assertEquals(0, fixture.wallet.selectedReadCalls)
                assertTrue(attempt.commit(lifetime, ticket).isEmpty())
            }
        }
        assertEquals(rootLoads + 2, fixture.keys.protectedLoads)
        assertEquals(1, fixture.wallet.accountVerificationAcks)
        assertArrayEquals(lease, fixture.wallet.lastSelectedIntent)
        assertEquals(0, fixture.wallet.authorizedSelectedReads)
        assertEquals(0, fixture.wallet.selectedReadCalls)
        assertEquals(0, fixture.native.roundFinishes)
        // The shielded-only account QR never derives keys from the seed.
        assertEquals(0, fixture.native.pqAccountQrCalls)
        fixture.close()
    }

    @Test fun aSuccessfulCheckReportsClearedFailuresAndKeepsItsReplyChecks() {
        for (extra in listOf(ByteArray(0), byteArrayOf(5), byteArrayOf(-1))) {
            val fixture = fixture(); fixture.installRootAndDocument()
            fixture.wallet.ackExtra = extra
            val lifetime = activeLifetime(); val ticket = lifetime.reserve()
            fixture.store.prepareAccountDisclosureAuthorization(ByteArray(32) { 0x45 }).use { authorization ->
                authorization.prepareWithCredential(PIN.copyOf(), lifetime, ticket).use { attempt ->
                    assertTrue(attempt.commit(lifetime, ticket).isEmpty())
                }
            }
            assertEquals(extra.map { it.toInt() and 255 }, fixture.clearedFailures)
            fixture.close()
        }
    }

    @Test fun accountVerificationRejectsAnUnexpectedGrantInsteadOfCallingProtectedRead() {
        val fixture = fixture(); fixture.installRootAndDocument()
        fixture.wallet.accountAckToken = ByteArray(32) { 0x31 }
        val lifetime = activeLifetime(); val ticket = lifetime.reserve()
        fixture.store.prepareAccountDisclosureAuthorization(ByteArray(32) { 0x44 }).use { authorization ->
            authorization.prepareWithCredential(PIN.copyOf(), lifetime, ticket).use { attempt ->
                expect(VaultFailureCode.NATIVE) { attempt.commit(lifetime, ticket) }
            }
        }
        assertEquals(0, fixture.wallet.selectedReadCalls)
        assertEquals(0, fixture.native.roundFinishes)
        fixture.close()
    }

    @Test fun throwingFailureReportErasesTheUntransferredReadGrant() = fixture().use { fixture ->
        fixture.installRootAndDocument()
        fixture.wallet.ackExtra = byteArrayOf(1)
        fixture.onClearedFailures = { throw VaultFailure(VaultFailureCode.NATIVE) }
        val lifetime = activeLifetime()
        val ticket = lifetime.reserve()
        val read = fixture.store.preparePhraseReveal(ByteArray(32) { 1 })
        read.use {
            (read as VaultWordRead).prepareWithCredential(PIN.copyOf(), lifetime, ticket).use { attempt ->
                expect(VaultFailureCode.NATIVE) { attempt.commit(lifetime, ticket) }
            }
        }
        val reply = checkNotNull(fixture.wallet.ackReply)
        assertTrue(reply.token.all { it == 0.toByte() })
        assertTrue(reply.extra.all { it == 0.toByte() })
        lifetime.cancel(ticket)
    }

    @Test fun throwingCancellationErasesBothPreparedAttemptsBeforeTheParentCloses() {
        for (selected in listOf(true, false)) fixture().use { fixture ->
            fixture.installRootAndDocument()
            val wallet = fixture.wallet
            val lifetime = activeLifetime()
            val ticket = lifetime.reserve()
            val read = if (selected) fixture.store.prepareAccountDisclosureAuthorization(ByteArray(32) { 1 })
                else fixture.store.prepareWalletAction(1, PIN.copyOf(), ByteArray(0))
            read.use {
                val attempt = if (selected) (read as VaultSelectedAuthorization)
                    .prepareWithCredential(PIN.copyOf(), lifetime, ticket)
                else (read as VaultCredentialAction).prepareFirstFactor(null, lifetime, ticket)
                val identity = checkNotNull(attempt.binding).walletId
                assertTrue(identity.any { it != 0.toByte() })
                wallet.failCancellation = true
                expect(VaultFailureCode.NATIVE) { attempt.close() }
                assertTrue(identity.all { it == 0.toByte() })
                wallet.assertAttemptErased()
                attempt.close()
                assertEquals(1, wallet.cancelCount)
            }
            lifetime.cancel(ticket)
        }
    }

    @Test fun settlementFailureErasesPreparedFieldsEvenWhenCancellationThrows() {
        for (selected in listOf(true, false)) fixture().use { fixture ->
            fixture.installRootAndDocument()
            val wallet = fixture.wallet
            fixture.replaceFiles {
                if (it == WalletWriteStage.WRITTEN && wallet.preparedReply != null)
                    throw java.io.IOException("settlement fault")
            }
            wallet.failCancellation = true
            val lifetime = activeLifetime()
            val ticket = lifetime.reserve()
            if (selected) {
                fixture.store.prepareAccountDisclosureAuthorization(ByteArray(32) { 1 }).use { read ->
                    expect(VaultFailureCode.NATIVE) { read.prepareWithCredential(PIN.copyOf(), lifetime, ticket) }
                }
            } else {
                expect(VaultFailureCode.NATIVE) { fixture.finishAction(1) }
            }
            assertEquals(1, wallet.cancelCount)
            wallet.assertAttemptErased()
            lifetime.cancel(ticket)
        }
    }

    @Test fun cancellingPreparedAccountVerificationCancelsOnlyItsWalletAttempt() {
        val fixture = fixture(); fixture.installRootAndDocument()
        val lifetime = activeLifetime(); val ticket = lifetime.reserve()
        fixture.store.prepareAccountDisclosureAuthorization(ByteArray(32) { 0x45 }).use { authorization ->
            authorization.prepareWithCredential(PIN.copyOf(), lifetime, ticket).close()
        }
        assertEquals(1, fixture.wallet.cancelCount)
        assertEquals(0, fixture.wallet.accountVerificationAcks)
        assertEquals(0, fixture.wallet.selectedReadCalls)
        fixture.close()
    }

    @Test fun quantumStorageAccountQrIsAPurposeSixReadBoundToTheRevealIdAndClearsTheRecord() {
        val fixture = fixture(); fixture.installRootAndDocument()
        val operation = ByteArray(32) { 0x48 }
        val lifetime = activeLifetime(); val ticket = lifetime.reserve()
        val prepared = fixture.store.preparePqAccountQr(operation)
        try {
            expect(VaultFailureCode.INVALID_INPUT) {
                (prepared as VaultProtectedRead).finish(null, lifetime, ticket)
            }
            assertEquals(0, fixture.wallet.selectedAuthorizationReservations)
            prepared.prepareWithCredential(PIN.copyOf(), lifetime, ticket).use { attempt ->
                assertEquals(0, fixture.wallet.selectedReadCalls)
                assertEquals(0, fixture.native.pqAccountQrCalls)
                val display = attempt.commit(lifetime, ticket)
                assertArrayEquals(syntheticPqAccountQrDisplay(), display)
                display.fill(0)
            }
        } finally { prepared.close(); lifetime.cancel(ticket) }
        assertArrayEquals(byteArrayOf(6) + operation, fixture.wallet.lastSelectedIntent)
        assertEquals(1, fixture.wallet.authorizedSelectedReads)
        assertEquals(1, fixture.native.pqAccountQrCalls)
        assertTrue("The record reached Rust only in a direct buffer", fixture.native.pqAccountQrRecordsMatched)
        assertTrue(fixture.native.pqAccountQrBuffers.single().isDirect)
        val cleared = ByteArray(fixture.native.pqAccountQrBuffers.single().capacity())
        fixture.native.pqAccountQrBuffers.single().duplicate().apply { clear() }.get(cleared)
        assertTrue(cleared.all { it == 0.toByte() })
        assertTrue(fixture.native.pqAccountQrPackets.single().all { it == 0.toByte() })
        assertEquals(0, fixture.native.roundFinishes)
        fixture.close()
    }

    @Test fun quantumStorageAccountQrRefusalsKeepTheirCauseAndEraseThePacket() {
        val cases = listOf(
            ByteBuffer.allocate(4).putInt(32).array() to VaultFailureCode.NATIVE,
            ByteBuffer.allocate(4).putInt(11).array() to VaultFailureCode.NETWORK_MISMATCH,
            ByteBuffer.allocate(4).putInt(3).array() to VaultFailureCode.BINDING_MISMATCH,
            ByteBuffer.allocate(4).putInt(15).array() to VaultFailureCode.UNAVAILABLE,
        )
        for ((packet, code) in cases) {
            val fixture = fixture(); fixture.installRootAndDocument()
            fixture.native.pqAccountQrPacketOverride = packet
            val lifetime = activeLifetime(); val ticket = lifetime.reserve()
            val prepared = fixture.store.preparePqAccountQr(ByteArray(32) { 0x49 })
            try {
                prepared.prepareWithCredential(PIN.copyOf(), lifetime, ticket).use { attempt ->
                    expect(code) { attempt.commit(lifetime, ticket) }
                }
            } finally { prepared.close(); lifetime.cancel(ticket) }
            assertEquals(1, fixture.native.pqAccountQrCalls)
            assertTrue(fixture.native.pqAccountQrPackets.single().all { it == 0.toByte() })
            fixture.close()
        }
    }

    @Test fun aQuantumSafeReadReleasesItsTokenAfterTheRevealSoNoUnusedGrantRemains() {
        for (refused in listOf(false, true)) {
            val fixture = fixture(); fixture.installRootAndDocument()
            if (refused) {
                // The reveal fails without deriving, as when it is cancelled before.
                val packet = ByteBuffer.allocate(4).putInt(15).array()
                fixture.native.pqAccountQrPacketOverride = packet
            }
            val lifetime = activeLifetime(); val ticket = lifetime.reserve()
            val prepared = fixture.store.preparePqAccountQr(ByteArray(32) { 0x4b })
            try {
                prepared.prepareWithCredential(PIN.copyOf(), lifetime, ticket).use { attempt ->
                    val cancelled = fixture.wallet.cancelCount
                    if (refused) expect(VaultFailureCode.UNAVAILABLE) { attempt.commit(lifetime, ticket) }
                    else attempt.commit(lifetime, ticket).fill(0)
                    // Rust withdraws a reveal grant when its read's token is released.
                    assertEquals(cancelled + 1, fixture.wallet.cancelCount)
                }
            } finally { prepared.close(); lifetime.cancel(ticket) }
            fixture.close()
        }
    }

    @Test fun quantumStorageReadKeepsPurposeSixAndNeverUsesViewingExport() {
        val fixture = fixture(); fixture.installRootAndDocument()
        val operation = ByteArray(32) { 0x4a }
        val lifetime = activeLifetime(); val ticket = lifetime.reserve()
        fixture.store.preparePqAccountQr(operation).use { prepared ->
            prepared.prepareWithCredential(PIN.copyOf(), lifetime, ticket).use { attempt ->
                attempt.commit(lifetime, ticket).fill(0)
            }
        }
        lifetime.cancel(ticket)
        assertArrayEquals(byteArrayOf(6) + operation, fixture.wallet.lastSelectedIntent)
        assertEquals(1, fixture.native.pqAccountQrCalls)
        fixture.close()
    }

    @Test fun closingSelectedPasscodeBeforeSubmitDoesNotReserveAnAttempt() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        val operation = ByteArray(32) { 0x43 }
        fixture.store.prepareRoundSigning(operation).close()

        assertEquals(0, fixture.wallet.selectedAuthorizationReservations)
        assertEquals(0, fixture.wallet.authorizedSelectedReads)
        fixture.close()
    }

    @Test fun presentationRejectsAStaleSessionBeforeProtectedKeyRead() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        val reads = fixture.keys.protectedLoads
        val stale = fixture.wallet.selectionSession.copyOf().also { it[0]++ }

        expect(VaultFailureCode.CANCELLED) {
            fixture.store.preparePresentation("Name".encodeToByteArray(), 3, stale)
        }

        assertEquals(reads, fixture.keys.protectedLoads)
        fixture.close()
    }

    @Test fun presentationBindsCommandTwelveAndDurableCommitToTheCapturedSession() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        val session = fixture.wallet.selectionSession.copyOf()
        fixture.wallet.changeDocument = true

        fixture.finishRead(fixture.store.preparePresentation("Name".encodeToByteArray(), 3, session))

        assertArrayEquals(session, fixture.wallet.lastPresentationSession)
        fixture.close()
    }

    @Test fun presentationSuppliesBootClockOnlyWhenAttemptCheckpointIsMissing() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        val session = fixture.wallet.selectionSession.copyOf()

        fixture.finishRead(fixture.store.preparePresentation("First".encodeToByteArray(), 3, session))

        assertArrayEquals(CLOCK, fixture.wallet.lastPresentationClock)
        assertEquals(128, fixture.files.snapshot().counter?.size)
        fixture.finishRead(fixture.store.preparePresentation("Second".encodeToByteArray(), 3, session))
        assertTrue(fixture.wallet.lastPresentationClock!!.isEmpty())
        fixture.close()
    }

    @Test fun rustNameRefusalIsInvalidInputWithoutADocumentCommit() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        val session = fixture.wallet.selectionSession.copyOf()
        val document = fixture.files.document()!!.copyOf()
        fixture.wallet.presentationRefusal = 8

        expect(VaultFailureCode.INVALID_INPUT) {
            fixture.finishRead(fixture.store.preparePresentation(" padded".encodeToByteArray(), 3, session))
        }

        assertArrayEquals(document, fixture.files.document())
        fixture.close()
    }

    @Test fun lockAndSameSlotReopenEpochChangeRejectsPresentationBeforeDurableCommit() {
        val fixture = fixture()
        fixture.installRootAndDocument()
        val session = fixture.wallet.selectionSession.copyOf()
        fixture.wallet.changeDocument = true
        fixture.wallet.afterPresentationPrepare = { fixture.wallet.selectionSession[0]++ }

        expect(VaultFailureCode.CANCELLED) {
            fixture.finishRead(fixture.store.preparePresentation("Name".encodeToByteArray(), 3, session))
        }

        assertArrayEquals(session, fixture.wallet.lastPresentationSession)
        fixture.close()
    }

    private fun activeLifetime(): AndroidVaultLifetime = AndroidVaultLifetime { 1_000 }.also {
        it.resume()
    }

    private fun fixture(): Fixture {
        val directory = Files.createTempDirectory("production-multi-wallet-store")
        return Fixture(directory)
    }

    private inner class Fixture(private val directory: Path) : AutoCloseable {
        val keys = SoftwareRootKeys()
        val native = SyntheticVaultNative()
        val wallet = ScriptedWalletNative(native.expected)
        private val gate = AndroidVaultStorageGate()
        val owner = gate.reserveOwner()
        var files = files(directory)
            private set
        var onRetireBiometricEnrollment: (WalletCredentialBinding) -> Unit = {}
        val clearedFailures = mutableListOf<Int>()
        var onClearedFailures: (Int) -> Unit = { clearedFailures += it }
        var store = createStore()
            private set

        fun replaceFiles(
            delete: (Path) -> Unit = Files::delete,
            stage: (WalletWriteStage) -> Unit = {},
        ) {
            files = files(directory, delete, stage)
            store = createStore()
        }

        fun setDeviceSecure(value: Boolean) {
            // Retained as a regression seam: screen-lock state no longer affects store access.
            store = createStore()
        }

        fun ordinaryInventory(): AndroidVaultInventory = MultiWalletInventory.read(
            gate,
            files,
            keys,
            wallet,
        )

        fun cleanupInventory(): AndroidVaultInventory = MultiWalletInventory.read(
            AndroidVaultStorageGate(),
            files,
            keys,
            wallet,
        )

        fun capacityReached(): Boolean = MultiWalletInventory.capacityReached(
            AndroidVaultStorageGate(),
            files,
            wallet,
        )

        fun publicCapacityOnSameGate() = MultiWalletInventory.capacityReached(gate, files, wallet)

        fun ownedCapacity() = MultiWalletInventory.capacityReachedForOwner(owner, files, wallet)

        fun ownedInventory(): AndroidVaultInventory = MultiWalletInventory.readForOwner(
            owner,
            files,
            keys,
            wallet,
        )

        fun installRootOnly() {
            val key = keys.install()
            val root = wallet.root.copyOf()
            val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply {
                init(Cipher.ENCRYPT_MODE, key.key)
                updateAAD(WalletRootEnvelope.aad(AndroidVaultProfile.TEE))
            }
            val ciphertext = cipher.doFinal(root)
            val record = WalletRootEnvelope(
                AndroidVaultProfile.TEE,
                cipher.iv.copyOf(),
                ciphertext,
            ).use { it.encode() }
            try {
                files.createRootRecord(record)
            } finally {
                root.fill(0)
                record.fill(0)
            }
        }

        fun installRootAndDocument() {
            if (files.rootRecord() == null) {
                installRootOnly()
            }
            val id = wallet.root.copyOfRange(16, 32)
            val document = ByteArray(1652).also { id.copyInto(it, 12) }
            files.createDocument(document, id)
            document.fill(0)
            id.fill(0)
        }

        fun finishAction(kind: Int): ByteArray {
            val prepared = store.prepareWalletAction(kind, PIN.copyOf(), ByteArray(0))
            val lifetime = activeLifetime()
            val ticket = lifetime.reserve()
            return try {
                prepared.finish(prepared.cipher, lifetime, ticket)
            } finally {
                lifetime.cancel(ticket)
                prepared.close()
            }
        }

        fun finishRead(prepared: VaultProtectedRead): ByteArray {
            val lifetime = activeLifetime()
            val ticket = lifetime.reserve()
            return try {
                prepared.finish(prepared.cipher, lifetime, ticket)
            } finally {
                lifetime.cancel(ticket)
                prepared.close()
            }
        }

        fun authorizeAndConsumeWords(prepared: VaultWordRead): ByteArray {
            val lifetime = activeLifetime()
            val ticket = lifetime.reserve()
            return try {
                val before = wallet.selectedReadCalls
                prepared.prepareWithCredential(PIN.copyOf(), lifetime, ticket).use { attempt ->
                    assertTrue(attempt.commit(lifetime, ticket).isEmpty())
                }
                assertEquals(before, wallet.selectedReadCalls)
                prepared.consumeWords(lifetime, ticket)
            } finally {
                lifetime.cancel(ticket)
                prepared.close()
            }
        }

        fun expectActionFailure(code: VaultFailureCode, kind: Int) {
            expect(code) { finishAction(kind) }
        }

        fun retireOwner() {
            owner.close()
        }

        fun blockGate() = gate.block()
        val hasCleanupFault get() = gate.hasCleanupFault

        fun assertReplacementOwnerAvailable() {
            gate.reserveOwner().close()
        }

        private fun createStore() = AndroidMultiWalletStore(
            activity,
            owner,
            keys,
            files,
            native,
            wallet = wallet,
            clock = { CLOCK.copyOf() },
            selectionAdmission = TestSessionDriver().selection(),
            retireBiometricEnrollment = { onRetireBiometricEnrollment(it) },
            clearedFailures = { onClearedFailures(it) },
        )

        override fun close() {
            owner.close()
        }
    }

    private class SoftwareRootKeys : MultiWalletRootKeys {
        private var value: VaultWrappingKey? = null
        var protectedLoads = 0
        var metadataReads = 0
        var inventoryFailures = 0
        var inventoryFailureCode = VaultFailureCode.STORAGE
        var deleteCalls = 0
        var useUnknownUnusablePolicy = false

        fun install(): VaultWrappingKey = value ?: wrappingKey().also { value = it }

        fun removeWithoutObservation() {
            value = null
        }

        override fun contains(): Boolean = value != null

        override fun generate(profile: AndroidVaultProfile): VaultWrappingKey {
            if (value != null) throw VaultFailure(VaultFailureCode.ALREADY_EXISTS)
            return wrappingKey(profile).also { value = it }
        }

        override fun load(): VaultWrappingKey {
            protectedLoads += 1
            return value ?: throw VaultFailure(VaultFailureCode.MISSING)
        }

        override fun observationForInventory(form: AndroidVaultStorageForm): VaultKeyObservation {
            metadataReads += 1
            if (inventoryFailures > 0) {
                inventoryFailures -= 1
                throw VaultFailure(inventoryFailureCode)
            }
            val observation = value?.observation ?: throw VaultFailure(VaultFailureCode.MISSING)
            return when {
                useUnknownUnusablePolicy -> observation.copy(securityLevel = KeyProperties.SECURITY_LEVEL_UNKNOWN)
                else -> observation
            }
        }

        override fun load(form: AndroidVaultStorageForm): VaultWrappingKey = load()

        override fun deleteCreated(key: VaultWrappingKey) {
            if (value === key) value = null
        }

        override fun deleteFixed() {
            deleteCalls += 1
            value = null
        }

        override fun requireAbsent() {
            if (value != null) throw VaultFailure(VaultFailureCode.STORAGE)
        }

        private fun wrappingKey(
            profile: AndroidVaultProfile = AndroidVaultProfile.TEE,
        ): VaultWrappingKey = VaultWrappingKey(
            SecretKeySpec(ByteArray(32) { 0x5A }, "AES"),
            VaultKeyObservation(
                apiLevel = Build.VERSION_CODES.S,
                securityLevel = profile.keyLevel,
                keySize = 256,
                purposes = AndroidVaultPolicy.PURPOSES,
                blockModes = setOf(KeyProperties.BLOCK_MODE_GCM),
                encryptionPaddings = setOf(KeyProperties.ENCRYPTION_PADDING_NONE),
                generated = true,
                nonExportable = true,
                authenticationRequired = false,
                authenticationTypes = 0,
                authenticationValiditySeconds = -1,
                hardwareAuthentication = false,
                onBodyReuse = false,
            ),
        )
    }

    private class ScriptedWalletNative(private val selectedPayload: ByteArray) : WalletNativeClient {
        val root = ByteArray(64) { index -> (index + 1).toByte() }
        val nextCounter = ByteArray(128) { 0x31 }
        var nextReserveOutcome = 0
        var nextWaitMs = 0L
        var validationOutcome = 0
        var ackOutcome = 0
        var changeDocument = false
        var credentialIdentity = byteArrayOf(1) + ByteArray(16) { 0x41 }
        var acknowledgeCalls = 0
        var afterAck: (() -> Unit)? = null
        var busy = false
        var cancelCount = 0
        var failCancellation = false
        var preparedReply: WalletReply? = null
        private lateinit var borrowedRoot: ByteArray
        private lateinit var borrowedCredential: ByteArray
        private lateinit var cancellationToken: ByteArray

        fun assertAttemptErased() {
            val prepared = checkNotNull(preparedReply)
            for (bytes in listOf(borrowedRoot, borrowedCredential, cancellationToken,
                    prepared.token, prepared.document, prepared.counter, prepared.extra)) {
                assertTrue(bytes.isNotEmpty() && bytes.all { it == 0.toByte() })
            }
        }

        var lockCount = 0
        var lastReserveCounter: ByteArray? = null
        var lastCancelProof: ByteArray? = null
        var lastPresentationSession: ByteArray? = null
        var lastPresentationClock: ByteArray? = null
        var lastSetupMetadata: ByteArray? = null
        var selectionSessionOutcome = 0
        val selectionSession = byteArrayOf(1, 2, 3, 4, 5, 6, 7, 8)
        var afterPresentationPrepare: (() -> Unit)? = null
        var presentationRefusal: Int? = null
        var requireProofForCancel = false
        val selectedReadNetworkTokens = mutableListOf<ByteArray>()
        var selectedAuthorizationReservations = 0
        var authorizedSelectedReads = 0
        var lastSelectedIntent: ByteArray? = null
        var startupOccupied = true
        var startupHintCalls = 0
        var capacityFull = false
        var capacityHintCalls = 0
        val additionBeginOutcomes = java.util.ArrayDeque<Int>()
        var additionBeginCalls = 0
        var additionClaimCalls = 0
        private var additionPending = false
        private var additionActive = false
        private var selectedAuthorization = false
        private var accountVerification = false
        var accountVerificationAcks = 0
        var accountAckToken = ByteArray(32)
        /** The one-byte cleared-failure count Rust adds to a successful check, or empty. */
        var ackExtra = ByteArray(0)
        var ackReply: WalletReply? = null
        var selectedReadCalls = 0
        private var selectedAuthorizationMismatch = false
        private var selectedGrant = ByteArray(0)
        private var generation = 0

        override fun call(command: Int, vararg supplied: ByteArray): WalletReply = when (command) {
            0 -> reply(extra = root.copyOf())
            1 -> {
                val id = supplied[0].copyOfRange(16, 32)
                reply(document = ByteArray(1652).also { id.copyInto(it, 12) })
            }

            2 -> {
                lastReserveCounter?.fill(0)
                lastReserveCounter = supplied[2].copyOf()
                accountVerification = supplied.getOrNull(7)?.contentEquals(byteArrayOf(8)) == true
                selectedAuthorization = accountVerification || supplied.getOrNull(7)?.contentEquals(byteArrayOf(7)) == true
                if (selectedAuthorization) {
                    selectedAuthorizationReservations++
                    lastSelectedIntent?.fill(0)
                    lastSelectedIntent = supplied[4].copyOf()
                    if (!supplied[6].contentEquals(selectionSession)) return reply(outcome = 6)
                }
                reserve()
            }
            3 -> {
                selectedAuthorizationMismatch =
                    selectedAuthorization && !supplied[3].contentEquals(PIN)
                borrowedRoot = supplied[0]
                borrowedCredential = supplied[3]
                prepare(supplied).also { preparedReply = it }
            }
            4 -> acknowledge().also { ackReply = it }
            5 -> {
                selectedReadCalls++
                selectedReadNetworkTokens.add(supplied.getOrNull(6)?.copyOf() ?: ByteArray(0))
                if (supplied.getOrNull(4)?.isNotEmpty() == true) {
                    if (!supplied[4].contentEquals(lastSelectedIntent) ||
                        selectedGrant.isEmpty() ||
                        !supplied[7].contentEquals(selectedGrant)) reply(outcome = 6)
                    else {
                        authorizedSelectedReads++
                        selectedGrant.fill(0)
                        selectedGrant = ByteArray(0)
                        reply(extra = selectedPayload.copyOf())
                    }
                } else reply(extra = selectedPayload.copyOf())
            }
            7 -> {
                startupHintCalls += 1
                reply(extra = byteArrayOf(if (startupOccupied) 1 else 0))
            }
            16 -> {
                capacityHintCalls += 1
                reply(extra = byteArrayOf(if (capacityFull) 1 else 0))
            }
            17 -> {
                additionBeginCalls += 1
                val outcome = additionBeginOutcomes.pollFirst() ?: 0
                if (outcome == 0) additionPending = true
                reply(outcome = outcome)
            }
            18 -> {
                additionClaimCalls += 1
                if (!additionPending || additionActive) reply(outcome = 6)
                else {
                    additionPending = false
                    additionActive = true
                    reply(extra = ByteArray(8) { additionClaimCalls.toByte() })
                }
            }
            8 -> reply(outcome = validationOutcome)
            12 -> {
                lastPresentationSession?.fill(0)
                lastPresentationSession = supplied[6].copyOf()
                lastPresentationClock?.fill(0)
                lastPresentationClock = supplied[5].copyOf()
                if (!supplied[6].contentEquals(selectionSession)) reply(outcome = 6)
                else if (presentationRefusal != null) reply(outcome = presentationRefusal!!)
                else {
                    busy = true
                    generation++
                    prepare(supplied).also { afterPresentationPrepare?.invoke() }
                }
            }
            14 -> {
                lastSetupMetadata?.fill(0)
                lastSetupMetadata = supplied[7].copyOf()
                busy = true
                prepare(supplied)
            }
            15 -> if (selectionSessionOutcome == 0) {
                reply(extra = selectionSession.copyOf())
            } else {
                reply(outcome = selectionSessionOutcome)
            }
            else -> throw AssertionError("Unexpected wallet command $command")
        }

        override fun clock(context: android.content.Context): ByteArray = CLOCK.copyOf()

        override fun cancel(token: ByteArray, originalDocument: ByteArray?): Boolean {
            cancelCount++
            if (failCancellation) {
                assertTrue(token.any { it != 0.toByte() })
                cancellationToken = token
                throw VaultFailure(VaultFailureCode.NATIVE)
            }
            lastCancelProof?.fill(0)
            lastCancelProof = originalDocument?.copyOf()
            if (requireProofForCancel && originalDocument == null) return false
            busy = false
            return true
        }

        override fun lock(): Boolean {
            lockCount++
            busy = false
            additionPending = false
            additionActive = false
            return true
        }

        private fun reserve(): WalletReply {
            if (busy) return reply(outcome = 7)
            val outcome = nextReserveOutcome.also { nextReserveOutcome = 0 }
            if (outcome != 0) {
                return reply(
                    outcome = outcome,
                    waitMs = nextWaitMs,
                    counter = nextCounter.copyOf(),
                )
            }
            busy = true
            generation++
            return reply(
                token = token(generation),
                counter = nextCounter.copyOf(),
            )
        }

        private fun prepare(supplied: Array<out ByteArray>): WalletReply {
            if (!busy) return reply(outcome = 7)
            val document = supplied[1].copyOf()
            if (changeDocument) {
                document[64] = 1
            }
            return reply(
                outcome = 7,
                token = token(generation + 100),
                counter = ByteArray(128) { 0x32 },
                document = document,
                extra = if (selectedAuthorizationMismatch) ByteArray(0) else credentialIdentity.copyOf(),
            )
        }

        private fun acknowledge(): WalletReply {
            acknowledgeCalls++
            if (selectedAuthorizationMismatch) {
                selectedAuthorizationMismatch = false
                selectedAuthorization = false
                busy = false
                return reply(outcome = 1, counter = ByteArray(128) { 0x32 })
            }
            val outcome = ackOutcome
            if (outcome != 7) busy = false
            afterAck?.also { afterAck = null }?.invoke()
            return if (outcome == 0 && selectedAuthorization) {
                selectedAuthorization = false
                selectedGrant.fill(0)
                if (accountVerification) {
                    accountVerification = false
                    accountVerificationAcks++
                    selectedGrant = ByteArray(0)
                    reply(outcome = outcome, token = accountAckToken.copyOf(), extra = ackExtra.copyOf())
                } else {
                    selectedGrant = token(generation + 200)
                    reply(outcome = outcome, token = selectedGrant.copyOf(), extra = ackExtra.copyOf())
                }
            } else reply(outcome = outcome, extra = if (outcome == 0) ackExtra.copyOf() else ByteArray(0))
        }

        private fun token(value: Int) = ByteArray(32).also { it[31] = value.toByte() }

        private fun reply(
            outcome: Int = 0,
            waitMs: Long = 0,
            token: ByteArray = ByteArray(32),
            counter: ByteArray = ByteArray(0),
            document: ByteArray = ByteArray(0),
            extra: ByteArray = ByteArray(0),
        ) = WalletReply(outcome, waitMs, token, counter, document, extra)
    }

    private fun files(
        path: Path,
        delete: (Path) -> Unit = Files::delete,
        stage: (WalletWriteStage) -> Unit = {},
    ) = AndroidWalletFiles(
        path,
        stage,
        ::inspectJvmVaultTemporary,
        ::requireCurrentJvmVaultTemporary,
        { file, directory ->
            Files.setPosixFilePermissions(
                file,
                PosixFilePermissions.fromString(if (directory) "rwx------" else "rw-------"),
            )
        },
        { FileChannel.open(it, READ).use { channel -> channel.force(true) } },
        ::identifyJvmWalletFile,
        delete,
        { temporary ->
            val size = Files.size(temporary)
            if (size > 1652) throw VaultFailure(VaultFailureCode.STORAGE)
            val inspected = inspectJvmVaultTemporary(temporary, size.toInt())
            try { inspected.identity } finally { inspected.bytes.fill(0) }
        },
    )

    private fun expect(code: VaultFailureCode, action: () -> Unit) {
        try {
            action()
            fail("Expected $code")
        } catch (failure: VaultFailure) {
            assertEquals(code, failure.code)
        }
    }

    private fun expectAnyFailure(action: () -> Unit) {
        try {
            action()
            fail("Expected a bounded failure")
        } catch (_: Exception) {
            // The production coordinator maps writer IO failures to STORAGE.
        }
    }

    companion object {
        private val PIN = byteArrayOf(48, 49, 50, 51, 52, 53)
        private val CLOCK = ByteArray(24) { 1 }
    }
}
