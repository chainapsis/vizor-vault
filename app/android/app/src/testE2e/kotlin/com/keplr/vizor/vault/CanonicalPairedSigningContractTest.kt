package com.keplr.vizor.vault

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class CanonicalPairedSigningContractTest {
    private val source = CanonicalPairedSource(
        network = "mainnet",
        vaultCommit = "a".repeat(40),
        vaultTree = "b".repeat(40),
        companionCommit = "c".repeat(40),
        companionTree = "d".repeat(40),
    )

    @Test
    fun `source identity is exact and bounded`() {
        CanonicalPairedSigningContract.validateSource(source)
        CanonicalPairedSigningContract.validateSelectedNetwork(source, "mainnet")
        assertThrows(IllegalArgumentException::class.java) {
            CanonicalPairedSigningContract.validateSource(source.copy(network = "regtest"))
        }
        assertThrows(IllegalArgumentException::class.java) {
            CanonicalPairedSigningContract.validateSource(source.copy(companionTree = "head"))
        }
        assertThrows(IllegalArgumentException::class.java) {
            CanonicalPairedSigningContract.validateSelectedNetwork(source, "testnet")
        }
    }

    @Test
    fun `primary cycle requires one exact ordered multipart pass`() {
        val frames = listOf(
            "ur:test-request/1-3/lpadamcs",
            "ur:test-request/2-3/oeadgdst",
            "ur:test-request/3-3/axhdclao",
        )
        assertEquals(frames, CanonicalPairedSigningContract.validatePrimaryCycle(frames))
        assertThrows(IllegalArgumentException::class.java) {
            CanonicalPairedSigningContract.validatePrimaryCycle(frames.reversed())
        }
        assertThrows(IllegalArgumentException::class.java) {
            CanonicalPairedSigningContract.validatePrimaryCycle(frames + frames.first())
        }
        assertThrows(IllegalArgumentException::class.java) {
            CanonicalPairedSigningContract.validatePrimaryCycle(
                listOf("ur:test-request/1-4/lpadamcs", "ur:test-request/2-4/oeadgdst"),
            )
        }
        val single = listOf("ur:test-request/1-1/lpadamcs")
        assertEquals(single, CanonicalPairedSigningContract.validatePrimaryCycle(single))
        assertThrows(IllegalStateException::class.java) {
            CanonicalPairedSigningContract.validatePrimaryCycle(listOf("ur:test-request/lpadamcs"))
        }
    }

    @Test
    fun `frame-cycle hash binds order and framing`() {
        val frames = listOf("ur:test-request/1-2/lpadamcs", "ur:test-request/2-2/oeadgdst")
        assertEquals(
            CanonicalPairedSigningContract.sha256(
                "${frames[0]}\n${frames[1]}\n".encodeToByteArray(),
            ),
            CanonicalPairedSigningContract.frameCycleSha256(frames),
        )
    }

    @Test
    fun `request source matches the explicit closed profile`() {
        val ordinary = "companion-native-signing-round"
        val voting = "companion-native-voting-signing-round"
        for (profile in CanonicalPairedProfile.entries) {
            val expected = if (profile == CanonicalPairedProfile.ORDINARY) ordinary else voting
            assertEquals(expected, profile.requestSource)
            CanonicalPairedSigningContract.validateRequestSource(expected, profile)
            for (foreign in listOf(if (expected == ordinary) voting else ordinary, "", "voting")) {
                assertThrows(IllegalArgumentException::class.java) {
                    CanonicalPairedSigningContract.validateRequestSource(foreign, profile)
                }
            }
        }
    }
}
