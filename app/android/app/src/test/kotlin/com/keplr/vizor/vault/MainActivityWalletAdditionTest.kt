package com.keplr.vizor.vault

import android.os.Looper
import android.view.View
import android.widget.FrameLayout
import io.flutter.plugin.common.MethodCall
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
    override fun admissionRefusal(purpose: Admit, observed: Int) = foregroundAdmission(purpose, observed)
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
    override fun admissionRefusal(purpose: Admit, observed: Int) = foregroundAdmission(purpose, observed)
    override fun inspectOwnedNativeInventory(owner: AndroidVaultStorageGate.Owner) =
        AndroidVaultInventory(VaultInventoryState.LOCKED)
    override fun claimNativeWalletAdditionRecovery(): ByteArray {
        claims++
        return ByteArray(8)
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
@Config(manifest = Config.NONE, sdk = [35], shadows = [LifecycleResetTestBridge::class])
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
    fun setupDispatchLeavesUnknownCallsUntouchedAndRejectsMalformedPhraseRequests() {
        val activity = activity<WalletAdditionActivity>()
        val reply = Reply()
        assertFalse(activity.setupSession.handle(MethodCall("unknown", null), reply))
        assertEquals(1L, reply.delivered.count)
        assertTrue(activity.setupSession.handle(MethodCall("launchPhraseView", null), reply))
        assertEquals("invalid_argument", reply.error)
        assertEquals(0, activity.transferCalls)
    }

    @Test
    fun fullPrecheckLeavesTheSourceOpenWithoutTransferOrCover() {
        val activity = activity<WalletAdditionActivity>().apply { full = true }
        var observationAtDelivery: Long? = null
        val reply = Reply { observationAtDelivery = AndroidVaultStorageGate.process.observationTicket() }

        activity.setupSession.handleBeginWalletAddition(mapOf("version" to 1), reply)
        await(reply)

        assertEquals(mapOf("version" to 1, "status" to "full"), reply.value)
        assertNull(reply.error)
        assertEquals(0, activity.transferCalls)
        assertEquals(0, activity.revokeCalls)
        assertFalse("Full precheck never creates the global cover", field<Lazy<AppPrivacyCover>>(activity, "appPrivacyCover\$delegate")!!.isInitialized())
        assertNotNull("The owner must close before the full result", observationAtDelivery)
        shutdown(activity)
    }

    @Test
    fun lockedResultReleasesStorageIndependentlyOfGlobalPrivacyReadiness() {
        val activity = activity<WalletAdditionActivity>()
        var observationAtDelivery: Long? = null
        val reply = Reply { observationAtDelivery = AndroidVaultStorageGate.process.observationTicket() }
        activity.setupSession.handleBeginWalletAddition(mapOf("version" to 1), reply)
        await(reply)
        assertEquals(mapOf("version" to 1, "status" to "locked"), reply.value)
        assertNull(reply.error)
        assertEquals(1, activity.transferCalls)
        assertNotNull("Storage must close before terminal delivery", observationAtDelivery)
        val privacy = field<Lazy<AppPrivacyCover>>(activity, "appPrivacyCover\$delegate")!!.value
        assertTrue(privacy.held)
        val events = mutableListOf<AppPrivacyTuple>()
        val engine = Any()
        privacy.bind(engine, events::add)
        // Match the app's window attachment before checking a published tuple.
        privacy.attach(engine) {}
        org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
        assertEquals(AppPrivacyState.LOCKED, events.last().state)
        val addition = events.last()
        activity.lifecycleWalletLock = { true }
        MainActivity::class.java.getDeclaredMethod("lockWalletForLifecycle").apply { isAccessible = true }.invoke(activity)
        assertTrue(events.last().coverEpoch > addition.coverEpoch)
        assertTrue(events.last().selectionEpoch > addition.selectionEpoch)
        assertEquals("stale", privacy.ready(engine, addition).fields()["status"])
        assertTrue(privacy.held)
        shutdown(activity)
    }

    @Test
    fun publicAdditionPaintPreservesRequiredCoversAndLifecycleProtection() {
        for (covered in listOf(false, true)) {
            val controller = testMainActivityController(WalletAdditionActivity::class.java)
            val activity = controller.get()
            injectPrivateWork(activity)
            activity.setContentView(FrameLayout(activity))
            MainActivity::class.java.getDeclaredField("isForeground").apply {
                isAccessible = true
                setBoolean(activity, true)
            }
            controller.visible()
            val privacy = field<Lazy<AppPrivacyCover>>(activity, "appPrivacyCover\$delegate")!!.value
            val events = mutableListOf<AppPrivacyTuple>()
            val engine = Any()
            privacy.bind(engine, events::add)
            // Binding alone does not represent an attached native window.
            privacy.attach(engine) {}
            shadowOf(Looper.getMainLooper()).idle()
            if (!covered) assertEquals("released", privacy.ready(engine, events.last()).fields()["status"])
            val reply = Reply()
            activity.setupSession.handleBeginWalletAddition(mapOf("version" to 1, "publicFramePainted" to true), reply)
            await(reply)
            assertEquals(mapOf("version" to 1, "status" to "locked"), reply.value)
            assertEquals(1, activity.transferCalls)
            assertEquals(covered, privacy.held)
            privacy.protectForOsTransition()
            assertTrue(privacy.held)
            shutdown(activity)
        }
    }

    @Test
    fun claimedRecoveryFailureRevokesBeforeOwnerReleaseAndTerminalDelivery() {
        val activity = activity<ClaimedRecoveryFailureActivity>()
        val delivered = CountDownLatch(1)
        var observationAtDelivery: Long? = null

        val reply = Reply {
            observationAtDelivery = AndroidVaultStorageGate.process.observationTicket()
            delivered.countDown()
        }
        activity.admitSetupFlow(SetupFlowRequest("ab".repeat(32), launch = RecoveryLaunch(
            AndroidRecoverySession.Mode.RESTORE, AndroidVaultProfile.TEE)), reply)
        await(delivered)

        assertEquals(1, activity.claims)
        assertEquals(1, activity.revokes)
        assertTrue(activity.currentDuringRevoke)
        assertNull("The owner must still fence storage while command 6 runs", activity.observationDuringRevoke)
        assertEquals("vault_cancelled", reply.error)
        assertNotNull("Owner close must precede terminal delivery", observationAtDelivery)
        shutdown(activity)
    }

    private inline fun <reified T : MainActivity> activity(): T =
        testMainActivityController(T::class.java).get().also { activity ->
            TestActivityPrivateWork(activity)
            injectPrivateWork(activity)
            activity.setContentView(FrameLayout(activity))
            MainActivity::class.java.getDeclaredField("isForeground").apply {
                isAccessible = true
                setBoolean(activity, true)
            }
        }

    private fun injectPrivateWork(activity: MainActivity) {
        // This fixture models no address JNI work; use the same injected registry as sibling OS tests.
        val scans = field<Lazy<AndroidVaultAddressScan>>(activity, "addressScans\$delegate")!!.value
        org.robolectric.util.ReflectionHelpers.setField(scans, "work", TestPrivateWork())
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
