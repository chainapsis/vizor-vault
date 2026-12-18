package com.keplr.vizor.vault

import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import java.lang.reflect.Proxy
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeUnit
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.util.ReflectionHelpers

/** Drives the installed MethodChannel route, including its outer custody guard. */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35], shadows = [WorkFlutterActivity::class,
    WorkFlutterEngine::class, WorkDartExecutor::class, WorkActivity::class,
    WorkNativeBridge::class, WorkLogObserver::class])
class MainActivityFaultedLockRoutingTest {
    private lateinit var activity: MainActivity
    private lateinit var driver: TestSessionDriver
    private lateinit var vault: AndroidVaultCoordinator
    private lateinit var executor: ExecutorService
    private var steps = 0

    @Before fun installRealRouteWithSessionBoundary() {
        WorkNativeBridge.__staticInitializer__()
        WorkDartExecutor.messenger = WorkMessenger()
        activity = testMainActivityController().get()
        driver = TestSessionDriver()
        driver.lockStep = { steps++; true }
        activity.sessionSelection = driver.selection()
        TestActivityPrivateWork(activity)
        val sessions = Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
            arrayOf(VaultNativeSessions::class.java)) { _, method, arguments ->
            check(method.name == "sessionTransition")
            driver.call(arguments!![0] as Int, arguments[1] as Long, arguments[2] as Long)
        } as VaultNativeSessions
        vault = AndroidVaultCoordinator({ error("No protected read") }, AndroidRustAdmission(),
            RoundScheduler(), sessions, { error("No new custody") }, {})
        ReflectionHelpers.setField(activity, "nativeVault\$delegate", lazyOf(vault))
        activity.setContentView(android.widget.FrameLayout(activity))
        ReflectionHelpers.setField(activity, "isForeground", true)
        shadowOf(activity.getSystemService(android.os.PowerManager::class.java)).setIsInteractive(true)
        shadowOf(activity.getSystemService(android.app.KeyguardManager::class.java)).setIsDeviceLocked(false)
        activity.configureFlutterEngine(uninitialized(FlutterEngine::class.java))
        executor = ReflectionHelpers.getField(activity, "probeExecutor")
        val fault = driver.call(SessionCommand.CLEANUP_FAILED, 0, 0)
        assertTrue(fault.faulted)
        assertTrue(vault.hasCleanupFault)
    }

    @After fun closeExecutor() {
        MainActivity::class.java.getDeclaredMethod("shutdownLifecycleLockOwner")
            .apply { isAccessible = true }.invoke(activity)
    }

    private fun lock(arguments: Any? = mapOf("version" to 1)): MutableList<Any?> {
        val codec = StandardMethodCodec.INSTANCE
        val replies = mutableListOf<Any?>()
        WorkDartExecutor.messenger.handlers.getValue("com.keplr.vizor.vault/native").onMessage(
            codec.encodeMethodCall(MethodCall("lockVaultWallet", arguments)).apply { flip() },
        ) { encoded ->
            val packet = checkNotNull(encoded).duplicate().apply { flip() }
            replies += try { codec.decodeEnvelope(packet) }
                catch (error: io.flutter.plugin.common.FlutterException) { error.code }
        }
        executor.submit {}.get(2, TimeUnit.SECONDS)
        shadowOf(Looper.getMainLooper()).idle()
        return replies
    }

    @Test fun faultedExplicitLockStillRunsTheExecutorAndReportsStorage() {
        assertEquals(listOf("vault_storage"), lock())
        assertEquals("The outer channel guard must not bypass cleanup", 1, steps)
        assertFalse(activity.sessionSelection.isDraining())
        assertTrue("Successful erasure does not repair a sticky fault", vault.hasCleanupFault)
    }

    @Test fun faultedLockStillRefusesAnUnregisteredResourceRoot() {
        val root = AndroidVaultStorageGate.process.reserveOwner()
        try {
            assertEquals(listOf("vault_storage"), lock())
            assertEquals(0, steps)
            assertSame(root, AndroidVaultStorageGate.process.currentOwner)
        } finally { root.close() }
    }

    @Test fun malformedFaultedLockCannotStartAnExecutor() {
        assertEquals(listOf("invalid_argument"), lock(mapOf("version" to 2)))
        assertEquals(0, steps)
        assertTrue(vault.hasCleanupFault)
    }

    @Test fun aBusyUserLockWithoutAPendingAttemptCannotSuppressTheNextAutoLock() {
        // Use a fresh scripted Rust owner; the installed real channel still
        // resolves this field through its session boundary.
        driver = TestSessionDriver().also { it.lockStep = { steps++; true } }
        activity.sessionSelection = driver.selection()
        assertFalse(vault.hasCleanupFault)
        val unregistered = AndroidVaultStorageGate.process.reserveOwner()
        try {
            assertEquals(listOf("vault_busy"), lock())
            assertEquals(0, steps)
            assertFalse(activity.sessionSelection.isDraining())
        } finally { unregistered.close() }
        exerciseProductionAutoLockDelivery(activity)
        assertEquals(1, steps)
        assertNull(activity.sessionSelection.refusal(Admit.START, AdmissionFact.FOREGROUND))
    }
}
