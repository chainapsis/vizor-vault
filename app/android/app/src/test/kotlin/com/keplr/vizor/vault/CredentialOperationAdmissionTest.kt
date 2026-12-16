package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodChannel
import org.junit.Assert.*
import org.junit.Test

class CredentialOperationAdmissionTest {
    private val operation = "3".repeat(64)
    private class Reply : MethodChannel.Result {
        var value: Any? = null
        var code: String? = null
        var details: Any? = null
        var calls = 0
        override fun success(result: Any?) { calls++; value = result }
        override fun error(code: String, message: String?, details: Any?) {
            calls++; this.code = code; this.details = details
        }
        override fun notImplemented() { calls++ }
    }
    private fun registry() = CredentialOperationRegistry(PrivateWorkEffects { TestPrivateWork() }, { true }, {}, { _, _ -> },
        { it(CredentialOperationReply.Attached) }, { CredentialOperationReply.Privacy(AppPrivacyReadyStatus.UNSAFE) })

    @Test fun admittedSigningRefusalIsNotACredentialDenialOrASignedResponse() {
        for ((failure, expected) in listOf(
            nativeStatusFailure(33) to mapOf("nativeStatus" to 33L),
            VaultFailure(VaultFailureCode.BINDING_MISMATCH) to mapOf("code" to "binding_mismatch"),
        )) {
            val reply = Reply()
            val operations = registry()
            val start = CredentialOperationAdmission(operation, operations, reply)
            start.admit({ true }, {})
            val refusal = checkNotNull(failure.signingRefusal("request"))
            start.success(refusal)
            val step = reply.value as Map<*, *>
            assertEquals("done", step["next"])
            val receipt = step["result"] as Map<*, *>
            assertEquals("completed", receipt["outcome"])
            assertEquals(mapOf("version" to 1, "kind" to "sharedSpend", "id" to "request",
                "phase" to "error", "result" to expected), receipt["value"])
            assertEquals(1, reply.calls)
            assertFalse(operations.hasPrivateWork)
        }
        for (code in listOf(VaultFailureCode.DENIED, VaultFailureCode.STORAGE, VaultFailureCode.CUSTODY_MISSING)) {
            assertNull(VaultFailure(code).signingRefusal("request"))
        }
        assertNull(nativeStatusFailure(9).signingRefusal("request"))
    }

    @Test fun preAdmissionCustodyErrorsRetainTheirExactTypedCodeAndFixedDetails() {
        for (code in listOf("vault_custody_missing", "vault_custody_corrupt", "vault_storage")) {
            val reply = Reply()
            val start = CredentialOperationAdmission(operation, registry(), reply)
            val diagnostic = mapOf("diagnostic" to "rootState")
            start.error(code, "Provider text is not credential protocol data", diagnostic)
            assertEquals(code, reply.code)
            assertSame(diagnostic, reply.details)
            assertNull(start.owner)
            assertEquals(1, reply.calls)
        }
    }

    @Test fun admittedCustodyFailuresReachTheChannelAsExactTerminalCodes() {
        for ((native, wire) in listOf(
            "vault_custody_missing" to "custodyMissing",
            "vault_custody_corrupt" to "custodyCorrupt",
            "vault_corrupt" to "unavailable",
            "vault_custody_corrupt_extra" to "unavailable",
        )) {
            val reply = Reply()
            val operations = registry()
            val start = CredentialOperationAdmission(operation, operations, reply)
            start.admit({ true }, {})
            start.error(native, "Provider text", mapOf("ignored" to true))
            val terminal = mapOf("version" to 1, "operation" to operation, "next" to "failed", "code" to wire)
            assertEquals(native, terminal, reply.value)
            assertNull(reply.code)
            assertEquals(1, reply.calls)
            assertFalse(operations.hasPrivateWork)
            operations.receive(CredentialOperationCommand.Revoke(operation)) { assertEquals(terminal, it.fields()) }
        }
    }

