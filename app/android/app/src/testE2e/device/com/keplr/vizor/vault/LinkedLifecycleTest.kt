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

    private fun <T> onMain(block: () -> T): T {
        var result: Result<T>? = null
        instrumentation.runOnMainSync { result = runCatching(block) }
        return checkNotNull(result).getOrThrow()
    }

    private fun bridgeCall(event: Int): LifecycleResult = onMain {
        activity.lifecycleDriver.event(event, 0, AdmissionFact.FOREGROUND).also {
            assertEquals(VaultStatusCode.OK, it.status)
        }
    }

    private fun apply(result: LifecycleResult) = activity.lifecycleDriver.applyNativeResult(result)

    @Test fun signingRoundTerminatesAfterHiddenAcknowledgement() {
        assertEquals(RoundPhase.NONE, NativeBridge.roundPhase())
        CameraViewDeviceLane(instrumentation, activity).run("direct_signing_scan_hidden_ack")
        assertEquals(RoundPhase.NONE, onMain { NativeBridge.roundPhase() })
        val closed = onMain { !activity.sharedSpends.hasCleanupFault && !activity.sharedSpends.hasOwner }
        assertTrue(closed)
        val lateCancel = bridgeCall(LifecycleEvent.ROUND_CANCEL)
        assertEquals(LifecycleReply.ROUND_ABSENT, lateCancel.reply)
    }

    @Test fun cameraHostReleasesAfterSelectionAndClose() {
        assertEquals(0L, CameraSnapshot.decode(NativeBridge.cameraSnapshot(0))?.ticket)
        CameraViewDeviceLane(instrumentation, activity).run("ingress_opens_only_at_active")
        val closed = onMain { CameraSnapshot.decode(NativeBridge.cameraSnapshot(0)) }
        assertEquals(0L, closed?.ticket)
        assertEquals(CameraFault.NONE, closed?.fault)
        assertEquals(0, bridgeCall(LifecycleEvent.WAKE).dirtyOwners and DirtyOwner.CAMERA)
    }

    @Test fun setupCancellationDrainsTheExactOwner() {
        val ticket = NativeBridge.workBegin(PrivateWorkCode.SETUP)
        assertTrue(ticket > 0)
        try {
            val backend = RustSetupOwnerBackend(::apply)
            val facts = AdmissionFact.FOREGROUND
            val begin = onMain { backend.begin(ticket, SetupMode.CREATE, SystemClock.elapsedRealtime(), facts) }
            assertEquals(ticket, begin.ticket)
            val choice = backend.snapshot(ticket)
            assertEquals(SetupPhase.CHOICE, choice.phase)
            onMain { backend.action(ticket, SetupCommand.CANCEL, choice.revision, 0, SystemClock.elapsedRealtime(), facts) }
            val retired = backend.snapshot(ticket)
            assertEquals(SetupPhase.CANCELLED, retired.phase)
            assertEquals(SetupOutcome.CANCELLED, retired.outcome)
            assertEquals(0, onMain { backend.effectsDone(ticket, facts, SystemClock.elapsedRealtime()) }.status)
            onMain { backend.ack(ticket, backend.snapshot(ticket).revision) }
            assertEquals(0, bridgeCall(LifecycleEvent.WAKE).dirtyOwners and DirtyOwner.SETUP)
        } finally { assertEquals(0, NativeBridge.workEnd(ticket)) }
    }

    @Test fun networkSwitchCancelKeepsSourceAndAcknowledgesRetire() {
        val ticket = NativeBridge.workBegin(PrivateWorkCode.CREDENTIAL)
        assertTrue(ticket > 0)
        try {
            val source = NativeBridge.networkState()
            val relay = NativeSwitchRelay(ticket, SystemClock::elapsedRealtime, { apply(it) })
            assertTrue(onMain { relay.begin(1, AdmissionFact.FOREGROUND) }.acceptedFor(ticket))
            assertEquals(SwitchPhase.STAGING, RustSwitchBackend.snapshot(ticket).phase)
            onMain { relay.cancel(ProtectedReason.USER) }
            val retired = RustSwitchBackend.snapshot(ticket)
            assertEquals(SwitchPhase.TERMINAL, retired.phase)
            assertEquals(SwitchAction.NONE, retired.action)
            assertEquals(ProtectedOutcome.CANCELLED, retired.outcome)
            assertTrue(source.contentEquals(NativeBridge.networkState()))
            assertEquals(0, bridgeCall(LifecycleEvent.WAKE).dirtyOwners and (DirtyOwner.SWITCH or DirtyOwner.PROTECTED))
        } finally { assertEquals(0, NativeBridge.workEnd(ticket)) }
    }

    @Test fun accountRevealCancelRejectsLateRead() {
        val ticket = NativeBridge.workBegin(PrivateWorkCode.CREDENTIAL)
        assertTrue(ticket > 0)
        try {
            val relay = NativeRevealRelay("ab".repeat(32), ticket, activity, SystemClock::elapsedRealtime,
                { apply(it) }, current = { true })
            assertTrue(onMain { relay.begin(ProtectedIntent.ACCOUNT_REVEAL, AdmissionFact.FOREGROUND) }.acceptedFor(ticket))
            assertEquals(RevealPhase.AUTHORIZING, RustRevealBackend.snapshot(ticket).phase)
            onMain { relay.cancel(ProtectedReason.USER) }
            val retired = RustRevealBackend.snapshot(ticket)
            assertEquals(RevealPhase.TERMINAL, retired.phase)
            assertEquals(RevealAction.NONE, retired.action)
            assertEquals(0, bridgeCall(LifecycleEvent.WAKE).dirtyOwners and (DirtyOwner.REVEAL or DirtyOwner.PROTECTED))
            val late = RustRevealBackend.read(ticket, SystemClock.elapsedRealtime())
            try { assertTrue(late.bytes.isEmpty()) } finally { late.erase() }
        } finally { assertEquals(0, NativeBridge.workEnd(ticket)) }
    }
}
