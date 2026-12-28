package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.reflect.Proxy
import java.nio.ByteBuffer
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.util.ReflectionHelpers

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class MainActivityRetirementAdmissionTest {
    private val defaultRetirementBackend = retirementResultBackend

    @Before fun installRetirementFake() {
        retirementResultBackend = { credentialOutcome, targetCurrent ->
            val mapped = when (credentialOutcome) {
                CredentialOutcome.COMPLETED_CHANGED, CredentialOutcome.COMPLETED_CHANGED_RETIRED -> RetirementOutcome.REMOVED
                CredentialOutcome.CANCELLED -> if (targetCurrent) RetirementOutcome.CANCELLED else RetirementOutcome.ABSENT
                CredentialOutcome.ABSENT -> RetirementOutcome.ABSENT
                CredentialOutcome.CLEANUP_UNCERTAIN -> RetirementOutcome.CLEANUP_UNCERTAIN
                else -> RetirementOutcome.STORAGE
            }
            ByteBuffer.allocate(12).putInt(VaultStatusCode.OK).putInt(mapped).putInt(0).array()
        }
    }

    @After fun restoreRetirementBackend() {
        retirementResultBackend = defaultRetirementBackend
    }
    private class Reply : MethodChannel.Result {
        override fun success(result: Any?) = fail("No credential operation should start")
        override fun error(code: String, message: String?, details: Any?) =
            fail("No credential operation should settle")
        override fun notImplemented() = fail("Unexpected method")
    }

    @Test fun idleWalletActionsKeepDistinctCancellationRepliesAndLeaveOtherCallsUntouched() {
        val activity = testMainActivityController().get()
        val actions = ReflectionHelpers.getField<AndroidWalletActions>(activity, "walletSession")
        val replies = mutableListOf<Any?>()
        val reply = object : MethodChannel.Result {
            override fun success(result: Any?) { replies.add(result) }
            override fun error(code: String, message: String?, details: Any?) = fail(code)
            override fun notImplemented() = fail("Unexpected method")
        }
        val id = "ab".repeat(32)
        val args = mapOf("version" to 1, "id" to id)
        assertTrue(actions.handleWalletAction(MethodCall("cancelVaultRetirement", args), reply))
        assertTrue(actions.handleWalletAction(MethodCall("cancelVaultPasscodeChange", args), reply))
        assertTrue(actions.handleWalletAction(MethodCall("cancelAccountReveal", args), reply))
        assertFalse(actions.handleWalletAction(MethodCall("networkState", null), reply))
        assertEquals(listOf(
            args + ("status" to "absent"),
            args + ("status" to "cancelled"),
            mapOf("version" to 1, "status" to "absent"),
        ), replies)
    }

    private class Retirement(val delayLaunch: Boolean = false) {
        val activity = testMainActivityController().get()
        val actions = ReflectionHelpers.getField<AndroidWalletActions>(activity, "walletSession")
        val id = "ab".repeat(32)
        val driver = NativeCredentialTestDriver()
        val pending = ArrayDeque<() -> Unit>()
        val responses = mutableListOf<Pair<String, String>>()
        private var deliverLaunch: (() -> Unit)? = null

        private fun reply(source: String) = object : MethodChannel.Result {
            override fun success(result: Any?) {
                val fields = result as Map<*, *>
                assertEquals(id, fields["id"])
                responses += source to (fields["status"] as String)
            }
            override fun error(code: String, message: String?, details: Any?) { responses += source to code }
            override fun notImplemented() = fail("Unexpected method")
        }

        val flow = NativeWalletAction(activity, 5, driver.owner, selectedMethod = { WalletCredentialMethod.PIN }) { result ->
            ReflectionHelpers.setField(activity, "walletFlow", null)
            ReflectionHelpers.setField(activity, "walletFlowId", null)
            ReflectionHelpers.setField(activity, "walletFlowKind", null)
            val deliver = {
                with(actions) { reply("launch").retirementReply(id, result.retirementOutcome(), launch = true) }
                driver.complete(result)
            }
            if (delayLaunch) deliverLaunch = deliver else deliver()
        }

        init {
            ReflectionHelpers.setField(activity, "walletFlow", flow)
            ReflectionHelpers.setField(activity, "walletFlowId", id)
            ReflectionHelpers.setField(activity, "walletFlowKind", 5)
            flow.present()
            assertEquals(CredentialKind.DELETE, driver.currentKind)
            driver.mainDispatch = { pending.addLast(it) }
        }

        fun query() {
            val args = mapOf("version" to 1, "id" to id)
            assertTrue(actions.handleWalletAction(MethodCall("cancelVaultRetirement", args), reply("query")))
        }

        fun settle() {
            while (pending.isNotEmpty()) pending.removeFirst().invoke()
            deliverLaunch?.invoke()
        }
    }

    @Test fun cancellationBeforeCommitAgreesWithLaunchAndLaterQueryIsAbsent() {
        val f = Retirement()
        f.query()
        f.settle()
        assertEquals(listOf("launch" to "cancelled", "query" to "cancelled"), f.responses)
        f.query()
        assertEquals("query" to "absent", f.responses.last())
    }

    @Test fun committedRemovalAndRacingQueriesAgreeInEitherDeliveryOrder() {
        for (code in listOf(CredentialOutcome.COMPLETED_CHANGED, CredentialOutcome.COMPLETED_CHANGED_RETIRED)) {
            for (delayLaunch in listOf(false, true)) {
                val f = Retirement(delayLaunch)
                f.driver.submitOutcome = code
                f.driver.submit()
                assertEquals(code, f.driver.backend.snapshot(f.driver.owner.ticket).outcome)
                f.query()
                f.query()
                assertTrue(f.responses.isEmpty())
                f.settle()
                val order = if (delayLaunch) listOf("query", "query", "launch") else listOf("launch", "query", "query")
                assertEquals(order.map { it to "removed" }, f.responses)
                f.query()
                assertEquals("query" to "absent", f.responses.last())
            }
        }
    }

    @Test fun racingRetirementQueryPreservesCleanupAndOperationFailures() {
        for ((code, expected) in listOf(
            CredentialOutcome.CLEANUP_UNCERTAIN to "vault_storage",
            CredentialOutcome.EXPIRED to "vault_expired",
        )) {
            val f = Retirement()
            f.driver.submitOutcome = code
            f.driver.submit()
            f.query()
            f.settle()
            assertEquals(listOf("launch" to expected, "query" to expected), f.responses)
        }
    }

    @Test fun refusedRetirementIsDistinctOnLaunchAndConfirmedNotRemovedOnCancel() {
        val f = Retirement()
        ReflectionHelpers.setField(f.driver.owner, "removalRefused", true)
        assertEquals(VaultFailureCode.STORAGE, nativeWalletActionFailure(f.driver.owner,
            CredentialOutcome.CLEANUP_UNCERTAIN, VaultFailureCode.UNAVAILABLE).code)
        f.query()
        var failure: Throwable? = null
        f.flow.closeRetirement { failure = it.exceptionOrNull() }
        f.settle()
        assertEquals(VaultFailureCode.RETIREMENT_REFUSED, (failure as VaultFailure).code)
        assertEquals(listOf("launch" to "refused", "query" to "cancelled"), f.responses)
    }

    @Test fun busyRetirementLaunchPublishesNoNativeAttempt() {
        val activity = testMainActivityController().get()
        val sessions = Proxy.newProxyInstance(
            VaultNativeSessions::class.java.classLoader,
            arrayOf(VaultNativeSessions::class.java),
        ) { _, method, arguments ->
            if (method.name in sessionMethods) testSessionReply(arguments)
            else error("A refused removal must not read native payloads")
        } as VaultNativeSessions
        val vault = AndroidVaultCoordinator(
            { error("A refused removal must not read protected storage") },
            AndroidRustAdmission(), RoundScheduler(), sessions,
            { error("A refused removal must not reserve custody") }, {},
        )
        ReflectionHelpers.setField(activity, "nativeVault\$delegate", lazyOf(vault))
        val addresses = idleAddressScans()
        ReflectionHelpers.setField(activity, "addressScans\$delegate", lazyOf(addresses))
        assertFalse(vault.hasCleanupFault)
        assertFalse(addresses.hasCleanupFault)
        ReflectionHelpers.setField(activity, "isForeground", true)
        ReflectionHelpers.setField(activity, "recoveryStarting", true)
        val admission = CredentialActivityTestClient(activity).start(Reply())
        var outcome: Result<VaultRetirementOutcome>? = null

        activity.presentRetirement("ab".repeat(32), admission) { outcome = it }

        assertEquals(VaultFailureCode.BUSY, (outcome!!.exceptionOrNull() as VaultFailure).code)
        assertNull(admission.nativeOwner)
        // cancelVaultRetirement returns absent when this exact wallet flow was
        // never published. A Dart refusal must preserve a working Close path.
        assertNull(ReflectionHelpers.getField<Any?>(activity, "walletFlow"))
        assertNull(ReflectionHelpers.getField<String?>(activity, "walletFlowId"))
    }
}