    @Test fun nativeSettlementAfterAdmissionUsesOnlyTheClosedUnionAndIgnoresDuplicateCompletion() {
        val reply = Reply()
        val start = CredentialOperationAdmission(operation, registry(), reply)
        start.admit({ true }, {})
        start.error("vault_storage", "Provider text", mapOf("unexpected" to "private provider field"))
        start.success(mapOf("status" to "changed"))
        assertNull(reply.code)
        assertEquals(mapOf("version" to 1, "operation" to operation, "next" to "failed", "code" to "cleanupUncertain"), reply.value)
        assertEquals(1, reply.calls)
    }

    @Test fun committedChangeAndItsNewRustSelectionAreOneObservableReceipt() {
        val reply = Reply()
        val start = CredentialOperationAdmission(operation, registry(), reply,
            selectionSession = { assertEquals("changed", it?.get("status")); "4".repeat(16) })
        start.admit({ true }, {})
        val purpose = mapOf("version" to 1, "id" to "5".repeat(64), "status" to "changed")
        start.success(purpose)
        val fields = reply.value as Map<*, *>
        val result = fields["result"] as Map<*, *>
        assertEquals("completed", result["outcome"])
        assertEquals("4".repeat(16), result["selectionSession"])
        assertEquals(purpose, result["value"])
        start.owner!!.revoke { assertEquals(fields, it.fields()) }
        assertEquals(1, reply.calls)
    }

    @Test fun confirmedBiometricRetirementIsReportedOnlyWithSuccessfulCompletion() {
        for (status in listOf("opened", "cancelled")) {
            val reply = Reply()
            val start = CredentialOperationAdmission(operation, registry(), reply)
            start.admit({ true }, {}).recordBiometricEnrollmentRetired()
            start.success(mapOf("version" to 1, "status" to status))
            val result = (reply.value as Map<*, *>)["result"] as Map<*, *>
            assertEquals(status == "opened", result["biometricEnrollmentRetired"])
            assertEquals(if (status == "opened") "completed" else "cancelled", result["outcome"])
        }
    }

    @Test fun settledCredentialLessSuccessNeverRegistersNewWorkAndRetainsItsExactReceipt() {
        val registry = CredentialOperationRegistry(PrivateWorkEffects {
            fail("A settled purpose cannot request a fresh work registration")
            TestPrivateWork()
        }, { false }, {}, { _, _ -> }, { it(CredentialOperationReply.Attached) },
            { CredentialOperationReply.Privacy(AppPrivacyReadyStatus.UNSAFE) })
        val reply = Reply()
        val start = CredentialOperationAdmission(operation, registry, reply)
        val committed = mapOf("version" to 1, "status" to "opened")
        start.success(committed)
        assertNull(start.owner)
        assertNull(reply.code)
        val fields = reply.value as Map<*, *>
        assertEquals("completed", (fields["result"] as Map<*, *>)["outcome"])
        assertEquals(committed, (fields["result"] as Map<*, *>)["value"])
        assertFalse(registry.hasPrivateWork)
        registry.receive(CredentialOperationCommand.Revoke(operation)) {
            assertEquals(fields, (it as CredentialOperationReply.Step).step.fields())
        }
        assertEquals(1, reply.calls)
    }

    @Test fun aPrivacyPublicationFailureCannotStrandTheAlreadySettledNativeFailure() {
        val reply = Reply()
        val start = CredentialOperationAdmission(operation, registry(), reply,
            nativeFailure = { throw IllegalStateException() })
        start.admit({ true }, {})
        start.error("vault_storage", null, null)
        assertEquals("cleanupUncertain", (reply.value as Map<*, *>)["code"])
        assertEquals(1, reply.calls)
    }

    @Test fun sharedSpendPreAdmissionRefusalNeverAdmitsAnOperation() {
        val reply = Reply()
        val start = CredentialOperationAdmission(operation, registry(), reply)
        val refusal = mapOf("version" to 1, "kind" to "sharedSpend", "id" to "6".repeat(64),
            "phase" to "error", "result" to mapOf("code" to "busy"))
        start.success(refusal)
        assertEquals(refusal, reply.value)
        assertNull(start.owner)
    }
}
