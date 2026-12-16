package com.keplr.vizor.vault

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.nio.ByteBuffer
import java.security.KeyStoreException
import javax.crypto.AEADBadTagException

class WalletCredentialTest {
    @Test fun missingBiometricCipherCannotAuthorizeThePreparedAction() {
        assertEquals(AndroidVaultBiometrics.Outcome.STORAGE,
            AndroidVaultBiometrics.authenticationResult(AndroidVaultBiometrics.Outcome.SUCCESS, false))
        assertEquals(AndroidVaultBiometrics.Outcome.SUCCESS,
            AndroidVaultBiometrics.authenticationResult(AndroidVaultBiometrics.Outcome.SUCCESS, true))
        assertEquals(AndroidVaultBiometrics.Outcome.CANCELLED,
            AndroidVaultBiometrics.authenticationResult(AndroidVaultBiometrics.Outcome.CANCELLED, false))
    }

    @Test fun unclassifiedProviderAndAuthenticationTagFailuresCannotRetireTheFactor() {
        for (failure in listOf(KeyStoreException("Injected provider failure"), AEADBadTagException())) {
            assertEquals(AndroidVaultBiometrics.Outcome.STORAGE,
                AndroidVaultBiometrics.providerFailure(failure))
        }
    }

    private fun storageFailure(body: () -> Unit) {
        try {
            body()
            fail("Expected biometric cleanup to fail closed")
        } catch (failure: VaultFailure) {
            assertEquals(VaultFailureCode.STORAGE, failure.code)
        }
    }

    @Test fun aliasDeletionMustBeConfirmedBeforeBindingRecordDeletion() {
        val aliasId = ByteArray(16) { 7 }
        var recordDeleted = false

        storageFailure {
            strictlyDeleteBiometricBinding(
                aliasId,
                deleteAlias = {},
                aliasStillExists = { true },
                deleteRecord = { recordDeleted = true },
                recordStillExists = { true },
            )
        }

        assertFalse(recordDeleted)
        assertTrue(aliasId.all { it == 0.toByte() })
    }

    @Test fun bindingRecordDeletionFailureCanBeRetriedAfterAliasWasRemoved() {
        var aliasExists = true
        var recordExists = true
        val firstAliasId = ByteArray(16) { 9 }

        storageFailure {
            strictlyDeleteBiometricBinding(
                firstAliasId,
                deleteAlias = { aliasExists = false },
                aliasStillExists = { aliasExists },
                deleteRecord = { throw java.io.IOException("injected record deletion failure") },
                recordStillExists = { recordExists },
            )
        }
        assertFalse(aliasExists)
        assertTrue(recordExists)
        assertTrue(firstAliasId.all { it == 0.toByte() })

        val retryAliasId = ByteArray(16) { 9 }
        strictlyDeleteBiometricBinding(
            retryAliasId,
            deleteAlias = { aliasExists = false },
            aliasStillExists = { aliasExists },
            deleteRecord = { recordExists = false },
            recordStillExists = { recordExists },
        )
        assertFalse(recordExists)
        assertTrue(retryAliasId.all { it == 0.toByte() })
    }

    @Test fun deletionCallbackFailureIsTypedAndOwnedAliasBytesAreErased() {
        val aliasId = ByteArray(16) { 11 }

        storageFailure {
            strictlyDeleteBiometricBinding(
                aliasId,
                deleteAlias = { throw IllegalStateException("injected provider failure") },
                aliasStillExists = { false },
                deleteRecord = {},
                recordStillExists = { false },
            )
        }

        assertTrue(aliasId.all { it == 0.toByte() })
    }

    @Test fun pendingCleanupRetainsRecordWhenAliasDeletionIsUnconfirmed() {
        val aliasId = ByteArray(16) { 12 }
        val walletId = ByteArray(16) { 13 }
        var recordDeleted = false

        storageFailure {
            strictlyClosePendingBiometricMaterial(
                aliasId,
                walletId,
                recordIsOwned = { true },
                deleteAlias = {},
                aliasStillExists = { true },
                deleteRecord = { recordDeleted = true },
                recordStillExists = { true },
            )
        }

        assertFalse(recordDeleted)
        assertTrue(aliasId.all { it == 0.toByte() })
        assertTrue(walletId.all { it == 0.toByte() })
    }

