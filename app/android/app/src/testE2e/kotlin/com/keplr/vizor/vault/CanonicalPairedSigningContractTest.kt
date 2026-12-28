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
            fixtureSource(1, 3),
            fixtureSource(2, 3),
            fixtureSource(3, 3),
        )
        assertEquals(frames, CanonicalPairedSigningContract.validatePrimaryCycle(frames))
        assertThrows(IllegalArgumentException::class.java) {
            CanonicalPairedSigningContract.validatePrimaryCycle(frames.reversed())
        }
        assertThrows(IllegalArgumentException::class.java) {
            CanonicalPairedSigningContract.validatePrimaryCycle(frames + listOf(frames.first()))
        }
        assertThrows(IllegalArgumentException::class.java) {
            CanonicalPairedSigningContract.validatePrimaryCycle(
                listOf(fixtureSource(1, 4), fixtureSource(2, 4)),
            )
        }
        val single = listOf(fixtureSource(1, 1))
        assertEquals(single, CanonicalPairedSigningContract.validatePrimaryCycle(single))
        assertThrows(IllegalArgumentException::class.java) {
            CanonicalPairedSigningContract.validatePrimaryCycle(listOf(fixtureSource(1, 1).dropLast(2).toByteArray()))
        }
    }

    @Test
    fun `frame-cycle hash binds order and framing`() {
        val frames = listOf(fixtureSource(1, 2), fixtureSource(2, 2))
        assertEquals(
            CanonicalPairedSigningContract.sha256(
                byteArrayOf(0, 0, 0, frames[0].size.toByte()) + frames[0] +
                    byteArrayOf(0, 0, 0, frames[1].size.toByte()) + frames[1],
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
