package com.chainapsis.seal

import org.junit.Assert.*
import org.junit.Test

class VaultInventoryTest {
    private class Keys(present: Boolean = false) : VaultKeys {
        private val synthetic = SyntheticVaultKeys().apply { if (present) generate(AndroidVaultProfile.STRONGBOX) }
        var loads = 0
        var failure = false
        var observation = SyntheticVaultKeys.observation()
        override fun contains(): Boolean { if (failure) throw java.io.IOException(); return synthetic.contains() }
        override fun load(): VaultWrappingKey { loads++; return VaultWrappingKey(synthetic.load().key, observation) }
        override fun generate(profile: AndroidVaultProfile): VaultWrappingKey = error("Inventory cannot generate a key")
        override fun deleteCreated(key: VaultWrappingKey): Unit = error("Inventory cannot delete a key")
    }

    @Test fun emptyAndUnpairedStorageNeverLoadAKeyOrParseTheBlob() {
        for ((key, blob, expected) in listOf(
            Triple(false, false, VaultInventoryState.EMPTY),
            Triple(false, true, VaultInventoryState.INCONSISTENT),
            Triple(true, false, VaultInventoryState.INCONSISTENT),
        )) {
            val keys = Keys(key)
            val result = inspectVaultInventory(keys, { blob }, { error("No paired blob") })
            assertEquals(expected, result.state)
            assertNull(result.profile)
            assertEquals(0, keys.loads)
        }
    }

    @Test fun lockedRequiresTheExactActualProfileWithoutDecrypting() {
        val keys = Keys(true)
        assertEquals(AndroidVaultInventory(VaultInventoryState.LOCKED, AndroidVaultProfile.STRONGBOX),
            inspectVaultInventory(keys, { true }, { AndroidVaultProfile.STRONGBOX }))
        assertEquals(VaultInventoryState.INCONSISTENT,
            inspectVaultInventory(keys, { true }, { AndroidVaultProfile.TEE }).state)
        keys.observation = keys.observation.copy(securityLevel = 1)
        assertEquals(AndroidVaultInventory(VaultInventoryState.LOCKED, AndroidVaultProfile.TEE),
            inspectVaultInventory(keys, { true }, { AndroidVaultProfile.TEE }))
        keys.observation = keys.observation.copy(authenticationValiditySeconds = 30)
        assertEquals(VaultInventoryState.INCONSISTENT,
            inspectVaultInventory(keys, { true }, { AndroidVaultProfile.TEE }).state)
    }

    @Test fun failedInspectionIsNeverReportedAsEmpty() {
        val keys = Keys(true)
        assertEquals(VaultInventoryState.CORRUPT, inspectVaultInventory(keys, { true }, {
            throw VaultFailure(VaultFailureCode.CORRUPT)
        }).state)
        assertEquals(VaultInventoryState.UNAVAILABLE, inspectVaultInventory(keys, { throw java.io.IOException() }, {
            error("Failed presence check cannot continue")
        }).state)
        keys.failure = true
        assertEquals(VaultInventoryState.UNAVAILABLE, inspectVaultInventory(keys, { false }, {
            error("Failed key check cannot continue")
        }).state)
    }

    @Test fun inventoryHeaderRejectsWrongLengthMagicVersionAndProfile() {
        val record = VaultEnvelope.encrypted(AndroidVaultProfile.STRONGBOX, ByteArray(12), ByteArray(96)).use { it.encode() }
        val header = record.copyOf(VaultEnvelope.HEADER_BYTES)
        assertEquals(AndroidVaultProfile.STRONGBOX, VaultEnvelope.parseHeader(header))
        val malformed = listOf(header.copyOf(10), record, header.copyOf().apply { this[0] = 0 },
            header.copyOf().apply { this[9] = 2 }, header.copyOf().apply { this[10] = 0 })
        malformed.forEach {
            try { VaultEnvelope.parseHeader(it); fail("Expected corrupt public header") }
            catch (failure: VaultFailure) { assertEquals(VaultFailureCode.CORRUPT, failure.code) }
        }
    }

    @Test fun presentWrongKeyTypeOrAlgorithmIsInconsistentRatherThanTransientlyUnavailable() {
        val present = Keys(true)
        val publicKey = object : java.security.Key {
            override fun getAlgorithm() = "RSA"
            override fun getFormat() = "X.509"
            override fun getEncoded() = byteArrayOf()
        }
        for (key in listOf(null, publicKey, javax.crypto.spec.SecretKeySpec(ByteArray(32), "HmacSHA256"))) {
            val keys = object : VaultKeys by present {
                override fun observationForInventory(): VaultKeyObservation {
                    requireInventoryKey(key)
                    error("Wrong key cannot produce an observation")
                }
            }
            assertEquals(VaultInventoryState.INCONSISTENT,
                inspectVaultInventory(keys, { true }, { AndroidVaultProfile.STRONGBOX }).state)
        }
        val unavailable = object : VaultKeys by present {
            override fun observationForInventory(): VaultKeyObservation = throw java.io.IOException()
        }
        assertEquals(VaultInventoryState.UNAVAILABLE,
            inspectVaultInventory(unavailable, { true }, { AndroidVaultProfile.STRONGBOX }).state)
    }

    @Test fun inventoryWireContainsOnlyTheBoundedStatusAndProfile() {
        assertEquals(mapOf("version" to 1, "state" to "empty"), AndroidVaultInventory(VaultInventoryState.EMPTY).wire())
        assertEquals(mapOf("version" to 1, "state" to "locked", "profile" to "android-strongbox"),
            AndroidVaultInventory(VaultInventoryState.LOCKED, AndroidVaultProfile.STRONGBOX).wire())
    }
}
