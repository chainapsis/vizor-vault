package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Exercises the product terminal handler, not a replacement wallet-flow callback. */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class MainActivityWalletEntryClosureTest {
    private class Fixture {
        val activity = Robolectric.buildActivity(MainActivity::class.java).get()
        val gate = AndroidVaultStorageGate()
        val owner = gate.reserveOwner()
        private val kindType = MainActivity::class.java.declaredClasses.single { it.simpleName == "ScopeKind" }
        private val kind = kindType.enumConstants!!.single { (it as Enum<*>).name == "WALLET" }
        private val scopeType = MainActivity::class.java.declaredClasses.single { it.simpleName == "NativeScope" }
        val scope = newScope(owner, "unlock")

        init {
            field().set(activity, scope)
        }

        private fun field() = MainActivity::class.java.getDeclaredField("nativeScope").apply {
            isAccessible = true
        }

        fun currentScope(): Any? = field().get(activity)

        fun newScope(owner: AndroidVaultStorageGate.Owner, id: String): Any =
            scopeType.declaredConstructors.single().apply { isAccessible = true }
                .newInstance(kind, id, owner, 1L)

        fun replaceScope(value: Any?) {
            field().set(activity, value)
        }

        fun finish(verified: Boolean = true, delivery: () -> Unit) {
            MainActivity::class.java.getDeclaredMethod(
                "finishScope", scopeType, Boolean::class.javaPrimitiveType, Function0::class.java,
            ).apply { isAccessible = true }.invoke(activity, scope, verified, delivery)
        }
    }

    @Test fun unlockCompletionCanCaptureItsFollowupObservationTicketImmediately() {
        val f = Fixture()
        var deliveries = 0
        var ticket: Long? = null
        var scopeDuringDelivery: Any? = f.scope
        f.finish {
            deliveries++
            ticket = f.gate.observationTicket()
            scopeDuringDelivery = f.currentScope()
        }
        assertEquals(1, deliveries)
        assertFalse(f.owner.isCurrent)
        assertNotNull("The real vaultInspect completion captures this ticket synchronously", ticket)
        assertNull(scopeDuringDelivery)
        assertTrue(f.gate.isObservationCurrent(checkNotNull(ticket)))
    }

    @Test fun terminalDeliveryMayAdmitTheNextOwnerWithoutThePreviousFinishClearingIt() {
        val f = Fixture()
        var nextOwner: AndroidVaultStorageGate.Owner? = null
        var nextScope: Any? = null
        var admissionFailure: Throwable? = null
        f.finish {
            try {
                nextOwner = f.gate.reserveOwner()
                nextScope = f.newScope(checkNotNull(nextOwner), "next-operation")
                f.replaceScope(nextScope)
            } catch (failure: Throwable) {
                admissionFailure = failure
            }
        }
        try {
            assertNull(admissionFailure)
            assertNotNull(nextOwner)
            assertTrue(checkNotNull(nextOwner).isCurrent)
            assertSame(nextScope, f.currentScope())
            assertNull(f.gate.observationTicket())
        } finally {
            nextOwner?.close()
        }
    }

    @Test fun lostTerminalDeliveryStillReleasesItsVerifiedOwner() {
        val f = Fixture()
        f.finish { throw IllegalStateException("Public synthetic reply loss") }
        assertFalse(f.owner.isCurrent)
        assertNull(f.currentScope())
        assertNotNull(f.gate.observationTicket())
    }

    @Test fun unverifiedCleanupPoisonsTheGateBeforeReportingItsResult() {
        val f = Fixture()
        var poisonedAtDelivery = false
        var ticket: Long? = 0L
        f.finish(verified = false) {
            poisonedAtDelivery = f.gate.hasCleanupFault
            ticket = f.gate.observationTicket()
        }
        assertTrue(poisonedAtDelivery)
        assertNull(ticket)
        assertTrue(f.gate.hasCleanupFault)
    }

    @Test fun outstandingNativeUseStillBlocksObservationAfterTerminalClose() {
        val f = Fixture()
        val use = f.owner.acquireUse()
        var ticket: Long? = 0L
        f.finish { ticket = f.gate.observationTicket() }
        assertNull(ticket)
        assertFalse(f.owner.isCurrent)
        assertNull(f.gate.observationTicket())
        use.close()
        assertNotNull(f.gate.observationTicket())
    }

    @Test fun lateCompletionDoesNotReleaseAReplacementOwner() {
        val f = Fixture()
        f.owner.close()
        val nextOwner = f.gate.reserveOwner()
        val nextScope = f.newScope(nextOwner, "replacement")
        f.replaceScope(nextScope)
        var ticket: Long? = 0L
        try {
            f.finish { ticket = f.gate.observationTicket() }
            assertNull(ticket)
            assertTrue(nextOwner.isCurrent)
            assertSame(nextScope, f.currentScope())
        } finally {
            nextOwner.close()
        }
    }
}
