package com.keplr.vizor.vault

import android.os.Looper
import android.widget.FrameLayout
import io.flutter.plugin.common.MethodChannel
import java.lang.reflect.Proxy
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.util.ReflectionHelpers

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class AndroidAutoLockReviewTest {
    private class Queue : VaultScheduler {
        val workers = mutableListOf<() -> Unit>()
        val main = mutableListOf<() -> Unit>()
        override fun now() = 0L
        override fun requireMain() = Unit
        override fun worker(body: () -> Unit) { workers += body }
        override fun main(body: () -> Unit) { main += body }
        override fun timeout(milliseconds: Long, body: () -> Unit) = AutoCloseable { }
        fun workers() { while (workers.isNotEmpty()) workers.removeAt(0).invoke() }
        fun main() { while (main.isNotEmpty()) main.removeAt(0).invoke() }
    }

    @Test fun theLastHostHandsOffAnAlreadyDeliveredLeaseAfterAbandonment() {
        val selection = TestSessionDriver().selection()
        val queue = Queue()
        val owner = AndroidAutoLockOwner({ 0 }, { true }, queue,
            selection::prepareFence, selection::drainWithoutHost) {
            event, _, _, _, _ -> AutoLockDecision(event == AutoLockEvent.LOCK_NOW)
        }
        val host = Any()
        var lease: SessionSelection.Lease? = null
        owner.attach(host) { lease = selection.begin() }
        owner.start(host)
        owner.lockImmediately()
        queue.workers(); queue.main()
        val outgoing = checkNotNull(lease)
        assertTrue(selection.state().flags and SessionCommand.LOCK_IN_FLIGHT != 0)
        owner.detach(host)
        // A process worker may run before onDestroy reaches Activity abandonment.
        queue.workers()
        assertTrue(selection.abandon(outgoing))
        queue.main(); queue.workers(); queue.main()
        assertEquals("The outgoing lease consumed the only hostless drain attempt", 0,
            selection.state().flags and (SessionCommand.LOCK_PENDING or SessionCommand.LOCK_IN_FLIGHT))
        assertTrue(queue.workers.isEmpty() && queue.main.isEmpty())
    }

    @Test fun aNewerCompletedExplicitRequestCannotAssignRetryToAnOlderQueuedFence() {
        val selection = TestSessionDriver().selection()
        val captured = selection.prepareFence()
        val explicit = checkNotNull(selection.beginExplicit())
        assertEquals(0, selection.step(explicit).status)
        captured()
        assertTrue(selection.isDraining())
        assertFalse("A successful newer user request assigned deliberate retry to an older lifecycle fence",
            selection.requiresExplicitLockRetry())
        val lifecycle = checkNotNull(selection.begin())
        assertEquals(0, selection.step(lifecycle).status)
        assertFalse(selection.isDraining())
    }

    @Test fun aDistinctFenceDrainsAfterTheOldExplicitReceiptFinishesNativeCleanup() {
        val activity = testMainActivityController().get()
        activity.setContentView(FrameLayout(activity))
        val fixture = TestActivityPrivateWork(activity)
        val sessions = Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
            arrayOf(VaultNativeSessions::class.java)) { _, method, args ->
            check(method.name == "sessionTransition")
            testSessionReply(args)
        } as VaultNativeSessions
        val scheduler = RoundScheduler()
        val vault = AndroidVaultCoordinator({ error("No protected read") }, AndroidRustAdmission(),
            scheduler, sessions, { error("No new root") }, {})
        ReflectionHelpers.setField(activity, "nativeVault\$delegate", lazyOf(vault))
        val addresses = AndroidVaultAddressScan(vault, scheduler, { false }, { false },
            { error("No scan") }, { error("No address") }, { false }, {}, { 0 }, { _, _ -> }, {},
            { 2 }, TestPrivateWork(), { _ -> null })
        ReflectionHelpers.setField(activity, "addressScans\$delegate", lazyOf(addresses))
        ReflectionHelpers.setField(activity, "isForeground", true)
        val root = AndroidVaultStorageGate().reserveOwner()
        val child = root.acquireUse()
        fixture.bind(RustPrivateWork.CREDENTIAL, root) { root.close() }
        val original = activity.sessionSelection.driver
        var firstLease = 0L
        var newerFence = false
        var claims = 0
        activity.sessionSelection = SessionSelection(SessionTransitionDriver { command, now, ticket ->
            original.call(command, now, ticket).let { result ->
                if (command == SessionCommand.LOCK_CLAIM && result.status == 0) {
                    claims++
                    if (firstLease == 0L) firstLease = result.ticket
                }
                if (command == SessionCommand.LOCK_FENCE) newerFence = true
                // Rust invalidates the completed receipt when a fresh fence begins.
                if (command == SessionCommand.LOCK_RECEIPT && newerFence && ticket == firstLease)
                    result.copy(status = 15) else result
            }
        }, { 0L }, {}, { true })
        val replies = mutableListOf<String>()
        val reply = object : MethodChannel.Result {
            override fun success(result: Any?) { replies += "locked" }
            override fun error(code: String, message: String?, details: Any?) { replies += code }
            override fun notImplemented() = fail("Expected Lock")
        }
        val lifecycle = MainActivity::class.java.getDeclaredMethod("lockWalletForLifecycle").apply { isAccessible = true }
        val queue = Queue()
        val owner = AndroidAutoLockOwner({ 0 }, { true }, queue, activity.sessionSelection::prepareFence) {
            event, _, _, _, _ -> AutoLockDecision(event == AutoLockEvent.LOCK_NOW)
        }
        owner.attach(activity) { lifecycle.invoke(activity) }
        owner.start(activity)
        try {
            MainActivity::class.java.getDeclaredMethod("lockWalletExplicitly", MethodChannel.Result::class.java,
                Boolean::class.javaPrimitiveType).apply { isAccessible = true }.invoke(activity, reply, false)
            awaitActivityLockWorker(activity)
            assertTrue(replies.isEmpty())
            assertNotNull(ReflectionHelpers.getField<SessionSelection.Lease?>(activity, "sessionLockTask"))
            assertFalse(activity.sessionSelection.isDraining())
            owner.lockImmediately(); queue.workers(); queue.main()
            assertTrue(activity.sessionSelection.isDraining())
            assertEquals(1, claims)
            child.close()
            shadowOf(Looper.getMainLooper()).idle()
            awaitActivityLockWorker(activity)
            assertEquals(listOf("vault_inactive"), replies)
            assertEquals("The new fence needs an executor without another foreground event", 2, claims)
            assertFalse(activity.sessionSelection.isDraining())
        } finally {
            child.close(); root.close()
            MainActivity::class.java.getDeclaredMethod("shutdownLifecycleLockOwner")
                .apply { isAccessible = true }.invoke(activity)
        }
    }
}