    @Test fun stagedCancellationDeletesBeforeLatePromptCanTransferOwnership() {
        val aliasId = ByteArray(16) { 14 }
        var cancelled = 0
        val operation = AndroidVaultBiometrics.EnrollmentOperation(
            aliasId, "test-alias", deleteKey = {}, blockCustody = { fail("clean cancellation blocked custody") })
        operation.attach(AutoCloseable { cancelled++ })

        operation.close()
        val pending = operation.transfer(
            null, WalletCredentialMethod.PASSWORD, ByteArray(12), ByteArray(48))

        assertNull(pending)
        assertEquals(1, cancelled)
        assertTrue(aliasId.all { it == 0.toByte() })
    }

    @Test fun failedStagedCleanupNeverReturnsAFalseReceiptOnRepeatedClose() {
        val aliasId = ByteArray(16) { 15 }
        var cancelled = 0
        var blocked = 0
        val operation = AndroidVaultBiometrics.EnrollmentOperation(
            aliasId,
            "test-alias",
            deleteKey = { throw java.io.IOException("injected keystore failure") },
            blockCustody = { blocked++ },
        )
        operation.attach(AutoCloseable { cancelled++ })

        storageFailure { operation.close() }
        storageFailure { operation.close() }

        assertEquals(1, cancelled)
        assertEquals(1, blocked)
        assertTrue(aliasId.all { it == 0.toByte() })
    }

    @Test fun failedPendingCleanupNeverReturnsAFalseReceiptOnRepeatedClose() {
        val aliasId = ByteArray(16) { 16 }
        val iv = ByteArray(12) { 17 }
        val ciphertext = ByteArray(48) { 18 }
        var blocked = 0
        val pending = AndroidVaultBiometrics.PendingEnrollment(
            null, WalletCredentialMethod.PASSWORD, aliasId, iv, ciphertext,
            cleanupMaterial = { _, _ -> throw java.io.IOException("injected binding cleanup failure") },
            blockCustody = { blocked++ },
        )

        storageFailure { pending.close() }
        storageFailure { pending.close() }

        assertEquals(1, blocked)
        assertTrue(aliasId.all { it == 0.toByte() })
        assertTrue(iv.all { it == 0.toByte() })
        assertTrue(ciphertext.all { it == 0.toByte() })
    }

    @Test fun failedBindingWriteRetainsExactWalletIdentityForRollback() {
        val walletId = ByteArray(16) { 19 }
        var rolledBackWallet: ByteArray? = null
        val pending = AndroidVaultBiometrics.PendingEnrollment(
            null, WalletCredentialMethod.PASSWORD,
            ByteArray(16) { 20 }, ByteArray(12), ByteArray(48),
            cleanupMaterial = { _, owned -> rolledBackWallet = owned?.copyOf() },
            blockCustody = { fail("confirmed rollback must not block custody") },
            writeBinding = { _, _, _, _ -> throw VaultFailure(VaultFailureCode.STORAGE) },
        )
        val binding = WalletCredentialBinding(WalletCredentialMethod.PASSWORD, walletId.copyOf())

        storageFailure { pending.bind(binding) }
        pending.close()

        assertTrue(rolledBackWallet!!.contentEquals(walletId))
        binding.close()
        rolledBackWallet?.fill(0)
        walletId.fill(0)
    }

    @Test fun enrollmentExpiryDuringBindingRetiresTheExactMaterialBeforeCancellation() {
        val walletId = ByteArray(16) { 23 }
        val binding = WalletCredentialBinding(WalletCredentialMethod.PASSWORD, walletId.copyOf())
        var current = true
        var retiredWallet: ByteArray? = null
        val pending = AndroidVaultBiometrics.PendingEnrollment(
            null, WalletCredentialMethod.PASSWORD,
            ByteArray(16) { 24 }, ByteArray(12), ByteArray(48),
            writeBinding = { _, _, _, _ -> current = false },
            cleanupMaterial = { _, owned -> retiredWallet = owned?.copyOf() },
            blockCustody = { fail("Confirmed retirement must not block custody") },
        )
        try {
            assertEquals(AndroidVaultBiometrics.Outcome.CANCELLED,
                AndroidVaultBiometrics.completeEnrollment(binding, pending) { current })
            assertTrue(retiredWallet!!.contentEquals(walletId))
        } finally {
            pending.close(); binding.close(); retiredWallet?.fill(0); walletId.fill(0)
        }
    }

