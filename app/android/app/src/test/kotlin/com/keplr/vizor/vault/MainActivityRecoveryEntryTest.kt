package com.keplr.vizor.vault

import android.os.Looper
import android.widget.FrameLayout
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
    override fun admissionRefusal(purpose: Admit, observed: Int) = foregroundAdmission(purpose, observed)

    override fun admitSetupFlow(request: SetupFlowRequest, result: MethodChannel.Result) {
        presentations++
        result.success(mapOf("phase" to "lockChoice"))
    }
}

private class MissingPermitRecoveryEntryActivity : MainActivity() {
    init { privateWorkFactory = { TestPrivateWork() } }
    var claimCalls = 0

    override fun inspectNativeInventory() = AndroidVaultInventory(VaultInventoryState.LOCKED)
    override fun inspectOwnedNativeInventory(owner: AndroidVaultStorageGate.Owner) =
        AndroidVaultInventory(VaultInventoryState.LOCKED)
    override fun recoveryCustodyFault(): Boolean = false
    override fun admissionRefusal(purpose: Admit, observed: Int) = foregroundAdmission(purpose, observed)
    override fun claimNativeWalletAdditionRecovery(): ByteArray {
        claimCalls++
        throw VaultFailure(VaultFailureCode.CANCELLED)
    }
}

private class PublicSetupEntryActivity : MainActivity() {
    val work = TestPrivateWork()
    init { privateWorkFactory = { work } }
    var claims = 0
    var revokes = 0
    var renewals = 0
    var renewalFails = false
    override fun inspectNativeInventory() = AndroidVaultInventory(VaultInventoryState.LOCKED)
    override fun inspectOwnedNativeInventory(owner: AndroidVaultStorageGate.Owner) =
        AndroidVaultInventory(VaultInventoryState.LOCKED)
    override fun recoveryCustodyFault() = false
    override fun admissionRefusal(purpose: Admit, observed: Int) = foregroundAdmission(purpose, observed)
    override fun claimNativeWalletAdditionRecovery(): ByteArray { claims++; return ByteArray(8) { claims.toByte() } }
    override fun renewNativeWalletAddition(attempt: ByteArray, owner: AndroidVaultStorageGate.Owner) {
        check(owner.isCurrent); check(attempt.contentEquals(ByteArray(8) { claims.toByte() }))
        renewals++
        if (renewalFails) throw VaultFailure(VaultFailureCode.STORAGE)
    }
    override fun revokeNativeWalletAddition(current: () -> Boolean) { check(current()); revokes++ }
    override fun resetNativeOwner() = true
    override fun createRecoveryNative(resetIfOwned: () -> Boolean): RecoveryNative = SyntheticRecoveryNative()
    override fun setupBiometricAvailability() = AndroidVaultBiometrics.Availability.NO_HARDWARE
    override fun setupBiometricName() = "Biometrics"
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
        val activity = testMainActivityController(RecoveryEntryActivity::class.java).get()
        MainActivity::class.java.getDeclaredField("isForeground").apply {
            isAccessible = true
            setBoolean(activity, true)
        }
        val arguments = mapOf(
            "version" to 1,
            "id" to "ab".repeat(32),
            "mode" to "restore",
            "profile" to "android-tee",
        )

        activity.inventory = AndroidVaultInventory(VaultInventoryState.EMPTY)
        val allowed = Reply()
        activity.handleSetupFlow("beginSetupFlow", arguments, allowed)
        await(allowed)
        assertEquals(mapOf("phase" to "lockChoice"), allowed.value)
        assertNull(allowed.error)
        assertEquals(1, activity.presentations)

        val occupiedActivity = testMainActivityController(MissingPermitRecoveryEntryActivity::class.java).get()
        MainActivity::class.java.getDeclaredField("isForeground").apply {
            isAccessible = true
            setBoolean(occupiedActivity, true)
        }
        val occupiedWithoutPermission = Reply()
        occupiedActivity.handleSetupFlow("beginSetupFlow", arguments, occupiedWithoutPermission)
        await(occupiedWithoutPermission)
        assertEquals("vault_cancelled", occupiedWithoutPermission.error)
        assertNull(occupiedWithoutPermission.value)
        assertEquals(1, occupiedActivity.claimCalls)
        assertNotNull(
            "A missing permit is an ordinary refusal, not a permanent storage fault",
            AndroidVaultStorageGate.process.observationTicket(),
        )
        assertNull(
            MainActivity::class.java.getDeclaredField("recoveryOwner").apply {
                isAccessible = true
            }.get(occupiedActivity),
        )

