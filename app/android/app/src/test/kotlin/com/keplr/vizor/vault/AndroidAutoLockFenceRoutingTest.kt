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
    @Test fun aForegroundRetryJoinsTheTaskWhoseNativeReceiptIsAwaitingMainDelivery() {
        WorkNativeBridge.__staticInitializer__()
        val activity = testMainActivityController().get()
        activity.setContentView(android.widget.FrameLayout(activity))
        ReflectionHelpers.setField(activity, "isForeground", true)
        val entered = java.util.concurrent.CountDownLatch(1)
        val release = java.util.concurrent.CountDownLatch(1)
        val completed = java.util.concurrent.CountDownLatch(1)
        val finishAfterPendingRead = java.util.concurrent.atomic.AtomicBoolean(false)
        val claims = java.util.concurrent.atomic.AtomicInteger()
        val driver = TestSessionDriver()
        activity.sessionSelection = SessionSelection(SessionTransitionDriver { command, now, ticket ->
            if (command == SessionCommand.LOCK_STEP) {
                entered.countDown()
                check(release.await(5, java.util.concurrent.TimeUnit.SECONDS))
                driver.call(command, now, ticket).also { completed.countDown() }
            } else {
                driver.call(command, now, ticket).also { response ->
                    if (command == SessionCommand.LOCK_CLAIM && response.status == 0) claims.incrementAndGet()
                    if (command == SessionCommand.STATE && finishAfterPendingRead.compareAndSet(true, false)) {
                        check(response.lockPending)
                        release.countDown()
                        check(completed.await(2, java.util.concurrent.TimeUnit.SECONDS))
                    }
                }
            }
        }, { 0L }, {}, { true })
        try {
            MainActivity::class.java.getDeclaredMethod("lockWalletForLifecycle")
                .apply { isAccessible = true }.invoke(activity)
            assertTrue(entered.await(2, java.util.concurrent.TimeUnit.SECONDS))
            val original = ReflectionHelpers.getField<SessionSelection.Lease>(activity, "sessionLockTask")
            finishAfterPendingRead.set(true)
            MainActivity::class.java.getDeclaredMethod("retryWalletLockOnForeground")
                .apply { isAccessible = true }.invoke(activity)
            assertEquals("The pending observation raced a completed native step into a second claim", 1, claims.get())
            assertEquals(original, ReflectionHelpers.getField<SessionSelection.Lease>(activity, "sessionLockTask"))
            awaitActivityLockWorker(activity)
            assertEquals(1, claims.get())
            assertFalse(activity.sessionSelection.isDraining())
        } finally {
            release.countDown()
            awaitActivityLockWorker(activity)
            MainActivity::class.java.getDeclaredMethod("shutdownLifecycleLockOwner")
                .apply { isAccessible = true }.invoke(activity)
        }
    }

    @Test fun aNewFenceDeliveredBeforeTheFinishedTasksCallbackStillGetsAnExecutor() {
        WorkNativeBridge.__staticInitializer__()
        val activity = testMainActivityController().get()
        activity.setContentView(android.widget.FrameLayout(activity))
        val claims = java.util.concurrent.atomic.AtomicInteger()
        val driver = TestSessionDriver()
        var newerFence = false
        activity.sessionSelection = SessionSelection(SessionTransitionDriver { command, now, ticket ->
            driver.call(command, now, ticket).let { response ->
                if (command == SessionCommand.LOCK_CLAIM && response.status == 0) claims.incrementAndGet()
                // Rust invalidates the completed receipt when a fresh fence begins.
                if (command == SessionCommand.LOCK_RECEIPT && newerFence && ticket == 1L)
                    response.copy(status = VaultStatusCode.VIEWING_STALE) else response
            }
        }, { 0L }, {}, { true })
        val lifecycle = MainActivity::class.java.getDeclaredMethod("lockWalletForLifecycle").apply { isAccessible = true }
        try {
            lifecycle.invoke(activity)
            // Rust settles on the worker while its main-thread callback stays queued.
            ReflectionHelpers.getField<java.util.concurrent.ExecutorService>(activity, "probeExecutor")
                .submit {}.get(2, java.util.concurrent.TimeUnit.SECONDS)
            assertFalse(activity.sessionSelection.isDraining())
            assertNotNull(ReflectionHelpers.getField<SessionSelection.Lease?>(activity, "sessionLockTask"))
            newerFence = true
            activity.sessionSelection.command(SessionCommand.LOCK_FENCE)
            lifecycle.invoke(activity)
            assertEquals("The finished task still owns delivery", 1, claims.get())
            repeat(2) { awaitActivityLockWorker(activity) }
            assertEquals("The new fence needs an executor without another foreground event", 2, claims.get())
            assertFalse(activity.sessionSelection.isDraining())
        } finally {
            MainActivity::class.java.getDeclaredMethod("shutdownLifecycleLockOwner")
                .apply { isAccessible = true }.invoke(activity)
        }
    }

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
            MainActivity::class.java.getDeclaredMethod("lockWalletForLifecycle")
                .apply { isAccessible = true }.invoke(activity)
            assertTrue(entered.await(2, java.util.concurrent.TimeUnit.SECONDS))
            assertNotSame("The first Rust step ran on the lifecycle thread",
                android.os.Looper.getMainLooper().thread, stepThread.get())
            assertEquals("The lifecycle call returned only after the step settled", 1L, release.count)
        } finally {
            release.countDown()
            awaitActivityLockWorker(activity)
            MainActivity::class.java.getDeclaredMethod("shutdownLifecycleLockOwner")
                .apply { isAccessible = true }.invoke(activity)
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
            check(method.name == "sessionTransition")
            driver.call(arguments!![0] as Int, arguments[1] as Long, arguments[2] as Long)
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
        controller.visible()
        (activity.lifecycle as androidx.lifecycle.LifecycleRegistry).currentState =
            androidx.lifecycle.Lifecycle.State.RESUMED
        val privacy = ReflectionHelpers.callInstanceMethod<AppPrivacyCover>(activity, "getAppPrivacyCover")
        val engine = ReflectionHelpers.getField<FlutterEngine>(activity, "credentialFlutterEngine")
        val events = mutableListOf<AppPrivacyTuple>()
        privacy.bind(engine, events::add)
        privacy.attach(engine) {}
        shadowOf(android.os.Looper.getMainLooper()).idle()
        val selection = activity.sessionSelection
        val driver = selection.driver as TestSessionDriver
        val queue = RoundScheduler()
        var expire = false
        val lock = testAutoLockOwner(queue, selection) { expire && it == AutoLockEvent.ACTIVE }
        lock.attach(activity) { ReflectionHelpers.callInstanceMethod<Void>(activity, "lockWalletForLifecycle") }
        ReflectionHelpers.setField(activity, "autoLockOwner", lock)
        fun foreground() = ReflectionHelpers.getField<Boolean>(activity, "isForeground")
        try {
            lock.start(activity)
            lock.stop(activity)
            expire = true
            lock.start(activity)
            expire = false
            // The return claims the fence at once. Hold its drain, then expire it.
            val expireStep = java.util.concurrent.CountDownLatch(1)
            driver.lockStep = { false }
            driver.pause = {
                check(expireStep.await(5, java.util.concurrent.TimeUnit.SECONDS))
                driver.clock = { 120_000L }
            }
            ReflectionHelpers.callInstanceMethod<Void>(activity, "resumeIfAdmitted")
            assertFalse(foreground())
            assertTrue(privacy.held)
            assertNotEquals("released", privacy.ready(engine, events.last()).fields()["status"])

            queue.drain()
            expireStep.countDown()
            awaitActivityLockWorker(activity)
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
            awaitActivityLockWorker(activity)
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
            privacy.destroy()
            ReflectionHelpers.callInstanceMethod<Void>(activity, "shutdownLifecycleLockOwner")
        }
    }

    @Test fun expiredAdmissionRefusesDisplayActionsEvenWithAStaleForegroundFlag() {
        val activity = routedActivity()
        val queue = RoundScheduler()
        val lock = testAutoLockOwner(queue, activity.sessionSelection) { it == AutoLockEvent.ADMISSION }
        lock.attach(activity) { fail("The Lock should still be queued") }
        lock.start(activity)
        ReflectionHelpers.setField(activity, "autoLockOwner", lock)
        try {
            val codec = StandardMethodCodec.INSTANCE
            val handler = WorkDartExecutor.messenger.handlers.getValue("com.keplr.vizor.vault/native")
            for (method in listOf("redisplaySharedSpendResponse", "sharedSpendResponseFrame",
                "finishSharedSpend", "startSigningScan", "beginQrPresentation")) {
                val args = mapOf("version" to 1, "id" to "ab".repeat(32), "operation" to "cd".repeat(32))
                var refusal: String? = null
                handler.onMessage(codec.encodeMethodCall(MethodCall(method, args)).apply { flip() }) { encoded ->
                    val packet = checkNotNull(encoded).duplicate().apply { flip() }
                    try { codec.decodeEnvelope(packet) }
                    catch (error: io.flutter.plugin.common.FlutterException) { refusal = error.code }
                }
                assertEquals(method, "vault_inactive", refusal)
            }
            assertEquals(1, queue.mains.size)
        } finally {
            MainActivity::class.java.getDeclaredMethod("shutdownLifecycleLockOwner")
                .apply { isAccessible = true }.invoke(activity)
        }
    }

    @Test fun aRefusedActivityLockDoesNotAcquireTheRunningLifecycleRequestsRetryPolicy() {
        val activity = routedActivity()
        val lifecycle = checkNotNull(activity.sessionSelection.begin())
        assertFalse(activity.sessionSelection.requiresExplicitLockRetry())
        val unregistered = AndroidVaultStorageGate.process.reserveOwner()
        try {
            val codec = StandardMethodCodec.INSTANCE
            val replies = mutableListOf<Any?>()
            WorkDartExecutor.messenger.handlers.getValue("com.keplr.vizor.vault/native").onMessage(
                codec.encodeMethodCall(MethodCall("lockVaultWallet", mapOf("version" to 1))).apply { flip() },
            ) { encoded ->
                val packet = checkNotNull(encoded).duplicate().apply { flip() }
                replies += try { codec.decodeEnvelope(packet) }
                    catch (error: io.flutter.plugin.common.FlutterException) { error.code }
            }
            assertEquals(listOf("vault_busy"), replies)
            assertTrue(activity.sessionSelection.isDraining())
            assertFalse("A Lock refused before admission must not take over a lifecycle request's retry policy",
                activity.sessionSelection.requiresExplicitLockRetry())
        } finally {
            unregistered.close()
            activity.sessionSelection.abandon(lifecycle)
            MainActivity::class.java.getDeclaredMethod("shutdownLifecycleLockOwner")
                .apply { isAccessible = true }.invoke(activity)
        }
    }
}
