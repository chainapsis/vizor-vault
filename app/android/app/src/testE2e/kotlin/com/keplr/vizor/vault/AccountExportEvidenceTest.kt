package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class AccountExportEvidenceTest {
    private val identity = byteArrayOf(0xa5.toByte(), 2, 2, 3, 0, 4, 0x58, 32) +
        ByteArray(32) + byteArrayOf(5, 0xa6.toByte(), 2, 1, 3, 0x58, 96) + ByteArray(96) +
        byteArrayOf(4, 0x58, 65) + ByteArray(65) +
        byteArrayOf(5, 0x58, 96) + ByteArray(96) +
        byteArrayOf(6, 0x58, 96) + ByteArray(96) + byteArrayOf(7, 1) +
        byteArrayOf(6, 0x58, 32) + ByteArray(32)
    private val name = "Moonlit Envoy"
    private val named = byteArrayOf(0xa6.toByte()) + identity.drop(1) +
        byteArrayOf(21, 0x6d) + name.toByteArray()
    private fun refuses(block: () -> Unit) {
        try { block(); fail("Invalid evidence admitted") }
        catch (_: IllegalStateException) { }
    }
    @Test fun namedRuntimeAndStaticIdentityAreSeparate() {
        AccountExportEvidence.verify(named, identity, name)
        assertArrayEquals(identity, AccountExportEvidence.parse(named).identity)
        assertEquals(name, AccountExportEvidence.parse(named).name)
        assertNull(AccountExportEvidence.parse(identity).name)
    }
    @Test fun nameIdentityAndExactKeySetAreRequired() {
        refuses { AccountExportEvidence.verify(named, identity, "Valiant Pioneer") }
        refuses { AccountExportEvidence.verify(identity, identity, name) }
        val foreign = identity.copyOf().also { it[8] = 1 }
        refuses { AccountExportEvidence.verify(named, foreign, name) }
        val duplicate = byteArrayOf(0xa7.toByte()) + named.drop(1) + byteArrayOf(21, 0x61, 97)
        refuses { AccountExportEvidence.parse(duplicate) }
        val unknown = named.copyOf().also { it[identity.size] = 22 }
        refuses { AccountExportEvidence.parse(unknown) }
    }
    @Test fun canonicalLengthsOrderAndCompleteConsumptionAreRequired() {
        refuses { AccountExportEvidence.parse(named + byteArrayOf(0)) }
        val noncanonical = byteArrayOf(0xb8.toByte(), 6) + named.drop(1)
        refuses { AccountExportEvidence.parse(noncanonical) }
        refuses { AccountExportEvidence.parse(named.copyOf().also { it[41] = 0x66 }) }
        val swapped = named.copyOf().also { it[1] = 3 }
        refuses { AccountExportEvidence.parse(swapped) }
    }
}