        activity.inventory = AndroidVaultInventory(VaultInventoryState.UNAVAILABLE)
        val blocked = Reply()
        activity.handleSetupFlow("beginSetupFlow", arguments, blocked)
        await(blocked)
        assertEquals("vault_storage", blocked.error)
        assertNull(blocked.value)
        assertEquals(1, activity.presentations)
    }

    @Test
    fun directOccupiedRecoveryPresentationAlsoRequiresTheNativePermission() {
        val activity = testMainActivityController(MissingPermitRecoveryEntryActivity::class.java).get()
        MainActivity::class.java.getDeclaredField("isForeground").apply {
            isAccessible = true
            setBoolean(activity, true)
        }
        val reply = Reply()
        activity.admitSetupFlow(SetupFlowRequest("ab".repeat(32), launch = RecoveryLaunch(
            AndroidRecoverySession.Mode.RESTORE, AndroidVaultProfile.TEE)), reply)
        shadowOf(Looper.getMainLooper()).idle()

        assertEquals("vault_cancelled", reply.error)
        assertEquals(1, activity.claimCalls)
        assertNull(
            MainActivity::class.java.getDeclaredField("recoveryOwner").apply {
                isAccessible = true
            }.get(activity),
        )
    }

    @Test fun publicLockRetainsAdmissionUntilExactCancelAndStaleCancelCannotRetireSuccessor() {
        val activity = testMainActivityController(PublicSetupEntryActivity::class.java).get()
        activity.setContentView(FrameLayout(activity))
        MainActivity::class.java.getDeclaredField("isForeground").apply { isAccessible = true; setBoolean(activity, true) }
        fun begin(id: String): Map<*, *> {
            val reply = Reply()
            activity.handleSetupFlow("beginSetupFlow", mapOf("version" to 1, "id" to id,
                "mode" to "restore", "profile" to "android-tee"), reply)
            await(reply)
            assertNull(reply.error)
            return reply.value as Map<*, *>
        }
        fun command(name: String, snapshot: Map<*, *>): Reply {
            val reply = Reply()
            activity.handleSetupFlow(name, mapOf("version" to 1, "id" to snapshot["id"],
                "generation" to snapshot["generation"]), reply)
            await(reply)
            return reply
        }
        val first = begin("ab".repeat(32))
        assertEquals("lockChoice", first["phase"])
        assertEquals(1, activity.claims)
        assertNull(AndroidVaultStorageGate.process.observationTicket())
        val cancelled = command("cancelSetupFlow", first).value as Map<*, *>
        assertEquals("cancelled", cancelled["phase"])
        assertEquals(0, activity.revokes)
        assertEquals(1, activity.renewals)
        assertNotNull(AndroidVaultStorageGate.process.observationTicket())
        assertEquals(cancelled, command("readSetupFlow", first).value)
        val terminalWait = Reply()
        activity.handleSetupFlow("awaitSetupCompletion", mapOf("version" to 1, "id" to first["id"],
            "generation" to first["generation"], "revision" to cancelled["revision"]), terminalWait)
        await(terminalWait)
        assertNull(terminalWait.value)
        assertEquals("vault_cancelled", terminalWait.error)
        val futureWait = Reply()
        activity.handleSetupFlow("awaitSetupCompletion", mapOf("version" to 1, "id" to first["id"],
            "generation" to first["generation"], "revision" to (cancelled["revision"] as Long) + 1), futureWait)
        await(futureWait)
        assertEquals("vault_cancelled", futureWait.error)
        val next = begin("cd".repeat(32))
        assertEquals("absent", (command("cancelSetupFlow", first).value as Map<*, *>)["phase"])
        assertEquals(0, activity.revokes)
        assertEquals(1, activity.renewals)
        assertNull(AndroidVaultStorageGate.process.observationTicket())
        assertEquals("lockChoice", (command("readSetupFlow", next).value as Map<*, *>)["phase"])
        command("cancelSetupFlow", next)
        assertEquals(2, activity.claims)
        assertEquals(0, activity.revokes)
        assertEquals(2, activity.renewals)
        assertNotNull(AndroidVaultStorageGate.process.observationTicket())
    }

    @Test fun focusOnlyCoverPausesSetupContinueWithoutChangingTheStep() {
        val activity = testMainActivityController(PublicSetupEntryActivity::class.java).get()
        activity.setContentView(FrameLayout(activity))
        MainActivity::class.java.getDeclaredField("isForeground").apply { isAccessible = true; setBoolean(activity, true) }
        val begin = Reply()
        activity.handleSetupFlow("beginSetupFlow", mapOf("version" to 1, "id" to "ab".repeat(32),
            "mode" to "restore", "profile" to "android-tee"), begin)
        await(begin)
        val snapshot = begin.value as Map<*, *>
        assertEquals("lockChoice", snapshot["phase"])
        // Window focus loss without onPause, as a system sheet over the app.
        activity.onWindowFocusChanged(false)
        val paused = Reply()
        activity.handleSetupFlow("continueSetupFlow", mapOf("version" to 1, "id" to snapshot["id"],
            "generation" to snapshot["generation"], "revision" to snapshot["revision"],
            "method" to "pin", "useBiometrics" to false), paused)
        await(paused)
        assertEquals("vault_inactive", paused.error)
        val read = Reply()
        activity.handleSetupFlow("readSetupFlow", mapOf("version" to 1, "id" to snapshot["id"],
            "generation" to snapshot["generation"]), read)
        await(read)
        val current = read.value as Map<*, *>
        assertEquals("lockChoice", current["phase"])
        assertEquals(snapshot["revision"], current["revision"])
        val cancel = Reply()
        activity.handleSetupFlow("cancelSetupFlow", mapOf("version" to 1, "id" to snapshot["id"],
            "generation" to snapshot["generation"]), cancel)
        await(cancel)
    }

    @Test fun failedRetryIssuanceRevokesAndReportsStorage() {
        val activity = testMainActivityController(PublicSetupEntryActivity::class.java).get()
        activity.setContentView(FrameLayout(activity))
        MainActivity::class.java.getDeclaredField("isForeground").apply { isAccessible = true; setBoolean(activity, true) }
        val begin = Reply()
        activity.handleSetupFlow("beginSetupFlow", mapOf("version" to 1, "id" to "ef".repeat(32),
            "mode" to "create", "profile" to "android-tee"), begin)
        await(begin)
        val snapshot = begin.value as Map<*, *>
        activity.renewalFails = true
        try {
            val cancel = Reply()
            activity.handleSetupFlow("cancelSetupFlow", mapOf("version" to 1, "id" to snapshot["id"],
                "generation" to snapshot["generation"]), cancel)
            await(cancel)
            assertEquals("failed", (cancel.value as Map<*, *>)["phase"])
            assertEquals(1, activity.renewals)
            assertEquals(1, activity.revokes)
            assertTrue(AndroidVaultStorageGate.process.hasCleanupFault)
        } finally {
            // This test deliberately poisons the process singleton. Keep that
            // production fault sticky until the assertion, then isolate tests.
            AndroidVaultStorageGate::class.java.getDeclaredField("fault").apply {
                isAccessible = true; setBoolean(AndroidVaultStorageGate.process, false)
            }
        }
    }

    @Test fun publicLockChoiceRetainsAdmissionUntilActualCancellationWithoutAFrameReply() {
        val activity = testMainActivityController(PublicSetupEntryActivity::class.java).get()
        activity.setContentView(FrameLayout(activity))
        MainActivity::class.java.getDeclaredField("isForeground").apply { isAccessible = true; setBoolean(activity, true) }
        val begin = Reply()
        activity.handleSetupFlow("beginSetupFlow", mapOf("version" to 1, "id" to "ef".repeat(32),
            "mode" to "create", "profile" to "android-tee"), begin)
        await(begin)
        val snapshot = begin.value as Map<*, *>
        assertEquals(1, activity.work.pending.size)
        assertEquals(PrivateWorkPhase.RETAINED, activity.work.phases[activity.work.pending.single()])
        shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofSeconds(11))
        val read = Reply()
        activity.handleSetupFlow("readSetupFlow", mapOf("version" to 1, "id" to snapshot["id"],
            "generation" to snapshot["generation"]), read)
        await(read)
        assertEquals("lockChoice", (read.value as Map<*, *>)["phase"])
        assertEquals(0, activity.revokes)
        assertNull(AndroidVaultStorageGate.process.observationTicket())
        val cancel = Reply()
        activity.handleSetupFlow("cancelSetupFlow", mapOf("version" to 1, "id" to snapshot["id"],
            "generation" to snapshot["generation"]), cancel)
        await(cancel)
        assertEquals("cancelled", (cancel.value as Map<*, *>)["phase"])
        assertTrue(activity.work.pending.isEmpty())
        assertNotNull(AndroidVaultStorageGate.process.observationTicket())
    }

    private fun await(reply: Reply) {
        repeat(100) {
            shadowOf(Looper.getMainLooper()).idle()
            if (reply.delivered.await(10, TimeUnit.MILLISECONDS)) return
        }
        assertTrue("Recovery entry did not reply", false)
    }
}
