package com.keplr.vizor.vault

import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class CredentialOperationProtocolTest {
    private val fixtures = JSONObject(File("../../../fixtures/app/credential_operation_v1.json").readText())
    private fun value(input: Any?, key: String? = null): Any? = when (input) {
        JSONObject.NULL -> null
        is JSONObject -> input.keys().asSequence().associateWith { value(input.get(it), it) }
        is JSONArray -> if (key in setOf("token", "primary", "confirmation"))
            ByteArray(input.length()) { input.getInt(it).toByte() }
            else (0 until input.length()).map { value(input.get(it)) }
        else -> input
    }
    private fun fields(key: String): Map<String, Any?> = value(fixtures.getJSONObject(key)) as Map<String, Any?>
    private fun decode(command: Map<String, Any?>, method: String = "verify") =
        CredentialOperationProtocol.parse(method, command)

    @Test fun canonicalDartRequestsAreAcceptedWithExactByteTypes() {
        val verify = fields("verify")
        val request = decode(verify) as CredentialOperationCommand.Submit
        assertEquals(verify["operation"], request.operation)
        assertEquals(WalletCredentialMethod.PIN, request.method)
        assertArrayEquals(verify["token"] as ByteArray, request.token)
        assertArrayEquals(verify["primary"] as ByteArray, request.primary)
        assertFalse(request.commit)
        assertNull(request.confirmation)
        assertTrue(decode(fields("revoke"), "revoke") is CredentialOperationCommand.Revoke)
        assertTrue(decode(fields("privacyReady"), "privacyReady") is CredentialOperationCommand.PrivacyReady)
        assertSame(CredentialOperationCommand.PrivacyAttach, decode(mapOf("version" to 1), "privacyAttach"))
        CredentialOperationProtocol.erase(verify)
        assertTrue(request.token.all { it == 0.toByte() })
        assertTrue(request.primary.all { it == 0.toByte() })
    }

    @Test fun closedSchemaRejectsLegacyMethodsUnknownFieldsAndOtherCodecTypes() {
        val verify = fields("verify")
        for (method in listOf("issueToken", "attach", "detach", "submitCredential", "credentialAction", "retireCredential"))
            assertNull(decode(verify, method))
        for (bad in listOf(verify + ("version" to true), verify + ("version" to 1.0),
            verify + ("extra" to 0), verify - "confirmation", verify + ("operation" to "a".repeat(63)),
            verify + ("operation" to "A".repeat(64)), verify + ("method" to "biometric"),
            verify + ("token" to ByteArray(32)), verify + ("token" to ByteArray(31) { 1 }),
            verify + ("token" to ByteArray(33) { 1 }), verify + ("token" to (1..32).toList()),
            verify + ("primary" to (1..6).toList()), verify + ("primary" to ByteArray(6) { 0x80.toByte() }),
            verify + ("confirmation" to byteArrayOf(1)))) assertNull(decode(bad))
        assertNull(decode(mapOf("version" to 1, "extra" to false), "privacyAttach"))
    }

    @Test fun combinedPasswordCommitAndWholeInputBoundsRetainExistingSecurityRules() {
        val password = "PublicFixture1!".toByteArray(Charsets.US_ASCII)
        val commit = fields("verify") + mapOf("method" to "password", "primary" to password,
            "confirmation" to password.copyOf())
        assertTrue(decode(commit, "commit") is CredentialOperationCommand.Submit)
        assertNull(decode(commit, "verify"))
        assertNull(decode(commit + ("confirmation" to null), "commit"))
        assertNull(decode(commit + ("primary" to ByteArray(65) { 65 }), "commit"))
        assertNull(decode(commit + ("confirmation" to ByteArray(7) { 65 }), "commit"))
        assertNull(decode(commit + ("primary" to "abcdefgh".toByteArray()), "commit"))
        assertNull(decode(fields("verify") + ("confirmation" to password), "commit"))
        CredentialOperationProtocol.erase(commit)
        assertTrue(password.all { it == 0.toByte() })
    }

    @Test fun typedNativeStepsEncodeExactlyTheSharedDartFixtureEnvelopes() {
        val steps = fixtures.getJSONArray("validSteps")
        for (index in 0 until steps.length()) {
            val expected = value(steps.getJSONObject(index)) as Map<String, Any?>
            val operation = expected["operation"] as String
            val step = when (expected["next"]) {
                "needCredential" -> CredentialOperationStep.Need(operation, expected["purpose"] as String,
                    if (expected["method"] == "pin") WalletCredentialMethod.PIN else WalletCredentialMethod.PASSWORD,
                    (expected["remainingDelayMs"] as Number).toLong(), expected["token"] as ByteArray, expected["feedback"] as String)
                "done" -> {
                    val result = expected["result"] as Map<*, *>
                    CredentialOperationStep.Done(operation, result["outcome"] as String, result["selectionSession"] as String?,
                        result["biometricEnrollmentRetired"] as Boolean, result["value"] as Map<String, Any?>?)
                }
                "failed" -> CredentialOperationStep.Failed(operation,
                    CredentialOperationFailure.entries.single { it.wire == expected["code"] })
                else -> error("Unknown canonical fixture")
            }
            val encoded = StandardMethodCodec.INSTANCE.encodeSuccessEnvelope(step.fields())
            assertTrue(encoded.position() <= CredentialOperationProtocol.maxEnvelopeBytes)
            val decoded = StandardMethodCodec.INSTANCE.decodeEnvelope(encoded.apply { flip() })
            // Canonical JSON normalizes number widths/typed-array notation only.
            fun normalized(item: Any?): Any? = when (item) {
                is ByteArray -> item.map { it.toInt() and 255 }
                is Number -> item.toLong()
                is Map<*, *> -> item.entries.associate { it.key to normalized(it.value) }
                else -> item
            }
            assertEquals(normalized(expected), normalized(decoded))
        }
    }

    @Test fun nativeStepConstructionCannotPublishNoncanonicalSecurityFacts() {
        val operation = fields("verify")["operation"] as String
        val token = ByteArray(32) { 1 }
        for (delay in listOf(-1L, 3_600_001L)) assertThrows(IllegalArgumentException::class.java) {
            CredentialOperationStep.Need(operation, "unlock", WalletCredentialMethod.PIN, delay, token)
        }
        assertThrows(IllegalArgumentException::class.java) {
            CredentialOperationStep.Need(operation, "confirm", WalletCredentialMethod.PASSWORD, 0, token)
        }
        assertThrows(IllegalArgumentException::class.java) {
            CredentialOperationStep.Need(operation, "unlock", WalletCredentialMethod.PIN, 0, token, "delayed")
        }
        assertThrows(IllegalArgumentException::class.java) {
            CredentialOperationStep.Done(operation, "cancelled", biometricEnrollmentRetired = true)
        }
        assertThrows(IllegalArgumentException::class.java) { CredentialOperationStep.Done(operation, "completed", "rust-pointer") }
        val step = CredentialOperationStep.Need(operation, "unlock", WalletCredentialMethod.PIN, 0, token)
        val first = step.fields()
        CredentialOperationProtocol.erase(first)
        assertArrayEquals(ByteArray(32) { 1 }, step.fields()["token"] as ByteArray)
    }

    @Test fun privacyIdentityRejectsScreenNamesRustSessionsAndNonpositiveEpochs() {
        val canonical = fields("privacyReady")
        assertEquals(fields("privacyCover"), CredentialOperationProtocol.privacy(canonical)!!.fields().mapValues {
            if (it.value is Long) (it.value as Long).toInt() else it.value
        })
        for (bad in listOf(canonical + ("coverEpoch" to 0), canonical + ("selectionEpoch" to -1L),
            canonical + ("selectionEpoch" to "0200000000000000"), canonical + ("coverEpoch" to true),
            canonical + ("state" to "home"), canonical + ("screen" to "locked")))
            assertNull(CredentialOperationProtocol.privacy(bad))
    }
}
