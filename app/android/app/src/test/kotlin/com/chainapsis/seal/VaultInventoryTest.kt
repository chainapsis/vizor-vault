package com.chainapsis.seal

import org.junit.Assert.*
import org.junit.Test

class VaultInventoryTest {
    private val expected = SyntheticVaultExpectations(AndroidVaultProfile.STRONGBOX)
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
            val result = inspectVaultInventory(keys, SyntheticVaultExpectations(), { blob }, { error("No paired blob") })
            assertEquals(expected, result.state)
            assertNull(result.profile)
            assertEquals(0, keys.loads)
        }
    }

    @Test fun lockedRequiresTheExactActualProfileWithoutDecrypting() {
        val keys = Keys(true)
        assertEquals(AndroidVaultInventory(VaultInventoryState.LOCKED, AndroidVaultProfile.STRONGBOX, true),
            inspectVaultInventory(keys, expected, { true }, { 2 to AndroidVaultProfile.STRONGBOX }))
        assertEquals(VaultInventoryState.INCONSISTENT,
            inspectVaultInventory(keys, expected, { true }, { 2 to AndroidVaultProfile.TEE }).state)
        expected.profile = AndroidVaultProfile.TEE
        keys.observation = keys.observation.copy(securityLevel = 1)
        assertEquals(AndroidVaultInventory(VaultInventoryState.LOCKED, AndroidVaultProfile.TEE, true),
            inspectVaultInventory(keys, expected, { true }, { 2 to AndroidVaultProfile.TEE }))
        keys.observation = keys.observation.copy(authenticationValiditySeconds = 30)
        assertEquals(VaultInventoryState.INCONSISTENT,
            inspectVaultInventory(keys, expected, { true }, { 2 to AndroidVaultProfile.TEE }).state)
    }

    @Test fun failedInspectionIsNeverReportedAsEmpty() {
        val keys = Keys(true)
        assertEquals(VaultInventoryState.CORRUPT, inspectVaultInventory(keys, expected, { true }, {
            throw VaultFailure(VaultFailureCode.CORRUPT)
        }).state)
        assertEquals(VaultInventoryState.UNAVAILABLE, inspectVaultInventory(keys, expected, { throw java.io.IOException() }, {
            error("Failed presence check cannot continue")
        }).state)
        keys.failure = true
        assertEquals(VaultInventoryState.UNAVAILABLE, inspectVaultInventory(keys, expected, { false }, {
            error("Failed key check cannot continue")
        }).state)
    }

    @Test fun inventoryHeaderRejectsWrongLengthMagicVersionAndProfile() {
        val record = VaultEnvelope.encrypted(AndroidVaultProfile.STRONGBOX, ByteArray(12), ByteArray(96)).use { it.encode() }
        val header = record.copyOf(VaultEnvelope.HEADER_BYTES)
        assertEquals(AndroidVaultProfile.STRONGBOX, VaultEnvelope.parseHeader(header))
        assertEquals(2.toByte(), header[9])
        // The unbound version-1 header is not accepted under bound storage.
        val malformed = listOf(header.copyOf(10), record, header.copyOf().apply { this[0] = 0 },
            header.copyOf().apply { this[9] = 1 }, header.copyOf().apply { this[9] = 3 },
            header.copyOf().apply { this[10] = 0 })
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
                override fun observationForInventory(form: AndroidVaultStorageForm): VaultKeyObservation {
                    requireInventoryKey(key)
                    error("Wrong key cannot produce an observation")
                }
            }
            assertEquals(VaultInventoryState.INCONSISTENT,
                inspectVaultInventory(keys, expected, { true }, { 2 to AndroidVaultProfile.STRONGBOX }).state)
        }
        val unavailable = object : VaultKeys by present {
            override fun observationForInventory(form: AndroidVaultStorageForm): VaultKeyObservation = throw java.io.IOException()
        }
        assertEquals(VaultInventoryState.UNAVAILABLE,
            inspectVaultInventory(unavailable, expected, { true }, { 2 to AndroidVaultProfile.STRONGBOX }).state)
    }

    @Test fun inventoryWireContainsOnlyTheBoundedStatusAndProfile() {
        assertEquals(mapOf("version" to 1, "state" to "empty", "recoveryEligible" to false),
            AndroidVaultInventory(VaultInventoryState.EMPTY).wire())
        assertEquals(mapOf("version" to 1, "state" to "locked", "recoveryEligible" to true,
            "profile" to "android-strongbox"),
            AndroidVaultInventory(VaultInventoryState.LOCKED, AndroidVaultProfile.STRONGBOX, true).wire())
    }

    @Test fun expectationAndCustodyMatrixSurvivesANewInspectionWithoutRepair() {
        for (marker in listOf(null, AndroidVaultProfile.STRONGBOX)) {
            for (key in listOf(false, true)) for (blob in listOf(false, true)) {
                val expectedState = when {
                    !key && !blob -> if (marker == null) VaultInventoryState.EMPTY else VaultInventoryState.MISSING
                    marker == null || key != blob -> VaultInventoryState.INCONSISTENT
                    else -> VaultInventoryState.LOCKED
                }
                val result = inspectVaultInventory(Keys(key), SyntheticVaultExpectations(marker),
                    { blob }, { 2 to AndroidVaultProfile.STRONGBOX })
                assertEquals(expectedState, result.state)
                assertEquals(expectedState == VaultInventoryState.LOCKED, result.recoveryEligible)
            }
        }
        expected.readFailure = VaultFailureCode.CORRUPT
        assertEquals(VaultInventoryState.CORRUPT, inspectVaultInventory(Keys(), expected,
            { error("Bad expectation cannot inspect custody") }, { error("Cannot parse") }).state)
        expected.readFailure = VaultFailureCode.UNAVAILABLE
        assertEquals(VaultInventoryState.UNAVAILABLE, inspectVaultInventory(Keys(), expected,
            { false }, { error("Cannot parse") }).state)
        expected.readFailure = null
        val failing = Keys().apply { failure = true }
        assertEquals(VaultInventoryState.UNAVAILABLE, inspectVaultInventory(failing, expected,
            { false }, { error("Cannot parse") }).state)
    }

    @Test fun expectationCodecIsFixedLengthVersionedProfileAndNetworkBound() {
        for (network in VaultNetwork.entries) for (profile in AndroidVaultProfile.entries) {
            val bytes = VaultExpectationCodec.encode(profile, network)
            assertEquals(16, bytes.size)
            assertArrayEquals(byteArrayOf(83, 69, 65, 76, 69, 88, 80, 0, 0, 2, profile.tag, network.wire, 0, 0, 0, 0), bytes)
            assertEquals(profile, VaultExpectationCodec.decode(bytes, network))
            val malformed = (bytes.indices.filter { it != 10 }.map { index -> bytes.copyOf().also { it[index] = (it[index].toInt() xor 1).toByte() } } +
                listOf(bytes.copyOf(15), bytes.copyOf(17), bytes.copyOf().also { it[10] = 3 },
                    bytes.copyOf().also { it[9] = 1 }))
            malformed.forEach {
                try { VaultExpectationCodec.decode(it, network); fail("Malformed expectation accepted") }
                catch (failure: VaultFailure) { assertEquals(VaultFailureCode.CORRUPT, failure.code) }
            }
            // Valid custody for another network, or the historical unbound
            // form, is typed as a network mismatch and never as absence.
            val other = VaultNetwork.entries.single { it != network }
            val legacy = byteArrayOf(83, 69, 65, 76, 69, 88, 80, 0, 0, 1, profile.tag, 0, 0, 0, 0, 0)
            for (foreign in listOf(VaultExpectationCodec.encode(profile, other), legacy)) {
                try { VaultExpectationCodec.decode(foreign, network); fail("Foreign expectation accepted") }
                catch (failure: VaultFailure) { assertEquals(VaultFailureCode.NETWORK_MISMATCH, failure.code) }
            }
        }
    }

    @Test fun exactLegacyOrForeignCustodyIsRecoveryEligibleButAmbiguityIsNot() {
        val foreign = AndroidVaultStorageForm.bound(AndroidVaultProfile.STRONGBOX, VaultNetwork.MAINNET)
        val legacy = AndroidVaultStorageForm.legacy(AndroidVaultProfile.STRONGBOX)
        for (form in listOf(foreign, legacy)) {
            val marker = SyntheticVaultExpectations().apply { this.form = form }
            val keys = Keys(true)
            val result = inspectVaultInventory(keys, marker, { true }, { form.version to form.profile })
            assertEquals(VaultInventoryState.NETWORK_MISMATCH, result.state)
            assertEquals(AndroidVaultProfile.STRONGBOX, result.profile)
            assertTrue(result.recoveryEligible)
            assertEquals(1, keys.loads)
        }
        val ambiguous = SyntheticVaultKeys().apply {
            generate(AndroidVaultProfile.STRONGBOX)
            exactForm = foreign
            this.ambiguous = true
        }
        val rejected = inspectVaultInventory(ambiguous, SyntheticVaultExpectations().apply { form = foreign },
            { true }, { foreign.version to foreign.profile })
        assertEquals(VaultInventoryState.INCONSISTENT, rejected.state)
        assertFalse(rejected.recoveryEligible)
        assertEquals(mapOf("version" to 1, "state" to "networkMismatch", "recoveryEligible" to false),
            AndroidVaultInventory(VaultInventoryState.NETWORK_MISMATCH).wire())
    }

    @Test fun wrappingKeyAliasesAreNetworkBoundAndIncludeTheHistoricalAlias() {
        assertEquals("vizor_offline_vault_mainnet_v2", VaultKeyAliases.bound(VaultNetwork.MAINNET))
        assertEquals("vizor_offline_vault_testnet_v2", VaultKeyAliases.bound(VaultNetwork.TESTNET))
        assertEquals(listOf("vizor_offline_vault_v1", "vizor_offline_vault_mainnet_v2", "vizor_offline_vault_testnet_v2"),
            VaultKeyAliases.known)
        assertEquals(VaultNetwork.MAINNET, VaultNetwork.fromWire(1))
        assertEquals(VaultNetwork.TESTNET, VaultNetwork.fromWire(2))
        for (wire in listOf(0, 3, -1)) {
            try { VaultNetwork.fromWire(wire); fail("Unknown network accepted") }
            catch (failure: VaultFailure) { assertEquals(VaultFailureCode.NATIVE, failure.code) }
        }
    }
}
