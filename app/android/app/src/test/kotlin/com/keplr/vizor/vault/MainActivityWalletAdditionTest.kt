package com.keplr.vizor.vault

import android.os.Looper
import android.view.View
import android.widget.FrameLayout
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

private class WalletAdditionActivity : MainActivity() {
    var full = false
    var transferCalls = 0
    var revokeCalls = 0

    override fun recoveryCustodyFault(): Boolean = false
    override fun recoveryCustodyBusy(): Boolean = false
    override fun inspectOwnedNativeCapacityReached(owner: AndroidVaultStorageGate.Owner): Boolean = full
    override fun beginNativeWalletAddition(current: () -> Boolean) {
        transferCalls++
        if (!current()) throw VaultFailure(VaultFailureCode.CANCELLED)
    }
    override fun revokeNativeWalletAddition(current: () -> Boolean) {
        revokeCalls++
        if (!current()) throw VaultFailure(VaultFailureCode.CANCELLED)
    }
}

private class ClaimedRecoveryFailureActivity : MainActivity() {
    var claims = 0
    var revokes = 0
    var currentDuringRevoke = false
    var observationDuringRevoke: Long? = -1L

    override fun recoveryCustodyFault(): Boolean = false
    override fun recoveryCustodyBusy(): Boolean = false
    override fun inspectOwnedNativeInventory(owner: AndroidVaultStorageGate.Owner) =
        AndroidVaultInventory(VaultInventoryState.LOCKED)
    override fun claimNativeWalletAdditionRecovery() {
        claims++
    }
    override fun resetNativeOwner(): Boolean = true
    override fun createRecoveryNative(resetIfOwned: () -> Boolean): RecoveryNative {
        throw VaultFailure(VaultFailureCode.CANCELLED)
    }
    override fun revokeNativeWalletAddition(current: () -> Boolean) {
        revokes++
        currentDuringRevoke = current()
        observationDuringRevoke = AndroidVaultStorageGate.process.observationTicket()
    }
}

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class MainActivityWalletAdditionTest {
    private class Reply(
        private val deliveredAction: (() -> Unit)? = null,
    ) : MethodChannel.Result {
        val delivered = CountDownLatch(1)
        var value: Any? = null
        var error: String? = null

        override fun success(result: Any?) {
            value = result
            deliveredAction?.invoke()
            delivered.countDown()
        }

        override fun error(code: String, message: String?, details: Any?) {
            error = code
            deliveredAction?.invoke()
            delivered.countDown()
        }

        override fun notImplemented() {
            error = "not_implemented"
            delivered.countDown()
        }
    }

    @Test
    fun fullPrecheckLeavesTheSourceOpenWithoutTransferOrCover() {
        val activity = activity<WalletAdditionActivity>().apply { full = true }
        var observationAtDelivery: Long? = null
        val reply = Reply { observationAtDelivery = AndroidVaultStorageGate.process.observationTicket() }

        activity.handleBeginWalletAddition(mapOf("version" to 1), reply)
        await(reply)

        assertEquals(mapOf("version" to 1, "status" to "full"), reply.value)
        assertNull(reply.error)
        assertEquals(0, activity.transferCalls)
        assertEquals(0, activity.revokeCalls)
        assertNull(field<View>(activity, "walletEntryPrivacyCover"))
        assertNotNull("The owner must close before the full result", observationAtDelivery)
        shutdown(activity)
    }

    @Test
    fun lockedProofStillWaitsForTheExactRenderedSetupFrame() {
        val activity = activity<WalletAdditionActivity>()
        var observationAtDelivery: Long? = null
        val reply = Reply { observationAtDelivery = AndroidVaultStorageGate.process.observationTicket() }

        activity.handleBeginWalletAddition(mapOf("version" to 1), reply)
        await(reply)

        assertEquals(mapOf("version" to 1, "status" to "locked"), reply.value)
        assertNull(reply.error)
        assertEquals(1, activity.transferCalls)
        assertNotNull("Rust completion must not remove the cover", field<View>(activity, "walletEntryPrivacyCover"))
        assertNotNull("The storage owner must close before terminal delivery", observationAtDelivery)

        val gate = checkNotNull(field<WalletRetirementCoverGate>(activity, "walletRetirementCoverGate"))
        val epoch = WalletRetirementCoverGate::class.java.getDeclaredField("epoch").apply {
            isAccessible = true
        }.getLong(gate)
        assertTrue(gate.isPending())
        MainActivity::class.java.getDeclaredMethod("walletRetirementRendered", Any::class.java).apply {
            isAccessible = true
        }.invoke(activity, mapOf("version" to 1, "epoch" to epoch, "rendered" to true))
        assertFalse(gate.isPending())
        assertNull(field<View>(activity, "walletEntryPrivacyCover"))
        shutdown(activity)
    }

    @Test
    fun lifecycleRetirementSupersedesAStaleAdditionFrameAck() {
        val activity = activity<WalletAdditionActivity>()
        val reply = Reply()
        activity.handleBeginWalletAddition(mapOf("version" to 1), reply)
        await(reply)
        assertEquals(mapOf("version" to 1, "status" to "locked"), reply.value)

        val gate = checkNotNull(field<WalletRetirementCoverGate>(activity, "walletRetirementCoverGate"))
        val epochField = WalletRetirementCoverGate::class.java.getDeclaredField("epoch").apply {
            isAccessible = true
        }
        val additionEpoch = epochField.getLong(gate)
        activity.lifecycleWalletLock = { true }
        MainActivity::class.java.getDeclaredMethod("lockWalletForLifecycle").apply {
            isAccessible = true
        }.invoke(activity)
        val lifecycleEpoch = epochField.getLong(gate)
        assertTrue(lifecycleEpoch > additionEpoch)

        val rendered = MainActivity::class.java.getDeclaredMethod(
            "walletRetirementRendered",
            Any::class.java,
        ).apply { isAccessible = true }
        rendered.invoke(
            activity,
            mapOf("version" to 1, "epoch" to additionEpoch, "rendered" to true),
        )
        assertNotNull(field<View>(activity, "walletEntryPrivacyCover"))
        assertTrue(gate.isPending())

        rendered.invoke(
            activity,
            mapOf("version" to 1, "epoch" to lifecycleEpoch, "rendered" to true),
        )
        assertNull(field<View>(activity, "walletEntryPrivacyCover"))
        assertFalse(gate.isPending())
        shutdown(activity)
    }

    @Test
    fun claimedRecoveryFailureRevokesBeforeOwnerReleaseAndTerminalDelivery() {
        val activity = activity<ClaimedRecoveryFailureActivity>()
        val delivered = CountDownLatch(1)
        var outcome: Result<Unit>? = null
        var observationAtDelivery: Long? = null

        activity.presentRecovery(AndroidRecoverySession.Mode.RESTORE, AndroidVaultProfile.TEE) {
            outcome = it
            observationAtDelivery = AndroidVaultStorageGate.process.observationTicket()
            delivered.countDown()
        }
        await(delivered)

        assertEquals(1, activity.claims)
        assertEquals(1, activity.revokes)
        assertTrue(activity.currentDuringRevoke)
        assertNull("The owner must still fence storage while command 6 runs", activity.observationDuringRevoke)
        assertEquals(VaultFailureCode.CANCELLED, (outcome?.exceptionOrNull() as? VaultFailure)?.code)
        assertNotNull("Owner close must precede terminal delivery", observationAtDelivery)
        shutdown(activity)
    }

    private inline fun <reified T : MainActivity> activity(): T =
        Robolectric.buildActivity(T::class.java).get().also { activity ->
            activity.setContentView(FrameLayout(activity))
            MainActivity::class.java.getDeclaredField("isForeground").apply {
                isAccessible = true
                setBoolean(activity, true)
            }
        }

    private fun await(reply: Reply) {
        repeat(200) {
            shadowOf(Looper.getMainLooper()).idle()
            if (reply.delivered.await(10, TimeUnit.MILLISECONDS)) return
        }
        assertTrue("Wallet addition did not reply", false)
    }

    private fun await(latch: CountDownLatch) {
        repeat(200) {
            shadowOf(Looper.getMainLooper()).idle()
            if (latch.await(10, TimeUnit.MILLISECONDS)) return
        }
        assertTrue("Claimed recovery did not finish", false)
    }

    @Suppress("UNCHECKED_CAST")
    private fun <T> field(activity: MainActivity, name: String): T? =
        MainActivity::class.java.getDeclaredField(name).apply { isAccessible = true }.get(activity) as T?

    private fun shutdown(activity: MainActivity) {
        MainActivity::class.java.getDeclaredMethod("shutdownLifecycleLockOwner").apply {
            isAccessible = true
        }.invoke(activity)
    }
}
