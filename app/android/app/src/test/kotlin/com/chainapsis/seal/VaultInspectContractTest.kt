package com.chainapsis.seal

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class VaultInspectContractTest {
    @Test fun requestRequiresExactlyVersionTwo() {
        assertTrue(VaultInspectContract.accepts(mapOf("version" to 2)))
        for (candidate in listOf(
            null,
            emptyMap<String, Any>(),
            mapOf("version" to 1),
            mapOf("version" to 2L),
            mapOf("version" to 2, "extra" to true),
        )) assertFalse(VaultInspectContract.accepts(candidate))
    }

    @Test fun openedAndObservedResponsesAreExactAndKeepTheVersionOneInventoryNested() {
        val locked = AndroidVaultInventory(
            VaultInventoryState.LOCKED,
            AndroidVaultProfile.TEE,
            recoveryEligible = true,
        )
        assertEquals(
            linkedMapOf(
                "version" to 2,
                "status" to "opened",
                "inventory" to locked.wire(),
            ),
            VaultInspectContract.opened(locked),
        )
        val empty = AndroidVaultInventory(VaultInventoryState.EMPTY)
        assertEquals(
            linkedMapOf(
                "version" to 2,
                "status" to "observed",
                "inventory" to empty.wire(),
            ),
            VaultInspectContract.observed(empty),
        )
        assertThrows(IllegalArgumentException::class.java) {
            VaultInspectContract.opened(empty)
        }
        assertThrows(IllegalArgumentException::class.java) {
            VaultInspectContract.observed(locked)
        }
    }

    @Test fun setupAndCancellationNeverCarryInventoryOrWalletMetadata() {
        assertEquals(
            linkedMapOf("version" to 2, "status" to "setup"),
            VaultInspectContract.setup(),
        )
        assertEquals(
            linkedMapOf("version" to 2, "status" to "cancelled"),
            VaultInspectContract.cancelled(),
        )
    }

    @Test fun passcodeRecoverableFailuresOpenThePINSurface() {
        assertTrue(VaultInspectContract.mayPresentUnlock(VaultFailureCode.CANCELLED))
        assertTrue(VaultInspectContract.mayPresentUnlock(VaultFailureCode.DENIED))
        assertTrue(VaultInspectContract.mayPresentUnlock(VaultFailureCode.EXPIRED))
        assertTrue(VaultInspectContract.mayPresentUnlock(VaultFailureCode.UNAVAILABLE))
        assertFalse(VaultInspectContract.mayPresentUnlock(VaultFailureCode.CUSTODY_MISSING))
        assertFalse(VaultInspectContract.mayPresentUnlock(VaultFailureCode.STORAGE))
    }

    @Test fun openedRequiresBothCurrentViewingAndSelectedWalletOwners() {
        assertEquals(
            VaultInspectContract.NativeEntry.OPENED,
            VaultInspectContract.nativeEntry(viewingFailure = null, selectedWalletReady = true),
        )
        assertEquals(
            VaultInspectContract.NativeEntry.LOCK_THEN_UNLOCK,
            VaultInspectContract.nativeEntry(
                viewingFailure = null,
                selectedWalletReady = false,
            ),
        )
        assertEquals(
            VaultInspectContract.NativeEntry.LOCK_THEN_UNLOCK,
            VaultInspectContract.nativeEntry(
                viewingFailure = VaultFailureCode.UNAVAILABLE,
                selectedWalletReady = true,
            ),
        )
        assertEquals(
            VaultInspectContract.NativeEntry.UNLOCK,
            VaultInspectContract.nativeEntry(
                viewingFailure = VaultFailureCode.UNAVAILABLE,
                selectedWalletReady = false,
            ),
        )
        assertEquals(
            VaultInspectContract.NativeEntry.UNLOCK,
            VaultInspectContract.nativeEntry(
                viewingFailure = VaultFailureCode.UNAVAILABLE,
                selectedWalletReady = false,
            ),
        )
        assertEquals(
            VaultInspectContract.NativeEntry.LOCK_THEN_UNLOCK,
            VaultInspectContract.nativeEntry(
                viewingFailure = VaultFailureCode.UNAVAILABLE,
                selectedWalletReady = true,
            ),
        )
        assertEquals(
            VaultInspectContract.NativeEntry.UNAVAILABLE,
            VaultInspectContract.nativeEntry(
                viewingFailure = null,
                selectedWalletReady = true,
                lockDrainPending = true,
            ),
        )
    }

    @Test fun fullWalletUsesTheUnifiedNewABICode() {
        assertEquals("vault_wallet_full", androidVaultChannelCode(VaultFailureCode.WALLET_FULL))
        assertEquals("vault_resource_limit", androidVaultChannelCode(VaultFailureCode.RESOURCE_LIMIT))
    }
}
