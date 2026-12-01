package com.keplr.vizor.vault

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class WalletCredentialTest {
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
}
