package com.keplr.vizor.vault

import java.nio.file.Path
import org.junit.Assert.assertEquals
import org.junit.Assert.fail
import org.junit.Test

class VaultStorageContractTest {
    @Test fun networkWireAcceptsOnlySupportedNetworks() {
        assertEquals(VaultNetwork.MAINNET, VaultNetwork.fromWire(1))
        assertEquals(VaultNetwork.TESTNET, VaultNetwork.fromWire(2))
        for (wire in listOf(0, 3, -1)) {
            try { VaultNetwork.fromWire(wire); fail("Unknown network accepted") }
            catch (failure: VaultFailure) { assertEquals(VaultFailureCode.NATIVE, failure.code) }
        }
    }

    @Test fun storageFormRequiresTheSelectedNetworkAndExposesItsProfile() {
        val mainnet = AndroidVaultStorageForm.bound(AndroidVaultProfile.STRONGBOX, VaultNetwork.MAINNET)
        assertEquals(2, mainnet.version)
        assertEquals(AndroidVaultProfile.STRONGBOX, mainnet.requireBoundTo(VaultNetwork.MAINNET))
        try { mainnet.requireBoundTo(VaultNetwork.TESTNET); fail("Foreign network form accepted") }
        catch (failure: VaultFailure) { assertEquals(VaultFailureCode.NETWORK_MISMATCH, failure.code) }
    }

    @Test fun namespaceResolvesUnderItsRoot() {
        val root = Path.of("root")
        assertEquals(root.resolve("vault-v1"), VaultNamespace.directory(root, "vault-v1"))
    }

    @Test fun inventoryWireContainsOnlyTheBoundedStatusAndProfile() {
        assertEquals(mapOf("version" to 1, "state" to "empty", "recoveryEligible" to false),
            AndroidVaultInventory(VaultInventoryState.EMPTY).wire())
        assertEquals(mapOf("version" to 1, "state" to "locked", "recoveryEligible" to true,
            "profile" to "android-strongbox"),
            AndroidVaultInventory(VaultInventoryState.LOCKED, AndroidVaultProfile.STRONGBOX, true).wire())
        assertEquals(mapOf("version" to 1, "state" to "corrupt", "recoveryEligible" to false),
            AndroidVaultInventory(VaultInventoryState.CORRUPT).wire())
    }
}
