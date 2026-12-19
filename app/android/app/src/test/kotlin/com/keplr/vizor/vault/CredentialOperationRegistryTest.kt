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

    private fun registry(events: MutableList<String>, effects: PrivateWorkEffects = PrivateWorkEffects { TestPrivateWork() }) = CredentialOperationRegistry(effects, { true },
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

    @Test fun rustRetirementWaitsForTheExactNativePurposeAndDoesNotRetireItsSuccessor() {
        val work = TestPrivateWork()
        val kinds = mutableListOf<Int>()
        val effects = PrivateWorkEffects { kinds.add(it); work }
        val events = mutableListOf<String>()
        val registry = registry(events, effects)
        val owner = registry.admit("1".repeat(64), {}, { true }, { events += "drain" })
        val ticket = work.pending.single()
        assertEquals(listOf(PrivateWorkCode.CREDENTIAL), kinds)
        effects.applyRetirements()
        assertTrue(events.isEmpty())
        work.retirements[ticket] = PrivateWorkRetirement.LOCK
        effects.applyRetirements(); effects.applyRetirements()
        assertEquals(listOf("protect", "lock", "drain"), events)
        assertEquals(setOf(ticket), work.pending)
        owner.completed("cancelled")
        assertTrue(work.pending.isEmpty())
        val next = registry.admit("2".repeat(64), {}, { true }, { fail("Successor was not retired") })
        effects.applyRetirements()
        assertTrue(registry.hasPrivateWork)
        assertEquals(1, work.pending.size)
        next.completed("completed")
        assertTrue(work.pending.isEmpty())
        assertFalse(work.faulted)
    }

    @Test fun rustRefusalDoesNotAdmitANativeCredentialParent() {
        val work = TestPrivateWork().also { it.refuseBegin = true }
        val registry = registry(mutableListOf(), PrivateWorkEffects { work })
        assertEquals(VaultFailureCode.BUSY, assertThrows(VaultFailure::class.java) {
            registry.admit("1".repeat(64), {}, { true }, { fail("No parent admitted") })
        }.code)
        assertFalse(registry.hasPrivateWork)
        assertTrue(work.pending.isEmpty())
    }

    @Test fun uncertainCredentialCleanupPoisonsTheSharedRegistry() {
        val work = TestPrivateWork()
        val registry = registry(mutableListOf(), PrivateWorkEffects { work })
        val owner = registry.admit("1".repeat(64), {}, { true }, {})
        owner.settledFailure(CredentialOperationFailure.CLEANUP_UNCERTAIN)
        assertTrue(work.faulted)
        assertTrue(work.pending.isEmpty())
        assertThrows(VaultFailure::class.java) {
            registry.admit("2".repeat(64), {}, { true }, {})
        }
    }

    @Test fun aFailedRegistryEndCannotPublishAHealthyCredentialCompletion() {
        val work = TestPrivateWork().also { it.failEnd = true }
        val replies = mutableListOf<CredentialOperationStep>()
        val registry = registry(mutableListOf(), PrivateWorkEffects { work })
        val owner = registry.admit("1".repeat(64), replies::add, { true }, {})
        owner.completed("completed")
        assertEquals(CredentialOperationFailure.CLEANUP_UNCERTAIN,
            (replies.single() as CredentialOperationStep.Failed).code)
        assertTrue(work.faulted)
        assertFalse(registry.hasPrivateWork)
    }

    private fun nativeRegistry(
        effects: PrivateWorkEffects,
        driver: NativeCredentialTestDriver,
        events: MutableList<String>,
    ) = CredentialOperationRegistry(
        effects, { true }, { events += "protect" }, { _, reason -> events += reason },
        { it(CredentialOperationReply.Attached) },
        { CredentialOperationReply.Privacy(AppPrivacyReadyStatus.UNSAFE) },
        nativeEffects = driver.effects, nativeBackend = driver.backend,
    )

    private fun startNative(owner: NativeCredentialOperation, steps: MutableList<CredentialOperationStep>) {
        val request = NativeCredentialRequest(
            operation = owner.operation, kind = CredentialKind.UNLOCK, purpose = CredentialPurpose.UNLOCK,
            parent = 0, method = WalletCredentialMethod.PIN,
            grantUse = NativeCredentialGrantUse.RELEASE,
            onTerminal = { code, grant ->
                grant?.fill(0)
                if (credentialCompleted(code)) owner.completed("completed") else owner.completed("cancelled")
            },
        )
        owner.start(request)
    }

    @Test fun nativeAndLegacyOwnersExcludeEachOtherInBothDirectionsAndAllowSuccessors() {
        val work = TestPrivateWork()
        val effects = PrivateWorkEffects { work }
        val driver = NativeCredentialTestDriver("a".repeat(64))
        val events = mutableListOf<String>()
        val registry = nativeRegistry(effects, driver, events)

        val legacyReplies = mutableListOf<CredentialOperationStep>()
        val legacy = registry.admit("1".repeat(64), legacyReplies::add, { true }, { events += "legacy-cancel" })
        assertThrows(VaultFailure::class.java) { registry.admitNative("2".repeat(64), {}, { true }, {}) }
            .also { assertEquals(VaultFailureCode.BUSY, it.code) }
        assertTrue(registry.hasPrivateWork)
        legacy.completed("completed")
        assertFalse(registry.hasPrivateWork)
        assertTrue(work.pending.isEmpty())

        val steps = mutableListOf<CredentialOperationStep>()
        val native = registry.admitNative("3".repeat(64), steps::add, { true }, { events += "native-cancel" })
        startNative(native, steps)
        assertTrue(steps.single() is CredentialOperationStep.Need)
        assertThrows(VaultFailure::class.java) { registry.admit("4".repeat(64), {}, { true }, {}) }
            .also { assertEquals(VaultFailureCode.BUSY, it.code) }
        assertThrows(VaultFailure::class.java) { registry.admitNative("5".repeat(64), {}, { true }, {}) }
            .also { assertEquals(VaultFailureCode.BUSY, it.code) }
        assertTrue(registry.hasPrivateWork)

        work.retirements[checkNotNull(native.ticket.takeIf { it in work.pending })] = PrivateWorkRetirement.LOCK
        effects.applyRetirements()
        assertTrue(events.contains("lock"))
        assertFalse(native.hasPrivateWork)
        assertFalse(registry.hasPrivateWork)
        assertTrue(work.pending.isEmpty())

        val legacy2 = registry.admit("6".repeat(64), {}, { true }, {})
        assertTrue(registry.hasPrivateWork)
        legacy2.completed("completed")
        val steps2 = mutableListOf<CredentialOperationStep>()
        val native2 = registry.admitNative("7".repeat(64), steps2::add, { true }, {})
        startNative(native2, steps2)
        assertTrue(steps2.single() is CredentialOperationStep.Need)
        assertTrue(native2.hasPrivateWork)
    }

    @Test fun lockAndBackgroundEndWhicheverNativeOrLegacyOwnerIsLiveAndAllowSuccessors() {
        for (reason in listOf(PrivateWorkRetirement.LOCK, PrivateWorkRetirement.BACKGROUND,
            PrivateWorkRetirement.INACTIVE)) {
            val expected = if (reason == PrivateWorkRetirement.LOCK) "lock" else "background"
            val nativeWork = TestPrivateWork()
            val nativeEffects = PrivateWorkEffects { nativeWork }
            val nativeDriver = NativeCredentialTestDriver("a".repeat(64))
            val nativeEvents = mutableListOf<String>()
            val nativeReg = nativeRegistry(nativeEffects, nativeDriver, nativeEvents)
            val steps = mutableListOf<CredentialOperationStep>()
            val native = nativeReg.admitNative("2".repeat(64), steps::add, { true }, {})
            startNative(native, steps)
            val nativeTicket = checkNotNull(native.ticket.takeIf { it in nativeWork.pending })
            nativeWork.retirements[nativeTicket] = reason
            nativeEffects.applyRetirements()
            assertTrue(nativeEvents.contains("protect"))
            assertTrue(nativeEvents.contains(expected))
            assertFalse(native.hasPrivateWork)
            assertTrue(nativeWork.pending.isEmpty())
            assertFalse(nativeReg.hasPrivateWork)
            val successorSteps = mutableListOf<CredentialOperationStep>()
            val successor = nativeReg.admitNative("3".repeat(64), successorSteps::add, { true }, {})
            startNative(successor, successorSteps)
            assertTrue(successorSteps.single() is CredentialOperationStep.Need)
            assertTrue(successor.hasPrivateWork)

            val legacyWork = TestPrivateWork()
            val legacyEffects = PrivateWorkEffects { legacyWork }
            val legacyDriver = NativeCredentialTestDriver("b".repeat(64))
            val legacyEvents = mutableListOf<String>()
            val legacyReg = nativeRegistry(legacyEffects, legacyDriver, legacyEvents)
            val legacy = legacyReg.admit("4".repeat(64), {}, { true }, { legacyEvents += "cancel" })
            val legacyTicket = checkNotNull(legacyWork.pending.singleOrNull())
            legacyWork.retirements[legacyTicket] = reason
            legacyEffects.applyRetirements()
            assertTrue(legacyEvents.contains("protect"))
            assertTrue(legacyEvents.contains(expected))
            legacy.completed("cancelled")
            assertTrue(legacyWork.pending.isEmpty())
            assertFalse(legacyReg.hasPrivateWork)
            val afterLegacySteps = mutableListOf<CredentialOperationStep>()
            val afterLegacy = legacyReg.admitNative("5".repeat(64), afterLegacySteps::add, { true }, {})
            startNative(afterLegacy, afterLegacySteps)
            assertTrue(afterLegacySteps.single() is CredentialOperationStep.Need)
            assertTrue(afterLegacy.hasPrivateWork)
        }
    }

    @Test fun engineReplacementEndsLiveNativeOwnerAndANewEngineStartsAFreshFlow() {
        val work = TestPrivateWork()
        val effects = PrivateWorkEffects { work }
        val driver = NativeCredentialTestDriver("a".repeat(64))
        val events = mutableListOf<String>()
        val registry = nativeRegistry(effects, driver, events)
        val steps = mutableListOf<CredentialOperationStep>()
        val owner = registry.admitNative("2".repeat(64), steps::add, { true }, {})
        startNative(owner, steps)
        assertTrue(registry.hasPrivateWork)
        registry.engineDetached()
        assertTrue(events.contains("protect"))
        assertTrue(events.contains("detached"))
        assertFalse(owner.hasPrivateWork)
        assertTrue(work.pending.isEmpty())
        assertFalse(registry.hasPrivateWork)
        assertThrows(VaultFailure::class.java) { registry.admitNative("3".repeat(64), {}, { true }, {}) }
            .also { assertEquals(VaultFailureCode.INACTIVE, it.code) }

        val work2 = TestPrivateWork()
        val effects2 = PrivateWorkEffects { work2 }
        val driver2 = NativeCredentialTestDriver("b".repeat(64))
        val fresh = nativeRegistry(effects2, driver2, mutableListOf())
        val steps2 = mutableListOf<CredentialOperationStep>()
        val second = fresh.admitNative("4".repeat(64), steps2::add, { true }, {})
        startNative(second, steps2)
        assertTrue(steps2.single() is CredentialOperationStep.Need)
        assertTrue(second.hasPrivateWork)
    }
}
