package com.keplr.vizor.vault

import android.widget.FrameLayout
import io.flutter.plugin.common.MethodChannel
import java.lang.reflect.Proxy
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.util.ReflectionHelpers

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class MainActivityPrivateWorkLockTest {
    private class Reply : MethodChannel.Result {
        val replies = mutableListOf<Any?>()
        override fun success(result: Any?) { replies += result }
        override fun error(code: String, message: String?, details: Any?) { replies += code }
        override fun notImplemented() = fail("Unexpected method")
    }

    private fun activity(): MainActivity {
        val activity = testMainActivityController().get()
        activity.setContentView(FrameLayout(activity))
        activity.privateWorkFactory = { TestPrivateWork() }
        val scheduler = RoundScheduler()
        val sessions = Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
            arrayOf(VaultNativeSessions::class.java)) { _, method, arguments ->
            if (method.name in sessionMethods) testSessionReply(arguments) else error("No native payload")
        } as VaultNativeSessions
        val vault = AndroidVaultCoordinator({ error("No protected read") }, AndroidRustAdmission(),
            scheduler, sessions, { error("No new root") }, {})
        ReflectionHelpers.setField(activity, "nativeVault\$delegate", lazyOf(vault))
        val addresses = idleAddressScans(scheduler)
        ReflectionHelpers.setField(activity, "addressScans\$delegate", lazyOf(addresses))
        ReflectionHelpers.setField(activity, "isForeground", true)
        return activity
    }

    @Test fun theLockFactsNameEachOwnerRustMayNotJoin() {
        val activity = activity()
        val gate = AndroidVaultStorageGate.process
        fun facts() = activity.lifecycleHost.lifecycleFacts() and AdmissionFact.UNCOVERED.inv()
        assertEquals(AdmissionFact.FOREGROUND, facts())

        val observation = gate.acquireObservation()
        assertEquals(AdmissionFact.FOREGROUND or AdmissionFact.EXCLUSIVE, facts())
        observation.close()

        val unregistered = gate.reserveOwner()
        assertEquals(0, facts() and AdmissionFact.ROOT_REGISTERED)
        assertNotEquals(0, facts() and AdmissionFact.ROOT)
        unregistered.close()

        val kind = MainActivity::class.java.declaredClasses.single { it.simpleName == "ScopeKind" }
        val scope = MainActivity::class.java.getDeclaredMethod("reserveScope", kind, String::class.java,
            Admit::class.java, Boolean::class.javaPrimitiveType).apply { isAccessible = true }
            .invoke(activity, kind.enumConstants.single { it.toString() == "WALLET" }, "ab".repeat(32), Admit.START, false)
        assertEquals(AdmissionFact.FOREGROUND or AdmissionFact.ROOT or AdmissionFact.ROOT_REGISTERED or
            AdmissionFact.CAMERA_RETAINED, facts())
        MainActivity::class.java.getDeclaredMethod("finishScope", scope.javaClass,
            Boolean::class.javaPrimitiveType, kotlin.jvm.functions.Function0::class.java)
            .apply { isAccessible = true }.invoke(activity, scope, true, {})
        assertEquals(AdmissionFact.FOREGROUND, facts())
    }

    @Test fun backgroundHiddenCloseDrainNotifiesCoordinatorCleanupWaiters() {
        val activity = testMainActivityController().get()
        activity.setContentView(FrameLayout(activity))
        activity.privateWorkFactory = { TestPrivateWork() }
        val scheduler = RoundScheduler()
        var closePending = false
        val sessions = Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
            arrayOf(VaultNativeSessions::class.java)) { _, method, arguments ->
            check(method.name == "sessionTransition")
            val command = (arguments!![0] as Number).toInt()
            val ticket = (arguments[1] as Number).toLong()
            SessionTransitionResult(0, if (closePending) SessionCommand.CLOSE_PENDING else 0,
                0, 1, 1, 1).takeIf { command == SessionCommand.STATE }
                ?: SessionTransitionResult(0, 0, ticket, 1, 1, 1)
        } as VaultNativeSessions
        val coordinator = AndroidVaultCoordinator(
            { error("No protected read") }, AndroidRustAdmission(), scheduler, sessions,
            { error("No new root") }, {})
        ReflectionHelpers.setField(activity, "nativeVault\$delegate", lazyOf(coordinator))
        ReflectionHelpers.setField(activity, "isForeground", true)
        var lifecycle: AndroidLifecycleDriver? = null
        lifecycle = AndroidLifecycleDriver({ true }, scheduler) { event, _, _, _ ->
            when (event) {
                LifecycleEvent.BACKGROUND -> {
                    closePending = true
                    LifecycleResult(effects = LifecycleEffect.STOP, flags = LifecycleFlag.DRAIN, wakeMs = 1)
                }
                LifecycleEvent.DRAIN -> {
                    closePending = false
                    LifecycleResult(wakeMs = 1)
                }
                else -> LifecycleResult()
            }
        }.also { driver ->
            activity.lifecycleDriver = driver
            driver.attach(activity.lifecycleHost)
            driver.start(activity.lifecycleHost)
        }
        val answers = mutableListOf<Result<Unit>>()
        lifecycle!!.stop(activity.lifecycleHost)
        coordinator.cancel { answers += it }
        assertTrue(answers.isEmpty())
        assertTrue(coordinator.isBusy)
        scheduler.drain()
        assertEquals(1, answers.size)
        assertTrue(answers.single().isSuccess)
        assertFalse(coordinator.isBusy)
    }

    @Test fun eachLockAnswerKeepsItsChannelReply() {
        val activity = activity()
        val expected = mapOf(LifecycleReply.LOCKED to mapOf("version" to 1, "status" to "locked"),
            LifecycleReply.BUSY to "vault_busy", LifecycleReply.STORAGE to "vault_storage",
            LifecycleReply.INTERRUPTED to "vault_inactive")
        for ((answer, reply) in expected) {
            activity.lifecycleDriver = AndroidLifecycleDriver({ true }, RoundScheduler()) { event, _, _, arg ->
                assertEquals(LifecycleEvent.USER_LOCK, event); assertEquals(1L, arg)
                LifecycleResult(reply = answer)
            }
            val result = Reply()
            (activity.lifecycleHost as AndroidWalletSession).lockWallet(result, publicFramePainted = true)
            assertEquals(listOf(reply), result.replies)
        }
    }
}
