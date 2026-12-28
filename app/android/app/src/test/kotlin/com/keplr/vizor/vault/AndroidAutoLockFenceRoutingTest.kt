package com.keplr.vizor.vault

import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import java.lang.reflect.Proxy
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.util.ReflectionHelpers

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35], shadows = [WorkFlutterActivity::class,
    WorkFlutterEngine::class, WorkDartExecutor::class, WorkActivity::class,
    WorkNativeBridge::class, WorkLogObserver::class])
class AndroidAutoLockFenceRoutingTest {
    @Test fun theFirstLifecycleRustStepRunsOffTheMainThread() {
        WorkNativeBridge.__staticInitializer__()
        val activity = testMainActivityController().get()
        activity.setContentView(android.widget.FrameLayout(activity))
        val entered = java.util.concurrent.CountDownLatch(1)
        val release = java.util.concurrent.CountDownLatch(1)
        val stepThread = java.util.concurrent.atomic.AtomicReference<Thread>()
        val driver = TestSessionDriver().apply {
            lockStep = {
                stepThread.set(Thread.currentThread())
                entered.countDown()
                check(release.await(5, java.util.concurrent.TimeUnit.SECONDS))
                true
            }
        }
        activity.sessionSelection = driver.selection()
        try {
            activity.lifecycleDriver.lockImmediately()
            assertTrue(entered.await(2, java.util.concurrent.TimeUnit.SECONDS))
            assertNotSame("The first Rust step ran on the lifecycle thread",
                android.os.Looper.getMainLooper().thread, stepThread.get())
            assertEquals("The lifecycle call returned only after the step settled", 1L, release.count)
        } finally {
            release.countDown()
            settleLock()
        }
    }

