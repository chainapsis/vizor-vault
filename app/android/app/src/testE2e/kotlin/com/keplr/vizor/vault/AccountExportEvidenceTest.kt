package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class AccountExportEvidenceTest {
    private val network = byteArrayOf(0x10, 2)
    private val fingerprint = byteArrayOf(0x22, 32) + ByteArray(32)
    private val viewingKey = byteArrayOf(0x2a, 6) + "public".toByteArray()
    private val commitment = byteArrayOf(0x32, 32) + ByteArray(32)
    private val identity = network + fingerprint + viewingKey + commitment
    private val name = "Moonlit Envoy"
    private val nameTag = byteArrayOf(0xaa.toByte(), 1)
    private val named = identity + nameTag + name.length.toByte() + name.toByteArray()

    private fun refuses(block: () -> Unit) {
        try { block(); fail("Invalid evidence admitted") }
        catch (_: IllegalStateException) { }
    }

    @Test fun namedRuntimeAndStaticIdentityAreSeparate() {
        AccountExportEvidence.verify(named, identity, name)
        assertArrayEquals(identity, AccountExportEvidence.parse(named).identity)
        assertEquals(name, AccountExportEvidence.parse(named).name)
        assertNull(AccountExportEvidence.parse(identity).name)
        val longKey = network + fingerprint + byteArrayOf(0x2a, 0x80.toByte(), 1) +
            ByteArray(128) { 65 } + commitment
        val unicode = "달빛"
        val bytes = unicode.toByteArray()
        AccountExportEvidence.verify(longKey + nameTag + bytes.size.toByte() + bytes, longKey, unicode)
    }

    @Test fun unnamedFixtureBindsTheCompleteShieldedDisclosureAfterTheName() {
        val keys = byteArrayOf(0xca.toByte(), 1, 0x8c.toByte(), 1, 8, 1, 18, 36) +
            ByteArray(36) + byteArrayOf(26, 32) + ByteArray(32) + byteArrayOf(34, 64) + ByteArray(64)
        val fixture = identity + keys
        val actual = named + keys
        AccountExportEvidence.verify(actual, fixture, name)
        assertArrayEquals(fixture, AccountExportEvidence.parse(actual).identity)
        assertNull(AccountExportEvidence.parse(fixture).name)
        refuses { AccountExportEvidence.verify(named, fixture, name) }
        refuses { AccountExportEvidence.verify(actual, identity, name) }
        refuses { AccountExportEvidence.verify(actual.copyOf().also { it[it.lastIndex] = 1 }, fixture, name) }
        refuses { AccountExportEvidence.parse(named + keys.copyOf().also { it[5] = 2 }) }
        refuses { AccountExportEvidence.parse(actual.copyOf(actual.size - 1)) }
        refuses { AccountExportEvidence.parse(actual + keys) }
        refuses { AccountExportEvidence.parse(fixture + nameTag + byteArrayOf(1, 97)) }
    }

    @Test fun nameIdentityAndExactKeySetAreRequired() {
        refuses { AccountExportEvidence.verify(named, identity, "Valiant Pioneer") }
        refuses { AccountExportEvidence.verify(identity, identity, name) }
        val foreign = identity.copyOf().also { it[8] = 1 }
        refuses { AccountExportEvidence.verify(named, foreign, name) }
        refuses { AccountExportEvidence.parse(named + nameTag + byteArrayOf(1, 97)) }
        val unknown = named.copyOf().also { it[identity.size] = 0xb2.toByte() }
        refuses { AccountExportEvidence.parse(unknown) }
        refuses { AccountExportEvidence.parse(identity + nameTag + byteArrayOf(1, -1)) }
        refuses { AccountExportEvidence.parse(identity + nameTag + byteArrayOf(65) + ByteArray(65)) }
    }

    @Test fun canonicalLengthsOrderAndCompleteConsumptionAreRequired() {
        val fields = fingerprint + viewingKey + commitment
        for (invalid in listOf(
            named + byteArrayOf(0),
            byteArrayOf(0x10, 0x82.toByte(), 0) + fields,
            network + byteArrayOf(0x18, 0) + fields,
            network + viewingKey + fingerprint + commitment,
            network + byteArrayOf(0x22, 0xa0.toByte(), 0) + ByteArray(32) + viewingKey + commitment,
            identity + nameTag + byteArrayOf(0x80.toByte()),
            identity + nameTag + byteArrayOf(0x80.toByte(), 0x80.toByte(), 1),
            identity.copyOf(identity.size - 1),
        )) refuses { AccountExportEvidence.parse(invalid) }
    }
}
