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

    @Test fun accountDisplayRequiresBoundedSuccessfulNativeJson() {
        val valid = "{\"ok\":true,\"kind\":\"account\",\"frames\":[]}".encodeToByteArray()
        assertSame(valid, AccountReveal.validateDisplay(valid))
        for (invalid in listOf(
            byteArrayOf(),
            "{\"ok\":false}".encodeToByteArray(),
            "{\"kind\":\"account\",\"ok\":true}".encodeToByteArray(),
            "{\"ok\":true,\"kind\":\"account\"}".encodeToByteArray(),
            "{}".encodeToByteArray(),
            ByteArray(96 * 1024 + 1),
        )) {
            try {
                AccountReveal.validateDisplay(invalid)
                fail("Expected invalid native display")
            } catch (failure: VaultFailure) {
                assertEquals(VaultFailureCode.NATIVE, failure.code)
            }
        }
    }
    @Test fun pairingRendererRequiresItsExactCurrentHeaderAndErasesAllInputs() {
        val json = "{\"ok\":true,\"kind\":\"account\",\"frames\":[]}".encodeToByteArray()
        fun packet(status: Int = 0, kind: Int = 0, remaining: Int = 0, body: ByteArray = json) =
            java.nio.ByteBuffer.allocate(12 + body.size).putInt(status).putInt(kind).putInt(remaining).put(body).array()
        val valid = packet()
        val displayed = consumeNativeAccountDisplayPacket(valid)
        assertArrayEquals(json, displayed); assertTrue(valid.all { it == 0.toByte() })
        displayed.fill(0)
        for (invalid in listOf(
            byteArrayOf(), ByteArray(4), ByteArray(11), packet().copyOf(13),
            packet(kind = 1, remaining = 1), packet(kind = 2), packet(remaining = 1),
            packet(status = 5), packet(status = 7, body = byteArrayOf()),
            packet(body = byteArrayOf()), packet(body = "{\"ok\":false}".encodeToByteArray()),
            packet(body = ByteArray(96 * 1024 + 1)),
            java.nio.ByteBuffer.allocate(4 + json.size).putInt(0).put(json).array(),
        )) {
            try { consumeNativeAccountDisplayPacket(invalid); fail("Invalid current pairing packet accepted") }
            catch (_: VaultFailure) { assertTrue(invalid.all { it == 0.toByte() }) }
        }
        val expired = packet(status = 5, body = byteArrayOf())
        try { consumeNativeAccountDisplayPacket(expired); fail("Expired renderer accepted") }
        catch (failure: VaultFailure) { assertEquals(VaultFailureCode.EXPIRED, failure.code); assertTrue(expired.all { it == 0.toByte() }) }
        val rejectedBody = "{\"ok\":false}".encodeToByteArray()
        try { AccountReveal.validateOwnedDisplay(rejectedBody); fail("Rejected body retained") }
        catch (_: VaultFailure) { assertTrue(rejectedBody.all { it == 0.toByte() }) }
        // Legacy response uses its own actual four-byte entrypoint, without a fallback.
        val response = java.nio.ByteBuffer.allocate(4 + json.size).putInt(0).put(json).array()
        assertArrayEquals(json, consumeNativeDisplayPacket(response)); assertTrue(response.all { it == 0.toByte() })
    }

}
