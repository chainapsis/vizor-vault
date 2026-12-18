package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class AccountRevealTest {
    @Test fun revealAndCancellationRequireAnExactVersionedOpaqueId() {
        val id = "ab".repeat(32)
        val request = mapOf("version" to 1, "id" to id)
        assertEquals(id, AccountReveal.parse(request))
        for (invalid in listOf(null, request - "id", request + ("version" to true), request + ("version" to 1.0),
            request + ("id" to id.uppercase()), request + ("id" to id.drop(1)), request + ("seed" to byteArrayOf()))) {
            assertNull(AccountReveal.parse(invalid))
        }
    }

    @Test fun displayPacketsKeepTheirStatusAndAreErased() {
        val json = "{\"ok\":true,\"kind\":\"account\",\"frames\":[]}".encodeToByteArray()
        fun consume(packet: ByteArray) = AccountReveal.consumeDisplay(packet, ::vaultAccountDisplayFailure)
        val valid = java.nio.ByteBuffer.allocate(4 + json.size).putInt(0).put(json).array()
        assertArrayEquals(json, consume(valid))
        assertTrue(valid.all { it == 0.toByte() })
        for ((packet, code) in listOf(ByteArray(3) { 1 } to VaultFailureCode.NATIVE,
            java.nio.ByteBuffer.allocate(4).putInt(5).array() to VaultFailureCode.EXPIRED)) {
            assertEquals(code, assertThrows(VaultFailure::class.java) { consume(packet) }.code)
            assertTrue(packet.all { it == 0.toByte() })
        }
    }
}
