package com.keplr.vizor.vault

import android.os.Looper
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

private class RecoveryEntryActivity : MainActivity() {
    var inventory = AndroidVaultInventory(VaultInventoryState.UNAVAILABLE)
    var presentations = 0

    override fun inspectNativeInventory(): AndroidVaultInventory = inventory
    override fun recoveryCustodyFault(): Boolean = false
    override fun recoveryCustodyBusy(): Boolean = false

    override fun presentRecovery(
        mode: AndroidRecoverySession.Mode,
        profile: AndroidVaultProfile,
        completion: (Result<Unit>) -> Unit,
    ) {
        presentations++
        completion(Result.success(Unit))
    }
}

private class MissingPermitRecoveryEntryActivity : MainActivity() {
    var claimCalls = 0

    override fun inspectNativeInventory() = AndroidVaultInventory(VaultInventoryState.LOCKED)
    override fun inspectOwnedNativeInventory(owner: AndroidVaultStorageGate.Owner) =
        AndroidVaultInventory(VaultInventoryState.LOCKED)
    override fun recoveryCustodyFault(): Boolean = false
    override fun recoveryCustodyBusy(): Boolean = false
    override fun claimNativeWalletAdditionRecovery() {
        claimCalls++
        throw VaultFailure(VaultFailureCode.CANCELLED)
    }
}

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class MainActivityRecoveryEntryTest {
    private class Reply : MethodChannel.Result {
        val delivered = CountDownLatch(1)
        var value: Any? = null
        var error: String? = null

        override fun success(result: Any?) {
            value = result
            delivered.countDown()
        }

        override fun error(code: String, message: String?, details: Any?) {
            error = code
            delivered.countDown()
        }

        override fun notImplemented() {
            error = "not_implemented"
            delivered.countDown()
        }
    }

    @Test
    fun productionRecoveryEntryRequiresAdditionPermissionForOccupiedStorage() {
        val activity = Robolectric.buildActivity(RecoveryEntryActivity::class.java).get()
        MainActivity::class.java.getDeclaredField("isForeground").apply {
            isAccessible = true
            setBoolean(activity, true)
        }
        val arguments = mapOf(
            "version" to 1,
            "mode" to "restore",
            "profile" to "android-tee",
        )

        activity.inventory = AndroidVaultInventory(VaultInventoryState.EMPTY)
        val allowed = Reply()
        activity.handleRecoveryLaunch(arguments, allowed)
        await(allowed)
        assertEquals(mapOf("version" to 1, "status" to "completed"), allowed.value)
        assertNull(allowed.error)
        assertEquals(1, activity.presentations)

        val occupiedActivity = Robolectric.buildActivity(MissingPermitRecoveryEntryActivity::class.java).get()
        MainActivity::class.java.getDeclaredField("isForeground").apply {
            isAccessible = true
            setBoolean(occupiedActivity, true)
        }
        val occupiedWithoutPermission = Reply()
        occupiedActivity.handleRecoveryLaunch(arguments, occupiedWithoutPermission)
        await(occupiedWithoutPermission)
        assertNull(occupiedWithoutPermission.error)
        assertEquals(
            mapOf("version" to 1, "status" to "cancelled"),
            occupiedWithoutPermission.value,
        )
        assertEquals(1, occupiedActivity.claimCalls)
        assertNotNull(
            "A missing permit is an ordinary refusal, not a permanent storage fault",
            AndroidVaultStorageGate.process.observationTicket(),
        )
        assertNull(
            MainActivity::class.java.getDeclaredField("recoveryOverlay").apply {
                isAccessible = true
            }.get(occupiedActivity),
        )

        activity.inventory = AndroidVaultInventory(VaultInventoryState.UNAVAILABLE)
        val blocked = Reply()
        activity.handleRecoveryLaunch(arguments, blocked)
        await(blocked)
        assertEquals("vault_storage", blocked.error)
        assertNull(blocked.value)
        assertEquals(1, activity.presentations)
    }

    @Test
    fun directOccupiedRecoveryPresentationAlsoRequiresTheNativePermission() {
        val activity = Robolectric.buildActivity(MissingPermitRecoveryEntryActivity::class.java).get()
        MainActivity::class.java.getDeclaredField("isForeground").apply {
            isAccessible = true
            setBoolean(activity, true)
        }
        var outcome: Result<Unit>? = null
        activity.presentRecovery(AndroidRecoverySession.Mode.RESTORE, AndroidVaultProfile.TEE) {
            outcome = it
        }
        shadowOf(Looper.getMainLooper()).idle()

        assertEquals(VaultFailureCode.CANCELLED, (outcome?.exceptionOrNull() as? VaultFailure)?.code)
        assertEquals(1, activity.claimCalls)
        assertNull(
            MainActivity::class.java.getDeclaredField("recoveryOverlay").apply {
                isAccessible = true
            }.get(activity),
        )
    }

    private fun await(reply: Reply) {
        repeat(100) {
            shadowOf(Looper.getMainLooper()).idle()
            if (reply.delivered.await(10, TimeUnit.MILLISECONDS)) return
        }
        assertTrue("Recovery entry did not reply", false)
    }
}
