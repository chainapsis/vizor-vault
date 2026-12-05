package com.keplr.vizor.vault

import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import org.junit.Assert.*
import org.junit.Test

class SecretCredentialProtocolTest {
    private val identity = mapOf<String, Any>(
        "version" to 1, "id" to 7L, "generation" to 2, "revision" to 3L,
    )
    private fun submission() = identity + mapOf(
        "primary" to byteArrayOf(49, 50, 51, 52, 53, 54), "confirmation" to null,
    )

    @Test fun fixedStatusRepliesAreOnlyTheBoundedTypedSuccessEnvelope() {
        for (status in SecretCredentialStatus.entries) {
            val encoded = status.envelope()
            assertArrayEquals(byteArrayOf(0, 8, 2, 1, status.wire.toByte()), encoded)
            assertArrayEquals(byteArrayOf(1, status.wire.toByte()),
                StandardMethodCodec.INSTANCE.decodeEnvelope(ByteBuffer.wrap(encoded)) as ByteArray)
        }
    }

    @Test fun attachmentCannotSmuggleAnIdentityOrAnOldVersion() {
        assertSame(SecretCredentialRequest.Attach, SecretCredentialProtocol.parse("attach", mapOf("version" to 1)))
        assertSame(SecretCredentialRequest.Detach, SecretCredentialProtocol.parse("detach", mapOf("version" to 1)))
        for (fields in listOf(identity, mapOf("version" to 2), mapOf("version" to 1L),
                mapOf("version" to true), mapOf("version" to 1, "primary" to ByteArray(6)))) {
            assertNull(SecretCredentialProtocol.parse("attach", fields))
        }
    }

    @Test fun identityRejectsNonIntegersZeroAndExpandedSchemas() {
        for (field in listOf("id", "generation", "revision")) {
            for (bad in listOf(null, false, 0, -1L, Long.MIN_VALUE, 1.0, "7")) {
                assertNull(SecretCredentialProtocol.parse("submitCredential", submission() + (field to bad)))
            }
        }
        assertNotNull(SecretCredentialProtocol.parse("submitCredential", submission()))
        assertNull(SecretCredentialProtocol.parse("submitCredential", submission() + ("extra" to true)))
        assertNull(SecretCredentialProtocol.parse("submitCredential", submission() - "confirmation"))
        assertNull(SecretCredentialProtocol.parse("unknown", submission()))
    }

    @Test fun onlyWholeTypedCredentialsAndClosedActionsAreAccepted() {
        for (bad in listOf("123456", listOf(49, 50, 51, 52, 53, 54), ByteArray(5), ByteArray(7), ByteArray(65))) {
            assertNull(SecretCredentialProtocol.parse("submitCredential", submission() + ("primary" to bad)))
        }
        val combined = identity + mapOf("primary" to ByteArray(64), "confirmation" to ByteArray(64))
        assertNotNull(SecretCredentialProtocol.parse("submitCredential", combined))
        assertNull(SecretCredentialProtocol.parse("submitCredential", combined + ("confirmation" to ByteArray(65))))
        for (action in listOf("back", "cancel", "switchToPin", "switchToPassword")) {
            assertNotNull(SecretCredentialProtocol.parse("credentialAction", identity + ("action" to action)))
        }
        assertNull(SecretCredentialProtocol.parse("credentialAction", identity + ("action" to "authorize")))
        assertNull(SecretCredentialProtocol.parse("credentialAction", identity + mapOf("action" to "back", "primary" to ByteArray(6))))
    }

    @Test fun retirementAcceptsOnlyTheExactIdentitySchemaWithoutAnyCredentialOrAction() {
        assertNotNull(SecretCredentialProtocol.parse("retireCredential", identity))
        for (field in listOf("id", "generation", "revision")) {
            for (bad in listOf(null, false, 0, -1L, 1.0, "7")) {
                assertNull(SecretCredentialProtocol.parse("retireCredential", identity + (field to bad)))
            }
            assertNull(SecretCredentialProtocol.parse("retireCredential", identity - field))
        }
        for (extra in listOf("primary" to ByteArray(6), "confirmation" to null,
                "action" to "cancel", "reason" to "background", "extra" to true)) {
            assertNull(SecretCredentialProtocol.parse("retireCredential", identity + extra))
        }
        assertNull(SecretCredentialProtocol.parse("retireCredential", identity + ("version" to 1L)))
        assertNull(SecretCredentialProtocol.parse("retireCredential", identity + ("version" to 2)))
        assertNull(SecretCredentialProtocol.parse("retireCredential", mapOf("version" to 1)))
    }

    @Test fun rejectedDecodedTypedArraysAreStillWipedIncludingUnknownFields() {
        val primary = ByteArray(64) { 49 }
        val extra = ByteArray(16) { 50 }
        val fields = identity + mapOf("primary" to primary, "confirmation" to null,
            "unknown" to listOf(mapOf("nested" to extra)))
        assertNull(SecretCredentialProtocol.parse("submitCredential", fields))
        SecretCredentialProtocol.eraseDecodedInputs(fields)
        assertTrue(primary.all { it == 0.toByte() })
        assertTrue(extra.all { it == 0.toByte() })
    }
}
