package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class RecoveryInputRequestTest {
    private fun identity(): Map<String, Any?> = mapOf("version" to 1,
        "id" to "1".repeat(64), "generation" to 1L, "revision" to 2L,
        "operation" to "2".repeat(64))
    @Test fun onlyExactPurposeShapesAndPositiveIntegerIdentityAreAccepted() {
        for (method in listOf("recoveryInput.begin", "recoveryInput.cancel")) {
            assertNotNull(RecoveryInputRequest.parse(method, identity()))
            assertNull(RecoveryInputRequest.parse(method, identity() + ("extra" to true)))
            for (key in identity().keys) assertNull(RecoveryInputRequest.parse(method, identity() - key))
            for (value in listOf(0, -1L, true, 1.0, "1")) {
                assertNull(RecoveryInputRequest.parse(method, identity() + ("generation" to value)))
                assertNull(RecoveryInputRequest.parse(method, identity() + ("revision" to value)))
            }
            for (key in listOf("id", "operation")) for (value in listOf("", "A".repeat(64), "1".repeat(65)))
                assertNull(RecoveryInputRequest.parse(method, identity() + (key to value)))
            for (version in listOf(true, 1L, 1.0, 2))
                assertNull(RecoveryInputRequest.parse(method, identity() + ("version" to version)))
        }
        assertNull(RecoveryInputRequest.parse("recoveryInput.unknown", identity()))
    }
    @Test fun submitRequiresExactlyTwentyFourBoundedIndicesAndOneToken() {
        val token = ByteArray(32) { 7 }
        val indices = ByteArray(48)
        try {
            val fields = identity() + mapOf("token" to token, "indices" to indices)
            val parsed = checkNotNull(RecoveryInputRequest.parse("recoveryInput.submit", fields))
            assertSame(token, parsed.token) // Borrowed only; owner adopts before receive returns.
            assertSame(indices, parsed.indices)
            for (size in listOf(0, 31, 33))
                assertNull(RecoveryInputRequest.parse("recoveryInput.submit", fields + ("token" to ByteArray(size))))
            for (size in listOf(0, 47, 49))
                assertNull(RecoveryInputRequest.parse("recoveryInput.submit", fields + ("indices" to ByteArray(size))))
            for (position in 0 until 24) {
                indices[position * 2] = 8
                assertNull(RecoveryInputRequest.parse("recoveryInput.submit", fields))
                indices[position * 2] = 7
                indices[position * 2 + 1] = 255.toByte()
                assertNotNull(RecoveryInputRequest.parse("recoveryInput.submit", fields))
                indices.fill(0)
            }
            assertNull(RecoveryInputRequest.parse("recoveryInput.begin", fields))
            assertNull(RecoveryInputRequest.parse("recoveryInput.submit", fields + ("extra" to true)))
        } finally { token.fill(0); indices.fill(0) }
    }
}