    @Test fun enrollmentExpiryWithUnconfirmedRetirementReportsStorageAndBlocksCustody() {
        val gate = AndroidVaultStorageGate()
        val binding = WalletCredentialBinding(WalletCredentialMethod.PASSWORD, ByteArray(16) { 25 })
        var current = true
        var retirementAttempted = false
        val pending = AndroidVaultBiometrics.PendingEnrollment(
            null, WalletCredentialMethod.PASSWORD,
            ByteArray(16) { 26 }, ByteArray(12), ByteArray(48),
            writeBinding = { _, _, _, _ -> current = false },
            cleanupMaterial = { _, _ ->
                retirementAttempted = true
                throw java.io.IOException("Injected retirement failure")
            },
            blockCustody = gate::block,
        )
        try {
            assertEquals(AndroidVaultBiometrics.Outcome.STORAGE,
                AndroidVaultBiometrics.completeEnrollment(binding, pending) { current })
            assertTrue(retirementAttempted)
            assertTrue(gate.hasCleanupFault)
        } finally { binding.close() }
    }

    @Test fun storageOutcomeNeverAuthorizesCoordinatorCommit() {
        assertEquals(VaultFailureCode.STORAGE,
            biometricOutcomeFailure(AndroidVaultBiometrics.Outcome.STORAGE)?.code)
        assertEquals(VaultFailureCode.UNAVAILABLE,
            biometricOutcomeFailure(AndroidVaultBiometrics.Outcome.UNAVAILABLE)?.code)
        assertNull(biometricOutcomeFailure(AndroidVaultBiometrics.Outcome.SUCCESS))
        assertNull(biometricOutcomeFailure(AndroidVaultBiometrics.Outcome.INVALIDATED))
        assertNull(biometricOutcomeFailure(AndroidVaultBiometrics.Outcome.NOT_CONFIGURED))
    }

    @Test fun biometricCleanupFaultSurvivesTheActivityThatDetectedIt() {
        val processGate = AndroidVaultStorageGate()
        val owner = processGate.reserveOwner()
        val use = owner.acquireUse()

        processGate.block()

        assertTrue(processGate.hasCleanupFault)
        storageFailure { processGate.acquireObservation() }
        storageFailure { processGate.reserveOwner() }
        use.close()
        owner.close()
    }

    @Test fun lifecycleSettlementWaitsForTheCredentialAttemptReceipt() {
        val state = BiometricConfigurationAttemptState()

        state.start()
        assertNull(state.settle("cancelled"))
        assertEquals("cancelled", state.finish())
        assertEquals("configured", state.settle("configured"))
    }

    @Test fun biometricSettingsFreshnessKeepsTheOriginalNativeAuthorizationDeadline() {
        val admittedAt = 4_000L
        val deadline = walletAuthorizationDeadline(admittedAt)

        assertEquals(admittedAt + 120_000L, deadline)
        assertTrue(walletAuthorizationIsFresh(deadline, deadline - 1))
        assertEquals("configured",
            walletBiometricSettlementStatus("configured", deadline, deadline - 1))
        assertFalse(walletAuthorizationIsFresh(deadline, deadline))
        assertEquals("cancelled",
            walletBiometricSettlementStatus("configured", deadline, deadline))
        assertEquals("cancelled",
            walletBiometricSettlementStatus("cancelled", deadline, admittedAt))
        assertFalse(walletAuthorizationIsFresh(null, admittedAt))
    }

    @Test(expected = ArithmeticException::class)
    fun biometricAuthorizationDeadlineRejectsOverflow() {
        walletAuthorizationDeadline(Long.MAX_VALUE - 119_999L)
    }

    @Test fun missingDeadlineCancelsBiometricSettlement() {
        assertEquals("cancelled", walletBiometricSettlementStatus("configured", null, 0L))
        assertEquals("cancelled", walletBiometricSettlementStatus("cancelled", null, 0L))
    }

    @Test fun staleSuccessfulAuthorizationIsExactlyCancelledAndErased() {
        val token = ByteArray(32) { (it + 1).toByte() }
        val packet = ByteBuffer.allocate(44).putInt(0).putLong(0).put(token).array()
        var cancelled: ByteArray? = null

        assertTrue(releaseStaleBiometricAuthorization(packet) {
            cancelled = it.copyOf()
            true
        })

        assertTrue(cancelled!!.contentEquals(token))
        assertTrue(packet.all { it == 0.toByte() })
        token.fill(0)
        cancelled?.fill(0)
    }

    @Test fun staleAuthorizationCancellationRefusalFailsClosedAndErases() {
        val packet = ByteBuffer.allocate(44).putInt(0).putLong(0)
            .put(ByteArray(32) { 3 }).array()

        assertFalse(releaseStaleBiometricAuthorization(packet) { false })
        assertTrue(packet.all { it == 0.toByte() })
    }
}
