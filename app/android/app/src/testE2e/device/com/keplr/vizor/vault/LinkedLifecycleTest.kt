package com.keplr.vizor.vault

import android.app.Instrumentation
import android.os.Bundle
import android.os.SystemClock
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.JUnitCore
import org.junit.runners.BlockJUnit4ClassRunner

/** Device-only. RecoveryInstrumentation unlocks the public fixture before running these JNI traces. */
class LinkedLifecycleTest {
    private lateinit var instrumentation: Instrumentation
    private lateinit var activity: E2EMainActivity

    companion object {
        internal fun run(host: Instrumentation, app: E2EMainActivity, report: Bundle, beforeUnlock: Boolean) {
            val runner = object : BlockJUnit4ClassRunner(LinkedLifecycleTest::class.java) {
                override fun createTest() = LinkedLifecycleTest().also {
                    it.instrumentation = host
                    it.activity = app
                }
            }
            // Rust admits setup only before there is a selected wallet.
            runner.filter(object : org.junit.runner.manipulation.Filter() {
                override fun describe() = "wallet selection state"
                override fun shouldRun(test: org.junit.runner.Description) =
                    test.isSuite || test.methodName.startsWith("setup") == beforeUnlock
            })
            val result = JUnitCore().run(runner)
            report.putInt("linkedTests", report.getInt("linkedTests") + result.runCount)
            result.failures.forEach { failure ->
                report.putString(failure.description.methodName, failure.exception.javaClass.simpleName +
                    " at " + failure.exception.stackTrace.firstOrNull { it.fileName == "LinkedLifecycleTest.kt" }?.lineNumber)
            }
            check(result.wasSuccessful() && result.runCount == if (beforeUnlock) 1 else 4)
        }
    }

    private fun <T> bridgeCall(block: () -> T): T {
        var result: Result<T>? = null
        instrumentation.runOnMainSync { result = runCatching(block) }
        return checkNotNull(result).getOrThrow()
    }

    private fun apply(result: LifecycleResult) = activity.lifecycleDriver.applyNativeResult(result)

    @Test fun signingRoundTerminatesAfterHiddenAcknowledgement() {
        assertEquals(RoundPhase.NONE, NativeBridge.roundPhase())
        CameraViewDeviceLane(instrumentation, activity).run("direct_signing_scan_hidden_ack")
        assertEquals(RoundPhase.NONE, bridgeCall { NativeBridge.roundPhase() })
        val closed = bridgeCall { !activity.sharedSpends.hasCleanupFault && !activity.sharedSpends.hasOwner }
        assertTrue(closed)
    }

    @Test fun cameraHostReleasesAfterSelectionAndClose() {
        assertEquals(0L, CameraSnapshot.decode(NativeBridge.cameraSnapshot(0))?.ticket)
        CameraViewDeviceLane(instrumentation, activity).run("ingress_opens_only_at_active")
        val closed = bridgeCall { CameraSnapshot.decode(NativeBridge.cameraSnapshot(0)) }
        assertEquals(0L, closed?.ticket)
        assertEquals(CameraFault.NONE, closed?.fault)
    }

    @Test fun setupCancellationDrainsTheExactOwner() {
        val ticket = NativeBridge.workBegin(PrivateWorkCode.SETUP)
        assertTrue(ticket > 0)
        try {
            val backend = RustSetupOwnerBackend(::apply)
            val facts = AdmissionFact.FOREGROUND
            val begin = bridgeCall { backend.begin(ticket, SetupMode.CREATE, SystemClock.elapsedRealtime(), facts) }
            assertEquals(ticket, begin.ticket)
            val choice = backend.snapshot(ticket)
            assertEquals(SetupPhase.CHOICE, choice.phase)
            bridgeCall { backend.action(ticket, SetupCommand.CANCEL, choice.revision, 0, SystemClock.elapsedRealtime(), facts) }
            val retired = backend.snapshot(ticket)
            assertEquals(SetupPhase.CANCELLED, retired.phase)
            assertEquals(SetupOutcome.CANCELLED, retired.outcome)
            assertEquals(0, bridgeCall { backend.effectsDone(ticket, facts, SystemClock.elapsedRealtime()) }.status)
            bridgeCall { backend.ack(ticket, backend.snapshot(ticket).revision) }
        } finally { assertEquals(0, NativeBridge.workEnd(ticket)) }
    }

    @Test fun networkSwitchCancelKeepsSourceAndAcknowledgesRetire() {
        val ticket = NativeBridge.workBegin(PrivateWorkCode.CREDENTIAL)
        assertTrue(ticket > 0)
        try {
            val source = NativeBridge.networkState()
            val relay = NativeSwitchRelay(ticket, SystemClock::elapsedRealtime, { apply(it) })
            assertTrue(bridgeCall { relay.begin(1, AdmissionFact.FOREGROUND) }.acceptedFor(ticket))
            assertEquals(SwitchPhase.STAGING, RustSwitchBackend.snapshot(ticket).phase)
            bridgeCall { relay.cancel(ProtectedReason.USER) }
            val retired = RustSwitchBackend.snapshot(ticket)
            assertEquals(SwitchPhase.TERMINAL, retired.phase)
            assertEquals(SwitchAction.NONE, retired.action)
            assertEquals(ProtectedOutcome.CANCELLED, retired.outcome)
            assertTrue(source.contentEquals(NativeBridge.networkState()))
        } finally { assertEquals(0, NativeBridge.workEnd(ticket)) }
    }

    @Test fun accountRevealCancelRejectsLateRead() {
        val ticket = NativeBridge.workBegin(PrivateWorkCode.CREDENTIAL)
        assertTrue(ticket > 0)
        try {
            val relay = NativeRevealRelay("ab".repeat(32), ticket, activity, SystemClock::elapsedRealtime,
                { apply(it) }, current = { true })
            assertTrue(bridgeCall { relay.begin(ProtectedIntent.ACCOUNT_REVEAL, AdmissionFact.FOREGROUND) }.acceptedFor(ticket))
            assertEquals(RevealPhase.AUTHORIZING, RustRevealBackend.snapshot(ticket).phase)
            bridgeCall { relay.cancel(ProtectedReason.USER) }
            val retired = RustRevealBackend.snapshot(ticket)
            assertEquals(RevealPhase.TERMINAL, retired.phase)
            assertEquals(RevealAction.NONE, retired.action)
            val late = RustRevealBackend.read(ticket, SystemClock.elapsedRealtime())
            try { assertTrue(late.bytes.isEmpty()) } finally { late.erase() }
        } finally { assertEquals(0, NativeBridge.workEnd(ticket)) }
    }
}
