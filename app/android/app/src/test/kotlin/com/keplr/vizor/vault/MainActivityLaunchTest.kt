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
        val activity = Robolectric.buildActivity(MainActivity::class.java, intent).get()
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
        val activity = Robolectric.buildActivity(MainActivity::class.java).get()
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
        assertNull(Robolectric.buildActivity(MainActivity::class.java).get().onRetainNonConfigurationInstance())
    }

    @Test fun nonemptyInventoryDiscardsTheOldSetupNotice() {
        val activity = Robolectric.buildActivity(MainActivity::class.java).get()
        for (state in VaultInventoryState.entries.filter { it != VaultInventoryState.EMPTY }) {
            ReflectionHelpers.setField(activity, "pendingSetupInterruption", RecoverySetupInterruption.INTERRUPTED)
            assertFalse(activity.inventoryWithSetupInterruption(AndroidVaultInventory(state)).containsKey("setupInterruption"))
            assertNull(activity.onRetainNonConfigurationInstance())
        }
    }

    @Test fun passiveOccupiedInventoryRemainsALockedVersionOneObservation() {
        val activity = Robolectric.buildActivity(MainActivity::class.java).get()
        val locked = AndroidVaultInventory(
            VaultInventoryState.LOCKED,
            AndroidVaultProfile.STRONGBOX,
            recoveryEligible = true,
        )
        assertEquals(locked.wire(), activity.inventoryWithSetupInterruption(locked))
    }

    @Test fun lifecycleRetirementEventIsExactPositiveAndCredentialOverlaysDoNotStartIt() {
        val first = nextWalletSelectionRetiredEvent()
        val second = nextWalletSelectionRetiredEvent()
        assertEquals(setOf("version", "epoch"), first.keys)
        assertEquals(1, first["version"])
        assertTrue((first["epoch"] as Long) > 0)
        assertTrue((second["epoch"] as Long) > (first["epoch"] as Long))
        assertFalse(shouldLockWalletForLifecycle(cameraPermissionTransition = true))
        assertTrue(shouldLockWalletForLifecycle(cameraPermissionTransition = false))
    }

    @Test fun walletRetirementCoverRequiresExactRenderedReplyAndNativeLockInEitherOrder() {
        val gate = WalletRetirementCoverGate()
        gate.begin(7)
        assertTrue(gate.isPending())
        assertFalse(gate.rendered(mapOf("version" to 1, "epoch" to 7, "rendered" to true)))
        assertTrue(gate.lockCompleted(7))
        assertFalse(gate.isPending())

        gate.begin(8)
        assertFalse(gate.lockCompleted(8))
        assertFalse(gate.rendered(mapOf("version" to 1, "epoch" to 7, "rendered" to true)))
        assertFalse(gate.rendered(mapOf("version" to 1, "epoch" to 8.0, "rendered" to true)))
        assertFalse(gate.rendered(mapOf("version" to 1, "epoch" to 8, "rendered" to false)))
        assertFalse(gate.rendered(mapOf("version" to 1, "epoch" to 8, "rendered" to true, "extra" to 1)))
        assertTrue(gate.rendered(mapOf("version" to 1, "epoch" to 8, "rendered" to true)))
        assertFalse(gate.isPending())
    }

    @Test fun destroyedActivityAbandonsQueuedLockAndRecreatedForegroundRetriesBeforeOpening() {
        assertFalse(AndroidWalletLockAdmission.process.isDraining())
        AndroidViewingBootstrapState.ready()
        val first = Robolectric.buildActivity(MainActivity::class.java).get()
        first.setContentView(android.widget.FrameLayout(first))
        first.lifecycleWalletLock = {
            assertNotNull(
                ReflectionHelpers.getField<android.view.View?>(first, "walletEntryPrivacyCover"),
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
            assertTrue(AndroidWalletLockAdmission.process.isDraining())
            assertNotNull(ReflectionHelpers.getField<android.view.View?>(first, "walletEntryPrivacyCover"))

            shutdown.invoke(first)
            releaseBlocker.countDown()
            assertTrue(AndroidWalletLockAdmission.process.isDraining())

            val recreated = Robolectric.buildActivity(MainActivity::class.java).get()
            recreated.setContentView(android.widget.FrameLayout(recreated))
            recreated.lifecycleWalletLock = { true }
            try {
                retry.invoke(recreated)
                assertFalse(AndroidWalletLockAdmission.process.isDraining())
                assertEquals(
                    VaultFailureCode.UNAVAILABLE,
                    AndroidViewingBootstrapState.classify(nativeStatus = 1),
                )
                assertNotNull(
                    ReflectionHelpers.getField<android.view.View?>(
                        recreated,
                        "walletEntryPrivacyCover",
                    ),
                )
            } finally {
                shutdown.invoke(recreated)
            }
        } finally {
            releaseBlocker.countDown()
            if (!executor.isShutdown) shutdown.invoke(first)
            AndroidViewingBootstrapState.removed()
        }
    }

    @Test fun abandonedRunningWorkerCannotLockTheSuccessorSelection() {
        assertFalse(AndroidWalletLockAdmission.process.isDraining())
        val old = Robolectric.buildActivity(MainActivity::class.java).get()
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
        val next = Robolectric.buildActivity(MainActivity::class.java).get()
        next.setContentView(android.widget.FrameLayout(next))
        next.lifecycleWalletLock = { true }
        try {
            lock.invoke(old)
            assertTrue(paused.await(2, java.util.concurrent.TimeUnit.SECONDS))
            shutdown.invoke(old)
            retry.invoke(next)
            assertFalse(AndroidWalletLockAdmission.process.isDraining())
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
            AndroidWalletLockAdmission.process.begin()?.let {
                AndroidWalletLockAdmission.process.complete(it, true)
            }
            AndroidViewingBootstrapState.removed()
        }
    }

    @Test @Config(shadows = [LockTestDictionaryBridge::class])
    fun persistentLifecycleLockFailureNeedsOpaquePublicGuidanceAndItsAckCannotClearTheFault() {
        assertFalse(AndroidWalletLockAdmission.process.isDraining())
        AndroidViewingBootstrapState.ready()
        val activity = Robolectric.buildActivity(MainActivity::class.java).get()
        activity.setContentView(android.widget.FrameLayout(activity))
        val coordinator = AndroidVaultCoordinator({ error("Guidance cannot access protected storage") },
            AndroidRustAdmission(), RoundScheduler(),
            java.lang.reflect.Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, _, _ -> error("Guidance cannot open a native session")
            } as VaultNativeSessions, { error("Guidance cannot acquire a custody owner") }, {},
            nativeAccess = SyntheticVaultNative())
        ReflectionHelpers.setField(activity, "nativeVault\$delegate", lazyOf(coordinator))
        val renderer = CredentialTestRenderer.forActivity(activity).apply { autoRender = false }
        activity.lifecycleWalletLock = { false }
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
        try {
            lock.invoke(activity)
            executor.submit {}.get(1, java.util.concurrent.TimeUnit.SECONDS)
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()

            assertTrue(AndroidWalletLockAdmission.process.isDraining())
            assertEquals(
                VaultFailureCode.UNAVAILABLE,
                AndroidViewingBootstrapState.classify(nativeStatus = 1),
            )
            val cover = ReflectionHelpers.getField<android.view.View?>(
                activity,
                "walletEntryPrivacyCover",
            )
            assertNotNull(cover)
            fun descendants(view: android.view.View): List<android.view.View> =
                listOf(view) + if (view is android.view.ViewGroup) {
                    (0 until view.childCount).flatMap { descendants(view.getChildAt(it)) }
                } else emptyList()
            val failureChildren = descendants(checkNotNull(cover)).drop(1)
            assertEquals(1, failureChildren.size)
            assertTrue(failureChildren.single() is android.widget.ImageView)
            assertTrue(failureChildren.none { it is android.widget.TextView })

            ReflectionHelpers.setField(activity, "isForeground", true)
            renderer.autoRender = true
            renderer.publicReady()
            renderer.idle()
            val guidance = renderer.calls.last { it.method == "walletEntryPresentation" }.arguments as Map<*, *>
            assertEquals(2, guidance["version"])
            assertEquals("lockFailure", guidance["surface"])
            assertNull(cover.parent)
            assertNull(ReflectionHelpers.getField<android.view.View?>(activity, "walletEntryPrivacyCover"))
            assertTrue(AndroidWalletLockAdmission.process.isDraining())
            assertEquals(VaultFailureCode.UNAVAILABLE, AndroidViewingBootstrapState.classify(nativeStatus = 1))

            activity.lifecycleWalletLock = { true }
            retry.invoke(activity)
            assertFalse(AndroidWalletLockAdmission.process.isDraining())
            assertNull(ReflectionHelpers.getField<android.view.View?>(
                activity,
                "walletEntryLockFailureGuidance",
            ))
            val retryCover = ReflectionHelpers.getField<android.view.View?>(activity, "walletEntryPrivacyCover")
            val retryChildren = descendants(checkNotNull(retryCover)).drop(1)
            assertEquals(1, retryChildren.size)
            assertTrue(retryChildren.single() is android.widget.ImageView)
        } finally {
            shutdown.invoke(activity)
            val cleanup = checkNotNull(AndroidWalletLockAdmission.process.begin())
            AndroidWalletLockAdmission.process.complete(cleanup, true)
            AndroidViewingBootstrapState.removed()
        }
    }

    @Test fun expectedPermissionHintDoesNotExemptARealStopFromWalletLock() {
        val storage = AndroidVaultStorageGate()
        val permission = AndroidCameraPermissionGate(storage)
        val ticket = permission.reserve {}
        assertTrue(permission.arm(ticket.requestCode))
        assertTrue(permission.markLaunched(ticket.requestCode))
        assertTrue(permission.consumeExpectedUserLeaveHint())

        assertTrue(shouldLockWalletForLifecycle(
            cameraPermissionTransition = false,
        ))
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

    @Test fun unlockSystemBackBackgroundsWithoutDeliveringACancelledEntry() {
        var backgrounds = 0
        var delivered: Map<String, Any>? = null

        dispatchWalletSystemBack(
            unlockVisible = true,
            background = { backgrounds++ },
            close = { delivered = VaultInspectContract.cancelled() },
        )

        assertEquals(1, backgrounds)
        assertNull(delivered)

        dispatchWalletSystemBack(
            unlockVisible = false,
            background = { fail("Setup and delete Back must keep their close behavior") },
            close = { delivered = VaultInspectContract.cancelled() },
        )
        assertEquals(VaultInspectContract.cancelled(), delivered)
    }

    @Test fun anotherNativeOperationDropsThePendingSetupNotice() {
        val activity = Robolectric.buildActivity(MainActivity::class.java).get()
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
        val activity = Robolectric.buildActivity(MainActivity::class.java).get()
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