    private fun routedActivity(controller: org.robolectric.android.controller.ActivityController<MainActivity> =
        testMainActivityController()): MainActivity {
        WorkNativeBridge.__staticInitializer__()
        WorkDartExecutor.messenger = WorkMessenger()
        val activity = controller.get()
        val driver = TestSessionDriver()
        activity.sessionSelection = driver.selection()
        TestActivityPrivateWork(activity)
        val sessions = Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
            arrayOf(VaultNativeSessions::class.java)) { _, method, arguments ->
            check(method.name in sessionMethods)
            driver.reply(arguments)
        } as VaultNativeSessions
        val vault = AndroidVaultCoordinator({ error("No protected read") }, AndroidRustAdmission(),
            RoundScheduler(), sessions, { error("No new custody") }, {})
        ReflectionHelpers.setField(activity, "nativeVault\$delegate", lazyOf(vault))
        activity.setContentView(android.widget.FrameLayout(activity))
        ReflectionHelpers.setField(activity, "isForeground", true)
        shadowOf(activity.getSystemService(android.os.PowerManager::class.java)).setIsInteractive(true)
        shadowOf(activity.getSystemService(android.app.KeyguardManager::class.java)).setIsDeviceLocked(false)
        activity.configureFlutterEngine(uninitialized(FlutterEngine::class.java))
        return activity
    }

    @Test fun explicitRetryAfterExpiredReturnResumesOnlyWithTheCurrentReceiptAndFrame() {
        val controller = testMainActivityController()
        val activity = routedActivity(controller)
        controller.visible().windowFocusChanged(true)
        (activity.lifecycle as androidx.lifecycle.LifecycleRegistry).currentState =
            androidx.lifecycle.Lifecycle.State.RESUMED
        val privacy = ReflectionHelpers.callInstanceMethod<AppPrivacyCover>(activity, "getAppPrivacyCover")
        val engine = ReflectionHelpers.getField<FlutterEngine>(activity, "credentialFlutterEngine")
        val events = mutableListOf<AppPrivacyTuple>()
        privacy.bind(engine, events::add)
        // This return starts from a known wallet. Supply the inventory before
        // attach can start an asynchronous read against the empty JVM host.
        privacy.observeInventory(PrivacyInventory.OCCUPIED)
        privacy.attach(engine) {}
        shadowOf(android.os.Looper.getMainLooper()).idle()
        assertEquals(AppPrivacyState.LOCKED, events.last().state)
        val selection = activity.sessionSelection
        val driver = selection.driver as TestSessionDriver
        val lock = activity.lifecycleDriver
        val host = activity.lifecycleHost
        val release = java.util.concurrent.CountDownLatch(1)
        fun foreground() = ReflectionHelpers.getField<Boolean>(activity, "isForeground")
        try {
            lock.start(host)
            lock.stop(host)
            // The return finds the grace over. Hold its drain, then fail it.
            driver.expires = { it == LifecycleEvent.ACTIVE }
            driver.lockStep = { check(release.await(5, java.util.concurrent.TimeUnit.SECONDS)); null }
            lock.start(host)
            driver.expires = { false }
            ReflectionHelpers.callInstanceMethod<Void>(activity, "resumeIfAdmitted")
            assertFalse(foreground())
            assertTrue(privacy.held)
            assertNotEquals("released", privacy.ready(engine, events.last()).fields()["status"])

            release.countDown()
            settleLock()
            assertTrue(selection.state().flags and SessionCommand.LOCK_FAILURE != 0)
            assertFalse(foreground())
            assertFalse(lock.checkBeforeAdmission())
            val guidance = events.last()
            assertEquals(AppPrivacyState.LOCK_UNCONFIRMED, guidance.state)
            assertEquals("released", privacy.ready(engine, guidance).fields()["status"])
            assertFalse(foreground())

            driver.lockStep = { true }
            val codec = StandardMethodCodec.INSTANCE
            var reply: Any? = null
            WorkDartExecutor.messenger.handlers.getValue("com.keplr.vizor.vault/native").onMessage(
                codec.encodeMethodCall(MethodCall("lockVaultWallet", mapOf("version" to 1))).apply { flip() },
            ) { encoded -> reply = codec.decodeEnvelope(checkNotNull(encoded).duplicate().apply { flip() }) }
            assertFalse(foreground())
            assertTrue(privacy.held)
            settleLock()
            assertEquals(mapOf("version" to 1, "status" to "locked"), reply)
            assertFalse(selection.isDraining())
            assertTrue(foreground())
            assertTrue(lock.checkBeforeAdmission())
            assertTrue(privacy.held)
            assertNotEquals("released", privacy.ready(engine, guidance).fields()["status"])
            assertEquals(AppPrivacyState.LOCKED, events.last().state)
            assertEquals("released", privacy.ready(engine, events.last()).fields()["status"])
            assertFalse(privacy.held)
        } finally {
            release.countDown()
            privacy.destroy()
        }
    }

    private fun send(method: String, args: Any?): MutableList<Any?> {
        val codec = StandardMethodCodec.INSTANCE
        val replies = mutableListOf<Any?>()
        WorkDartExecutor.messenger.handlers.getValue("com.keplr.vizor.vault/native").onMessage(
            codec.encodeMethodCall(MethodCall(method, args)).apply { flip() },
        ) { encoded ->
            val packet = checkNotNull(encoded).duplicate().apply { flip() }
            replies += try { codec.decodeEnvelope(packet) }
                catch (error: io.flutter.plugin.common.FlutterException) { error.code }
        }
        return replies
    }

    @Test fun expiredAdmissionRefusesDisplayActionsEvenWithAStaleForegroundFlag() {
        val activity = routedActivity()
        val driver = activity.sessionSelection.driver as TestSessionDriver
        activity.lifecycleDriver.start(activity.lifecycleHost)
        driver.expires = { it == LifecycleEvent.ADMISSION }
        for (method in listOf("redisplaySharedSpendResponse", "sharedSpendResponseFrame",
            "finishSharedSpend", "startSigningScan", "beginQrPresentation")) {
            ReflectionHelpers.setField(activity, "isForeground", true)
            val args = mapOf("version" to 1, "id" to "ab".repeat(32), "operation" to "cd".repeat(32))
            assertEquals(method, listOf("vault_inactive"), send(method, args))
        }
        settleLock()
    }

    @Test fun aLockRefusedForAnUnregisteredRootStartsNothing() {
        val activity = routedActivity()
        val unregistered = AndroidVaultStorageGate.process.reserveOwner()
        try {
            assertEquals(listOf("vault_busy"), send("lockVaultWallet", mapOf("version" to 1)))
            assertFalse(activity.sessionSelection.isDraining())
        } finally { unregistered.close() }
    }
}
