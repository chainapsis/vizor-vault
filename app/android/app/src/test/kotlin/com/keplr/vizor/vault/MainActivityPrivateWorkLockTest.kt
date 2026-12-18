package com.keplr.vizor.vault

import android.os.Looper
import android.widget.FrameLayout
import io.flutter.plugin.common.MethodChannel
import java.lang.reflect.Proxy
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class MainActivityPrivateWorkLockTest {
    private class Reply : MethodChannel.Result {
        var value: Any? = null
        var error: String? = null
        var replies = 0
        override fun success(result: Any?) { replies++; value = result }
        override fun error(code: String, message: String?, details: Any?) { replies++; error = code }
        override fun notImplemented() = fail("Unexpected method")
    }

    @Test fun rustFirstExpiryRetainsAndFaultsPendingNativeDebt() = checkExpiry(false, true)
    @Test fun nativeFirstExpiryRetainsAndFaultsPendingNativeDebt() = checkExpiry(true, true)
    @Test fun rustFirstExpiryWithoutNativeDebtReportsBusy() = checkExpiry(false, false)
    @Test fun nativeFirstExpiryWithoutNativeDebtReportsBusy() = checkExpiry(true, false)

    private fun checkExpiry(nativeFirst: Boolean, pendingDebt: Boolean) {
        val activity = testMainActivityController().get()
        activity.setContentView(FrameLayout(activity))
        val work = TestPrivateWork()
        activity.privateWorkFactory = { work }
        val scheduler = RoundScheduler()
        val sessions = Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
            arrayOf(VaultNativeSessions::class.java)) { _, method, arguments ->
            if (method.name == "sessionTransition") testSessionReply(arguments) else error("No native payload")
        } as VaultNativeSessions
        val vault = AndroidVaultCoordinator({ error("No protected read") }, AndroidRustAdmission(),
            scheduler, sessions, { error("No new root") }, {})
        fun field(name: String, value: Any?) = MainActivity::class.java.getDeclaredField(name)
            .apply { isAccessible = true }.set(activity, value)
        field("nativeVault\$delegate", lazyOf(vault))
        val addresses = AndroidVaultAddressScan(vault, scheduler, { false }, { false },
            { error("No scan") }, { error("No address") }, { false }, {}, { 0 }, { _, _ -> }, {},
            { 2 }, TestPrivateWork(), { _ -> null })
        field("addressScans\$delegate", lazyOf(addresses))
        field("isForeground", true)
        val effects = MainActivity::class.java.getDeclaredField("privateWorkEffects")
            .apply { isAccessible = true }.get(activity) as PrivateWorkEffects
        val gate = AndroidVaultStorageGate()
        val child = if (pendingDebt) {
            val root = gate.reserveOwner()
            val use = root.acquireUse()
            val registration = checkNotNull(effects.bind(RustPrivateWork.CREDENTIAL, root,
                { it() }, { root.block() }, { root.close() }))
            work.retirements[registration.ticket] = PrivateWorkRetirement.LOCK
            use
        } else null
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        val driver = TestSessionDriver()
        activity.sessionSelection = SessionSelection(scriptedSessionDriver { command, now, ticket ->
            if (command == SessionCommand.LOCK_STEP) {
                entered.countDown()
                if (nativeFirst) check(release.await(2, TimeUnit.SECONDS))
                driver.call(command, now + 120_000, ticket)
            } else driver.call(command, now, ticket)
        }, { 0 }, {}, { true })
        val lock = MainActivity::class.java.getDeclaredMethod("lockWalletExplicitly", MethodChannel.Result::class.java,
            Boolean::class.javaPrimitiveType).apply { isAccessible = true }
        val worker = MainActivity::class.java.getDeclaredField("probeExecutor").apply { isAccessible = true }
            .get(activity) as java.util.concurrent.ExecutorService
        val reply = Reply()
        try {
            lock.invoke(activity, reply, false)
            assertTrue(entered.await(2, TimeUnit.SECONDS))
            if (nativeFirst) {
                shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofSeconds(120))
                release.countDown()
            }
            worker.submit {}.get(2, TimeUnit.SECONDS)
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals(if (pendingDebt) "vault_storage" else "vault_busy", reply.error)
            assertEquals(pendingDebt, work.faulted)
            assertEquals(if (pendingDebt) 1 else 0, work.pending.size)
            child?.close()
            shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofSeconds(120))
            assertEquals(1, reply.replies)
            assertTrue(work.pending.isEmpty())
            assertEquals(pendingDebt, work.faulted)
        } finally {
            release.countDown(); child?.close()
            MainActivity::class.java.getDeclaredMethod("shutdownLifecycleLockOwner")
                .apply { isAccessible = true }.invoke(activity)
        }
    }

    @Test fun busyLockJoinsItsExactRootAndReusesTheSameExecutorReceipt() {
        for ((failEnd, interrupted) in listOf(false to false, true to false, false to true)) {
            val activity = testMainActivityController().get()
            activity.setContentView(FrameLayout(activity))
            val work = TestPrivateWork()
            activity.privateWorkFactory = { work }
            val scheduler = RoundScheduler()
            val sessions = Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, method, arguments ->
                if (method.name == "sessionTransition") testSessionReply(arguments) else error("No native payload")
            } as VaultNativeSessions
            val vault = AndroidVaultCoordinator({ error("No protected read") }, AndroidRustAdmission(),
                scheduler, sessions, { error("No new root") }, {})
            fun field(name: String, value: Any?) = MainActivity::class.java.getDeclaredField(name)
                .apply { isAccessible = true }.set(activity, value)
            field("nativeVault\$delegate", lazyOf(vault))
            val addresses = AndroidVaultAddressScan(vault, scheduler, { false }, { false },
                { error("No scan") }, { error("No address") }, { false }, {}, { 0 }, { _, _ -> }, {},
                { 2 }, TestPrivateWork(), { _ -> null })
            field("addressScans\$delegate", lazyOf(addresses)); field("isForeground", true)
            val kind = MainActivity::class.java.declaredClasses.single { it.simpleName == "ScopeKind" }
            val scope = MainActivity::class.java.getDeclaredMethod("reserveScope", kind, String::class.java,
                Admit::class.java, Boolean::class.javaPrimitiveType).apply { isAccessible = true }
                .invoke(activity, kind.enumConstants.single { it.toString() == "WALLET" }, "ab".repeat(32), Admit.START, false)
            val root = scope.javaClass.getDeclaredField("owner").apply { isAccessible = true }.get(scope) as AndroidVaultStorageGate.Owner
            val child = root.acquireUse()
            val ticket = work.pending.single()
            work.retirements[ticket] = PrivateWorkRetirement.LOCK
            val canLock = MainActivity::class.java.getDeclaredMethod("registeredLockResources").apply { isAccessible = true }
            assertEquals(true, canLock.invoke(activity))
            var steps = 0
            val stepped = CountDownLatch(1)
            activity.lifecycleWalletLock = { steps++; stepped.countDown(); true }
            val original = activity.sessionSelection.driver
            var interrupt = interrupted
            activity.sessionSelection = SessionSelection(scriptedSessionDriver { command, now, ticket ->
                val receipt = original.call(command, now, ticket)
                if (command == SessionCommand.LOCK_STEP && receipt.status == 0 && interrupt) {
                    interrupt = false
                    receipt.copy(status = 15)
                } else receipt
            }, { 0 }, {}, { true })
            val lock = MainActivity::class.java.getDeclaredMethod("lockWalletExplicitly", MethodChannel.Result::class.java,
                Boolean::class.javaPrimitiveType).apply { isAccessible = true }
            val first = Reply(); lock.invoke(activity, first, false)
            assertTrue(stepped.await(2, TimeUnit.SECONDS))
            val worker = MainActivity::class.java.getDeclaredField("probeExecutor").apply { isAccessible = true }
                .get(activity) as java.util.concurrent.ExecutorService
            worker.submit {}.get(2, TimeUnit.SECONDS)
            shadowOf(Looper.getMainLooper()).idle()
            assertNull(first.value)
            if (interrupted) assertEquals("vault_inactive", first.error) else assertNull(first.error)
            val second = Reply(); lock.invoke(activity, second, false)
            worker.submit {}.get(2, TimeUnit.SECONDS)
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals(if (interrupted) 2 else 1, steps)
            work.failEnd = failEnd
            MainActivity::class.java.getDeclaredMethod("finishScope", scope.javaClass,
                Boolean::class.javaPrimitiveType, kotlin.jvm.functions.Function0::class.java)
                .apply { isAccessible = true }.invoke(activity, scope, true, {})
            assertNull(first.value); assertNull(second.value)
            assertEquals(setOf(ticket), work.pending)
            child.close()
            shadowOf(Looper.getMainLooper()).idle()
            for (reply in if (interrupted) listOf(second) else listOf(first, second)) {
                if (failEnd) assertEquals("vault_storage", reply.error)
                else assertEquals("locked", (reply.value as Map<*, *>)["status"])
            }
            assertTrue(work.pending.isEmpty())
            MainActivity::class.java.getDeclaredMethod("shutdownLifecycleLockOwner").apply { isAccessible = true }.invoke(activity)
        }
    }
}
