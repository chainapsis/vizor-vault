package com.keplr.vizor.vault

import android.content.ComponentName
import android.content.Intent
import android.net.Uri
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.loader.FlutterLoader
import org.junit.After
import org.junit.Before
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.util.ReflectionHelpers
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class MainActivityLaunchTest {
    private fun launchController(intent: Intent? = null): org.robolectric.android.controller.ActivityController<MainActivity> {
        val controller = testMainActivityController(intent)
        val sessions = java.lang.reflect.Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
            arrayOf(VaultNativeSessions::class.java)) { _, method, arguments ->
            check(method.name == "sessionTransition")
            testSessionReply(arguments)
        } as VaultNativeSessions
        val coordinator = AndroidVaultCoordinator({ error("No protected storage") }, AndroidRustAdmission(),
            SystemVaultScheduler(), sessions, { error("No custody owner") }, {})
        ReflectionHelpers.setField(controller.get(), "nativeVault\$delegate", lazyOf(coordinator))
        val scans = ReflectionHelpers.getField<Lazy<AndroidVaultAddressScan>>(
            controller.get(), "addressScans\$delegate").value
        ReflectionHelpers.setField(scans, "work", object : PrivateWork {
            override val faulted = false
            override fun begin(): Long? = error("No native scan work")
            override fun phase(ticket: Long, phase: PrivateWorkPhase): Boolean = error("No native scan work")
            override fun retirement(ticket: Long): PrivateWorkRetirement = error("No native scan work")
            override fun end(ticket: Long) { error("No native scan work") }
            override fun fault() { error("No native scan work") }
        })
        return controller
    }

    @Before fun installManifestLoader() {
        val loader = object : FlutterLoader() {
            override fun findAppBundlePath(): String = "manifest_selected_assets"
        }
        FlutterInjector.reset()
        FlutterInjector.setInstance(FlutterInjector.Builder().setFlutterLoader(loader).build())
    }
    @After fun resetInjector() { FlutterInjector.reset() }
    @Test fun externalExtrasCannotSelectTheEngineEntrypointRouteOrWindow() {
        val intent = Intent(Intent.ACTION_RUN, Uri.parse("file:///untrusted/assets"))
            .putExtra("cached_engine_id", "missing-engine")
            .putExtra("cached_engine_group_id", "foreign-group")
            .putExtra("background_mode", "not-an-enum")
            .putExtra("dart_entrypoint", "foreignEntrypoint")
            .putExtra("dart_entrypoint_args", 42)
            .putExtra("route", "/external-route")
            .putExtra("destroy_engine_with_activity", false)
            .putExtra("enable_state_restoration", false)
            .putExtra("trace-startup", true)
        val activity = launchController(intent).get()
        assertNull(activity.getCachedEngineId())
        assertNull(activity.getCachedEngineGroupId())
        assertEquals("main", activity.getDartEntrypointFunctionName())
        assertNull(activity.getDartEntrypointLibraryUri())
        assertNull(activity.getDartEntrypointArgs())
        assertEquals("manifest_selected_assets", activity.getAppBundlePath())
        assertEquals("/", activity.getInitialRoute())
        assertEquals("opaque", activity.getBackgroundMode().name)
        assertTrue(activity.getFlutterEngineFlags().isEmpty())
        assertFalse(activity.shouldHandleDeeplinking())
        assertTrue(activity.shouldDestroyEngineWithHost())
        assertTrue(activity.shouldRestoreAndSaveState())
    }

    @Test fun forwardedLauncherIntentHasNoExternalUriExtrasOrForeignFlags() {
        val component = ComponentName("com.keplr.vizor.vault", MainActivity::class.java.name)
        val forwarded = vaultLauncherIntent(component)
        assertEquals(component, forwarded.component)
        assertEquals(Intent.ACTION_MAIN, forwarded.action)
        assertEquals(setOf(Intent.CATEGORY_LAUNCHER), forwarded.categories)
        assertNull(forwarded.data)
        assertNull(forwarded.extras)
        assertNull(forwarded.clipData)
        assertEquals(0, forwarded.flags)
    }
    @Test fun configurationNoticeIsRepeatedUntilExactAckThenAbsentFromRetention() {
        val activity = launchController().get()
        val empty = AndroidVaultInventory(VaultInventoryState.EMPTY)
        assertNull(activity.onRetainNonConfigurationInstance())
        ReflectionHelpers.setField(activity, "pendingSetupInterruption", RecoverySetupInterruption.INTERRUPTED)
        assertSame(RecoverySetupInterruption.INTERRUPTED, activity.onRetainNonConfigurationInstance())
        repeat(2) {
            assertEquals("vault_recovery_interrupted", activity.inventoryWithSetupInterruption(empty)["setupInterruption"])
        }
        val ack = mapOf("version" to 1, "code" to "vault_recovery_interrupted")
        for (invalid in listOf(null, emptyMap<String, Any>(), ack + ("version" to 1.0),
            ack + ("version" to 2), ack + ("code" to "vault_native"), ack + ("extra" to true))) {
            assertNull(activity.acknowledgeSetupInterruption(invalid))
            assertSame(RecoverySetupInterruption.INTERRUPTED, activity.onRetainNonConfigurationInstance())
        }
        assertEquals(mapOf("version" to 1, "status" to "acknowledged"), activity.acknowledgeSetupInterruption(ack))
        assertNull(activity.onRetainNonConfigurationInstance())
        assertFalse(activity.inventoryWithSetupInterruption(empty).containsKey("setupInterruption"))
        assertEquals(mapOf("version" to 1, "status" to "absent"), activity.acknowledgeSetupInterruption(ack))
        assertNull(launchController().get().onRetainNonConfigurationInstance())
    }

    @Test fun nonemptyInventoryDiscardsTheOldSetupNotice() {
        val activity = launchController().get()
        for (state in VaultInventoryState.entries.filter { it != VaultInventoryState.EMPTY }) {
            ReflectionHelpers.setField(activity, "pendingSetupInterruption", RecoverySetupInterruption.INTERRUPTED)
            assertFalse(activity.inventoryWithSetupInterruption(AndroidVaultInventory(state)).containsKey("setupInterruption"))
            assertNull(activity.onRetainNonConfigurationInstance())
        }
    }

    @Test fun passiveOccupiedInventoryRemainsALockedVersionOneObservation() {
        val activity = launchController().get()
        val locked = AndroidVaultInventory(
            VaultInventoryState.LOCKED,
            AndroidVaultProfile.STRONGBOX,
            recoveryEligible = true,
        )
        assertEquals(locked.wire(), activity.inventoryWithSetupInterruption(locked))
    }

    @Test fun projectionRetirementIsValueFreeAndUsesTheRustRevision() {
        val fields = SessionSnapshot(4, 0, 0, 7, 0uL, 0, 1).fields()
        assertEquals("7", fields["revision"])
        assertEquals("locking", fields["selection"])
        assertEquals(true, fields["lockFailed"])
        assertFalse(fields.containsKey("epoch"))
    }

    @Test fun explicitLockSettlesWithoutRetirementEventWhileLifecycleStillPublishesOne() {
        val activity = launchController().get()
        activity.setContentView(android.widget.FrameLayout(activity))
        ReflectionHelpers.setField(activity, "isForeground", true)
        val events = mutableListOf<String>()
        val messenger = object : io.flutter.plugin.common.BinaryMessenger {
            override fun send(channel: String, message: java.nio.ByteBuffer?) = send(channel, message, null)
            override fun send(channel: String, message: java.nio.ByteBuffer?, callback: io.flutter.plugin.common.BinaryMessenger.BinaryReply?) {
                val source = checkNotNull(message).duplicate().apply { flip() }
                events += io.flutter.plugin.common.StandardMethodCodec.INSTANCE.decodeMethodCall(source).method
            }
            override fun setMessageHandler(channel: String, handler: io.flutter.plugin.common.BinaryMessenger.BinaryMessageHandler?) = Unit
        }
        var revision = 0L
        activity.sessionPresentationDriver = object : SessionPresentationDriver {
            override fun snapshot(nativeFault: Boolean) = SessionSnapshot(
                if (TestSessionEnvironment.process.isDraining()) 4 else 1, 0,
                if (nativeFault) 1 else 0, ++revision, 0uL, 0, 0)
            override fun check(stage: Int, metadata: ByteArray): SessionContextCheck? = error("No data call")
        }
        val endpoint = object : CredentialOperationEndpoint {
            override fun receive(command: CredentialOperationCommand, completed: (CredentialOperationReply) -> Unit) = error("No secret call")
            override fun engineDetached() = Unit
            override fun transportFailed() = fail("Unexpected session delivery failure")
        }
        val transport = CredentialOperationChannel(messenger, endpoint, publishSessionState = { true }, sessionDeliveryFailed = {})
        ReflectionHelpers.setField(activity, "credentialOperationChannel", transport)

        activity.lifecycleWalletLock = { true }
        val values = mutableListOf<Any?>()
        val reply = object : io.flutter.plugin.common.MethodChannel.Result {
            override fun success(result: Any?) { values += result }
            override fun error(code: String, message: String?, details: Any?) = fail(code)
            override fun notImplemented() = fail("Expected Lock")
        }
        val executor = ReflectionHelpers.getField<java.util.concurrent.ExecutorService>(activity, "probeExecutor")
        try {
            MainActivity::class.java.getDeclaredMethod("lockWalletExplicitly", io.flutter.plugin.common.MethodChannel.Result::class.java, Boolean::class.javaPrimitiveType)
                .apply { isAccessible = true }.invoke(activity, reply, false)
            executor.submit {}.get(1, java.util.concurrent.TimeUnit.SECONDS)
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            assertEquals(listOf(mapOf("version" to 1, "status" to "locked")), values)
            assertTrue(events.isEmpty())
            assertFalse(TestSessionEnvironment.process.isDraining())
            exerciseProductionAutoLockDelivery(activity)
            assertEquals(listOf("sessionState"), events)
            assertTrue(privacyCover(activity).held)
        } finally {
            MainActivity::class.java.getDeclaredMethod("shutdownLifecycleLockOwner").apply { isAccessible = true }.invoke(activity)
        }
    }

    @Test fun aSupersededSuccessfulLockReceiptReturnsInactivity() {
        val activity = launchController().get()
        activity.setContentView(android.widget.FrameLayout(activity))
        activity.sessionSelection = SessionSelection(SessionTransitionDriver { command, _, ticket ->
            when (command) {
                SessionCommand.LOCK_CLAIM -> SessionTransitionResult(0, 1, ticket = 37)
                SessionCommand.LOCK_STEP -> SessionTransitionResult(0, 0, ticket = ticket)
                SessionCommand.LOCK_RECEIPT -> SessionTransitionResult(15, 0, ticket = ticket)
                else -> SessionTransitionResult(0, 0)
            }
        }, { 0 }, {}, { true })
        var error: String? = null
        val reply = object : io.flutter.plugin.common.MethodChannel.Result {
            override fun success(result: Any?) = fail("A superseded receipt cannot publish Lock")
            override fun error(code: String, message: String?, details: Any?) { error = code }
            override fun notImplemented() = fail("Expected Lock")
        }
        val executor = ReflectionHelpers.getField<java.util.concurrent.ExecutorService>(activity, "probeExecutor")
        try {
            MainActivity::class.java.getDeclaredMethod("lockWalletExplicitly",
                io.flutter.plugin.common.MethodChannel.Result::class.java, Boolean::class.javaPrimitiveType)
                .apply { isAccessible = true }.invoke(activity, reply, false)
            executor.submit {}.get(1, java.util.concurrent.TimeUnit.SECONDS)
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            assertEquals("vault_inactive", error)
        } finally {
            MainActivity::class.java.getDeclaredMethod("shutdownLifecycleLockOwner")
                .apply { isAccessible = true }.invoke(activity)
        }
    }

    @Test fun destroyedActivityAbandonsQueuedLockAndRecreatedForegroundRetriesBeforeOpening() {
        assertFalse(TestSessionEnvironment.process.isDraining())
        val first = launchController().get()
        first.setContentView(android.widget.FrameLayout(first))
        first.lifecycleWalletLock = {
            assertNotNull(
                privacyCover(first),
            )
            false
        }
        val executor = ReflectionHelpers.getField<java.util.concurrent.ExecutorService>(first, "probeExecutor")
        val blockerEntered = java.util.concurrent.CountDownLatch(1)
        val releaseBlocker = java.util.concurrent.CountDownLatch(1)
        executor.execute {
            blockerEntered.countDown()
            try {
                releaseBlocker.await()
            } catch (_: InterruptedException) {
                // shutdownNow owns this synthetic Activity's blocker.
            }
        }
        assertTrue(blockerEntered.await(1, java.util.concurrent.TimeUnit.SECONDS))

        val lock = MainActivity::class.java.getDeclaredMethod("lockWalletForLifecycle")
            .apply { isAccessible = true }
        val retry = MainActivity::class.java.getDeclaredMethod("retryWalletLockOnForeground")
            .apply { isAccessible = true }
        val shutdown = MainActivity::class.java.getDeclaredMethod("shutdownLifecycleLockOwner")
            .apply { isAccessible = true }
        try {
            lock.invoke(first)
            assertTrue(TestSessionEnvironment.process.isDraining())
            assertNotNull(privacyCover(first))

            shutdown.invoke(first)
            releaseBlocker.countDown()
            assertTrue(TestSessionEnvironment.process.isDraining())

            val recreated = launchController().get()
            recreated.setContentView(android.widget.FrameLayout(recreated))
            recreated.lifecycleWalletLock = { true }
            try {
                retry.invoke(recreated)
                awaitActivityLockWorker(recreated)
                assertFalse(TestSessionEnvironment.process.isDraining())
                assertNotNull(
                    privacyCover(recreated),
                )
            } finally {
                shutdown.invoke(recreated)
            }
        } finally {
            releaseBlocker.countDown()
            if (!executor.isShutdown) shutdown.invoke(first)
        }
    }

    @Test fun abandonedRunningWorkerCannotLockTheSuccessorSelection() {
        assertFalse(TestSessionEnvironment.process.isDraining())
        val old = launchController().get()
        old.setContentView(android.widget.FrameLayout(old))
        val executor = ReflectionHelpers.getField<java.util.concurrent.ExecutorService>(old, "probeExecutor")
        val paused = java.util.concurrent.CountDownLatch(1)
        val release = java.util.concurrent.CountDownLatch(1)
        val calls = java.util.concurrent.atomic.AtomicInteger()
        val successorSelected = java.util.concurrent.atomic.AtomicBoolean(false)
        old.lifecycleWalletLock = {
            if (calls.incrementAndGet() == 1) false else {
                successorSelected.set(false)
                true
            }
        }
        old.lifecycleWalletLockPause = {
            paused.countDown()
            // Model interruption just after a native worker's pause returns.
            // Interrupting sleep is not an ownership fence for the next call.
            while (release.count > 0) {
                try { release.await() } catch (_: InterruptedException) { }
            }
        }
        val lock = MainActivity::class.java.getDeclaredMethod("lockWalletForLifecycle")
            .apply { isAccessible = true }
        val shutdown = MainActivity::class.java.getDeclaredMethod("shutdownLifecycleLockOwner")
            .apply { isAccessible = true }
        val retry = MainActivity::class.java.getDeclaredMethod("retryWalletLockOnForeground")
            .apply { isAccessible = true }
        val next = launchController().get()
        next.setContentView(android.widget.FrameLayout(next))
        next.lifecycleWalletLock = { true }
        try {
            lock.invoke(old)
            assertTrue(paused.await(2, java.util.concurrent.TimeUnit.SECONDS))
            ReflectionHelpers.setField(old, "isForeground", true)
            retry.invoke(old)
            shutdown.invoke(old)
            retry.invoke(next)
            awaitActivityLockWorker(next)
            assertFalse(TestSessionEnvironment.process.isDraining())
            successorSelected.set(true)
            release.countDown()
            assertTrue(executor.awaitTermination(2, java.util.concurrent.TimeUnit.SECONDS))
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            assertEquals("A retired worker must not issue another native Lock", 1, calls.get())
            assertTrue(successorSelected.get())
        } finally {
            release.countDown()
            if (!executor.isShutdown) shutdown.invoke(old)
            shutdown.invoke(next)
            TestSessionEnvironment.process.begin()?.let {
                TestSessionEnvironment.process.complete(it, true)
            }
        }
    }

    @Test @Config(shadows = [LockTestDictionaryBridge::class])
    fun persistentLifecycleLockFailurePublishesOnlyAGlobalFactAndPrivacyReadinessCannotClearTheFault() {
        assertFalse(TestSessionEnvironment.process.isDraining())
        val activity = launchController().get()
        activity.setContentView(android.widget.FrameLayout(activity))
        val coordinator = AndroidVaultCoordinator({ error("Guidance cannot access protected storage") },
            AndroidRustAdmission(), RoundScheduler(),
            java.lang.reflect.Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, method, arguments ->
                if (method.name == "sessionTransition") testSessionReply(arguments) else error("Guidance cannot open a native session")
            } as VaultNativeSessions, { error("Guidance cannot acquire a custody owner") }, {},
            nativeAccess = SyntheticVaultNative())
        ReflectionHelpers.setField(activity, "nativeVault\$delegate", lazyOf(coordinator))
        activity.lifecycleWalletLock = { false }
        // This case owns the background failure; foreground retry is exercised below.
        ReflectionHelpers.setField(activity, "isForeground", false)
        val clockReads = java.util.concurrent.atomic.AtomicInteger()
        activity.lifecycleWalletLockNow = {
            if (clockReads.getAndIncrement() == 0) 0L else 120_000L
        }
        activity.lifecycleWalletLockPause = {}
        val executor = ReflectionHelpers.getField<java.util.concurrent.ExecutorService>(activity, "probeExecutor")
        val lock = MainActivity::class.java.getDeclaredMethod("lockWalletForLifecycle")
            .apply { isAccessible = true }
        val retry = MainActivity::class.java.getDeclaredMethod("retryWalletLockOnForeground")
            .apply { isAccessible = true }
        val shutdown = MainActivity::class.java.getDeclaredMethod("shutdownLifecycleLockOwner")
            .apply { isAccessible = true }
        val privacy = privacyCover(activity)
        val events = mutableListOf<AppPrivacyTuple>()
        val engine = Any()
        privacy.bind(engine, events::add)
        privacy.attach(engine) {}
        org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
        clockReads.set(0)
        try {
            val initialEvents = events.size
            lock.invoke(activity)
            executor.submit {}.get(1, java.util.concurrent.TimeUnit.SECONDS)
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()

            assertTrue(TestSessionEnvironment.process.isDraining())
            assertTrue(privacy.held)
            assertTrue("Retirement and its unchanged failure must both publish guidance", events.size >= initialEvents + 2)
            privacy.ready(engine, events.last())
            assertTrue("Pixel readiness cannot release native lock admission", TestSessionEnvironment.process.isDraining())
            activity.lifecycleWalletLock = { true }
            ReflectionHelpers.setField(activity, "isForeground", true)
            retry.invoke(activity)
            awaitActivityLockWorker(activity)
            assertFalse(TestSessionEnvironment.process.isDraining())
            assertEquals(AppPrivacyState.LOCKED, events.last().state)
        } finally {
            shutdown.invoke(activity)
            val cleanup = checkNotNull(TestSessionEnvironment.process.begin())
            TestSessionEnvironment.process.complete(cleanup, true)
        }
    }

    @Test fun foregroundReturnDuringAnInFlightLockRetriesAfterItsExpiry() {
        checkQueuedForegroundLockRetry(secondExpires = false)
    }

    @Test fun queuedForegroundRetryDoesNotLoopWhenTheSecondAttemptExpires() {
        checkQueuedForegroundLockRetry(secondExpires = true)
    }

    @Test fun inactivityDiscardsAQueuedForegroundLockRequestUntilTheNextReturn() {
        checkQueuedForegroundLockRetry(secondExpires = false, inactiveBeforeExpiry = true)
    }

    @Test fun expiredUserLockNeedsAnotherUserRequestAcrossForegroundReturns() {
        checkQueuedForegroundLockRetry(secondExpires = false, explicit = true)
    }

    @Test fun userLockOverridesAnAlreadyQueuedLifecycleRetry() {
        checkQueuedForegroundLockRetry(secondExpires = false, userOverridesLifecycle = true)
    }

    @Test fun recreatedActivityCannotAutomaticallyRetryAnExpiredUserLock() {
        checkQueuedForegroundLockRetry(secondExpires = false, explicit = true, recreateBeforeRetry = true)
    }

    @Test fun concurrentUserCompletionCannotOrphanTheNextLifecycleFence() {
        checkCompletionBetweenLifecycleStateAndFence(staleReceipt = false)
    }

    @Test fun staleUserReceiptCannotOrphanTheNextLifecycleFence() {
        checkCompletionBetweenLifecycleStateAndFence(staleReceipt = true)
    }

    private fun checkCompletionBetweenLifecycleStateAndFence(staleReceipt: Boolean) {
        val activity = launchController().get()
        activity.setContentView(android.widget.FrameLayout(activity))
        ReflectionHelpers.setField(activity, "isForeground", true)
        val scripted = activity.sessionSelection.driver as TestSessionDriver
        val stepEntered = java.util.concurrent.CountDownLatch(1)
        val releaseStep = java.util.concurrent.CountDownLatch(1)
        val stepCompleted = java.util.concurrent.CountDownLatch(1)
        val oldStateRead = java.util.concurrent.CountDownLatch(1)
        val fenceStarted = java.util.concurrent.CountDownLatch(1)
        val firstStep = java.util.concurrent.atomic.AtomicBoolean(true)
        val freshFence = java.util.concurrent.atomic.AtomicBoolean(false)
        val firstTicket = java.util.concurrent.atomic.AtomicLong()
        val claims = java.util.concurrent.atomic.AtomicInteger()
        val order = java.util.Collections.synchronizedList(mutableListOf<String>())
        activity.sessionSelection = SessionSelection(SessionTransitionDriver { command, now, ticket ->
            if (command == SessionCommand.LOCK_STEP && firstStep.compareAndSet(true, false)) {
                stepEntered.countDown()
                check(releaseStep.await(2, java.util.concurrent.TimeUnit.SECONDS))
                scripted.call(command, now, ticket).also {
                    order += "completed:${it.flags}"
                    stepCompleted.countDown()
                }
            } else if (command == SessionCommand.LOCK_RECEIPT && staleReceipt && freshFence.get() && ticket == firstTicket.get()) {
                scripted.call(command, now, ticket).copy(status = 15)
            } else {
                scripted.call(command, now, ticket).also { result ->
                    if (command == SessionCommand.LOCK_CLAIM && result.status == 0) {
                        if (claims.incrementAndGet() == 1) firstTicket.set(result.ticket)
                    }
                    if (command == SessionCommand.STATE && result.flags and SessionCommand.LOCK_IN_FLIGHT != 0 && fenceStarted.count == 0L) {
                        order += "old-state:${result.flags}"
                        oldStateRead.countDown()
                        check(stepCompleted.await(2, java.util.concurrent.TimeUnit.SECONDS))
                    }
                    if (command == SessionCommand.LOCK_FENCE && stepCompleted.count == 0L) {
                        freshFence.set(true)
                        order += "fresh-fence:${result.flags}"
                    }
                }
            }
        }, { 0 }, {}, { true })
        val replies = mutableListOf<String>()
        val reply = object : io.flutter.plugin.common.MethodChannel.Result {
            override fun success(result: Any?) { replies += "locked" }
            override fun error(code: String, message: String?, details: Any?) { replies += code }
            override fun notImplemented() = fail("Expected Lock")
        }
        val lifecycle = MainActivity::class.java.getDeclaredMethod("lockWalletForLifecycle").apply { isAccessible = true }
        val autoLock = AndroidAutoLockOwner({ 0 }, { true }, SystemVaultScheduler(), activity.sessionSelection::prepareFence) {
            event, _, _, _, _ -> AutoLockDecision(event == AutoLockEvent.BACKGROUND)
        }
        autoLock.attach(activity) { if (activity.sessionSelection.isDraining()) lifecycle.invoke(activity) }
        autoLock.start(activity)
        val fencer = java.util.concurrent.Executors.newSingleThreadExecutor()
        val worker = ReflectionHelpers.getField<java.util.concurrent.ExecutorService>(activity, "probeExecutor")
        try {
            MainActivity::class.java.getDeclaredMethod("lockWalletExplicitly", io.flutter.plugin.common.MethodChannel.Result::class.java,
                Boolean::class.javaPrimitiveType).apply { isAccessible = true }.invoke(activity, reply, false)
            assertTrue(stepEntered.await(1, java.util.concurrent.TimeUnit.SECONDS))
            val fenced = fencer.submit { fenceStarted.countDown(); autoLock.stop(activity) }
            assertTrue(fenceStarted.await(1, java.util.concurrent.TimeUnit.SECONDS))
            // An unserialized fence reaches STATE while the worker is held.
            // A serialized fence waits outside STATE until that step completes.
            oldStateRead.await(100, java.util.concurrent.TimeUnit.MILLISECONDS)
            releaseStep.countDown()
            fenced.get(2, java.util.concurrent.TimeUnit.SECONDS)
            awaitAutoLockFenceWorker()
            worker.submit {}.get(2, java.util.concurrent.TimeUnit.SECONDS)
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            autoLock.start(activity)
            MainActivity::class.java.getDeclaredMethod("retryWalletLockOnForeground").apply { isAccessible = true }.invoke(activity)
            worker.submit {}.get(2, java.util.concurrent.TimeUnit.SECONDS)
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            assertEquals("A completed user request cannot orphan a fresh fence: $order", 0,
                activity.sessionSelection.state().flags and (SessionCommand.LOCK_PENDING or SessionCommand.LOCK_IN_FLIGHT))
            assertEquals(2, claims.get())
            assertEquals(listOf(if (staleReceipt) "vault_inactive" else "locked"), replies)
            activity.sessionSelection.requireAdmission()
        } finally {
            releaseStep.countDown()
            fencer.shutdownNow()
            MainActivity::class.java.getDeclaredMethod("shutdownLifecycleLockOwner").apply { isAccessible = true }.invoke(activity)
        }
    }

    private fun checkQueuedForegroundLockRetry(secondExpires: Boolean, inactiveBeforeExpiry: Boolean = false,
        explicit: Boolean = false, userOverridesLifecycle: Boolean = false, recreateBeforeRetry: Boolean = false) {
        assertFalse(TestSessionEnvironment.process.isDraining())
        val activity = launchController().get()
        activity.setContentView(android.widget.FrameLayout(activity))
        ReflectionHelpers.setField(activity, "isForeground", true)
        val scripted = activity.sessionSelection.driver as TestSessionDriver
        val clock = java.util.concurrent.atomic.AtomicLong()
        val claims = java.util.concurrent.atomic.AtomicInteger()
        val paused = java.util.concurrent.CountDownLatch(1)
        val release = java.util.concurrent.CountDownLatch(1)
        scripted.lockStep = { false }
        activity.sessionSelection = SessionSelection(
            driver = SessionTransitionDriver { command, now, ticket ->
                val result = scripted.call(command, now, ticket)
                if (command == SessionCommand.LOCK_CLAIM && result.status == 0) {
                    val count = claims.incrementAndGet()
                    if (count == 2 && secondExpires) clock.set(240_000)
                }
                result
            },
            clock = clock::get,
            pause = {
                paused.countDown()
                check(release.await(2, java.util.concurrent.TimeUnit.SECONDS))
            },
            beforeAdmission = { true },
        )
        val executor = ReflectionHelpers.getField<java.util.concurrent.ExecutorService>(activity, "probeExecutor")
        val lock = MainActivity::class.java.getDeclaredMethod("lockWalletForLifecycle").apply { isAccessible = true }
        val retry = MainActivity::class.java.getDeclaredMethod("retryWalletLockOnForeground").apply { isAccessible = true }
        val shutdown = MainActivity::class.java.getDeclaredMethod("shutdownLifecycleLockOwner").apply { isAccessible = true }
        val userLock = MainActivity::class.java.getDeclaredMethod("lockWalletExplicitly",
            io.flutter.plugin.common.MethodChannel.Result::class.java, Boolean::class.javaPrimitiveType).apply { isAccessible = true }
        val replies = mutableListOf<String>()
        val reply = object : io.flutter.plugin.common.MethodChannel.Result {
            override fun success(result: Any?) { replies += "locked" }
            override fun error(code: String, message: String?, details: Any?) { replies += code }
            override fun notImplemented() = fail("Expected Lock")
        }
        var recreated: MainActivity? = null
        try {
            if (explicit) userLock.invoke(activity, reply, false) else lock.invoke(activity)
            assertTrue(paused.await(1, java.util.concurrent.TimeUnit.SECONDS))
            retry.invoke(activity)
            if (userOverridesLifecycle) userLock.invoke(activity, reply, false)
            assertEquals("Foreground cannot replace a running Rust executor", 1, claims.get())
            if (inactiveBeforeExpiry) {
                MainActivity::class.java.getDeclaredMethod("onPause").apply { isAccessible = true }.invoke(activity)
            }
            clock.set(120_000)
            scripted.lockStep = { true }
            release.countDown()
            executor.submit {}.get(2, java.util.concurrent.TimeUnit.SECONDS)
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            if (explicit || userOverridesLifecycle) {
                assertEquals("A user request suppresses the queued automatic retry", 1, claims.get())
                assertEquals(listOf("vault_busy"), replies)
                assertTrue(TestSessionEnvironment.process.isDraining())
                val target = if (recreateBeforeRetry) {
                    shutdown.invoke(activity)
                    launchController().get().also {
                        recreated = it
                        it.setContentView(android.widget.FrameLayout(it))
                        it.sessionSelection = activity.sessionSelection
                        ReflectionHelpers.setField(it, "isForeground", true)
                    }
                } else activity
                retry.invoke(target)
                exerciseProductionAutoLockDelivery(target, expectDrained = false)
                assertEquals("Neither foreground nor background can retry a failed user Lock", 1, claims.get())
                assertTrue(TestSessionEnvironment.process.isDraining())
                userLock.invoke(target, reply, false)
                val targetExecutor = ReflectionHelpers.getField<java.util.concurrent.ExecutorService>(target, "probeExecutor")
                targetExecutor.submit {}.get(2, java.util.concurrent.TimeUnit.SECONDS)
                org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
                assertEquals(listOf("vault_busy", "locked"), replies)
                assertEquals(2, claims.get())
                assertFalse(TestSessionEnvironment.process.isDraining())
                exerciseProductionAutoLockDelivery(target)
                assertEquals("A settled user Lock cannot suppress a later lifecycle Lock", 3, claims.get())
                return
            }
            if (inactiveBeforeExpiry) {
                assertEquals("Inactive ownership discards the queued request", 1, claims.get())
                assertTrue(TestSessionEnvironment.process.isDraining())
                ReflectionHelpers.setField(activity, "isForeground", true)
                retry.invoke(activity)
                assertEquals(2, claims.get())
            } else {
                assertEquals("The queued foreground request is consumed once", 2, claims.get())
            }
            if (secondExpires) {
                executor.submit {}.get(1, java.util.concurrent.TimeUnit.SECONDS)
                org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
                assertEquals("Expiry alone cannot schedule another attempt", 2, claims.get())
                assertTrue(TestSessionEnvironment.process.isDraining())
                retry.invoke(activity)
                assertEquals(3, claims.get())
            }
            awaitActivityLockWorker(activity)
            assertFalse(TestSessionEnvironment.process.isDraining())
            assertEquals(0, TestSessionEnvironment.process.state().flags and SessionCommand.LOCK_FAILURE)
            activity.sessionSelection.requireAdmission()
        } finally {
            release.countDown()
            shutdown.invoke(activity)
            recreated?.let { shutdown.invoke(it) }
            TestSessionEnvironment.process.begin()?.let { TestSessionEnvironment.process.complete(it, true) }
        }
    }

    @Test fun expiredForegroundLifecycleLockPublishesFailureAndWaitsForRetry() {
        val activity = launchController().get()
        activity.setContentView(android.widget.FrameLayout(activity))
        ReflectionHelpers.setField(activity, "isForeground", true)
        val reads = java.util.concurrent.atomic.AtomicInteger()
        activity.lifecycleWalletLockNow = { if (reads.getAndIncrement() == 0) 0L else 120_000L }
        activity.lifecycleWalletLock = { true }
        activity.lifecycleWalletLockPause = {}
        val lock = MainActivity::class.java.getDeclaredMethod("lockWalletForLifecycle").apply { isAccessible = true }
        val shutdown = MainActivity::class.java.getDeclaredMethod("shutdownLifecycleLockOwner").apply { isAccessible = true }
        try {
            lock.invoke(activity)
            awaitActivityLockWorker(activity)
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            assertTrue("Expiry retains the fence until a user or foreground retry", TestSessionEnvironment.process.isDraining())
            assertTrue(TestSessionEnvironment.process.state().flags and SessionCommand.LOCK_FAILURE != 0)
            assertTrue(privacyCover(activity).held)
            assertNull(ReflectionHelpers.getField<Any?>(activity, "sessionLockTask"))
            val retry = MainActivity::class.java.getDeclaredMethod("retryWalletLockOnForeground").apply { isAccessible = true }
            retry.invoke(activity)
            awaitActivityLockWorker(activity)
            assertFalse(TestSessionEnvironment.process.isDraining())
            assertEquals(0, TestSessionEnvironment.process.state().flags and SessionCommand.LOCK_FAILURE)
        } finally { shutdown.invoke(activity) }
    }

    private fun privacyCover(activity: MainActivity): AppPrivacyCover =
        ReflectionHelpers.getField<Lazy<AppPrivacyCover>>(activity, "appPrivacyCover\$delegate").value

    @Test fun cleanupFaultAfterCredentialSettlementInvalidatesEarlierOpenPrivacyReadiness() {
        val activity = launchController().get()
        activity.setContentView(android.widget.FrameLayout(activity))
        val privacy = privacyCover(activity)
        val engine = Any()
        val events = mutableListOf<AppPrivacyTuple>()
        privacy.bind(engine, events::add)
        privacy.attach(engine) {}
        org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
        privacy.testNativeState(AppPrivacyState.OPEN)
        val opened = events.last()
        ReflectionHelpers.setField(activity, "phraseFault", true)
        val result = MainActivity::class.java.getDeclaredMethod("readyAppPrivacy", Any::class.java, AppPrivacyTuple::class.java)
            .apply { isAccessible = true }.invoke(activity, engine, opened) as CredentialOperationReply
        assertEquals("stale", result.fields()["status"])
        assertEquals(AppPrivacyState.UNAVAILABLE, events.last().state)
        assertTrue(events.last().coverEpoch > opened.coverEpoch)
        assertTrue(privacy.held)
        assertTrue(ReflectionHelpers.getField<Boolean>(activity, "phraseFault"))
    }

    @Test fun expectedPermissionHintStillRetiresItsExactCustodyTicketOnBackground() {
        val storage = AndroidVaultStorageGate()
        val permission = AndroidCameraPermissionGate(storage)
        val ticket = permission.reserve {}
        assertTrue(permission.arm(ticket.requestCode))
        assertTrue(permission.markLaunched(ticket.requestCode))
        assertTrue(permission.consumeExpectedUserLeaveHint())

        permission.background()
        try {
            storage.reserveRemoval()
            fail("The OS permission callback still owns its exact custody ticket")
        } catch (failure: VaultFailure) {
            assertEquals(VaultFailureCode.BUSY, failure.code)
        }
        assertTrue(permission.complete(ticket.requestCode, false))
        storage.reserveRemoval().close()
    }

    @Test fun anotherNativeOperationDropsThePendingSetupNotice() {
        val activity = launchController().get()
        TestActivityPrivateWork(activity)
        ReflectionHelpers.setField(activity, "pendingSetupInterruption", RecoverySetupInterruption.INTERRUPTED)
        val kind = MainActivity::class.java.declaredClasses.single { it.simpleName == "ScopeKind" }
        val network = kind.enumConstants!!.single { (it as Enum<*>).name == "NETWORK" }
        val reserve = MainActivity::class.java.getDeclaredMethod("reserveScope", kind, String::class.java, Boolean::class.javaPrimitiveType).apply { isAccessible = true }
        val scope = reserve.invoke(activity, network, "public-test-operation", false)
        try {
            assertNull(activity.onRetainNonConfigurationInstance())
        } finally {
            val owner = scope.javaClass.getDeclaredField("owner").apply { isAccessible = true }.get(scope) as AndroidVaultStorageGate.Owner
            owner.close()
            ReflectionHelpers.setField(activity, "nativeScope", null)
        }
    }

    @Test fun automaticResumeHousekeepingPreservesTheUnconsumedNotice() {
        val activity = launchController().get()
        ReflectionHelpers.setField(activity, "pendingSetupInterruption", RecoverySetupInterruption.INTERRUPTED)
        val kind = MainActivity::class.java.declaredClasses.single { it.simpleName == "ScopeKind" }
        val generic = kind.enumConstants!!.single { (it as Enum<*>).name == "GENERIC" }
        val reserve = MainActivity::class.java.getDeclaredMethod("reserveScope", kind, String::class.java, Boolean::class.javaPrimitiveType).apply { isAccessible = true }
        val scope = reserve.invoke(activity, generic, "automatic-resume-reset", true)
        try {
            assertSame(RecoverySetupInterruption.INTERRUPTED, activity.onRetainNonConfigurationInstance())
        } finally {
            val owner = scope.javaClass.getDeclaredField("owner").apply { isAccessible = true }.get(scope) as AndroidVaultStorageGate.Owner
            owner.close()
            ReflectionHelpers.setField(activity, "nativeScope", null)
        }
    }

}
