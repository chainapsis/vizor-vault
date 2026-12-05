package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class CredentialOperationRegistryTest {
    @Test fun pendingNativeSetupCannotBlockPrivacyOrRevokeAndFailureWaitsForActualDrain() {
        val events = mutableListOf<String>()
        val replies = mutableListOf<CredentialOperationStep>()
        val registry = registry(events)
        val owner = registry.admit("3".repeat(64), replies::add, { true }, { events += "native-cancel" })
        var privacy: CredentialOperationReply? = null
        registry.receive(CredentialOperationCommand.PrivacyReady(AppPrivacyTuple(1, 1, AppPrivacyState.LOCKED))) { privacy = it }
        assertEquals("unsafe", privacy!!.fields()["status"])
        val revoked = mutableListOf<CredentialOperationReply>()
        registry.receive(CredentialOperationCommand.Revoke(owner.operation), revoked::add)
        assertEquals(listOf("native-cancel"), events)
        assertTrue(replies.isEmpty())
        assertTrue(revoked.isEmpty())
        assertTrue(registry.hasPrivateWork)
        val failed = mapOf("version" to 1, "id" to "4".repeat(64), "generation" to 1L,
            "revision" to 3L, "phase" to "failed", "code" to "vault_recovery_interrupted")
        owner.completed("completed", value = failed)
        assertEquals(failed, ((replies.single().fields()["result"] as Map<*, *>)["value"]))
        assertEquals("done", revoked.single().fields()["next"])
        assertFalse(registry.hasPrivateWork)
    }

    private fun registry(events: MutableList<String>) = CredentialOperationRegistry({ true },
        { events += "protect" }, { _, reason -> events += reason },
        { it(CredentialOperationReply.Attached) }, { CredentialOperationReply.Privacy(AppPrivacyReadyStatus.UNSAFE) })

    @Test fun retiredEngineKeepsTheActualParentUntilDrainAndCannotAdmitAnotherOperation() {
        val events = mutableListOf<String>()
        val replies = mutableListOf<CredentialOperationStep>()
        val registry = registry(events)
        val owner = registry.admit("1".repeat(64), replies::add, { true }, { events += "drain" })
        registry.engineDetached()
        assertEquals(listOf("protect", "detached", "drain"), events)
        assertTrue(replies.isEmpty())
        assertEquals(VaultFailureCode.INACTIVE, assertThrows(VaultFailure::class.java) {
            registry.admit("2".repeat(64), {}, { true }, {})
        }.code)
        owner.completed("cancelled")
        assertEquals(1, replies.size)
        assertFalse(registry.hasPrivateWork)
        registry.receive(CredentialOperationCommand.Revoke("1".repeat(64))) {
            assertEquals("staleOperation", it.fields()["code"])
        }
    }

    @Test fun lateOldEngineOrOldOperationCannotCancelTheSuccessor() {
        val events = mutableListOf<String>()
        val registry = registry(events)
        val first = registry.admit("1".repeat(64), {}, { true }, { fail("Old parent already settled") })
        first.completed("completed")
        var cancelled = 0
        val next = registry.admit("2".repeat(64), {}, { true }, { cancelled++ })
        first.retire("background")
        registry.receive(CredentialOperationCommand.Revoke("1".repeat(64))) {
            assertEquals("staleOperation", it.fields()["code"])
        }
        assertEquals(0, cancelled)
        assertTrue(registry.hasPrivateWork)
        assertTrue(events.isEmpty())
        next.completed("completed")
        registry.engineDetached()
    }
}
