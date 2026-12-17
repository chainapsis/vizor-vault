package com.keplr.vizor.vault

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class E2ERoundRuntimeDiagnosticTest {
    @Test fun currentRoundFacadeCanBeObservedWithoutTheRetiredFlatOperationField() {
        val activity = Robolectric.buildActivity(E2EMainActivity::class.java).get()
        val scheduler = object : VaultScheduler {
            override fun now() = 10L
            override fun requireMain() = Unit
            override fun worker(body: () -> Unit) = body()
            override fun main(body: () -> Unit) = body()
            override fun timeout(milliseconds: Long, body: () -> Unit): AutoCloseable =
                error("No timeout in an unowned diagnostic")
        }
        val protected = object : SharedSpendProtectedAccess {
            override fun cancel(completion: ((Result<Unit>) -> Unit)?) {
                error("Diagnostics must not cancel an owner")
            }
        }
        val coordinator = AndroidSharedSpendCoordinator(
            scheduler, protected, { true }, { false }, {}, {},
        )
        MainActivity::class.java.getDeclaredField("sharedSpends\$delegate")
            .apply { isAccessible = true }.set(activity, lazyOf(coordinator))

        var replies = 0
        activity.signingRoundFrameSnapshot { result ->
            assertNull(result.getOrThrow())
            replies++
        }
        assertEquals(1, replies)
        assertNull(activity.signingRoundFrameIdle())
        val round = activity.signingRoundRuntimeDiagnostic()
        val shared = activity.sharedSpendRuntimeDiagnostic()
        assertFalse(round.getBoolean("ownerPresent"))
        assertEquals(0, shared.getInt("ownerCount"))
        assertEquals(round.getString("ownerPhase"), shared.getString("ownerPhase"))
        assertFalse(shared.getBoolean("cleanupFault"))
        assertEquals(0, shared.getInt("authenticationEvents"))
    }
}
